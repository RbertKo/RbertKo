#!/usr/bin/env bash
# llm/skills/pr-coordinator/coordinate.py 테스트 — 가짜 gh 와 임시 git 저장소만 쓴다. 네트워크를 쓰지 않는다.
# macOS 기본 /bin/bash(3.2)로 돌린다: bash llm/tests/pr-coordinator.test.sh
set -euo pipefail
unset CDPATH
GIT_VARS="$(git rev-parse --local-env-vars)"; unset $GIT_VARS
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
OLD="2020-01-01T00:00:00Z"; export GIT_COMMITTER_DATE="$OLD" GIT_AUTHOR_DATE="$OLD"

HERE="$(cd -P "$(dirname "$0")" && pwd -P)"
TOOL="$(cd -P "$HERE/../skills/pr-coordinator" && pwd -P)/coordinate.py"
TMP="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/pr-coordinator-test.XXXXXX")" && pwd -P)"
sleep 600 & OTHER=$!; disown
trap 'kill $OTHER 2>/dev/null; rm -rf "$TMP"' EXIT
export FAKE_GH="$TMP/gh" PR_COORDINATOR_PID=$$
mkdir "$TMP/bin" "$FAKE_GH"; cp "$HERE/fake-gh.py" "$TMP/bin/gh"; chmod +x "$TMP/bin/gh"

PASS=0; FAIL=0
check() {
  local desc="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf '  FAIL %s (rc=%s)\n' "$desc" "$RC"; sed 's/^/    /' "$TMP/err"; fi
}
rc_is() { [ "$RC" = "$1" ]; }
err_says() { grep -qF -- "$1" "$TMP/err"; }
json() { [ "$(jq -c "$1" "$TMP/out")" = "$2" ] || { printf '    %s → %s\n' "$1" "$(jq -c "$1" "$TMP/out")"; false; }; }
refused() { [ "$RC" = 2 ] && err_says "$1" && ! grep -q '^pr merge' "$FAKE_GH/calls"; }

REPO="$TMP/repo"; ORIGIN="$TMP/origin.git"
g() { git -C "$REPO" "$@"; }
origin_sha() { git -C "$ORIGIN" rev-parse -q --verify "refs/heads/$1"; }
# run [VAR=값...] -- <명령...>   (DIR 에서 실행한다)
run() {
  local vars; vars=(X=)
  while [ "$1" != -- ]; do vars+=("$1"); shift; done; shift
  : > "$FAKE_GH/calls"; RC=0
  (cd "${DIR:-$REPO}" && env PATH="$TMP/bin:$PATH" "${vars[@]}" python3 -I "$TOOL" "$@") > "$TMP/out" 2> "$TMP/err" || RC=$?
}
branch() {  # branch <이름> <시작점> <파일> <내용>
  g switch -q --detach "$2"; mkdir -p "$(dirname "$REPO/$3")"; printf '%b' "$4" > "$REPO/$3"
  g add -A; g commit -qm "$1"; g push -q origin "HEAD:refs/heads/$1"
}
prs() { printf '%s' "$1" > "$FAKE_GH/prs.json"; }
patch() { jq "$1" "$FAKE_GH/prs.json" > "$TMP/p" && mv "$TMP/p" "$FAKE_GH/prs.json"; }
fresh() {  # main 하나와 PR 다섯
  rm -rf "$REPO" "$ORIGIN"; git init -q --bare -b main "$ORIGIN"; git clone -q "$ORIGIN" "$REPO" 2> /dev/null
  mkdir "$REPO/db"; printf 'one\ntwo\nthree\n' > "$REPO/a"; echo 1 > "$REPO/db/001_init.sql"
  g switch -qc main 2> /dev/null || true
  g add -A; g commit -qm base; g push -q origin HEAD:main; g fetch -q; g branch -q -D main 2> /dev/null || true
  branch f1 origin/main a 'ONE\ntwo\nthree\n'
  branch f2 origin/main a 'uno\ntwo\nthree\n'
  branch f3 origin/main db/002_x.sql 'x\n'
  branch f4 origin/main db/002_y.sql 'y\n'
  branch f5 origin/f3 b 'b\n'
  g switch -q --detach origin/main
  OK='[{"status":"COMPLETED","conclusion":"SUCCESS"}]'
  jq -n --argjson ok "$OK" '[1,2,3,4,5] | map({number:., title:"t\(.)", state:"OPEN", headRefName:"f\(.)",
    baseRefName:(if . == 5 then "f3" else "main" end), statusCheckRollup:$ok})' > "$FAKE_GH/prs.json"
}
echo ran > "$TMP/note"; : > "$TMP/empty"

echo "· scan"
fresh
branch f1 origin/f1 'han글.txt' 'x\n'   # 한글 파일 이름
git -C "$REPO" switch -q --detach origin/main
run -- scan
check "exit 0" rc_is 0
check "충돌 쌍과 파일" json '.conflicts' '[{"prs":[1,2],"files":["a"]}]'
check "이름만 다른 같은 번호" json '.number_collisions' '[{"number":2,"files":{"db/002_x.sql":["#3","#5"],"db/002_y.sql":["#4"]}}]'
check "쌓인 PR" json '[.prs[].stacked_on]' '[null,null,null,null,3]'
check "오래된 커밋은 작업 중이 아니다" json '[.prs[].busy[]]' '[]'
check "아무것도 바꾸지 않는다" test ! -e "$REPO/.git/pr-coordinator.lock"

patch '.[0].isCrossRepository=true | .[1].author={login:"you"} | .[2].isDraft=true | .[3].statusCheckRollup=[{conclusion:"CANCELLED"}] | .[4].statusCheckRollup=[{conclusion:"SUCCESS"},{state:"FAILURE"}]'
run -- scan
check "fork 와 남의 PR 은 뺀다" json '[.skipped[].number]' '[1,2]'
check "취소는 통과가 아니고 하나라도 실패면 실패다" json '[.prs[]|[.draft,.checks]]' '[[true,"passed"],[false,"pending"],[false,"failed"]]'

fresh
patch '.[0].statusCheckRollup=[{name:"t",conclusion:"SUCCESS",startedAt:"2",detailsUrl:"x/runs/7/job/2"},{name:"t",conclusion:"FAILURE",startedAt:"1",detailsUrl:"x/runs/7/job/1"}]
 | .[1].statusCheckRollup=[{name:"t",conclusion:"SUCCESS",startedAt:"2",detailsUrl:"x/runs/8/job/2"},{name:"t",conclusion:"FAILURE",startedAt:"1",detailsUrl:"x/runs/7/job/1"}]
 | .[2].statusCheckRollup=[{name:"t",conclusion:"SKIPPED"}]
 | .[3].statusCheckRollup=[{name:"t",conclusion:"SUCCESS",startedAt:"2"},{name:"t",conclusion:"CANCELLED",startedAt:"1"}]'
run -- scan
check "같은 실행의 재시도는 마지막 것만, 따로 돈 실행의 실패는 남기고, 전부 건너뛰면 통과가 아니다" json '[.prs[0,1,2,3].checks]' '["passed","failed","pending","passed"]'
patch '.[0].statusCheckRollup=[{workflowName:"api",name:"b",conclusion:"FAILURE"},{workflowName:"web",name:"b",conclusion:"SUCCESS"}]'
run -- scan
check "워크플로가 다르면 따로 보여 준다" json '.prs[0].check_results' '["api / b: FAILURE","web / b: SUCCESS"]'
fresh; branch f1 origin/f1 db/003_a.up.sql 'u\n'; branch f1 origin/f1 db/003_a.down.sql 'd\n'; g switch -q --detach origin/main
run -- scan
check "up/down 짝은 겹침이 아니다" json '[.number_collisions[].number]' '[2]'
fresh; branch f1 origin/f1 db/001_z.sql 'z\n'; g switch -q --detach origin/main
DIR="$REPO/db"; run -- scan; DIR=""
check "하위 디렉터리에서도 main 과의 번호 겹침을 본다" json '.number_collisions[0].files' '{"db/001_init.sql":["base"],"db/001_z.sql":["#1"]}'
fresh; g push -q origin origin/f1:refs/heads/develop
patch '.[0].headRefName="develop" | .[1].baseRefName="develop"'
run -- scan
check "develop 의 PR 과 그 위의 PR 은 다루지 않는다" json '[.skipped[].number]' '[1,2]'

echo "· scan — 작업 중"
fresh
g worktree add -q -b f1 "$TMP/w1" origin/f1; echo x > "$TMP/w1/new"
g branch -q f2 origin/f2; g switch -q f2; echo y >> "$REPO/a"; g commit -qam more; g switch -q --detach origin/main
(unset GIT_COMMITTER_DATE; branch f3 origin/f3 c 'c\n'); g switch -q --detach origin/main
run -- scan
check "커밋 안 한 변경 · push 안 한 커밋 · 방금 커밋" json '[.prs[0,1,2,3].busy|length]' '[1,1,1,0]'

fresh; branch main origin/main a '1\ntwo\nthree\n'; g worktree prune; rm -rf "$TMP/w4"
g worktree add -q -b f1 "$TMP/w4" origin/f1; git -C "$TMP/w4" rebase -q origin/main > /dev/null 2>&1 || true
g switch -q --detach origin/main; run -- scan
check "rebase 중인 worktree" json '[.prs[0].busy[]|startswith("rebase 중")]' '[true]'

fresh; branch main origin/main b 'main\n'; g worktree prune; rm -rf "$TMP/w5"; g branch -q f3 origin/f3
g worktree add -q -b f5 "$TMP/w5" origin/f5; git -C "$TMP/w5" rebase -q --update-refs origin/main > /dev/null 2>&1 || true
g switch -q --detach origin/main; run -- scan
check "함께 옮겨지는 아래 브랜치" json '[.prs[2,4].busy[]|startswith("rebase 중")]' '[true,true]'
rm "$TMP/w5/.git"; run -- scan;            check "망가진 worktree 가 있어도 스캔한다" rc_is 0

echo "· 잠금"
fresh
run -- lock;                               check "확보" rc_is 0
run -- lock;                               check "같은 세션은 다시 잡아도 된다" rc_is 0
run PR_COORDINATOR_PID=$OTHER -- lock;     check "살아 있는 다른 세션" rc_is 2
check "누구인지 알린다" err_says "다른 세션이 조율 중 (pid $$"
run CODEX_THREAD_ID=t2 -- lock;            check "같은 프로세스의 다른 Codex 대화" rc_is 2
run PR_COORDINATOR_PID=$OTHER -- unlock;   check "남의 잠금은 못 푼다" rc_is 2
jq -c '.started="Mon Jan  1 00:00:00 2001"' "$REPO/.git/pr-coordinator.lock" > "$TMP/l"; cp "$TMP/l" "$REPO/.git/pr-coordinator.lock"
run PR_COORDINATOR_PID=$OTHER -- lock;     check "pid 가 재사용된 죽은 잠금은 넘겨받는다" rc_is 0
run -- merge 1 --sha x;                    check "잠금을 잃으면 머지하지 않는다" refused "잠금"
run PR_COORDINATOR_PID=$OTHER -- unlock;   check "해제" test ! -e "$REPO/.git/pr-coordinator.lock"
run -- unlock;                             check "없는 잠금 해제는 성공" rc_is 0
git -C "$REPO" worktree add -q --detach "$TMP/w2" origin/main
DIR="$TMP/w2"; run -- lock; DIR=""
run PR_COORDINATOR_PID=$OTHER -- lock;     check "worktree 끼리 잠금을 함께 쓴다" rc_is 2

echo "· merge 거절"
fresh; run -- lock
S1="$(origin_sha f1)"
run -- merge 1 --sha "$(origin_sha f2)";   check "검증한 커밋이 아님" refused "검증한 커밋은"
run -- merge 5 --sha "$(origin_sha f5)";   check "base 가 통합 브랜치가 아님" refused "base 가"
patch '.[0].isDraft=true';  run -- merge 1 --sha "$S1"; check "draft" refused draft
patch '.[0].isDraft=false | .[0].author={login:"you"}'; run -- merge 1 --sha "$S1"; check "남의 PR" refused "다른 사람"
patch 'del(.[0].author) | .[0].statusCheckRollup=[{conclusion:"FAILURE"}]'
run -- merge 1 --sha "$S1" --local-checks "$TMP/note"; check "CI 실패는 직접 돌린 검사로 덮지 못한다" refused "CI 가 실패"
patch '.[0].statusCheckRollup=[{status:"QUEUED"}]'
run -- merge 1 --sha "$S1";                check "CI 결과 없음" refused "CI 결과가 없음"
run -- merge 1 --sha "$S1" --local-checks "$TMP/empty"; check "빈 검사 결과" refused "비어 있음"
branch main origin/main z 'z\n'
run -- merge 1 --sha "$S1" --local-checks "$TMP/note"; check "최신 main 을 담지 않음" refused "합친 뒤 다시 검증"

echo "· merge"
fresh; run -- lock; S3="$(origin_sha f3)"
patch '.[2].statusCheckRollup=[]'
run -- merge 3 --sha "$S3" --local-checks "$TMP/note"
check "성공" rc_is 0
check "main 에 들어갔다" git -C "$ORIGIN" merge-base --is-ancestor "$S3" main
check "브랜치를 지운다" test -z "$(origin_sha f3)"
check "쌓인 PR 의 base 를 옮긴다" test "$(jq -r '.[4].baseRefName' "$FAKE_GH/prs.json")" = main
check "직접 돌린 검사를 남긴다" test "$(jq -r '.[2].comments[0].body|test("ran")' "$FAKE_GH/prs.json")" = true
run -- merge 3 --sha 0000;               check "다른 커밋으로 이미 머지됨" rc_is 2

fresh; run -- lock
run FAKE_SQUASH=1 -- merge 1 --sha "$(origin_sha f1)"; check "merge commit 을 막은 저장소는 squash" rc_is 0
fresh; run -- lock; S1="$(origin_sha f1)"
run FAKE_BEFORE_MERGE="git -C $ORIGIN update-ref refs/heads/main refs/heads/f4" -- merge 1 --sha "$S1"
check "그 사이 main 이 움직이면 3" rc_is 3
check "다시 검증하라고 알린다" err_says "main 를 다시 검증한다"
check "나머지 정리는 한다" test -z "$(origin_sha f1)"
fresh; run -- lock
run FAKE_AFTER_MERGE="git -C $ORIGIN update-ref refs/heads/f1 refs/heads/f4" -- merge 1 --sha "$(origin_sha f1)"
check "머지 뒤에 올라온 커밋이 있으면 브랜치를 지우지 않는다" test -n "$(origin_sha f1)"
check "3 으로 알린다" rc_is 3
fresh; run -- lock
run FAKE_QUEUE=1 -- merge 1 --sha "$(origin_sha f1)"; check "머지가 끝나지 않았으면 성공이라 하지 않는다" rc_is 1
check "브랜치를 남긴다" test -n "$(origin_sha f1)"

fresh; run -- lock; S3="$(origin_sha f3)"
run FAKE_LOST_VIEW=1 -- merge 3 --sha "$S3"; check "머지 뒤 조회가 끊김" rc_is 1
run -- merge 3 --sha "$S3";                check "다시 부르면 뒤처리를 잇는다" rc_is 0
check "브랜치도 정리한다" test -z "$(origin_sha f3)"
fresh; run -- lock; patch '. + [.[0] | .number=6 | .baseRefName="release"]'
run -- merge 1 --sha "$(origin_sha f1)";   check "같은 브랜치의 다른 PR" rc_is 0
check "그 PR 이 닫히지 않게 브랜치를 남긴다" test -n "$(origin_sha f1)"
fresh; run -- lock; g push -q origin origin/f1:refs/heads/develop; patch '.[0].headRefName="develop"'
run -- merge 1 --sha "$(origin_sha develop)"; check "develop 은 머지하고 지우지 않는다" refused "오래 쓰는 브랜치"

fresh; run -- lock; patch '.[0].baseRefName="f3"'
run -- merge 5 --sha "$(origin_sha f5)";   check "통합 브랜치가 아닌 PR" rc_is 2
patch '.[4].state="MERGED" | .[4].headRefOid="'"$(origin_sha f5)"'" | .[4].mergeCommit={oid:"x"}'
run -- merge 5 --sha "$(origin_sha f5)";   check "다른 브랜치로 머지된 PR 은 이어서 정리하지 않는다" rc_is 2
fresh; run -- lock; patch '. + [{number:9,title:"t",state:"MERGED",headRefName:"x",headRefOid:"x",baseRefName:"f3"}]'
run -- merge 3 --sha "$(origin_sha f3)";   check "다른 PR 을 머지받은 브랜치" rc_is 0
check "지우지 않는다" test -n "$(origin_sha f3)"
check "그 위의 PR 도 그대로 둔다" test "$(jq -r '.[4].baseRefName' "$FAKE_GH/prs.json")" = f3
fresh; run -- lock; S1="$(origin_sha f1)"; patch '. + [.[0] | .number=6 | .isCrossRepository=true]'
for i in 1 2; do run FAKE_AFTER_MERGE="git -C $ORIGIN update-ref refs/heads/f1 refs/heads/f4" -- merge 1 --sha "$S1" --local-checks "$TMP/note"; done
check "이어서 불러도 검사 코멘트는 하나다" test "$(jq '.[0].comments|length' "$FAKE_GH/prs.json")" = 1
g push -q -f origin "$S1:refs/heads/f1"; run -- merge 1 --sha "$S1"
check "fork 의 같은 이름 브랜치는 상관없다" test -z "$(origin_sha f1)"

echo "· push · hold"
fresh
run -- push 1;                             check "잠금 없이는 안 된다" rc_is 2
run -- lock
git -C "$REPO" worktree prune; rm -rf "$TMP/w3"; g worktree add -q --detach "$TMP/w3" origin/f1; DIR="$TMP/w3"
run -- push 1;                             check "새 커밋이 없음" rc_is 2
(unset GIT_COMMITTER_DATE; echo k > "$TMP/w3/k"; git -C "$TMP/w3" add k; git -C "$TMP/w3" commit -qm k)
run -- push 2;                             check "다른 PR 위의 커밋" err_says "최신 커밋"
echo d > "$TMP/w3/d"; run -- push 1;       check "커밋하지 않은 변경" err_says "커밋하지 않은"
rm "$TMP/w3/d"; run -- push 1;             check "올린다" test "$(origin_sha f1)" = "$(git -C "$TMP/w3" rev-parse HEAD)"
DIR=""; run -- scan;                       check "내가 올린 커밋은 작업 중으로 보지 않는다" json '.prs[0].busy' '[]'
printf 'A 와 B 중 하나를 정해 주세요\n' > "$TMP/why"
run -- hold 1 --reason-file "$TMP/why";    check "보류" rc_is 0
run -- scan
check "보류 이유를 읽는다" json '.prs[0].held|[.head_unchanged,.reason]' '[true,"A 와 B 중 하나를 정해 주세요"]'
branch f1 origin/f1 k2 'k\n'; g switch -q --detach origin/main
run -- scan;                               check "그 뒤에 바뀐 PR 을 알아본다" json '.prs[0].held.head_unchanged' false
patch '.[0].comments[0].author={login:"you"}'
run -- scan;                               check "남이 쓴 보류 표시는 믿지 않는다" json '.prs[0].held' null

echo
echo "PASS $PASS · FAIL $FAIL"
[ "$FAIL" = 0 ]

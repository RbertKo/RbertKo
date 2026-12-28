#!/usr/bin/env bash
# llm/install.sh 테스트 — 가짜 HOME 과 임시 git 저장소에서만 돈다. 실제 홈은 건드리지 않고,
# 마지막에 그것을 확인한다. macOS 기본 /bin/bash(3.2)로 돌린다: bash llm/tests/install.test.sh
set -euo pipefail
unset CDPATH   # 있으면 상대 경로 cd 가 경로를 출력해 아래 경로 계산이 깨진다
# 훅 안에서 돌리면 GIT_DIR 가 상속된다. 지우지 않으면 임시 저장소의 커밋이 실제 저장소에 들어간다.
GIT_VARS="$(git rev-parse --local-env-vars)"; unset $GIT_VARS   # 대입을 나눠야 조회 실패에서 멈춘다
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1   # 사용자의 전역 훅·커밋 서명이 끼어들지 않게

HERE="$(cd -P "$(dirname "$0")" && pwd -P)"
INSTALL="$HERE/../install.sh"
BASH_BIN="${BASH_BIN:-/bin/bash}"

# 실제 홈의 슬롯을 먼저 기록해 두고, 테스트 동안에는 환경 변수가 실제 홈을 가리키지 못하게 지운다.
REAL_CLAUDE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
REAL_CODEX="${CODEX_HOME:-$HOME/.codex}"
REAL_AGENTS="$HOME/.agents"
unset CLAUDE_CONFIG_DIR CODEX_HOME
# 항목 이름·종류·링크 대상만 비교한다. 시각은 보지 않는다 — 다른 Claude 세션이 ~/.claude 와
# synced/ 를 수시로 고쳐 `ls -la` 의 시각이 바뀌면 슬롯을 건드리지 않았는데도 실패했다(리뷰 3회차).
snapshot() {
  local d e
  for d in "$REAL_CLAUDE/skills" "$REAL_CLAUDE/agents" "$REAL_AGENTS/skills" "$REAL_CODEX/agents"; do
    if [ -L "$d" ]; then printf '== %s (링크 → %s)\n' "$d" "$(readlink "$d")"; continue; fi
    if [ ! -d "$d" ]; then printf '== %s (없음)\n' "$d"; continue; fi
    printf '== %s\n' "$d"
    for e in "$d"/* "$d"/.[!.]* "$d"/..?*; do
      if [ -L "$e" ]; then printf '%s -> %s\n' "${e##*/}" "$(readlink "$e")"
      elif [ -d "$e" ]; then printf '%s/\n' "${e##*/}"
      elif [ -e "$e" ]; then printf '%s\n' "${e##*/}"; fi
    done
  done
}
BEFORE="$(snapshot)"

TMP="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/llm-install-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0; SKIP=0; CASE=""
section() { CASE="$1"; printf '· %s\n' "$1"; }
check() {
  local desc="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf '  FAIL [%s] %s\n' "$CASE" "$desc"; fi
}
linked() { [ -L "$1" ] && [ "$1" -ef "$2" ]; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
empty_dir() { [ -z "$(ls -A "$1")" ]; }
says() { printf '%s' "$OUT" | grep -qF -- "$1"; }
rc_is() { [ "$RC" = "$1" ]; }

N=0
# new_repo — install.sh 를 담은 임시 git 저장소(커밋 하나)를 만들고 경로를 REPO 에 둔다.
new_repo() {
  N=$((N + 1)); REPO="$TMP/repo$N"
  mkdir -p "$REPO/llm/skills" "$REPO/llm/agents"
  cp "$INSTALL" "$REPO/llm/install.sh"
  : > "$REPO/llm/skills/.gitkeep"; : > "$REPO/llm/agents/.gitkeep"
  git -C "$REPO" init -q
  commit
}
commit() {
  git -C "$REPO" add -A
  git -C "$REPO" -c user.name=test -c user.email=test@example.invalid commit -qm "fixture $N" --allow-empty
}
new_home() { N=$((N + 1)); FAKE="$TMP/home$N"; mkdir -p "$FAKE"; }

mk_skill() {
  mkdir -p "$REPO/llm/skills/$1"
  printf -- '---\nname: %s\ndescription: %s 스킬 # 주석처럼 보이는 꼬리\n---\n\n본문\n' "$1" "$1" > "$REPO/llm/skills/$1/SKILL.md"
}
mk_agent_md() {
  printf -- '---\nname: %s\ndescription: "%s 에이전트 # 따옴표 안의 샵"\n---\n\n프롬프트\n' "$1" "$1" > "$REPO/llm/agents/$1.md"
}
mk_agent_toml() {
  printf 'name = "%s"\ndescription = "%s 에이전트"\nnickname_candidates = [\n  "Ada",\n]\ndeveloper_instructions = """\n프롬프트\ntools = 값처럼 보이는 본문 줄\n[본문 속 대괄호]\n"""\n' "$1" "$1" > "$REPO/llm/agents/$1.toml"
}

# run [env...] -- [인자...] — 가짜 HOME 으로 저장소의 install.sh 를 돌려 OUT·RC 를 채운다.
run_in() {
  local dir="$1"; shift
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift
  set +e
  OUT="$(env HOME="$FAKE" ${envs[@]+"${envs[@]}"} "$BASH_BIN" "$dir/llm/install.sh" "$@" 2>&1)"
  RC=$?
  set -e
}
run() { run_in "$REPO" "$@"; }

slots() { CS="$FAKE/.claude/skills"; AS="$FAKE/.agents/skills"; CA="$FAKE/.claude/agents"; XA="$FAKE/.codex/agents"; }

# ── 자산 없음 ──────────────────────────────────────────────────────────────────
section "자산이 없으면 홈에 아무것도 만들지 않는다"
new_repo; new_home; run --
check "exit 0" rc_is 0
check "홈이 비어 있다" empty_dir "$FAKE"

# ── 기본 배포 ──────────────────────────────────────────────────────────────────
section "네 슬롯에 링크를 건다"
new_repo; mk_skill alpha; mk_agent_md beta; mk_agent_toml beta; mk_agent_md gamma; mk_agent_toml delta
new_home; slots; run --
check "exit 0" rc_is 0
check "Claude 스킬" linked "$CS/alpha" "$REPO/llm/skills/alpha"
check "Codex 스킬(~/.agents)" linked "$AS/alpha" "$REPO/llm/skills/alpha"
check "Claude 에이전트 .md" linked "$CA/beta.md" "$REPO/llm/agents/beta.md"
check "Codex 에이전트 .toml" linked "$XA/beta.toml" "$REPO/llm/agents/beta.toml"
check ".md 만 있으면 Codex 에 없다" absent "$XA/gamma.md"
check ".toml 만 있으면 Claude 에 없다" absent "$CA/delta.toml"
check ".toml 만 있어도 Codex 에 간다" linked "$XA/delta.toml" "$REPO/llm/agents/delta.toml"
check ".gitkeep 은 배포하지 않는다" absent "$CS/.gitkeep"
check "링크는 절대 경로" sh -c 'case "$(readlink "$1")" in /*) exit 0;; esac; exit 1' _ "$CS/alpha"

section "다시 돌려도 바뀌는 것이 없다"
run --
check "exit 0" rc_is 0
check "'그대로' 보고" says "그대로: alpha"
check "새로 연결하지 않음" sh -c '! printf "%s" "$1" | grep -q "연결:"' _ "$OUT"

section "dry-run 은 아무것도 쓰지 않는다"
new_home; run -- --dry-run
check "exit 0" rc_is 0
check "계획은 보여 준다" says "연결: alpha"
check "홈이 비어 있다" empty_dir "$FAKE"

section "CLAUDE_CONFIG_DIR·CODEX_HOME 을 따른다"
new_home; run CLAUDE_CONFIG_DIR="$FAKE/cc" CODEX_HOME="$FAKE/cx" --
check "exit 0" rc_is 0
check "Claude 스킬은 CLAUDE_CONFIG_DIR 아래" linked "$FAKE/cc/skills/alpha" "$REPO/llm/skills/alpha"
check "Codex 에이전트는 CODEX_HOME 아래" linked "$FAKE/cx/agents/beta.toml" "$REPO/llm/agents/beta.toml"
check "기본 ~/.claude 는 만들지 않음" absent "$FAKE/.claude"
check "Codex 스킬은 여전히 ~/.agents" linked "$FAKE/.agents/skills/alpha" "$REPO/llm/skills/alpha"

# ── 남의 항목 ──────────────────────────────────────────────────────────────────
section "이름이 겹치는 남의 항목은 건드리지 않고 충돌로 센다"
new_home; slots
mkdir -p "$CS/alpha" "$AS" "$TMP/other/alpha"; echo keep > "$CS/alpha/mine.txt"
ln -s "$TMP/other/alpha" "$AS/alpha"
run --
check "exit 3" rc_is 3
check "실체 디렉터리 보존" [ -f "$CS/alpha/mine.txt" ]
check "남의 링크 보존" linked "$AS/alpha" "$TMP/other/alpha"
check "충돌 보고" says "충돌(건드리지 않음): alpha"
check "나머지는 반영" linked "$CA/beta.md" "$REPO/llm/agents/beta.md"

section "끊긴 링크는 같은 이름이면 바꿔 건다"
new_home; slots; mkdir -p "$CS"; ln -s "$TMP/gone/alpha" "$CS/alpha"
run --
check "exit 0" rc_is 0
check "우리 링크로 교체" linked "$CS/alpha" "$REPO/llm/skills/alpha"

section "슬롯 자체가 링크면 그 슬롯을 통째로 건너뛴다"
new_home; slots; mkdir -p "$TMP/elsewhere$N" "$FAKE/.claude"; ln -s "$TMP/elsewhere$N" "$CS"
run --
check "exit 3" rc_is 3
check "링크 너머에 쓰지 않음" empty_dir "$TMP/elsewhere$N"
check "다른 슬롯은 반영" linked "$AS/alpha" "$REPO/llm/skills/alpha"

section "원본에서 빠진 우리 링크만 지운다"
new_home; slots; mkdir -p "$AS"
ln -s "$TMP/org/org-skill" "$AS/org-skill"          # 남의 링크(끊김)
ln -s "$TMP/other/alpha" "$AS/foreign-live"; mkdir -p "$TMP/other/alpha"  # 남의 링크(살아 있음)
mk_skill omega; run --
check "omega 배포" linked "$CS/omega" "$REPO/llm/skills/omega"
rm -rf "$REPO/llm/skills/omega"; run --
check "exit 0" rc_is 0
check "Claude 쪽 omega 정리" absent "$CS/omega"
check "Codex 쪽 omega 정리" absent "$AS/omega"
check "정리 보고" says "정리: omega"
check "남의 끊긴 링크는 그대로" [ -L "$AS/org-skill" ]
check "남의 살아 있는 링크는 그대로" linked "$AS/foreign-live" "$TMP/other/alpha"
check "남은 자산은 그대로" linked "$CS/alpha" "$REPO/llm/skills/alpha"

section "에이전트를 지우면 .md·.toml 링크가 각각 정리된다"
mv "$REPO/llm/agents/beta.toml" "$TMP/beta.toml.bak"; run --
check "Codex 쪽 beta 정리" absent "$XA/beta.toml"
check "Claude 쪽 beta 는 유지" linked "$CA/beta.md" "$REPO/llm/agents/beta.md"
mv "$TMP/beta.toml.bak" "$REPO/llm/agents/beta.toml"

# ── 경로 철자 ──────────────────────────────────────────────────────────────────
section "대소문자만 다른 경로로 걸어도 우리 링크로 본다(대소문자 무시 파일시스템)"
CASE_DIR="$(printf '%s' "$REPO" | tr '[:lower:]' '[:upper:]')"
if [ -d "$CASE_DIR" ] && [ "$CASE_DIR" != "$REPO" ]; then
  new_home; slots
  set +e; OUT="$(env HOME="$FAKE" "$BASH_BIN" "$CASE_DIR/llm/install.sh" 2>&1)"; RC=$?; set -e
  check "다른 철자로 배포 exit 0" rc_is 0
  run --
  check "원래 철자로 다시 돌려도 충돌 없음" rc_is 0
  mk_skill sigma; run --; rm -rf "$REPO/llm/skills/sigma"
  set +e; OUT="$(env HOME="$FAKE" "$BASH_BIN" "$CASE_DIR/llm/install.sh" 2>&1)"; RC=$?; set -e
  check "다른 철자 실행에서도 정리" absent "$CS/sigma"
else
  SKIP=$((SKIP + 3)); echo "  SKIP: 대소문자를 구분하는 파일시스템"
fi

# ── worktree 가드 ──────────────────────────────────────────────────────────────
section "worktree 에서는 실제 배포를 막고, dry-run 은 허용한다"
commit
WT="$TMP/wt$N"; git -C "$REPO" worktree add -q -b "wt$N" "$WT"
new_home; run_in "$WT" --
check "exit 4" rc_is 4
check "홈이 비어 있다" empty_dir "$FAKE"
check "메인에서 pull 하라고 안내" says "pull --ff-only"
check "메인의 install.sh 경로 안내" says "/llm/install.sh'"
run_in "$WT" -- --dry-run
check "dry-run 은 exit 0" rc_is 0
check "dry-run 도 홈을 비워 둔다" empty_dir "$FAKE"
check "worktree 미리보기라고 밝힌다" says "worktree 미리보기"
# 첫 배포 뒤의 평상 상태: 링크는 메인을 가리킨다. 미리보기가 그것을 내 링크로 봐야 한다.
new_home; slots; run --
rm "$WT/llm/agents/gamma.md"
run_in "$WT" -- --dry-run
check "배포 뒤 worktree dry-run exit 0" rc_is 0
check "메인을 가리키는 내 링크는 그대로" says "그대로: alpha"
check "worktree 에서 지운 자산은 정리 예정" says "정리: gamma.md"
check "충돌로 보지 않는다" sh -c '! printf "%s" "$1" | grep -q "충돌"' _ "$OUT"
check "dry-run 이라 링크는 그대로" linked "$CA/gamma.md" "$REPO/llm/agents/gamma.md"

section "git 저장소가 아닌 사본에서도 배포한다"
COPY="$TMP/copy$N"; mkdir -p "$COPY"; cp -R "$REPO/llm" "$COPY/llm"
new_home; run_in "$COPY" --
check "exit 0" rc_is 0
check "사본을 가리킨다" linked "$FAKE/.claude/skills/alpha" "$COPY/llm/skills/alpha"

# ── 검사 ───────────────────────────────────────────────────────────────────────
# 각 경우: 유효한 자산 하나와 함께 틀린 자산 하나를 넣고, exit 5 와 빈 홈(아무것도 안 씀)을 본다.
expect_reject() {
  local desc="$1" needle="$2"
  new_home; run --
  check "$desc: exit 5" rc_is 5
  check "$desc: 아무것도 쓰지 않음" empty_dir "$FAKE"
  check "$desc: 사유 '$needle'" says "$needle"
}
fresh() { new_repo; mk_skill alpha; }
skill_md() { mkdir -p "$REPO/llm/skills/$1"; printf -- "$2" > "$REPO/llm/skills/$1/SKILL.md"; }

section "스킬 검사"
fresh; skill_md bad '---\nname: other\ndescription: x\n---\n';              expect_reject "name 불일치" "name 'other'"
fresh; skill_md bad '---\nname: bad\n---\n';                                expect_reject "description 없음" "description 이 없거나"
fresh; skill_md bad '---\nname: bad\ndescription: ""\n---\n';               expect_reject "빈 description" "description 이 없거나"
fresh; skill_md bad '---\nname: bad\ndescription: ~\n---\n';                expect_reject "null description" "description 이 없거나"
fresh; skill_md bad '# 제목\n\n본문\n';                                      expect_reject "frontmatter 없음" "frontmatter 없음"
fresh; skill_md bad '---\nname: bad\ndescription: x\n';                     expect_reject "닫히지 않음" "닫는 --- 가 없음"
fresh; skill_md bad '\357\273\277---\nname: bad\ndescription: x\n---\n';    expect_reject "BOM" "BOM"
fresh; skill_md Bad '---\nname: Bad\ndescription: x\n---\n';                expect_reject "대문자 이름" "소문자·숫자·하이픈"
fresh; skill_md a--b '---\nname: a--b\ndescription: x\n---\n';              expect_reject "연속 하이픈" "소문자·숫자·하이픈"
fresh; skill_md -lead '---\nname: -lead\ndescription: x\n---\n';            expect_reject "앞 하이픈" "소문자·숫자·하이픈"
fresh; skill_md trail- '---\nname: trail-\ndescription: x\n---\n';          expect_reject "뒤 하이픈" "소문자·숫자·하이픈"
L65=$(printf 'a%.0s' $(seq 65)); fresh; skill_md "$L65" "---\nname: $L65\ndescription: x\n---\n"; expect_reject "65자" "64자 이하"
fresh; skill_md noname '---\ndescription: x\n---\n';                        expect_reject "name 없음" "name 없음"
fresh; mkdir -p "$REPO/llm/skills/nofile";                                  expect_reject "SKILL.md 없음" "SKILL.md 없음"
fresh; echo x > "$REPO/llm/skills/stray.md";                                expect_reject "skills/ 의 파일" "스킬 디렉터리(실체)만"
fresh; mkdir -p "$TMP/ext$N"; ln -s "$TMP/ext$N" "$REPO/llm/skills/linked"; expect_reject "skills/ 의 링크" "스킬 디렉터리(실체)만"

section "에이전트 검사"
agent() { printf -- "$2" > "$REPO/llm/agents/$1"; }
fresh; agent x.md '---\nname: y\ndescription: d\n---\n';                     expect_reject ".md name 불일치" "name 'y'"
fresh; agent x.md '---\nname: x\n---\n';                                     expect_reject ".md description 없음" "description 이 없거나"
fresh; agent x.toml 'name = "x"\ndescription = "d"\ndeveloper_instructions = "p"\ntools = ["Read"]\n'; expect_reject "허용 밖 키" "허용 밖 키 'tools'"
fresh; agent x.toml 'name = "x"\ndescription = "d"\ndeveloper_instructions = "p"\n[features]\na = 1\n'; expect_reject "테이블" "[테이블]"
fresh; agent x.toml 'name = "x"\ndescription = "d"\n';                       expect_reject "developer_instructions 없음" "developer_instructions 이 없거나"
fresh; agent x.toml 'name = "x"\ndescription = ""\ndeveloper_instructions = "p"\n'; expect_reject "빈 description" "description 이 없거나"
fresh; agent x.toml 'name = "y"\ndescription = "d"\ndeveloper_instructions = "p"\n'; expect_reject ".toml name 불일치" "name 'y'"
fresh; agent x.toml 'name = x\ndescription = "d"\ndeveloper_instructions = "p"\n'; expect_reject "따옴표 없는 name" "문자열로"
fresh; agent x.toml '"name" = "x"\n';                                        expect_reject "읽지 못하는 줄" "번째 줄을 읽지 못함"
fresh; agent x.yaml 'name: x\n';                                             expect_reject "다른 확장자" ".md(Claude)·.toml(Codex) 만"
fresh; mkdir -p "$REPO/llm/agents/sub";                                      expect_reject "하위 디렉터리" "파일(실체)만"

fresh; agent x.toml 'name = "x"\ndescription = "d"\ndeveloper_instructions = "p"\nsandbox_mode = "readonly"\n'; expect_reject "sandbox_mode 값" "sandbox_mode 값 'readonly'"
fresh; agent x.toml 'name = "x"\ndescription = "d"\ndeveloper_instructions = "p"\napproval_policy = "always"\n'; expect_reject "approval_policy 값" "approval_policy 값 'always'"

section "통과해야 하는 형식"
fresh; agent ro.toml 'name = "ro"\ndescription = "d"\ndeveloper_instructions = "p"\nsandbox_mode = "read-only"\napproval_policy = "never"\n'
new_home; run --
check "sandbox_mode·approval_policy(받는 값): exit 0" rc_is 0
fresh; agent ok.toml "name = 'ok'\ndescription = '''여러\n줄'''\ndeveloper_instructions = '''\n본문\n'''\nmodel_reasoning_effort = \"high\"\n# 주석\n"
new_home; run --
check "작은따옴표·여러 줄 문자열·주석: exit 0" rc_is 0
fresh; skill_md quoted "---\nname: 'quoted'\ndescription: |\n  여러 줄\n  설명\n---\n"
new_home; run --
check "따옴표 name·블록 description: exit 0" rc_is 0
fresh; skill_md crlf '---\r\nname: crlf\r\ndescription: x\r\n---\r\n'
new_home; run --
check "CRLF 줄끝: exit 0" rc_is 0

section "사용법"
new_home; run -- --nope
check "모르는 인자 exit 2" rc_is 2
check "홈이 비어 있다" empty_dir "$FAKE"

section "이 저장소의 실제 llm/ 도 검사를 통과한다(dry-run)"
FAKE="$TMP/home-real"; mkdir -p "$FAKE"
set +e; OUT="$(env HOME="$FAKE" "$BASH_BIN" "$INSTALL" --dry-run 2>&1)"; RC=$?; set -e
check "exit 0" rc_is 0
check "홈이 비어 있다" empty_dir "$FAKE"

section "실제 홈은 바뀌지 않았다"
check "실제 슬롯 목록 그대로" [ "$BEFORE" = "$(snapshot)" ]

echo
echo "PASS $PASS · FAIL $FAIL · SKIP $SKIP"
[ "$FAIL" = 0 ]

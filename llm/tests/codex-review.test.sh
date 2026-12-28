#!/usr/bin/env bash
# llm/skills/codex-review/run.sh 테스트 — 가짜 codex 와 임시 git 저장소만 쓴다. 네트워크를 쓰지 않는다.
# macOS 기본 /bin/bash(3.2)로 돌린다: bash llm/tests/codex-review.test.sh
set -euo pipefail
unset CDPATH   # 있으면 상대 경로 cd 가 경로를 출력해 아래 경로 계산이 깨진다
# 훅 안에서 돌리면 GIT_DIR 가 상속된다. 지우지 않으면 임시 저장소의 커밋이 실제 저장소에 들어간다.
GIT_VARS="$(git rev-parse --local-env-vars)"; unset $GIT_VARS   # 대입을 나눠야 조회 실패에서 멈춘다
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1   # 사용자의 전역 훅·커밋 서명이 끼어들지 않게

HERE="$(cd -P "$(dirname "$0")" && pwd -P)"
SKILL="$(cd -P "$HERE/../skills/codex-review" && pwd -P)"
BASH_BIN="${BASH_BIN:-/bin/bash}"
TMP="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/codex-review-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
check() {
  local desc="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$desc"; fi
}
rc_is() { [ "$RC" = "$1" ]; }
out_is() { [ "$OUT" = "$1" ]; }
err_says() { grep -qF -- "$1" "$TMP/err"; }
err_silent() { ! grep -qF -- "$1" "$TMP/err"; }
args_are() { [ "$(sed "s#^$TMP/runs/.*/result.json\$#RESULT#" "$TMP/args" | tr '\n' ' ')" = "$1 " ]; }
stopped() { [ "$RC" = 2 ] && [ -z "$OUT" ] && [ ! -e "$TMP/args" ]; }   # Codex 를 부르기 전에 멈췄다

# 가짜 codex: 받은 인자와 지시문을 남기고 FAKE_* 대로 끝낸다.
mkdir "$TMP/bin" "$TMP/runs"
cat > "$TMP/bin/codex" <<'FAKE'
#!/bin/bash
printf '%s\n' "$@" > "$FAKE_DIR/args"
cat > "$FAKE_DIR/stdin"
while [ $# -gt 0 ]; do [ "$1" = -o ] && result="$2"; shift; done
eval "${FAKE_CMD:-}"
echo '{"type":"turn.started"}'
printf '{"type":"turn.%s","note":"%s"}\n' "${FAKE_TURN:-completed}" "${FAKE_NOTE:-}"
[ -z "${FAKE_RESULT:-}" ] || printf '%s' "$FAKE_RESULT" > "$result"
exit "${FAKE_RC:-0}"
FAKE
chmod +x "$TMP/bin/codex"

REPO="$TMP/repo"; mkdir "$REPO"
g() { git -C "$REPO" -c user.name=test -c user.email=test@example.invalid "$@"; }
g init -q; echo a > "$REPO/a"; g add a; g commit -qm base; g tag base
echo b > "$REPO/a"; g commit -qam change
BASE="$(g rev-parse base)"; HEAD_SHA="$(g rev-parse HEAD)"
BRIEF="$TMP/brief.md"; printf '# 불변 조건\n1. 브리프 본문\n' > "$BRIEF"
EMPTY='{"findings":[],"not_reviewed":[]}'

# run [VAR=값...] -- <run.sh 인자...>
run() {
  local vars; vars=(X=)
  while [ "$1" != -- ]; do vars+=("$1"); shift; done; shift
  rm -f "$TMP/args" "$TMP/stdin"
  RC=0
  OUT="$(cd "$REPO" && env PATH="$TMP/bin:$PATH" TMPDIR="$TMP/runs" FAKE_DIR="$TMP" "${vars[@]}" \
    "$BASH_BIN" "${RUN:-$SKILL/run.sh}" "$@" 2> "$TMP/err")" || RC=$?
}
OPTS="exec -C $REPO -s read-only --output-schema $SKILL/schema.json -o RESULT --json"

echo "· 성공"
run FAKE_RESULT="$EMPTY" -- "$BRIEF" base
check "exit 0" rc_is 0
check "결과 JSON 만 표준 출력에 나온다" out_is "$EMPTY"
check "호출 인자" args_are "$OPTS --effort xhigh -"
{ cat "$SKILL/prompt.md"; printf '\n# 대상\n`git diff %s...%s`\n\n' "$BASE" "$HEAD_SHA"; cat "$BRIEF"; } > "$TMP/want"
check "지시문 = 고정 지시문 + 대상 + 브리프" cmp -s "$TMP/want" "$TMP/stdin"
check "바뀐 것이 없으면 경고하지 않는다" err_silent "작업 트리가"
run FAKE_RESULT="$EMPTY" -- "$BRIEF" base -m some-model --effort low
check "뒤에 붙인 옵션을 넘기고 기본 effort 를 겹쳐 쓰지 않는다" args_are "$OPTS -m some-model --effort low -"

echo "· 심링크·CDPATH"
ln -s "$SKILL" "$TMP/link"; RUN="$TMP/link/run.sh"
run FAKE_RESULT="$EMPTY" -- "$BRIEF" base
check "심링크로 불러도 된다" rc_is 0
ln -s "$SKILL" "$REPO/.git/skill"; RUN=".git/skill/run.sh"
run FAKE_RESULT="$EMPTY" CDPATH=. -- "$BRIEF" base
check "CDPATH 가 있어도 상대 경로로 부를 수 있다" rc_is 0
RUN=""

echo "· Codex 실패를 버그 없음으로 넘기지 않는다"
failed() { [ "$RC" = 1 ] && [ -z "$OUT" ]; }
run FAKE_RC=1 FAKE_RESULT="$EMPTY" -- "$BRIEF" base;              check "비정상 종료" failed
run FAKE_TURN=failed FAKE_NOTE=blocked FAKE_RESULT="$EMPTY" -- "$BRIEF" base
check "실패한 턴" failed
check "원인을 보여 준다" err_says blocked
run -- "$BRIEF" base;                                             check "결과 없음" failed
run FAKE_RESULT='{"findings":[' -- "$BRIEF" base;                 check "잘린 JSON" failed
run FAKE_RESULT='{"findings":[]}' -- "$BRIEF" base;               check "필드 누락" failed
run FAKE_RESULT="$EMPTY$EMPTY" -- "$BRIEF" base;                  check "JSON 두 개" failed

echo "· 리뷰 중에 작업 트리가 바뀌면 알린다"
run FAKE_RESULT="$EMPTY" FAKE_CMD="git -C '$REPO' checkout -q --detach base" -- "$BRIEF" base
check "옮겨 간 HEAD" err_says "작업 트리가"
g checkout -q --detach "$HEAD_SHA"
run FAKE_RESULT="$EMPTY" FAKE_CMD="touch '$REPO/new'" -- "$BRIEF" base
check "새 파일" err_says "작업 트리가"
check "결과는 그대로 준다" out_is "$EMPTY"

echo "· 실행 전 검사 — Codex 를 부르지 않는다"
run -- "$BRIEF" base;             check "추적하지 않는 파일" stopped
g config status.showUntrackedFiles no
run -- "$BRIEF" base;             check "설정으로 숨긴 파일" stopped
g config --unset status.showUntrackedFiles; rm "$REPO/new"
cp "$REPO/.git/index" "$TMP/index"; echo broken > "$REPO/.git/index"
run -- "$BRIEF" base;             check "git status 실패" stopped
cp "$TMP/index" "$REPO/.git/index"
run -- "$TMP/none.md" base;       check "브리프 없음" stopped
run -- "$BRIEF" nope;             check "없는 ref" stopped
run -- "$BRIEF" HEAD;             check "변경 없음" stopped
run -- "$BRIEF";                  check "인자 부족" stopped

echo
echo "PASS $PASS · FAIL $FAIL"
[ "$FAIL" = 0 ]

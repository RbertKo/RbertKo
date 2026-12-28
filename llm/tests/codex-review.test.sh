#!/usr/bin/env bash
# llm/skills/codex-review/run.sh 테스트 — 가짜 codex 와 임시 git 저장소만 쓴다. 네트워크를 쓰지 않는다.
# macOS 기본 /bin/bash(3.2)로 돌린다: bash llm/tests/codex-review.test.sh
set -euo pipefail

HERE="$(cd -P "$(dirname "$0")" && pwd -P)"
SKILL="$HERE/../skills/codex-review"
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
file_says() { grep -qF -- "$2" "$1"; }
not_called() { [ ! -e "$TMP/args" ]; }

# 가짜 codex: 받은 인자와 지시문을 남기고 FAKE_* 대로 끝낸다.
mkdir "$TMP/bin" "$TMP/runs"
cat > "$TMP/bin/codex" <<'FAKE'
#!/bin/bash
printf '%s\n' "$@" > "$FAKE_DIR/args"
cat > "$FAKE_DIR/stdin"
[ -z "${FAKE_TOUCH:-}" ] || : > "$FAKE_TOUCH"
while [ $# -gt 0 ]; do [ "$1" = -o ] && result="$2"; shift; done
[ -z "${FAKE_ERROR:-}" ] || printf '{"type":"error","message":"%s"}\n' "$FAKE_ERROR"
[ -z "${FAKE_RESULT:-}" ] || printf '%s' "$FAKE_RESULT" > "$result"
exit "${FAKE_RC:-0}"
FAKE
chmod +x "$TMP/bin/codex"

REPO="$TMP/repo"; mkdir "$REPO"
g() { git -C "$REPO" -c user.name=test -c user.email=test@example.invalid "$@"; }
g init -q; echo a > "$REPO/a"; g add a; g commit -qm base; g branch base
BASE="$(g rev-parse HEAD)"
echo b > "$REPO/a"; g commit -qam change
HEAD_SHA="$(g rev-parse HEAD)"
printf '# 불변 조건\n1. 브리프 본문\n' > "$TMP/brief.md"
EMPTY='{"findings":[],"not_reviewed":[]}'

# run [VAR=값...] -- <run.sh 인자...>
run() {
  local vars; vars=(X=)
  while [ "$1" != -- ]; do vars+=("$1"); shift; done; shift
  rm -f "$TMP/args" "$TMP/stdin"
  RC=0
  OUT="$(cd "$REPO" && env PATH="$TMP/bin:$PATH" TMPDIR="$TMP/runs" FAKE_DIR="$TMP" "${vars[@]}" \
    "$BASH_BIN" "$SKILL/run.sh" "$@" 2> "$TMP/err")" || RC=$?
}

echo "· 성공"
run FAKE_RESULT="$EMPTY" -- "$TMP/brief.md" base
check "exit 0" rc_is 0
check "결과 JSON 만 표준 출력에 나온다" out_is "$EMPTY"
check "고정 지시문이 들어간다" file_says "$TMP/stdin" "$(head -1 "$SKILL/prompt.md")"
check "대상 diff 가 SHA 로 들어간다" file_says "$TMP/stdin" "git diff $BASE...$HEAD_SHA"
check "브리프가 들어간다" file_says "$TMP/stdin" "브리프 본문"
check "읽기 전용" file_says "$TMP/args" "read-only"
check "기본 effort" file_says "$TMP/args" "xhigh"

echo "· 옵션 전달"
run FAKE_RESULT="$EMPTY" -- "$TMP/brief.md" base -m some-model --effort low
check "모델" file_says "$TMP/args" "some-model"
check "effort 를 지정하면 기본값을 붙이지 않는다" [ "$(grep -c -- '^--effort' "$TMP/args")" = 1 ]

echo "· Codex 실패를 버그 없음으로 넘기지 않는다"
run FAKE_RC=1 FAKE_ERROR=blocked -- "$TMP/brief.md" base
check "비정상 종료 exit 1" rc_is 1
check "원인을 보여 준다" err_says blocked
check "표준 출력이 비어 있다" out_is ""
run FAKE_ERROR=blocked -- "$TMP/brief.md" base
check "정상 종료라도 결과가 없으면 exit 1" rc_is 1

echo "· 리뷰 중에 작업 트리가 바뀌면 알린다"
run FAKE_RESULT="$EMPTY" FAKE_TOUCH="$REPO/new" -- "$TMP/brief.md" base
check "exit 0" rc_is 0
check "경고" err_says "작업 트리가 바뀜"

echo "· 실행 전 검사 — Codex 를 부르지 않는다"
run -- "$TMP/brief.md" base
check "추적하지 않는 파일이 있으면 exit 2" rc_is 2
check "부르지 않음" not_called
rm "$REPO/new"
run -- "$TMP/none.md" base;      check "브리프 없음 exit 2" rc_is 2; check "부르지 않음" not_called
run -- "$TMP/brief.md" nope;     check "없는 ref exit 2" rc_is 2;    check "부르지 않음" not_called
run -- "$TMP/brief.md" HEAD;     check "변경 없음 exit 2" rc_is 2;   check "부르지 않음" not_called
run -- "$TMP/brief.md";          check "인자 부족 exit 2" rc_is 2;   check "부르지 않음" not_called

echo
echo "PASS $PASS · FAIL $FAIL"
[ "$FAIL" = 0 ]

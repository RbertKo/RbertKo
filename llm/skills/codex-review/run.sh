#!/usr/bin/env bash
# 커밋된 변경의 정확성 리뷰를 Codex 에 맡긴다. 리뷰할 worktree 안에서 실행한다.
# usage: run.sh <브리프 파일> <base ref> [codex exec 옵션...]
# exit: 0 성공(결과 JSON 출력) · 1 Codex 실패 · 2 실행 전 검사 실패
set -euo pipefail
unset CDPATH   # 있으면 상대 경로 cd 가 경로를 출력해 SKILL_DIR 가 두 줄이 된다

SKILL_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
die() { printf 'codex-review: %s\n' "$1" >&2; exit "${2:-2}"; }

[ $# -ge 2 ] || die "usage: run.sh <브리프 파일> <base ref> [codex exec 옵션...]"
brief="$1"; base_ref="$2"; shift 2
for cmd in codex jq; do command -v "$cmd" > /dev/null || die "$cmd 가 없음"; done
[ -f "$brief" ] && [ -s "$brief" ] || die "브리프가 없거나 비었음: $brief"
root="$(git rev-parse --show-toplevel)" || die "git 저장소가 아님"
base="$(git rev-parse --verify -q "$base_ref^{commit}")" || die "없는 ref: $base_ref"
head="$(git rev-parse HEAD)"

# Codex 는 작업 트리를 읽는다. 커밋하지 않은 변경이 있으면 diff 와 읽는 코드가 어긋난다.
# 저장소 설정(status.showUntrackedFiles·submodule.*.ignore)이 숨기는 변경도 본다.
changes() { git -C "$root" status --porcelain --untracked-files=normal --ignore-submodules=none; }
dirty="$(changes)" || die "git status 실패"
[ -z "$dirty" ] || die "커밋하지 않은 변경이 있음"
rc=0; git -C "$root" diff --quiet "$base...$head" || rc=$?
case "$rc" in
  0) die "$base_ref 와 다른 점이 없음" ;;
  1) ;;
  *) die "diff 를 만들 수 없음: $base_ref...HEAD" ;;
esac

case " $* " in *" --effort"*) ;; *) set -- --effort xhigh "$@" ;; esac

out="$(mktemp -d "${TMPDIR:-/tmp}/codex-review.XXXXXX")"; out="$(cd -P "$out" && pwd -P)"
{
  cat "$SKILL_DIR/prompt.md"
  printf '\n# 대상\n`git diff %s...%s`\n\n' "$base" "$head"
  cat "$brief"
} > "$out/prompt.md"
printf 'codex-review: 기록 %s\n' "$out" >&2

rc=0
codex exec -C "$root" -s read-only --output-schema "$SKILL_DIR/schema.json" \
  -o "$out/result.json" --json "$@" - \
  < "$out/prompt.md" > "$out/events.jsonl" 2> "$out/stderr.log" || rc=$?

# 마지막 턴이 끝났고 결과가 스키마의 두 목록을 가진 JSON 하나일 때만 성공이다.
completed() {
  [ "$rc" = 0 ] &&
    [ "$(jq -rs '[.[].type | select(startswith("turn."))] | last' "$out/events.jsonl")" = turn.completed ] &&
    jq -es 'length == 1 and (.[0] | (.findings | type) == "array" and (.not_reviewed | type) == "array")' \
      "$out/result.json" > /dev/null
}
if ! completed 2> /dev/null; then
  grep -E '"type":"(error|turn\.failed)"' "$out/events.jsonl" >&2 || true
  tail -n 20 "$out/stderr.log" >&2
  die "Codex 리뷰 실패(codex exit $rc). '버그 없음'으로 읽지 말 것" 1
fi
# HEAD 를 나중에 읽는다. 먼저 읽으면 두 조회 사이에 커밋된 변경을 놓친다.
after="$(changes && git -C "$root" rev-parse HEAD)" || after="조회 실패"
[ "$after" = "$head" ] ||
  printf 'codex-review: 리뷰 중에 작업 트리가 바뀌었거나 확인하지 못함. 일부 지적이 %s 와 다를 수 있음\n' "$head" >&2
cat "$out/result.json"

#!/usr/bin/env bash
# 커밋된 변경의 정확성 리뷰를 Codex 에 맡긴다. 리뷰할 worktree 안에서 실행한다.
# usage: run.sh <브리프 파일> <base ref> [codex exec 옵션...]
# exit: 0 성공(결과 JSON 출력) · 1 Codex 실패 · 2 실행 전 검사 실패
set -euo pipefail

SKILL_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
die() { printf 'codex-review: %s\n' "$1" >&2; exit "${2:-2}"; }

[ $# -ge 2 ] || die "usage: run.sh <브리프 파일> <base ref> [codex exec 옵션...]"
brief="$1"; base_ref="$2"; shift 2
[ -f "$brief" ] && [ -s "$brief" ] || die "브리프가 없거나 비었음: $brief"
root="$(git rev-parse --show-toplevel)" || die "git 저장소가 아님"
base="$(git rev-parse --verify -q "$base_ref^{commit}")" || die "없는 ref: $base_ref"
head="$(git rev-parse HEAD)"

# Codex 는 작업 트리를 읽는다. 커밋하지 않은 변경이 있으면 diff 와 읽는 코드가 어긋난다.
[ -z "$(git -C "$root" status --porcelain)" ] || die "커밋하지 않은 변경이 있음"
rc=0; git -C "$root" diff --quiet "$base...$head" || rc=$?
case "$rc" in
  0) die "$base_ref 와 다른 점이 없음" ;;
  1) ;;
  *) die "diff 를 만들 수 없음: $base_ref...HEAD" ;;
esac

case " $* " in *" --effort"*) ;; *) set -- --effort xhigh "$@" ;; esac

out="$(mktemp -d "${TMPDIR:-/tmp}/codex-review.XXXXXX")"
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

if [ "$rc" != 0 ] || [ ! -s "$out/result.json" ]; then
  grep -E '"type":"(error|turn\.failed)"' "$out/events.jsonl" >&2 || true
  tail -n 20 "$out/stderr.log" >&2
  die "Codex 실패(exit $rc). 결과 없음은 '버그 없음'이 아님" 1
fi
[ "$(git -C "$root" rev-parse HEAD)" = "$head" ] && [ -z "$(git -C "$root" status --porcelain)" ] ||
  printf 'codex-review: 리뷰 중에 작업 트리가 바뀜. 일부 지적이 %s 와 다를 수 있음\n' "$head" >&2
cat "$out/result.json"

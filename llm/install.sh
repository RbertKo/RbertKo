#!/usr/bin/env bash
# RbertKo/llm 의 개인 스킬·에이전트를 Claude Code·Codex 가 읽는 자리에 심링크로 건다.
#
# 착지점 (실측: Claude Code 2.1.339 · codex-cli 0.174.0)
#   skills/<name>/      → $CLAUDE_CONFIG_DIR/skills/<name>   (기본 ~/.claude)
#                       → ~/.agents/skills/<name>            (Codex 의 사용자 스킬 자리)
#   agents/<name>.md    → $CLAUDE_CONFIG_DIR/agents/<name>.md
#   agents/<name>.toml  → $CODEX_HOME/agents/<name>.toml      (기본 ~/.codex)
#
# 이 자리는 just-like-claude(회사 설정)·조직 링크와 함께 쓴다. 그래서 이 디렉터리를 가리키는
# 링크만 우리 것으로 보고 만들고·지운다. 이름이 겹치는 남의 항목은 건드리지 않고 충돌로 센다.
#
# 사용: llm/install.sh [--dry-run]
# 종료: 0 성공 · 2 사용법 · 3 충돌(나머지는 반영함) · 4 worktree 에서 실제 배포 시도 · 5 검사 실패(아무것도 안 씀)
set -euo pipefail
unset CDPATH   # 있으면 상대 경로 cd 가 경로를 출력해 LLM_DIR 가 두 줄이 된다

DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "알 수 없는 인자: $arg (사용: llm/install.sh [--dry-run])" >&2; exit 2 ;;
  esac
done

# 링크에 박히는 경로라 심링크를 푼 실제 경로를 쓴다.
LLM_DIR="$(cd -P "$(dirname "$0")" && pwd -P)"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
CODEX_DIR="${CODEX_HOME:-$HOME/.codex}"
AGENTS_DIR="$HOME/.agents"
NL=$'\n'
CONFLICTS=0
ERRORS=0
# 링크가 가리킬 원본. 보통은 이 디렉터리다. worktree 미리보기에서만 메인 체크아웃으로 바꾼다(아래).
DEPLOY_DIR="$LLM_DIR"

say() { printf '%s\n' "$*"; }
act() { [ "$DRY_RUN" = 1 ] || "$@"; }

say "RbertKo/llm 배포"
say "  원본   : $LLM_DIR"
say "  Claude : $CLAUDE_DIR"
say "  Codex  : $CODEX_DIR (에이전트) · $AGENTS_DIR (스킬)"
[ "$DRY_RUN" = 1 ] && say "  (dry-run — 실제로는 아무것도 바꾸지 않습니다)"
say ""

# ── worktree 가드 ───────────────────────────────────────────────────────────────
# 링크는 이 디렉터리를 가리킨다. worktree 에서 걸면 worktree 를 지우는 순간 모든 링크가 끊긴다.
# 경로 문자열이 아니라 -ef 로 비교한다 — macOS 는 대소문자·유니코드 정규화가 다른 철자도 같은 경로다.
GIT_DIRS="$(git -C "$LLM_DIR" rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null || true)"
if [ -n "$GIT_DIRS" ]; then
  git_dir="$(printf '%s\n' "$GIT_DIRS" | sed -n 1p)"
  common_dir="$(printf '%s\n' "$GIT_DIRS" | sed -n 2p)"
  if [ ! "$git_dir" -ef "$common_dir" ]; then
    main_dir="$(git -C "$LLM_DIR" worktree list --porcelain | sed -n '1s/^worktree //p')"
    prefix="$(git -C "$LLM_DIR" rev-parse --show-prefix)"
    if [ "$DRY_RUN" = 1 ]; then
      # 실제 배포는 메인 체크아웃에서 하고 링크도 그쪽을 가리킨다. 미리보기도 그 기준으로 판정해야
      # 이미 건 내 링크를 남의 것(충돌)으로 보지 않는다. 이름 목록은 이 worktree 의 내용을 쓴다.
      DEPLOY_DIR="$(cd -P "$main_dir/${prefix%/}" 2>/dev/null && pwd -P)" || DEPLOY_DIR="$LLM_DIR"
      say "  (worktree 미리보기 — 이 worktree 의 내용을 메인 체크아웃($DEPLOY_DIR)에서 배포한다고 보고 판정합니다)"
      say ""
    else
      say "✘ worktree 에서는 실제로 배포하지 않습니다 — worktree 를 지우면 링크가 모두 끊깁니다."
      say "  머지한 뒤 메인 체크아웃에서 실행하세요:"
      say "    git -C '$main_dir' pull --ff-only"
      say "    '$main_dir/${prefix}install.sh'"
      exit 4
    fi
  fi
fi

# ── 검사 ────────────────────────────────────────────────────────────────────────
# Codex 는 형식이 틀린 스킬·에이전트를 경고 없이 빼고, Claude 도 일부를 조용히 뺀다(실측).
# 쓰기 전에 흔한 실수만 막는다 — YAML·TOML 검증기가 아니다.
fail() { say "  ✘ 검사: ${1#"$LLM_DIR"/} — $2"; ERRORS=$((ERRORS + 1)); }

# 글자 범위(a-z)는 로캘에 따라 대문자를 포함할 수 있어 글자를 나열한다.
valid_name() {
  [ "${#1}" -le 64 ] || return 1
  case "$1" in ''|-*|*-|*--*|*[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;; esac
}

# frontmatter <파일> <키> — 첫 줄 --- 부터 다음 --- 까지에서 최상위 키의 값을 꺼낸다.
# 출력: ok:<값> · nokey · nofm(첫 줄이 --- 가 아님) · open(닫는 --- 없음)
frontmatter() {
  awk -v key="$2" '
    { sub(/\r$/, "") }
    NR == 1 { if ($0 != "---") { r = "nofm"; exit } next }
    $0 == "---" { closed = 1; exit }
    !found && index($0, key ":") == 1 { v = substr($0, length(key) + 2); found = 1 }
    END {
      if (NR == 0) r = "nofm"
      if (r != "") print r
      else if (!closed) print "open"
      else if (!found) print "nokey"
      else print "ok:" v
    }' "$1"
}

# YAML 한 줄 값: 앞뒤 공백, 감싼 따옴표, 따옴표 없는 값 뒤의 ' #주석' 을 뗀다. ~·null 은 빈 값이다.
clean() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  case "$v" in
    \"*\") v="${v#\"}"; v="${v%\"}" ;;
    \'*\') v="${v#\'}"; v="${v%\'}" ;;
    *) v="$(printf '%s' "$v" | sed -E 's/[[:space:]]+#.*$//')" ;;
  esac
  case "$v" in '~'|null|Null|NULL) v="" ;; esac
  printf '%s' "$v"
}

# check_frontmatter <파일> <기대 이름> — SKILL.md 와 Claude 에이전트 .md 공용.
check_frontmatter() {
  local file="$1" want="$2" r v
  if [ "$(head -c 3 "$file" | od -An -tx1 | tr -d ' \n')" = efbbbf ]; then
    fail "$file" "UTF-8 BOM — Codex 가 첫 줄을 --- 로 읽지 못해 뺀다(실측)"; return 0
  fi
  r="$(frontmatter "$file" name)"
  case "$r" in
    nofm) fail "$file" "첫 줄이 --- 가 아님 (frontmatter 없음)"; return 0 ;;
    open) fail "$file" "frontmatter 를 닫는 --- 가 없음"; return 0 ;;
    nokey) fail "$file" "name 없음" ;;
    *) v="$(clean "${r#ok:}")"
       [ "$v" = "$want" ] || fail "$file" "name '$v' 이 '$want' 와 다름 — 이름이 곧 호출명이다" ;;
  esac
  r="$(frontmatter "$file" description)"
  v=""; case "$r" in ok:*) v="$(clean "${r#ok:}")" ;; esac
  [ -n "$v" ] || fail "$file" "description 이 없거나 비었음 — 런타임이 조용히 뺀다(실측)"
  return 0
}

# Codex 에이전트 .toml 을 줄 단위로 읽는다. 여러 줄 문자열·배열 안은 건너뛴다.
# 출력: key <k> · val <k> y|n(값이 비었나) · name <값> · table · bad <줄 번호>
read -r -d '' TOML_AWK <<'AWK' || true
{ sub(/\r$/, "") }
ml != "" { if (index($0, ml)) ml = ""; next }
arr { if (index($0, "]")) arr = 0; next }
/^[ \t]*(#|$)/ { next }
/^[ \t]*\[/ { print "table"; next }
{
  if (!match($0, /^[ \t]*[A-Za-z0-9_-]+[ \t]*=[ \t]*/)) { print "bad " NR; next }
  k = $0; sub(/^[ \t]*/, "", k); sub(/[ \t]*=.*$/, "", k)
  v = substr($0, RLENGTH + 1)
  print "key " k
  q = substr(v, 1, 3)
  if (q == "\"\"\"" || q == "'''") {
    body = substr(v, 4)
    if (index(body, q)) print "val " k " " (substr(body, 1, index(body, q) - 1) ~ /[^ \t]/ ? "y" : "n")
    else { ml = q; print "val " k " y" }
    next
  }
  c = substr(v, 1, 1)
  if (c == "\"" || c == "'") {
    rest = substr(v, 2); e = index(rest, c); s = e ? substr(rest, 1, e - 1) : rest
    print "val " k " " (s ~ /[^ \t]/ ? "y" : "n")
    if (k == "name") print "name " s
    if (k == "sandbox_mode" || k == "approval_policy") print "enum " k " " s
    next
  }
  if (k == "sandbox_mode" || k == "approval_policy") print "enum " k " " v
  if (c == "[" && !index(v, "]")) arr = 1
  print "val " k " y"
}
AWK

# Codex 는 모르는 키(Claude 식 tools·color 등)가 하나라도 있으면 role 을 통째로 조용히 버린다(실측).
# 그래서 실측으로 받는다고 확인한 키만 허용한다. 다른 Codex 설정 키가 필요하면 codex debug prompt-input
# 의 'Available roles' 로 받는지 확인한 뒤 여기에 더한다.
TOML_KEYS=" name description developer_instructions model model_reasoning_effort model_reasoning_summary model_verbosity personality service_tier nickname_candidates sandbox_mode approval_policy "
# 이 둘은 값이 틀려도 role 을 조용히 버린다(실측: codex-cli 0.174.0). 받는 값만 허용한다.
SANDBOX_VALUES=" read-only workspace-write danger-full-access "
APPROVAL_VALUES=" untrusted on-failure on-request never "

check_toml() {
  local file="$1" want="$2" line have=" " named=0 req
  while IFS= read -r line; do
    case "$line" in
      table) fail "$file" "[테이블] — 이 검사가 안쪽을 읽지 못한다. 최상위 key = 값 만 쓴다" ;;
      bad\ *) fail "$file" "${line#bad }번째 줄을 읽지 못함 — 최상위 key = 값 으로 쓴다" ;;
      key\ *) case "$TOML_KEYS" in *" ${line#key } "*) ;;
                *) fail "$file" "허용 밖 키 '${line#key }' — Codex 가 모르는 키면 role 을 통째로 조용히 버린다(실측). 받는 키로 확인했으면 install.sh 의 TOML_KEYS 에 더한다" ;; esac ;;
      enum\ sandbox_mode\ *) case "$SANDBOX_VALUES" in *" ${line#enum sandbox_mode } "*) ;;
                *) fail "$file" "sandbox_mode 값 '${line#enum sandbox_mode }' — Codex 는 read-only·workspace-write·danger-full-access 밖이면 role 을 버린다(실측)" ;; esac ;;
      enum\ approval_policy\ *) case "$APPROVAL_VALUES" in *" ${line#enum approval_policy } "*) ;;
                *) fail "$file" "approval_policy 값 '${line#enum approval_policy }' — Codex 는 untrusted·on-failure·on-request·never 밖이면 role 을 버린다(실측)" ;; esac ;;
      val\ *\ y) req="${line#val }"; have="$have${req% y} " ;;
      name\ *) named=1
               [ "${line#name }" = "$want" ] || fail "$file" "name '${line#name }' 이 '$want' 와 다름 — 이름이 곧 호출명이다" ;;
    esac
  done <<< "$(awk "$TOML_AWK" "$file")"
  for req in name description developer_instructions; do
    case "$have" in *" $req "*) ;; *) fail "$file" "$req 이 없거나 비었음 (필수)" ;; esac
  done
  case "$have" in *" name "*) [ "$named" = 1 ] || fail "$file" "name 은 \"…\" 문자열로 쓴다" ;; esac
  return 0
}

SKILLS="$NL"; CLAUDE_AGENTS="$NL"; CODEX_AGENTS="$NL"

for path in "$LLM_DIR/skills"/*; do
  [ -e "$path" ] || [ -L "$path" ] || continue
  name="${path##*/}"
  if [ -L "$path" ] || [ ! -d "$path" ]; then
    fail "$path" "skills/ 에는 스킬 디렉터리(실체)만 둔다"; continue
  fi
  valid_name "$name" || fail "$path" "이름은 소문자·숫자·하이픈(앞뒤·연속 금지), 64자 이하 — 호출명이 된다"
  if [ -f "$path/SKILL.md" ]; then check_frontmatter "$path/SKILL.md" "$name"
  else fail "$path" "SKILL.md 없음"; fi
  SKILLS="$SKILLS$name$NL"
done

for path in "$LLM_DIR/agents"/*; do
  [ -e "$path" ] || [ -L "$path" ] || continue
  base="${path##*/}"
  if [ -L "$path" ] || [ ! -f "$path" ]; then
    fail "$path" "agents/ 에는 .md·.toml 파일(실체)만 둔다 — Codex 는 하위 디렉터리까지 읽는다"; continue
  fi
  case "$base" in
    *.md)   stem="${base%.md}";   check_frontmatter "$path" "$stem"; CLAUDE_AGENTS="$CLAUDE_AGENTS$base$NL" ;;
    *.toml) stem="${base%.toml}"; check_toml "$path" "$stem";        CODEX_AGENTS="$CODEX_AGENTS$base$NL" ;;
    *) fail "$path" "agents/ 에는 .md(Claude)·.toml(Codex) 만 둔다"; continue ;;
  esac
  valid_name "$stem" || fail "$path" "이름은 소문자·숫자·하이픈(앞뒤·연속 금지), 64자 이하 — 호출명이 된다"
done

if [ "$ERRORS" -gt 0 ]; then
  say ""
  say "검사 실패 ${ERRORS}건 — 아무것도 바꾸지 않았습니다."
  exit 5
fi

# ── 배포 ────────────────────────────────────────────────────────────────────────
# owned <항목> <원본 디렉터리> — 원본 디렉터리 바로 아래를 가리키는 링크면 우리 것이다.
owned() {
  local t
  [ -L "$1" ] || return 1
  t="$(readlink "$1")"
  case "$t" in /*) ;; *) t="$(dirname "$1")/$t" ;; esac
  [ "$(dirname "$t")" -ef "$2" ]
}

# link_set <제목> <원본 디렉터리> <슬롯> <이름 목록> — 걸고, 목록에서 빠진 우리 링크를 지운다.
link_set() {
  local title="$1" src="$2" slot="$3" names="$4" name target why entry
  say "[$title] $slot"
  if [ -L "$slot" ] || { [ -e "$slot" ] && [ ! -d "$slot" ]; }; then
    # 슬롯이 링크면 남의 디렉터리 안에 우리 링크를 써 넣게 된다.
    say "    ✘ 충돌: 슬롯이 실제 디렉터리가 아님(링크·파일) — 통째로 건너뜀"
    CONFLICTS=$((CONFLICTS + 1)); return 0
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    target="$slot/$name"
    if [ -L "$target" ] && [ "$target" -ef "$src/$name" ]; then say "    그대로: $name"; continue; fi
    if [ -e "$target" ] || [ -L "$target" ]; then
      # 우리 링크이거나 끊긴 링크(잃을 것이 없다)면 바꿔 건다. 그 밖은 남의 것이다.
      if owned "$target" "$src" || [ ! -e "$target" ]; then
        act rm -f "$target"
      else
        if [ -L "$target" ]; then why="다른 링크 → $(readlink "$target")"; else why="실체 파일·디렉터리"; fi
        say "    ✘ 충돌(건드리지 않음): $name — $why"
        CONFLICTS=$((CONFLICTS + 1)); continue
      fi
    fi
    act mkdir -p "$slot"
    act ln -s "$src/$name" "$target"
    say "    연결: $name"
  done <<< "$names"
  [ -d "$slot" ] || return 0
  for entry in "$slot"/*; do
    [ -L "$entry" ] || continue
    name="${entry##*/}"
    case "$names" in *"$NL$name$NL"*) continue ;; esac
    if owned "$entry" "$src"; then act rm -f "$entry"; say "    정리: $name (원본에서 빠짐)"; fi
  done
  return 0
}

link_set "스킬 → Claude"      "$DEPLOY_DIR/skills" "$CLAUDE_DIR/skills" "$SKILLS"
link_set "스킬 → Codex"       "$DEPLOY_DIR/skills" "$AGENTS_DIR/skills" "$SKILLS"
link_set "에이전트 → Claude"  "$DEPLOY_DIR/agents" "$CLAUDE_DIR/agents" "$CLAUDE_AGENTS"
link_set "에이전트 → Codex"   "$DEPLOY_DIR/agents" "$CODEX_DIR/agents"  "$CODEX_AGENTS"

say ""
if [ "$CONFLICTS" -gt 0 ]; then
  if [ "$DRY_RUN" = 1 ]; then
    say "충돌 ${CONFLICTS}건 — 위 '충돌' 줄을 확인하세요. 실제로 돌리면 남의 항목은 건드리지 않고 나머지만 반영합니다."
  else
    say "충돌 ${CONFLICTS}건 — 위 '충돌' 줄을 확인하세요. 남의 항목은 건드리지 않았고 나머지는 반영했습니다."
  fi
  say "(보통 우리 쪽 이름을 바꿉니다. 남의 항목이 필요 없으면 직접 치운 뒤 다시 실행합니다.)"
  exit 3
fi
if [ "$DRY_RUN" = 1 ]; then
  say "dry-run 끝 — 바뀐 것은 없습니다."
else
  say "완료. 링크라서 내용 수정은 바로 반영됩니다. 추가·삭제·이름 변경 뒤에는 다시 실행하세요."
fi

# llm/ — Claude Code·Codex 개인 자산

어느 회사·조직에 속하든 따라오는 **개인** 스킬·에이전트·플러그인을 여기서 관리한다.
회사용 설정(전역 CLAUDE.md·settings.json·회사 업무용 스킬)은 별도의 회사 설정 저장소 just-like-claude 가 맡는다.

> 이 저장소는 **공개**다. 회사·고객 정보, 시크릿, 내부 URL 을 넣지 않는다.

## 구조

| 경로 | 무엇 | 가는 곳 |
| --- | --- | --- |
| `skills/<name>/SKILL.md` | 스킬 (Claude·Codex 공용) | `~/.claude/skills/<name>` · `~/.agents/skills/<name>` |
| `agents/<name>.md` | Claude Code 에이전트 | `~/.claude/agents/<name>.md` |
| `agents/<name>.toml` | Codex 에이전트(role) | `~/.codex/agents/<name>.toml` |
| `plugins/` | 플러그인 — 아직 없다 (아래 '플러그인·sub repo') | — |
| `templates/` | 새 자산의 출발점. 배포하지 않는다 | — |
| `install.sh` | 위 링크를 건다 | — |
| `tests/install.test.sh` | install.sh 테스트 (가짜 HOME 만 쓴다) | — |
| `tests/codex-review.test.sh` | codex-review 스킬의 run.sh 테스트 (가짜 codex 만 쓴다) | — |
| `tests/pr-coordinator.test.sh` | pr-coordinator 스킬의 coordinate.py 테스트 (`tests/fake-gh.py` 만 쓴다) | — |

`~/.claude` 는 `CLAUDE_CONFIG_DIR`, `~/.codex` 는 `CODEX_HOME` 을 따른다.
착지점은 Claude Code 2.1.339 · codex-cli 0.174.0 으로 실측했다.

## 리뷰 스킬

Claude Code에서 `/codex-review` 또는 “codex한테 리뷰 맡겨”라고 하면 커밋된 변경의 정확성 리뷰를 Codex에 맡긴다. Codex에 넘어가는 문장은 `skills/codex-review/prompt.md`(고정)와 세션이 쓰는 브리프(변경마다)가 전부다. `run.sh`는 codex-cli 0.180.0으로 확인했다.

## PR 조율 스킬

여러 세션이 올린 PR의 충돌을 풀고 순서대로 머지한다. **켜는 것이 머지와 충돌 해결을 맡기는 지시**이므로, 처음 쓰는 저장소에서는 미리보기부터 한다. 조율할 저장소에서 Claude Code를 열고 입력한다.

| 하고 싶은 것 | 입력 |
| --- | --- |
| 순서와 판단만 보기 | `/pr-coordinator 미리보기` |
| 지금 열린 PR을 끝까지 처리 | `/goal pr-coordinator 스킬로 열린 PR을 조율해. 지금 처리할 수 있는 PR이 없고 열린 PR 전부의 결과와 이유가 표로 나왔으면 완료야. 보류, 작업 중, 다른 세션이 조율 중인 경우도 완료로 쳐.` |
| 새 PR까지 계속 받기 | `/loop 30m /pr-coordinator` |

- 통합 브랜치의 동작을 지키고, 스택·구조를 바꾸는 PR을 먼저 머지한 뒤 나머지를 새 구조로 옮긴다. 사용자가 정해야 하는 PR은 이유를 코멘트로 남기고 건너뛴다.
- 답은 그 대화나 PR 코멘트에 "사용자 결정: …"으로 적고 다시 켜면 된다.
- 본인이 올린 같은 저장소의 PR만 다룬다. 저장소마다 한 세션만 돌고, 이 잠금은 같은 컴퓨터 안에서만 통한다.
- `git` 2.38 이상, `gh`, `python3`가 필요하다. Codex에서는 `$pr-coordinator`로 부르고, 샌드박스가 `ps`와 네트워크를 막으므로 샌드박스 밖 실행을 허용해야 한다.

## 대화 스킬

Claude Code에서는 `/yes-or-no`, Codex에서는 `$yes-or-no`로 시작한다. 말로는 “yes or no 모드 켜줘” 또는 “double check 모드 켜줘”라고 하면 된다. 배경을 설명하면 `네`, 맞는지 물으면 `네` 또는 `아니오`로 답한다. `그만`으로 끝내거나, 곧바로 다음 작업을 지시하면 된다.

## 추가하기

```bash
cp -R llm/templates/skill llm/skills/<name>          # 스킬
cp llm/templates/agent.md   llm/agents/<name>.md      # Claude 에이전트
cp llm/templates/agent.toml llm/agents/<name>.toml    # Codex 에이전트
```

- 복사한 뒤 `name` 을 디렉터리·파일 이름과 같게 고치고 `description` 을 채운다.
- 에이전트는 두 런타임의 형식이 달라 파일이 따로다. 한쪽만 두면 그 런타임에만 간다.
- 이름은 소문자·숫자·하이픈, 64자 이하다. 이름이 곧 호출명(`/<name>`)이다. 회사·조직이 사용자 범위에 건 스킬과
  같은 자리를 쓰므로 거기서 이름이 겹치면 설치가 충돌로 알려 준다. 조직 저장소 **안**의 프로젝트 스킬과 겹치는 것은
  알 수 없다 — 흔한 이름(`test`·`review` 등)은 피한다.

## 배포

머지한 뒤 **메인 체크아웃**에서:

```bash
git pull --ff-only
llm/install.sh --dry-run   # 무엇이 바뀔지 확인
llm/install.sh
```

- 링크라서 내용 수정은 pull 만으로 바로 반영된다. 추가·삭제·이름 변경 뒤에는 다시 실행한다.
- worktree 에서는 실제 배포가 막힌다(exit 4). worktree 를 지우면 링크가 끊기기 때문이다. dry-run 은 된다 —
  worktree 의 내용을 메인 체크아웃에서 배포한다고 보고 판정하므로, 메인을 가리키는 내 링크는 '그대로'로 나온다.

| exit | 뜻 |
| --- | --- |
| 0 | 성공 |
| 2 | 모르는 인자 |
| 3 | 충돌 — 이름이 겹치는 남의 항목을 건너뛰고 나머지는 반영함 |
| 4 | worktree 에서 실제 배포 시도 |
| 5 | 검사 실패 — 아무것도 바꾸지 않음 |

install.sh 가 지키는 것:

- 이 디렉터리를 가리키는 링크만 우리 것이다. 만들고·고치고·지우는 것은 그것뿐이다.
- 같은 이름의 남의 링크·실제 파일은 건드리지 않고 충돌로 센다. 끊긴 링크는 잃을 것이 없어 바꿔 건다.
- 원본에서 지운 자산의 링크는 다음 실행 때 정리한다.
- 슬롯 디렉터리 자체가 링크면 그 슬롯은 건너뛴다 — 남의 디렉터리에 써 넣지 않게.

## 검사 — 흔한 실수만

Codex 는 형식이 틀린 자산을 **경고 없이 뺀다**(실측). 그래서 배포 전에 아래만 막는다. YAML·TOML 검증기는 아니다.

| 대상 | 막는 것 | 왜 |
| --- | --- | --- |
| 이름 | 소문자·숫자·하이픈 밖, 앞뒤·연속 하이픈, 64자 초과 | 호출명이 된다 |
| `SKILL.md` · 에이전트 `.md` | frontmatter 없음·안 닫힘, UTF-8 BOM, `name` ≠ 디렉터리·파일 이름, `description` 없음·빔 | BOM 이 있으면 Codex 가 스킬을 뺀다. description 이 비면 런타임이 뺀다(실측) |
| 에이전트 `.toml` | 허용 목록 밖의 키, `sandbox_mode`·`approval_policy` 의 받지 않는 값, `[테이블]`, `name`·`description`·`developer_instructions` 없음·빔, `name` ≠ 파일 이름 | Codex 는 모르는 키가 하나라도 있거나 두 설정 키의 값이 틀리면 role 을 통째로 조용히 버린다(실측) |
| 디렉터리 | `skills/` 의 파일·링크, `agents/` 의 하위 디렉터리·링크·다른 확장자 | Codex 는 `agents/` 하위까지 읽는다 |

`.toml` 허용 키는 Codex 가 받는다고 실측으로 확인한 것만이다: `name` · `description` · `developer_instructions` ·
`model` · `model_reasoning_effort` · `model_reasoning_summary` · `model_verbosity` · `personality` · `service_tier` ·
`nickname_candidates` · `sandbox_mode`(`read-only`·`workspace-write`·`danger-full-access`) ·
`approval_policy`(`untrusted`·`on-failure`·`on-request`·`never`). 다른 Codex 설정 키가 필요하면
`codex debug prompt-input` 의 'Available roles' 에 올라오는지 확인한 뒤 `install.sh` 의 `TOML_KEYS` 에 더한다.

검사하지 않지만 알아둘 것:

- Claude 의 `disable-model-invocation: true` 를 Codex 는 모른다. 수동 전용 스킬이 Codex 에서는 자동으로
  불릴 수 있다. Codex 쪽도 막으려면 스킬 폴더에 `agents/openai.yaml` 을 두고
  `policy:` 아래 `allow_implicit_invocation: false` 를 적는다(실측).
- 스킬 폴더 안의 다른 `SKILL.md`(5단계 깊이까지, 점 디렉터리 제외)는 Codex 가 별도 스킬로 올린다(실측).
- `$ARGUMENTS` 같은 Claude 치환은 Codex 가 하지 않는 것으로 보인다(미검증).

## just-like-claude 와 함께 쓰기

같은 슬롯을 just-like-claude(회사 설정)와 조직 저장소들이 건 링크가 함께 쓴다. 두 install.sh 는 각자
자기 저장소를 가리키는 링크만 만지므로 서로의 링크를 지우지 않는다. just-like-claude 쪽은 우리 링크를
'다른 출처'로 보고만 한다. 같은 이름을 두 곳에 두면 나중에 실행한 쪽이 충돌로 알려 준다.

나누는 기준: **개인 자산은 여기**, 회사 업무용은 just-like-claude 의 `home/skills`·`home/agents`(그쪽 규칙상
`rk-` 접두어)에 둔다. 모든 세션이 읽는 전역 규칙(just-like-claude `home/CLAUDE.md`)도 이 기준을 따른다.

## 플러그인·sub repo — 첫 플러그인이 생길 때 정한다

`plugins/` 는 자리만 잡아 두었다.

**git submodule 은 쓰지 않는다.** 세션마다 worktree 를 만드는 작업 방식과 부딪힌다(just-like-claude 에서 실측).
새 worktree 에서는 서브모듈이 비어 있고, init 한 worktree 는 `git worktree remove` 가 거부하며, 일반
`git clone` 은 서브모듈을 비운 채 조용히 성공한다.

| 후보 | 모양 | 맞는 경우 |
| --- | --- | --- |
| 독립 플러그인 repo | `RbertKo/<plugin>` 하나가 자급 마켓플레이스다. `claude plugin marketplace add RbertKo/<plugin>` 으로 붙인다 | 묶음으로 배포할 때. 호출명이 `/<plugin>:<skill>` 로 바뀌고, Codex 에는 에이전트를 싣지 못한다 |
| gitignore 된 중첩 clone + 매니페스트 | `llm/subrepos/<name>/` 를 gitignore 하고 매니페스트에 URL 을 적는다. install.sh 가 clone 하고 `skills/`·`agents/` 와 같은 방식으로 링크한다 | 호출명은 그대로 두고 저장소만 나눌 때 |

주의할 점:

- 마켓플레이스 등록은 `~/.claude/settings.json` 에 적힌다. 그 파일은 just-like-claude 의
  `install.sh --force-settings` 가 덮어쓴다. 개인 플러그인을 붙일 때 이 덮어쓰기에서 살아남는 방법을 같이 정한다.
- 조직 정책 `strictKnownMarketplaces` 가 걸린 환경에서는 플러그인이 막힐 수 있다. `skills/`·`agents/` 의
  standalone 자산은 그 정책의 영향을 받지 않는다(실측). 그래서 기본은 standalone 이다.
  다만 `strictPluginOnlyCustomization` 이 skills·agents 를 잠그면 standalone 도 막힌다.

## 테스트

```bash
bash llm/tests/install.test.sh   # macOS 기본 bash 3.2 로 돈다. 가짜 HOME 만 쓰고, 끝에 실제 홈이 그대로인지 본다
bash llm/tests/codex-review.test.sh   # 가짜 codex 와 임시 저장소만 쓴다
bash llm/tests/pr-coordinator.test.sh   # 가짜 gh 와 임시 저장소만 쓴다
```

# RbertKo

GitHub 프로필 저장소이자 개인 범용 저장소다. **공개(PUBLIC)** 저장소라 올리는 모든 것이 누구에게나 보인다.

## 디렉터리 규칙

- 루트 `README.md` 는 **GitHub 프로필 화면**에 그대로 렌더된다. 저장소 설명·사용법은 여기에 쓰지 않고
  각 디렉터리의 README 에 쓴다.
- 최상위 디렉터리 하나 = 용도 하나. 새 용도는 새 최상위 디렉터리로 만들고 문서·스크립트·테스트를 그 안에 둔다.
  디렉터리끼리 서로의 파일을 참조하지 않는다 — 나중에 통째로 떼어 별도 저장소로 옮길 수 있게.
- 루트에는 프로필(`README.md` 와 이미지)과 저장소 규칙 파일(이 파일, `AGENTS.md` 심링크)만 둔다.

| 경로 | 용도 |
| --- | --- |
| `README.md` | GitHub 프로필 |
| `llm/` | Claude Code·Codex 개인 스킬·에이전트·플러그인 — `llm/README.md` |

## 공개 저장소 주의

회사·조직·고객 정보, 시크릿, 내부 URL 을 넣지 않는다. 회사용 설정은 just-like-claude(curatingram 조직)에 둔다.

## llm/

- 바꾼 뒤 `bash llm/tests/install.test.sh` 가 전부 PASS 여야 한다.
- 실제 배포(`llm/install.sh`)는 머지 뒤 메인 체크아웃에서만 한다 — worktree 에서는 막힌다.

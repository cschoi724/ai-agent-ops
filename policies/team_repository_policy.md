# Team Repository Policy

작성일: 2026-12-10  
상태: Active  
범위: 운영 루트 하나 + 팀별 Git 저장소 구성

## 1. 목적

AI Ops의 기본 구성은 프로젝트 루트(`.ai_project`가 있는 폴더)가 제품 Git 저장소 하나인 형태다. 이 문서는 그 대신 **운영 루트 하나 아래에 팀(사일로)마다 자기 Git 저장소를 두는 구성**을 공식 운영 방식으로 정의한다.

```text
<운영 루트>/                  ← .ai_project, .ai, CLAUDE.md / AGENTS.md (Git이어도 되고 아니어도 된다)
  .ai_project/                ← 모든 팀의 Task, 보드, 등록부, 기록
  silos/alpha/                ← Silo Alpha의 제품 저장소 (자기 .git, 자기 origin)
  silos/bravo/                ← Silo Bravo의 제품 저장소
  .worktrees/alpha/           ← (선택) 팀 저장소의 git worktree를 팀 작업 폴더로 쓸 때
```

## 2. 설정

팀 저장소는 Agent Registry(`.ai_project/agent_registry.md`) front matter의 `teams`에 적는다. 경로는 운영 루트 기준 상대 경로다.

```yaml
teams:
  - team: Silo Alpha
    repository: silos/alpha
    base_branch: main      # 생략하면 main
  - team: Silo Bravo
    repository: silos/bravo
```

- Task의 `team`이 이 목록과 맞으면 그 팀 저장소를 쓴다. Task 하나만 다른 저장소를 쓰면 Task front matter에 `repository:`(필요하면 `base_branch:`)를 적는다.
- Agent Registry는 구조 파일이므로 팀 추가·저장소 변경은 Owner 승인 범위다.
- `aiops doctor`가 팀마다 저장소가 있는지, 자기 Git 저장소인지, base branch가 있는지 확인한다.

## 3. 무엇이 어디를 기준으로 동작하나

| 기능 | 기준 |
|---|---|
| Task, 보드, 등록부, receipt, handoff, history | 운영 루트 `.ai_project/` |
| Task 작업 폴더(`worktree_path`가 비면) | 팀 저장소 |
| 작업 폴더 겹침 검사, 변경 경로 검사(`allowed_paths`) | Task 작업 폴더. 팀 저장소 Task는 작업 폴더의 커밋 전 변경을 본다(기준 커밋은 운영 루트 것이라 쓰지 않는다) |
| `aiops worktree checks`, 완료 전 점검 | Task 작업 폴더 |
| `aiops task close` | Task branch는 팀 저장소, 병합 확인은 팀 base branch(`origin/<base>`가 있으면 그것). Task 상태는 운영 루트가 Git이고 `canonical_status_ref`가 있으면 그 ref에서, 아니면 로컬 Task 파일에서 확인한다. 여러 Task가 같이 쓰는 팀 작업 폴더는 지우지 않는다 |
| `.ai/` 보호 | 운영 루트. Agent 도구 hook은 어느 저장소에서든 동작하고, 운영 루트가 Git이면 pre-commit도 설치된다. 팀 저장소에는 `.ai/`가 없으므로 pre-commit이 필요 없다 |
| `canonical_status_ref` | 운영 상태(`.ai_project`)를 어디서 읽을지 정하는 값이다. 코드 저장소와 관계없다 |

aiops는 branch나 worktree를 만들지 않는다. Agent가 팀 저장소에서 `git`으로 만든다.

## 4. 운영 규칙

- 운영 루트가 Git이면 팀 저장소 폴더(`silos/` 등)와 `.ai_project/.runtime/`을 운영 루트 `.gitignore`에 넣는다. 팀 저장소를 운영 루트 저장소에 커밋하지 않는다.
- 팀 저장소의 PR·브랜치 규칙은 팀마다 정할 수 있다. 정하기 전에는 기본 브랜치에 직접 커밋해도 되지만, `aiops task close`는 Task branch가 있을 때만 쓴다.
- 팀끼리 같은 저장소를 쓰지 않는다. 같이 써야 하면 한 팀으로 묶거나 `allowed_paths`가 겹치지 않게 나눈다.
- 새 팀을 추가할 때: 저장소를 만들고(clone 또는 `git init`) → Owner 승인으로 Agent Registry에 팀, Agent, `teams[].repository`를 추가 → `aiops doctor`로 확인한다.

## 5. Bootstrap

`multi_team`을 고르면 "팀 코드를 한 저장소에 둘까요, 팀마다 저장소를 따로 둘까요?"를 묻는다. 따로 두면 Draft에 `teams[].repository`를 넣는다.

## 6. 변경 이력

| 날짜 | 버전 | 변경 |
|---|---|---|
| 2026-12-10 | 0.23.0 | 최초 작성 |

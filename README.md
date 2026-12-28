# AI Agent Ops

AI Agent Ops is an **AI Agent Operating Harness**.

Codex, Claude 같은 AI Agent가 프로젝트 안에서 역할, 상태, 승인, 검증, 인계를 남기며 팀처럼 일하도록 만드는 운영 하네스다.

AI Agent Ops는 특정 Agent 전용 프롬프트 팩이 아니다. 프로젝트에 공통 운영 코어를 연결하고, 실제 프로젝트별 상태는 `.ai_project/`에 남긴다.

License: MIT

## Why

AI Agent에게 바로 구현을 맡기면 범위, 책임, 검증, 인계가 흐려지기 쉽다.

AI Agent Ops는 아래 흐름을 강제 가능한 형태로 가까이 가져간다.

```text
seed -> bootstrap -> task -> execution -> verification -> completion
```

## Install

```bash
brew tap cschoi724/tap
brew trust cschoi724/tap
brew install ai-agent-ops
aiops version
```

다른 설치 방식은 [docs/installation.md](docs/installation.md)를 확인한다.

## Quick Start

AI Ops를 적용할 프로젝트로 이동한다.

```bash
cd /path/to/YourProject
aiops seed --adapter both
aiops doctor --strict
aiops bootstrap-guide
```

그 다음 Codex 또는 Claude 새 세션에서 말한다.

```text
AI Ops bootstrap 시작해줘.
```

처음 사용한다면 전체 절차는 [QUICKSTART.md](QUICKSTART.md)를 따라가면 된다.

Agent에게 Operator Role을 부여하면 한 세션에서 작업 범위 정리부터 완료까지 진행할 수 있다. 사용자는 작업 범위와 일감만 승인하고, 구현·검증·재작업(기본 1회)·완료는 Role subagent가 기존 워크플로대로 처리한다. Claude Code와 Codex 모두 `aiops-run` skill로 시작한다.

운영 중에는 사용자가 모든 CLI 명령을 외울 필요가 없다. 보통은 Agent에게 자연어로 요청한다.

```text
AI Ops 상태 점검해줘.
다음에 뭘 해야 해?
이 Task를 개발 에이전트에게 넘길 준비됐어?
```

Agent는 필요한 읽기 전용 CLI를 선택해 실행하고, 결과를 사람이 이해하기 쉬운 판단과 다음 조치로 요약한다. 자세한 기준은 [docs/agent_intent.md](docs/agent_intent.md)를 확인한다.

## What Gets Added

```text
YourProject/
  .ai/            # AI Ops core symlink 또는 copy
  AGENTS.md       # Codex adapter
  CLAUDE.md       # Claude adapter
  .claude/        # Claude Code Role subagent, skill, .ai/ 보호 hook
  .codex/         # Codex Role subagent, .ai/ 보호 hook
  .agents/skills/ # Codex skill
  .ai_project/    # 프로젝트별 운영 상태
  .ai_knowledge/  # 선택: Agent 온보딩용 지식 계층
```

`.ai/`는 공통 운영 코어다. 프로젝트별 결정, Task, 진행 상태는 `.ai_project/`에 기록한다.

## Core Commands

| Command | Purpose |
|---|---|
| `aiops status` | 사용자용 프로젝트 상태 요약 |
| `aiops work` | 사용자용 현재 일감과 담당 요약 |
| `aiops risks` | 사용자용 blocker/warning 요약 |
| `aiops agents` | 사용자용 Agent/Role 배정 요약 |
| `aiops release` | 사용자용 release readiness 요약 |
| `aiops seed --adapter both` | 프로젝트에 AI Ops core, Agent adapter, Role subagent, skill, `.ai/` 보호 hook 연결 |
| `aiops guard verify-core` | `.ai/` core 무결성 확인 |
| `/aiops-approve`, `/aiops-allow-structure-edit`, `/aiops-owner <명령>` (Claude Code 슬래시 명령) | Owner 전용 명령을 슬래시 명령으로 실행. 원격(Claude 앱, Remote Control)처럼 `! 명령`을 쓸 수 없을 때 쓴다. seed가 Claude 어댑터에 설치하고, 모델은 부를 수 없고(`disable-model-invocation`), Agent는 파일을 고칠 수 없다(guard). 내부에서 `aiops owner-run`이 Owner 명령(approve, guard allow-structure-edit, seed, migrate, feedback config, agent rename/migrate-identities)만 셸 없이 실행하고 결과를 보여 준다 |
| `aiops guard allow-structure-edit` / `lock-structure` | Owner가 Agent에게 Operator Role 변경을 잠시 허용하거나 다시 잠금 |
| `aiops approve [TASK_ID\|끝자리] [--next-agent AGENT] [--all]` | Owner 전용 승인 단축 명령. 승인 대기 Task가 하나면 ID 없이, 여러 개면 Task ID로(`aiops orchestrate plan`이 알려 주는 명령), `--all`이면 모두 승인. 끝자리는 승인 대기 Task 중에서만 찾는다. 같은 팀에 같은 Role 담당이 여럿이면 Lead가 Task의 `execution_agent`에 역할에 맞는 담당을 적어 두고, aiops는 임의로 고르지 않는다(`--next-agent`는 Owner가 직접 바꿀 때만). 프로젝트 폴더와 팀 Operator는 알아서 채움 (Claude Code에서는 `! aiops approve T-20261208-007`) |
| `aiops orchestrate next --operator AGENT` | Operator 팀의 열린 Task 전체와 다음 단계, 진행 중 수, 지금 같이 시작할 Task(경로가 겹치지 않는 Task) 계산 (읽기 전용) |
| `aiops worktree checks [TASK_ID] [--dir DIR]` | `.ai_project/checks/run.sh` 프로젝트 점검을 Task 작업 폴더나 지정 폴더 대상으로 실행 |
| `aiops orchestrate plan TASK_ID --operator AGENT` | Operator Role 세션의 다음 단계, 담당 subagent, 실행 명령, Owner 승인 필요 여부 계산 (읽기 전용) |
| `aiops doctor --strict` | 설치와 운영 구성을 엄격 점검 |
| `aiops project snapshot --json` | Agent가 먼저 읽는 프로젝트 상태 계약과 통제 신호 출력 |
| `aiops project inspect` | 현재 프로젝트 운영 상태를 읽기 전용으로 요약 |
| `aiops project context --role ROLE` | Role Session이 따라야 할 현재 실행 계약 출력 |
| `aiops project health` | 운영 가능 여부와 다음 조치를 짧게 요약 |
| `aiops project dashboard` | 프로젝트 진행률, readiness, warning, Agent/Role, 활성 일감 요약과 Mermaid work map 표시 |
| `aiops bootstrap-guide` | 현재 상태에 맞는 다음 Agent 입력 안내 |
| `aiops session-guide` | 운영 구성 이후 열 Role Session 선택 |
| `aiops role prompt ROLE` | Codex/Claude 공통 Role Session 첫 문구 생성 |
| `aiops model recommend --role ROLE` | 현재 provider와 Task 위험도에 맞는 session/task/verification/worker 모델과 effort 추천 |
| `aiops migrate --plan` | 기존 운영 프로젝트 업데이트 영향 확인 |
| `aiops migrate --apply` | 승인된 안전 범위만 마이그레이션 |
| `aiops validate --strict` | `.ai_project/` schema 검증 |
| `aiops validate workflow-catalog` | workflow catalog와 checkpoint 정책 검증 |
| `aiops task create --title TITLE` | Task 생성 |
| `aiops status-ref` | 공용 상태 기준 ref 확인 |
| `aiops sync-status` | canonical ref fetch/SHA 기록 |
| `aiops task status TASK_ID --source canonical` | 최신 공용 ref 기준 Task 상태 확인 |
| `aiops worktree doctor` | 다중 worktree 상태 진단 |
| `aiops task profile TASK_ID` | Task 위험도에 맞는 Light/Standard/Strict 절차와 검증 범위 추천 |
| `aiops task accept TASK_ID --check` | 현재 담당자의 작업 수락 가능 여부 확인 |
| `aiops task advance TASK_ID --check` | 다음 상태와 담당자, 송수신 준비도 확인 |
| `aiops task close TASK_ID --check` | 완료 Task의 branch/worktree 정리 가능 여부 확인 |
| `aiops task close TASK_ID --apply` | 검증된 linked worktree와 local branch 정리 |
| `aiops task transition TASK_ID --to STATUS --role ROLE` | 예외 처리용 저수준 상태 전이. `proposed`, `scoped`, `blocked`, `rework_requested`, `cancelled`로만 옮긴다. 승인·작업·검증·완료 단계는 `aiops approve`, `task accept`, `task advance`만 쓴다 |
| `aiops handoff create TASK_ID --from ROLE --to ROLE --next-action TEXT` | Role 인계 |
| `aiops knowledge init --mode minimal` | `.ai_knowledge/` 생성 |
| `aiops history new TOPIC --category C --task TASK_ID` | `.ai_project/history/` 기록보관소에 기록 템플릿 생성, INDEX에 한 줄 추가 |
| `aiops history lint` / `index` | 기록보관소 검사 / 목록에 없는 기록을 INDEX에 추가 |
| (구성) 운영 루트 + 팀별 저장소 | Agent Registry `teams: [{team, repository, base_branch}]`로 팀마다 자기 Git 저장소를 둔다. 작업 폴더, 점검, 변경 경로 검사, `aiops task close`가 팀 저장소 기준으로 동작한다(`policies/team_repository_policy.md`) |
| `aiops feedback new --title TEXT --kind bug` | aiops 자체 문제(오류, 헷갈리는 안내, 요청)를 `.ai_project/ops_feedback/`에 기록. Agent는 기록만 하고 판단·수정은 ai-agent-ops 개발 쪽이 한다 |
| `aiops feedback send FB-ID [--yes]` | 제품 파일 이름, 커밋 번호, 외부 주소, 코드 블록, 비밀값, `ops_feedback/private_words.txt`의 말이 있으면 보내지 않고 고쳐 쓸 줄을 알려 준다. 통과하면 프로젝트·팀·Agent 이름, 경로, 이메일을 가린 이슈 본문을 보여 주고, `--yes`면 ai-agent-ops GitHub 이슈로 보냄(공개). `gh`가 없으면 미리 채운 이슈 링크를 보여 줌. Agent는 Owner가 보내라고 할 때만 `--yes`를 쓴다 |
| `aiops feedback config --gh-user LOGIN` | 피드백 이슈를 보낼 GitHub 계정을 이 컴퓨터에 한 번 정해 둔다(`~/.config/aiops/config.json`). 순서: `--gh-user` → `AIOPS_FEEDBACK_GH_USER` → 이 설정 → gh 로그인 계정이 하나면 그 계정. gh에 계정이 여럿인데 정해지지 않았으면 보내지 않고 멈춘다. Owner 전용 |
| `aiops ci init` | 프로젝트용 GitHub Actions 생성 |
| `aiops export runtime` | 외부 runtime adapter용 JSON export |

자주 쓰는 명령은 `aiops help`, 전체 명령은 `aiops help all`, Agent/자동화용 명령은 `aiops help ai`를 확인한다.

사용자용 dashboard와 HTML은 한국어가 기본이다. 영어 표시는 `aiops status --locale en` 또는 `aiops project dashboard --format html --locale en --output dashboard.html`로 선택한다. 프로젝트별 표시 용어는 검증된 `aiops.dashboard_locale.v1` 파일을 `--locale-file`로 지정한다.

모델 추천도 한국어 terminal이 기본이며 model ID와 provider alias는 원문을 보존한다. `aiops model recommend --role execution --task TASK_ID --provider codex` 또는 `--provider claude-code`로 실제 모델, effort, fallback과 새 세션 필요 여부를 확인한다. 추천은 advisory-only이며 현재 세션 설정을 자동 변경하지 않는다. 기계 출력은 `--json`과 `aiops validate model-recommendation FILE`을 사용한다.

`tests/visual_dashboard.sh`와 CI의 `dashboard browser visual` job은 locale별 HTML, Mermaid 지연 렌더, Explorer 필터 동기화, 반응형 layout과 주요 상호작용을 실제 Chrome에서 검증하고 full-page PNG를 남긴다.

## Safety Rules

- `.ai/`는 AI Ops 헌법 폴더다. Agent는 수정할 수 없고, Claude·Codex 실행 전 hook, git pre-commit, copy 방식 읽기 전용 권한, core 무결성 검사가 함께 막는다.
- Agent·팀 추가와 변경은 Agent에게 맡길 수 있다. Agent는 `.ai_project/agent_registry.md`를 파일 수정 도구로 고치고, guard가 수정 결과를 미리 계산해 Operator Role을 가진 Agent가 바뀌는 경우(추가·제거·비활성화·이름 변경)만 막는다. 셸 명령으로 Agent Registry를 고치는 것은 결과를 검사할 수 없어 막는다. `.ai_project/operating_model.md`는 보호하지 않는다.
- Operator Role 변경을 Agent에게 맡기려면 Owner가 `aiops guard allow-structure-edit --minutes 30`을 실행하고 끝나면 `aiops guard lock-structure`로 잠근다. git 저장소가 아니어도 동작한다.
- Owner만 쓰는 점검(테스트)은 제품 저장소 대신 `.ai_project/checks/`에 두고 `run.sh`로 돌린다. `aiops worktree checks TASK_ID`가 Task 작업 폴더를 `AIOPS_WORKTREE`로 넘겨 실행한다. Task가 `done`으로 넘어갈 때도 자동으로 한 번 실행한다. 실패하면 기본(`done_checks: warn`)은 위험으로 기록하고, 운영 모델에 `done_checks: block`을 두면 완료를 막는다.
- worktree, 보고서, 실험·빌드 폴더를 지우거나 Task를 보관하기 전에 `.ai_project/history/`에 배경, Owner 발언 원문, 판단 근거, 실험 결과, 복원 방법을 텍스트로 남긴다(`aiops history new`, `policies/history_policy.md`). Wiki는 "지금 어떤가", history는 "왜 이렇게 됐나"를 담는다. guard는 지난 기록을 덧붙이기만 허용하고 지우기·고치기를 막는다(오늘 만든 기록과 초안은 자유).
- 오래(`stale_task_days`, 기본 3일) 손대지 않은 진행 중 Task는 `aiops doctor`가 경고한다. 경로를 잡고 있어 다른 Task 시작을 막기 때문이다.
- `aiops doctor`는 Task의 `lock_timeout_minutes`(기본 240분)를 넘긴 lock과, `ops_dir_max_mb`(운영 모델, 기본 200MB)를 넘긴 `.ai_project` 크기도 경고한다.
- guard는 세션 폴더에서 위로 올라가며 `.ai`나 `.ai_project`가 있는 폴더를 프로젝트로 본다. 프로젝트 안의 앱 저장소나 팀 작업 폴더에서 세션을 열어도 보호된다.
- 동시 진행 Task 수 제한은 없다. 팀 Task들은 팀 작업 폴더 하나를 같이 쓰고, 진행 중인 Task끼리 `allowed_paths`가 겹치면 나중 Task는 시작할 수 없다. Agent는 자기 경로만 stage·commit한다(`git add .`, `git commit -a`, `git reset --hard` 같은 폴더 전체 명령은 guard가 막는다).
- Agent 도구는 transition receipt, `.git/hooks/`, `.git/config`, `.git/aiops/`, `.ai_project/.runtime/structure_edit_until`을 쓸 수 없다.
- Owner 승인(`aiops approve`, `--owner-approved`), `git commit --no-verify`, `core.hooksPath` 변경, `aiops update`, `aiops seed --force`, `aiops guard write-core-digest`, `aiops guard allow-structure-edit`는 Owner가 직접 터미널에서 실행한다(Claude Code에서는 `! 명령` 또는 위 Owner 슬래시 명령). Agent 도구 호출은 차단된다.
- Owner 승인은 Operator Role을 가진 Agent가 있는 팀의 Task에 필요하다. Operator가 없는 다른 팀은 기존 흐름대로 승인한다. Task에 `team`이 없거나 `team`이 없는 Operator가 있으면 모든 Task에 필요하다.
- Owner 승인과 재작업 허용 횟수는 Task 파일이 아니라 transition receipt 기준으로 확인한다. Task의 `approved_by`, `rework_limit`을 손으로 고쳐도 승인이 되지 않는다.
- Codex는 프로젝트 hook을 처음 한 번 `/hooks`에서 trust해야 실행한다.
- 프로젝트별 운영 상태는 `.ai_project/`에 남긴다.
- 승인 없는 코드 수정, commit, push, PR, merge, 배포를 하지 않는다.
- Execution Role은 승인된 Task 밖 구현을 하지 않는다.
- Verification Role은 자기 작업을 검증하지 않는다.
- AI Ops Agent는 제품 구현 대신 운영모델을 점검한다.
- 여러 worktree를 쓰는 프로젝트에서는 현재 폴더의 `.ai_project/`를 최신 공용 상태로 가정하지 않고 `canonical_status_ref`를 확인한다.

## More Docs

- [QUICKSTART.md](QUICKSTART.md): 처음 실행 절차
- [docs/installation.md](docs/installation.md): 설치 방식
- [docs/distribution.md](docs/distribution.md): 배포와 Homebrew 기준
- [docs/agent_intent.md](docs/agent_intent.md): 자연어 요청을 Agent가 처리하는 기준
- [docs/project_state.md](docs/project_state.md): 프로젝트 상태 조회와 정규화 기준
- [docs/shared_status.md](docs/shared_status.md): 다중 Agent/worktree 상태 동기화
- [bootstrap/bootstrap_runbook.md](bootstrap/bootstrap_runbook.md): bootstrap 실행 흐름
- [bootstrap/migration_runbook.md](bootstrap/migration_runbook.md): 기존 프로젝트 마이그레이션
- [core/constitution.md](core/constitution.md): 운영 헌법
- [models/role_model.md](models/role_model.md): Role 책임
- [runtime/bootstrap_options.json](runtime/bootstrap_options.json): bootstrap 선택 후보 catalog
- [runtime/workflow.md](runtime/workflow.md): 상태 모델
- [runtime/task_queue.md](runtime/task_queue.md): Task 운영 기준
- [runtime/role_handoff.md](runtime/role_handoff.md): Role 인계 기준
- [adapters/README.md](adapters/README.md): 외부 runtime adapter 계약
- [CHANGELOG.md](CHANGELOG.md): 변경 이력

## Status

Current release is tracked in [VERSION](VERSION) and [CHANGELOG.md](CHANGELOG.md).
Installed version can be checked with `aiops version`.

AI Agent Ops는 베타 하네스다. CLI 검증과 CI는 강화되어 있지만, Git 권한이나 배포 권한 같은 물리적 통제는 각 프로젝트 환경에서 별도로 유지해야 한다.

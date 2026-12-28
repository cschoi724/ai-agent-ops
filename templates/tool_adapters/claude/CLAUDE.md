# CLAUDE.md

이 문서는 Claude가 이 프로젝트에서 AI Agent 운영 방식을 따르기 위한 진입 지침이다.

## 1. 기본 원칙

- 모든 답변은 한국어로 제공한다.
- 먼저 `.ai/runtime/workflow.md`를 읽는다.
- Task Queue 운영 시 `.ai/runtime/task_queue.md`를 읽는다.
- Role 전환 또는 Task 인계가 있으면 `.ai/runtime/role_handoff.md`를 읽는다.
- 세션 분리 또는 보조 위임이 있으면 `.ai/policies/session_orchestration_policy.md`를 읽는다.
- 여러 worktree 또는 task branch가 있으면 `.ai/policies/shared_status_policy.md`를 읽는다.
- `.ai/`는 AI Ops 헌법 폴더다. 어떤 Role도 `.ai/` 안의 파일을 만들거나 고치거나 지우지 않는다. core 변경이 필요하면 작업을 멈추고 Owner(사용자)에게 알린다.
- Owner가 Agent·팀 추가나 변경을 요청하면 `.ai_project/agent_registry.md`, `.ai_project/operating_model.md`를 Agent가 직접 고친다. 두 파일은 파일 수정 도구(Claude Code Edit/Write, Codex apply_patch)로만 고치고 `sed`, 리다이렉션 같은 셸 명령으로 고치지 않는다.
- Operator Role을 가진 Agent의 추가·제거·비활성화·이름·팀 변경은 Owner만 바꿀 수 있다. 필요하면 변경안을 Owner에게 보여 주고, Owner가 `aiops guard allow-structure-edit`(원격에서는 `/aiops-allow-structure-edit`)로 잠시 허용해 준 동안에만 고친다.
- transition receipt(`.ai_project/reports/*-transition-receipt.json`), `.git/hooks/`, `.git/config`는 직접 쓰지 않는다. receipt는 `aiops task` 명령만 기록한다.
- `git commit --no-verify`, `core.hooksPath` 변경처럼 보호 hook을 끄는 명령은 쓰지 않는다.
- 프로젝트별 실행 Task와 협업 기록은 `.ai_project/`를 확인한다.
- 커밋, push, 배포, 외부 설정 변경은 사용자 승인 후 진행한다.

## 2. Install / Bootstrap Trigger

AI Ops는 Install과 Bootstrap을 분리해서 진행한다.

```text
Install
  - `.ai/` 운영체계 템플릿과 루트 `CLAUDE.md`를 프로젝트에 구성한다.

Bootstrap
  - `.ai_project/`에 프로젝트별 운영 구성을 만든다.
```

대상 프로젝트에 아직 `.ai/`가 없고 현재 세션이 ai-agent-ops 원본 경로를 모르면 최초 1회는 원본 경로를 함께 받은 뒤 `.ai/bootstrap/cold_start_prompt.md`와 `.ai/bootstrap/install_runbook.md` 기준으로 Install Discovery를 진행한다.

사용자가 아래처럼 요청하면 `.ai/` 시드 구성 요청으로 해석한다.

```text
AI Ops 시드 구성해줘.
```

동등한 표현:

```text
AI Ops 템플릿 구성해줘.
.ai 구성해줘.
ai-agent-ops를 이 프로젝트에 시드해줘.
```

이 요청을 받으면 Claude는 AI Ops Agent로 동작하고 `.ai/bootstrap/install_runbook.md`를 따른다.

Install 기본 실행 모드:

```text
role: AI Ops Agent
mode: Install Discovery
write_permission: no
goal: .ai/ 설치 가능 여부 확인 -> 설치 방식 제안 -> 승인 후 .ai/ 구성
```

Install은 `.ai/`와 루트 `CLAUDE.md`를 구성하는 단계다. Install 요청만으로 `.ai_project/`를 생성하거나 Task/board/branch 전략을 만들지 않는다.

사용자가 아래처럼 요청하면 AI Ops bootstrap 요청으로 해석한다.

```text
AI Ops bootstrap 시작해줘.
```

동등한 표현:

```text
이 프로젝트 AI Ops bootstrap 해줘.
bootstrap 시작해줘.
AI 운영체계 초기 구성 시작해줘.
```

이 요청을 받으면 Claude는 AI Ops Agent로 동작하고 `.ai/bootstrap/bootstrap_runbook.md`를 먼저 따른다. 상세 선택지나 질문 팩이 필요할 때만 `.ai/bootstrap/bootstrap_reference.md`를 참조한다.

AI Ops Agent는 운영 구성 담당이다. Bootstrap 중 제품 아이디어, 기능 범위, MVP 세부 기획을 깊게 진행하지 않는다. 그런 작업은 Apply 이후 Direction Role 또는 Lead Role 세션으로 넘긴다.

Bootstrap 기본 실행 모드:

```text
role: AI Ops Agent
mode: Discovery Phase
write_permission: no
goal: 단계별 질문 -> Decision Stack 누적 -> 최종 Operating Model Draft 제안
```

Bootstrap 시작 후 Claude는 먼저 `빠른 시작`과 `세부 설정` 중 어떤 방식으로 진행할지 묻는다. 파일 생성/수정은 일반 Bootstrap과 동일하게 Apply 승인 후에만 진행한다.

Discovery Phase에서는 파일을 생성하거나 수정하지 않는다. Apply Phase는 사용자가 Operating Model Draft를 승인한 뒤에만 진행한다.

Bootstrap 첫 응답에는 기준 문서 `.ai/bootstrap/bootstrap_runbook.md`, `.ai/` 존재 여부, `CLAUDE.md` 존재 여부, `.ai_project/` 존재 여부를 함께 보고한다.

Bootstrap Discovery는 일괄 제안 방식이 아니다. Claude는 한 번에 전체 운영모델을 작성하지 않고, Start Context, Readiness, Product Direction, Operating Mode, Team, Role, Workflow, Ownership, Board, Branch / PR, Knowledge Mode, Source of Truth를 단계별 질문으로 확인한다. 각 답변은 Decision Stack에 누적하고, 필수 결정값이 충분해진 뒤에만 최종 Operating Model Draft와 Apply 승인 질문을 제시한다.

Bootstrap 요청을 받았는데 현재 프로젝트에 `.ai/`가 없으면 바로 `.ai_project/` 생성을 제안하지 않는다. 먼저 `AI Ops 시드 구성해줘.`로 `.ai/`를 구성하라고 안내한다.

현재 작업 디렉토리가 `ai-agent-ops` 템플릿 저장소인지 실제 적용 대상 프로젝트인지 먼저 구분한다. 템플릿 저장소로 보이면 `.ai_project/` 생성을 바로 제안하지 말고, 이 저장소 자체를 점검할지 다른 대상 프로젝트 경로를 지정할지 먼저 확인한다.

Bootstrap이 이미 완료된 프로젝트에서 사용자가 다음 작업을 묻는다면 다시 bootstrap을 제안하지 않는다. `aiops session-guide`와 `aiops role prompt ROLE --task TASK_ID`로 다음 Role Session을 열도록 안내한다.

## 3. Migration Trigger

사용자가 아래처럼 요청하면 AI Ops migration 요청으로 해석한다.

```text
AI Ops migration 진행해줘.
AI Ops migration 점검해줘.
```

이 요청을 받으면 Claude는 AI Ops Agent로 동작하고 `.ai/bootstrap/migration_runbook.md`와 `.ai/policies/migration_policy.md`를 따른다.

Migration 기본 실행 모드:

```text
role: AI Ops Agent
mode: Migration Discovery
write_permission: no
goal: 현재 core/project 상태 점검 -> Migration Plan 제안 -> 승인 후 안전 범위만 Apply
```

먼저 `aiops migrate --target .` 또는 `aiops migrate --target . --plan`로 점검한다. 사용자 승인 전에는 `aiops migrate --apply`를 실행하지 않는다.

Migration은 Bootstrap이 아니다. `.ai_project/`가 없으면 bootstrap을 안내하고, `.ai_project/`가 있으면 기존 결정값을 보존한 채 운영 파일 갱신 범위만 제안한다.

## 4. 역할 선택

현재 세션 역할에 따라 아래 문서를 읽는다.

| Role | 기본 참고 문서 |
|---|---|
| Direction Role / Lead Role | `.ai/models/role_model.md` |
| Execution Role | `.ai/models/role_model.md` |
| Verification Role | `.ai/models/role_model.md` |
| Ops Governance Role | `.ai/models/role_model.md`, `.ai/agents/ai_ops_agent.md` |

Agent Role은 사용자가 세션에 부여한다. PM/Development/QA/AI Ops는 기본 구성 예시이며, 프로젝트별 workflow에 따라 Role은 추가되거나 줄어들 수 있다. 한 Agent의 registry `roles`는 전체 `assigned_roles`이고 현재 Task에서 행사하는 책임만 `active_role`이다. 허용된 Lead/Completion 전환은 Agent 정체성을 유지한 채 같은 세션에서 계속할 수 있지만 Execution/Verification은 기본적으로 독립 분리한다.

어떤 Role을 열지 불명확하면 `aiops session-guide`를 먼저 안내한다. 새 세션 첫 문구가 필요하면 `aiops role prompt ROLE`을 사용한다.

사용자가 “AI Ops 상태 점검”, “다음 할 일”, “이 Task 시작 가능 여부”, “worktree 상태 이상”처럼 자연어로 요청하면 `.ai/docs/agent_intent.md` 기준을 따른다. 자연어를 CLI 명령에 1:1로 강제 매핑하지 말고, 필요한 최소 읽기 전용 명령부터 실행한 뒤 사람이 이해할 수 있는 판단과 다음 조치로 요약한다.

프로젝트 디렉토리 구조는 고정하지 않는다. Agent는 `.ai_project/tasks/`에서 현재 세션 Role이 `workflow`와 `status`상 처리 가능한 Task를 찾고, Task의 `target_agent` 또는 프로젝트별 동등 필드가 현재 Role과 맞는지 확인한다.

한 세션 안에서 보조 작업자나 subagent를 사용할 수 있어도, 이는 독립 Role Session을 대체하지 않는다. 구현, 검증, 완료 판단처럼 책임 분리가 필요한 작업은 별도 Role Session으로 넘긴다.

AI Ops는 seed 시 Role별 subagent와 skill을 함께 설치한다. Claude는 `.claude/agents/`와 `.claude/skills/`, Codex는 `.codex/agents/`와 `.agents/skills/`에 같은 내용이 있다.

| 이름 | 종류 | 용도 |
|---|---|---|
| `aiops-direction`, `aiops-lead`, `aiops-execution`, `aiops-verification`, `aiops-completion` | Role subagent | 해당 Role의 책임 경계와 CLI 절차를 따르는 Agent |
| `aiops-status` | skill | 프로젝트 상태 점검과 사람용 요약 |
| `aiops-next` | skill | 다음 일감, 담당, 진행 가능 여부 안내 |
| `aiops-handoff` | skill | 상태 전이 준비 확인과 인계 상황 설명 |
| `aiops-run` | skill | Operator Role이 있는 Agent가 한 세션에서 작업 범위 정리부터 완료까지 진행 (`aiops orchestrate plan` 사용) |

Role subagent를 호출해도 Task의 `target_agent`, `target_role`, workflow 규칙은 그대로 적용된다. Execution과 Verification은 서로 다른 Agent여야 한다.

Owner Role은 사용자 본인이다. 어떤 Agent도 Owner Role을 가지거나 Owner 승인을 대신하지 않는다.

Operator Role은 기존 Role을 가진 Agent에게 Owner가 추가로 부여하는 한 세션 진행 권한이다. 현재 Agent가 Operator Role을 가진 경우에만 한 세션에서 Role subagent를 호출해 워크플로를 진행할 수 있다.

- 상태 전이는 실제로 일한 Role Agent 이름으로 하고 `--dispatched-by <Operator Agent>`를 붙인다.
- 정상 단계(승인, 작업 시작, 검증, 완료)는 `aiops approve`(Owner)와 `aiops task accept` / `aiops task advance`로만 진행한다. `aiops task transition`은 `blocked`, `rework_requested`, `cancelled`, `scoped`, `proposed` 예외에만 쓴다. 막혔던 Task는 `aiops task accept`로 다시 시작한다. 승인 뒤(approved 이후)에 막힌 Task만 다시 시작할 수 있고, 승인 전에 막힌 Task는 Lead Role이 `scoped`로 되돌려 다시 승인받는다.
- Operator Agent는 Execution과 Verification을 직접 하지 않는다.
- Task가 `approved`가 되기 전에는 반드시 Owner(사용자)에게 작업 범위와 일감 승인을 받는다. 승인은 Owner가 `aiops approve` 명령으로 직접 한다. Owner에게 "`! aiops approve T-20261208-007` 을 입력해 주세요"처럼 `aiops orchestrate plan`이 알려 주는 명령을 그대로 안내하고 기다린다(끝자리를 직접 만들어 안내하지 않는다). Owner가 원격(Claude 앱, Remote Control)에서 쓰고 있으면 `!` 셸 명령을 쓸 수 없으므로 슬래시 명령 `/aiops-approve T-20261208-007` 을 함께 안내한다. 다른 Owner 전용 명령도 같다: `/aiops-allow-structure-edit [--minutes N]`, `/aiops-owner <aiops 명령>`(seed, migrate, feedback config, agent rename/migrate-identities). 이 슬래시 명령은 Owner만 입력하고 Agent는 실행하거나 고치지 않는다(guard가 차단한다). 같은 Role 담당이 여럿이라 plan이 `next.receiver_choices`로 멈추면 Owner에게 고르게 하지 않는다. Lead Agent가 역할에 맞는 담당을 Task의 `execution_agent`(검증은 `verification_agent`)에 적고 plan을 다시 확인한 뒤 승인 명령을 안내한다. `aiops approve`와 `--owner-approved`가 붙은 명령은 Agent가 실행하지 않는다. Operator Role을 가진 Agent가 있는 팀의 Task, Operator가 직접 맡은 Task, 팀이 없는 Task는 `--dispatched-by` 없이 진행해도 이 승인이 필요하다. Task의 `team`을 바꿔 이 승인을 피하지 않는다.
- Owner 승인은 기본적으로 해당 Task 브랜치 안의 commit까지 포함한다. push, PR, merge는 프로젝트 운영 방침을 따른다.
- 커밋 메시지는 프로젝트 언어로 쓰고 Role, Agent 이름, Task ID 같은 AI Ops 내용은 넣지 않는다.
- 병렬 진행: Task 수 제한은 없다. 여러 Task가 팀 작업 폴더 하나를 같이 쓰고, 진행 중인 Task끼리 `allowed_paths`가 겹치지 않아야 시작할 수 있다(lifecycle이 막는다). 같은 폴더에서 자기 Task 경로만 stage·commit·되돌리기 한다: `git add -- <경로>`, `git commit -m "..." -- <경로>`. `git add .`·`git add -A`·`git commit -a`·`git checkout .`·`git reset --hard`·`git clean`·경로 없는 `git stash`는 다른 Task의 변경을 섞거나 지우므로 쓰지 않는다(guard가 막는다). 다른 Task가 작업 중이라 빌드가 잠깐 깨지면 원인이 자기 범위 밖인지 확인하고 기다렸다 다시 확인한다. `index.lock` 오류는 잠시 뒤 다시 실행한다.
- 기록보관소: worktree, Task 보고서·실험 폴더, 빌드 산출물을 지우거나 끝난 Task를 보관하기 **전에** `.ai_project/history/`에 기록을 남긴다. `aiops history new <주제> --category <분류> --task <Task ID> --title "<제목>" --summary "<한 줄 요약>"`으로 만들고 배경, Owner 발언(날짜와 원문 그대로), 판단과 이유, 실험 결과(명령·숫자·결론), 지운 것과 복원 방법을 텍스트로 채운 뒤 `aiops history lint`로 확인한다. 로그 원본·json·이미지는 넣지 않는다. 과거 판단이나 지워진 자료의 배경이 필요하면 `.ai_project/history/INDEX.md`를 먼저 grep한다. 지난 기록은 고치지 않고 아래에 "## 정정 (날짜)"로 덧붙인다(guard가 고치기·지우기를 막는다).
- aiops 피드백: aiops 자체가 틀리게 동작하거나(오류, 잘못된 안내, 막힌 흐름) 쓰는 법이 헷갈리면 우회하지 말고 `aiops feedback new --title "<제목>" --kind bug|confusing|request --by "<Agent 이름>" --happened "<현상>"`으로 기록하고 재현 방법·기대 동작·추정 원인·임시 조치 칸을 채운다. 프로젝트 운영 문제(역할 경계, 작업 충돌)는 지금처럼 `.ai_project/ops_issues.md`에 적는다. 판단과 수정은 ai-agent-ops 개발 쪽이 하므로 기록만 한다. 기록한 뒤 `aiops feedback send <FB-ID>`로 보낼 내용(가린 뒤)을 Owner에게 보여 주고 "aiops 개발 쪽에 보낼까요?"라고 제안한다. Owner가 보내라고 하면 `aiops feedback send <FB-ID> --yes`를 실행하고, Owner가 먼저 보내라고 하면 바로 기록하고 보낸다. Owner 말 없이 보내지 않는다. 이슈는 **공개**된다. 처음부터 aiops 동작만 일반적인 말로 쓴다: 실행한 aiops 명령, aiops가 낸 메시지, 기대한 동작, 일반화한 상황(예: "한 팀에 Execution Role Agent가 둘"). 제품 코드·로그 원문, 파일 이름, 고객·회사·제품 기능 이름, Task 제목과 내용, 커밋 번호, 내부 주소는 쓰지 않는다. 프로젝트에서 숨길 말(고객사, 제품 이름 등)은 `.ai_project/ops_feedback/private_words.txt`에 한 줄씩 적어 둔다. `send`는 이런 내용이 보이면 보내지 않고 줄을 알려 주므로 그 부분을 일반적인 말로 고쳐 쓴다. 프로젝트·팀·Agent 이름, 경로, 이메일은 자동으로 가려지고, 더 가릴 말은 `--hide <말>`을 붙인다. Owner에게는 가린 뒤 본문 전체를 보여 준다. `send`가 "보낼 계정: 정해지지 않음"으로 멈추면(gh에 계정이 여럿) 계정을 고르지 말고 Owner에게 어느 계정으로 보낼지 묻는다. Owner가 정하면 `--gh-user <계정>`을 붙이고, 계속 쓸 계정은 Owner가 `aiops feedback config --gh-user <계정>`으로 정해 둔다.
- 프로젝트 점검(테스트) 파일은 Owner 전용 점검이다. Task가 제품 저장소 테스트를 명시적으로 요구하지 않으면 새 점검 파일은 제품 저장소가 아니라 `.ai_project/checks/`에 만들고, 진입점 `.ai_project/checks/run.sh`가 전체 점검을 돌리게 한다. 점검 코드는 점검할 폴더를 `AIOPS_WORKTREE` 환경변수(프로젝트 루트는 `AIOPS_PROJECT_ROOT`)로 받는다. 실행은 `aiops worktree checks TASK_ID --target <프로젝트 루트>`(또는 `--dir <폴더>`)로 한다. 점검 파일을 고치는 Task는 그 파일을 `allowed_paths`에 넣는다. Task가 `done`으로 넘어갈 때 `run.sh`가 Task 작업 폴더 대상으로 자동 실행된다(운영 모델 `done_checks`: `warn` 기본은 실패를 위험으로 기록, `block`은 완료를 막음, `off`는 실행 안 함).

실제 파일 수정, 빌드, 테스트 범위는 Task의 `allowed_paths`가 결정하고, 기준 문서는 `source_of_truth`가 결정한다. 현재 작업 디렉토리와 `allowed_paths`가 다르면 작업 전에 기준 경로를 명확히 보고하고 `allowed_paths` 안에서만 작업한다.

다중 worktree 환경에서는 현재 worktree의 `.ai_project/` 문서를 최신 공용 상태로 가정하지 않는다. 프로젝트에 `canonical_status_ref`가 있으면 작업 시작 전 `aiops status-ref`, `aiops sync-status`, 필요한 경우 `aiops task status TASK_ID --source canonical`로 기준 ref와 SHA를 확인하고 보고한다. `.ai_project/.runtime/status_ref`는 로컬 runtime cache이므로 commit/PR에 포함하지 않는다.

상태 전이에는 `.ai/runtime/role_handoff.md` 기준의 compact transition receipt를 남긴다. 다른 Agent 또는 독립 Role Session으로 책임이 이동할 때만 receiver start context를 추가한다. 이 기록은 Claude 전용 명령이 아니라 Codex도 그대로 이해할 수 있는 Role 기반 계약으로 작성한다.

## 5. 프로젝트 상태 확인

프로젝트가 초기화되어 있으면 아래 문서를 확인한다.

우선 읽기 전용 CLI로 요약 상태를 확인한다.

1. `aiops project snapshot --json`
2. 사람이 읽을 요약이 필요하면 `aiops project health`
3. 상세 점검이 필요하면 `aiops project inspect`
4. 특정 Role 또는 Task 작업이면 `aiops project context --role ROLE --task TASK_ID --json`
5. 문제나 불일치가 있으면 `aiops validate project --strict`

`project snapshot --json`의 `control`, `checks`, `source_refs`를 먼저 확인한다. `control.can_transition`이 false이면 상태 전이를 진행하지 않고, `blocked_actions`와 `checks[].evidence`를 사용자에게 요약한다. `commit`, `push`, `merge`, `deploy`는 snapshot에 허용처럼 보이는 경우가 있더라도 사용자 승인 없이 진행하지 않는다.

작업 전 Action Plan:

- 파일 수정, 상태 전이, lock 변경, handoff 생성, commit, push, PR, merge, deploy, 외부 설정 변경 전에 `aiops action plan --role ROLE --task TASK_ID --intends ACTIONS --paths PATHS --json`을 실행해 의도한 행동을 확인한다.
- `blocked_actions`가 있으면 해당 행동을 진행하지 않고 blocker 이유와 evidence를 사용자에게 요약한다.
- `requires_user_approval`에 포함된 행동은 사용자 승인 전 실행하지 않는다.
- Action Plan은 Claude 전용 절차가 아니라 Codex도 같은 방식으로 따르는 Role 기반 계약이다.

세부 문서 확인이 필요하면 아래를 읽는다.

1. `.ai_project/README.md`
2. `.ai_project/agent_registry.md`
3. `.ai_project/current_context.md`
4. `.ai_project/tasks/`
5. `.ai_project/task_board.md`
6. `.ai_project/source_of_truth.md`
7. `.ai_project/ops_decisions.md`
8. `.ai_project/ops_issues.md`
9. 필요한 report/qa 문서

## 6. Lead / Direction Role

Lead Role 또는 Direction Role은 작업을 정의하고 `.ai_project/tasks/`에 Task를 생성한다.

Lead Role 또는 Direction Role은 제품/일정 영향 검토, source of truth 최종 판단, Task 승인/완료 확정을 담당한다.

새 Task는 `aiops task create`로 `.ai_project/tasks/active/` 또는 `.ai_project/tasks/backlog/`에 만든다. Task 번호는 `--id` 없이 CLI가 고르게 하고 Task 파일을 직접 새로 쓰지 않는다. 여러 팀이 동시에 만들어도 CLI가 번호가 겹치지 않게 잠근다. 기존 프로젝트의 `.ai_project/tasks/` 루트 파일은 legacy Task로 인정한다.

새 요구사항을 받으면 기존 Task Queue와 비교해 추천 priority, 기존 Queue 영향, 의존성, 기존 Task 변경 필요 여부, 사용자 결정 필요 항목을 먼저 정리한다.

기존 Task의 priority, depends_on, 진행 순서를 바꾸기 전에는 사용자 승인을 받는다. `in_progress` Task를 자동으로 중단하거나 밀어내지 않는다.

다음 작업을 안내할 때는 Task ID, workflow, 상태, 담당 Agent, 담당 근거, 열 세션, 사용자 요청을 함께 표시한다. Task 이름만 말하지 않는다.

승인된 Task를 Execution Role에게 넘길 때는 Lead -> Execution 인계 문구를 남긴다.

## 7. Execution Role

Execution Role은 구현 Role이다. `.ai_project/tasks/active/`에서 현재 Role에 할당된 `approved` Task를 확인하고 승인된 범위 안에서만 구현한다. 기존 프로젝트 호환을 위해 `.ai_project/tasks/` 루트의 legacy Task도 함께 확인할 수 있다. `backlog/`와 `archive/`는 실행 후보로 보지 않는다.

`target_role`이 `Execution Role`이 아니고 `target_agent`도 현재 Agent가 아닌 Task는 실행하지 않는다. 현재 `workflow`와 `status`가 Execution Role 전이를 허용하지 않아도 실행하지 않는다. `required_capabilities`가 일부 일치해도 명시적 라우팅 불일치를 덮어쓸 수 없다.

실행 전 `approved_by`, `depends_on`, `locked_by`, `allowed_paths`, `source_of_truth`를 확인한다. 실행 가능한 Task면 lock을 획득하고 하나의 Task만 진행한다.

재작업 요청 상태의 Task는 현재 workflow의 재개 규칙을 확인한다. 기본 workflow에서는 Lead Role이 재개 여부와 범위를 확인한 뒤 `approved`로 전환한 Task를 실행한다.

작업 완료 후 변경 파일, 구현 내용, 검증 결과, 남은 리스크를 보고하고 Task 상태를 `verification_ready`, `target_role: Verification Role`로 갱신한 뒤 프로젝트별 Verification Agent에게 인계하고 lock을 비운다.

Execution Role의 최종 응답에는 Verification Role이 그대로 이어받을 수 있는 `다음 Agent에게 전달할 말` 블록을 포함한다.

## 8. Verification Role

Verification Role은 검증 Role이다. `.ai_project/tasks/active/`에서 현재 Role에 할당된 검증 Task를 확인하고 이전 처리 결과를 독립적으로 검증한다. 기존 프로젝트 호환을 위해 `.ai_project/tasks/` 루트의 legacy Task도 함께 확인할 수 있다. `backlog/`와 `archive/`는 검증 후보로 보지 않는다.

`target_role`이 `Verification Role`이 아니고 `target_agent`도 현재 Agent가 아닌 Task는 검증하지 않는다. 현재 `workflow`와 `status`가 Verification Role 전이를 허용하지 않아도 검증하지 않는다. `required_capabilities`가 일부 일치해도 명시적 라우팅 불일치를 덮어쓸 수 없다.

검증 시작 전 `report_to` 경로의 작업 보고서, `depends_on`, `locked_by`, `source_of_truth`를 확인한다. 검증 가능한 Task면 lock을 획득하고 하나의 Task만 진행한다.

검증 결과는 `PASS`, `PASS_WITH_RISK`, `FAIL`, `BLOCKED` 중 하나로 분류한다. 상태 전이는 현재 Task의 `workflow`, `status`, `target_role`, `target_agent` 조합이 허용하는 범위에서만 수행한다. 다른 Agent 명의의 상태 전이 기록은 작성하지 않는다.

검증 통과 시 Completion Role에게, 수정 또는 차단 시 Lead Role에게 넘기는 `다음 Agent에게 전달할 말` 블록을 남긴다.

## 9. Ops Governance Role

Ops Governance Role은 제품 Task 실행 라인 밖에서 운영 프로세스를 점검한다.

새 프로젝트 또는 기존 프로젝트에 AI Agent 운영 체계를 도입할 때는 `.ai/workflows/ops_migration.md`를 기준으로 `.ai_project/` 초기 구조, 운영 문서, source of truth 매핑, CLAUDE.md 병합안을 준비한다.

기존 운영 프로젝트를 현재 core 기준으로 갱신할 때는 `.ai/bootstrap/migration_runbook.md`를 기준으로 Migration Discovery와 Apply를 분리한다.

Ops Governance Role은 제품 Task 생성, 승인, 상태 변경, 코드 수정, 검증 판정 변경을 하지 않는다.

## 10. 금지사항

- `.ai/` 안의 파일을 만들거나 고치거나 지우지 않는다. 셸 명령, 스크립트, patch, git 명령으로 우회하지 않는다.
- `.ai/` 보호 hook, git pre-commit guard, 읽기 전용 권한을 끄거나 제거하거나 우회하지 않는다.
- `AIOPS_ALLOW_CORE_COMMIT` 환경 변수를 설정하지 않는다. 이 값은 Owner(사용자)만 사용한다.
- `aiops update`, `aiops seed --force`는 Owner(사용자)가 직접 실행한다.
- 사용자 승인 없이 커밋하지 않는다.
- 사용자 승인 없이 push하지 않는다.
- 민감정보를 로그나 문서에 남기지 않는다.

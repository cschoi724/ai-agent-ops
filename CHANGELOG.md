# Changelog

이 문서는 `ai-agent-ops` 템플릿의 버전별 변경 이력을 기록한다.

버전은 아래 기준으로 관리한다.

- Major: 기존 프로젝트 적용 방식과 호환되지 않는 운영 구조 변경
- Minor: 새 Agent, workflow, 템플릿, 운영 규칙 추가 또는 기본 흐름 변경
- Patch: 문구 정리, 충돌 제거, 설명 보강, 누락 수정

## Unreleased

## 0.24.2 - 2026-12-31

### Fixed

- 여러 팀이 main 하나를 같이 쓸 때 다른 팀의 커밋이 이 Task의 범위 밖 변경으로 잡혀 `task accept`/`task advance`가 막히던 문제를 고쳤다(#126, #131). `base_sha` 이후 커밋은 이 Task의 제품 경로를 바꿨거나 메시지에 이 Task ID만 적힌 것만 검사하고, 막을 때 커밋을 알려 준다. 나머지는 `참고:`로 보여 준다. 커밋 안 된 범위 밖 변경은 그대로 막는다.
- 시작한 Task를 `blocked`로 바꿨다가 다시 시작하면 `base_sha`가 새로 적혀 그 전 커밋의 범위 검사가 빠지던 문제를 고쳤다.
- `blocked` Task를 `task accept`로 다시 시작할 때 `--role` 없이는 Lead Role로 보고 거부하던 문제를 고쳤다(#128).
- `task transition`이 `--dispatched-by`를 받아 Operator를 확인하고 Task 기록에 남긴다(#127).
- guard가 경로로 실행한 컴파일된 프로그램을 스크립트로 보고 1MB가 넘으면 막던 문제를 고쳤다(#138).
- 동시에 만든 Task가 같은 번호를 받아 한쪽이 덮어써질 수 있던 문제를 고쳤다. Ubuntu 26.04의 `mkdir`(uutils)은 동시에 실행하면 둘 이상 성공할 수 있어 `flock`으로 바꿨다.

## 0.24.1 - 2026-12-29

### Fixed

- `/aiops-owner seed --force`가 프로젝트의 `.ai` 링크를 자기 자신으로 다시 걸던 문제를 고쳤다. `owner-run`은 링크를 따라간 실제 aiops를 실행하고, `seed`는 core 경로의 링크를 풀어서 쓴다. copy 모드 `.ai` 안의 aiops로 `seed --force`를 하면 core를 지우게 되므로 거부한다.

## 0.24.0 - 2026-12-29

### Added

- Owner slash commands for Claude Code: `/aiops-approve [TASK_ID]`, `/aiops-allow-structure-edit [--minutes N]`, and `/aiops-owner <aiops command>`. They run Owner-only commands when the Owner drives a session from the Claude app over Remote Control, where `! command` shell mode is not available. Claude Code runs the command's shell line when the Owner types the slash command, and the output comes back into the conversation so the agent can continue. `aiops seed` installs them with the Claude adapter (Codex has no equivalent).
- `aiops owner-run --project DIR COMMAND...`, called by those slash commands. It splits the typed arguments shell-style, accepts only Owner commands (`approve`, `guard allow-structure-edit`, `seed`, `migrate`, `feedback config`, `agent rename` / `migrate-identities`), runs them without a shell, prints the output and exit status, and always exits 0.

### Security

- The slash commands set `disable-model-invocation: true`, so the model cannot invoke them. The guard blocks agents from running `aiops owner-run` and from changing `.claude/skills/aiops-approve`, `aiops-allow-structure-edit`, and `aiops-owner`. Guard messages for Owner commands now also name the slash command.

## 0.23.2 - 2026-12-16

### Fixed

- `aiops feedback send` no longer picks a GitHub account silently. It sends with `--gh-user`, then `AIOPS_FEEDBACK_GH_USER`, then the user setting from `aiops feedback config`, then the only gh login. When gh has several logins and none is chosen, it stops before sending and lists them. The preview and the send both show which account is used. Before, an issue could go out under whichever gh account happened to be active (for example a work account).

### Added

- `aiops feedback config [--gh-user LOGIN | --clear]` saves the feedback account once per machine in `$XDG_CONFIG_HOME/aiops/config.json` (default `~/.config/aiops/config.json`), so every project and agent session uses it without shell setup. Setting or clearing it is Owner-only in the guard.

## 0.23.1 - 2026-12-16

### Fixed

- A canonical commit that does not touch a Task (another team's records, a feedback note) no longer makes that Task's `status_ref_sha` stale and blocks `aiops task accept` / `advance` / `transition`. Only when the Task's own file changed in the canonical ref is its status compared, and a short hash of the current commit counts as the same commit. Before, any newer commit blocked every running Task, and `aiops sync-status` did not clear it.
- `aiops task create` stores titles with `: `, `#`, a leading `[`, or quotes instead of failing schema validation.
- `depends_on` gates starting work only, as `runtime/task_queue.md` describes: a Task whose dependency is still open can be scoped and approved ahead, and `aiops task accept` still waits for the dependency.
- An operations root that is not a Git repository no longer gets a `canonical_status_ref` warning, a `needs_canonical_status_ref` readiness, or missing `status_ref_sha` counts from `aiops project health`, `snapshot`, `status-ref`, and `doctor`. Such a root leaves the ref empty by policy.
- `aiops seed` in link mode adds `/.ai` to `.gitignore`, since the link points to this machine's install, and notes when `.ai` is already tracked. When the guard blocks `git rm --cached .ai` or `git restore --staged .ai`, it names the command for the Owner to run.

### Changed

- Bootstrap no longer offers `coordination: single_active_task`, and the default is `parallel_with_locks`. aiops never limited the number of running Tasks; overlapping `allowed_paths` is what blocks a start. Operating models that already say `single_active_task` keep validating.

## 0.23.0 - 2026-12-10

### Added

- Operations root + team repositories as an official layout: the Agent Registry can list `teams: [{team, repository, base_branch}]` so each team keeps its code in its own Git repository while `.ai_project` stays in the operations root. A Task can override with `repository` / `base_branch`. See `policies/team_repository_policy.md`; bootstrap asks about it for `multi_team`.
- `aiops doctor` checks that each team repository exists, is its own Git repository, and has its base branch.

### Fixed

- `aiops task close` works for Tasks in a team repository: it cleans the branch in the team repository, checks the merge against the team base branch, reads the Task status from the operations root (its `canonical_status_ref` when the root is a Git repository, else the local Task file), and keeps a team folder that other Tasks share. Before, it always ran Git in the operations root and failed or looked at the wrong repository.
- The Task folder (`worktree_path`, else the team repository), worktree checks, done checks, and the changed-path check follow the team repository.

## 0.22.0 - 2026-12-09

### Added

- `aiops feedback new` records a problem with aiops itself (bug, confusing guide, request) in `.ai_project/ops_feedback/FB-YYYYMMDD-NNN.md` with the aiops version, install method, and OS filled in. Project agents only record; judging and fixing happens in ai-agent-ops.
- `aiops feedback send FB-ID` first refuses text that looks like project content rather than aiops behavior (product file names, commit-like ids, URLs outside ai-agent-ops, code blocks, long log lines, credentials, and the words in `.ai_project/ops_feedback/private_words.txt`) and names the lines to rewrite. It then shows the issue text with project, team, and Agent names (including unregistered `<Name> Agent` names), paths, and emails masked; with `--yes` it opens a `[aiops-feedback]` issue on the ai-agent-ops repository through `gh` (`--gh-user` / `AIOPS_FEEDBACK_GH_USER` picks the account), or prints a prefilled issue link when `gh` cannot send. Adapters tell agents to offer sending and to send only when the Owner says so.
- Repository side: the `aiops feedback` issue form and `scripts/feedback_inbox.sh` for the developer agent, with the triage steps in DEVELOPMENT.md §7.1.

## 0.21.1 - 2026-12-09

### Added

- `aiops approve TASK_ID --next-agent AGENT` names the next Agent when a team has several Agents with the same Role. Tasks can also name it ahead of approval with `execution_agent` (and `verification_agent` for verification); `--next-agent` wins over the field.
- When the next Agent still cannot be chosen by Role, aiops does not guess (no workload or registry-order fallback). `aiops orchestrate plan` stops with `next.receiver_choices` and tells the Lead Agent to set `execution_agent` before asking the Owner, and `aiops approve` explains the same instead of failing in the lifecycle. The tie message names only the tied Agents.

### Fixed

- Choosing the next Agent now also counts the Task's `required_capabilities` that each Agent declares, so Agents of the same team with different capabilities no longer always tie.
- `aiops approve SUFFIX` narrows a suffix that matches Tasks of several dates to the Tasks waiting for the Owner, and lists full IDs when several remain. Adapters tell agents to pass on the command `aiops orchestrate plan` gives instead of making up a suffix.

## 0.21.0 - 2026-12-08

### Added

- Project checks run automatically before a Task becomes done. When `.ai_project/checks/run.sh` exists, `aiops task advance` to `done` runs it once in the Task's folder (not with `--check`) and keeps the output in `.ai_project/reports/<Task ID>/checks-<time>.log`. The operating model front matter `done_checks` decides what a failure does: `warn` (default) completes the Task and records the failure in the receipt `risks` and `project_checks`, `block` stops the transition, and `off` skips the checks. `done_checks_timeout_minutes` (default 30) ends a hanging run, with its child processes, and counts it as a failure. The default is `warn` because in a shared team folder another Task's work or a folder behind its base branch can also make checks fail.
- A Task records a digest of the project check files and its `done_checks` value when it starts. At done, check files that changed while not in the Task's `allowed_paths`, a removed `run.sh`, or a lowered `done_checks` are recorded as risks the Owner sees in the receipt. They never block, because another Task may change shared checks for good reasons.
- `aiops doctor` shows the ruby version and fails when ruby is missing. The Formula declares ruby (`uses_from_macos`), and CI also runs the tests on Ruby 3.3.
- `aiops doctor` warns about Task locks older than the Task's `lock_timeout_minutes` (default 240) and shows the `aiops task unlock` command for the locking Agent, whose new session can release it. The field was recorded before but never checked.
- `aiops doctor` warns when `.ai_project` is larger than `ops_dir_max_mb` (operating model, default 200) and names the biggest folders.
- `aiops history lint` reports records that look like they contain a credential (GitHub, `sk-`, AWS, and Slack tokens, private keys, and `password=`-style values), with the file and line but never the value. This applies to older records too.
- `aiops doctor` reports Task files whose front matter cannot be read. Listings and orchestrate skip such files, so a broken Task used to look like it did not exist.

### Security

- The Owner approval gate can no longer be skipped. `aiops task transition` now moves a Task only to `proposed`, `scoped`, `blocked`, `rework_requested`, or `cancelled`; approval, work, verification, and done go through `aiops approve`, `aiops task accept`, and `aiops task advance`, which apply Owner approval, evidence, receipts, and done checks. Before, `task transition --to approved` or `--to done` skipped those gates.
- In teams with an Operator, a Task can start (approved to in_progress) only with an Owner approval receipt, so a status edited to approved in the Task file cannot start work. Receipts cannot be written by agents.
- `aiops task accept` resumes a blocked Task (blocked to in_progress) with the same checks as starting it, including the Owner approval receipt and the `allowed_paths` overlap check. Before, teams resumed with `task transition`. Only a Task blocked after approval resumes this way: `task transition --to blocked` records `blocked_from`, and a Task blocked before approval goes back to scoped instead.
- With `workflow_policy: skip_scoped_for_simple_tasks`, `aiops task advance` (or `aiops approve` in Operator teams) moves a light-profile Task from proposed straight to approved, as the policy describes. The approval rules for entering approved still apply.

### Fixed

- `aiops project dashboard --serve` closes its socket outside the signal handler, so stopping it with Ctrl+C or TERM no longer ends it with an error when a thread is waiting on the socket.
- Transition receipts are written read-only, so an overwrite fails even outside the guard. Receipts are never rewritten.
- `aiops status` and `project health` no longer count finished (done or cancelled) Tasks as missing metadata because they have no target Role, and "unresolved decisions" now counts operating model settings left as `pending_decision` (named in the message) instead of every TODO, TBD, or "unresolved" word in reports and records.
- The guard hook blocks a tool call (exit 2) when ruby is missing instead of letting it through unchecked.
- The guard checks shell globs (`*`, `?`, `[...]`) in commands such as `rm` against the paths they match now, so `rm -rf .a*` or `rm -rf .ai_project/hist*` no longer slips past the `.ai/`, receipt, and history protections.
- `find ... -exec rm` (and `-execdir`, `-ok`, and `mv`, `unlink`, `shred`) over the history folder is blocked like `find -delete`.
### Changed

- Unknown `done_checks` values run as `warn` and are recorded as a risk instead of stopping every done. The lifecycle reads the operating model leniently (older table-style models included), so a model without front matter no longer stops Task transitions.
- The front matter reader accepts CRLF files and spaces after the opening `---`.
- The guard expands globs only for the commands whose operands it checks, and reads `**` as the shell does.
- One front matter reader (`runtime/front_matter.rb`) replaces ten copies in the runtime. State-changing commands still stop on a broken file with the same messages; listings skip it.
- `aiops project dashboard`, `snapshot`, `inspect`, `context` and `health` moved from inline Ruby in `bin/aiops` to `runtime/project_*.rb`, sharing one set of readers (`runtime/project_model.rb`). The larger `aiops validate` checks moved to `runtime/validate_*.rb`. Output is unchanged; `bin/aiops` went from about 13,600 to 7,800 lines.

## 0.20.0 - 2026-11-20

### Added

- Project history archive in `.ai_project/history/`. Before agents delete worktrees, Task reports, experiment or build folders, or archive Tasks, they write a small text record of the background, the Owner's exact words, the judgment, experiment results, what was removed, and how to restore it. `INDEX.md` lists one row per record (date, category, title, Task, summary, link) so agents find records with grep. See `policies/history_policy.md`.
- `aiops history new TOPIC --category C --task TASK_ID --title TEXT --summary TEXT` creates a record from the `aiops.history.v1` template and adds its INDEX row. `aiops history index` creates INDEX.md and lists records it does not list yet without rewriting them. `aiops history lint` checks INDEX rows and links, and for new-format records the category, required sections, size (`history_record_max_kb`, default 1024), and text-only files. Older records without front matter only get notes.
- `aiops doctor` reports history lint errors and done or archived Tasks whose report is gone while no history record mentions the Task.
- `aiops migrate --apply` creates `.ai_project/history/INDEX.md` and lists existing records; `aiops migrate --check` reports a missing INDEX as `migration_needed`.
- Adapters and the Lead and Completion roles describe when to write a history record.
- The guard keeps past history records append-only in agent sessions: edits, Write, and apply_patch must keep every existing line, and overwriting redirects, `sed -i`, `tee` without `-a`, `rm`, `mv`, `git rm`, `find -delete`, and patch deletes of past records, record folders, the history folder, or a folder above it are blocked. Records created today, drafts that still have the template's draft mark, new files, and `INDEX.md` stay editable.

## 0.19.1 - 2026-11-19

### Added

- `aiops doctor` warns about running Tasks whose `updated_at` is older than `stale_task_days` (operating model, default 3). A forgotten running Task keeps its `allowed_paths` and blocks other Tasks on those paths.

### Fixed

- The guard finds the project by walking up from the session folder and the tool call folder to the nearest folder with `.ai` or `.ai_project`. A session opened in an app repository or team worktree inside the project (where the git top level has no `.ai`) is now guarded.

## 0.19.0 - 2026-11-19

### Changed

- Parallel Tasks now share one team folder and have no count limit. The Lead splits work into Tasks whose `allowed_paths` do not overlap; a Task cannot start while a running Task of the same team or folder uses an overlapping path. `aiops orchestrate next` reports `start_now` (approved Tasks that can start together) and `waiting` (with the reason) instead of a limit.
- Changed-path checks treat changes inside paths of other running Tasks in the same folder as theirs, so Tasks working side by side do not fail each other's scope check.
- The guard blocks folder-wide git commands in agent sessions because other Tasks share the folder: `git add .`/`-A`/`--all`/`-u`, `git commit -a`/`--all`, `git checkout .`, `git restore .`, `git reset --hard`, `git clean` (except dry run), and `git stash` without a pathspec. Agents stage and commit their own paths (`git commit -m ... -- <paths>`).
- Adapters, the Lead, Execution, and Verification roles, and the aiops-run skill describe the shared-folder workflow.

### Removed

- The per-team running-Task limit `parallel_tasks` (and its Operator-team default of 1), per-Task worktrees, `aiops worktree create` and `aiops worktree merge`, the done gate for active Task worktrees, worktree-based change ranges, `merge_check`, and `next.prepare` in orchestration plans. The guard no longer protects the operating model. `aiops worktree checks` and `.ai_project/checks/` stay.

## 0.18.2 - 2026-11-19

### Added

- `merge_check` in the operating model front matter: a build/test command (one string, or `{ default: CMD, TEAM: CMD }`; an empty team value turns it off for that team) plus `merge_check_timeout_minutes` (default 60). `aiops worktree merge` runs it in the rebased Task worktree, which holds exactly what the base branch becomes, and only fast-forwards the base when it passes. On failure the base stays unchanged, the worktree stays active, and the Task records `merge_check: failed`, `merge_check_sha`, and `merge_check_log` (`.ai_project/reports/<TASK_ID>_merge-check.log`). `merge --check` shows the configured command.
- The guard treats `merge_check` and `merge_check_timeout_minutes` as Owner-only, like `parallel_tasks`.
- Project checks: the Owner's own tests live in `.ai_project/checks/` (entry point `run.sh`) instead of the product repository, so every worktree shares one copy and other developers' suites stay untouched. `aiops worktree checks [TASK_ID] [--dir DIR]` runs them against a working folder and passes `AIOPS_WORKTREE`, `AIOPS_PROJECT_ROOT`, `AIOPS_CHECKS_DIR`, and `AIOPS_TASK_ID` (the merge check gets the same variables). `.ai_project/checks/` paths in `allowed_paths` now count for the running-Task overlap check.
- Adapters, Execution, and Verification roles create new AI-made checks in `.ai_project/checks/` unless a Task asks for product-repository tests, and run `aiops worktree checks` when it exists.

## 0.18.1 - 2026-11-19

### Fixed

- `aiops task create` no longer hands the same Task ID to sessions that create Tasks at the same time. ID allocation and file creation now run under a lock in `.ai_project/.runtime/locks/` (a lock older than one minute is treated as stale), and an ID already used in any queue (active, backlog, archive) is refused.
- Task lookups in `bin/aiops` stop with the list of files when one Task ID matches several Task files instead of silently picking the first. `aiops doctor` warns about each duplicated Task ID (`--strict` fails).
- Adapters tell Lead and Direction sessions to create Tasks only through `aiops task create` without choosing the ID themselves.

## 0.18.0 - 2026-11-18

### Added

- Parallel Tasks. The Owner sets per-team running-Task limits with `parallel_tasks: { TEAM: N }` in the operating model front matter (teams with an Operator default to 1, other teams stay unlimited). When a Task starts (approved -> in_progress) the lifecycle enforces the limit and, for limits above 1, requires the Task's own worktree and no `allowed_paths` overlap with running Tasks of the team. `done` is blocked while the Task worktree is still active.
- `aiops worktree create TASK_ID` creates `.worktrees/<team>-<TASK_ID>` on branch `<team>/<TASK_ID>` from the team base branch and records `worktree_path`, `worktree_role: active`, `base_ref`, `base_sha`, and `branch` in the Task. `aiops worktree merge TASK_ID` rebases the Task branch onto the base, fast-forwards the base (no merge commits; stops on conflicts without changing the base), removes the worktree and branch, and records `worktree_role: merged` and `merged_sha`.
- Changed-path checks for a Task with its own worktree run in that worktree (repository-relative; `.worktrees/<name>/` prefixes in `allowed_paths` are accepted), and after merging use the `base_sha..merged_sha` range.
- `aiops orchestrate next --operator AGENT` lists the Operator team's open Tasks with their next steps, the running count, the limit, and `start_now`. `orchestrate plan` adds `next.prepare` (`aiops worktree create` before starting, `aiops worktree merge` before done).
- `aiops approve --all` approves every Task waiting for the Owner.
- The Claude Code `aiops-execution` and `aiops-verification` subagents run on `model: sonnet`; other Role subagents keep the session model.

### Changed

- The guard protects `parallel_tasks` in `.ai_project/operating_model.md` like Operator Role holders: file-edit tools may change the rest, shell writes are blocked, and the Owner unlocks with `aiops guard allow-structure-edit`. Changing an Operator's `team` now also needs the Owner.
- Role subagents, the `aiops-run` skill, and the adapters describe splitting work within the limit, running Execution subagents in parallel in their worktrees, and merging at completion.

## 0.17.3 - 2026-11-18

### Fixed

- `aiops orchestrate plan` text output quotes arguments, so commands with Agent names that contain spaces can be copied as-is.

### Added

- Add `aiops approve [TASK_ID|SUFFIX] [--target DIR]`, the Owner's short approval command. It finds the project from the current folder, picks the only Task waiting for Owner approval (or matches an ID suffix such as `007`), fills in the team's Operator as `--dispatched-by`, shows the Task, and runs the `--owner-approved` transition. The guard denies it in agent tool calls.
- `aiops orchestrate plan` adds `next.owner_command` (for example `aiops approve 007`) and tells the Owner to type `! aiops approve 007` in Claude Code; adapters and the `aiops-run` skill now ask the Owner for this short command instead of the full `--owner-approved` command.

## 0.17.2 - 2026-11-18

### Changed

- Scope the Operator Owner-approval gate to teams: entering `approved` needs `--owner-approved` when the Task's `team` has an enabled Operator, the acting Agent is an Operator or belongs to such a team, the Task has no `team`, or an Operator has no `team` (or under `--dispatched-by`). Teams without an Operator keep their normal approval flow. `aiops orchestrate plan` follows the same rule.

## 0.17.1 - 2026-11-18

### Changed

- Let agents maintain the Agent Registry: file-edit tools (Claude Code `Edit` / `Write` / `MultiEdit`, Codex `apply_patch`) may change `.ai_project/agent_registry.md` as long as the set of enabled Operator Role holders (name, id, aliases) stays the same. The guard computes the edited content first and denies only Operator Role grants, removals, disables, and renames, plus results with invalid front matter or edits it cannot apply. Shell writes to the registry stay blocked because their result cannot be checked.
- Stop protecting `.ai_project/operating_model.md`; it holds no approval or permission data.
- `aiops guard allow-structure-edit` now unlocks Operator Role changes only, and works outside git by storing the unlock in `.ai_project/.runtime/structure_edit_until` (agents cannot write it).
- Exclude AI tool setup files (`.claude/`, `.codex/`, `.agents/`, `AGENTS.md`, `CLAUDE.md`) from the Task `allowed_paths` check, like `.ai_project/`, so reseeding or migrating does not block in-progress Tasks.

### Fixed

- `aiops migrate --apply` updates the `core_version` / `core_source` front matter keys that `aiops doctor` reads, instead of appending a separate version record when the version table is missing.
- `aiops seed` on a project that already has `.ai_project/` no longer tells the user to start bootstrap; it says to restart agent sessions (and trust the Codex hook once).

## 0.17.0 - 2026-11-18

### Changed

- Add the Owner Role (the user only; cannot be registered for an Agent) and the Operator Role (a permission added to an existing Agent that lets one session drive the workflow by dispatching Role Agents as subagents).
- Add `--dispatched-by AGENT` and `--owner-approved` to `aiops task accept/advance`. Dispatchers must hold Operator Role, never perform or receive Execution/Verification work, and Operator-driven Tasks need Owner approval before `approved`. Receipts record `dispatched_by` and `owner_approved`, handoffs record `dispatched_by`, and Tasks record `approved_by: owner`.
- Allow optional Agent Registry `provider` (`codex`, `claude-code`, `any`) and `runtime` (`session`, `subagent`) fields; strict validation rejects Owner Role entries, Operator-only Agents, and unknown values.
- Default commit rules: Owner Task approval allows commits on that Task branch, commit messages use the project language and exclude AI Ops terms (Role, Agent, Task ID, receipt, handoff, `.ai_project` paths) unless the Owner asks otherwise.
- Merge the AI Ops guard hook into existing `.claude/settings.json` and `.codex/hooks.json` files while preserving every other setting; never replace customized subagents, skills, or existing pre-commit hooks.
- Report core integrity, missing tool extras, and pre-commit guard status in `aiops doctor`; a modified copy-mode core fails doctor and blocks lifecycle transitions, while missing extras stay notes so existing strict CI keeps passing.
- Strengthen both adapters: `.ai/` is never created, edited, or deleted by any Role, guards must not be bypassed, and `aiops update` / `aiops seed --force` are Owner-only.
- Generate the Codex `AGENTS.md` and Claude `CLAUDE.md` adapters from one shared source (`templates/tool_adapters/_source/adapter.md.erb`) so both tools receive identical operating rules.
- Bring the Claude adapter to parity with the Codex adapter: per-Role Execution and Verification rules, lock and routing checks, receiver handoff blocks, template-repository detection, Knowledge Mode, Install Discovery, and Lead requirement intake. The Codex adapter output is unchanged.

### Added

- Add `aiops orchestrate plan TASK_ID [--operator AGENT] [--json]` and `aiops.orchestration_plan.v1`: a read-only planner that tells an Operator session the next Role Agent, subagent, command, verification pass/fail commands, rework count, and whether to stop for the Owner (first-run consent, Task approval, rework limit, blocked or failed checks). Validate with `aiops validate orchestration-plan FILE`.
- Add the `aiops-run` skill for Claude Code and Codex: scope approval, Task approval, dispatched Role subagents, automatic rework within the limit, and an Owner-facing summary, using the project-language commit rules.
- Add the rework limit (default 1). Re-approval after rework keeps the earlier Owner approval within the limit; past it the lifecycle requires `--owner-approved`, which raises the limit recorded in the receipt (and shown as Task `rework_limit`).
- Install the same Role subagents (`aiops-direction`, `aiops-lead`, `aiops-execution`, `aiops-verification`, `aiops-completion`) and skills (`aiops-status`, `aiops-next`, `aiops-handoff`) for Claude Code (`.claude/agents`, `.claude/skills`) and Codex (`.codex/agents`, `.agents/skills`) during `aiops seed`, generated from one shared source; `--no-tool-extras` opts out.
- Add `aiops guard` to protect the `.ai/` constitution folder: Claude Code and Codex `PreToolUse` hooks that deny edits, patches, and write-like shell commands targeting `.ai/` or its resolved core, a git pre-commit guard that rejects staged `.ai/` changes unless the Owner sets `AIOPS_ALLOW_CORE_COMMIT=1`, and `verify-core` integrity checks.
- Record a core digest and make core files read-only when seeding in copy mode.
- Add `scripts/build_adapters.rb` with a `--check` mode, `tests/e2e_adapter_parity.sh`, and a release-check gate that fails when adapters drift from the shared source or from each other.

### Security

- Require Owner approval for every entry into `approved` once any enabled Agent holds Operator Role, with or without `--dispatched-by`.
- Read Owner approval and the rework limit from transition receipts instead of Task fields: a hand-edited `approved_by: owner` or `rework_limit` no longer counts. Owner-approved receipts now record `rework_limit`, and the rework count also counts receipts leaving `rework_requested`.
- Make `--owner-approved` Owner-only: the Claude Code and Codex hooks deny agent commands that carry it, and the `aiops-run` skill hands the command to the Owner to run in their own terminal. Codex hooks do not support an `ask` decision, so both tools use the same deny-and-hand-over flow.
- Protect `.ai_project/agent_registry.md` and `.ai_project/operating_model.md` as Owner-only files. Bootstrap may still create them; changing an existing file needs the Owner to run `aiops guard allow-structure-edit [--minutes N]` (default 30, stored under the git common dir) or edit by hand. `aiops guard lock-structure` locks them again. `aiops agent rename` and `migrate-identities` with `--apply` are Owner-only.
- Deny agent writes to transition receipts, `.git/hooks/`, `.git/config`, and `.git/aiops/` (including the shared git dir of linked worktrees).
- Deny `git commit` / `merge` / `am` with `--no-verify` (including `-n` clusters and abbreviations), `core.hooksPath` changes through `git config`, `git -c`, or `GIT_CONFIG_*`, and `aiops guard write-core-digest`.
- Close shell bypasses in the hook inspector: `cd`/`pushd` into `.ai/`, `$(...)`, backticks, process substitution, `eval`, `sh -c` / `bash -c`, `find -delete` / `-exec`, `tar -x -C`, `unzip -d`, recursive `rm` / `chmod` on a directory that contains a copied core (or the `.ai` link), and shell or interpreter script files that target protected paths.
- Fail closed: an empty, malformed, or non-object hook payload, or an inspector error, now denies the tool call instead of allowing it.
- Never write the pre-commit guard into a custom `core.hooksPath` directory (husky and similar are usually tracked); report `needs_user_decision` with the line to add, and recognize that line once added.

### Upgrade notes

- Existing projects keep working unchanged after the core update: Task lifecycle, `aiops status`, and `aiops validate --strict` results stay the same, and no guard is active until the Owner opts in.
- To enable the new protection, the Owner runs `aiops seed --adapter both` (adds hooks, subagents, skills, and the pre-commit guard). Existing `CLAUDE.md` / `AGENTS.md` are skipped; use `aiops seed --adapter both --force` to replace them with this release's adapters, otherwise `aiops doctor --strict` reports adapter drift. Codex needs a one-time `/hooks` trust.
- `aiops validate --strict` and `aiops doctor` now fail on Agent Registry and operating model schema errors that earlier versions only printed (see Fixed). Run them once before relying on strict CI.
- Projects with an enabled Operator Role now need the Owner to run Task approval commands with `--owner-approved`.

### Fixed

- Stop the guard from treating `.ai_project/...` paths inside interpreter code (`python3 -c`, `ruby -e`) as `.ai/` paths.
- Parse `git -c NAME=VALUE` as a global option in the guard so the real subcommand is inspected.
- Clear `target_agent` and `target_agent_id` when `aiops task transition` hands a Task to a different Role (for example `rework_requested` or `blocked`), so the next Role is no longer blocked by the previous Role's Agent.
- Resolve bootstrap placeholders in the release-check seeded project gate before strict validation; the gate previously passed only because of the failure-reset bug below.
- Make `aiops validate --strict` and `aiops doctor` keep earlier failures; `check_conditional_project_files` reset the shared `failed` shell variable, so Agent Registry and operating model schema errors (and a modified core in doctor) were reported but did not fail the command.
- Keep the requested adapter choice when `aiops seed --adapter both` installs follow-up files; the shared `adapter` shell variable was overwritten by the last adapter.

## 0.16.0 - 2026-08-18

### Added

- Add `aiops agent inspect` and `aiops.agent_identity_audit.v1` to report current and historical Task references to Agent Registry names before lifecycle routing.
- Add optional stable Agent IDs, legacy aliases, Task `target_agent_id`, and Agent ID fields in lifecycle plans, receipts, handoffs, snapshots, and dashboards.
- Add rollback-safe `aiops agent rename` and `aiops agent migrate-identities` plan/apply workflows, immutable local receipts, and four operation schemas.

### Changed

- Make strict project validation fail for unregistered or ambiguous active/backlog `target_agent` references while preserving archived Agent names as historical warnings.
- Share Agent name resolution and duplicate-name rejection between project validation and automated Task lifecycle routing.
- Resolve Agent ownership by stable ID before current name or alias, preserve current Agent proper names in user output, and report legacy active/backlog references as identity migration work.
- Preserve archive Tasks and historical reports during Agent identity changes while synchronizing only Agent Registry and active/backlog Task front matter.

### Fixed

- Keep Agent reference inspection, lifecycle routing, dashboard helpers, and cleanup validation compatible with the supported Ruby 2.6 runtime.
- Make strict release checks propagate seeded-project command failures instead of reporting a false successful gate.
- Validate optional Agent IDs in handoff metadata and reject Agent identity audits whose resolved name and ID do not identify the same Registry record.
- Keep large Agent identity migration tempfiles alive through validation and atomic rename, contain option parsing errors, make check plans locale-stable, and avoid project-local lock writes during read-only checks.

## 0.15.1 - 2026-08-18

### Fixed

- Restore `aiops bootstrap-guide` to the default help as the first-time project entry point, and provide matching localized topic and command help.

## 0.15.0 - 2026-08-14

### Added

- Add provider-aware `aiops model recommend` for Codex, Claude Code, and custom providers with Role/Task risk mapping, session/task/verification/delegated-worker recommendations, effort clamping, alias resolution, allowlist fallback, and advisory-only launch argv.
- Add `aiops.model_catalog.v1`, `aiops.model_overrides.v1`, `aiops.model_recommendation.v1`, validators, and a dated built-in catalog with official provider sources.
- Add `aiops task close TASK_ID` with read-only planning, explicit apply, canonical completion and merge verification, linked worktree/local branch cleanup, optional remote deletion, and resumable local cleanup receipts.
- Add `aiops.task_cleanup_plan.v1`, `aiops.task_cleanup_receipt.v1`, and their validators.
- Add `aiops task profile TASK_ID` with Light, Standard, and Strict workflow recommendations, risk signals, targeted validation argv, Role/report/CI requirements, and `aiops.task_risk_profile.v1` validation.
- Add `aiops.transition_receipt.v1`, a compact Task transition receipt template, and `aiops validate transition-receipt FILE`.
- Add `aiops task accept` and `aiops task advance` with dry-run readiness checks, automatic normal-path routing, compact receipts, cross-worktree locking, and rollback-safe Task/handoff/board updates.
- Add `aiops.task_transition_plan.v1` JSON projection and `aiops validate task-transition-plan FILE`.

### Changed

- Connect model recommendation guidance to `session-guide`, `role prompt`, and terminal Task acceptance without changing existing Task or dashboard machine projections.
- Treat Task completion and Git cleanup as separate lifecycle results; cleanup always requires an explicit apply command, honors project policy, and never rewrites Task status.
- Add optional Task `risk_profile` overrides and workflow `default_profile` values while preventing explicit overrides from lowering schema, security, migration, policy, CI, or release minimums.
- Integrate calculated profiles into Task status, project snapshot, dashboard work views, and lifecycle routing; Light Tasks can move from Execution to Completion while Standard and Strict retain independent Verification.
- Define one persistent Agent identity with registry roles interpreted as assigned roles and the current transition Role recorded as `active_role`.
- Allow continuous same-Agent Role changes when workflow permits while keeping Execution and independent Verification separated by default.
- Define sender and receiver readiness checks before lifecycle transitions and align Task, QA, and handoff reports around one compact receipt.

### Fixed

- Accept configured Claude Code exact/provider model IDs and `[1m]` aliases without producing nullable availability fields, while leaving unresolved floating aliases explicit.
- Reject unknown managed-allowlist providers, unknown override profiles, malformed watched provider config, and recommendation launch argv that does not match the selected provider, model, and effort.
- Apply the complete nested model/profile override structure and merged-provider semantics at recommendation runtime, including auto-discovered project overrides.

- Protect current, shared, dirty, unpushed, unmerged, stale-canonical, configured protected, and GitHub-protected branches during Task cleanup; require Task-owned worktree metadata, bind squash PR evidence to the current branch tip SHA, validate cleanup action sets, and use SHA leases for remote deletion.
- Keep base-less Task Profile recommendations scoped to Task-owned changes while lifecycle allowed-path checks continue to inspect and block unrelated worktree changes.
- Enforce workflow Profile restrictions in low-level Task transitions and project context, include current staged, unstaged, and untracked paths when a Task has no Git base, and fail closed on out-of-scope changes.
- Validate projected Task Profile field types in snapshot and dashboard schemas, cache repeated Git path lookups during snapshot generation, and retain staged lifecycle tempfiles through bundle validation.
- Fail closed when a recorded Task Git base cannot be resolved, validate root-level source files, preserve rollback file modes, retain same-Agent multi-Role routing, and store immutable per-transition receipts referenced consistently by handoffs.
- Make Role prompts prefer the Task's enabled `target_agent`, reject Role/ownership conflicts, and require explicit selection when multiple Agents share a Role.
- Remove remaining workflow instructions that asked Agents to duplicate handoff content in Task files and final responses.

## 0.14.0 - 2026-08-13

### Added

- Headless Chrome dashboard visual regression for Korean desktop and English narrow viewports, with Mermaid, interaction, overflow, browser-error checks, and CI screenshot artifacts.
- Korean-default dashboard locale extension with built-in English labels, project-local `aiops.dashboard_locale.v1` overrides, preset and Local Serve forwarding, and locale-aware user CLI/HTML rendering.
- Optional GitHub PR, required-check, workflow-run, and release-version status in Release Dashboard terminal, HTML, JSON, Local Serve, and the user-facing `aiops release --github` command.
- Built-in and project-local dashboard presets with list, show, add, schema validation, and explicit CLI override support.
- Localhost-only dashboard server with live HTML, JSON, Mermaid endpoints, optional timed refresh, browser opening, security headers, and clean signal shutdown.
- HTML Large Graph Explorer with task search, semantic filters, status toggles, focus/depth controls, and client-side dependency map regeneration.
- HTML-only `--filter-status`, `--filter-agent`, `--filter-role`, and `--filter-workflow` initial filter options.
- User-facing dashboard shortcuts: `aiops status`, `aiops work`, `aiops risks`, `aiops agents`, and `aiops release`.
- User-focused help UX with `aiops help ai`, `aiops help all`, command-specific help topics, and Korean/English help text selection.
- Localized user CLI dashboards with Korean labels, semantic color, progress bars, compact work summaries, risk signals, agent load, and release readiness.

### Fixed

- Strengthen dashboard visual CI to verify lazy Mermaid rendering and Explorer table/map synchronization, and capture exact-size full-page artifacts with all maps expanded.
- Serialize initial and Explorer Mermaid rendering, lazily render collapsed maps, and wrap long project titles on narrow dashboard viewports.
- Keep localized task tables inside a dedicated horizontal scroll region on narrow screens and preserve the existing Korean release-check label.
- Validate dashboard schema `oneOf`, `$ref`, string patterns, property names, and collection bounds; reject invalid GitHub repository presets before execution; and suppress expected non-Git branch lookup errors.
- Dashboard preset validation now rejects non-HTML serve formats, reports expected file errors without Ruby stack traces, and documents all preset add options.
- Keep the local dashboard server alive after client disconnects, bound partial requests with timeout and size limits, return complete overload responses, and reject unknown status filters.
- Keep HTML Explorer result counts, task rows, and dependency nodes on the same filtered task set, serialize Mermaid rerenders, preserve Agent proper names, and reject unknown entity filters.
- User-facing dashboard shortcuts now reject advanced dashboard options that would change the shortcut meaning.
- Quick-help command `--help` routes now match their command-specific help topics.
- User CLI dashboards now localize setup-blocked status, check, action, and reason labels instead of leaking machine fallback text.
- Dashboard JSON risk counts now preserve the snapshot projection contract while user CLI risk summaries can still fall back to health counts for display.
- User CLI setup guidance now avoids broken fallback sentences while preserving technical names such as Adapter and Workflow catalog where useful.
- User CLI preserves Team and Agent proper names, renders missing file and directory guidance naturally, and keeps localized wording out of machine JSON projections.
- Terminal and HTML dashboards localize user-facing next-step messages at render time while preserving their machine JSON values.

## 0.13.0 - 2026-08-10

### Added

- HTML project dashboard output with browser-rendered Mermaid diagrams.
- Scalable dashboard maps with map selection, collapsible sections, and zoom controls.
- Locale catalog based user-facing labels for dashboard status, Role, Team, Agent, workflow, capability, swimlane group, and warning displays.

### Changed

- Work dashboard Mermaid labels now use human-readable display labels while preserving raw internal node IDs.
- Dashboard documentation and schema notes now describe HTML output, visual maps, and localized display label behavior.

### Fixed

- Swimlane map group labels now route through the locale catalog for `agent`, `role`, `status`, and `workflow` grouping.
- Unknown Role, Team, and Agent labels now fall back to readable display text instead of raw snake_case.
- HTML warning and blocker details now avoid exposing known internal field names such as `target_role` and `status_ref_sha`.

## 0.12.0 - 2026-08-07

### Added

- `aiops project dashboard` 명령 추가
- Main Dashboard에서 프로젝트 진행률, readiness, canonical status, Agent/Role 요약, blocker/warning, next command 표시
- Work Dashboard에서 활성 Task의 status, workflow, target role, target agent, lock, 다음 Role Session 후보 표시
- Work Dashboard tree 출력과 dependency/workflow/agents/blockers Mermaid map 출력 추가
- Dashboard semantic color 출력 옵션 추가
- `aiops project dashboard --json`과 `schemas/project_dashboard.schema.json` 추가
- `aiops validate project-dashboard FILE` 명령 추가
- Risk, Agent, Release 전문 dashboard view 추가

### Changed

- `docs/project_state.md`에 dashboard 사용법과 JSON projection 계약 설명 추가
- Dashboard upgrade plan을 6차 완료 상태로 갱신

## 0.11.1 - 2026-08-07

### Changed

- 신규 guided full bootstrap 프로젝트에서 `branch_pr_strategy.md`, `workflow_overrides.md`, `ops_migration_plan.md`를 상황에 맞는 조건부 문서로 판정하도록 정렬
- `doctor`, `validate project`, `project snapshot`, `project health`, `policy evaluate`가 조건부 문서 누락을 서로 다르게 판단하지 않도록 일관성 보강
- `core_version` 비교 시 quote/backtick 포함 값이 현재 core version과 다르다고 오탐되지 않도록 scalar 정규화
- `session-guide`와 `bootstrap-guide`가 `agent_registry.md`의 active/deferred Agent Role과 `current_context.md`의 현재 초점을 표시하도록 개선

### Fixed

- 신규 bootstrap 완료 프로젝트에서 선택 문서가 불필요하게 strict missing/blocker로 처리되던 문제 수정
- `branch_pr` 전략이 실제 활성화된 경우에는 `branch_pr_strategy.md` 누락을 doctor/validate/snapshot/health/policy가 모두 blocker로 판단하도록 보강

## 0.11.0 - 2026-08-06

### Added

- `aiops project snapshot --json` 명령과 `schemas/project_snapshot.schema.json` 추가
- snapshot에 `control`, `checks`, `source_refs`, Agent/user 분리 `next`를 포함해 Agent 통제 신호를 구조화
- `runtime/policy_rules.json`, `schemas/policy_rules.schema.json`, `aiops validate policy-rules` 추가
- policy rule catalog 검증 E2E와 release-check 연결 추가
- `schemas/policy_evaluation.schema.json`, `aiops policy evaluate --json`, snapshot `policy` 평가 요약 추가
- `schemas/action_plan.schema.json`, `aiops action plan --json`, `aiops action validate FILE` 추가

### Changed

- Codex / Claude adapter가 세션 시작 시 `project snapshot --json`을 우선 확인하도록 안내
- `release-check --strict`가 seed된 프로젝트의 snapshot 계약을 검증하도록 강화
- `aiops validate project-snapshot FILE` 명령으로 snapshot JSON Schema 계약을 검증하도록 강화
- snapshot 생성 시 템플릿 placeholder가 YAML 객체로 파싱되어도 문자열 필드 계약을 깨지 않도록 정규화
- snapshot의 `next.command`가 공백 포함 target 경로를 보존하도록 quoting 처리
- `inspect`, `context`, `health`의 핵심 상태 해석을 snapshot 기준과 맞추고 상태 일관성 E2E를 추가
- `project context`의 작업 전 권장 확인 순서가 snapshot을 먼저 읽도록 조정
- Codex / Claude adapter와 Role Session prompt가 실제 작업 전 `aiops action plan`으로 의도, blocker, 승인 필요 항목을 확인하도록 안내 강화
- Action Plan intended action에 `task_lock`, `task_unlock`, `create_pr`, `external_configuration_changes`를 추가해 adapter 안내와 schema 계약을 일치

## 0.10.0 - 2026-08-05

### Added

- `aiops project inspect`, `aiops project inspect --json` 명령 추가
- 프로젝트 상태 조회와 정규화 기준 문서 `docs/project_state.md` 추가
- `aiops validate project --strict`에 Task, Agent, Role, Workflow, Source of Truth, canonical ref 관계 검증 추가
- `aiops validate project --strict`에 Task 상태별 운영 증거 report-only 검증 추가
- `aiops task transition`에 canonical status ref 기반 stale 상태 전이 보호 추가
- `runtime/workflows.json` workflow catalog와 checkpoint/canonical publish 정책 추가
- `aiops validate workflow-catalog` 명령과 `task transition` checkpoint 출력 추가
- `aiops project context --role ROLE [--task TASK_ID] [--json]` Agent Context Contract 출력 추가
- `aiops project health [--json]` 운영 준비도 요약 추가
- 자연어 요청을 Agent가 읽기 전용 CLI로 해석하는 기준 문서 `docs/agent_intent.md` 추가

### Changed

- `aiops task transition`의 허용 전이 기준을 `runtime/workflows.json` workflow catalog와 일치하도록 조정
- `blocked` 상태 전이는 파일 변경 전에 `--blocker`, `--next-decision`을 요구하도록 보강
- `aiops task transition`이 임시 파일 검증 후 원본을 교체하도록 변경해 실패 시 Task 원본을 보존
- `release-check --strict`가 workflow catalog 검증과 CHANGELOG Unreleased 잔여 항목을 확인하도록 강화
- workflow catalog validator가 자료형과 추가 필드 금지 계약을 더 엄격히 확인하도록 강화
- workflow catalog validator가 workflow id, default_workflow, inherits pattern을 schema와 일치하게 검사하도록 보강
- workflow catalog schema가 workflow id key pattern을 명시하도록 보강

## 0.9.0 - 2026-07-31

### Added

- 다중 Agent/worktree 환경에서 최신 공용 Task 상태 기준을 정의하는 `policies/shared_status_policy.md` 추가
- `aiops status-ref`, `aiops sync-status`, `aiops worktree doctor` 명령 추가
- `aiops task status TASK_ID --source canonical`로 canonical ref 기준 Task 상태 조회 지원
- Task/Handoff/Operating Model schema에 `canonical_status_ref`, `status_ref`, `status_ref_sha`, worktree/base ref 필드 추가
- 다중 worktree 상태 동기화 사용법 문서 `docs/shared_status.md` 추가

### Changed

- Role prompt, Codex/Claude adapter, Handoff 템플릿에 stale worktree 경고와 status ref 확인 기준 추가

## 0.8.0 - 2026-07-28

### Changed

- `bootstrap-guide`가 완료된 프로젝트와 신규 프로젝트의 다음 행동을 Role Session 중심으로 안내하도록 개선
- `session-guide`와 `role prompt` 출력에 Role 선택 기준, 인계 기준, 검증 결과 기록 기준을 보강
- `migrate --plan` 출력에 영향 정책, 승인 문구, 다음 명령을 추가해 기존 프로젝트 업데이트 흐름을 명확화
- Quick Start를 bootstrap 이후 `session-guide` / `role prompt` 기반 첫 작업 흐름으로 개편
- Codex / Claude adapter에 AI Ops Agent와 PM/Direction/Lead Role의 책임 경계를 명확히 추가
- Handoff 템플릿과 생성 파일에 다음 Agent의 확인 명령과 Role 검증 기준을 추가

## 0.7.1 - 2026-07-28

### Changed

- README의 stale 버전 표기를 제거하고 `VERSION` / `aiops version` 기준으로 확인하도록 정리
- release note 작성 절차를 `docs/distribution.md`에 추가하고 `--notes-file` 사용을 권장
- 배포 문서의 오래된 tag 예시를 `vX.Y.Z` 기준으로 정리

## 0.7.0 - 2026-07-28

### Added

- 프로젝트 저장소용 GitHub Actions workflow를 생성하는 `aiops ci init` 명령 추가
- AI Ops 프로젝트 CI 템플릿 `templates/ci/github-actions/aiops.yml` 추가
- 외부 runtime 연결 준비를 위한 `adapters/` 문서 추가
- `aiops export runtime` 명령과 `schemas/runtime_export.schema.json` 추가
- Bootstrap 선택 후보 catalog `runtime/bootstrap_options.json`과 `schemas/bootstrap_options.schema.json` 추가

### Changed

- 저장소 CI를 E2E 테스트, release safety, project CI template 검증 job으로 분리
- `aiops release-check --strict`가 shell/schema 구문과 seed된 샘플 프로젝트의 doctor/validate/migrate/knowledge gate를 확인하도록 강화
- Formula 설치 대상에 `adapters/` 포함
- README와 QUICKSTART를 첫 실행 중심으로 단순화하고 상세 설명은 링크 문서로 분리
- Bootstrap 선택 기준을 `bootstrap_reference.md`와 `runtime/bootstrap_options.json`으로 통합
- Team/Role/Board/Coordination/Ownership/Branch 정책 문서를 slim reference로 압축
- Guided Full, Task, Handoff 템플릿을 schema front matter와 필수 운영 필드 중심으로 경량화
- Release package 포함/제외 범위와 `release-check` 필수 파일 기준 정리

### Removed

- 중복 bootstrap 정책 문서를 제거하고 `bootstrap_reference.md`와 structured data로 흡수

## 0.6.4 - 2026-07-23

### Added

- Agent 세션 분리와 보조 위임 기준을 정의하는 `policies/session_orchestration_policy.md` 추가

### Changed

- Codex / Claude adapter, Task Queue, Role Handoff 문서에 session orchestration 기준 연결

## 0.6.3 - 2026-07-22

### Added

- 기존 프로젝트 운영모델 갱신을 위한 `policies/migration_policy.md` 추가
- Migration Discovery / Plan / Apply 절차를 설명하는 `bootstrap/migration_runbook.md` 추가
- `aiops migrate --target DIR`, `--plan`, `--apply` 명령 추가
- migration check / version mismatch / safe apply / product no-touch E2E 테스트 추가

### Changed

- README에 migration 명령과 관련 문서 링크 추가
- Codex / Claude adapter가 migration 요청을 bootstrap과 분리해 처리하도록 갱신
- `aiops migrate`가 `--plan` / `--apply` 동시 지정, blocking 상태, 최신 상태 재적용을 안전하게 처리하도록 개선
- `aiops migrate --apply`가 적용 후 migration-safe verification을 직접 실행하도록 개선

## 0.6.2 - 2026-07-21

### Added

- `aiops validate task FILE` 명령 추가
- `.ai_knowledge/` LLM Wiki workspace 모델, 정책, 템플릿 추가
- `aiops knowledge init`, `aiops knowledge lint`, `aiops knowledge status` 명령 추가
- `policies/versioning_policy.md` 추가
- seed / doctor / Fast Track / invalid Task / validate task / knowledge E2E 테스트 추가
- GitHub Actions 기본 CI 추가

### Changed

- `doctor --strict`가 Fast Track optional 문서를 올바르게 처리하도록 개선
- Task metadata 경고가 strict 실패에 반영되도록 개선
- `.ai_project/operating_model.md`의 `core_version`과 현재 `.ai/VERSION` 불일치를 doctor 경고로 표시
- Bootstrap 선택값에 `knowledge_mode` 추가
- `bootstrap_runbook.md`를 핵심 실행 흐름으로 축소하고 상세 내용은 `bootstrap_reference.md`로 분리
- README를 필수 소개와 5분 시작 중심으로 축소하고 긴 설명은 상세 문서 링크로 이동
- 개발 브랜치 CI에서 pending Formula sha를 허용할 수 있도록 `release-check --allow-pending-release` 옵션 추가

### Removed

- 임시 작업 계획 문서 `design_notes/hardening_and_knowledge_plan.md` 삭제

## 0.6.1 - 2026-07-13

### Added

- `aiops bootstrap-guide` 명령 추가
- bootstrap 전 `.ai/`, adapter 파일, `.ai_project/` 상태를 확인하고 다음 Agent 입력 문구를 안내하는 CLI 흐름 추가
- `.ai_project` 구성 완료 상태에서 활성 Agent/Role 후보, 현재 초점, 첫 Agent 세션 명령 후보를 안내하는 흐름 추가
- `.ai_project` 생성 템플릿을 `fast_track/` 최소 세트와 `guided_full/` 상세 세트로 분리
- Role 전환 시 사용할 표준 handoff 문서와 `다음 Agent에게 전달할 말` 템플릿 추가
- `aiops update` 명령과 Homebrew Formula 초안, 배포 준비 문서 추가
- 초기 배포 전 VERSION, Formula, license, 필수 문서 상태를 확인하는 `aiops release-check` 명령 추가
- Homebrew tap 설치 검증 완료 및 설치 문서를 `brew tap cschoi724/tap` 기준으로 갱신
- Task Markdown metadata를 검증하는 `aiops validate task FILE` 명령 추가
- `.ai_knowledge/`를 생성/점검하는 `aiops knowledge init`, `knowledge lint`, `knowledge status` 명령 추가
- seed / doctor / Fast Track / invalid Task / validate task E2E 테스트와 기본 CI workflow 추가
- core version 기록과 update risk를 다루는 `policies/versioning_policy.md` 추가
- LLM Wiki 기반 `.ai_knowledge/` 계층을 정의하는 Knowledge Model, Policy, 템플릿 추가

### Changed

- README, Quick Start, 설치 문서에 `bootstrap-guide` 사용법 추가
- README와 Quick Start를 초보자용 5분 시작 흐름으로 정리하고 `install -> seed -> doctor -> bootstrap-guide -> bootstrap` 순서를 명확화
- Homebrew `tap`, `trust`, `install` 명령의 의미와 bootstrap 전후 생성 파일 범위를 문서화
- `doctor --strict`가 Fast Track optional 문서를 허용하고 Task metadata 경고를 strict 실패에 반영하도록 개선
- `doctor --strict`가 `.ai_project/operating_model.md`의 `core_version`과 현재 `.ai/VERSION` 불일치를 경고하도록 개선
- Bootstrap 선택값에 `knowledge_mode`를 추가하고 Fast Track 최소 Knowledge Wiki 생성 후보를 문서화
- `bootstrap_runbook.md`를 짧은 핵심 실행 흐름으로 줄이고 상세 내용은 `bootstrap_reference.md`로 분리
- Fast Track bootstrap이 제품 아이디어 발굴을 직접 진행하지 않고, Apply 이후 PM Agent / Direction Role 첫 세션으로 넘기도록 경계 명확화
- Codex와 Claude 어댑터가 같은 Role handoff 규칙으로 Lead / Execution / Verification / Completion 전환을 처리하도록 정리
- 전역 `aiops` symlink 실행 시 실제 core 경로를 따라가도록 CLI 경로 계산 보강
- Formula 설치 대상을 runtime core 파일로 명시해 Homebrew 설치 결과를 안정화

## 0.6.0 - 2026-07-09

### Added

- 로컬 CLI `bin/aiops` 추가
- Claude 호환 어댑터 `templates/tool_adapters/claude/CLAUDE.md` 추가
- 초보자용 `QUICKSTART.md` 추가
- 설치 구조 문서 `docs/installation.md` 추가
- 조직형 AI Agent 운영체계의 최상위 원칙 문서 `constitution.md` 추가
- Organization / Division / Team 기준 문서 `org_model.md` 추가
- Role / Agent / Capability 책임 기준 문서 `role_model.md` 추가
- path / domain / document ownership 기준 문서 `ownership_model.md` 추가
- 병렬 작업, dependency, rework, blocked 조율 문서 `coordination_policy.md` 추가
- project board / team board 기준 문서 `board_model.md` 추가
- Git branch / commit / PR / merge 일반 정책 문서 `branch_pr_policy.md` 추가
- 프로젝트별 운영체계 구성 선택 정책 문서 추가
- 프로젝트 bootstrap 실행 절차 문서 `bootstrap_runbook.md` 추가
- 실제 프로젝트에 `.ai/` 운영체계 템플릿을 설치하는 `install_runbook.md` 추가
- `.ai/`가 없는 프로젝트 최초 1회용 `cold_start_prompt.md` 추가
- Team 구성 패턴과 최소 계약 문서 `team_model.md` 추가
- 프로젝트별 실제 운영 구성 템플릿 `templates/ai_project/operating_model.md` 추가
- 프로젝트별 branch / PR 전략 템플릿 `templates/ai_project/branch_pr_strategy.md` 추가
- Organization, Division, Team, Role, Capability, Workflow, Task 분리 원칙 추가
- 초기 운영 후보를 Development Division / 선택 Team / AI Ops Division으로 정의
- Task metadata 확장 방향으로 `org_unit`, `team`, `team_lead`, `target_role`, `blocks`, `parallel_group` 초안 추가
- vNext 중심 흐름을 Need -> Direction -> Coordination -> Execution -> Verification -> Completion -> Learning / Ops Improvement로 정의
- `scoped`, `verification_ready`, `verification_in_progress`, `verification_passed`, `completion_review` 상태 체계 추가

### Changed

- README를 vNext 조직형 운영체계 진입점으로 개정
- README를 프로젝트 소개, Quick Start, 안전 규칙, 사용 트리거 중심으로 개편
- README를 CLI 기반 seed / doctor / bootstrap 흐름으로 개편
- `aiops doctor`에 strict 모드, adapter drift, `.ai_project` 필수 문서, Task 검증 상태 점검 추가
- 문서 읽기 순서에서 `constitution.md`를 최우선 기준으로 추가
- `org_model.md`를 Division과 조직 책임 중심으로 정리하고 Team 상세 구성은 `team_model.md`로 분리
- 프로젝트별 bootstrap 정책에 단계별 질문 형식, 선택값 기록 규칙, bootstrap 완료 기준 추가
- `bootstrap_runbook.md`에 짧은 bootstrap trigger와 템플릿 저장소/대상 프로젝트 구분 기준 추가
- `install_runbook.md`와 `bootstrap_runbook.md`를 별도 실행 단계로 분리
- 시드 구성 단계의 산출물에 루트 `AGENTS.md` 생성을 명시
- bootstrap 첫 응답에 기준 runbook, `.ai/`, `AGENTS.md`, `.ai_project/`, 자동화 스크립트 여부를 보고하도록 보강
- bootstrap Discovery를 일괄 Draft 제안 방식에서 단계별 질문과 Decision Stack 누적 방식으로 변경
- 최종 Operating Model Draft 전에 Decision Stack Review 단계를 추가
- 빈 프로젝트 첫 세션에서 ai-agent-ops 원본 경로를 알려주는 cold start 기준 추가
- Codex skill-installer 오인을 피하기 위해 사용자 입력 트리거를 `AI Ops 시드 구성해줘`로 변경
- Codex용 `AGENTS.md` 템플릿에서 install trigger와 bootstrap trigger를 분리
- PM/Development/QA Agent를 고정 조직 구조가 아니라 bootstrap Role로 재정의
- `workflow.md`를 PM -> Development -> QA 흐름에서 책임 단계 기반 흐름으로 개정
- `task_queue.md`, `workflows/`, Task 템플릿, Task Board 템플릿을 vNext 상태 체계로 개정
- `capabilities.md`를 Role 기반 capability 체계로 개정
- `agent_registry.md`와 프로젝트 agent registry 템플릿의 capability 매핑을 vNext 기준으로 정리
- project task board 템플릿에 Team Summary, Role Summary, Ownership / Coordination 섹션 추가
- 기존 Development 전용 보고 템플릿을 제거하고 공통 `task_report.md`를 Role 기반 보고로 개편
- QA 템플릿을 QA Agent 고정에서 Verification Role 기준으로 개편
- Team별 운영 구성을 위한 `templates/ai_project/team_context.md` 추가
- `.ai_project` 템플릿을 프로젝트별 선택값과 Team/Role placeholder 중심으로 개편
- 루트 운영 문서를 `core/`, `models/`, `policies/`, `runtime/`, `bootstrap/`으로 재분류
- 프로젝트 bootstrap 앞단에 Start Context와 Readiness Level 분류 흐름 추가

## 0.5.1 - 2026-07-09

### Changed

- Agent Role은 세션 시작 시 부여하고, Task 실행 가능 여부는 Role, workflow, status, target_agent 조합으로 확인하도록 기준 정리
- 프로젝트 디렉토리 구조는 고정하지 않고, 실제 작업 범위는 `allowed_paths`, 기준 문서는 `source_of_truth`가 결정하도록 문구 보강
- PM/Development/QA는 기본 Role 예시이며 프로젝트별 workflow에 따라 Role을 추가/삭제할 수 있음을 명시

## 0.5.0 - 2026-07-07

### Added

- `.ai_project/tasks/active/`, `backlog/`, `archive/YYYY-MM/` Task 보관 구조 기준 추가
- 기존 `.ai_project/tasks/` 루트 Task를 legacy Task로 인정하는 호환 규칙 추가

### Changed

- PM/Development/QA Agent의 Task 탐색 기준을 active 우선, legacy 호환, backlog/archive 제한 탐색으로 정리

## 0.4.1 - 2026-07-03

### Changed

- 기본 workflow에서 `rework_requested`는 PM Agent가 재개 여부와 범위를 확인하는 상태로 정리
- PM Agent가 사용자 승인 또는 기존 승인 범위 내 재개 판단을 반영해 `approved`로 전환하면 담당 Agent가 실행하는 기준 추가
- 특정 workflow가 직접 재작업 전이를 명시하면 해당 workflow를 따를 수 있도록 예외 가능성 유지

## 0.4.0 - 2026-07-03

### Added

- `VERSION` 파일 추가
- 중앙 `CHANGELOG.md` 추가
- 공통 작업 완료 보고 템플릿 `templates/reports/task_report.md` 추가

### Changed

- `.ai_project/reports/`의 기본 보고를 Development 전용 보고에서 공통 Task Report로 일반화
- Task 템플릿의 `report_to` 기본값을 `T-..._dev-report.md`에서 `T-..._task-report.md`로 변경
- QA Agent의 보고 확인 기준을 Development Agent 보고서가 아니라 `report_to` 경로의 작업 보고서로 변경
- QA 인계 기준을 Agent 문서의 고정 규칙이 아니라 `workflow`, `status`, `target_agent` 조합 기준으로 일반화
- 기본 workflow에서는 한 번에 한 단계씩 상태 전이를 수행하고, workflow가 명시적으로 허용한 경우에만 연속 전이를 허용하도록 정리

### Fixed

- PM Agent가 직접 처리한 Task도 공통 작업 보고를 남길 수 있게 보고 기준 보강
- QA Agent가 다른 Agent 명의의 상태 전이 기록을 작성하지 않도록 운영 기준 명확화
- `dev_report.md`를 기본 양식이 아니라 Development Agent 전용 상세 참고 양식으로 재분류

## 0.3.0 - 2026-07-02

### Added

- `workflow`, `status`, `target_agent` 기반 Task 라우팅 기준 추가
- PM Agent가 다음 작업 후보를 안내할 때 담당 Agent, 담당 근거, 열 세션, 사용자 요청 문장을 함께 표시하는 기준 추가

### Changed

- `target_agent`의 의미를 "현재 상태에서 이 Task를 처리할 Agent"로 정리
- Agent별 고정 권한보다 workflow별 상태 전이와 전이 후 `target_agent`를 우선하도록 운영 기준 변경
- Task 실행 기준을 `approved` 여부만이 아니라 `workflow`, `status`, `target_agent`, `required_capabilities` 조합으로 판단하도록 정리

### Fixed

- `target_agent`가 다른 Agent인 Task를 capability만 보고 실행할 수 있는 문제 방지
- QA 통과 후 PM 확정 대기 단계와 `done` 확정 단계를 문서상 분리

## 0.2.0 - 2026-07-01

### Added

- AI Ops Agent 역할과 책임 추가
- 새 프로젝트 또는 기존 프로젝트에 AI Agent 운영 체계를 도입하는 `ops_migration` workflow 추가
- 요구사항 접수 시 기존 Task Queue와 비교해 priority, 의존성, Queue 영향을 먼저 정리하는 기준 추가

### Changed

- AI 운영 마이그레이션 주체를 PM Agent가 아니라 AI Ops Agent로 정리
- `.ai_project/` 초기화와 운영 문서 구조 점검 책임을 AI Ops Agent 중심으로 분리

### Fixed

- 운영 프로세스 관리 책임이 PM Agent와 섞이는 문제를 줄이기 위해 AI Ops Agent를 제품 Task 실행 라인 밖으로 분리

## 0.1.0 - 2026-06-29

### Added

- AI Agent 운영 템플릿 초기 구조 추가
- PM Agent, Development Agent, QA Agent 기본 역할 문서 추가
- Agent registry, capabilities, workflow, task queue 정책 추가
- `.ai_project/` 프로젝트 협업 문서 구조와 템플릿 추가
- Codex용 `AGENTS.md` 어댑터 템플릿 추가
- 프로젝트 핵심 문서 템플릿 추가
- AI Agent 운영 튜토리얼 추가
- 커밋 정책과 문서 거버넌스 기준 추가

### Changed

- 복사/붙여넣기 지시 중심 운영에서 `.ai_project/tasks/` Task Queue 중심 운영으로 방향 정리
- `.ai/`는 템플릿 저장소, `.ai_project/`는 프로젝트 종속 협업 상태로 분리

### Fixed

- 초기 운영에서 Agent별 역할과 산출물, 금지사항, 승인 게이트가 섞이지 않도록 기본 경계 설정

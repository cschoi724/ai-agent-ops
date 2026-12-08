#!/usr/bin/env sh
# Project checks (.ai_project/checks/run.sh) run once before a Task becomes
# done: warn (default) records a failure as a risk, block stops the
# transition, off skips them, and a time limit kills a hanging run.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
tmpdir="$(mktemp -d /tmp/aiops-e2e-done-checks.XXXXXX)"
. "$repo_root/tests/lib/set_status.sh"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmpdir"' EXIT INT TERM

project="$tmpdir/project"
mkdir -p "$project/.ai_project/tasks/active" "$project/.ai_project/reports" "$project/.ai_project/qa" "$project/.ai_project/handoffs"
ln -s "$repo_root" "$project/.ai"

cat > "$project/.ai_project/agent_registry.md" <<'REG'
---
schema: aiops.agent_registry.v1
project: DoneChecksFixture
agents:
  - agent: Lead Agent
    status: enabled
    team: Product Team
    roles:
      - Lead Role
      - Completion Role
    capabilities:
      - planning
      - completion_review
  - agent: Direction Agent
    status: enabled
    team: Product Team
    roles:
      - Direction Role
    capabilities:
      - approval
  - agent: Dev Agent
    status: enabled
    team: Product Team
    roles:
      - Execution Role
    capabilities:
      - implementation
---

# Agent Registry
REG
printf '# Source of Truth\n' > "$project/.ai_project/source_of_truth.md"
printf '# Project Task Board\n' > "$project/.ai_project/task_board.md"

model() {
  printf -- '---\nschema: aiops.operating_model.v1\nproject: DoneChecksFixture\n%s---\n\n# Operating Model\n' "$1" > "$project/.ai_project/operating_model.md"
}

write_task() {
  cat > "$project/.ai_project/tasks/active/$1.md" <<TASK
---
schema: aiops.task.v1
id: $1
title: Done checks fixture
status: completion_review
type: feature
priority: medium
workflow: feature
team: Product Team
target_agent: Lead Agent
target_role: Completion Role
required_capabilities:
  - completion_review
depends_on: []
blocks: []
allowed_paths:
  - src/
source_of_truth:
  - .ai_project/source_of_truth.md
locked_by:
locked_at:
lock_session:
updated_at: 2026-12-01
report_to: .ai_project/reports/$1_task-report.md
qa_to: .ai_project/qa/$1_qa-report.md
---

# Done checks fixture
TASK
}

checks() {
  mkdir -p "$project/.ai_project/checks"
  printf '%s\n' "$1" > "$project/.ai_project/checks/run.sh"
}

status_of() {
  sed -n 's/^status: //p' "$project/.ai_project/tasks/active/$1.md"
}

latest_receipt() {
  ls -t "$project/.ai_project/reports/$1"_completion_review_to_done_*-transition-receipt.json 2>/dev/null | head -1
}

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

model ""

# 1. No run.sh: done as before, nothing recorded.
write_task T-20261201-001
"$repo_root/bin/aiops" task advance T-20261201-001 --target "$project" > "$tmpdir/1.out"
[ "$(status_of T-20261201-001)" = done ] || fail "no checks should still reach done"
grep -q project_checks "$(latest_receipt T-20261201-001)" && fail "no checks should not be recorded"

# 2. Passing checks run in the Task folder with the AI Ops env and are recorded.
checks 'echo "task=$AIOPS_TASK_ID dir=$(pwd) checks=$AIOPS_CHECKS_DIR"; exit 0'
write_task T-20261201-002
"$repo_root/bin/aiops" task advance T-20261201-002 --target "$project" > "$tmpdir/2.out"
[ "$(status_of T-20261201-002)" = done ] || fail "passing checks should reach done"
grep -q '점검: passed' "$tmpdir/2.out" || fail "passing checks should be shown"
receipt="$(latest_receipt T-20261201-002)"
"$repo_root/bin/aiops" validate transition-receipt "$receipt" > /dev/null
ruby -e 'exit(File.stat(ARGV[0]).mode & 0o222 == 0 ? 0 : 1)' "$receipt" || fail "receipts should be written read-only"
ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0])); c = r["project_checks"]; exit(c && c["result"] == "passed" && c["mode"] == "warn" && r["result"] == "passed" ? 0 : 1)' "$receipt" || fail "receipt should record passed checks"
log="$project/$(ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["project_checks"]["log"]' "$receipt")"
grep -q "task=T-20261201-002 dir=$(cd "$project" && pwd -P)" "$log" || grep -q "task=T-20261201-002 dir=$project" "$log" || fail "checks should get the Task id and run in the Task folder"

# 3. --check does not run the checks.
checks 'touch "$AIOPS_PROJECT_ROOT/ran"; exit 1'
write_task T-20261201-003
"$repo_root/bin/aiops" task advance T-20261201-003 --target "$project" --check > "$tmpdir/3.out"
[ -e "$project/ran" ] && fail "--check should not run project checks"
[ "$(status_of T-20261201-003)" = completion_review ] || fail "--check should not change the Task"

# 4. Failing checks in warn mode: done with the failure recorded as a risk.
checks 'echo broken-check-output; exit 1'
"$repo_root/bin/aiops" task advance T-20261201-003 --target "$project" > "$tmpdir/4.out" 2> "$tmpdir/4.err"
[ "$(status_of T-20261201-003)" = done ] || fail "warn mode should still reach done"
grep -q broken-check-output "$tmpdir/4.err" || fail "warn mode should show the last log lines"
receipt="$(latest_receipt T-20261201-003)"
ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0])); exit(r["result"] == "pass_with_risk" && r["project_checks"]["result"] == "failed" && r["risks"].any? { |x| x.start_with?("project checks failed") } ? 0 : 1)' "$receipt" || fail "warn mode should record a risk"

# 5. block mode stops the transition.
model 'done_checks: block
'
write_task T-20261201-004
if "$repo_root/bin/aiops" task advance T-20261201-004 --target "$project" > "$tmpdir/5.out" 2>&1; then
  fail "block mode should stop done when checks fail"
fi
grep -q 'done_checks: block' "$tmpdir/5.out" || fail "block mode should explain the stop"
[ "$(status_of T-20261201-004)" = completion_review ] || fail "block mode should keep the Task status"

# 6. A hanging run is killed at the time limit (with its children).
model 'done_checks: block
done_checks_timeout_minutes: 0.03
'
checks 'sleep 60 & echo "child=$!"; wait'
started="$(date +%s)"
if "$repo_root/bin/aiops" task advance T-20261201-004 --target "$project" > "$tmpdir/6.out" 2>&1; then
  fail "timed out checks should stop done in block mode"
fi
elapsed=$(( $(date +%s) - started ))
[ "$elapsed" -lt 20 ] || fail "time limit should stop the run quickly (took ${elapsed}s)"
grep -q 'timed out' "$tmpdir/6.out" || fail "timeout should be reported"
child="$(sed -n 's/^child=//p' "$project"/.ai_project/reports/T-20261201-004/checks-*.log | tail -1)"
[ -n "$child" ] && kill -0 "$child" 2>/dev/null && fail "child processes should be killed at the time limit"

# 7. off skips the checks.
model 'done_checks: off
'
checks 'touch "$AIOPS_PROJECT_ROOT/ran"; exit 1'
"$repo_root/bin/aiops" task advance T-20261201-004 --target "$project" > "$tmpdir/7.out"
[ -e "$project/ran" ] && fail "off should not run project checks"
[ "$(status_of T-20261201-004)" = done ] || fail "off should reach done"

# 9. A started Task records the checks; done reports checks that changed
#    outside its allowed_paths and a lowered done_checks, without blocking.
model 'done_checks: block
'
checks 'exit 0'
write_task T-20261201-006
task_file="$project/.ai_project/tasks/active/T-20261201-006.md"
set_status "$task_file" approved "Dev Agent" "Execution Role"
"$repo_root/bin/aiops" task accept T-20261201-006 --target "$project" > "$tmpdir/9-accept.out"
start_receipt="$(ls -t "$project"/.ai_project/reports/T-20261201-006_approved_to_in_progress_*-transition-receipt.json | head -1)"
"$repo_root/bin/aiops" validate transition-receipt "$start_receipt" > /dev/null
ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0])); exit(r["project_checks_digest"].to_s.length == 64 && r["done_checks_mode"] == "block" ? 0 : 1)' "$start_receipt" || fail "start should record the checks digest and done_checks"
printf 'exit 0 # loosened\n' > "$project/.ai_project/checks/run.sh"
mkdir -p "$project/.ai_project/checks/__pycache__" && printf x > "$project/.ai_project/checks/__pycache__/c.pyc"
model 'done_checks: warn
'
set_status "$task_file" completion_review "Lead Agent" "Completion Role"
"$repo_root/bin/aiops" task advance T-20261201-006 --target "$project" > "$tmpdir/9.out"
[ "$(status_of T-20261201-006)" = done ] || fail "check changes should not block done"
receipt="$(latest_receipt T-20261201-006)"
ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0])); risks = r["risks"].join("\n"); exit(risks.include?("project checks changed since this Task started") && risks.include?("lowered from block to warn") ? 0 : 1)' "$receipt" || fail "done should report changed checks and the lowered mode"

# 10. A Task whose allowed_paths include the checks may change them; cache files do not count.
write_task T-20261201-007
task_file="$project/.ai_project/tasks/active/T-20261201-007.md"
sed -i.bak 's#^  - src/$#  - .ai_project/checks/#' "$task_file" && rm -f "$task_file.bak"
set_status "$task_file" approved "Dev Agent" "Execution Role"
"$repo_root/bin/aiops" task accept T-20261201-007 --target "$project" > /dev/null
printf 'exit 0 # owned change\n' > "$project/.ai_project/checks/run.sh"
printf y > "$project/.ai_project/checks/__pycache__/c.pyc"
set_status "$task_file" completion_review "Lead Agent" "Completion Role"
"$repo_root/bin/aiops" task advance T-20261201-007 --target "$project" > /dev/null
ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0])); exit(r["risks"].empty? ? 0 : 1)' "$(latest_receipt T-20261201-007)" || fail "owned check changes should not be a risk"

# 11. An older operating model without front matter is read from its table,
#     and a model without done_checks never stops done.
printf '# Operating Model\n\n| key | value |\n|---|---|\n| done_checks | `block` |\n' > "$project/.ai_project/operating_model.md"
checks 'exit 1'
write_task T-20261201-011
if "$repo_root/bin/aiops" task advance T-20261201-011 --target "$project" > "$tmpdir/11.out" 2>&1; then
  fail "a table-style done_checks block should apply"
fi
grep -q 'done_checks: block' "$tmpdir/11.out" || fail "table-style block should explain the stop"
printf '# Operating Model\n\nNo front matter here.\n' > "$project/.ai_project/operating_model.md"
"$repo_root/bin/aiops" task advance T-20261201-011 --target "$project" > "$tmpdir/11b.out" 2>&1 || fail "a model without front matter should not stop done: $(cat "$tmpdir/11b.out")"
[ "$(status_of T-20261201-011)" = done ] || fail "a model without front matter should reach done"

# 12. Blocking and resuming keeps the start baseline, so a lowered mode is still seen.
model 'done_checks: block
'
checks 'exit 0'
write_task T-20261201-012
task_file="$project/.ai_project/tasks/active/T-20261201-012.md"
set_status "$task_file" approved "Dev Agent" "Execution Role"
"$repo_root/bin/aiops" task accept T-20261201-012 --target "$project" > /dev/null
"$repo_root/bin/aiops" task transition T-20261201-012 --target "$project" --to blocked --role "Execution Role" --by "Dev Agent" --blocker "waiting" --next-decision "resume" > /dev/null
grep -q '^blocked_from: in_progress' "$task_file" || fail "blocked should record blocked_from"
sed -i.bak -e 's/^target_agent: .*/target_agent: Dev Agent/' -e 's/^target_role: .*/target_role: Execution Role/' "$task_file" && rm -f "$task_file.bak"
model 'done_checks: off
'
"$repo_root/bin/aiops" task accept T-20261201-012 --target "$project" > "$tmpdir/12.out" || fail "a Task blocked after start should resume"
grep -q '^blocked_from:' "$task_file" && fail "resuming should clear blocked_from"
resume_receipt="$(ls -t "$project"/.ai_project/reports/T-20261201-012_blocked_to_in_progress_*-transition-receipt.json | head -1)"
grep -q project_checks_digest "$resume_receipt" && fail "resuming should not take a new checks baseline"
set_status "$task_file" completion_review "Lead Agent" "Completion Role"
"$repo_root/bin/aiops" task advance T-20261201-012 --target "$project" > /dev/null
ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0])); exit(r["risks"].join("\n").include?("lowered from block to off") ? 0 : 1)' "$(latest_receipt T-20261201-012)" || fail "a mode lowered while blocked should be a risk"

# 13. A Task blocked before approval does not resume with task accept.
write_task T-20261201-013
task_file="$project/.ai_project/tasks/active/T-20261201-013.md"
set_status "$task_file" scoped "Lead Agent" "Lead Role"
"$repo_root/bin/aiops" task transition T-20261201-013 --target "$project" --to blocked --role "Lead Role" --blocker "unclear" --next-decision "rescope" > /dev/null
grep -q '^blocked_from: scoped' "$task_file" || fail "blocked from scoped should be recorded"
sed -i.bak -e 's/^target_agent: .*/target_agent: Dev Agent/' -e 's/^target_role: .*/target_role: Execution Role/' "$task_file" && rm -f "$task_file.bak"
if "$repo_root/bin/aiops" task accept T-20261201-013 --target "$project" > "$tmpdir/13.out" 2>&1; then
  fail "a Task blocked before approval should not start"
fi
grep -q 'blocked before it was approved' "$tmpdir/13.out" || fail "the refusal should explain the reason"

# 14. Unknown done_checks runs as warn and is recorded as a risk.
model 'done_checks: Sometimes
'
write_task T-20261201-014
"$repo_root/bin/aiops" task advance T-20261201-014 --target "$project" > "$tmpdir/14.out" || fail "an unknown done_checks should not stop done"
ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0])); exit(r["risks"].join("\n").include?("is not one of warn, block, off") && r["project_checks"]["mode"] == "warn" ? 0 : 1)' "$(latest_receipt T-20261201-014)" || fail "an unknown done_checks should be a risk"

# 15. workflow_policy skip_scoped_for_simple_tasks: a light Task goes from proposed to approved.
model 'workflow_policy: skip_scoped_for_simple_tasks
'
write_task T-20261201-015
task_file="$project/.ai_project/tasks/active/T-20261201-015.md"
sed -i.bak -e 's/^workflow: .*/workflow: docs/' -e 's/^type: .*/type: docs/' -e 's#^  - src/$#  - docs/#' "$task_file" && rm -f "$task_file.bak"
set_status "$task_file" proposed "Lead Agent" "Lead Role"
"$repo_root/bin/aiops" task advance T-20261201-015 --target "$project" > "$tmpdir/15.out" 2>&1 || fail "skip scoped advance failed: $(cat "$tmpdir/15.out")"
[ "$(status_of T-20261201-015)" = approved ] || fail "a light Task should skip scoped under the policy (got $(status_of T-20261201-015))"
model ''
write_task T-20261201-016
task_file="$project/.ai_project/tasks/active/T-20261201-016.md"
sed -i.bak -e 's/^workflow: .*/workflow: docs/' -e 's/^type: .*/type: docs/' -e 's#^  - src/$#  - docs/#' "$task_file" && rm -f "$task_file.bak"
set_status "$task_file" proposed "Lead Agent" "Lead Role"
"$repo_root/bin/aiops" task advance T-20261201-016 --target "$project" > /dev/null
[ "$(status_of T-20261201-016)" = scoped ] || fail "without the policy proposed should go to scoped"

printf '%s\n' "ok: done checks"

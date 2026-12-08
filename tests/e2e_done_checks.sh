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

# 8. An unknown mode is an error.
model 'done_checks: sometimes
'
write_task T-20261201-005
if "$repo_root/bin/aiops" task advance T-20261201-005 --target "$project" > "$tmpdir/8.out" 2>&1; then
  fail "unknown done_checks should be rejected"
fi
grep -q 'done_checks must be one of' "$tmpdir/8.out" || fail "unknown mode should be explained"

printf '%s\n' "ok: done checks"

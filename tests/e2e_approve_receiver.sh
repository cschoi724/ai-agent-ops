#!/usr/bin/env sh
# aiops approve when a team has several Agents with the same Role: the
# capabilities break ties, the Task can name the next Agent, the Owner can
# name it with --next-agent, and a short number only matches Tasks waiting
# for approval.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
aiops="$repo_root/bin/aiops"
tmpdir="$(mktemp -d /tmp/aiops-e2e-approve-receiver.XXXXXX)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmpdir"' EXIT INT TERM

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

project="$tmpdir/project"
mkdir -p "$project/.ai_project/tasks/active" "$project/.ai_project/tasks/archive" "$project/.ai_project/reports" "$project/.ai_project/qa" "$project/.ai_project/handoffs"
ln -s "$repo_root" "$project/.ai"
printf '# Source of Truth\n' > "$project/.ai_project/source_of_truth.md"

cat > "$project/.ai_project/agent_registry.md" <<'EOF'
---
schema: aiops.agent_registry.v1
project: ReceiverFixture
agents:
  - agent: Lead Agent
    status: enabled
    roles:
      - Lead Role
      - Direction Role
      - Completion Role
      - Operator Role
    capabilities:
      - planning
      - priority_management
      - completion_review
  - agent: App Agent
    status: enabled
    roles:
      - Execution Role
    capabilities:
      - implementation
  - agent: DevOps Agent
    status: enabled
    roles:
      - Execution Role
    capabilities:
      - implementation
      - devops
  - agent: QA Agent
    status: enabled
    roles:
      - Verification Role
    capabilities:
      - qa_review
---

# Agent Registry
EOF

# write_task ID STATUS CAPABILITY [EXECUTION_AGENT]
write_task() {
  cat > "$project/.ai_project/tasks/active/$1.md" <<EOF
---
schema: aiops.task.v1
id: $1
title: Receiver fixture
status: $2
type: feature
priority: medium
workflow: feature
team: Development Team
target_agent: Lead Agent
target_role: Lead Role
execution_agent: ${4:-}
required_capabilities:
  - $3
depends_on: []
blocks: []
allowed_paths:
  - src/$1/
source_of_truth:
  - .ai_project/source_of_truth.md
approved_by:
locked_by:
locked_at:
lock_session:
updated_at: 2026-12-01
report_to: .ai_project/reports/$1_task-report.md
qa_to: .ai_project/qa/$1_qa-report.md
---

# Receiver fixture
EOF
}

field() {
  sed -n "s/^$2: //p" "$project/.ai_project/tasks/active/$1.md" | head -1
}

# 1. Capabilities break the tie: only DevOps Agent declares devops.
write_task T-20261201-001 scoped devops
"$aiops" approve T-20261201-001 --target "$project" > "$tmpdir/1.out" 2>&1 || { cat "$tmpdir/1.out" >&2; fail "approve should pick the Agent with the required capability"; }
[ "$(field T-20261201-001 status)" = approved ] || fail "Task 1 should be approved"
[ "$(field T-20261201-001 target_agent)" = "DevOps Agent" ] || fail "Task 1 should go to DevOps Agent (got $(field T-20261201-001 target_agent))"

# 2. A real tie: the plan stops and asks the Lead to name the Agent by Role;
#    approve never guesses. The Owner can still name one with --next-agent.
write_task T-20261201-002 scoped implementation
"$aiops" orchestrate plan T-20261201-002 --target "$project" --json > "$tmpdir/plan.json"
"$aiops" validate orchestration-plan "$tmpdir/plan.json" > /dev/null || fail "the plan with choices should match its schema"
ruby -rjson -e 'p = JSON.parse(File.read(ARGV[0])); n = p["next"]; exit(p["state"] == "stopped" && p["reason"].include?("execution_agent") && n["receiver_choices"] == ["App Agent", "DevOps Agent"] && !n["owner_command"].include?("--next-agent") ? 0 : 1)' "$tmpdir/plan.json" || { cat "$tmpdir/plan.json" >&2; fail "the plan should stop and ask the Lead to set execution_agent"; }
"$aiops" orchestrate plan T-20261201-002 --target "$project" > "$tmpdir/plan.txt"
grep -q 'Lead Agent가 역할에 맞는 담당을 Task의 execution_agent' "$tmpdir/plan.txt" || { cat "$tmpdir/plan.txt" >&2; fail "the plan should tell the Lead to fill execution_agent"; }
if grep -q 'Owner 승인 필요' "$tmpdir/plan.txt"; then
  fail "the plan should not ask the Owner while the Agent is undecided"
fi
if "$aiops" approve T-20261201-002 --target "$project" > "$tmpdir/2.out" 2>&1; then
  fail "approve without --next-agent should stop on a tie"
fi
grep -q 'execution_agent를 역할에 맞게 채우게' "$tmpdir/2.out" || { cat "$tmpdir/2.out" >&2; fail "the tie should point the Owner to the Lead"; }
[ "$(field T-20261201-002 status)" = scoped ] || fail "a tie should keep the Task scoped"
"$aiops" approve T-20261201-002 --next-agent "App Agent" --target "$project" > "$tmpdir/2b.out" 2>&1 || { cat "$tmpdir/2b.out" >&2; fail "approve --next-agent should approve"; }
[ "$(field T-20261201-002 target_agent)" = "App Agent" ] || fail "--next-agent should choose App Agent"

# 3. The Task names the next Agent with execution_agent.
write_task T-20261201-003 scoped implementation "App Agent"
"$aiops" approve T-20261201-003 --target "$project" > "$tmpdir/3.out" 2>&1 || { cat "$tmpdir/3.out" >&2; fail "execution_agent should choose the Agent"; }
[ "$(field T-20261201-003 target_agent)" = "App Agent" ] || fail "execution_agent should be used"

# 4. An unregistered execution_agent is an error.
write_task T-20261201-004 scoped implementation "Nobody Agent"
if "$aiops" approve T-20261201-004 --target "$project" > "$tmpdir/4.out" 2>&1; then
  fail "an unregistered execution_agent should stop the approval"
fi
grep -q 'execution_agent names an Agent that is not registered: Nobody Agent' "$tmpdir/4.out" || { cat "$tmpdir/4.out" >&2; fail "the error should name the field"; }
rm "$project/.ai_project/tasks/active/T-20261201-004.md"

# 5. A suffix shared by several dates only matches Tasks waiting for the Owner.
write_task T-20261202-009 done devops
write_task T-20261203-009 scoped devops
"$aiops" approve 009 --target "$project" > "$tmpdir/5.out" 2>&1 || { cat "$tmpdir/5.out" >&2; fail "a suffix should match the one Task waiting for approval"; }
[ "$(field T-20261203-009 status)" = approved ] || fail "the waiting Task should be approved"
write_task T-20261204-010 scoped devops
write_task T-20261205-010 scoped devops
if "$aiops" approve 010 --target "$project" > "$tmpdir/6.out" 2>&1; then
  fail "a suffix with two waiting Tasks should not approve"
fi
grep -q 'aiops approve T-20261204-010' "$tmpdir/6.out" && grep -q 'aiops approve T-20261205-010' "$tmpdir/6.out" || { cat "$tmpdir/6.out" >&2; fail "the full IDs should be listed"; }

printf '%s\n' "ok: approve receiver"

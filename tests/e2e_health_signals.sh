#!/usr/bin/env sh
# Health signals count real problems only: finished Tasks without a target
# Role are not "missing metadata", and words such as TODO in reports are not
# undecided settings; operating model values left as pending_decision are.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
tmpdir="$(mktemp -d /tmp/aiops-e2e-health-signals.XXXXXX)"
trap 'rm -rf "$tmpdir"' EXIT INT TERM

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

project="$tmpdir/project"
mkdir -p "$project/.ai_project/tasks/active" "$project/.ai_project/reports"
ln -s "$repo_root" "$project/.ai"

model() {
  printf -- '---\nschema: aiops.operating_model.v1\nproject: SignalsFixture\nbranch_pr: %s\n---\n\n# Operating Model\n' "$1" > "$project/.ai_project/operating_model.md"
}
task() {
  printf -- '---\nschema: aiops.task.v1\nid: %s\ntitle: t\nstatus: %s\nworkflow: feature\ntarget_role: %s\n---\n\n# t\n' "$1" "$2" "$3" > "$project/.ai_project/tasks/active/$1.md"
}
signal() {
  "$repo_root/bin/aiops" project health --target "$project" --json | ruby -rjson -e '
    data = JSON.parse(STDIN.read)
    case ARGV[0]
    when "missing" then puts data.dig("tasks", "missing_metadata")
    when "unresolved" then puts data.dig("summary", "unresolved_decisions")
    when "unresolved_message" then puts data["checks"].find { |c| c["code"] == "unresolved_decisions_present" }.to_h["message"]
    end
  ' "$1"
}

model feature_branch
task T-20261202-001 done ""
task T-20261202-002 cancelled ""
printf '# report\n\nTODO later; TBD; unresolved question in the notes.\n' > "$project/.ai_project/reports/T-20261202-001_task-report.md"
[ "$(signal missing)" = 0 ] || fail "finished Tasks without target_role should not count as missing metadata"
[ "$(signal unresolved)" = 0 ] || fail "words in reports should not count as undecided settings"

task T-20261202-003 approved ""
[ "$(signal missing)" = 1 ] || fail "an open Task without target_role is missing metadata"

model pending_decision
[ "$(signal unresolved)" = 1 ] || fail "a pending_decision setting should count"
signal unresolved_message | grep -q 'branch_pr' || fail "the undecided setting should be named"

printf '# Operating Model\n\n| key | value |\n|---|---|\n| branch_pr | `pending_decision` |\n| project | SignalsFixture |\n' > "$project/.ai_project/operating_model.md"
[ "$(signal unresolved)" = 1 ] || fail "an older table-style model should count undecided settings"
signal unresolved_message | grep -q 'branch_pr' || fail "the undecided table setting should be named"

printf '%s\n' "ok: health signals"

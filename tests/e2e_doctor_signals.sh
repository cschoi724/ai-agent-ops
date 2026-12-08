#!/usr/bin/env sh
# doctor shows the ruby version, warns about Task locks older than their
# lock_timeout_minutes, and warns when .ai_project grows past ops_dir_max_mb.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
tmpdir="$(mktemp -d /tmp/aiops-e2e-doctor-signals.XXXXXX)"
trap 'rm -rf "$tmpdir"' EXIT INT TERM

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

project="$tmpdir/project"
mkdir -p "$project/.ai_project/tasks/active" "$project/.ai_project/reports"
ln -s "$repo_root" "$project/.ai"

model() {
  printf -- '---\nschema: aiops.operating_model.v1\nproject: DoctorSignals\n%s---\n\n# Operating Model\n' "$1" > "$project/.ai_project/operating_model.md"
}
task() {
  printf -- '---\nschema: aiops.task.v1\nid: %s\ntitle: t\nstatus: in_progress\nworkflow: feature\ntarget_role: Execution Role\nlocked_by: %s\nlocked_at: %s\nlock_timeout_minutes: 60\nupdated_at: %s\n---\n\n# t\n' "$1" "$2" "$3" "$(date +%Y-%m-%d)" > "$project/.ai_project/tasks/active/$1.md"
}
doctor() {
  "$repo_root/bin/aiops" doctor --target "$project" > "$tmpdir/doctor.out" 2>&1 || true
}

model ""
task T-20261202-001 "Dev Agent" "$(ruby -e 'print((Time.now - 3 * 3600).utc.strftime("%Y-%m-%dT%H:%M:%SZ"))')"
task T-20261202-002 "QA Agent" "$(ruby -e 'print((Time.now - 5 * 60).utc.strftime("%Y-%m-%dT%H:%M:%SZ"))')"
doctor
grep -q "^ok: ruby [0-9]" "$tmpdir/doctor.out" || fail "doctor should show the ruby version"
grep -q 'warn: stale Task lock T-20261202-001 locked by Dev Agent' "$tmpdir/doctor.out" || { cat "$tmpdir/doctor.out" >&2; fail "an old lock should be reported"; }
grep -q 'aiops task unlock T-20261202-001 --by "Dev Agent"' "$tmpdir/doctor.out" || fail "the unlock command should be shown"
grep -q 'stale Task lock T-20261202-002' "$tmpdir/doctor.out" && fail "a fresh lock should not be reported"
grep -q 'warn: .ai_project is' "$tmpdir/doctor.out" && fail "a small .ai_project should not be reported"

# An unreadable Task file is reported instead of silently skipped.
printf -- '---\nid: T-20261202-003\nstatus: [broken\n---\n' > "$project/.ai_project/tasks/active/T-20261202-003.md"
doctor
grep -q 'warn: unreadable Task file .ai_project/tasks/active/T-20261202-003.md: YAML front matter is not valid' "$tmpdir/doctor.out" || { cat "$tmpdir/doctor.out" >&2; fail "a broken Task file should be reported"; }
rm "$project/.ai_project/tasks/active/T-20261202-003.md"

model 'ops_dir_max_mb: 1
'
mkdir -p "$project/.ai_project/receipts"
dd if=/dev/zero of="$project/.ai_project/receipts/big.bin" bs=1048576 count=2 2>/dev/null
doctor
grep -q 'warn: .ai_project is 2MB (limit 1MB); biggest: receipts/ 2MB' "$tmpdir/doctor.out" || { cat "$tmpdir/doctor.out" >&2; fail "a big .ai_project should be reported with its biggest folders"; }

printf '%s\n' "ok: doctor signals"

#!/usr/bin/env sh
# Operations root + team repositories: .ai_project lives in the operations
# root and each team keeps its code in its own Git repository
# (teams[].repository in the Agent Registry). task close, worktree checks,
# and the Task folder follow the team repository.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
aiops="$repo_root/bin/aiops"
tmpdir="$(mktemp -d /tmp/aiops-e2e-team-repos.XXXXXX)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmpdir"' EXIT INT TERM

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

git_quiet() {
  git "$@" >/dev/null 2>&1
}

# setup_root DIR CANONICAL_REF
setup_root() {
  root="$1"
  mkdir -p "$root/.ai_project/tasks/archive" "$root/.ai_project/tasks/active" "$root/.ai_project/.runtime" "$root/.ai_project/checks"
  cat > "$root/.ai_project/operating_model.md" <<EOF
---
schema: aiops.operating_model.v1
project: TeamRepoFixture
operating_mode: multi_team
team_pattern: cross_functional
canonical_status_ref: $2
---
EOF
  cat > "$root/.ai_project/agent_registry.md" <<'EOF'
---
schema: aiops.agent_registry.v1
project: TeamRepoFixture
teams:
  - team: Silo Alpha
    repository: silos/alpha
    base_branch: main
agents:
  - agent: Alpha Project Agent
    team: Silo Alpha
    status: enabled
    roles:
      - Lead Role
    capabilities:
      - planning
---
EOF
  printf '#!/bin/sh\npwd > "$AIOPS_PROJECT_ROOT/checks-ran-in"\n' > "$root/.ai_project/checks/run.sh"

  remote="$root.remote.git"
  team="$root/silos/alpha"
  git_quiet init --bare --initial-branch=main "$remote"
  git_quiet clone "$remote" "$team"
  git -C "$team" config user.name "AI Ops Test"
  git -C "$team" config user.email "aiops@example.invalid"
  git_quiet -C "$team" checkout -b main
  printf 'base\n' > "$team/app.txt"
  git_quiet -C "$team" add app.txt
  git_quiet -C "$team" commit -m base
  git_quiet -C "$team" push -u origin main
}

# write_task ROOT ID BRANCH [WORKTREE_PATH]
write_task() {
  cat > "$1/.ai_project/tasks/archive/$2.md" <<EOF
---
schema: aiops.task.v1
id: $2
title: Team repository fixture
status: done
type: feature
priority: medium
workflow: feature
team: Silo Alpha
target_agent: Alpha Project Agent
target_role: Lead Role
required_capabilities:
  - implementation
depends_on: []
blocks: []
allowed_paths:
  - app.txt
source_of_truth:
  - .ai_project/operating_model.md
worktree_path: ${4:-}
branch:
  name: $3
  base: main
---

# Team repository fixture
EOF
}

# merged_branch TEAM_REPO BRANCH
merged_branch() {
  git_quiet -C "$1" checkout -b "$2" main
  printf '%s\n' "$2" >> "$1/app.txt"
  git_quiet -C "$1" commit -am "$2"
  git_quiet -C "$1" push -u origin "$2"
  git_quiet -C "$1" checkout main
  git_quiet -C "$1" merge --ff-only "$2"
  git_quiet -C "$1" push origin main
}

# 1. Operations root that is not a Git repository (local Task status).
root="$tmpdir/ops"
setup_root "$root" null
team="$root/silos/alpha"
merged_branch "$team" task/alpha-001
write_task "$root" T-20261210-001 task/alpha-001
"$aiops" task close T-20261210-001 --target "$root" --check --json > "$tmpdir/plan.json" 2> "$tmpdir/plan.err" || { cat "$tmpdir/plan.err" >&2; fail "close --check should work in a team repository"; }
"$aiops" validate task-cleanup-plan "$tmpdir/plan.json" > /dev/null || fail "the plan should match its schema"
grep -q '"method": "git_ancestor"' "$tmpdir/plan.json" || fail "the branch is merged into the team base branch"
grep -q 'team repository' "$tmpdir/plan.json" || fail "the plan should name the team repository"
grep -q 'operations root has no canonical_status_ref' "$tmpdir/plan.json" || fail "a non-Git root uses the local Task status"
"$aiops" task close T-20261210-001 --target "$root" --apply --delete-remote --by "Alpha Project Agent" > "$tmpdir/apply.out" 2>&1 || { cat "$tmpdir/apply.out" >&2; fail "close --apply should clean the team branch"; }
if git -C "$team" show-ref --verify --quiet refs/heads/task/alpha-001; then
  fail "the local Task branch should be deleted in the team repository"
fi
if git -C "$team" ls-remote --exit-code origin task/alpha-001 >/dev/null 2>&1; then
  fail "the remote Task branch should be deleted"
fi
[ -f "$root/.ai_project/.runtime/task_cleanup/T-20261210-001-cleanup-receipt.json" ] || fail "the receipt stays in the operations root"

# 2. An unmerged branch is refused.
git_quiet -C "$team" checkout -b task/alpha-002 main
printf 'wip\n' >> "$team/app.txt"
git_quiet -C "$team" commit -am wip
git_quiet -C "$team" push -u origin task/alpha-002
git_quiet -C "$team" checkout main
write_task "$root" T-20261210-002 task/alpha-002
if "$aiops" task close T-20261210-002 --target "$root" --check > "$tmpdir/unmerged.out" 2>&1; then
  fail "an unmerged team branch should not be closed"
fi
grep -q 'not included in origin/main' "$tmpdir/unmerged.out" || { cat "$tmpdir/unmerged.out" >&2; fail "the refusal should name the team base branch"; }

# 3. A Task in the shared team folder keeps that folder.
git_quiet -C "$team" worktree add -b alpha-team-folder "$root/.worktrees/alpha" main
merged_branch "$team" task/alpha-003
write_task "$root" T-20261210-003 task/alpha-003 .worktrees/alpha
write_task "$root" T-20261210-004 task/alpha-004 .worktrees/alpha
"$aiops" task close T-20261210-003 --target "$root" --check --json > "$tmpdir/shared.out" 2>&1 || { cat "$tmpdir/shared.out" >&2; fail "a shared team folder should not block close"; }
grep -q 'shared team folder' "$tmpdir/shared.out" || { cat "$tmpdir/shared.out" >&2; fail "the plan should keep the shared folder"; }
rm "$root/.ai_project/tasks/archive/T-20261210-004.md"

# 4. Without worktree_path, checks run in the team repository.
mv "$root/.ai_project/tasks/archive/T-20261210-002.md" "$root/.ai_project/tasks/active/"
"$aiops" worktree checks T-20261210-002 --target "$root" > "$tmpdir/checks.out" 2>&1 || { cat "$tmpdir/checks.out" >&2; fail "worktree checks should run"; }
[ "$(cd "$team" && pwd -P)" = "$(cat "$root/checks-ran-in")" ] || fail "checks should run in the team repository (ran in $(cat "$root/checks-ran-in"))"

# 4b. The changed-path check reads the team folder, not the operations root.
printf 'change\n' >> "$team/app.txt"
ruby -I"$repo_root/runtime" -rtask_risk_profile -e '
  root, path = ARGV
  task = TaskWorktree.read_front_matter(path)
  task["base_sha"] = "0000000000000000000000000000000000000000"
  changes = TaskRiskProfiles.git_change_set(task, root)
  exit(changes["repository"] && changes["paths"] == ["app.txt"] ? 0 : 1)
' "$root" "$root/.ai_project/tasks/active/T-20261210-002.md" || fail "changed paths should come from the team repository"
git_quiet -C "$team" checkout -- app.txt

# 5. Operations root that is a Git repository with a canonical status ref.
root2="$tmpdir/ops2"
setup_root "$root2" main
team2="$root2/silos/alpha"
git_quiet -C "$root2" init --initial-branch=main
git -C "$root2" config user.name "AI Ops Test"
git -C "$root2" config user.email "aiops@example.invalid"
printf 'silos/\n.ai_project/.runtime/\n' > "$root2/.gitignore"
merged_branch "$team2" task/alpha-010
write_task "$root2" T-20261210-010 task/alpha-010
git_quiet -C "$root2" add .gitignore .ai_project
git_quiet -C "$root2" commit -m "ops status"
"$aiops" task close T-20261210-010 --target "$root2" --check --json > "$tmpdir/root2.out" 2>&1 || { cat "$tmpdir/root2.out" >&2; fail "close should read the status from the operations root"; }
grep -q 'done locally and in main' "$tmpdir/root2.out" || { cat "$tmpdir/root2.out" >&2; fail "the status ref of the operations root should be checked"; }
sed -i.bak 's/^status: done$/status: in_progress/' "$root2/.ai_project/tasks/archive/T-20261210-010.md" && rm -f "$root2/.ai_project/tasks/archive/T-20261210-010.md.bak"
git_quiet -C "$root2" commit -am "not done in canonical"
sed -i.bak 's/^status: in_progress$/status: done/' "$root2/.ai_project/tasks/archive/T-20261210-010.md" && rm -f "$root2/.ai_project/tasks/archive/T-20261210-010.md.bak"
if "$aiops" task close T-20261210-010 --target "$root2" --check > "$tmpdir/root2b.out" 2>&1; then
  fail "a Task that is not done in the operations root status ref should not close"
fi
grep -q 'canonical Task status must be done' "$tmpdir/root2b.out" || { cat "$tmpdir/root2b.out" >&2; fail "the refusal should name the canonical status"; }

# 6. doctor reports each team repository.
"$aiops" doctor --target "$root2" > "$tmpdir/doctor.out" 2>&1 || true
grep -q 'ok: team Silo Alpha repository silos/alpha (base main)' "$tmpdir/doctor.out" || { cat "$tmpdir/doctor.out" >&2; fail "doctor should report the team repository"; }
rm -rf "$root2/silos/alpha/.git"
"$aiops" doctor --target "$root2" > "$tmpdir/doctor2.out" 2>&1 || true
grep -q 'warn: team Silo Alpha repository is not a Git repository' "$tmpdir/doctor2.out" || fail "doctor should warn about a team folder that is not a repository"
if "$aiops" task close T-20261210-010 --target "$root2" --check > "$tmpdir/notrepo.out" 2>&1; then
  fail "close should stop when the team folder is not its own repository"
fi
grep -q 'team repository is not its own Git repository' "$tmpdir/notrepo.out" || { cat "$tmpdir/notrepo.out" >&2; fail "the error should name the team repository"; }

# A non-Git operations root reads its one .ai_project directly, so health
# and status-ref do not ask for canonical_status_ref.
"$repo_root/bin/aiops" project health --target "$tmpdir/ops" --json >"$tmpdir/ops-health.json"
grep -q '"canonical_status_ref_not_needed"' "$tmpdir/ops-health.json" || {
  printf '%s\n' "non-Git operations root should not need canonical_status_ref" >&2
  exit 1
}
if grep -q '"canonical_status_ref_unresolved"\|"needs_canonical_status_ref"' "$tmpdir/ops-health.json"; then
  printf '%s\n' "non-Git operations root should not warn about canonical_status_ref" >&2
  exit 1
fi
"$repo_root/bin/aiops" status-ref --target "$tmpdir/ops" | grep -q 'canonical_status_ref: not_needed' || {
  printf '%s\n' "status-ref should say canonical_status_ref is not needed" >&2
  exit 1
}

printf '%s\n' "ok: team repositories"

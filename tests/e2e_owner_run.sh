#!/usr/bin/env sh
# Owner slash commands: seed installs /aiops-approve, /aiops-allow-structure-edit
# and /aiops-owner for Claude Code only, the model cannot invoke them, and their
# !`...` line runs `aiops owner-run`, which accepts only Owner commands.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
aiops="$repo_root/bin/aiops"
tmpdir="$(mktemp -d /tmp/aiops-e2e-owner-run.XXXXXX)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmpdir"' EXIT INT TERM
XDG_CONFIG_HOME="$tmpdir/config"
export XDG_CONFIG_HOME

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

project="$tmpdir/My Project"
mkdir -p "$project"
"$aiops" seed --target "$project" --core "$repo_root" --adapter both > "$tmpdir/seed.out"

# 1. Claude gets the three Owner commands; Codex does not.
for name in aiops-approve aiops-allow-structure-edit aiops-owner; do
  skill="$project/.claude/skills/$name/SKILL.md"
  [ -f "$skill" ] || { cat "$tmpdir/seed.out" >&2; fail "seed should install $name for Claude"; }
  grep -q '^disable-model-invocation: true$' "$skill" || fail "$name must not be invocable by the model"
  grep -q '^!`"${CLAUDE_PROJECT_DIR}/.ai/bin/aiops" owner-run --project "${CLAUDE_PROJECT_DIR}" ' "$skill" || fail "$name should run owner-run"
  grep -q '^allowed-tools: Bash("${CLAUDE_PROJECT_DIR}/.ai/bin/aiops" owner-run \*)$' "$skill" || fail "$name should pre-approve only owner-run"
  [ ! -e "$project/.agents/skills/$name" ] || fail "$name is Claude only"
done

# Expand a skill's !`...` line the way Claude Code does (project dir and the
# typed argument string), then run it in a shell.
run_skill() {
  name="$1"
  arguments="$2"
  line="$(sed -n 's/^!`\(.*\)`$/\1/p' "$project/.claude/skills/$name/SKILL.md")"
  [ -n "$line" ] || fail "$name has no !\` line"
  CLAUDE_PROJECT_DIR="$project" ARGS="$arguments" LINE="$line" ruby -e '
    line = ENV["LINE"].gsub("${CLAUDE_PROJECT_DIR}", ENV["CLAUDE_PROJECT_DIR"]).gsub("$ARGUMENTS", ENV["ARGS"])
    exec("sh", "-c", line)
  '
}

# 2. /aiops-owner runs an allowed command from the typed string and shows the result.
run_skill aiops-owner "feedback config --gh-user home-acct" > "$tmpdir/config.out"
grep -q '^\$ aiops feedback config --gh-user home-acct$' "$tmpdir/config.out" || { cat "$tmpdir/config.out" >&2; fail "owner-run should echo the command"; }
grep -q '^결과: 성공 (exit 0)$' "$tmpdir/config.out" || { cat "$tmpdir/config.out" >&2; fail "owner-run should report success"; }
grep -q '"feedback_gh_user": "home-acct"' "$XDG_CONFIG_HOME/aiops/config.json" || fail "the Owner command should run"

# 3. Quoted words stay one argument.
run_skill aiops-owner 'feedback config --gh-user "two words"' > "$tmpdir/quoted.out"
grep -q '^결과: 실패 (exit 1)$' "$tmpdir/quoted.out" || { cat "$tmpdir/quoted.out" >&2; fail "a quoted login should reach aiops as one word and be refused there"; }

# 4. Commands that are not Owner commands are refused without running.
run_skill aiops-owner "task create --title x" > "$tmpdir/refused.out"
grep -q '^결과: 실행하지 않음$' "$tmpdir/refused.out" || { cat "$tmpdir/refused.out" >&2; fail "a non-Owner command should be refused"; }
grep -q 'aiops approve ...' "$tmpdir/refused.out" || fail "the refusal should list the Owner commands"
run_skill aiops-owner "" > "$tmpdir/empty.out"
grep -q '^결과: 실행하지 않음$' "$tmpdir/empty.out" || fail "an empty command should be refused"

# 5. /aiops-approve and /aiops-allow-structure-edit run their command in the project.
run_skill aiops-approve "" > "$tmpdir/approve.out"
grep -q '^\$ aiops approve$' "$tmpdir/approve.out" || { cat "$tmpdir/approve.out" >&2; fail "/aiops-approve should run aiops approve"; }
grep -q "^(폴더: $project)$" "$tmpdir/approve.out" || fail "owner-run should run in the project"
grep -q '^결과: ' "$tmpdir/approve.out" || fail "/aiops-approve should report a result"
run_skill aiops-allow-structure-edit "--minutes 5" > "$tmpdir/structure.out"
grep -q '^\$ aiops guard allow-structure-edit --minutes 5$' "$tmpdir/structure.out" || { cat "$tmpdir/structure.out" >&2; fail "/aiops-allow-structure-edit should pass its options"; }
grep -q '^결과: ' "$tmpdir/structure.out" || fail "/aiops-allow-structure-edit should report a result"

# 6. owner-run always exits 0 so the slash command shows the output, and it
#    notices an argument string that Claude Code did not substitute.
"$aiops" owner-run --project "$project" '$ARGUMENTS' > "$tmpdir/raw.out" || fail "owner-run should exit 0"
grep -q 'ARGUMENTS' "$tmpdir/raw.out" && grep -q '^결과: 실행하지 않음$' "$tmpdir/raw.out" || { cat "$tmpdir/raw.out" >&2; fail "an unsubstituted argument should be refused"; }
"$aiops" owner-run --project "$tmpdir/missing" approve > "$tmpdir/missing.out" || fail "owner-run should exit 0"
grep -q '^결과: 실행하지 않음$' "$tmpdir/missing.out" || fail "a missing project should be refused"

# 7. /aiops-owner seed --force runs through the project's .ai link. It must
#    relink .ai to the real core, never to the project's own .ai path.
real_core="$(cd "$repo_root" && pwd -P)"
run_skill aiops-owner "seed --adapter both --force --target ." > "$tmpdir/reseed.out"
grep -q '^결과: 성공 (exit 0)$' "$tmpdir/reseed.out" || { cat "$tmpdir/reseed.out" >&2; fail "seed --force through /aiops-owner should succeed"; }
[ "$(readlink "$project/.ai")" = "$real_core" ] || { ls -la "$project/.ai" >&2; fail "seed --force through .ai should link .ai to the real core"; }
[ -f "$project/.ai/VERSION" ] || fail ".ai should still reach the core after seed --force"

# 8. A copy-mode .ai cannot reseed itself: seed --force would delete the core it runs from.
copy_project="$tmpdir/Copy Project"
mkdir -p "$copy_project"
"$aiops" seed --target "$copy_project" --core "$repo_root" --mode copy --adapter claude > "$tmpdir/copy-seed.out"
if "$copy_project/.ai/bin/aiops" seed --target "$copy_project" --mode copy --force > "$tmpdir/copy-reseed.out" 2>&1; then
  fail "seed --force from the project's own .ai copy should be refused"
fi
grep -q "core is the project's own .ai copy" "$tmpdir/copy-reseed.out" || { cat "$tmpdir/copy-reseed.out" >&2; fail "the refusal should explain why"; }
[ -f "$copy_project/.ai/VERSION" ] || fail "the refused seed must leave .ai in place"
chmod -R u+w "$copy_project/.ai"

printf '%s\n' "ok: owner run"

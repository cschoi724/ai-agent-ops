#!/usr/bin/env sh
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
tmpdir="$(mktemp -d /tmp/aiops-e2e-seed.XXXXXX)"
trap 'rm -rf "$tmpdir"' EXIT INT TERM

"$repo_root/bin/aiops" seed --target "$tmpdir" --core "$repo_root" --adapter both >/tmp/aiops-e2e-seed.out

[ -L "$tmpdir/.ai" ] || {
  printf '%s\n' "missing .ai symlink" >&2
  exit 1
}

[ -f "$tmpdir/AGENTS.md" ] || {
  printf '%s\n' "missing AGENTS.md" >&2
  exit 1
}

[ -f "$tmpdir/CLAUDE.md" ] || {
  printf '%s\n' "missing CLAUDE.md" >&2
  exit 1
}

grep -Eq '^\.ai_project/\.runtime/$' "$tmpdir/.gitignore" || {
  printf '%s\n' "missing AI Ops runtime cache gitignore rule" >&2
  exit 1
}

# A link-mode .ai points to this machine's install; it is ignored, not committed.
grep -Eq '^/\.ai$' "$tmpdir/.gitignore" || {
  printf '%s\n' "missing .ai link gitignore rule" >&2
  exit 1
}
"$repo_root/bin/aiops" seed --target "$tmpdir" --core "$repo_root" --adapter both >/dev/null
[ "$(grep -Ec '^/\.ai$' "$tmpdir/.gitignore")" -eq 1 ] || {
  printf '%s\n' "reseeding should not repeat the .ai link rule" >&2
  exit 1
}
copy_project="$tmpdir/copy-project"
mkdir -p "$copy_project"
"$repo_root/bin/aiops" seed --target "$copy_project" --core "$repo_root" --adapter codex --mode copy --no-tool-extras >/dev/null
if grep -Eq '^/\.ai$' "$copy_project/.gitignore"; then
  printf '%s\n' "copy-mode .ai should not be ignored" >&2
  exit 1
fi

"$repo_root/bin/aiops" doctor --target "$tmpdir" --strict >/tmp/aiops-e2e-seed-doctor.out

printf '%s\n' "ok: seed both and doctor strict"

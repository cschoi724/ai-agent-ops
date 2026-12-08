#!/usr/bin/env sh
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"

printf '%s\n' "== shell syntax =="
sh -n "$repo_root/bin/aiops"

printf '%s\n' "== schema syntax =="
if command -v ruby >/dev/null 2>&1; then
  ruby -rjson -e 'ARGV.each { |path| JSON.parse(File.read(path)); puts "ok: #{path}" }' "$repo_root"/schemas/*.schema.json
  for ruby_file in "$repo_root"/runtime/*.rb "$repo_root"/scripts/*.rb; do
    ruby -cw "$ruby_file"
  done
else
  printf '%s\n' "skip: ruby not found; schema syntax check skipped"
fi

printf '%s\n' "== release check =="
if git -C "$repo_root" diff --quiet && git -C "$repo_root" diff --cached --quiet; then
  "$repo_root/bin/aiops" release-check --strict --allow-pending-release
else
  printf '%s\n' "skip: release-check requires a clean tracked working tree"
fi

printf '%s\n' "== e2e tests =="
for test_script in "$repo_root"/tests/e2e_*.sh; do
  printf '%s\n' "-- $(basename "$test_script")"
  if ! sh "$test_script"; then
    # A test can stop without a message (set -e on a silent command); run it
    # again with a trace so CI logs show where it stopped.
    printf '%s\n' "FAIL: $(basename "$test_script"); trace of a second run:" >&2
    sh -x "$test_script" 2>&1 | tail -60 >&2 || true
    exit 1
  fi
done

printf '%s\n' "ok: all tests passed"

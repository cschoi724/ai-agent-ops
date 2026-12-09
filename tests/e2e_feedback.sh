#!/usr/bin/env sh
# aiops feedback: agents record problems with aiops itself, and the send step
# masks project details and opens a GitHub issue (a fake gh here) or prints a
# prefilled issue link.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
aiops="$repo_root/bin/aiops"
tmpdir="$(mktemp -d /tmp/aiops-e2e-feedback.XXXXXX)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmpdir"' EXIT INT TERM

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

project="$tmpdir/AcmeBank"
mkdir -p "$project/.ai_project"
cat > "$project/.ai_project/agent_registry.md" <<'REG'
---
schema: aiops.agent_registry.v1
project: AcmeBank App
agents:
  - agent: Echo Execution Agent
    team: Silo Echo
    status: enabled
    roles:
      - Execution Role
---
REG

today="$(date +%Y%m%d)"
id="FB-$today-001"

# 1. new writes a record with the environment filled in. Agent names, team
#    names, the project path, and emails are masked when sending.
"$aiops" feedback new --target "$project" --title "approve stops for Echo Execution Agent" --kind bug --by "Echo Execution Agent" \
  --happened "AcmeBank App in $project failed at aiops approve; Silo Echo has two Execution Role Agents; mail dev@acme.example; see task_lifecycle.rb and https://github.com/cschoi724/ai-agent-ops/issues/1" \
  --expected "approve picks the Agent" > "$tmpdir/new.out"
record="$project/.ai_project/ops_feedback/$id.md"
[ -f "$record" ] || { cat "$tmpdir/new.out" >&2; fail "new should create $id"; }
grep -q '^schema: aiops.ops_feedback.v1$' "$record" || fail "record schema"
grep -q "^aiops_version: $(cat "$repo_root/VERSION")$" "$record" || fail "record should keep the aiops version"
grep -q '^issue_url:$' "$record" || fail "a new record is not sent"
grep -q "aiops feedback send $id --yes" "$tmpdir/new.out" || fail "new should say how to send after the Owner agrees"

# 2. A second record on the same day gets the next number; bad kinds stop.
"$aiops" feedback new --target "$project" --title "second" > /dev/null
[ -f "$project/.ai_project/ops_feedback/FB-$today-002.md" ] || fail "the second record should be 002"
if "$aiops" feedback new --target "$project" --title "x" --kind nope > /dev/null 2>&1; then
  fail "an unknown kind should stop"
fi
if "$aiops" feedback send "FB-$today-002" --target "$project" > "$tmpdir/empty.out" 2>&1; then
  fail "a record without 현상 should not be sent"
fi

# 3. Project details that masking cannot catch stop the send: product file
#    names, commit-like ids, outside URLs, code blocks, credentials, and the
#    words listed in private_words.txt (created by new).
words="$project/.ai_project/ops_feedback/private_words.txt"
[ -f "$words" ] || fail "new should create private_words.txt"
printf 'KitePay\n' >> "$words"
cp "$record" "$tmpdir/clean.md"
cat > "$tmpdir/leak.txt" <<'LEAK'
KitePay checkout breaks in Sources/Pay/CheckoutView.swift after 5c11a9cff, see https://jira.acme.example/PAY-1 and token ghp_abcdefghijklmnopqrstuvwxyz0123456789AB
```
let secret = 1
```
LEAK
ruby -e 'path, leak = ARGV; text = File.read(path); text.sub!(/(## 추정 원인\n\n)\(작성 전\)/) { "#{$1}#{File.read(leak)}" } or abort "no cause section"; File.write(path, text)' "$record" "$tmpdir/leak.txt"
if "$aiops" feedback send "$id" --target "$project" > "$tmpdir/leak.out" 2>&1; then
  fail "project details should stop the send"
fi
for reason in "CheckoutView.swift" "5c11a9cff" "jira.acme.example" "GitHub token" "코드 블록" "KitePay"; do
  grep -qF "$reason" "$tmpdir/leak.out" || { cat "$tmpdir/leak.out" >&2; fail "the check should name $reason"; }
done
if grep -q 'task_lifecycle.rb\|cschoi724/ai-agent-ops' "$tmpdir/leak.out"; then
  fail "aiops file names and the ai-agent-ops URL are allowed"
fi
cp "$tmpdir/clean.md" "$record"

# 4. Without --yes, send only shows the masked text.
"$aiops" feedback send "$id" --target "$project" --hide "two Execution" > "$tmpdir/preview.out"
for secret in "AcmeBank" "$project" "dev@acme.example" "Echo Execution Agent" "Silo Echo" "two Execution"; do
  if grep -qF "$secret" "$tmpdir/preview.out"; then
    cat "$tmpdir/preview.out" >&2
    fail "the preview should mask $secret"
  fi
done
grep -q '\[aiops-feedback\] approve stops for <agent>' "$tmpdir/preview.out" || { cat "$tmpdir/preview.out" >&2; fail "the title should be masked and prefixed"; }
grep -q '<email>' "$tmpdir/preview.out" && grep -q '<team>' "$tmpdir/preview.out" && grep -q '<hidden>' "$tmpdir/preview.out" || fail "masks should be labeled"
grep -q '^issue_url:$' "$record" || fail "the preview should not send"

# 5. --yes sends through gh and records the issue URL.
mkdir -p "$tmpdir/bin"
cat > "$tmpdir/bin/gh" <<'GH'
#!/usr/bin/env sh
printf '%s\n' "$@" > "$GH_LOG"
cat "$(printf '%s\n' "$@" | sed -n '/^--body-file$/{n;p;}')" > "$GH_LOG.body"
echo "https://github.com/example/ai-agent-ops/issues/42"
GH
chmod +x "$tmpdir/bin/gh"
PATH="$tmpdir/bin:$PATH" GH_LOG="$tmpdir/gh.log" AIOPS_FEEDBACK_REPO=example/ai-agent-ops \
  "$aiops" feedback send "$id" --target "$project" --yes > "$tmpdir/send.out"
grep -qx 'example/ai-agent-ops' "$tmpdir/gh.log" || fail "gh should get the repository"
grep -qx 'issue' "$tmpdir/gh.log" || fail "gh should create an issue"
if grep -qF "AcmeBank" "$tmpdir/gh.log.body" "$tmpdir/gh.log"; then
  fail "the sent issue should be masked"
fi
grep -q '^issue_url: https://github.com/example/ai-agent-ops/issues/42$' "$record" || { cat "$record" >&2; fail "the issue URL should be recorded"; }
grep -q '^sent_at: ' "$record" || fail "sent_at should be recorded"
if "$aiops" feedback send "$id" --target "$project" --yes > "$tmpdir/again.out" 2>&1; then
  fail "a sent record should not be sent again"
fi
grep -q 'already sent' "$tmpdir/again.out" || fail "the second send should say it was sent"

# 6. When gh fails, send prints a prefilled issue link instead.
"$aiops" feedback new --target "$project" --title "link fallback" --happened "the guide is confusing" > /dev/null
printf '#!/usr/bin/env sh\nexit 1\n' > "$tmpdir/bin/gh"
PATH="$tmpdir/bin:$PATH" "$aiops" feedback send "FB-$today-003" --target "$project" --yes > "$tmpdir/link.out" 2>&1
grep -q 'https://github.com/cschoi724/ai-agent-ops/issues/new?title=%5Baiops-feedback%5D' "$tmpdir/link.out" || { cat "$tmpdir/link.out" >&2; fail "a failed gh should print the issue link"; }
grep -q '^issue_url:$' "$project/.ai_project/ops_feedback/FB-$today-003.md" || fail "a link is not a sent issue"

printf '%s\n' "ok: feedback"

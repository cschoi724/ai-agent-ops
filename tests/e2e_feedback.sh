#!/usr/bin/env sh
# aiops feedback: agents record problems with aiops itself, and the send step
# masks project details and opens a GitHub issue (a fake gh here) or prints a
# prefilled issue link.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
aiops="$repo_root/bin/aiops"
tmpdir="$(mktemp -d /tmp/aiops-e2e-feedback.XXXXXX)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmpdir"' EXIT INT TERM
# Keep the user's own aiops config and gh account choice out of the test.
XDG_CONFIG_HOME="$tmpdir/config"
export XDG_CONFIG_HOME
unset AIOPS_FEEDBACK_GH_USER || true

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

# 7. Choosing the GitHub account. Several gh logins without a choice stop the
#    send; --gh-user, AIOPS_FEEDBACK_GH_USER, and the user config pick one.
cat > "$tmpdir/bin/gh" <<'GH'
#!/usr/bin/env sh
if [ "$1" = auth ] && [ "$2" = status ]; then
  for login in $GH_ACCOUNTS; do echo "  ✓ Logged in to github.com account $login (keyring)"; done
  exit 0
fi
if [ "$1" = auth ] && [ "$2" = token ]; then echo "token-$4"; exit 0; fi
echo "token=${GH_TOKEN:-default}" > "$GH_LOG"
echo "https://github.com/example/ai-agent-ops/issues/77"
GH
chmod +x "$tmpdir/bin/gh"
new_record() {
  "$aiops" feedback new --target "$project" --title "account $1" --happened "the guide is confusing" | sed -n 's/^created: .*\(FB-[0-9]*-[0-9]*\)\.md$/\1/p'
}
run_gh() {
  PATH="$tmpdir/bin:$PATH" GH_LOG="$tmpdir/gh7.log" AIOPS_FEEDBACK_REPO=example/ai-agent-ops "$@"
}
rm -f "$tmpdir/gh7.log"

fid="$(new_record many)"
[ -n "$fid" ] || fail "new should print the record id"
GH_ACCOUNTS="work-acct home-acct" run_gh "$aiops" feedback send "$fid" --target "$project" > "$tmpdir/acct-preview.out"
grep -q '보낼 계정: 정해지지 않음.*work-acct, home-acct' "$tmpdir/acct-preview.out" || { cat "$tmpdir/acct-preview.out" >&2; fail "the preview should say the account is not chosen"; }
if GH_ACCOUNTS="work-acct home-acct" run_gh "$aiops" feedback send "$fid" --target "$project" --yes > "$tmpdir/acct-stop.out" 2>&1; then
  fail "several gh logins without a choice should stop the send"
fi
grep -q 'choose the GitHub account' "$tmpdir/acct-stop.out" || { cat "$tmpdir/acct-stop.out" >&2; fail "the stop should say to choose the account"; }
grep -q 'aiops feedback config --gh-user' "$tmpdir/acct-stop.out" || fail "the stop should show how to choose"
[ ! -f "$tmpdir/gh7.log" ] || fail "nothing should be sent without a chosen account"
grep -q '^issue_url:$' "$project/.ai_project/ops_feedback/$fid.md" || fail "a stopped send is not sent"

GH_ACCOUNTS="work-acct home-acct" run_gh "$aiops" feedback send "$fid" --target "$project" --yes --gh-user home-acct > "$tmpdir/acct-flag.out"
grep -qx 'token=token-home-acct' "$tmpdir/gh7.log" || { cat "$tmpdir/gh7.log" >&2; fail "--gh-user should send with that account"; }
grep -q '보낼 계정: home-acct (--gh-user)' "$tmpdir/acct-flag.out" || { cat "$tmpdir/acct-flag.out" >&2; fail "send should show the account"; }

"$aiops" feedback config --gh-user home-acct > "$tmpdir/config-set.out"
grep -q '"feedback_gh_user": "home-acct"' "$XDG_CONFIG_HOME/aiops/config.json" || fail "config should save the account"
"$aiops" feedback config | grep -q '^feedback_gh_user: home-acct$' || fail "config should show the saved account"
fid="$(new_record saved)"
GH_ACCOUNTS="work-acct home-acct" run_gh "$aiops" feedback send "$fid" --target "$project" --yes > "$tmpdir/acct-config.out"
grep -qx 'token=token-home-acct' "$tmpdir/gh7.log" || fail "the saved account should be used"
grep -q "보낼 계정: home-acct ($XDG_CONFIG_HOME/aiops/config.json)" "$tmpdir/acct-config.out" || { cat "$tmpdir/acct-config.out" >&2; fail "send should say the account came from the config"; }

fid="$(new_record env)"
GH_ACCOUNTS="work-acct home-acct" run_gh env AIOPS_FEEDBACK_GH_USER=work-acct "$aiops" feedback send "$fid" --target "$project" --yes > /dev/null
grep -qx 'token=token-work-acct' "$tmpdir/gh7.log" || fail "AIOPS_FEEDBACK_GH_USER should come before the config"

"$aiops" feedback config --clear > /dev/null
"$aiops" feedback config | grep -q '^feedback_gh_user: (없음)$' || fail "--clear should remove the account"
if "$aiops" feedback config --gh-user "bad name" > /dev/null 2>&1; then
  fail "a login with spaces should be refused"
fi

fid="$(new_record single)"
GH_ACCOUNTS="only-acct" run_gh "$aiops" feedback send "$fid" --target "$project" --yes > "$tmpdir/acct-single.out"
grep -qx 'token=default' "$tmpdir/gh7.log" || fail "a single gh login should send with gh's own account"
grep -q '보낼 계정: only-acct (gh 로그인 계정)' "$tmpdir/acct-single.out" || { cat "$tmpdir/acct-single.out" >&2; fail "send should show the single account"; }

printf '%s\n' "ok: feedback"

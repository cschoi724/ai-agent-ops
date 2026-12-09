#!/usr/bin/env sh
# Lists open aiops feedback issues for the ai-agent-ops developer agent.
#   sh scripts/feedback_inbox.sh            open feedback, newest first
#   sh scripts/feedback_inbox.sh 123        one issue with its body and comments
# Feedback comes from `aiops feedback send` (title prefix [aiops-feedback],
# label aiops-feedback when the sender may set labels) or the issue form.
# Set GH_TOKEN for the repository account when gh's active account differs.
set -eu

repo="${AIOPS_FEEDBACK_REPO:-cschoi724/ai-agent-ops}"
command -v gh >/dev/null 2>&1 || { echo "gh is required" >&2; exit 1; }

if [ "$#" -gt 0 ]; then
  exec gh issue view "$1" --repo "$repo" --comments
fi

gh issue list --repo "$repo" --state open --limit 100 \
  --search 'in:title "[aiops-feedback]" OR label:aiops-feedback sort:created-desc' \
  --json number,title,labels,createdAt,author \
  --template '{{range .}}#{{.number}}	{{timeago .createdAt}}	{{.author.login}}	{{.title}}	{{range .labels}}[{{.name}}]{{end}}{{"\n"}}{{end}}'

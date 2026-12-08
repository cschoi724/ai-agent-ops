# Test fixture helper: puts a Task straight into a status of the normal flow.
# aiops task transition only handles exceptions (blocked, rework_requested,
# cancelled, proposed, scoped); real runs reach the other statuses through
# aiops task accept / advance and the Owner's aiops approve.
#
#   set_status TASK_FILE STATUS [TARGET_AGENT] [TARGET_ROLE] [LOCKED_BY]
set_status() {
  ruby -e '
    file, status, agent, role, locked = ARGV
    text = File.read(file)
    text.sub!(/^status:.*$/) { "status: #{status}" }
    text.sub!(/^target_agent:.*$/) { "target_agent: #{agent}".rstrip }
    text.sub!(/^target_role:.*$/) { "target_role: #{role}".rstrip }
    text.sub!(/^locked_by:.*$/) { "locked_by: #{locked}".rstrip }
    File.write(file, text)
  ' "$1" "$2" "${3:-}" "${4:-}" "${5:-}"
}

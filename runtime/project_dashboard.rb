# frozen_string_literal: false

# Extracted from bin/aiops (aiops project dashboard).
# Arguments are passed positionally by bin/aiops.

require "json"
require "stringio"

snapshot_text, dashboard_text = STDIN.read.split("__AIOPS_DASHBOARD_HEALTH_JSON__", 2)
health_text, github_text = dashboard_text.split("__AIOPS_DASHBOARD_GITHUB_JSON__", 2)
snapshot = JSON.parse(snapshot_text)
health_summary = JSON.parse(health_text)
github_status = github_text.to_s.strip.empty? ? nil : JSON.parse(github_text)
view = ARGV[0]
format = ARGV[1]
level = ARGV[2]
color_mode = ARGV[3]
map = ARGV[4]
as_json = ARGV[5] == "yes"
output = ARGV[6].to_s
focus = ARGV[7].to_s
depth = ARGV[8].to_i
group_by = ARGV[9].to_s.empty? ? "area" : ARGV[9].to_s
user_cli = ARGV[10] == "yes"
html_filters = {
  "status" => ARGV[11].to_s,
  "agent" => ARGV[12].to_s,
  "role" => ARGV[13].to_s,
  "workflow" => ARGV[14].to_s
}
$dashboard_locale = ARGV[15].to_s.empty? ? "ko" : ARGV[15].to_s
locale_file = ARGV[16].to_s
$dashboard_locale_override = if locale_file.empty?
                               {}
                             else
                               JSON.parse(File.read(locale_file)).fetch("labels", {})
                             end
color_enabled = color_mode == "always" || (color_mode == "auto" && STDOUT.tty? && ENV["NO_COLOR"].to_s.empty?)

def colorize(enabled, text, code)
  return text unless enabled
  "#{27.chr}[#{code}m#{text}#{27.chr}[0m"
end

def section(enabled, text)
  colorize(enabled, text, "1;34")
end

def muted(enabled, text)
  colorize(enabled, text, "90")
end

def severity_color(status)
  text = status.to_s.downcase
  return "32" if text =~ /\A0\z/
  return "33" if text =~ /\A[1-9][0-9]*\z/
  case text
  when "ok", "complete", "allowed", "ready", "recorded_current", "not_required", "done", "true", "ready_for_release_check", "light"
    "32"
  when "warning", "allowed_with_warnings", "sync_required", "not_recorded", "recorded_stale", "migration_needed", "review_needed", "review_required", "standard"
    "33"
  when "blocked", "missing", "partial", "needs_canonical_status_ref", "ref_not_found_locally", "false", "strict", "invalid"
    "31"
  else
    "36"
  end
end

def status_value(enabled, value)
  text = value.nil? || value.to_s.empty? ? "unknown" : value.to_s
  colorize(enabled, text, severity_color(text))
end

def task_status_color(status)
  case status.to_s.downcase
  when "approved"
    "32"
  when "in_progress"
    "34"
  when "rework_requested"
    "1;31"
  when "verification_ready", "verification_passed", "completion_review"
    "35"
  when "scoped"
    "33"
  when "proposed"
    "90"
  when "blocked"
    "31"
  else
    severity_color(status)
  end
end

def task_status_value(enabled, value)
  text = value.nil? || value.to_s.empty? ? "unknown" : value.to_s
  colorize(enabled, text, task_status_color(text))
end

def workflow_value(enabled, value)
  text = value.nil? || value.to_s.empty? ? "unknown" : value.to_s
  colorize(enabled, text, "36")
end

def role_value(enabled, value)
  text = value.nil? || value.to_s.empty? ? "unassigned" : value.to_s
  colorize(enabled, text, "34")
end

def agent_value(enabled, value)
  text = value.nil? || value.to_s.empty? ? "unassigned" : value.to_s
  colorize(enabled, text, "36")
end

def lock_color(value)
  text = value.nil? || value.to_s.empty? ? "none" : value.to_s
  text == "none" ? "90" : "1;31"
end

def lock_value(enabled, value)
  text = value.nil? || value.to_s.empty? ? "none" : value.to_s
  colorize(enabled, text, lock_color(text))
end

def next_action_color(label)
  case label.to_s
  when "start execution"
    "32"
  when "continue work"
    "34"
  when "address rework"
    "1;31"
  when "start verification", "start completion"
    "35"
  when "approve or split", "scope or approve"
    "33"
  else
    "36"
  end
end

def next_action_value(enabled, label)
  text = label.nil? || label.to_s.empty? ? "inspect task" : label.to_s
  colorize(enabled, text, next_action_color(text))
end

def meta_value(enabled, value, fallback = "unresolved")
  text = value.nil? || value.to_s.empty? ? fallback : value.to_s
  code = %w[none unresolved unknown unassigned].include?(text) ? "90" : "36"
  colorize(enabled, text, code)
end

def padded(text, width)
  value = text.to_s
  return value if value.length >= width
  value + (" " * (width - value.length))
end

def value(data, *keys)
  keys.reduce(data) do |current, key|
    return nil unless current.is_a?(Hash)
    current[key]
  end
end

def count(data, key)
  value = data[key]
  value.is_a?(Numeric) ? value.to_i : 0
end

def status_label(status)
  status.to_s.empty? ? "UNKNOWN" : status.to_s.upcase
end

def progress_bar(done, total, width = 30, color_enabled = false)
  return "[#{45.chr * width}] 0%" if total <= 0
  ratio = [[done.to_f / total, 0.0].max, 1.0].min
  filled = (ratio * width).round
  done_part = 35.chr * filled
  rest_part = 45.chr * (width - filled)
  done_part = colorize(color_enabled, done_part, "32") unless done_part.empty?
  rest_part = muted(color_enabled, rest_part) unless rest_part.empty?
  "[#{done_part}#{rest_part}] #{(ratio * 100).round}%"
end

def command_or_message(step)
  return step unless step.is_a?(Hash)
  step["command"] || step["message"] || step["action"]
end

def print_key_value(key, value, color_enabled = false)
  puts "  #{key}: #{status_value(color_enabled, value)}"
end

def clean(value, fallback = "unassigned")
  text = value.to_s.strip
  text.empty? ? fallback : text
end

def shorten(text, limit = 44)
  value = text.to_s.strip
  return "untitled" if value.empty?
  return value if value.length <= limit
  "#{value[0, limit - 3]}..."
end

def active_work_items(tasks)
  Array(tasks["items"]).reject { |task| %w[done cancelled].include?(task["status"].to_s) }
end

def status_order(status)
  order = {
    "approved" => 0,
    "in_progress" => 1,
    "rework_requested" => 2,
    "verification_ready" => 3,
    "verification_passed" => 4,
    "completion_review" => 5,
    "scoped" => 6,
    "proposed" => 7
  }
  order.fetch(status.to_s, 50)
end

def sorted_work_items(items)
  items.sort_by { |task| [status_order(task["status"]), task["id"].to_s] }
end

def next_role_command(task, target)
  role = clean(task["target_role"], "")
  status = task["status"].to_s
  role = "Execution Role" if role.empty? && status == "approved"
  role = "Lead Role" if role.empty? && %w[scoped proposed].include?(status)
  role = "Verification Role" if role.empty? && status == "verification_ready"
  role = "Completion Role" if role.empty? && %w[verification_passed completion_review].include?(status)
  return "assign target_role before starting" if role.empty?
  role_key = role.split.first.to_s.downcase
  "aiops role prompt #{role_key} --target #{target} --task #{task["id"]}"
end

def next_action_label(task)
  case task["status"].to_s
  when "approved"
    "start execution"
  when "in_progress"
    "continue work"
  when "rework_requested"
    "address rework"
  when "verification_ready"
    "start verification"
  when "verification_passed", "completion_review"
    "start completion"
  when "scoped"
    "approve or split"
  when "proposed"
    "scope or approve"
  else
    "inspect task"
  end
end

def render_work_terminal(snapshot, level, color_enabled)
  project = snapshot.fetch("project", {})
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  puts colorize(color_enabled, "AI Ops Work Dashboard", "1;36")
  puts "Project: #{project["name"] || File.basename(snapshot["target"].to_s)}"
  puts "Active Work: #{items.length} / #{tasks["total"].to_i} tasks"
  puts ""

  if items.empty?
    puts section(color_enabled, "Active Work")
    puts "  none"
    return
  end

  if level == "compact"
    puts section(color_enabled, "Active Work")
    items.first(8).each do |task|
      puts "  - #{task["id"]}  #{task_status_value(color_enabled, task["status"])}  #{shorten(task["title"], 36)}"
    end
    remaining = items.length - 8
    puts "  ... #{remaining} more" if remaining.positive?
    return
  end

  puts section(color_enabled, "Active Work")
  puts "Task              Status              Profile    Workflow    Role                Agent               Lock        Next"
  items.each do |task|
    id = clean(task["id"], "unknown")
    status = clean(task["status"], "unknown")
    workflow = shorten(clean(task["workflow"], "unknown"), 10)
    role = shorten(clean(task["target_role"]), 18)
    agent = shorten(clean(task["target_agent"]), 18)
    lock = shorten(clean(task["locked_by"], "none"), 10)
    next_action = next_action_label(task)
    puts [
      padded(id, 17),
      colorize(color_enabled, padded(status, 19), task_status_color(status)),
      colorize(color_enabled, padded(clean(task["risk_profile"], "unknown"), 11), severity_color(task["risk_profile"])),
      colorize(color_enabled, padded(workflow, 11), "36"),
      colorize(color_enabled, padded(role, 19), "34"),
      colorize(color_enabled, padded(agent, 19), "36"),
      colorize(color_enabled, padded(lock, 11), lock_color(lock)),
      next_action_value(color_enabled, next_action)
    ].join(" ")
  end

  return unless level == "detail"

  puts ""
  puts section(color_enabled, "Details")
  items.each do |task|
    puts "#{task["id"]} #{shorten(task["title"], 72)}"
    puts "  Status: #{task_status_value(color_enabled, task["status"])}"
    puts "  Workflow: #{workflow_value(color_enabled, task["workflow"])}"
    puts "  Risk Profile: #{status_value(color_enabled, clean(task["risk_profile"], "unknown"))}"
    puts "  Role: #{role_value(color_enabled, clean(task["target_role"]))}"
    puts "  Agent: #{agent_value(color_enabled, clean(task["target_agent"]))}"
    puts "  Lock: #{lock_value(color_enabled, clean(task["locked_by"], "none"))}"
    puts "  Branch: #{meta_value(color_enabled, clean(task["branch"], "unresolved"))}"
    puts "  Worktree: #{meta_value(color_enabled, clean(task["worktree"], "unresolved"))}"
    puts "  Allowed Paths:"
    paths = Array(task["allowed_paths"])
    if paths.empty?
      puts "    - unrestricted_by_task"
    else
      paths.each { |path| puts "    - #{path}" }
    end
    puts "  Source of Truth:"
    sources = Array(task["source_of_truth"])
    if sources.empty?
      puts "    - none"
    else
      sources.each { |source| puts "    - #{source}" }
    end
    puts "  Next: #{next_role_command(task, snapshot["target"])}"
    puts ""
  end
end

def render_work_tree(snapshot, level, color_enabled)
  project = snapshot.fetch("project", {})
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  grouped = items.group_by { |task| task["status"].to_s.empty? ? "unknown" : task["status"].to_s }
  ordered_statuses = grouped.keys.sort_by { |status| [status_order(status), status] }
  puts colorize(color_enabled, "AI Ops Work Tree", "1;36")
  puts "Project: #{project["name"] || File.basename(snapshot["target"].to_s)}"
  puts ""

  if ordered_statuses.empty?
    puts "active_work"
    puts "`-- none"
    return
  end

  puts "active_work"
  ordered_statuses.each_with_index do |status, status_index|
    status_last = status_index == ordered_statuses.length - 1
    status_prefix = status_last ? "`--" : "|--"
    child_prefix = status_last ? "   " : "|  "
    puts "#{status_prefix} #{task_status_value(color_enabled, status)}"
    grouped[status].each_with_index do |task, task_index|
      task_last = task_index == grouped[status].length - 1
      task_prefix = task_last ? "`--" : "|--"
      detail_prefix = task_last ? "   " : "|  "
      puts "#{child_prefix}#{task_prefix} #{task["id"]} #{shorten(task["title"], 56)}"
      next if level == "compact"
      puts "#{child_prefix}#{detail_prefix}|-- Role: #{role_value(color_enabled, clean(task["target_role"]))}"
      puts "#{child_prefix}#{detail_prefix}|-- Agent: #{agent_value(color_enabled, clean(task["target_agent"]))}"
      puts "#{child_prefix}#{detail_prefix}|-- Workflow: #{workflow_value(color_enabled, clean(task["workflow"], "unknown"))}"
      puts "#{child_prefix}#{detail_prefix}|-- Lock: #{lock_value(color_enabled, clean(task["locked_by"], "none"))}"
      puts "#{child_prefix}#{detail_prefix}`-- Next: #{next_action_value(color_enabled, next_action_label(task))}"
      next unless level == "detail"
      puts "#{child_prefix}#{detail_prefix}    Command: #{next_role_command(task, snapshot["target"])}"
    end
  end
end

def risk_dashboard_data(snapshot, health_summary)
  checks = Array(health_summary["checks"])
  agents = Array(value(snapshot, "agents", "active"))
  agent_drift = agents.flat_map do |agent|
    Array(agent["drift"]).map do |drift|
      {
        "agent" => agent["id"] || agent["name"],
        "drift" => drift
      }
    end
  end

  {
    "overall" => health_summary["overall"] || snapshot.dig("health", "overall"),
    "blockers" => checks.select { |check| check["level"] == "blocker" },
    "warnings" => checks.select { |check| check["level"] == "warn" },
    "policy_rules" => Array(snapshot.dig("policy", "matched_rules")),
    "agent_drift" => agent_drift,
    "blocked_actions" => Array(snapshot.dig("control", "blocked_actions")),
    "approval_required_actions" => Array(snapshot.dig("control", "requires_user_approval")),
    "unresolved_decisions" => health_summary.dig("summary", "unresolved_decisions").to_i,
    "task_metadata_missing" => snapshot.dig("tasks", "missing_metadata").to_i,
    "task_status_ref_missing" => snapshot.dig("tasks", "missing_status_ref_sha").to_i,
    "status_ref_state" => snapshot.dig("source_refs", "status_ref_state")
  }
end

def agent_dashboard_data(snapshot)
  tasks = snapshot.fetch("tasks", {})
  active_items = sorted_work_items(active_work_items(tasks))
  agents = Array(value(snapshot, "agents", "active"))
  agent_names = agents.flat_map { |agent| [agent["id"], agent["name"]] }.compact.map(&:to_s)
  task_groups = active_items.group_by { |task| clean(task["target_agent"]) }

  agent_items = agents.map do |agent|
    keys = [agent["id"], agent["name"]].compact.map(&:to_s)
    assigned = keys.flat_map { |key| Array(task_groups[key]) }.uniq { |task| task["id"] }
    {
      "id" => agent["id"],
      "name" => agent["name"],
      "status" => agent["status"],
      "team" => agent["team"],
      "declared_roles" => Array(agent["declared_roles"]),
      "capabilities" => Array(agent["capabilities"]),
      "current_task" => agent["current_task"],
      "branch" => agent["branch"],
      "worktree" => agent["worktree"],
      "drift" => Array(agent["drift"]),
      "assigned_active_tasks" => assigned.map { |task| dashboard_task_item(task, snapshot["target"]) }
    }
  end

  role_counts = active_items.each_with_object(Hash.new(0)) { |task, out| out[clean(task["target_role"])] += 1 }

  {
    "enabled" => agents.count { |agent| agent["status"] == "enabled" },
    "deferred" => agents.count { |agent| agent["status"] == "deferred" },
    "total" => agents.length,
    "active_roles" => Array(value(snapshot, "agents", "active_roles")),
    "role_task_counts" => role_counts.sort.to_h,
    "items" => agent_items,
    "unassigned_active_tasks" => active_items.select { |task| !agent_names.include?(clean(task["target_agent"])) }.map { |task| dashboard_task_item(task, snapshot["target"]) }
  }
end

def release_dashboard_data(snapshot, health_summary, github_status = nil)
  readiness = health_summary.fetch("readiness", {})
  blockers = Array(health_summary["checks"]).select { |check| check["level"] == "blocker" }
  warnings = Array(health_summary["checks"]).select { |check| check["level"] == "warn" }
  blocked_actions = Array(snapshot.dig("control", "blocked_actions"))
  policy_rules = Array(snapshot.dig("policy", "matched_rules"))
  status_ref_state = snapshot.dig("source_refs", "status_ref_state")

  gate_status =
    if !blockers.empty? || !blocked_actions.empty?
      "blocked"
    elsif status_ref_state != "recorded_current" || readiness["multi_agent"] == "sync_required"
      "sync_required"
    elsif !warnings.empty? || !policy_rules.empty?
      "review_required"
    else
      "ready_for_release_check"
    end

  data = {
    "gate_status" => gate_status,
    "readiness" => {
      "bootstrap" => readiness["bootstrap"],
      "task_work" => readiness["task_work"],
      "multi_agent" => readiness["multi_agent"],
      "migration" => readiness["migration"]
    },
    "canonical_status" => {
      "ref" => snapshot.dig("source_refs", "canonical_status_ref"),
      "head" => snapshot.dig("source_refs", "local_head"),
      "canonical_sha" => snapshot.dig("source_refs", "canonical_status_sha"),
      "recorded_sha" => snapshot.dig("source_refs", "recorded_status_sha"),
      "state" => status_ref_state
    },
    "blockers" => blockers,
    "warnings" => warnings,
    "policy_rules" => policy_rules,
    "blocked_actions" => blocked_actions,
    "required_approvals" => Array(snapshot.dig("control", "requires_user_approval")),
    "pending_checks" => [],
    "release_check_command" => "aiops release-check --strict --allow-pending-release"
  }
  data["github"] = github_status if github_status
  data
end

def render_risk_dashboard(snapshot, health_summary, level, color_enabled)
  data = risk_dashboard_data(snapshot, health_summary)
  puts colorize(color_enabled, "AI Ops Risk Dashboard", "1;36")
  puts "Project: #{snapshot.dig("project", "name") || File.basename(snapshot["target"].to_s)}"
  puts "Status: #{status_value(color_enabled, status_label(data["overall"]))}    Blockers: #{status_value(color_enabled, data["blockers"].length)}    Warnings: #{status_value(color_enabled, data["warnings"].length)}"
  puts ""

  puts section(color_enabled, "Blockers")
  data["blockers"].empty? ? puts("  none") : data["blockers"].each { |check| puts "  - #{colorize(color_enabled, check["code"], "31")}: #{check["message"]}" }
  puts ""

  unless level == "compact"
    puts section(color_enabled, "Warnings")
    data["warnings"].empty? ? puts("  none") : data["warnings"].each { |check| puts "  - #{colorize(color_enabled, check["code"], "33")}: #{check["message"]}" }
    puts ""

    puts section(color_enabled, "Risk Signals")
    print_key_value("Canonical Sync", data["status_ref_state"], color_enabled)
    print_key_value("Unresolved Decisions", data["unresolved_decisions"], color_enabled)
    print_key_value("Task Metadata Missing", data["task_metadata_missing"], color_enabled)
    print_key_value("Task Status Ref Missing", data["task_status_ref_missing"], color_enabled)
    print_key_value("Agent Drift", data["agent_drift"].length, color_enabled)
    puts ""
  end

  return unless level == "detail"

  puts section(color_enabled, "Policy Rules")
  data["policy_rules"].empty? ? puts("  none") : data["policy_rules"].each { |rule| puts "  - #{rule["id"]}: #{rule["severity"]} - #{rule["message"]}" }
  puts ""

  puts section(color_enabled, "Blocked Actions")
  data["blocked_actions"].empty? ? puts("  none") : data["blocked_actions"].each { |action| puts "  - #{action["action"]}: #{action["reason"]}" }
  puts ""

  puts section(color_enabled, "Approval Required")
  data["approval_required_actions"].empty? ? puts("  none") : puts("  #{data["approval_required_actions"].join(", ")}")
end

def render_agents_dashboard(snapshot, level, color_enabled)
  data = agent_dashboard_data(snapshot)
  puts colorize(color_enabled, "AI Ops Agent Dashboard", "1;36")
  puts "Project: #{snapshot.dig("project", "name") || File.basename(snapshot["target"].to_s)}"
  puts "Agents: #{data["enabled"]} enabled / #{data["deferred"]} deferred / #{data["total"]} total"
  puts ""

  if level == "compact"
    puts section(color_enabled, "Agents")
    data["items"].each { |agent| puts "  - #{agent["name"] || agent["id"]}: #{status_value(color_enabled, agent["status"])}" }
    return
  end

  puts section(color_enabled, "Agents")
  puts "Agent                         Status      Team                 Roles                 Active Tasks"
  data["items"].each do |agent|
    name = shorten(agent["name"] || agent["id"], 29)
    status = clean(agent["status"], "unknown")
    team = shorten(clean(agent["team"], "unknown"), 20)
    roles = shorten(Array(agent["declared_roles"]).join(", "), 20)
    task_count = Array(agent["assigned_active_tasks"]).length
    puts [
      padded(name, 29),
      colorize(color_enabled, padded(status, 11), severity_color(status)),
      padded(team, 20),
      colorize(color_enabled, padded(roles, 20), "34"),
      status_value(color_enabled, task_count)
    ].join(" ")
  end
  puts ""

  puts section(color_enabled, "Role Load")
  data["role_task_counts"].empty? ? puts("  none") : data["role_task_counts"].each { |role, count_value| puts "  - #{role_value(color_enabled, role)}: #{count_value} active task(s)" }
  puts ""

  return unless level == "detail"

  puts section(color_enabled, "Details")
  data["items"].each do |agent|
    puts "#{agent["name"] || agent["id"]}"
    puts "  Status: #{status_value(color_enabled, agent["status"])}"
    puts "  Team: #{meta_value(color_enabled, agent["team"], "unknown")}"
    puts "  Roles: #{Array(agent["declared_roles"]).empty? ? "none" : Array(agent["declared_roles"]).join(", ")}"
    puts "  Capabilities: #{Array(agent["capabilities"]).empty? ? "none" : Array(agent["capabilities"]).join(", ")}"
    puts "  Current Task: #{meta_value(color_enabled, agent["current_task"], "none")}"
    puts "  Branch: #{meta_value(color_enabled, agent["branch"], "none")}"
    puts "  Worktree: #{meta_value(color_enabled, agent["worktree"], "none")}"
    assigned = Array(agent["assigned_active_tasks"])
    puts "  Assigned Active Tasks:"
    assigned.empty? ? puts("    - none") : assigned.each { |task| puts "    - #{task["id"]} #{task_status_value(color_enabled, task["status"])} #{shorten(task["title"], 50)}" }
    drift = Array(agent["drift"])
    puts "  Drift: #{drift.empty? ? "none" : drift.join(", ")}"
    puts ""
  end
end

def render_release_dashboard(snapshot, health_summary, level, color_enabled, github_status = nil)
  data = release_dashboard_data(snapshot, health_summary, github_status)
  puts colorize(color_enabled, "AI Ops Release Dashboard", "1;36")
  puts "Project: #{snapshot.dig("project", "name") || File.basename(snapshot["target"].to_s)}"
  puts "Gate: #{status_value(color_enabled, data["gate_status"])}"
  puts ""

  puts section(color_enabled, "Readiness")
  data["readiness"].each { |key, state| print_key_value(key.split("_").map(&:capitalize).join(" "), state, color_enabled) }
  print_key_value("Canonical Sync", data.dig("canonical_status", "state"), color_enabled)
  puts ""

  puts section(color_enabled, "Release Blockers")
  data["blockers"].empty? && data["blocked_actions"].empty? ? puts("  none") : data["blockers"].each { |check| puts "  - #{colorize(color_enabled, check["code"], "31")}: #{check["message"]}" }
  data["blocked_actions"].each { |action| puts "  - #{colorize(color_enabled, action["action"], "31")}: #{action["reason"]}" }
  puts ""

  unless level == "compact"
    puts section(color_enabled, "Warnings")
    data["warnings"].empty? ? puts("  none") : data["warnings"].each { |check| puts "  - #{colorize(color_enabled, check["code"], "33")}: #{check["message"]}" }
    puts ""

    puts section(color_enabled, "Required Approvals")
    data["required_approvals"].empty? ? puts("  none") : puts("  #{data["required_approvals"].join(", ")}")
    puts ""

    puts section(color_enabled, "Checks")
    puts "  Pending Checks: none recorded in local dashboard"
    puts "  Release Check: #{data["release_check_command"]}"
  end

  render_github_release_terminal(data["github"], color_enabled) if data["github"]

  return unless level == "detail"

  puts ""
  puts section(color_enabled, "Canonical")
  data["canonical_status"].each { |key, value_text| print_key_value(key, value_text, color_enabled) }
end

def render_github_release_terminal(github, color_enabled)
  puts ""
  puts section(color_enabled, "GitHub Release Status")
  unless %w[available partial].include?(github["status"])
    puts "  Status: #{status_value(color_enabled, github["status"])}"
    puts "  Reason: #{github["reason"]}" unless github["reason"].to_s.empty?
    return
  end

  puts "  Repository: #{github.dig("repository", "name_with_owner")}"
  puts "  Branch: #{github["branch"] || "unknown"}"
  pull_request = github["pull_request"] || {}
  if pull_request["status"] == "available"
    puts "  Pull Request: ##{pull_request["number"]} #{pull_request["title"]}"
    puts "  Mergeable: #{status_value(color_enabled, pull_request["mergeable"])}"
  else
    puts "  Pull Request: #{status_value(color_enabled, pull_request["status"] || "unavailable")}"
  end
  checks = github["required_checks"] || {}
  puts "  Required Checks: #{status_value(color_enabled, checks["status"])} (#{checks["passing"].to_i} pass / #{checks["failing"].to_i} fail / #{checks["pending"].to_i} pending / #{checks["skipping"].to_i} skipped)"
  latest_run = github["latest_run"] || {}
  run_state = latest_run["conclusion"].to_s.empty? ? latest_run["status"] : latest_run["conclusion"]
  puts "  Latest Run: #{status_value(color_enabled, run_state || "unavailable")}#{latest_run["workflow"] ? " - #{latest_run["workflow"]}" : ""}"
  release = github["release"] || {}
  puts "  Latest Release: #{release["tag"] || release["status"] || "unavailable"}"
  puts "  Local VERSION: #{release["local_version"] || "missing"} (#{release["version_state"] || "unknown"})"
end

def mermaid_id(prefix, value)
  raw = value.nil? || value.to_s.empty? ? "unknown" : value.to_s
  safe = raw.gsub(/[^A-Za-z0-9_]/, "_").gsub(/_+/, "_").gsub(/\A_+|_+\z/, "")
  safe = "unknown" if safe.empty?
  "#{prefix}_#{safe}"
end

def mermaid_label(*parts)
  parts.flatten.compact.map(&:to_s).reject(&:empty?).join("\\n").gsub("\\", "\\\\").gsub("\"", "\\\"")
end

def mermaid_task_class(task)
  case task["status"].to_s
  when "done"
    "done"
  when "cancelled"
    "cancelled"
  when "proposed"
    "proposed"
  when "scoped"
    "scoped"
  when "approved", "in_progress", "verification_ready", "verification_passed", "completion_review"
    "active"
  when "rework_requested", "blocked"
    "blocked"
  else
    "unknown"
  end
end

def mermaid_class_defs
  [
    "  classDef done fill:#dcfce7,stroke:#16a34a,color:#14532d",
    "  classDef active fill:#dbeafe,stroke:#2563eb,color:#1e3a8a",
    "  classDef scoped fill:#fef3c7,stroke:#d97706,color:#78350f",
    "  classDef proposed fill:#f3f4f6,stroke:#6b7280,color:#374151",
    "  classDef blocked fill:#fee2e2,stroke:#dc2626,color:#7f1d1d",
    "  classDef cancelled fill:#f3f4f6,stroke:#9ca3af,color:#6b7280",
    "  classDef warning fill:#fef3c7,stroke:#d97706,color:#78350f",
    "  classDef agent fill:#cffafe,stroke:#0891b2,color:#164e63",
    "  classDef role fill:#dbeafe,stroke:#2563eb,color:#1e3a8a",
    "  classDef workflow fill:#ede9fe,stroke:#7c3aed,color:#4c1d95",
    "  classDef area fill:#ecfeff,stroke:#0891b2,color:#164e63",
    "  classDef unknown fill:#f3f4f6,stroke:#6b7280,color:#374151"
  ]
end

def dashboard_dependency_edges(items)
  items.flat_map do |task|
    task_id = task["id"].to_s
    Array(task["depends_on"]).map { |dependency| [dependency.to_s, task_id] } +
      Array(task["blocks"]).map { |blocked| [task_id, blocked.to_s] }
  end.reject { |from, to| from.empty? || to.empty? }.uniq
end

def dependency_graph_selection(snapshot, focus = "", depth = 2, direction = "both")
  tasks = snapshot.fetch("tasks", {})
  all_items = Array(tasks["items"])
  active_items = active_work_items(tasks)
  by_id = all_items.each_with_object({}) { |task, out| out[task["id"].to_s] = task }
  edges = dashboard_dependency_edges(all_items)

  if focus.to_s.empty?
    selected_ids = active_items.map { |task| task["id"].to_s }
    edges.each do |from, to|
      selected_ids << from if selected_ids.include?(to)
      selected_ids << to if selected_ids.include?(from)
    end
  else
    outgoing = Hash.new { |hash, key| hash[key] = [] }
    incoming = Hash.new { |hash, key| hash[key] = [] }
    edges.each do |from, to|
      outgoing[from] << to
      incoming[to] << from
    end
    selected_ids = [focus.to_s]
    frontier = [focus.to_s]
    depth.to_i.times do
      next_frontier = []
      frontier.each do |task_id|
        neighbors = []
        neighbors += incoming[task_id] if %w[both ancestors].include?(direction)
        neighbors += outgoing[task_id] if %w[both descendants].include?(direction)
        neighbors.each do |neighbor|
          next if selected_ids.include?(neighbor)
          selected_ids << neighbor
          next_frontier << neighbor
        end
      end
      frontier = next_frontier
      break if frontier.empty?
    end
  end

  selected = selected_ids.each_with_object({}) do |task_id, out|
    out[task_id] = by_id[task_id] || { "id" => task_id, "title" => "external task", "status" => "unknown" }
  end
  selected_edges = edges.select { |from, to| selected.key?(from) && selected.key?(to) }
  { "selected" => selected, "edges" => selected_edges }
end

def task_area(task)
  text = ([task["title"], task["path"], task["workflow"], task["target_agent"], task["target_role"]] + Array(task["allowed_paths"])).compact.join(" ")
  return "Monetization" if text =~ /수익화|구독|paywall|storekit|quota|entitlement|monetization|subscription/i
  return "Release" if text =~ /release|출시|testflight|app store|sandbox/i
  return "Design" if text =~ /design|figma|ui\/ux|wireframe|prototype|디자인/i
  return "Backend" if text =~ /backend|api|gateway|server|remote stt|adapter/i
  return "iOS" if text =~ /ios|swift|xctest|swiftdata|audio|stt|recipe|home|앱|권한/i
  return "Ops" if text =~ /ops|git|ci|workflow|governance|migration|운영/i
  return "Product" if text =~ /product|prd|roadmap|제품|정책/i
  "General"
end

def task_group_value(task, group_by)
  case group_by
  when "agent"
    clean(task["target_agent"])
  when "role"
    clean(task["target_role"])
  when "status"
    clean(task["status"], "unknown")
  when "workflow"
    clean(task["workflow"], "unknown")
  else
    task_area(task)
  end
end

def critical_focus_task(snapshot, focus)
  return focus unless focus.to_s.empty?
  active_items = sorted_work_items(active_work_items(snapshot.fetch("tasks", {})))
  release_like = active_items.find { |task| [task["id"], task["title"], task["path"]].compact.join(" ") =~ /release|출시|testflight|app store|launch/i }
  return release_like["id"].to_s if release_like
  approved = active_items.find { |task| task["status"].to_s == "approved" }
  return approved["id"].to_s if approved
  active_items.first && active_items.first["id"].to_s
end

def render_mermaid_dependencies(snapshot, focus = "", depth = 2)
  graph = dependency_graph_selection(snapshot, focus, depth, "both")
  selected = graph["selected"]
  edges = graph["edges"]
  puts "flowchart LR"
  selected.values.sort_by { |task| task["id"].to_s }.each do |task|
    node = mermaid_id("T", task["id"])
    puts "  #{node}[\"#{mermaid_label(task["id"], shorten(task["title"], 36), html_status_label(task["status"]))}\"]"
  end
  edges.each do |from, to|
    puts "  #{mermaid_id("T", from)} --> #{mermaid_id("T", to)}"
  end
  selected.values.each do |task|
    puts "  class #{mermaid_id("T", task["id"])} #{mermaid_task_class(task)}"
  end
  puts ""
  puts mermaid_class_defs
end

def render_mermaid_summary(snapshot)
  tasks = snapshot.fetch("tasks", {})
  items = Array(tasks["items"])
  active_items = active_work_items(tasks)
  groups = items.group_by { |task| task_area(task) }
  active_groups = active_items.group_by { |task| task_area(task) }
  by_id = items.each_with_object({}) { |task, out| out[task["id"].to_s] = task }
  edges = dashboard_dependency_edges(items).map do |from, to|
    from_area = task_area(by_id[from] || { "id" => from })
    to_area = task_area(by_id[to] || { "id" => to })
    [from_area, to_area] unless from_area == to_area
  end.compact.uniq

  puts "flowchart LR"
  groups.keys.sort.each do |area|
    total = groups[area].length
    active = Array(active_groups[area]).length
    done = groups[area].count { |task| task["status"].to_s == "done" }
    puts "  #{mermaid_id("A", area)}[\"#{mermaid_label(area, "진행 #{active}개 / 전체 #{total}개", "완료 #{done}개")}\"]"
  end
  edges.each { |from, to| puts "  #{mermaid_id("A", from)} --> #{mermaid_id("A", to)}" }
  groups.keys.each { |area| puts "  class #{mermaid_id("A", area)} area" }
  puts ""
  puts mermaid_class_defs
end

def render_mermaid_swimlane(snapshot, group_by)
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  item_ids = items.map { |task| task["id"].to_s }
  edges = dashboard_dependency_edges(items).select { |from, to| item_ids.include?(from) && item_ids.include?(to) }
  groups = items.group_by { |task| task_group_value(task, group_by) }
  puts "flowchart TB"
  if groups.empty?
    puts "  T_none[\"no active work\"]"
    puts "  class T_none done"
  else
    groups.sort.each do |group, group_items|
      puts "  subgraph #{mermaid_id("G", group)}[\"#{mermaid_label(html_task_group_value_label(group_by, group))}\"]"
      group_items.each do |task|
        puts "    #{mermaid_id("T", task["id"])}[\"#{mermaid_label(task["id"], shorten(task["title"], 30), html_status_label(task["status"]))}\"]"
      end
      puts "  end"
    end
    edges.each { |from, to| puts "  #{mermaid_id("T", from)} --> #{mermaid_id("T", to)}" }
    items.each { |task| puts "  class #{mermaid_id("T", task["id"])} #{mermaid_task_class(task)}" }
  end
  puts ""
  puts mermaid_class_defs
end

def render_mermaid_critical_path(snapshot, focus, depth)
  target = critical_focus_task(snapshot, focus)
  return render_mermaid_dependencies(snapshot, "", depth) if target.to_s.empty?
  graph = dependency_graph_selection(snapshot, target, [depth.to_i, 1].max, "ancestors")
  selected = graph["selected"]
  edges = graph["edges"]
  puts "flowchart LR"
  selected.values.sort_by { |task| task["id"].to_s }.each do |task|
    node = mermaid_id("T", task["id"])
    label = task["id"].to_s == target ? mermaid_label(task["id"], shorten(task["title"], 34), "목표") : mermaid_label(task["id"], shorten(task["title"], 34), html_status_label(task["status"]))
    puts "  #{node}[\"#{label}\"]"
  end
  edges.each { |from, to| puts "  #{mermaid_id("T", from)} --> #{mermaid_id("T", to)}" }
  selected.values.each do |task|
    node_class = task["id"].to_s == target ? "active" : mermaid_task_class(task)
    puts "  class #{mermaid_id("T", task["id"])} #{node_class}"
  end
  puts ""
  puts mermaid_class_defs
end

def render_mermaid_workflow(snapshot)
  tasks = snapshot.fetch("tasks", {})
  workflow = snapshot.fetch("workflow", {})
  edges = Array(workflow["transitions"]).map { |edge| [edge["from"].to_s, edge["to"].to_s] }.reject { |from, to| from.empty? || to.empty? }
  if edges.empty?
    edges = [
      %w[proposed scoped],
      %w[scoped approved],
      %w[approved in_progress],
      %w[in_progress verification_ready],
      %w[verification_ready verification_in_progress],
      %w[verification_in_progress verification_passed],
      %w[verification_passed completion_review],
      %w[completion_review done],
      %w[in_progress blocked],
      %w[verification_ready blocked],
      %w[verification_in_progress rework_requested],
      %w[completion_review rework_requested],
      %w[proposed cancelled],
      %w[scoped cancelled]
    ]
  end
  active_items = sorted_work_items(active_work_items(tasks))
  statuses = (Array(workflow["statuses"]).map(&:to_s) + edges.flatten + active_items.map { |task| task["status"].to_s }).reject(&:empty?).uniq
  puts "flowchart LR"
  statuses.each do |status|
    puts "  #{mermaid_id("S", status)}[\"#{html_status_label(status)}\"]"
  end
  edges.each do |from, to|
    puts "  #{mermaid_id("S", from)} --> #{mermaid_id("S", to)}"
  end
  active_items.each do |task|
    task_node = mermaid_id("T", task["id"])
    status_node = mermaid_id("S", task["status"])
    puts "  #{task_node}[\"#{mermaid_label(task["id"], shorten(task["title"], 30))}\"] --> #{status_node}"
    puts "  class #{task_node} #{mermaid_task_class(task)}"
  end
  statuses.each do |status|
    node_class = %w[blocked rework_requested].include?(status) ? "blocked" : "workflow"
    node_class = "cancelled" if status == "cancelled"
    puts "  class #{mermaid_id("S", status)} #{node_class}"
  end
  puts ""
  puts mermaid_class_defs
end

def render_mermaid_agents(snapshot)
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  edges = []
  nodes = {}
  classes = {}
  puts "flowchart LR"
  items.each do |task|
    agent = clean(task["target_agent"])
    role = clean(task["target_role"])
    agent_node = mermaid_id("A", agent)
    role_node = mermaid_id("R", role)
    task_node = mermaid_id("T", task["id"])
    nodes[agent_node] = html_agent_label(agent)
    nodes[role_node] = html_role_label(role)
    nodes[task_node] = mermaid_label(task["id"], html_status_label(task["status"]))
    classes[agent_node] = "agent"
    classes[role_node] = "role"
    classes[task_node] = mermaid_task_class(task)
    edges << [agent_node, role_node]
    edges << [role_node, task_node]
  end
  if items.empty?
    none_node = mermaid_id("A", "none")
    nodes[none_node] = "no active work"
    classes[none_node] = "done"
  end
  nodes.each do |node, label|
    puts "  #{node}[\"#{label}\"]"
  end
  edges.uniq.each { |from, to| puts "  #{from} --> #{to}" }
  classes.each { |node, node_class| puts "  class #{node} #{node_class}" }
  puts ""
  puts mermaid_class_defs
end

def render_mermaid_blockers(snapshot, health_summary)
  project = snapshot.fetch("project", {})
  checks = Array(health_summary["checks"]).select { |check| %w[blocker warn].include?(check["level"].to_s) }
  project_node = "P_project"
  puts "flowchart TD"
  puts "  #{project_node}[\"#{mermaid_label(project["name"] || File.basename(snapshot["target"].to_s), health_summary["overall"])}\"]"
  if checks.empty?
    ok_node = "C_none"
    puts "  #{ok_node}[\"차단/주의 항목 없음\"]"
    puts "  #{project_node} --> #{ok_node}"
    puts "  class #{ok_node} done"
  else
    checks.each do |check|
      check_node = mermaid_id("C", check["code"])
      level = check["level"].to_s == "blocker" ? "blocked" : "warning"
      puts "  #{check_node}[\"#{mermaid_label(html_check_label(check["code"]), shorten(html_check_message(check["message"]), 48))}\"]"
      puts "  #{project_node} --> #{check_node}"
      puts "  class #{check_node} #{level}"
      Array(check.dig("evidence", "tasks")).each do |task_id|
        task_node = mermaid_id("T", task_id)
        puts "  #{task_node}[\"#{mermaid_label(task_id)}\"]"
        puts "  #{check_node} --> #{task_node}"
        puts "  class #{task_node} unknown"
      end
    end
  end
  puts ""
  puts mermaid_class_defs
end

def render_work_mermaid(snapshot, health_summary, map, focus = "", depth = 2, group_by = "area")
  case map
  when "summary"
    render_mermaid_summary(snapshot)
  when "dependencies"
    render_mermaid_dependencies(snapshot, focus, depth)
  when "swimlane"
    render_mermaid_swimlane(snapshot, group_by)
  when "critical-path"
    render_mermaid_critical_path(snapshot, focus, depth)
  when "workflow"
    render_mermaid_workflow(snapshot)
  when "agents"
    render_mermaid_agents(snapshot)
  when "blockers"
    render_mermaid_blockers(snapshot, health_summary)
  end
end

def html_escape(value)
  value.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub("\"", "&quot;")
end

def html_json_payload(value)
  JSON.generate(value).gsub("</", "<\\/").gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
end

def html_option_list(values, selected)
  Array(values).map(&:to_s).reject(&:empty?).uniq.sort.map do |value_text|
    selected_attr = value_text == selected.to_s ? " selected" : ""
    label = block_given? ? yield(value_text) : value_text
    %Q(<option value="#{html_escape(value_text)}"#{selected_attr}>#{html_escape(label)}</option>)
  end.join
end

def capture_output
  previous = $stdout
  buffer = StringIO.new
  $stdout = buffer
  yield
  buffer.string
ensure
  $stdout = previous
end

def dashboard_task_item(task, target)
  {
    "id" => task["id"],
    "title" => task["title"],
    "status" => task["status"],
    "status_class" => mermaid_task_class(task),
    "workflow" => task["workflow"],
    "risk_profile" => task["risk_profile"],
    "recommended_risk_profile" => task["recommended_risk_profile"],
    "risk_profile_ready" => task["risk_profile_ready"],
    "target_role" => task["target_role"],
    "target_agent_id" => task["target_agent_id"],
    "target_agent" => task["target_agent"],
    "locked_by" => task["locked_by"],
    "lock_state" => clean(task["locked_by"], "none") == "none" ? "none" : "locked",
    "branch" => task["branch"],
    "worktree" => task["worktree"],
    "depends_on" => Array(task["depends_on"]),
    "blocks" => Array(task["blocks"]),
    "allowed_paths" => Array(task["allowed_paths"]),
    "source_of_truth" => Array(task["source_of_truth"]),
    "report_to" => task["report_to"],
    "qa_to" => task["qa_to"],
    "path" => task["path"],
    "next" => {
      "action" => next_action_label(task),
      "command" => next_role_command(task, target)
    }
  }
end

def dependency_map_data(snapshot, focus = "", depth = 2)
  graph = dependency_graph_selection(snapshot, focus, depth, "both")
  selected = graph["selected"]
  edges = graph["edges"].map { |from, to| { "from" => from, "to" => to, "type" => "dependency" } }

  {
    "type" => "dependencies",
    "direction" => "LR",
    "focus" => focus.to_s.empty? ? nil : focus.to_s,
    "depth" => depth.to_i,
    "nodes" => selected.values.sort_by { |task| task["id"].to_s }.map do |task|
      { "id" => mermaid_id("T", task["id"]), "task_id" => task["id"].to_s, "label" => mermaid_label(task["id"], shorten(task["title"], 36), task["status"]), "class" => mermaid_task_class(task) }
    end,
    "edges" => edges.uniq
  }
end

def summary_map_data(snapshot)
  tasks = snapshot.fetch("tasks", {})
  items = Array(tasks["items"])
  active_items = active_work_items(tasks)
  groups = items.group_by { |task| task_area(task) }
  active_groups = active_items.group_by { |task| task_area(task) }
  by_id = items.each_with_object({}) { |task, out| out[task["id"].to_s] = task }
  edges = dashboard_dependency_edges(items).map do |from, to|
    from_area = task_area(by_id[from] || { "id" => from })
    to_area = task_area(by_id[to] || { "id" => to })
    { "from" => from_area, "to" => to_area, "type" => "area_dependency" } unless from_area == to_area
  end.compact.uniq

  {
    "type" => "summary",
    "direction" => "LR",
    "nodes" => groups.keys.sort.map do |area|
      group_items = groups[area]
      {
        "id" => mermaid_id("A", area),
        "area" => area,
        "total_tasks" => group_items.length,
        "active_tasks" => Array(active_groups[area]).length,
        "done_tasks" => group_items.count { |task| task["status"].to_s == "done" },
        "class" => "area"
      }
    end,
    "edges" => edges
  }
end

def swimlane_map_data(snapshot, group_by)
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  item_ids = items.map { |task| task["id"].to_s }
  groups = items.group_by { |task| task_group_value(task, group_by) }
  {
    "type" => "swimlane",
    "direction" => "TB",
    "group_by" => group_by,
    "nodes" => items.map do |task|
      { "id" => mermaid_id("T", task["id"]), "task_id" => task["id"].to_s, "group" => task_group_value(task, group_by), "label" => mermaid_label(task["id"], shorten(task["title"], 30), task["status"]), "class" => mermaid_task_class(task) }
    end,
    "groups" => groups.keys.sort.map { |group| { "id" => mermaid_id("G", group), "label" => group, "task_count" => groups[group].length } },
    "edges" => dashboard_dependency_edges(items).select { |from, to| item_ids.include?(from) && item_ids.include?(to) }.map { |from, to| { "from" => from, "to" => to, "type" => "dependency" } }
  }
end

def critical_path_map_data(snapshot, focus, depth)
  target = critical_focus_task(snapshot, focus)
  graph = dependency_graph_selection(snapshot, target, [depth.to_i, 1].max, "ancestors")
  {
    "type" => "critical_path",
    "direction" => "LR",
    "focus" => target,
    "depth" => depth.to_i,
    "nodes" => graph["selected"].values.sort_by { |task| task["id"].to_s }.map do |task|
      { "id" => mermaid_id("T", task["id"]), "task_id" => task["id"].to_s, "label" => mermaid_label(task["id"], shorten(task["title"], 34), task["id"].to_s == target ? "target" : task["status"]), "class" => task["id"].to_s == target ? "active" : mermaid_task_class(task) }
    end,
    "edges" => graph["edges"].map { |from, to| { "from" => from, "to" => to, "type" => "dependency" } }
  }
end

def workflow_map_data(snapshot)
  tasks = snapshot.fetch("tasks", {})
  workflow = snapshot.fetch("workflow", {})
  transitions = Array(workflow["transitions"]).map { |edge| { "from" => edge["from"].to_s, "to" => edge["to"].to_s, "next_role" => edge["next_role"] } }.reject { |edge| edge["from"].empty? || edge["to"].empty? }
  active_items = sorted_work_items(active_work_items(tasks))
  statuses = (Array(workflow["statuses"]).map(&:to_s) + transitions.flat_map { |edge| [edge["from"], edge["to"]] } + active_items.map { |task| task["status"].to_s }).reject(&:empty?).uniq
  {
    "type" => "workflow",
    "direction" => "LR",
    "statuses" => statuses.map do |status|
      node_class = %w[blocked rework_requested].include?(status) ? "blocked" : "workflow"
      node_class = "cancelled" if status == "cancelled"
      { "id" => mermaid_id("S", status), "status" => status, "class" => node_class }
    end,
    "transitions" => transitions,
    "task_positions" => active_items.map do |task|
      { "task_id" => task["id"], "task_node_id" => mermaid_id("T", task["id"]), "status" => task["status"], "status_node_id" => mermaid_id("S", task["status"]), "class" => mermaid_task_class(task) }
    end
  }
end

def agent_map_data(snapshot)
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  nodes = {}
  edges = []

  items.each do |task|
    agent = clean(task["target_agent"])
    role = clean(task["target_role"])
    agent_node = mermaid_id("A", agent)
    role_node = mermaid_id("R", role)
    task_node = mermaid_id("T", task["id"])
    nodes[agent_node] = { "id" => agent_node, "label" => agent, "kind" => "agent", "class" => "agent" }
    nodes[role_node] = { "id" => role_node, "label" => role, "kind" => "role", "class" => "role" }
    nodes[task_node] = { "id" => task_node, "label" => mermaid_label(task["id"], task["status"]), "kind" => "task", "task_id" => task["id"], "class" => mermaid_task_class(task) }
    edges << { "from" => agent_node, "to" => role_node, "type" => "agent_role" }
    edges << { "from" => role_node, "to" => task_node, "type" => "role_task" }
  end

  if items.empty?
    none_node = mermaid_id("A", "none")
    nodes[none_node] = { "id" => none_node, "label" => "no active work", "kind" => "empty", "class" => "done" }
  end

  {
    "type" => "agents",
    "direction" => "LR",
    "nodes" => nodes.values,
    "edges" => edges.uniq
  }
end

def blocker_map_data(snapshot, health_summary)
  project = snapshot.fetch("project", {})
  checks = Array(health_summary["checks"]).select { |check| %w[blocker warn].include?(check["level"].to_s) }
  project_node = { "id" => "P_project", "label" => mermaid_label(project["name"] || File.basename(snapshot["target"].to_s), health_summary["overall"]), "kind" => "project", "class" => health_summary["overall"] == "blocked" ? "blocked" : "warning" }
  nodes = [project_node]
  edges = []

  if checks.empty?
    nodes << { "id" => "C_none", "label" => "no blockers or warnings", "kind" => "check", "class" => "done" }
    edges << { "from" => "P_project", "to" => "C_none", "type" => "status" }
  else
    checks.each do |check|
      check_node = mermaid_id("C", check["code"])
      node_class = check["level"].to_s == "blocker" ? "blocked" : "warning"
      nodes << { "id" => check_node, "label" => mermaid_label(check["code"], shorten(check["message"], 48)), "kind" => "check", "code" => check["code"], "level" => check["level"], "class" => node_class }
      edges << { "from" => "P_project", "to" => check_node, "type" => check["level"] }
      Array(check.dig("evidence", "tasks")).each do |task_id|
        task_node = mermaid_id("T", task_id)
        nodes << { "id" => task_node, "label" => mermaid_label(task_id), "kind" => "task", "task_id" => task_id, "class" => "unknown" }
        edges << { "from" => check_node, "to" => task_node, "type" => "evidence" }
      end
    end
  end

  {
    "type" => "blockers",
    "direction" => "TD",
    "nodes" => nodes.uniq { |node| node["id"] },
    "edges" => edges.uniq
  }
end

def dashboard_projection(snapshot, health_summary, view, level, format, map, focus = "", depth = 2, group_by = "area", github_status = nil)
  project = snapshot.fetch("project", {})
  tasks = snapshot.fetch("tasks", {})
  task_status = tasks.fetch("by_status", {})
  total_tasks = tasks["total"].to_i
  done_tasks = task_status["done"].to_i
  active_items = sorted_work_items(active_work_items(tasks))
  warning_checks = Array(health_summary["checks"]).select { |check| check["level"] == "warn" }
  blocker_checks = Array(health_summary["checks"]).select { |check| check["level"] == "blocker" }
  readiness_source = health_summary.fetch("readiness", {})
  source_refs = snapshot.fetch("source_refs", {})
  agents = Array(value(snapshot, "agents", "active"))
  enabled_agents = agents.count { |agent| agent["status"] == "enabled" }
  deferred_agents = agents.count { |agent| agent["status"] == "deferred" }
  ratio = total_tasks.positive? ? done_tasks.to_f / total_tasks : 0.0

  {
    "schema" => "aiops.project_dashboard.v1",
    "generated_at" => snapshot["generated_at"],
    "target" => snapshot["target"],
    "view" => view,
    "level" => level,
    "format" => format,
    "map" => map,
    "focus" => focus.to_s.empty? ? nil : focus.to_s,
    "depth" => depth.to_i,
    "group_by" => group_by,
    "project" => {
      "name" => project["name"] || File.basename(snapshot["target"].to_s),
      "core_version" => snapshot["core_version"],
      "recorded_core_version" => project["recorded_core_version"],
      "operating_mode" => project["operating_mode"],
      "workflow_policy" => project["workflow_policy"],
      "knowledge_mode" => project["knowledge_mode"]
    },
    "status" => {
      "overall" => health_summary["overall"] || snapshot.dig("health", "overall"),
      "blockers" => health_summary.dig("summary", "blockers").to_i,
      "warnings" => health_summary.dig("summary", "warnings").to_i
    },
    "progress" => {
      "total_tasks" => total_tasks,
      "done_tasks" => done_tasks,
      "active_tasks" => tasks["active"].to_i,
      "done_ratio" => ratio.round(4)
    },
    "readiness" => {
      "bootstrap" => readiness_source["bootstrap"],
      "task_work" => readiness_source["task_work"],
      "multi_agent" => readiness_source["multi_agent"],
      "migration" => readiness_source["migration"]
    },
    "git" => {
      "branch" => source_refs["local_branch"],
      "head" => source_refs["local_head"],
      "canonical_status_ref" => source_refs["canonical_status_ref"],
      "canonical_status_sha" => source_refs["canonical_status_sha"],
      "recorded_status_sha" => source_refs["recorded_status_sha"],
      "status_ref_state" => source_refs["status_ref_state"]
    },
    "agents" => {
      "enabled" => enabled_agents,
      "deferred" => deferred_agents,
      "total" => agents.length,
      "active_roles" => Array(value(snapshot, "agents", "active_roles")),
      "items" => agents
    },
    "tasks" => {
      "total" => total_tasks,
      "active" => tasks["active"].to_i,
      "by_status" => task_status,
      "items" => Array(tasks["items"]).map { |task| dashboard_task_item(task, snapshot["target"]) },
      "active_items" => active_items.map { |task| dashboard_task_item(task, snapshot["target"]) }
    },
    "risks" => {
      "blockers" => blocker_checks,
      "warnings" => warning_checks
    },
    "control" => snapshot["control"],
    "next" => Array(snapshot["next"]),
    "maps" => {
      "summary" => summary_map_data(snapshot),
      "dependencies" => dependency_map_data(snapshot, focus, depth),
      "swimlane" => swimlane_map_data(snapshot, group_by),
      "critical_path" => critical_path_map_data(snapshot, focus, depth),
      "workflow" => workflow_map_data(snapshot),
      "agents" => agent_map_data(snapshot),
      "blockers" => blocker_map_data(snapshot, health_summary)
    },
    "views" => {
      "risk" => risk_dashboard_data(snapshot, health_summary),
      "agents" => agent_dashboard_data(snapshot),
      "release" => release_dashboard_data(snapshot, health_summary, github_status)
    }
  }
end

def html_status_class(value)
  text = value.to_s.downcase
  return "ok" if %w[ok complete completed allowed ready recorded_current not_required done true ready_for_release_check enabled available success match mergeable light].include?(text)
  return "warn" if %w[warning allowed_with_warnings sync_required not_recorded recorded_stale migration_needed review_needed review_required scoped proposed partial pending queued waiting requested different action_required stale standard].include?(text)
  return "bad" if %w[blocked missing needs_canonical_status_ref ref_not_found_locally false rework_requested disabled unavailable failure timed_out startup_failure conflicting strict invalid].include?(text)
  return "active" if %w[approved in_progress verification_ready completion_review].include?(text)
  "neutral"
end

def html_badge(value, label = nil)
  text = label.nil? ? html_status_label(value) : clean(label, "없음")
  %Q(<span class="badge #{html_status_class(value)}">#{html_escape(text)}</span>)
end

def html_metric_card(label, value, detail = nil, state = nil)
  detail_html = detail.to_s.empty? ? "" : %Q(<p>#{html_escape(detail)}</p>)
  state_class = html_status_class(state || value)
  %Q(<article class="metric #{state_class}"><span>#{html_escape(label)}</span><strong>#{html_escape(value)}</strong>#{detail_html}</article>)
end

def html_humanize_key(value)
  clean(value, "없음").tr("_", " ").gsub(/\b\w/) { |char| char.upcase }
end

def html_humanize_identifier(value)
  return "" if value.to_s.strip.empty?
  value.to_s.tr("_", " ").gsub(/\b\w/) { |char| char.upcase }
end

def html_dashboard_locale
  $dashboard_locale.to_s.empty? ? "ko" : $dashboard_locale.to_s
end

def html_label_catalog(locale = html_dashboard_locale)
  $dashboard_label_catalog_cache ||= {}
  cache_key = locale.to_s
  return $dashboard_label_catalog_cache[cache_key] if $dashboard_label_catalog_cache.key?(cache_key)

  catalogs = {
    "ko" => {
      "fallback" => {
        "empty" => "없음",
        "role" => "담당 미지정",
        "team" => "팀 미지정",
        "agent" => "담당자 미지정"
      },
      "status" => {
        "ok" => "정상",
        "warning" => "주의 필요",
        "blocked" => "차단됨",
        "complete" => "완료",
        "allowed" => "허용",
        "ready" => "준비됨",
        "recorded_current" => "최신 동기화",
        "recorded_stale" => "동기화 필요",
        "not_recorded" => "기록 필요",
        "not_required" => "필요 없음",
        "not_configured" => "설정 필요",
        "needs_canonical_status_ref" => "공용 기준 설정 필요",
        "unresolved" => "확인 필요",
        "missing" => "누락",
        "partial" => "부분 설정",
        "ref_not_found_locally" => "기준 브랜치 확인 필요",
        "done" => "완료",
        "true" => "가능",
        "false" => "불가",
        "ready_for_release_check" => "출시 검증 가능",
        "review_required" => "검토 필요",
        "review_needed" => "검토 필요",
        "enabled" => "사용 가능",
        "deferred" => "보류",
        "disabled" => "비활성",
        "allowed_with_warnings" => "경고 있음",
        "sync_required" => "동기화 필요",
        "migration_needed" => "마이그레이션 필요",
        "proposed" => "후보",
        "scoped" => "범위 확정",
        "approved" => "승인됨",
        "in_progress" => "진행 중",
        "verification_ready" => "검증 대기",
        "verification_passed" => "검증 통과",
        "completion_review" => "완료 검토",
        "rework_requested" => "재작업 필요",
        "cancelled" => "취소",
        "available" => "확인됨",
        "unavailable" => "확인 불가",
        "not_applicable" => "해당 없음",
        "not_found" => "없음",
        "success" => "통과",
        "failure" => "실패",
        "pending" => "진행 중",
        "queued" => "대기열",
        "waiting" => "대기 중",
        "requested" => "요청됨",
        "completed" => "완료",
        "neutral" => "중립",
        "skipped" => "건너뜀",
        "timed_out" => "시간 초과",
        "startup_failure" => "시작 실패",
        "action_required" => "조치 필요",
        "stale" => "오래됨",
        "match" => "버전 일치",
        "different" => "버전 다름",
        "local_version_missing" => "로컬 버전 없음",
        "release_missing" => "릴리스 없음",
        "mergeable" => "병합 가능",
        "conflicting" => "충돌 있음",
        "unknown" => "확인되지 않음"
      },
      "role" => {
        "Direction Role" => "제품 방향 결정",
        "Lead Role" => "계획/조율",
        "Execution Role" => "구현/실행",
        "Verification Role" => "검증",
        "Completion Role" => "완료 판정",
        "Ops Governance Role" => "운영 관리",
        "Operator Role" => "한 세션 진행 권한"
      },
      "team" => {
        "Product Team" => "제품팀",
        "Design Team" => "디자인팀",
        "Core Development Team" => "개발팀",
        "Quality Team" => "품질팀",
        "AI Ops Team" => "운영팀",
        "Future Team" => "보류 영역"
      },
      "agent" => {
        "Product Lead Agent" => "제품 리드",
        "Product Planning Agent" => "제품 기획 담당",
        "Design Lead Agent" => "디자인 리드",
        "UI/UX Design Agent" => "UI/UX 디자인 담당",
        "Development Lead Agent" => "개발 리드",
        "iOS Agent" => "iOS 구현 담당",
        "Backend Agent" => "백엔드 구현 담당",
        "Android Agent" => "Android 구현 담당",
        "Design QA Agent" => "디자인 검증 담당",
        "iOS QA Agent" => "iOS 검증 담당",
        "Backend QA Agent" => "백엔드 검증 담당",
        "Product QA Agent" => "제품 검증 담당",
        "AI Ops Agent" => "운영 관리 담당",
        "Lead Agent" => "리드 담당",
        "Deferred Agent" => "보류 담당",
        "PM Agent" => "프로젝트 관리 담당",
        "QA Agent" => "품질 검증 담당",
        "Development Agent" => "개발 담당"
      },
      "project_setting" => {
        "multi_team" => "여러 팀 협업",
        "single_team" => "단일 팀",
        "standard_vnext" => "표준 워크플로우",
        "standard" => "표준 워크플로우",
        "context_packs" => "컨텍스트 팩",
        "guided_full" => "전체 안내형 설정",
        "implementation_ready" => "구현 가능",
        "path_plus_domain" => "경로와 도메인 기준",
        "project_plus_team_board" => "프로젝트/팀 보드 병행",
        "pr_required" => "PR 필수"
      },
      "workflow" => {
        "feature" => "기능 개발",
        "docs" => "문서 정리",
        "bugfix" => "버그 수정",
        "qa" => "품질 검증",
        "ops" => "운영 작업",
        "ops_migration" => "운영 전환"
      },
      "capability" => {
        "product_direction" => "제품 방향 결정",
        "priority_management" => "우선순위 관리",
        "product_scoping" => "제품 범위 정리",
        "product_dependency_management" => "제품 의존성 조율",
        "approval_preparation" => "승인 준비",
        "parent_task_completion" => "상위 일감 완료 처리",
        "product_documentation" => "제품 문서 정리",
        "roadmap_management" => "로드맵 관리",
        "task_reporting" => "작업 보고",
        "design_scoping" => "디자인 범위 정리",
        "design_dependency_management" => "디자인 의존성 조율",
        "design_child_completion" => "디자인 하위 일감 완료",
        "ux_flow" => "사용자 흐름 설계",
        "ui_design" => "화면 디자인",
        "prototyping" => "프로토타입 제작",
        "design_handoff" => "디자인 핸드오프",
        "technical_planning" => "기술 계획",
        "ownership_review" => "소유권/담당 범위 검토",
        "dependency_management" => "의존성 관리",
        "development_child_completion" => "개발 하위 일감 완료",
        "merge_coordination" => "병합 조율",
        "ios_implementation" => "iOS 구현",
        "developer_verification" => "개발자 검증",
        "backend_architecture" => "백엔드 구조 설계",
        "api_contract" => "API 계약 정의",
        "backend_implementation" => "백엔드 구현",
        "android_implementation" => "Android 구현",
        "design_qa" => "디자인 QA",
        "accessibility_review" => "접근성 검토",
        "design_handoff_review" => "디자인 핸드오프 검토",
        "ios_qa" => "iOS QA",
        "regression_test" => "회귀 테스트",
        "design_fidelity_review" => "디자인 반영 검토",
        "api_qa" => "API QA",
        "contract_test" => "계약 테스트",
        "security_check" => "보안 점검",
        "privacy_review" => "개인정보 검토",
        "cross_domain_reconciliation" => "영역 간 정합성 확인",
        "source_of_truth_governance" => "기준 문서 관리",
        "independent_validation" => "독립 검증",
        "ops_audit" => "운영 감사",
        "process_governance" => "프로세스 관리",
        "workflow_governance" => "워크플로우 관리",
        "ops_migration" => "운영 마이그레이션",
        "scope_definition" => "범위 정의",
        "implementation" => "구현",
        "future_work" => "향후 작업",
        "completion_review" => "완료 검토",
        "verification" => "검증"
      },
      "next_action" => {
        "start execution" => "구현 시작",
        "approve or split" => "승인 또는 분할",
        "scope or approve" => "범위 정리 또는 승인",
        "start verification" => "검증 시작",
        "start completion" => "완료 검토 시작",
        "review rework" => "재작업 검토",
        "no action" => "다음 조치 없음"
      },
      "check" => {
        "task_metadata_incomplete" => "일감 메타데이터 누락",
        "task_status_ref_missing" => "일감 기준 SHA 누락",
        "unresolved_decisions_present" => "미해결 결정 항목 있음",
        "canonical_status_stale" => "공용 기준 상태 동기화 필요",
        "canonical_status_current" => "공용 기준 상태 최신",
        "core_version_current" => "코어 버전 최신",
        "migration_needed" => "마이그레이션 필요",
        "core_missing" => "AI Ops 코어 없음",
        "project_config_missing" => "프로젝트 설정 없음",
        "adapter_missing" => "Adapter 안내 파일 없음",
        "required_file_missing" => "필수 파일 없음",
        "required_dir_missing" => "필수 디렉터리 없음",
        "workflow_catalog_missing" => "Workflow catalog 파일 없음"
      },
      "approval" => {
        "commit" => "커밋",
        "push" => "푸시",
        "create_pr" => "PR 생성",
        "merge" => "병합",
        "deploy" => "배포",
        "external_configuration_changes" => "외부 설정 변경",
        "task_start" => "일감 시작",
        "task_transition" => "일감 상태 전환"
      },
      "group_by" => {
        "area" => "영역",
        "agent" => "담당자",
        "role" => "역할",
        "status" => "상태",
        "workflow" => "작업 유형"
      },
      "map_title" => {
        "summary" => "프로젝트 요약 맵",
        "dependencies" => "일감 의존성 맵",
        "swimlane" => "작업 보드 맵",
        "critical-path" => "핵심 경로 맵",
        "workflow" => "작업 흐름 맵",
        "agents" => "담당자 / 역할 맵",
        "blockers" => "차단 / 주의 맵"
      },
      "map_badge" => {
        "summary" => "요약",
        "dependencies" => "의존성",
        "swimlane" => "작업 보드",
        "critical-path" => "핵심 경로",
        "workflow" => "작업 흐름",
        "agents" => "담당자",
        "blockers" => "차단/주의"
      },
      "ui" => {
        "project_status" => "%{project} 상태",
        "project_work" => "%{project} 일감",
        "project_work_tree" => "%{project} 일감 트리",
        "project_risks" => "%{project} 위험",
        "project_agents" => "%{project} 에이전트",
        "project_release" => "%{project} 출시 준비",
        "overall_status" => "전체 상태",
        "blockers_warnings" => "차단 %{blockers}개 / 주의 %{warnings}개",
        "progress" => "진행률",
        "completed_progress" => "%{done} / %{total} 완료",
        "operations" => "운영 상태",
        "task_work" => "작업 가능",
        "collaboration" => "협업 상태",
        "migration" => "마이그레이션",
        "canonical_status" => "공용 기준 상태",
        "workflow_policy" => "작업 흐름 정책",
        "current_work" => "현재 일감",
        "warnings" => "주의 항목",
        "blockers" => "차단 항목",
        "next_recommendations" => "다음 추천",
        "none" => "없음",
        "more" => "... %{count}개 더 있음",
        "active_tasks" => "활성 일감",
        "status_summary" => "상태 요약",
        "task_list" => "일감 목록",
        "role" => "담당 역할",
        "agent" => "담당 에이전트",
        "next" => "다음",
        "workflow" => "작업 유형",
        "lock" => "잠금",
        "command" => "명령",
        "current_tasks" => "현재 일감",
        "assigned" => "담당",
        "risk_signals" => "위험 신호",
        "unresolved_decisions" => "미해결 결정",
        "task_metadata_missing" => "일감 메타데이터 누락",
        "task_status_ref_missing" => "일감 기준 SHA 누락",
        "agent_drift" => "에이전트 drift",
        "agents" => "에이전트",
        "agent_counts" => "활성 %{enabled}명 / 보류 %{deferred}명 / 전체 %{total}명",
        "assigned_tasks" => "담당 일감 %{count}개",
        "roles" => "역할",
        "role_unassigned" => "역할 미지정",
        "tasks_by_role" => "역할별 일감",
        "release_status" => "출시 상태",
        "readiness" => "준비 상태",
        "bootstrap" => "운영 설정",
        "multi_agent" => "다중 담당자",
        "release_check" => "출시 전 확인",
        "approvals" => "사용자 승인",
        "github_status" => "GitHub 상태",
        "github_release_status" => "GitHub 출시 상태",
        "github_connection_status" => "연결 상태",
        "repository" => "저장소",
        "branch" => "브랜치",
        "pull_request" => "Pull Request",
        "required_checks" => "필수 검사",
        "latest_ci" => "최근 CI",
        "latest_release" => "최근 릴리스",
        "local_version" => "로컬 VERSION",
        "unavailable_reason" => "확인 불가 사유",
        "dashboard_title" => "AI Ops 프로젝트 대시보드",
        "generated_at" => "생성 시각",
        "how_to_read" => "보는 법",
        "summary_guide" => "요약 안내",
        "guide_text" => "상단 카드는 프로젝트 설정, 진행률, 다중 담당자 준비 상태를 빠르게 보여줍니다. 아래 작업 현황은 지금 처리 가능한 일감과 담당 역할/담당자를 정리합니다. 맵은 접었다 펼칠 수 있고, 복잡한 의존성 맵은 +/- 버튼으로 확대하거나 축소해서 봅니다.",
        "legend_ok" => "초록: 정상 / 완료 / 사용 가능",
        "legend_active" => "파랑: 진행 대상 / 승인됨",
        "legend_warn" => "노랑: 주의 / 범위 확정 / 후보",
        "legend_bad" => "빨강: 차단 / 비활성",
        "actionable_tasks" => "진행 대상 일감",
        "actionable_tasks_detail" => "현재 처리 가능한 일감",
        "multi_agent_status" => "다중 담당자 상태",
        "collaboration_detail" => "협업 기준 상태",
        "core_version" => "코어 버전",
        "release_gate" => "출시 게이트",
        "local_readiness" => "로컬 준비도 기준",
        "project_settings" => "프로젝트 설정",
        "knowledge_mode" => "지식 관리 방식",
        "current_recorded" => "현재 %{current} / 기록 %{recorded}",
        "state" => "상태",
        "initial_setup" => "초기 설정",
        "task_activity" => "일감 작업",
        "work_status" => "작업 현황",
        "task" => "일감",
        "status" => "상태",
        "risk_profile" => "운영 프로필",
        "owner" => "담당자",
        "next_action" => "다음 조치",
        "agent_status" => "담당자 현황",
        "enabled_deferred" => "사용 가능 %{enabled}명 / 보류 %{deferred}명",
        "release_readiness" => "출시 준비",
        "release_check_command" => "점검 명령",
        "next_actions" => "다음 조치",
        "graph_explorer" => "일감 탐색",
        "graph_explorer_help" => "검색과 필터로 작업 표와 의존성 맵을 함께 좁힙니다.",
        "shown_count" => "%{count}개 표시",
        "task_search" => "일감 검색",
        "task_search_placeholder" => "ID 또는 제목 검색",
        "all_agents" => "전체 담당자",
        "all_roles" => "전체 역할",
        "all_workflows" => "전체 작업 유형",
        "focus_task" => "중심 일감",
        "all_flow" => "전체 흐름",
        "connection_depth" => "연결 깊이",
        "depth_steps" => "%{count}단계",
        "show_status" => "상태 표시",
        "reset" => "초기화",
        "no_matching_tasks" => "조건에 맞는 진행 일감이 없습니다",
        "large_graph_warning" => "의존성 맵에 %{count}개 일감이 표시됩니다. 중심 일감과 연결 깊이를 선택하면 더 읽기 쉽습니다.",
        "no_warning_items" => "주의 항목 없음",
        "no_blocker_items" => "차단 항목 없음",
        "capability_unassigned" => "역량 미지정",
        "no_registered_agents" => "등록된 담당자 없음",
        "zoom_help" => "확대/축소 후 가로·세로 스크롤로 탐색",
        "mermaid_source" => "Mermaid 원본 보기",
        "map_render_failed" => "맵 렌더링 실패: %{message}",
        "no_matching_map_tasks" => "조건에 맞는 일감 없음",
        "map_dependencies" => "일감 간 선후관계입니다. 복잡하면 --focus와 --depth로 좁혀 보세요.",
        "map_dependencies_focused" => "%{focus} 기준 앞뒤 %{depth}단계 의존성입니다.",
        "map_summary" => "Task를 영역 단위로 접은 요약 맵입니다. 큰 프로젝트는 여기서 전체 흐름을 먼저 봅니다.",
        "map_swimlane" => "%{group} 기준으로 활성 일감을 나눈 작업 보드형 맵입니다.",
        "map_critical_path" => "출시/목표 Task까지 필요한 선행 경로를 휴리스틱으로 좁혀 보여줍니다.",
        "map_workflow" => "상태 전이 흐름과 현재 일감이 놓인 위치입니다.",
        "map_agents" => "담당자, 역할, 일감 연결입니다.",
        "map_blockers" => "현재 warning/blocker가 어디에서 발생하는지 보여줍니다.",
        "map_default" => "관계 맵입니다.",
        "footer" => "맵은 브라우저에서 Mermaid로 렌더링됩니다. 각 맵 아래의 원본 보기는 다른 도구로 옮기거나 문제를 확인할 때 사용합니다."
      }
    },
    "en" => {
      "fallback" => {
        "empty" => "None",
        "role" => "Role unassigned",
        "team" => "Team unassigned",
        "agent" => "Agent unassigned"
      },
      "status" => {
        "ok" => "OK", "warning" => "Warning", "blocked" => "Blocked", "complete" => "Complete",
        "allowed" => "Allowed", "ready" => "Ready", "recorded_current" => "In sync",
        "recorded_stale" => "Sync required", "not_recorded" => "Not recorded", "not_required" => "Not required",
        "not_configured" => "Not configured", "needs_canonical_status_ref" => "Canonical status required",
        "unresolved" => "Review required", "missing" => "Missing", "partial" => "Partial",
        "ref_not_found_locally" => "Reference unavailable", "done" => "Done", "true" => "Available",
        "false" => "Unavailable", "ready_for_release_check" => "Ready for release check",
        "review_required" => "Review required", "review_needed" => "Review required", "enabled" => "Enabled",
        "deferred" => "Deferred", "disabled" => "Disabled", "allowed_with_warnings" => "Allowed with warnings",
        "sync_required" => "Sync required", "migration_needed" => "Migration required", "proposed" => "Proposed",
        "scoped" => "Scoped", "approved" => "Approved", "in_progress" => "In progress",
        "verification_ready" => "Ready for verification", "verification_passed" => "Verification passed",
        "completion_review" => "Completion review", "rework_requested" => "Rework requested",
        "cancelled" => "Cancelled", "available" => "Available", "unavailable" => "Unavailable",
        "not_applicable" => "Not applicable", "not_found" => "Not found", "success" => "Passed",
        "failure" => "Failed", "pending" => "Pending", "queued" => "Queued", "waiting" => "Waiting",
        "requested" => "Requested", "completed" => "Completed", "neutral" => "Neutral", "skipped" => "Skipped",
        "timed_out" => "Timed out", "startup_failure" => "Startup failed", "action_required" => "Action required",
        "stale" => "Stale", "match" => "Version matches", "different" => "Version differs",
        "local_version_missing" => "Local version missing", "release_missing" => "Release missing",
        "mergeable" => "Mergeable", "conflicting" => "Conflicting", "unknown" => "Unknown"
      },
      "role" => {
        "Direction Role" => "Product direction", "Lead Role" => "Planning / coordination",
        "Execution Role" => "Implementation / execution", "Verification Role" => "Verification",
        "Completion Role" => "Completion decision", "Ops Governance Role" => "Operations governance", "Operator Role" => "Single-session operator"
      },
      "project_setting" => {
        "multi_team" => "Multiple teams", "single_team" => "Single team", "standard_vnext" => "Standard workflow",
        "standard" => "Standard workflow", "context_packs" => "Context packs", "guided_full" => "Guided full setup",
        "implementation_ready" => "Implementation ready", "path_plus_domain" => "Path and domain ownership",
        "project_plus_team_board" => "Project and team boards", "pr_required" => "Pull request required"
      },
      "workflow" => {
        "feature" => "Feature development", "docs" => "Documentation", "bugfix" => "Bug fix",
        "qa" => "Quality verification", "ops" => "Operations", "ops_migration" => "Operations migration"
      },
      "next_action" => {
        "start execution" => "Start implementation", "approve or split" => "Approve or split",
        "scope or approve" => "Scope or approve", "start verification" => "Start verification",
        "start completion" => "Start completion review", "review rework" => "Review rework", "no action" => "No next action"
      },
      "check" => {
        "task_metadata_incomplete" => "Task metadata missing", "task_status_ref_missing" => "Task baseline SHA missing",
        "unresolved_decisions_present" => "Unresolved decisions", "canonical_status_stale" => "Canonical status sync required",
        "canonical_status_current" => "Canonical status current", "core_version_current" => "Core version current",
        "migration_needed" => "Migration required", "core_missing" => "AI Ops core missing",
        "project_config_missing" => "Project configuration missing", "adapter_missing" => "Adapter guide missing",
        "required_file_missing" => "Required file missing", "required_dir_missing" => "Required directory missing",
        "workflow_catalog_missing" => "Workflow catalog missing"
      },
      "approval" => {
        "commit" => "Commit", "push" => "Push", "create_pr" => "Create pull request", "merge" => "Merge",
        "deploy" => "Deploy", "external_configuration_changes" => "External configuration change",
        "task_start" => "Start task", "task_transition" => "Transition task"
      },
      "group_by" => {"area" => "Area", "agent" => "Agent", "role" => "Role", "status" => "Status", "workflow" => "Workflow"},
      "map_title" => {
        "summary" => "Project summary map", "dependencies" => "Task dependency map", "swimlane" => "Work board map",
        "critical-path" => "Critical path map", "workflow" => "Workflow map", "agents" => "Agent / role map",
        "blockers" => "Blocker / warning map"
      },
      "map_badge" => {
        "summary" => "Summary", "dependencies" => "Dependencies", "swimlane" => "Work board",
        "critical-path" => "Critical path", "workflow" => "Workflow", "agents" => "Agents", "blockers" => "Blockers / warnings"
      },
      "ui" => {
        "project_status" => "%{project} status", "project_work" => "%{project} work", "project_work_tree" => "%{project} work tree",
        "project_risks" => "%{project} risks", "project_agents" => "%{project} agents", "project_release" => "%{project} release readiness",
        "overall_status" => "Overall status", "blockers_warnings" => "%{blockers} blockers / %{warnings} warnings",
        "progress" => "Progress", "completed_progress" => "%{done} / %{total} complete", "operations" => "Operations",
        "task_work" => "Task work", "collaboration" => "Collaboration", "migration" => "Migration",
        "canonical_status" => "Canonical status", "workflow_policy" => "Workflow policy", "current_work" => "Current work",
        "warnings" => "Warnings", "blockers" => "Blockers", "next_recommendations" => "Recommended next steps",
        "none" => "None", "more" => "... %{count} more", "active_tasks" => "Active tasks", "status_summary" => "Status summary",
        "task_list" => "Task list", "role" => "Role", "agent" => "Agent", "next" => "Next", "workflow" => "Workflow",
        "lock" => "Lock", "command" => "Command", "current_tasks" => "Current tasks", "assigned" => "Assigned",
        "risk_signals" => "Risk signals", "unresolved_decisions" => "Unresolved decisions",
        "task_metadata_missing" => "Task metadata missing", "task_status_ref_missing" => "Task baseline SHA missing",
        "agent_drift" => "Agent drift", "agents" => "Agents", "agent_counts" => "%{enabled} enabled / %{deferred} deferred / %{total} total",
        "assigned_tasks" => "%{count} assigned tasks", "roles" => "Roles", "role_unassigned" => "Role unassigned",
        "tasks_by_role" => "Tasks by role", "release_status" => "Release status", "readiness" => "Readiness",
        "bootstrap" => "Bootstrap", "multi_agent" => "Multi-agent", "release_check" => "Release check",
        "approvals" => "User approvals", "github_status" => "GitHub status", "github_release_status" => "GitHub Release Status", "github_connection_status" => "Connection status", "repository" => "Repository", "branch" => "Branch",
        "pull_request" => "Pull Request", "required_checks" => "Required checks", "latest_ci" => "Latest CI",
        "latest_release" => "Latest release", "local_version" => "Local VERSION", "unavailable_reason" => "Unavailable reason",
        "dashboard_title" => "AI Ops Project Dashboard", "generated_at" => "Generated at", "how_to_read" => "How to read",
        "summary_guide" => "Summary guide",
        "guide_text" => "The top cards summarize project setup, progress, and multi-agent readiness. The work section lists actionable tasks and ownership. Maps can be collapsed, expanded, and zoomed for large dependency graphs.",
        "legend_ok" => "Green: OK / complete / enabled", "legend_active" => "Blue: active / approved",
        "legend_warn" => "Yellow: warning / scoped / proposed", "legend_bad" => "Red: blocked / disabled",
        "actionable_tasks" => "Actionable tasks", "actionable_tasks_detail" => "Tasks ready for action",
        "multi_agent_status" => "Multi-agent status", "collaboration_detail" => "Collaboration readiness",
        "core_version" => "Core version", "release_gate" => "Release gate", "local_readiness" => "Local readiness",
        "project_settings" => "Project settings", "knowledge_mode" => "Knowledge mode",
        "current_recorded" => "Current %{current} / recorded %{recorded}", "state" => "Status", "initial_setup" => "Initial setup",
        "task_activity" => "Task activity", "work_status" => "Work status", "task" => "Task", "status" => "Status", "risk_profile" => "Workflow profile",
        "owner" => "Owner", "next_action" => "Next action", "agent_status" => "Agent status",
        "enabled_deferred" => "%{enabled} enabled / %{deferred} deferred", "release_readiness" => "Release readiness",
        "release_check_command" => "Release check command", "next_actions" => "Next actions",
        "graph_explorer" => "Task explorer", "graph_explorer_help" => "Use search and filters to narrow the task table and dependency map together.",
        "shown_count" => "%{count} shown", "task_search" => "Task search", "task_search_placeholder" => "Search by ID or title",
        "all_agents" => "All agents", "all_roles" => "All roles", "all_workflows" => "All workflows",
        "focus_task" => "Focus task", "all_flow" => "All tasks", "connection_depth" => "Connection depth",
        "depth_steps" => "%{count} levels", "show_status" => "Statuses", "reset" => "Reset",
        "no_matching_tasks" => "No tasks match the current filters", "large_graph_warning" => "%{count} tasks are shown in the dependency map. Select a focus task and depth to make it easier to read.",
        "no_warning_items" => "No warnings", "no_blocker_items" => "No blockers", "capability_unassigned" => "Capabilities unassigned",
        "no_registered_agents" => "No registered agents", "zoom_help" => "Zoom, then use horizontal and vertical scrolling to explore",
        "mermaid_source" => "View Mermaid source", "map_render_failed" => "Map rendering failed: %{message}",
        "no_matching_map_tasks" => "No matching tasks",
        "map_dependencies" => "Task dependencies. Use --focus and --depth to narrow a complex graph.",
        "map_dependencies_focused" => "Dependencies %{depth} levels before and after %{focus}.",
        "map_summary" => "A project summary grouped by area. Start here to understand a large project.",
        "map_swimlane" => "Active tasks grouped by %{group}.",
        "map_critical_path" => "A heuristic view of prerequisite paths to release and goal tasks.",
        "map_workflow" => "Workflow transitions and the current position of tasks.",
        "map_agents" => "Connections between agents, roles, and tasks.",
        "map_blockers" => "Where current warnings and blockers originate.",
        "map_default" => "Relationship map.",
        "footer" => "Maps are rendered with Mermaid in the browser. Use the source view to move a map into another tool or troubleshoot rendering."
      }
    }
  }
  base = catalogs.fetch(locale.to_s, catalogs.fetch("ko"))
  overrides = $dashboard_locale_override.is_a?(Hash) ? $dashboard_locale_override : {}
  merged_catalog = base.each_with_object({}) do |(category, labels), merged|
    merged[category] = labels.merge(overrides.fetch(category, {}))
  end.tap do |merged|
    overrides.each { |category, labels| merged[category] = labels unless merged.key?(category) }
  end
  $dashboard_label_catalog_cache[cache_key] = merged_catalog
end

def dashboard_text(key, values = {})
  template = html_localized_label("ui", key, key.to_s.tr("_", " "))
  values.reduce(template) { |text, (name, value)| text.gsub("%{#{name}}", value.to_s) }
end

def html_fallback_label(category)
  catalog = html_label_catalog
  fallback_key = {
    "role" => "role",
    "team" => "team",
    "agent" => "agent"
  }[category.to_s] || "empty"
  catalog.fetch("fallback", {}).fetch(fallback_key, html_dashboard_locale == "en" ? "None" : "없음")
end

def html_localized_label(category, value, fallback = nil)
  text = value.to_s
  labels = html_label_catalog.fetch(category.to_s, {})
  labels[text] || labels[text.downcase] || (fallback || html_humanize_key(value))
end

def html_entity_fallback(category, value)
  text = value.to_s.strip
  text.empty? ? html_fallback_label(category) : html_humanize_identifier(text)
end

def html_status_label(value)
  html_localized_label("status", value)
end

def html_role_label(value)
  html_localized_label("role", value, html_entity_fallback("role", value))
end

def html_team_label(value)
  html_localized_label("team", value, html_entity_fallback("team", value))
end

def html_agent_label(value)
  html_localized_label("agent", value, html_entity_fallback("agent", value))
end

def html_project_setting_label(value)
  html_localized_label("project_setting", value)
end

def html_workflow_label(value)
  html_localized_label("workflow", value)
end

def html_capability_label(value)
  html_localized_label("capability", value)
end

def html_next_action_label(value)
  html_localized_label("next_action", value)
end

def html_check_label(value)
  html_localized_label("check", value)
end

def html_approval_label(value)
  html_localized_label("approval", value)
end

def html_group_by_label(value)
  html_localized_label("group_by", value)
end

def html_task_group_value_label(group_by, value)
  case group_by
  when "agent"
    html_agent_label(value)
  when "role"
    html_role_label(value)
  when "status"
    html_status_label(value)
  when "workflow"
    html_workflow_label(value)
  else
    clean(value, "General")
  end
end

def html_check_message(message)
  text = message.to_s
  return text if html_dashboard_locale == "en"
  case text
  when /\A(\d+) task\(s\) missing status, workflow, or target_role\z/
    "#{$1}개 일감에 상태, 작업 유형 또는 담당 역할 정보가 없습니다"
  when /\A(\d+) active task\(s\) missing status_ref_sha\z/
    "진행 중인 일감 #{$1}개에 기준 SHA가 없습니다"
  when /\Arecorded canonical status SHA is stale; run aiops sync-status\z/
    "공용 기준 SHA 기록이 오래됐습니다. aiops sync-status를 실행하세요"
  when /\Arecorded canonical status SHA is current\z/
    "공용 기준 SHA 기록이 최신입니다"
  when /\A(\d+) unresolved decision marker\(s\) found\z/
    "미해결 결정 표시 #{$1}개가 있습니다"
  else
    field_labels = {
      "status_ref_sha" => "기준 SHA",
      "target_role" => "담당 역할",
      "target_agent" => "담당자",
      "workflow" => "작업 유형",
      "status" => "상태"
    }
    field_labels.reduce(text) { |out, (field, label)| out.gsub(/(?<![-\w])#{Regexp.escape(field)}(?![-\w])/, label) }
  end
end

def html_map_title(name)
  html_localized_label("map_title", name, name.to_s)
end

def html_map_badge_label(name)
  html_localized_label("map_badge", name)
end

def cli_title(enabled, text)
  colorize(enabled, text, "1;36")
end

def cli_display_label(category, value, default_label = nil)
  text = value.to_s
  label = html_localized_label(category, text)
  labels = html_label_catalog.fetch(category.to_s, {})
  known = labels.key?(text) || labels.key?(text.downcase)
  default_label ||= html_dashboard_locale == "en" ? "Review required" : "확인 필요"
  return default_label if !text.empty? && !known && text =~ /\A[A-Za-z0-9_ -]+\z/
  label
end

def cli_status_label(value)
  cli_display_label("status", value)
end

def cli_check_label(value)
  cli_display_label("check", value, html_dashboard_locale == "en" ? "Check" : "확인 항목")
end

def cli_action_label(value)
  cli_display_label("approval", value, html_dashboard_locale == "en" ? "Action required" : "조치 필요")
end

def cli_status_value(enabled, value)
  colorize(enabled, cli_status_label(value), severity_color(value))
end

def cli_task_status_value(enabled, value)
  colorize(enabled, cli_status_label(value), task_status_color(value))
end

def cli_role_value(enabled, value)
  colorize(enabled, html_role_label(value), "34")
end

def cli_entity_name(value, fallback)
  text = value.to_s.strip
  text.empty? ? fallback : text
end

def cli_agent_value(enabled, value)
  colorize(enabled, cli_entity_name(value, html_fallback_label("agent")), "36")
end

def cli_team_label(value)
  cli_entity_name(value, html_fallback_label("team"))
end

def cli_workflow_value(enabled, value)
  colorize(enabled, html_workflow_label(value), "36")
end

def cli_next_action_value(enabled, value)
  colorize(enabled, html_next_action_label(value), next_action_color(value))
end

def cli_project_name(snapshot)
  snapshot.dig("project", "name") || File.basename(snapshot["target"].to_s)
end

def cli_check_message(message, check_code = nil, evidence = nil)
  text = message.to_s
  path = evidence.is_a?(Hash) ? evidence["path"].to_s.strip : ""
  path = text.sub(/ missing(?:;.*)?\z/, "") if path.empty? && text =~ / missing(?:;.*)?\z/
  if html_dashboard_locale == "en"
    return "Required file is missing: #{path}" if check_code.to_s == "required_file_missing" && !path.empty?
    return "Required directory is missing: #{path}" if check_code.to_s == "required_dir_missing" && !path.empty?
    return "Workflow catalog is unreadable: #{path}" if check_code.to_s == "workflow_catalog_missing" && !path.empty?
    return "AI Ops core is not connected; install the seed first." if text == "AI Ops core가 연결되지 않았습니다. seed 설치가 필요합니다."
    return text
  end
  case check_code.to_s
  when "required_file_missing"
    return "#{path} 파일이 없습니다" unless path.empty?
  when "required_dir_missing"
    return "#{path} 디렉터리가 없습니다" unless path.empty?
  when "workflow_catalog_missing"
    return "#{path} 파일을 읽을 수 없습니다" unless path.empty?
  end
  case text
  when /\A\.ai core missing; run aiops seed first\z/
    "AI Ops 코어가 없습니다. aiops seed를 먼저 실행하세요"
  when /\AAI Ops core가 연결되지 않았습니다\. seed 설치가 필요합니다\.\z/
    "AI Ops 코어가 연결되지 않았습니다. seed 설치가 필요합니다."
  when /\A\.ai_project missing; run bootstrap first\z/
    ".ai_project가 없습니다. bootstrap을 먼저 실행하세요"
  when /\Aworkflow catalog missing or unreadable\z/
    "workflow catalog를 읽을 수 없습니다"
  when /\AAGENTS\.md or CLAUDE\.md adapter is missing\z/
    "AGENTS.md 또는 CLAUDE.md 안내 파일이 없습니다"
  when /\Aproject setup has blockers\z/
    "프로젝트 설정에 차단 항목이 있습니다"
  when /\Acanonical status ref is not current\z/
    "공용 기준 상태가 최신이 아닙니다"
  when /\A\.ai_project core_version differs or is missing\z/, /\A\.ai_project core_version differs from current core\z/
    "AI Ops 기록 버전이 현재 코어와 다릅니다"
  when /\A((?:\.ai|\.ai_project|\.ai_knowledge|AGENTS\.md|CLAUDE\.md|[A-Za-z0-9_\/.-]+\.json)[A-Za-z0-9_\/.-]*) missing\z/
    "#{$1} 항목이 없습니다"
  else
    html_check_message(text)
  end
end

def cli_action_reason(reason)
  cli_check_message(reason)
end

def display_command_or_message(step)
  if step.is_a?(Hash) && step["command"]
    step["command"]
  elsif step.is_a?(Hash) && step["message"]
    cli_check_message(step["message"])
  else
    command_or_message(step)
  end
end

def cli_check_line(enabled, check)
  code = check["level"] == "blocker" ? "31" : "33"
  "#{colorize(enabled, cli_check_label(check["code"]), code)}: #{cli_check_message(check["message"], check["code"], check["evidence"])}"
end

def cli_task_groups(items)
  items.group_by { |task| clean(task["status"], "unknown") }
end

def cli_status_count_lines(items, color_enabled, limit = 3)
  grouped = cli_task_groups(items)
  statuses = grouped.keys.sort_by { |status| [status_order(status), status] }
  return ["  #{dashboard_text("none")}"] if statuses.empty?
  statuses.map do |status|
    tasks = grouped[status]
    preview = tasks.first(limit).map { |task| shorten(task["title"], 28) }.join(", ")
    preview = html_dashboard_locale == "en" ? "#{preview} and #{tasks.length - limit} more" : "#{preview} 외 #{tasks.length - limit}개" if tasks.length > limit
    count_text = html_dashboard_locale == "en" ? "#{tasks.length}" : "#{tasks.length}개"
    "  #{cli_task_status_value(color_enabled, status)} #{count_text}  #{preview}"
  end
end

def cli_next_steps(snapshot, health_summary, limit)
  Array(snapshot["next"]).map { |step| display_command_or_message(step) }.compact.uniq.first(limit)
end

def render_user_status_dashboard(snapshot, health_summary, level, color_enabled)
  project = snapshot.fetch("project", {})
  tasks = snapshot.fetch("tasks", {})
  readiness = health_summary.fetch("readiness", {})
  health = health_summary.fetch("summary", {})
  source_refs = snapshot.fetch("source_refs", {})
  items = sorted_work_items(active_work_items(tasks))
  done_tasks = count(tasks.fetch("by_status", {}), "done")
  total_tasks = tasks["total"].to_i

  puts cli_title(color_enabled, dashboard_text("project_status", project: cli_project_name(snapshot)))
  puts "#{dashboard_text("overall_status")}  #{cli_status_value(color_enabled, health_summary["overall"])}   #{dashboard_text("blockers_warnings", blockers: health["blockers"].to_i, warnings: health["warnings"].to_i)}"
  puts "#{dashboard_text("progress")}     #{progress_bar(done_tasks, total_tasks, 30, color_enabled)}  #{dashboard_text("completed_progress", done: done_tasks, total: total_tasks)}"
  puts ""

  puts section(color_enabled, dashboard_text("operations"))
  puts "  #{dashboard_text("task_work")}     #{cli_status_value(color_enabled, readiness["task_work"])}"
  puts "  #{dashboard_text("collaboration")}     #{cli_status_value(color_enabled, readiness["multi_agent"])}"
  puts "  #{dashboard_text("migration")}   #{cli_status_value(color_enabled, readiness["migration"])}"
  puts "  #{dashboard_text("canonical_status")} #{cli_status_value(color_enabled, source_refs["status_ref_state"])}"
  puts "  #{dashboard_text("workflow_policy")} #{html_project_setting_label(project["workflow_policy"])}" unless level == "compact"
  puts ""

  puts section(color_enabled, dashboard_text("current_work"))
  cli_status_count_lines(items, color_enabled).each { |line| puts line }
  puts ""

  checks = Array(health_summary["checks"])
  blockers = checks.select { |check| check["level"] == "blocker" }
  warnings = checks.select { |check| check["level"] == "warn" }
  puts section(color_enabled, dashboard_text("warnings"))
  if blockers.empty? && warnings.empty?
    puts "  #{dashboard_text("none")}"
  else
    (blockers + warnings).first(level == "detail" ? 8 : 4).each { |check| puts "  - #{cli_check_line(color_enabled, check)}" }
    remaining = blockers.length + warnings.length - (level == "detail" ? 8 : 4)
    puts "  #{dashboard_text("more", count: remaining)}" if remaining.positive?
  end
  puts ""

  next_steps = cli_next_steps(snapshot, health_summary, level == "compact" ? 2 : 4)
  unless next_steps.empty?
    puts section(color_enabled, dashboard_text("next_recommendations"))
    next_steps.each { |step| puts "  - #{step}" }
  end
end

def render_user_work_dashboard(snapshot, level, color_enabled)
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  puts cli_title(color_enabled, dashboard_text("project_work", project: cli_project_name(snapshot)))
  total_label = html_dashboard_locale == "en" ? tasks["total"].to_i.to_s : "#{tasks["total"].to_i}개"
  puts "#{dashboard_text("active_tasks")}  #{items.length} / #{total_label}"
  puts ""

  puts section(color_enabled, dashboard_text("status_summary"))
  cli_status_count_lines(items, color_enabled).each { |line| puts line }
  puts ""

  return if level == "compact"

  puts section(color_enabled, dashboard_text("task_list"))
  items.first(level == "detail" ? items.length : 12).each do |task|
    next_action = next_action_label(task)
    puts "  #{cli_task_status_value(color_enabled, task["status"])} #{status_value(color_enabled, clean(task["risk_profile"], "unknown"))} #{task["id"]}  #{shorten(task["title"], 44)}"
    puts "    #{dashboard_text("role")}: #{cli_role_value(color_enabled, clean(task["target_role"]))} | #{dashboard_text("agent")}: #{cli_agent_value(color_enabled, clean(task["target_agent"]))} | #{dashboard_text("next")}: #{cli_next_action_value(color_enabled, next_action)}"
    next unless level == "detail"
    puts "    #{dashboard_text("workflow")}: #{cli_workflow_value(color_enabled, task["workflow"])} | #{dashboard_text("lock")}: #{lock_value(color_enabled, clean(task["locked_by"], "none"))}"
    puts "    #{dashboard_text("risk_profile")}: #{status_value(color_enabled, clean(task["risk_profile"], "unknown"))}"
    puts "    #{dashboard_text("command")}: #{next_role_command(task, snapshot["target"])}"
  end
  remaining = items.length - 12
  puts "  #{dashboard_text("more", count: remaining)}" if level != "detail" && remaining.positive?
end

def render_user_work_tree(snapshot, level, color_enabled)
  tasks = snapshot.fetch("tasks", {})
  items = sorted_work_items(active_work_items(tasks))
  grouped = cli_task_groups(items)
  statuses = grouped.keys.sort_by { |status| [status_order(status), status] }
  puts cli_title(color_enabled, dashboard_text("project_work_tree", project: cli_project_name(snapshot)))
  puts dashboard_text("current_tasks")
  if statuses.empty?
    puts "`-- #{dashboard_text("none")}"
    return
  end
  statuses.each_with_index do |status, status_index|
    status_last = status_index == statuses.length - 1
    status_prefix = status_last ? "`--" : "|--"
    child_prefix = status_last ? "   " : "|  "
    puts "#{status_prefix} #{cli_task_status_value(color_enabled, status)} #{grouped[status].length}개"
    grouped[status].each_with_index do |task, task_index|
      task_last = task_index == grouped[status].length - 1
      task_prefix = task_last ? "`--" : "|--"
      detail_prefix = task_last ? "   " : "|  "
      puts "#{child_prefix}#{task_prefix} #{task["id"]} #{shorten(task["title"], 52)}"
      next if level == "compact"
      puts "#{child_prefix}#{detail_prefix}`-- #{dashboard_text("assigned")}: #{cli_agent_value(color_enabled, clean(task["target_agent"]))} / #{cli_role_value(color_enabled, clean(task["target_role"]))} / #{dashboard_text("risk_profile")}: #{status_value(color_enabled, clean(task["risk_profile"], "unknown"))}"
    end
  end
end

def render_user_risk_dashboard(snapshot, health_summary, level, color_enabled)
  data = risk_dashboard_data(snapshot, health_summary)
  task_metadata_missing = snapshot.dig("tasks", "missing_metadata")
  task_status_ref_missing = snapshot.dig("tasks", "missing_status_ref_sha")
  task_metadata_missing = health_summary.dig("tasks", "missing_metadata") if task_metadata_missing.nil?
  task_status_ref_missing = health_summary.dig("tasks", "missing_status_ref_sha") if task_status_ref_missing.nil?
  puts cli_title(color_enabled, dashboard_text("project_risks", project: cli_project_name(snapshot)))
  puts "#{dashboard_text("overall_status")}  #{cli_status_value(color_enabled, data["overall"])}   #{dashboard_text("blockers_warnings", blockers: data["blockers"].length, warnings: data["warnings"].length)}"
  puts ""

  puts section(color_enabled, dashboard_text("blockers"))
  data["blockers"].empty? ? puts("  #{dashboard_text("none")}") : data["blockers"].each { |check| puts "  - #{cli_check_line(color_enabled, check)}" }
  puts ""

  puts section(color_enabled, dashboard_text("warnings"))
  if data["warnings"].empty?
    puts "  #{dashboard_text("none")}"
  else
    data["warnings"].first(level == "detail" ? data["warnings"].length : 6).each { |check| puts "  - #{cli_check_line(color_enabled, check)}" }
  end
  puts ""

  puts section(color_enabled, dashboard_text("risk_signals"))
  suffix = html_dashboard_locale == "en" ? "" : "개"
  puts "  #{dashboard_text("canonical_status")}: #{cli_status_value(color_enabled, data["status_ref_state"])}"
  puts "  #{dashboard_text("unresolved_decisions")}: #{data["unresolved_decisions"]}#{suffix}"
  puts "  #{dashboard_text("task_metadata_missing")}: #{task_metadata_missing.to_i}#{suffix}"
  puts "  #{dashboard_text("task_status_ref_missing")}: #{task_status_ref_missing.to_i}#{suffix}"
  puts "  #{dashboard_text("agent_drift")}: #{data["agent_drift"].length}#{suffix}"
end

def render_user_agents_dashboard(snapshot, level, color_enabled)
  data = agent_dashboard_data(snapshot)
  puts cli_title(color_enabled, dashboard_text("project_agents", project: cli_project_name(snapshot)))
  puts dashboard_text("agent_counts", enabled: data["enabled"], deferred: data["deferred"], total: data["total"])
  puts ""

  puts section(color_enabled, dashboard_text("agents"))
  data["items"].each do |agent|
    roles = Array(agent["declared_roles"]).map { |role| html_role_label(role) }.join(", ")
    roles = dashboard_text("role_unassigned") if roles.empty?
    task_count = Array(agent["assigned_active_tasks"]).length
    puts "  #{cli_agent_value(color_enabled, agent["name"] || agent["id"])}  #{cli_status_value(color_enabled, agent["status"])}  #{cli_team_label(agent["team"])}  #{dashboard_text("assigned_tasks", count: task_count)}"
    puts "    #{dashboard_text("roles")}: #{roles}" unless level == "compact"
  end
  puts ""

  puts section(color_enabled, dashboard_text("tasks_by_role"))
  data["role_task_counts"].empty? ? puts("  #{dashboard_text("none")}") : data["role_task_counts"].each { |role, count_value| puts "  #{cli_role_value(color_enabled, role)} #{count_value}#{html_dashboard_locale == "en" ? "" : "개"}" }
end

def render_user_release_dashboard(snapshot, health_summary, level, color_enabled, github_status = nil)
  data = release_dashboard_data(snapshot, health_summary, github_status)
  puts cli_title(color_enabled, dashboard_text("project_release", project: cli_project_name(snapshot)))
  puts "#{dashboard_text("release_status")}  #{cli_status_value(color_enabled, data["gate_status"])}"
  puts ""

  puts section(color_enabled, dashboard_text("readiness"))
  data["readiness"].each do |key, state|
    label = {
      "bootstrap" => dashboard_text("bootstrap"),
      "task_work" => dashboard_text("task_work"),
      "multi_agent" => dashboard_text("collaboration"),
      "migration" => dashboard_text("migration")
    }.fetch(key, html_humanize_identifier(key))
    puts "  #{label}: #{cli_status_value(color_enabled, state)}"
  end
  puts "  #{dashboard_text("canonical_status")}: #{cli_status_value(color_enabled, data.dig("canonical_status", "state"))}"
  puts ""

  puts section(color_enabled, dashboard_text("release_check"))
  blockers = Array(data["blockers"]) + Array(data["blocked_actions"])
  if blockers.empty?
    puts "  #{dashboard_text("no_blocker_items")}"
  else
    Array(data["blockers"]).each { |check| puts "  - #{cli_check_line(color_enabled, check)}" }
    Array(data["blocked_actions"]).each { |action| puts "  - #{colorize(color_enabled, cli_action_label(action["action"]), "31")}: #{cli_action_reason(action["reason"])}" }
  end
  puts "  #{dashboard_text("release_check_command")}: #{data["release_check_command"]}" unless level == "compact"

  render_user_github_release(data["github"], color_enabled) if data["github"]
end

def render_user_github_release(github, color_enabled)
  puts ""
  puts section(color_enabled, dashboard_text("github_status"))
  unless %w[available partial].include?(github["status"])
    puts "  #{dashboard_text("github_connection_status")}: #{cli_status_value(color_enabled, github["status"])}"
    puts "  #{dashboard_text("unavailable_reason")}: #{github_reason_label(github)}"
    return
  end

  puts "  #{dashboard_text("repository")}: #{github.dig("repository", "name_with_owner")}"
  puts "  #{dashboard_text("branch")}: #{github["branch"] || html_status_label("unknown")}"
  pull_request = github["pull_request"] || {}
  if pull_request["status"] == "available"
    puts "  Pull Request: ##{pull_request["number"]} #{pull_request["title"]}"
    puts "  #{dashboard_text("state")}: #{cli_status_value(color_enabled, pull_request["mergeable"])}"
  else
    puts "  Pull Request: #{cli_status_value(color_enabled, pull_request["status"] || "unavailable")}"
  end
  checks = github["required_checks"] || {}
  check_counts = html_dashboard_locale == "en" ? "passed #{checks["passing"].to_i} / failed #{checks["failing"].to_i} / pending #{checks["pending"].to_i} / skipped #{checks["skipping"].to_i}" : "통과 #{checks["passing"].to_i} / 실패 #{checks["failing"].to_i} / 대기 #{checks["pending"].to_i} / 건너뜀 #{checks["skipping"].to_i}"
  puts "  #{dashboard_text("required_checks")}: #{cli_status_value(color_enabled, checks["status"])} (#{check_counts})"
  latest_run = github["latest_run"] || {}
  run_state = latest_run["conclusion"].to_s.empty? ? latest_run["status"] : latest_run["conclusion"]
  puts "  #{dashboard_text("latest_ci")}: #{cli_status_value(color_enabled, run_state || "unavailable")}#{latest_run["workflow"] ? " - #{latest_run["workflow"]}" : ""}"
  release = github["release"] || {}
  puts "  #{dashboard_text("latest_release")}: #{release["tag"] || html_status_label(release["status"])}"
  puts "  #{dashboard_text("local_version")}: #{release["local_version"] || dashboard_text("none")} (#{html_status_label(release["version_state"] || "unknown")})"
end

def github_reason_label(github)
  labels = html_dashboard_locale == "en" ? {
    "gh_missing" => "GitHub CLI (gh) is not installed.",
    "auth_required" => "GitHub CLI authentication is required.",
    "repository_unavailable" => "The GitHub repository could not be determined.",
    "invalid_repository" => "The repository name must use owner/name format.",
    "invalid_response" => "The GitHub response could not be read.",
    "collector_error" => "GitHub status could not be loaded."
  } : {
    "gh_missing" => "GitHub CLI(gh)가 설치되어 있지 않습니다.",
    "auth_required" => "GitHub CLI 인증이 필요합니다.",
    "repository_unavailable" => "GitHub 저장소를 확인할 수 없습니다.",
    "invalid_repository" => "저장소 이름은 owner/name 형식이어야 합니다.",
    "invalid_response" => "GitHub 응답을 읽을 수 없습니다.",
    "collector_error" => "GitHub 상태를 불러오지 못했습니다."
  }
  labels[github["reason_code"]] || github["reason"] || (html_dashboard_locale == "en" ? "GitHub status is unavailable." : "GitHub 상태를 확인할 수 없습니다.")
end

def render_user_cli_dashboard(snapshot, health_summary, view, level, format, color_enabled, github_status = nil)
  case view
  when "work"
    format == "tree" ? render_user_work_tree(snapshot, level, color_enabled) : render_user_work_dashboard(snapshot, level, color_enabled)
  when "risk"
    render_user_risk_dashboard(snapshot, health_summary, level, color_enabled)
  when "agents"
    render_user_agents_dashboard(snapshot, level, color_enabled)
  when "release"
    render_user_release_dashboard(snapshot, health_summary, level, color_enabled, github_status)
  else
    render_user_status_dashboard(snapshot, health_summary, level, color_enabled)
  end
end

def html_github_release_panel(release)
  github = release["github"]
  return nil unless github

  status = github["status"] || "unavailable"
  if !%w[available partial].include?(status)
    reason = github_reason_label(github)
    return %Q(<section class="panel"><div class="panel-head"><h2>#{html_escape(dashboard_text("github_release_status"))}</h2>#{html_badge(status)}</div><p>#{html_escape(reason)}</p></section>)
  end

  pull_request = github["pull_request"] || {}
  pr_value = if pull_request["status"] == "available"
               "##{pull_request["number"]} #{pull_request["title"]} · #{html_status_label(pull_request["mergeable"])}"
             else
               html_status_label(pull_request["status"] || "unavailable")
             end
  checks = github["required_checks"] || {}
  check_counts = html_dashboard_locale == "en" ? "passed #{checks["passing"].to_i} / failed #{checks["failing"].to_i} / pending #{checks["pending"].to_i} / skipped #{checks["skipping"].to_i}" : "통과 #{checks["passing"].to_i} / 실패 #{checks["failing"].to_i} / 대기 #{checks["pending"].to_i} / 건너뜀 #{checks["skipping"].to_i}"
  checks_value = "#{html_status_label(checks["status"])} · #{check_counts}"
  latest_run = github["latest_run"] || {}
  run_state = latest_run["conclusion"].to_s.empty? ? latest_run["status"] : latest_run["conclusion"]
  run_value = [latest_run["workflow"], html_status_label(run_state || "unavailable")].compact.join(" · ")
  github_release = github["release"] || {}
  local_prefix = html_dashboard_locale == "en" ? "local" : "로컬"
  version_missing = html_dashboard_locale == "en" ? "VERSION missing" : "VERSION 없음"
  release_value = "#{github_release["tag"] || html_status_label(github_release["status"])} / #{local_prefix} #{github_release["local_version"] || version_missing} · #{html_status_label(github_release["version_state"] || "unknown")}"

  %Q(<section class="panel"><div class="panel-head"><h2>#{html_escape(dashboard_text("github_release_status"))}</h2>#{html_badge(status)}</div><div class="kv"><div>#{html_escape(dashboard_text("repository"))}</div><div>#{html_escape(github.dig("repository", "name_with_owner"))}</div><div>#{html_escape(dashboard_text("branch"))}</div><div>#{html_escape(github["branch"] || html_status_label("unknown"))}</div><div>#{html_escape(dashboard_text("pull_request"))}</div><div>#{html_escape(pr_value)}</div><div>#{html_escape(dashboard_text("required_checks"))}</div><div>#{html_escape(checks_value)}</div><div>#{html_escape(dashboard_text("latest_ci"))}</div><div>#{html_escape(run_value)}</div><div>#{html_escape(dashboard_text("latest_release"))}</div><div>#{html_escape(release_value)}</div></div></section>)
end

def render_html_dashboard(snapshot, health_summary, view, level, selected_map, focus = "", depth = 2, group_by = "area", html_filters = {}, github_status = nil)
  projection = dashboard_projection(snapshot, health_summary, view, level, "html", selected_map, focus, depth, group_by, github_status)
  project = projection["project"]
  status = projection["status"]
  progress = projection["progress"]
  readiness = projection["readiness"]
  git = projection["git"]
  agents = projection["agents"]
  tasks = projection["tasks"]
  risks = projection["risks"]
  release = projection.dig("views", "release") || {}
  github_release_panel = html_github_release_panel(release)
  active_items = Array(tasks["active_items"])
  all_items = Array(tasks["items"])
  next_steps = Array(projection["next"]).map { |step| display_command_or_message(step) }.compact.uniq
  done_ratio = progress["done_ratio"].to_f
  progress_pct = (done_ratio * 100).round

  map_names = ([selected_map] + %w[summary swimlane critical-path dependencies workflow agents blockers]).compact.uniq
  mermaid_sources = map_names.each_with_object({}) do |name, out|
    out[name] = capture_output { render_work_mermaid(snapshot, health_summary, name, focus, depth, group_by) }
  end

  rows = all_items.map do |task|
    %Q(<tr class="task-row" data-task-id="#{html_escape(task["id"])}"><td><strong>#{html_escape(task["id"])}</strong><small>#{html_escape(task["title"])}</small></td><td>#{html_badge(task["status"])}</td><td>#{html_badge(task["risk_profile"], html_humanize_identifier(task["risk_profile"]))}</td><td>#{html_escape(html_workflow_label(task["workflow"]))}</td><td>#{html_escape(html_role_label(task["target_role"]))}</td><td>#{html_escape(html_agent_label(task["target_agent"]))}</td><td>#{html_escape(html_next_action_label(task.dig("next", "action")))}</td></tr>)
  end
  rows << %Q(<tr id="explorer-empty-row" hidden><td colspan="7" class="empty">#{html_escape(dashboard_text("no_matching_tasks"))}</td></tr>)

  agent_tokens = all_items.map { |task| task["target_agent"].to_s }.reject(&:empty?).uniq.sort.each_with_index.to_h { |item, index| [item, "agent-#{index}"] }
  role_tokens = all_items.map { |task| task["target_role"].to_s }.reject(&:empty?).uniq.sort.each_with_index.to_h { |item, index| [item, "role-#{index}"] }
  workflow_tokens = all_items.map { |task| task["workflow"].to_s }.reject(&:empty?).uniq.sort.each_with_index.to_h { |item, index| [item, "workflow-#{index}"] }
  explorer_tasks = all_items.map do |task|
    {
      "id" => task["id"].to_s,
      "title" => task["title"].to_s,
      "status" => task["status"].to_s,
      "status_label" => html_status_label(task["status"]),
      "workflow" => workflow_tokens.fetch(task["workflow"].to_s, ""),
      "workflow_label" => html_workflow_label(task["workflow"]),
      "agent" => agent_tokens.fetch(task["target_agent"].to_s, ""),
      "role" => role_tokens.fetch(task["target_role"].to_s, ""),
      "role_label" => html_role_label(task["target_role"]),
      "class_name" => mermaid_task_class(task)
    }
  end
  observed_statuses = explorer_tasks.map { |task| task["status"] }.reject(&:empty?).uniq.sort_by { |item| [status_order(item), item] }
  requested_statuses = html_filters.fetch("status", "").split(",").map(&:strip).reject(&:empty?)
  unknown_statuses = requested_statuses - observed_statuses
  abort("unknown --filter-status value: #{unknown_statuses.join(",")}") unless unknown_statuses.empty?
  initial_statuses = requested_statuses.empty? ? observed_statuses.reject { |item| %w[done cancelled].include?(item) } : requested_statuses
  initial_depth = [[depth.to_i, 1].max, 4].min
  requested_agent = html_filters.fetch("agent", "")
  requested_role = html_filters.fetch("role", "")
  requested_workflow = html_filters.fetch("workflow", "")
  abort("unknown --filter-agent value: #{requested_agent}") if !requested_agent.empty? && !agent_tokens.key?(requested_agent)
  abort("unknown --filter-role value: #{requested_role}") if !requested_role.empty? && !role_tokens.key?(requested_role)
  abort("unknown --filter-workflow value: #{requested_workflow}") if !requested_workflow.empty? && !workflow_tokens.key?(requested_workflow)
  explorer_data = {
    "tasks" => explorer_tasks,
    "edges" => dashboard_dependency_edges(all_items),
    "class_defs" => mermaid_class_defs,
    "initial" => {
      "statuses" => initial_statuses,
      "agent" => agent_tokens.fetch(requested_agent, ""),
      "role" => role_tokens.fetch(requested_role, ""),
      "workflow" => workflow_tokens.fetch(requested_workflow, ""),
      "focus" => focus.to_s,
      "depth" => initial_depth
    },
    "labels" => {
      "shown_count" => dashboard_text("shown_count", count: "%{count}"),
      "large_graph_warning" => dashboard_text("large_graph_warning", count: "%{count}"),
      "map_render_failed" => dashboard_text("map_render_failed", message: "%{message}"),
      "no_matching_map_tasks" => dashboard_text("no_matching_map_tasks")
    }
  }
  status_toggles = observed_statuses.map do |status_text|
    checked = initial_statuses.include?(status_text) ? " checked" : ""
    %Q(<label class="filter-toggle"><input type="checkbox" name="explorer-status" value="#{html_escape(status_text)}"#{checked}><span>#{html_escape(html_status_label(status_text))}</span></label>)
  end.join
  agent_options = html_option_list(explorer_tasks.map { |task| task["agent"] }, agent_tokens.fetch(requested_agent, "")) do |item|
    agent_tokens.key(item)
  end
  role_options = html_option_list(explorer_tasks.map { |task| task["role"] }, role_tokens.fetch(requested_role, "")) do |item|
    explorer_tasks.find { |task| task["role"] == item }.fetch("role_label")
  end
  workflow_options = html_option_list(explorer_tasks.map { |task| task["workflow"] }, workflow_tokens.fetch(requested_workflow, "")) do |item|
    explorer_tasks.find { |task| task["workflow"] == item }.fetch("workflow_label")
  end
  focus_options = html_option_list(explorer_tasks.map { |task| task["id"] }, focus.to_s) do |item|
    task = explorer_tasks.find { |candidate| candidate["id"] == item }
    "#{item} · #{shorten(task && task["title"], 42)}"
  end
  depth_options = (1..4).map { |item| %Q(<option value="#{item}"#{item == initial_depth ? " selected" : ""}>#{html_escape(dashboard_text("depth_steps", count: item))}</option>) }.join
  explorer_controls = %Q(<section class="panel explorer" id="graph-explorer"><div class="panel-head"><div><h2>#{html_escape(dashboard_text("graph_explorer"))}</h2><p>#{html_escape(dashboard_text("graph_explorer_help"))}</p></div><span id="explorer-result-count">#{html_escape(dashboard_text("shown_count", count: 0))}</span></div><div class="explorer-grid"><label class="field search-field"><span>#{html_escape(dashboard_text("task_search"))}</span><input id="explorer-search" type="search" placeholder="#{html_escape(dashboard_text("task_search_placeholder"))}"></label><label class="field"><span>#{html_escape(dashboard_text("owner"))}</span><select id="explorer-agent"><option value="">#{html_escape(dashboard_text("all_agents"))}</option>#{agent_options}</select></label><label class="field"><span>#{html_escape(dashboard_text("role"))}</span><select id="explorer-role"><option value="">#{html_escape(dashboard_text("all_roles"))}</option>#{role_options}</select></label><label class="field"><span>#{html_escape(dashboard_text("workflow"))}</span><select id="explorer-workflow"><option value="">#{html_escape(dashboard_text("all_workflows"))}</option>#{workflow_options}</select></label><label class="field focus-field"><span>#{html_escape(dashboard_text("focus_task"))}</span><select id="explorer-focus"><option value="">#{html_escape(dashboard_text("all_flow"))}</option>#{focus_options}</select></label><label class="field"><span>#{html_escape(dashboard_text("connection_depth"))}</span><select id="explorer-depth">#{depth_options}</select></label></div><div class="status-filters"><strong>#{html_escape(dashboard_text("show_status"))}</strong><div>#{status_toggles}</div><button type="button" id="explorer-reset">#{html_escape(dashboard_text("reset"))}</button></div><p class="explorer-warning" id="explorer-warning" hidden></p></section>)

  warning_items = Array(risks["warnings"]).first(8).map do |check|
    %Q(<li><strong>#{html_escape(html_check_label(check["code"]))}</strong><span>#{html_escape(html_check_message(check["message"]))}</span></li>)
  end
  warning_items << %Q(<li><strong>#{html_escape(dashboard_text("none"))}</strong><span>#{html_escape(dashboard_text("no_warning_items"))}</span></li>) if warning_items.empty?

  blocker_items = Array(risks["blockers"]).first(8).map do |check|
    %Q(<li><strong>#{html_escape(html_check_label(check["code"]))}</strong><span>#{html_escape(html_check_message(check["message"]))}</span></li>)
  end
  blocker_items << %Q(<li><strong>#{html_escape(dashboard_text("none"))}</strong><span>#{html_escape(dashboard_text("no_blocker_items"))}</span></li>) if blocker_items.empty?

  agent_cards = Array(agents["items"]).map do |agent|
    roles = Array(agent["declared_roles"]).map { |role| html_role_label(role) }.join(", ")
    caps = Array(agent["capabilities"]).first(5).map { |capability| html_capability_label(capability) }.join(", ")
    %Q(<article class="agent-card #{html_status_class(agent["status"])}"><div><strong>#{html_escape(html_agent_label(agent["name"] || agent["id"]))}</strong>#{html_badge(agent["status"])}</div><p>#{html_escape(html_team_label(agent["team"]))}</p><small>#{html_escape(roles.empty? ? dashboard_text("role_unassigned") : roles)}</small><small>#{html_escape(caps.empty? ? dashboard_text("capability_unassigned") : caps)}</small></article>)
  end
  agent_cards << %Q(<article class="agent-card"><strong>#{html_escape(dashboard_text("no_registered_agents"))}</strong></article>) if agent_cards.empty?

  next_items = next_steps.first(8).map { |step| %Q(<li><code>#{html_escape(step)}</code></li>) }
  next_items << %Q(<li><code>#{html_escape(dashboard_text("none"))}</code></li>) if next_items.empty?

  map_sections = map_names.map do |name|
    source = mermaid_sources[name]
    open_attr = name == selected_map ? " open" : ""
    description = if name == "dependencies" && !focus.to_s.empty?
                    dashboard_text("map_dependencies_focused", focus: focus, depth: depth)
                  elsif name == "swimlane"
                    dashboard_text("map_swimlane", group: html_group_by_label(group_by))
                  else
                    dashboard_text("map_#{name}")
                  end
    dependency_ids = name == "dependencies" ? %Q( id="dependency-map-panel" data-explorer-map="true") : ""
    graph_id = name == "dependencies" ? %Q( id="dependency-graph") : ""
    source_id = name == "dependencies" ? %Q( id="dependency-source") : ""
    %Q(<details class="panel map-panel" data-map="#{html_escape(name)}"#{open_attr}#{dependency_ids}><summary class="map-summary"><span><strong>#{html_escape(html_map_title(name))}</strong><em>#{html_escape(description)}</em></span><span class="badge neutral">#{html_escape(html_map_badge_label(name))}</span></summary><div class="map-toolbar"><button type="button" data-zoom="out">-</button><button type="button" data-zoom="reset">100%</button><button type="button" data-zoom="in">+</button><span>#{html_escape(dashboard_text("zoom_help"))}</span></div><div class="map-viewport"><div class="mermaid"#{graph_id} data-zoom-level="1">#{html_escape(source)}</div></div><details class="source-panel"><summary>#{html_escape(dashboard_text("mermaid_source"))}</summary><pre#{source_id}>#{html_escape(source)}</pre></details></details>)
  end.join("\n")

  explorer_script = %q@
document.addEventListener("DOMContentLoaded", () => {
  const dataNode = document.getElementById("dashboard-explorer-data");
  if (!dataNode) return;
  const data = JSON.parse(dataNode.textContent);
  const byId = new Map(data.tasks.map(task => [task.id, task]));
  const controls = {
    search: document.getElementById("explorer-search"),
    agent: document.getElementById("explorer-agent"),
    role: document.getElementById("explorer-role"),
    workflow: document.getElementById("explorer-workflow"),
    focus: document.getElementById("explorer-focus"),
    depth: document.getElementById("explorer-depth")
  };
  const graph = document.getElementById("dependency-graph");
  const sourcePanel = document.getElementById("dependency-source");
  const dependencyPanel = document.getElementById("dependency-map-panel");
  const resultCount = document.getElementById("explorer-result-count");
  const warning = document.getElementById("explorer-warning");
  const emptyRow = document.getElementById("explorer-empty-row");
  let renderVersion = 0;
  let renderQueue = Promise.resolve();

  const safeId = value => {
    const text = String(value || "unknown").replace(/[^A-Za-z0-9_]/g, "_").replace(/_+/g, "_").replace(/^_+|_+$/g, "");
    return text || "unknown";
  };
  const escapeLabel = value => JSON.stringify(String(value || "")).slice(1, -1);
  const shortenText = (value, limit) => {
    const text = String(value || "untitled");
    return text.length <= limit ? text : `${text.slice(0, limit - 3)}...`;
  };
  const statusInputs = () => Array.from(document.querySelectorAll("input[name=explorer-status]"));
  const selectedStatuses = () => new Set(statusInputs().filter(input => input.checked).map(input => input.value));

  const neighborhood = (focus, depth) => {
    if (!focus || !byId.has(focus)) return new Set(data.tasks.map(task => task.id));
    const incoming = new Map();
    const outgoing = new Map();
    data.edges.forEach(([from, to]) => {
      if (!outgoing.has(from)) outgoing.set(from, []);
      if (!incoming.has(to)) incoming.set(to, []);
      outgoing.get(from).push(to);
      incoming.get(to).push(from);
    });
    const selected = new Set([focus]);
    let frontier = [focus];
    for (let level = 0; level < depth; level += 1) {
      const next = [];
      frontier.forEach(id => {
        [...(incoming.get(id) || []), ...(outgoing.get(id) || [])].forEach(neighbor => {
          if (selected.has(neighbor)) return;
          selected.add(neighbor);
          next.push(neighbor);
        });
      });
      frontier = next;
      if (!frontier.length) break;
    }
    return selected;
  };

  const dependencySource = tasks => {
    if (!tasks.length) return `flowchart LR\n  T_none["${escapeLabel(data.labels.no_matching_map_tasks)}"]\n  class T_none unknown\n\n${data.class_defs.join("\\n")}`;
    const visible = new Set(tasks.map(task => task.id));
    const lines = ["flowchart LR"];
    tasks.forEach(task => {
      const label = [task.id, shortenText(task.title, 36), task.status_label].map(escapeLabel).join("\\n");
      lines.push(`  T_${safeId(task.id)}["${label}"]`);
    });
    data.edges.forEach(([from, to]) => {
      if (visible.has(from) && visible.has(to)) lines.push(`  T_${safeId(from)} --> T_${safeId(to)}`);
    });
    tasks.forEach(task => lines.push(`  class T_${safeId(task.id)} ${task.class_name}`));
    lines.push("", ...data.class_defs);
    return lines.join("\n");
  };

  const renderDependency = source => {
    if (!graph) return;
    const version = ++renderVersion;
    if (sourcePanel) sourcePanel.textContent = source;
    renderQueue = renderQueue.catch(() => {}).then(async () => {
      if (version !== renderVersion) return;
      if (!window.aiopsMermaid) return;
      try {
        if (window.aiopsMermaidReady) await window.aiopsMermaidReady;
        if (version !== renderVersion) return;
        graph.removeAttribute("data-processed");
        graph.textContent = source;
        graph.dataset.zoomLevel = "1";
        graph.style.transform = "scale(1)";
        graph.style.marginRight = "0";
        graph.style.marginBottom = "0";
        await window.aiopsMermaid.run({nodes: [graph]});
      } catch (error) {
        if (version === renderVersion) graph.textContent = data.labels.map_render_failed.replace("%{message}", error.message);
      }
    });
  };

  const applyFilters = (openDependency = false) => {
    const query = controls.search.value.trim().toLocaleLowerCase();
    const statuses = selectedStatuses();
    const focus = controls.focus.value;
    const depth = Number(controls.depth.value || 2);
    const nearby = neighborhood(focus, depth);
    const visibleTasks = data.tasks.filter(task => {
      const haystack = `${task.id} ${task.title}`.toLocaleLowerCase();
      const matches = statuses.has(task.status) &&
        (!query || haystack.includes(query)) &&
        (!controls.agent.value || task.agent === controls.agent.value) &&
        (!controls.role.value || task.role === controls.role.value) &&
        (!controls.workflow.value || task.workflow === controls.workflow.value) &&
        nearby.has(task.id);
      return matches;
    }).sort((left, right) => left.id.localeCompare(right.id));
    const visibleIds = new Set(visibleTasks.map(task => task.id));
    let visibleRows = 0;
    document.querySelectorAll(".task-row").forEach(row => {
      row.hidden = !visibleIds.has(row.dataset.taskId);
      if (!row.hidden) visibleRows += 1;
    });
    if (emptyRow) emptyRow.hidden = visibleRows > 0;
    resultCount.textContent = data.labels.shown_count.replace("%{count}", String(visibleTasks.length));
    if (visibleTasks.length > 20) {
      warning.hidden = false;
      warning.textContent = data.labels.large_graph_warning.replace("%{count}", String(visibleTasks.length));
    } else {
      warning.hidden = true;
      warning.textContent = "";
    }
    if (openDependency && dependencyPanel) dependencyPanel.open = true;
    renderDependency(dependencySource(visibleTasks));
  };

  Object.values(controls).forEach(control => control.addEventListener(control === controls.search ? "input" : "change", () => applyFilters(true)));
  statusInputs().forEach(input => input.addEventListener("change", () => applyFilters(true)));
  document.getElementById("explorer-reset").addEventListener("click", () => {
    controls.search.value = "";
    controls.agent.value = data.initial.agent;
    controls.role.value = data.initial.role;
    controls.workflow.value = data.initial.workflow;
    controls.focus.value = data.initial.focus;
    controls.depth.value = String(data.initial.depth);
    const defaults = new Set(data.initial.statuses);
    statusInputs().forEach(input => { input.checked = defaults.has(input.value); });
    applyFilters(false);
  });
  applyFilters(false);
});
@

  [
    "<!doctype html>",
    "<html lang=\"#{html_escape(html_dashboard_locale)}\">",
    "<head>",
    "<meta charset=\"utf-8\">",
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
    "<title>#{html_escape(dashboard_text("dashboard_title"))} - #{html_escape(project["name"])}</title>",
    "<style>",
    ":root{color-scheme:light;--bg:#f8fafc;--panel:#ffffff;--ink:#0f172a;--muted:#64748b;--line:#dbe3ef;--ok:#15803d;--ok-bg:#dcfce7;--warn:#b45309;--warn-bg:#fef3c7;--bad:#b91c1c;--bad-bg:#fee2e2;--active:#1d4ed8;--active-bg:#dbeafe;--neutral:#475569;--neutral-bg:#f1f5f9;--violet:#6d28d9;--cyan:#0e7490}",
    "*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font-family:-apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;line-height:1.45}header{padding:28px 32px 18px;border-bottom:1px solid var(--line);background:linear-gradient(135deg,#ffffff 0%,#eef6ff 100%)}main{max-width:1440px;margin:0 auto;padding:24px 32px 40px}.eyebrow{color:var(--muted);font-size:13px;text-transform:uppercase;letter-spacing:.08em}h1{margin:6px 0 8px;font-size:32px;letter-spacing:0;overflow-wrap:anywhere}h2{margin:0;font-size:18px}p{margin:4px 0;color:var(--muted)}code,pre{font-family:SFMono-Regular,Consolas,monospace}.grid{display:grid;gap:16px}.metrics{grid-template-columns:repeat(auto-fit,minmax(190px,1fr));margin:22px 0}.metric,.panel,.agent-card{background:var(--panel);border:1px solid var(--line);border-radius:8px}.metric{padding:16px;border-left:5px solid var(--neutral)}.metric span{display:block;color:var(--muted);font-size:13px}.metric strong{display:block;margin-top:6px;font-size:24px}.metric.ok{border-left-color:var(--ok)}.metric.warn{border-left-color:var(--warn)}.metric.bad{border-left-color:var(--bad)}.metric.active{border-left-color:var(--active)}.panel{padding:18px;margin:16px 0}.panel-head{display:flex;justify-content:space-between;gap:12px;align-items:center;margin-bottom:14px}.panel-head span{color:var(--muted);font-size:13px}.two{grid-template-columns:minmax(0,1.4fr) minmax(280px,.6fr)}.progress{height:12px;background:#e2e8f0;border-radius:999px;overflow:hidden}.progress div{height:100%;background:linear-gradient(90deg,#16a34a,#0891b2);width:#{progress_pct}%}.badge{display:inline-flex;align-items:center;white-space:nowrap;border-radius:999px;padding:3px 9px;font-size:12px;font-weight:700}.badge.ok{background:var(--ok-bg);color:var(--ok)}.badge.warn{background:var(--warn-bg);color:var(--warn)}.badge.bad{background:var(--bad-bg);color:var(--bad)}.badge.active{background:var(--active-bg);color:var(--active)}.badge.neutral{background:var(--neutral-bg);color:var(--neutral)}table{width:100%;border-collapse:collapse}th,td{text-align:left;padding:10px 8px;border-bottom:1px solid var(--line);vertical-align:top}th{font-size:12px;text-transform:uppercase;color:var(--muted);letter-spacing:.05em}td small{display:block;color:var(--muted);margin-top:2px}.empty{text-align:center;color:var(--muted)}ul.clean{list-style:none;padding:0;margin:0}ul.clean li{display:grid;grid-template-columns:minmax(120px,.4fr) minmax(0,1fr);gap:10px;padding:8px 0;border-bottom:1px solid var(--line)}.agent-grid{grid-template-columns:repeat(auto-fit,minmax(250px,1fr))}.agent-card{padding:14px;border-left:5px solid var(--neutral)}.agent-card.ok{border-left-color:var(--ok)}.agent-card.warn{border-left-color:var(--warn)}.agent-card.bad{border-left-color:var(--bad)}.agent-card.active{border-left-color:var(--active)}.agent-card div{display:flex;justify-content:space-between;gap:10px;align-items:center}.agent-card small{display:block;color:var(--muted);margin-top:6px}.help{border-left:5px solid var(--cyan)}.legend{display:flex;flex-wrap:wrap;gap:8px;margin-top:10px}.map-panel{overflow:hidden}.map-summary{display:flex;justify-content:space-between;gap:16px;align-items:center;cursor:pointer;color:var(--ink);list-style:none}.map-summary::-webkit-details-marker{display:none}.map-summary strong{display:block;font-size:18px}.map-summary em{display:block;margin-top:4px;color:var(--muted);font-style:normal;font-weight:400}.map-toolbar{display:flex;align-items:center;gap:8px;margin:12px 0;color:var(--muted);font-size:13px}.map-toolbar button{border:1px solid var(--line);background:#fff;color:var(--ink);border-radius:6px;padding:6px 10px;font-weight:700;cursor:pointer}.map-toolbar button:hover{border-color:var(--active);color:var(--active)}.map-viewport{background:#fff;border:1px solid var(--line);border-radius:8px;overflow:auto;max-height:680px;min-height:260px}.mermaid{display:inline-block;min-width:900px;padding:16px;transform-origin:top left;transition:transform .12s ease}details.source-panel{margin-top:10px}details{margin-top:10px}summary{cursor:pointer;color:var(--active);font-weight:700}pre{overflow:auto;background:#0f172a;color:#e2e8f0;border-radius:8px;padding:14px;font-size:12px}.kv{display:grid;grid-template-columns:160px minmax(0,1fr);gap:8px}.kv div{padding:6px 0;border-bottom:1px solid var(--line)}.footer{margin-top:24px;color:var(--muted);font-size:13px}@media(max-width:820px){header{padding:22px 18px}main{padding:18px}.two{grid-template-columns:1fr}.kv{grid-template-columns:1fr}th:nth-child(3),td:nth-child(3),th:nth-child(4),td:nth-child(4){display:none}.mermaid{min-width:720px}}",
    "html,body{max-width:100%;overflow-x:hidden}.grid,.panel,.metric,.agent-card{min-width:0}header p,.kv div{overflow-wrap:anywhere}.table-scroll{width:100%;max-width:100%;overflow-x:auto;-webkit-overflow-scrolling:touch}.table-scroll table{min-width:820px;table-layout:fixed}.table-scroll th,.table-scroll td{overflow-wrap:anywhere}.table-scroll th:nth-child(1){width:26%}.table-scroll th:nth-child(2){width:11%}.table-scroll th:nth-child(3){width:12%}.table-scroll th:nth-child(4){width:12%}.table-scroll th:nth-child(5){width:13%}.table-scroll th:nth-child(6){width:12%}.table-scroll th:nth-child(7){width:14%}@media(max-width:820px){h1{font-size:28px}.table-scroll table{min-width:650px}.table-scroll th:nth-child(1){width:34%}.table-scroll th:nth-child(2){width:16%}.table-scroll th:nth-child(3){width:18%}.table-scroll th:nth-child(6){width:14%}.table-scroll th:nth-child(7){width:18%}}",
    ".explorer{border-left:5px solid var(--violet)}.explorer .panel-head>div{min-width:0}.explorer-grid{display:grid;grid-template-columns:minmax(220px,1.5fr) repeat(3,minmax(150px,1fr));gap:12px}.field{display:flex;flex-direction:column;gap:6px;min-width:0}.field span,.status-filters>strong{font-size:12px;color:var(--muted);font-weight:700}.field input,.field select{width:100%;height:40px;border:1px solid var(--line);border-radius:6px;background:#fff;color:var(--ink);padding:0 10px;font:inherit}.field input:focus,.field select:focus{outline:2px solid var(--active-bg);border-color:var(--active)}.focus-field{grid-column:span 2}.status-filters{display:flex;align-items:center;flex-wrap:wrap;gap:10px;margin-top:14px;padding-top:14px;border-top:1px solid var(--line)}.status-filters>div{display:flex;flex-wrap:wrap;gap:8px;flex:1}.filter-toggle{display:inline-flex;align-items:center;gap:5px;font-size:13px}.filter-toggle input{accent-color:var(--active)}#explorer-reset{height:34px;border:1px solid var(--line);border-radius:6px;background:#fff;color:var(--ink);padding:0 12px;font-weight:700;cursor:pointer}#explorer-reset:hover{border-color:var(--active);color:var(--active)}.explorer-warning{margin-top:12px;padding:10px 12px;border-left:4px solid var(--warn);background:var(--warn-bg);color:#78350f}@media(max-width:980px){.explorer-grid{grid-template-columns:repeat(2,minmax(0,1fr))}.search-field,.focus-field{grid-column:span 2}}@media(max-width:620px){.explorer-grid{grid-template-columns:1fr}.search-field,.focus-field{grid-column:span 1}.status-filters{align-items:flex-start;flex-direction:column}}",
    "</style>",
    "</head>",
    "<body>",
    "<header><div class=\"eyebrow\">#{html_escape(dashboard_text("dashboard_title"))}</div><h1>#{html_escape(project["name"])}</h1><p>#{html_escape(dashboard_text("generated_at"))} #{html_escape(projection["generated_at"])} · #{html_escape(projection["target"])}</p></header>",
    "<main>",
    "<section class=\"panel help\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("how_to_read"))}</h2><span>#{html_escape(dashboard_text("summary_guide"))}</span></div><p>#{html_escape(dashboard_text("guide_text"))}</p><div class=\"legend\"><span class=\"badge ok\">#{html_escape(dashboard_text("legend_ok"))}</span><span class=\"badge active\">#{html_escape(dashboard_text("legend_active"))}</span><span class=\"badge warn\">#{html_escape(dashboard_text("legend_warn"))}</span><span class=\"badge bad\">#{html_escape(dashboard_text("legend_bad"))}</span></div></section>",
    "<section class=\"metrics grid\">",
    html_metric_card(dashboard_text("overall_status"), html_status_label(status["overall"]), dashboard_text("blockers_warnings", blockers: status["blockers"], warnings: status["warnings"]), status["overall"]),
    html_metric_card(dashboard_text("progress"), "#{progress_pct}%", dashboard_text("completed_progress", done: progress["done_tasks"], total: progress["total_tasks"]), progress_pct >= 80 ? "ok" : "warning"),
    html_metric_card(dashboard_text("actionable_tasks"), progress["active_tasks"], dashboard_text("actionable_tasks_detail"), progress["active_tasks"].to_i.zero? ? "ok" : "active"),
    html_metric_card(dashboard_text("multi_agent_status"), html_status_label(readiness["multi_agent"]), dashboard_text("collaboration_detail"), readiness["multi_agent"]),
    html_metric_card(dashboard_text("migration"), html_status_label(readiness["migration"]), "core #{project["core_version"]}", readiness["migration"]),
    html_metric_card(dashboard_text("release_gate"), html_status_label(release["gate_status"]), dashboard_text("local_readiness"), release["gate_status"]),
    "</section>",
    "<section class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("progress"))}</h2><span>#{html_escape(dashboard_text("completed_progress", done: progress["done_tasks"], total: progress["total_tasks"]))}</span></div><div class=\"progress\"><div></div></div></section>",
    "<section class=\"grid two\">",
    "<article class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("project_settings"))}</h2><span>#{html_escape(html_project_setting_label(project["operating_mode"]))}</span></div><div class=\"kv\"><div>#{html_escape(dashboard_text("workflow_policy"))}</div><div>#{html_escape(html_project_setting_label(project["workflow_policy"]))}</div><div>#{html_escape(dashboard_text("knowledge_mode"))}</div><div>#{html_escape(html_project_setting_label(project["knowledge_mode"]))}</div><div>#{html_escape(dashboard_text("core_version"))}</div><div>#{html_escape(dashboard_text("current_recorded", current: project["core_version"], recorded: project["recorded_core_version"]))}</div><div>#{html_escape(dashboard_text("branch"))}</div><div>#{html_escape(git["branch"])} @ #{html_escape(git["head"])}</div><div>#{html_escape(dashboard_text("canonical_status"))}</div><div>#{html_badge(git["status_ref_state"])} #{html_escape(git["canonical_status_ref"])}</div></div></article>",
    "<article class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("readiness"))}</h2><span>#{html_escape(dashboard_text("state"))}</span></div><div class=\"kv\"><div>#{html_escape(dashboard_text("initial_setup"))}</div><div>#{html_badge(readiness["bootstrap"])}</div><div>#{html_escape(dashboard_text("task_activity"))}</div><div>#{html_badge(readiness["task_work"])}</div><div>#{html_escape(dashboard_text("multi_agent"))}</div><div>#{html_badge(readiness["multi_agent"])}</div><div>#{html_escape(dashboard_text("migration"))}</div><div>#{html_badge(readiness["migration"])}</div></div></article>",
    "</section>",
    explorer_controls,
    "<section class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("work_status"))}</h2><span>#{html_escape(dashboard_text("actionable_tasks"))} #{active_items.length}</span></div><div class=\"table-scroll\" role=\"region\" aria-label=\"#{html_escape(dashboard_text("work_status"))}\" tabindex=\"0\"><table><thead><tr><th>#{html_escape(dashboard_text("task"))}</th><th>#{html_escape(dashboard_text("status"))}</th><th>#{html_escape(dashboard_text("risk_profile"))}</th><th>#{html_escape(dashboard_text("workflow"))}</th><th>#{html_escape(dashboard_text("role"))}</th><th>#{html_escape(dashboard_text("owner"))}</th><th>#{html_escape(dashboard_text("next_action"))}</th></tr></thead><tbody>#{rows.join}</tbody></table></div></section>",
    map_sections,
    "<section class=\"grid two\">",
    "<article class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("blockers"))}</h2><span>#{Array(risks["blockers"]).length}</span></div><ul class=\"clean\">#{blocker_items.join}</ul></article>",
    "<article class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("warnings"))}</h2><span>#{Array(risks["warnings"]).length}</span></div><ul class=\"clean\">#{warning_items.join}</ul></article>",
    "</section>",
    "<section class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("agent_status"))}</h2><span>#{html_escape(dashboard_text("enabled_deferred", enabled: agents["enabled"], deferred: agents["deferred"]))}</span></div><div class=\"agent-grid grid\">#{agent_cards.join}</div></section>",
    "<section class=\"grid two\">",
    "<article class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("release_readiness"))}</h2><span>#{html_escape(html_status_label(release["gate_status"]))}</span></div><div class=\"kv\"><div>#{html_escape(dashboard_text("canonical_status"))}</div><div>#{html_badge(git["status_ref_state"])}</div><div>#{html_escape(dashboard_text("approvals"))}</div><div>#{html_escape(Array(release["required_approvals"]).map { |item| html_approval_label(item) }.join(", "))}</div><div>#{html_escape(dashboard_text("release_check_command"))}</div><div><code>#{html_escape(release["release_check_command"])}</code></div></div></article>",
    "<article class=\"panel\"><div class=\"panel-head\"><h2>#{html_escape(dashboard_text("next_actions"))}</h2><span>#{html_escape(dashboard_text("command"))}</span></div><ul class=\"clean\">#{next_items.join}</ul></article>",
    "</section>",
    github_release_panel,
    "<p class=\"footer\">#{html_escape(dashboard_text("footer"))}</p>",
    "</main>",
    "<script type=\"application/json\" id=\"dashboard-explorer-data\">#{html_json_payload(explorer_data)}</script>",
    "<script type=\"module\">import mermaid from \"https://cdn.jsdelivr.net/npm/mermaid@10/dist/mermaid.esm.min.mjs\"; window.aiopsMermaid=mermaid; mermaid.initialize({startOnLoad:false,securityLevel:\"strict\",theme:\"base\"}); window.aiopsMermaidRenderGraph=async graph=>{if(!graph||graph.querySelector(\"svg\"))return;await mermaid.run({nodes:[graph]});}; window.aiopsMermaidReady=(async()=>{for(const graph of document.querySelectorAll(\".map-panel[open] .mermaid\"))await window.aiopsMermaidRenderGraph(graph);})(); document.addEventListener(\"toggle\",async event=>{const panel=event.target;if(!panel.matches||!panel.matches(\".map-panel\")||!panel.open)return;await window.aiopsMermaidReady;await window.aiopsMermaidRenderGraph(panel.querySelector(\".mermaid\"));},true); await window.aiopsMermaidReady;</script>",
    "<script>#{explorer_script}</script>",
    "<script>document.addEventListener(\"click\",event=>{const button=event.target.closest(\"[data-zoom]\");if(!button)return;const panel=button.closest(\".map-panel\");const graph=panel&&panel.querySelector(\".mermaid\");if(!graph)return;let zoom=parseFloat(graph.dataset.zoomLevel||\"1\");if(button.dataset.zoom===\"in\")zoom=Math.min(2.5,zoom+0.15);if(button.dataset.zoom===\"out\")zoom=Math.max(0.45,zoom-0.15);if(button.dataset.zoom===\"reset\")zoom=1;graph.dataset.zoomLevel=String(zoom.toFixed(2));graph.style.transform=`scale(${zoom})`;graph.style.marginRight=`${Math.max(0,(zoom-1)*100)}%`;graph.style.marginBottom=`${Math.max(0,(zoom-1)*100)}%`;});</script>",
    "</body>",
    "</html>"
  ].compact.join("\n")
end

project = snapshot.fetch("project", {})
health = health_summary.fetch("summary", {})
health_status = health_summary.fetch("overall", snapshot.fetch("health", {})["overall"])
source_refs = snapshot.fetch("source_refs", {})
tasks = snapshot.fetch("tasks", {})
task_status = tasks.fetch("by_status", {})
readiness_source = health_summary.fetch("readiness", {})
readiness = {
  "Bootstrap" => readiness_source["bootstrap"],
  "Task Work" => readiness_source["task_work"],
  "Multi-agent" => readiness_source["multi_agent"],
  "Migration" => readiness_source["migration"]
}

total_tasks = tasks["total"].to_i
done_tasks = task_status["done"].to_i
active_tasks = tasks["active"].to_i
proposed_tasks = task_status["proposed"].to_i
scoped_tasks = task_status["scoped"].to_i
approved_tasks = task_status["approved"].to_i
warning_checks = Array(health_summary["checks"]).select { |check| check["level"] == "warn" }
blocker_checks = Array(health_summary["checks"]).select { |check| check["level"] == "blocker" }
agents = Array(value(snapshot, "agents", "active"))
enabled_agents = agents.count { |agent| agent["status"] == "enabled" }
deferred_agents = agents.count { |agent| agent["status"] == "deferred" }
active_roles = Array(value(snapshot, "agents", "active_roles")).map(&:to_s).reject(&:empty?)
next_steps = Array(snapshot["next"]).map { |step| display_command_or_message(step) }.compact.uniq

if as_json
  puts JSON.pretty_generate(dashboard_projection(snapshot, health_summary, view, level, format, map, focus, depth, group_by, github_status))
  exit 0
end

if format == "html"
  html = render_html_dashboard(snapshot, health_summary, view, level, map, focus, depth, group_by, html_filters, github_status)
  if output.empty?
    puts html
  else
    File.write(output, html)
    puts "wrote: #{output}"
  end
  exit 0
end

if user_cli
  render_user_cli_dashboard(snapshot, health_summary, view, level, format, color_enabled, github_status)
  exit 0
end

if view == "work"
  if format == "mermaid"
    render_work_mermaid(snapshot, health_summary, map, focus, depth, group_by)
  elsif format == "tree"
    render_work_tree(snapshot, level, color_enabled)
  else
    render_work_terminal(snapshot, level, color_enabled)
  end
  exit 0
end

if view == "risk"
  render_risk_dashboard(snapshot, health_summary, level, color_enabled)
  exit 0
end

if view == "agents"
  render_agents_dashboard(snapshot, level, color_enabled)
  exit 0
end

if view == "release"
  render_release_dashboard(snapshot, health_summary, level, color_enabled, github_status)
  exit 0
end

puts colorize(color_enabled, "AI Ops Dashboard", "1;36")
puts "Project: #{project["name"] || File.basename(snapshot["target"].to_s)}"
puts "Status: #{status_value(color_enabled, status_label(health_status))}    Blockers: #{status_value(color_enabled, health["blockers"].to_i)}    Warnings: #{status_value(color_enabled, health["warnings"].to_i)}"
puts "Target: #{snapshot["target"]}" if level == "detail"
puts ""

puts section(color_enabled, "Progress")
puts "#{progress_bar(done_tasks, total_tasks, 30, color_enabled)}  #{done_tasks} / #{total_tasks} done"
unless level == "compact"
  puts "Active: #{active_tasks}    Proposed: #{proposed_tasks}    Scoped: #{scoped_tasks}    Approved: #{approved_tasks}"
end
puts ""

puts section(color_enabled, "Operations")
readiness.each { |key, state| print_key_value(key, state, color_enabled) }
print_key_value("Canonical Sync", source_refs["status_ref_state"], color_enabled)
if level != "compact"
  print_key_value("Branch", source_refs["local_branch"], color_enabled)
  print_key_value("Head", source_refs["local_head"], color_enabled)
end
puts ""

if level != "compact"
  puts section(color_enabled, "Settings")
  print_key_value("Core", "#{snapshot["core_version"]} (recorded #{project["recorded_core_version"] || "unrecorded"})", color_enabled)
  print_key_value("Operating Mode", project["operating_mode"], color_enabled)
  print_key_value("Workflow Policy", project["workflow_policy"], color_enabled)
  print_key_value("Knowledge Mode", project["knowledge_mode"], color_enabled)
  puts ""

  puts section(color_enabled, "Agents")
  puts "  Enabled: #{enabled_agents}    Deferred: #{deferred_agents}    Total: #{agents.length}"
  print_key_value("Roles", active_roles.empty? ? "none" : active_roles.join(", "), color_enabled)
  puts ""
end

if level == "detail"
  puts section(color_enabled, "Task Status")
  if task_status.empty?
    puts "  none"
  else
    task_status.sort.each { |key, value| print_key_value(key, value, color_enabled) }
  end
  puts ""

  blocked_actions = Array(value(snapshot, "control", "blocked_actions"))
  puts section(color_enabled, "Control")
  print_key_value("Can Start Task", value(snapshot, "control", "can_start_task"), color_enabled)
  print_key_value("Can Transition", value(snapshot, "control", "can_transition"), color_enabled)
  if blocked_actions.empty?
    puts "  Blocked Actions: none"
  else
    blocked_actions.each do |action|
      puts "  - #{action["action"]}: #{action["reason"]}"
    end
  end
  puts ""
end

puts blocker_checks.empty? ? "#{section(color_enabled, "Blockers")}\n  none" : section(color_enabled, "Blockers")
blocker_checks.each { |check| puts "  - #{colorize(color_enabled, check["code"], "31")}: #{check["message"]}" }
puts ""

unless level == "compact"
  puts warning_checks.empty? ? "#{section(color_enabled, "Warnings")}\n  none" : section(color_enabled, "Warnings")
  warning_checks.each { |check| puts "  - #{colorize(color_enabled, check["code"], "33")}: #{check["message"]}" }
  puts ""
end

unless next_steps.empty?
  puts section(color_enabled, "Next")
  next_steps.first(level == "compact" ? 3 : next_steps.length).each { |step| puts "  - #{step}" }
end

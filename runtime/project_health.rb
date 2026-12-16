# frozen_string_literal: false

# Extracted from bin/aiops (aiops project health).
# Arguments are passed positionally by bin/aiops.

require "yaml"
require "json"
require "date"
require "find"
require "open3"
require_relative "project_model"
include ProjectModel

target = ARGV[0]
as_json = ARGV[1] == "yes"

checks = []
add = lambda do |level, code, message|
  checks << { "level" => level, "code" => code, "message" => message }
end

project_dir = File.join(target, ".ai_project")
ai_path = File.join(target, ".ai")
operating_path = File.join(project_dir, "operating_model.md")
registry_path = File.join(project_dir, "agent_registry.md")
core_version_path = File.join(ai_path, "VERSION")
workflow_catalog_path = File.join(ai_path, "runtime", "workflows.json")

core_version = File.file?(core_version_path) ? File.read(core_version_path).strip : "unknown"
operating = front_matter(operating_path)
registry = front_matter(registry_path)
recorded_core_version = value_from(operating, operating_path, "core_version")
project_name = value_from(operating, operating_path, "project") || File.basename(target)
project = {
  "bootstrap_mode" => value_from(operating, operating_path, "bootstrap_mode") || "unknown",
  "workflow_policy" => value_from(operating, operating_path, "workflow_policy") || "unknown",
  "workflow_override" => value_from(operating, operating_path, "workflow_override"),
  "workflow_overrides" => value_from(operating, operating_path, "workflow_overrides"),
  "branch_pr" => value_from(operating, operating_path, "branch_pr") || "pending_decision"
}

if File.exist?(ai_path)
  add.call("ok", "core_connected", ".ai core is connected")
else
  add.call("blocker", "core_missing", ".ai core missing; run aiops seed first")
end

if File.file?(File.join(target, "AGENTS.md")) || File.file?(File.join(target, "CLAUDE.md"))
  add.call("ok", "adapter_present", "at least one Agent adapter exists")
else
  add.call("warn", "adapter_missing", "AGENTS.md or CLAUDE.md adapter is missing")
end

if Dir.exist?(project_dir)
  add.call("ok", "project_config_present", ".ai_project exists")
else
  add.call("blocker", "project_config_missing", ".ai_project missing; run bootstrap first")
end

required_files = %w[
  operating_model.md
  agent_registry.md
  current_context.md
  source_of_truth.md
  task_board.md
  ops_decisions.md
  ops_issues.md
]
required_files.each do |name|
  path = File.join(project_dir, name)
  if File.file?(path)
    add.call("ok", "required_file_present", ".ai_project/#{name} exists")
  else
    add.call("blocker", "required_file_missing", ".ai_project/#{name} missing")
  end
end

%w[branch_pr_strategy.md workflow_overrides.md ops_migration_plan.md].each do |name|
  path = File.join(project_dir, name)
  if conditional_project_file_required?(name, project)
    if File.file?(path)
      add.call("ok", "required_file_present", ".ai_project/#{name} exists")
    else
      add.call("blocker", "required_file_missing", ".ai_project/#{name} missing; #{conditional_project_file_reason(name, project)}")
    end
  elsif File.exist?(path)
    add.call("ok", "optional_file_present", ".ai_project/#{name} exists")
  else
    add.call("ok", "conditional_file_not_required", ".ai_project/#{name} not required; #{conditional_project_file_reason(name, project)}")
  end
end

%w[tasks tasks/active tasks/backlog tasks/archive].each do |name|
  path = File.join(project_dir, name)
  if Dir.exist?(path)
    add.call("ok", "required_dir_present", ".ai_project/#{name} exists")
  else
    add.call("blocker", "required_dir_missing", ".ai_project/#{name} missing")
  end
end

if operating["schema"] == "aiops.operating_model.v1"
  add.call("ok", "operating_model_schema", "operating_model schema is aiops.operating_model.v1")
elsif File.file?(operating_path)
  add.call("warn", "operating_model_schema_missing", "operating_model schema missing or legacy")
end

if registry["schema"] == "aiops.agent_registry.v1"
  add.call("ok", "agent_registry_schema", "agent_registry schema is aiops.agent_registry.v1")
elsif File.file?(registry_path)
  add.call("warn", "agent_registry_schema_missing", "agent_registry schema missing or legacy")
end

if File.file?(workflow_catalog_path)
  begin
    catalog = JSON.parse(File.read(workflow_catalog_path))
    if catalog["schema"] == "aiops.workflow_catalog.v1" && catalog["workflows"].is_a?(Hash)
      add.call("ok", "workflow_catalog_valid", "workflow catalog is readable")
    else
      add.call("blocker", "workflow_catalog_invalid", "workflow catalog schema is invalid")
    end
  rescue JSON::ParserError
    add.call("blocker", "workflow_catalog_unreadable", "workflow catalog JSON cannot be parsed")
  end
else
  add.call("blocker", "workflow_catalog_missing", ".ai/runtime/workflows.json missing")
end

if recorded_core_version && core_version != "unknown" && recorded_core_version == core_version
  add.call("ok", "core_version_current", ".ai_project core_version matches current core")
elsif Dir.exist?(project_dir) && core_version != "unknown"
  add.call("warn", "migration_needed", ".ai_project core_version differs or is missing")
end

status_ref = value_from(operating, operating_path, "canonical_status_ref")
git_inside = git(target, "rev-parse", "--is-inside-work-tree") == "true"
if git_inside && git_tracked?(target, ".ai_project/.runtime/status_ref")
  add.call("warn", "runtime_status_ref_tracked", ".ai_project/.runtime/status_ref is tracked; remove it from Git and keep .ai_project/.runtime/ ignored")
end
git_branch = git_inside ? git(target, "rev-parse", "--abbrev-ref", "HEAD") : nil
git_head = git_inside ? git(target, "rev-parse", "--short", "HEAD") : nil
status_ref_sha = git_inside && status_ref ? git(target, "rev-parse", "--verify", "#{status_ref}^{commit}") : nil
runtime_ref = runtime_status_ref(File.join(project_dir, ".runtime", "status_ref"))
runtime_sha = runtime_ref["status_ref_sha"]
status_ref_state =
  if !status_ref
    "unresolved"
  elsif !status_ref_sha
    "ref_not_found_locally"
  elsif runtime_sha.nil? || runtime_sha.empty?
    "not_recorded"
  elsif runtime_sha == status_ref_sha
    "recorded_current"
  else
    "recorded_stale"
  end

tasks = files_under(File.join(project_dir, "tasks")).map do |path|
  data = front_matter(path)
  {
    "id" => data["id"] || File.basename(path, ".md"),
    "path" => path.sub(%r{\A#{Regexp.escape(target)}/?}, ""),
    "status" => data["status"] || legacy_field(path, "status"),
    "workflow" => data["workflow"] || legacy_field(path, "workflow"),
    "target_role" => data["target_role"] || legacy_field(path, "target_role"),
    "target_agent_id" => data["target_agent_id"] || legacy_field(path, "target_agent_id"),
    "target_agent" => data["target_agent"] || legacy_field(path, "target_agent"),
    "status_ref_sha" => data["status_ref_sha"] || legacy_field(path, "status_ref_sha")
  }
end

task_counts_by_status = Hash.new(0)
tasks.each { |task| task_counts_by_status[task["status"] || "unknown"] += 1 }
active_tasks = tasks.select { |task| !%w[done cancelled].include?(task["status"].to_s) }
# Finished Tasks clear target_role on purpose; only open Tasks need one.
missing_task_metadata = tasks.select { |task| task["status"].to_s.empty? || task["workflow"].to_s.empty? || (task["target_role"].to_s.empty? && !%w[done cancelled archived].include?(task["status"].to_s)) }
# Tasks record status_ref_sha only when a canonical status ref is set.
tasks_missing_status_ref = status_ref ? active_tasks.select { |task| task["status_ref_sha"].to_s.empty? } : []

if tasks.empty?
  add.call("ok", "task_board_empty", "no tasks registered yet")
elsif missing_task_metadata.empty?
  add.call("ok", "task_metadata_present", "all tasks have status, workflow, and target_role")
else
  add.call("warn", "task_metadata_incomplete", "#{missing_task_metadata.length} task(s) missing status, workflow, or target_role")
end

if status_ref
  case status_ref_state
  when "recorded_current"
    add.call("ok", "canonical_status_current", "recorded canonical status SHA is current")
  when "ref_not_found_locally"
    add.call("blocker", "canonical_status_ref_unavailable", "canonical_status_ref cannot be resolved locally")
  when "not_recorded"
    add.call("warn", "canonical_status_not_recorded", "canonical status SHA is not recorded; run aiops sync-status")
  when "recorded_stale"
    add.call("warn", "canonical_status_stale", "recorded canonical status SHA is stale; run aiops sync-status")
  end

  if tasks_missing_status_ref.empty?
    add.call("ok", "task_status_ref_present", "active tasks include status_ref_sha or no active tasks need it")
  elsif active_tasks.any?
    add.call("warn", "task_status_ref_missing", "#{tasks_missing_status_ref.length} active task(s) missing status_ref_sha")
  end
elsif Dir.exist?(project_dir) && !git_inside
  # policies/shared_status_policy.md §3: an operations root that is not a
  # Git repository leaves canonical_status_ref empty, and every session
  # reads the one .ai_project directly.
  add.call("ok", "canonical_status_ref_not_needed", "operations root is not a Git repository; the local .ai_project is the shared status")
elsif Dir.exist?(project_dir)
  add.call("warn", "canonical_status_ref_unresolved", "canonical_status_ref unresolved; recommended for multi-worktree projects")
end

# Undecided operating settings are front matter values left as
# pending_decision (or unresolved). Words in reports, records, and
# check code are not decisions, so they are not counted. An older operating
# model without front matter keeps its settings in a table or as key: value
# lines, so those are read only when there is no front matter.
undecided = %w[pending_decision unresolved]
unresolved_fields = operating.select { |_key, value| undecided.include?(value.to_s.strip) }.keys
if operating.empty? && File.file?(operating_path)
  File.foreach(operating_path) do |line|
    if line.include?("|")
      cells = line.split("|").map { |cell| cell.strip.gsub(/\A`|`\z/, "") }
      unresolved_fields << cells[1] if cells.length >= 4 && !cells[1].empty? && undecided.include?(cells[2])
    elsif line =~ /\A\s*([A-Za-z_][A-Za-z0-9_]*):\s*`?(pending_decision|unresolved)`?\s*\z/
      unresolved_fields << Regexp.last_match(1)
    end
  end
  unresolved_fields.uniq!
end
unresolved_count = unresolved_fields.length
if unresolved_count.positive?
  add.call("warn", "unresolved_decisions_present", "#{unresolved_count} operating model setting(s) still undecided: #{unresolved_fields.join(", ")}")
else
  add.call("ok", "unresolved_decisions_absent", "no unresolved decision markers found")
end

blocker_count = checks.count { |check| check["level"] == "blocker" }
warning_count = checks.count { |check| check["level"] == "warn" }
overall =
  if blocker_count.positive?
    "blocked"
  elsif warning_count.positive?
    "warning"
  else
    "ok"
  end

bootstrap =
  if checks.any? { |check| check["code"] == "project_config_missing" || check["code"] == "core_missing" }
    "missing"
  elsif checks.any? { |check| check["level"] == "blocker" }
    "partial"
  else
    "complete"
  end

task_work =
  if blocker_count.positive?
    "blocked"
  elsif warning_count.positive?
    "allowed_with_warnings"
  else
    "allowed"
  end

multi_agent =
  if !status_ref && !git_inside
    "ready"
  elsif !status_ref
    "needs_canonical_status_ref"
  elsif status_ref_state == "recorded_current"
    "ready"
  elsif status_ref_state == "ref_not_found_locally"
    "blocked"
  else
    "sync_required"
  end

migration =
  if checks.any? { |check| check["code"] == "project_config_missing" }
    "not_configured"
  elsif checks.any? { |check| check["code"] == "migration_needed" }
    "migration_needed"
  elsif checks.any? { |check| check["code"].end_with?("_schema_missing") }
    "review_needed"
  else
    "not_required"
  end

next_steps = []
next_steps << "run aiops seed --adapter both" if checks.any? { |check| check["code"] == "core_missing" }
next_steps << "run AI Ops bootstrap before task work" if checks.any? { |check| check["code"] == "project_config_missing" }
next_steps << "run aiops migrate --plan" if migration == "migration_needed"
next_steps << "set canonical_status_ref for multi-worktree projects" if status_ref.nil? && git_inside && Dir.exist?(project_dir)
next_steps << "run aiops sync-status --target #{target}" if %w[not_recorded recorded_stale].include?(status_ref_state)
next_steps << "run aiops validate project --target #{target} --strict" if checks.any? { |check| check["level"] != "ok" }
next_steps.uniq!

health = normalize({
  "schema" => "aiops.project_health.v1",
  "target" => target,
  "overall" => overall,
  "summary" => {
    "ok" => checks.count { |check| check["level"] == "ok" },
    "warnings" => warning_count,
    "blockers" => blocker_count,
    "tasks" => tasks.length,
    "active_tasks" => active_tasks.length,
    "unresolved_decisions" => unresolved_count
  },
  "project" => {
    "name" => project_name,
    "core_version" => core_version,
    "recorded_core_version" => recorded_core_version,
    "operating_mode" => value_from(operating, operating_path, "operating_mode") || "unknown",
    "workflow_policy" => value_from(operating, operating_path, "workflow_policy") || "unknown",
    "knowledge_mode" => value_from(operating, operating_path, "knowledge_mode") || "unknown"
  },
  "git" => {
    "inside_worktree" => git_inside,
    "branch" => git_branch,
    "head" => git_head,
    "canonical_status_ref" => status_ref,
    "canonical_status_sha" => status_ref_sha,
    "recorded_status_sha" => runtime_sha,
    "status_ref_state" => status_ref_state
  },
  "tasks" => {
    "total" => tasks.length,
    "active" => active_tasks.length,
    "by_status" => task_counts_by_status.sort.to_h,
    "missing_metadata" => missing_task_metadata.length,
    "missing_status_ref_sha" => tasks_missing_status_ref.length
  },
  "readiness" => {
    "bootstrap" => bootstrap,
    "task_work" => task_work,
    "multi_agent" => multi_agent,
    "migration" => migration
  },
  "checks" => checks,
  "next" => next_steps
})

if as_json
  puts JSON.pretty_generate(health)
  exit 0
end

puts "AI Ops project health"
puts "target: #{health["target"]}"
puts "overall: #{health["overall"]}"
puts ""
puts "project:"
puts "  name: #{health["project"]["name"]}"
puts "  core_version: #{health["project"]["core_version"]}"
puts "  recorded_core_version: #{health["project"]["recorded_core_version"] || "unrecorded"}"
puts "  operating_mode: #{health["project"]["operating_mode"]}"
puts "  workflow_policy: #{health["project"]["workflow_policy"]}"
puts ""
puts "git:"
puts "  branch: #{health["git"]["branch"] || "unknown"}"
puts "  head: #{health["git"]["head"] || "unknown"}"
puts "  canonical_status_ref: #{health["git"]["canonical_status_ref"] || "unresolved"}"
puts "  status_ref_state: #{health["git"]["status_ref_state"]}"
puts ""
puts "readiness:"
health["readiness"].each { |key, value| puts "  #{key}: #{value}" }
puts ""
puts "tasks:"
puts "  total: #{health["tasks"]["total"]}"
puts "  active: #{health["tasks"]["active"]}"
puts "  by_status: #{health["tasks"]["by_status"].map { |key, value| "#{key}=#{value}" }.join(", ")}"
puts "  missing_metadata: #{health["tasks"]["missing_metadata"]}"
puts "  missing_status_ref_sha: #{health["tasks"]["missing_status_ref_sha"]}"
puts ""
puts "checks:"
health["checks"].each { |check| puts "  #{check["level"]}: #{check["message"]}" }
unless health["next"].empty?
  puts ""
  puts "next:"
  health["next"].each { |step| puts "  - #{step}" }
end

# frozen_string_literal: false

# Extracted from bin/aiops (aiops project snapshot).
# Arguments are passed positionally by bin/aiops.

require "yaml"
require "json"
require "date"
require "time"
require "find"
require "open3"
require "shellwords"

target = ARGV[0]
core = ARGV[1]
core_dir = core
require File.join(core_dir, "runtime", "task_risk_profile")
require File.join(core_dir, "runtime", "agent_identity")
require_relative "project_model"
include ProjectModel

def invalid_scalar?(value)
  !(value.nil? || value.is_a?(String) || value.is_a?(Integer) || value.is_a?(Float) || value == true || value == false)
end

project_dir = File.join(target, ".ai_project")
ai_path = File.join(target, ".ai")
operating_path = File.join(project_dir, "operating_model.md")
registry_path = File.join(project_dir, "agent_registry.md")
workflow_catalog_path = File.join(ai_path, "runtime", "workflows.json")
policy_rules_path = File.join(ai_path, "runtime", "policy_rules.json")
policy_rules_path = File.join(core, "runtime", "policy_rules.json") unless File.file?(policy_rules_path)
operating = front_matter(operating_path)
registry = front_matter(registry_path)
agent_identity = AgentIdentity::Registry.new(registry["agents"])

core_version = File.file?(File.join(ai_path, "VERSION")) ? File.read(File.join(ai_path, "VERSION")).strip : "unknown"
core = {
  "present" => File.exist?(ai_path),
  "source" => core_source(ai_path),
  "version" => core_version,
  "adapters" => {
    "codex" => File.file?(File.join(target, "AGENTS.md")),
    "claude" => File.file?(File.join(target, "CLAUDE.md"))
  }
}

status_ref = value_from(operating, operating_path, "canonical_status_ref")
git_inside = git(target, "rev-parse", "--is-inside-work-tree") == "true"
runtime_status_tracked = git_inside && git_tracked?(target, ".ai_project/.runtime/status_ref")
local_branch = git_inside ? git(target, "rev-parse", "--abbrev-ref", "HEAD") : nil
local_head = git_inside ? git(target, "rev-parse", "--short", "HEAD") : nil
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

risk_catalog_path = File.file?(File.join(target, ".ai", "runtime", "workflows.json")) ? File.join(target, ".ai", "runtime", "workflows.json") : File.join(core_dir, "runtime", "workflows.json")
risk_catalog = JSON.parse(File.read(risk_catalog_path))
risk_git_cache = {}
tasks = files_under(File.join(project_dir, "tasks")).map do |path|
  data = front_matter(path)
  relative = path.sub(%r{\A#{Regexp.escape(target)}/?}, "")
  status = data["status"] || legacy_field(path, "status")
  target_agent_id = data["target_agent_id"] || legacy_field(path, "target_agent_id")
  target_agent = data["target_agent"] || legacy_field(path, "target_agent")
  agent_resolution = agent_identity.resolve(target_agent, target_agent_id)
  projected_agent = agent_resolution.agent ? agent_identity.name(agent_resolution.agent) : target_agent
  risk_profile = begin
    profile_task = data.merge(
      "id" => data["id"] || File.basename(path, ".md"),
      "workflow" => data["workflow"] || legacy_field(path, "workflow") || risk_catalog["default_workflow"]
    )
    TaskRiskProfiles.evaluate(task: profile_task, target: target, catalog: risk_catalog, git_cache: risk_git_cache)
  rescue RiskProfileError, KeyError
    {"selected_profile" => "invalid", "recommended_profile" => "strict", "ready" => false}
  end
  {
    "id" => data["id"] || File.basename(path, ".md"),
    "title" => data["title"],
    "status" => status,
    "workflow" => data["workflow"] || legacy_field(path, "workflow"),
    "risk_profile" => risk_profile["selected_profile"],
    "recommended_risk_profile" => risk_profile["recommended_profile"],
    "risk_profile_ready" => risk_profile["ready"],
    "target_role" => data["target_role"] || legacy_field(path, "target_role"),
    "target_agent_id" => target_agent_id,
    "target_agent" => projected_agent,
    "depends_on" => list(data["depends_on"]),
    "blocks" => list(data["blocks"]),
    "allowed_paths" => list(data["allowed_paths"]),
    "source_of_truth" => list(data["source_of_truth"]),
    "locked_by" => data["locked_by"] || legacy_field(path, "locked_by"),
    "lock_session" => data["lock_session"] || legacy_field(path, "lock_session"),
    "status_ref" => data["status_ref"] || legacy_field(path, "status_ref"),
    "status_ref_sha" => data["status_ref_sha"] || legacy_field(path, "status_ref_sha"),
    "report_to" => data["report_to"],
    "qa_to" => data["qa_to"],
    "branch" => data["branch"],
    "worktree" => data["worktree_path"] || data["worktree"],
    "path" => relative
  }
end

task_counts_by_status = Hash.new(0)
tasks.each { |task| task_counts_by_status[task["status"] || "unknown"] += 1 }
active_tasks = tasks.select { |task| !%w[done cancelled].include?(task["status"].to_s) }
# Finished Tasks clear target_role on purpose; only open Tasks need one.
missing_task_metadata = tasks.select { |task| task["status"].to_s.empty? || task["workflow"].to_s.empty? || (task["target_role"].to_s.empty? && !%w[done cancelled archived].include?(task["status"].to_s)) }

agents_raw = registry["agents"].is_a?(Array) ? registry["agents"] : []
agents = agents_raw.map do |agent|
  next nil unless agent.is_a?(Hash)
  {
    "id" => agent["id"] || agent["agent"],
    "name" => agent["agent"] || agent["id"],
    "status" => agent["status"],
    "team" => agent["team"],
    "declared_roles" => list(agent["roles"]),
    "capabilities" => list(agent["capabilities"]),
    "current_task" => nil,
    "branch" => nil,
    "worktree" => nil,
    "drift" => []
  }
end.compact
active_roles = operating["active_roles"]
unless active_roles.is_a?(Array)
  active_roles = agents_raw.flat_map { |agent| agent.is_a?(Hash) && agent["status"] == "enabled" ? Array(agent["roles"]) : [] }.uniq
end

workflow_catalog = nil
if File.file?(workflow_catalog_path)
  begin
    workflow_catalog = JSON.parse(File.read(workflow_catalog_path))
  rescue JSON::ParserError
    workflow_catalog = nil
  end
end
default_workflow = workflow_catalog.is_a?(Hash) ? workflow_catalog["default_workflow"] : nil
default_workflow_definition = workflow_catalog.is_a?(Hash) ? workflow_catalog.dig("workflows", default_workflow.to_s) : nil
workflow_statuses = default_workflow_definition.is_a?(Hash) && default_workflow_definition["statuses"].is_a?(Hash) ? default_workflow_definition["statuses"].keys : []
workflow_transitions =
  if default_workflow_definition.is_a?(Hash)
    Array(default_workflow_definition["transitions"]).map do |transition|
      next nil unless transition.is_a?(Hash)
      next nil if transition["from"].to_s.empty? || transition["to"].to_s.empty?
      {
        "from" => transition["from"],
        "to" => transition["to"],
        "next_role" => transition["next_role"]
      }
    end.compact
  else
    []
  end

def value_at_path(data, path)
  current = data
  path.to_s.split(".").each do |part|
    return nil unless current.is_a?(Hash)
    return nil unless current.key?(part)
    current = current[part]
  end
  current
end

def condition_matches?(snapshot, key, expected)
  if key.start_with?("checks.")
    check_id = key.split(".", 2)[1]
    present = snapshot.fetch("checks", []).any? { |check| check.is_a?(Hash) && check["id"] == check_id }
    return present if expected == "present"
    return !present if expected == "absent"
    return present == expected if expected == true || expected == false
    return false
  end

  actual = value_at_path(snapshot, key)
  case expected
  when Array
    expected.include?(actual)
  when "present"
    !actual.nil?
  when "absent"
    actual.nil?
  else
    actual == expected
  end
end

def evaluate_policy(policy_rules_path, snapshot, strict_level)
  summary = { "info" => 0, "warn" => 0, "blocker" => 0 }
  unless File.file?(policy_rules_path)
    return {
      "catalog_present" => false,
      "strict_level" => strict_level,
      "matched_rules" => [],
      "summary" => summary
    }
  end

  catalog = JSON.parse(File.read(policy_rules_path))
  levels = Array(catalog["strict_levels"]).map { |level| level.is_a?(Hash) ? level["id"] : nil }.compact
  level = levels.include?(strict_level) ? strict_level : "basic"
  matched = []

  Array(catalog["rules"]).each do |rule|
    next unless rule.is_a?(Hash)
    next unless Array(rule["applies_to"]).include?(level)
    conditions = rule["when"]
    next unless conditions.is_a?(Hash) && conditions.all? { |key, expected| condition_matches?(snapshot, key, expected) }
    severity = rule["severity"].to_s
    summary[severity] += 1 if summary.key?(severity)
    evidence = {}
    conditions.each_key do |key|
      evidence[key] = key.start_with?("checks.") ? "present" : value_at_path(snapshot, key)
    end
    matched << {
      "id" => rule["id"],
      "severity" => severity,
      "message" => rule["message"],
      "source" => rule["source"],
      "evidence" => evidence
    }
  end

  {
    "catalog_present" => true,
    "strict_level" => level,
    "matched_rules" => matched,
    "summary" => summary
  }
rescue JSON::ParserError
  {
    "catalog_present" => false,
    "strict_level" => strict_level,
    "matched_rules" => [],
    "summary" => summary
  }
end

project = {
  "present" => Dir.exist?(project_dir),
  "name" => value_from(operating, operating_path, "project") || File.basename(target),
  "policy_level" => value_from(operating, operating_path, "policy_level") || "basic",
  "bootstrap_mode" => value_from(operating, operating_path, "bootstrap_mode") || "unknown",
  "recorded_core_version" => value_from(operating, operating_path, "core_version"),
  "start_context" => value_from(operating, operating_path, "start_context") || "unknown",
  "readiness_level" => value_from(operating, operating_path, "readiness_level") || "unknown",
  "operating_mode" => value_from(operating, operating_path, "operating_mode") || "unknown",
  "team_pattern" => value_from(operating, operating_path, "team_pattern") || "unknown",
  "workflow_policy" => value_from(operating, operating_path, "workflow_policy") || "unknown",
  "workflow_override" => value_from(operating, operating_path, "workflow_override"),
  "workflow_overrides" => value_from(operating, operating_path, "workflow_overrides"),
  "ownership_model" => value_from(operating, operating_path, "ownership_model") || "unknown",
  "coordination" => value_from(operating, operating_path, "coordination") || "unknown",
  "board_model" => value_from(operating, operating_path, "board_model") || "unknown",
  "branch_pr" => value_from(operating, operating_path, "branch_pr") || "pending_decision",
  "knowledge_mode" => value_from(operating, operating_path, "knowledge_mode") || "unknown"
}

checks = []
add_check = lambda do |id, severity, confidence, message, evidence = {}|
  checks << {
    "id" => id,
    "severity" => severity,
    "confidence" => confidence,
    "message" => message,
    "evidence" => evidence
  }
end

if core["present"]
  add_check.call("core_connected", "info", "high", ".ai core is connected", { "source" => core["source"], "version" => core["version"] })
else
  add_check.call("core_missing", "blocker", "high", ".ai core missing; run aiops seed first", { "path" => ".ai" })
end

if core["adapters"]["codex"] || core["adapters"]["claude"]
  add_check.call("adapter_present", "info", "high", "at least one Agent adapter exists", core["adapters"])
else
  add_check.call("adapter_missing", "warn", "high", "AGENTS.md or CLAUDE.md adapter is missing", { "expected" => ["AGENTS.md", "CLAUDE.md"] })
end

if project["present"]
  add_check.call("project_config_present", "info", "high", ".ai_project exists", { "path" => ".ai_project" })
else
  add_check.call("project_config_missing", "blocker", "high", ".ai_project missing; run bootstrap first", { "path" => ".ai_project" })
end

if project["present"]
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
      add_check.call("required_file_present", "info", "high", ".ai_project/#{name} exists", { "path" => ".ai_project/#{name}" })
    else
      add_check.call("required_file_missing", "blocker", "high", ".ai_project/#{name} missing", { "path" => ".ai_project/#{name}" })
    end
  end

  %w[tasks tasks/active tasks/backlog tasks/archive].each do |name|
    path = File.join(project_dir, name)
    if Dir.exist?(path)
      add_check.call("required_dir_present", "info", "high", ".ai_project/#{name} exists", { "path" => ".ai_project/#{name}" })
    else
      add_check.call("required_dir_missing", "blocker", "high", ".ai_project/#{name} missing", { "path" => ".ai_project/#{name}" })
    end
  end

  %w[branch_pr_strategy.md workflow_overrides.md ops_migration_plan.md].each do |name|
    path = File.join(project_dir, name)
    if conditional_project_file_required?(name, project)
      if File.file?(path)
        add_check.call("required_file_present", "info", "high", ".ai_project/#{name} exists", {
          "path" => ".ai_project/#{name}",
          "conditional" => true
        })
      else
        add_check.call("required_file_missing", "blocker", "high", ".ai_project/#{name} missing", {
          "path" => ".ai_project/#{name}",
          "conditional" => true,
          "reason" => conditional_project_file_reason(name, project)
        })
      end
    elsif File.exist?(path)
      add_check.call("optional_file_present", "info", "medium", ".ai_project/#{name} exists", { "path" => ".ai_project/#{name}" })
    else
      add_check.call("conditional_file_not_required", "info", "medium", ".ai_project/#{name} not required", {
        "path" => ".ai_project/#{name}",
        "reason" => conditional_project_file_reason(name, project)
      })
    end
  end
end

if File.file?(workflow_catalog_path) && workflow_catalog.is_a?(Hash) && workflow_catalog["schema"] == "aiops.workflow_catalog.v1"
  add_check.call("workflow_catalog_present", "info", "high", "workflow catalog is readable", { "path" => ".ai/runtime/workflows.json" })
elsif core["present"]
  add_check.call("workflow_catalog_missing", "blocker", "high", "workflow catalog missing or unreadable", { "path" => ".ai/runtime/workflows.json" })
end

if project["present"] && project["recorded_core_version"] && core_version != "unknown" && project["recorded_core_version"] != core_version
  add_check.call("core_version_drift", "warn", "high", ".ai_project core_version differs from current core", {
    "recorded_core_version" => project["recorded_core_version"],
    "core_version" => core_version
  })
end

if project["present"]
  %w[project operating_mode workflow_policy].each do |key|
    raw_value = operating[key]
    if invalid_scalar?(raw_value)
      add_check.call("project_field_type_invalid", "warn", "high", "operating_model #{key} is not a scalar; snapshot normalized it", {
        "path" => ".ai_project/operating_model.md",
        "field" => key,
        "raw_type" => raw_value.class.name,
        "normalized_value" => key == "project" ? project["name"] : project[key]
      })
    end
  end

  if runtime_status_tracked
    add_check.call("runtime_status_ref_tracked", "warn", "high", ".ai_project/.runtime/status_ref is tracked; remove it from Git and keep .ai_project/.runtime/ ignored", {
      "path" => ".ai_project/.runtime/status_ref",
      "expected_ignore" => ".ai_project/.runtime/"
    })
  end

  case status_ref_state
  when "unresolved"
    add_check.call("canonical_status_ref_unresolved", "warn", "medium", "canonical_status_ref is unresolved", { "source" => ".ai_project/operating_model.md" })
  when "ref_not_found_locally"
    add_check.call("canonical_status_ref_unavailable", "blocker", "high", "canonical_status_ref cannot be resolved locally", { "canonical_status_ref" => status_ref })
  when "not_recorded"
    add_check.call("canonical_status_not_recorded", "warn", "high", "canonical status SHA is not recorded; run aiops sync-status", { "canonical_status_ref" => status_ref, "canonical_status_sha" => status_ref_sha })
  when "recorded_stale"
    add_check.call("canonical_status_stale", "warn", "high", "canonical status SHA is stale", {
      "recorded_status_sha" => runtime_sha,
      "canonical_status_sha" => status_ref_sha,
      "source" => ".ai_project/.runtime/status_ref"
    })
  when "recorded_current"
    add_check.call("canonical_status_current", "info", "high", "recorded canonical status SHA is current", { "canonical_status_sha" => status_ref_sha })
  end
end

if missing_task_metadata.empty?
  add_check.call("task_metadata_present", "info", "medium", "task metadata is present or no tasks are registered", { "tasks" => tasks.length })
else
  add_check.call("task_metadata_incomplete", "warn", "high", "#{missing_task_metadata.length} task(s) missing status, workflow, or target_role", {
    "tasks" => missing_task_metadata.map { |task| task["id"] }
  })
end

blockers = checks.count { |check| check["severity"] == "blocker" }
warnings = checks.count { |check| check["severity"] == "warn" }
overall = blockers.positive? ? "blocked" : (warnings.positive? ? "warning" : "ok")
stale_canonical = %w[ref_not_found_locally not_recorded recorded_stale].include?(status_ref_state)
can_start_task = blockers.zero? && project["present"]
can_transition = can_start_task && !stale_canonical

blocked_actions = []
unless can_start_task
  blocked_actions << {
    "action" => "task_start",
    "reason" => "project setup has blockers",
    "evidence" => { "blockers" => checks.select { |check| check["severity"] == "blocker" }.map { |check| check["id"] } }
  }
end
unless can_transition
  reason = stale_canonical ? "canonical status ref is not current" : "project setup has blockers"
  blocked_actions << {
    "action" => "task_transition",
    "reason" => reason,
    "evidence" => {
      "status_ref_state" => status_ref_state,
      "canonical_status_ref" => status_ref,
      "canonical_status_sha" => status_ref_sha,
      "recorded_status_sha" => runtime_sha
    }
  }
end

next_steps = []
escaped_target = Shellwords.escape(target)
unless core["present"]
  next_steps << {
    "audience" => "agent",
    "action" => "seed_project",
    "command" => "aiops seed --target #{escaped_target} --adapter both"
  }
  next_steps << {
    "audience" => "user",
    "action" => "approve_seed",
    "message" => "AI Ops core가 연결되지 않았습니다. seed 설치가 필요합니다."
  }
end
unless project["present"]
  next_steps << {
    "audience" => "agent",
    "action" => "bootstrap_project",
    "command" => "aiops bootstrap-guide --target #{escaped_target}"
  }
  next_steps << {
    "audience" => "user",
    "action" => "start_bootstrap",
    "message" => ".ai_project 구성이 없습니다. bootstrap을 진행해야 합니다."
  }
end
if project["present"] && %w[not_recorded recorded_stale].include?(status_ref_state)
  next_steps << {
    "audience" => "agent",
    "action" => "sync_status",
    "command" => "aiops sync-status --target #{escaped_target}"
  }
  next_steps << {
    "audience" => "user",
    "action" => "approve_sync",
    "message" => "공용 상태 기준 SHA 기록이 최신이 아닙니다. 상태 동기화를 권장합니다."
  }
end
if checks.any? { |check| check["severity"] != "info" }
  next_steps << {
    "audience" => "agent",
    "action" => "validate_project",
    "command" => "aiops validate project --target #{escaped_target} --strict"
  }
end

snapshot = normalize({
  "schema" => "aiops.project_snapshot.v1",
  "core_version" => core_version,
  "generated_at" => Time.now.utc.iso8601,
  "target" => target,
  "source_refs" => {
    "inside_worktree" => git_inside,
    "local_branch" => local_branch,
    "local_head" => local_head,
    "canonical_status_ref" => status_ref,
    "canonical_status_sha" => status_ref_sha,
    "recorded_status_ref" => runtime_ref["status_ref"],
    "recorded_status_sha" => runtime_sha,
    "recorded_checked_at" => runtime_ref["checked_at"],
    "status_ref_state" => status_ref_state
  },
  "core" => core,
  "project" => project,
  "agents" => {
    "count" => agents.length,
    "active_roles" => active_roles || [],
    "active" => agents
  },
  "tasks" => {
    "total" => tasks.length,
    "active" => active_tasks.length,
    "by_status" => task_counts_by_status.sort.to_h,
    "items" => tasks
  },
  "workflow" => {
    "catalog_present" => workflow_catalog.is_a?(Hash),
    "default_workflow" => default_workflow,
    "catalog_schema" => workflow_catalog.is_a?(Hash) ? workflow_catalog["schema"] : nil,
    "statuses" => workflow_statuses,
    "transitions" => workflow_transitions
  },
  "policy" => {
    "catalog_present" => false,
    "strict_level" => project["policy_level"],
    "matched_rules" => [],
    "summary" => { "info" => 0, "warn" => 0, "blocker" => 0 }
  },
  "health" => {
    "overall" => overall,
    "warnings" => warnings,
    "blockers" => blockers
  },
  "control" => {
    "can_start_task" => can_start_task,
    "can_transition" => can_transition,
    "can_commit" => false,
    "can_push" => false,
    "can_merge" => false,
    "requires_user_approval" => ["commit", "push", "create_pr", "merge", "deploy", "external_configuration_changes"],
    "blocked_actions" => blocked_actions
  },
  "checks" => checks,
  "next" => next_steps
})
snapshot["policy"] = evaluate_policy(policy_rules_path, snapshot, project["policy_level"])

puts JSON.pretty_generate(snapshot)

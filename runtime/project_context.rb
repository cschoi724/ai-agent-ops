# frozen_string_literal: false

# Extracted from bin/aiops (aiops project context).
# Arguments are passed positionally by bin/aiops.

require "yaml"
require "json"
require "date"
require "open3"
require "shellwords"
require_relative "project_model"
include ProjectModel

target = ARGV[0]
role = ARGV[1]
task_file = ARGV[2]
task_id = ARGV[3]
catalog_path = ARGV[4]
as_json = ARGV[5] == "yes"
risk_profile = ARGV[6]

def command_target(target)
  Shellwords.escape(target)
end

def resolve_workflow(workflows, workflow_id, default_workflow, seen = [])
  return {} if workflow_id.nil? || seen.include?(workflow_id)
  entry = workflows[workflow_id] || workflows[default_workflow] || {}
  inherited = entry["inherits"]
  if inherited
    parent = resolve_workflow(workflows, inherited, default_workflow, seen + [workflow_id])
    parent.merge(entry) do |key, parent_value, child_value|
      if key == "statuses"
        parent_value.merge(child_value || {})
      elsif key == "transitions"
        child_value || parent_value
      else
        child_value.nil? ? parent_value : child_value
      end
    end
  else
    entry
  end
end

project_dir = File.join(target, ".ai_project")
operating_path = File.join(project_dir, "operating_model.md")
registry_path = File.join(project_dir, "agent_registry.md")
operating = front_matter(operating_path)
registry = front_matter(registry_path)
status_ref = value_from(operating, operating_path, "canonical_status_ref")
status_ref_sha = status_ref ? git(target, "rev-parse", "--verify", "#{status_ref}^{commit}") : nil
git_inside = git(target, "rev-parse", "--is-inside-work-tree") == "true"

catalog = File.file?(catalog_path) ? JSON.parse(File.read(catalog_path)) : {}
workflows = catalog["workflows"] || {}
default_workflow = catalog["default_workflow"] || "feature"

task = nil
valid_next = []
workflow_entry = {}
status_meta = {}
allowed_paths = []
source_of_truth = []
required_files = [
  ".ai/runtime/workflows.json",
  ".ai/runtime/workflow.md",
  ".ai/runtime/task_queue.md",
  ".ai/runtime/role_handoff.md",
  ".ai/policies/shared_status_policy.md",
  ".ai/policies/session_orchestration_policy.md",
  ".ai_project/operating_model.md",
  ".ai_project/agent_registry.md",
  ".ai_project/current_context.md",
  ".ai_project/task_board.md",
  ".ai_project/source_of_truth.md"
]

if !task_file.to_s.empty?
  data = front_matter(task_file)
  workflow = data["workflow"] || legacy_field(task_file, "workflow") || default_workflow
  status = data["status"] || legacy_field(task_file, "status")
  target_role = data["target_role"] || legacy_field(task_file, "target_role")
  target_agent_id = data["target_agent_id"] || legacy_field(task_file, "target_agent_id")
  target_agent = data["target_agent"] || legacy_field(task_file, "target_agent")
  allowed_paths = list(data["allowed_paths"])
  source_of_truth = list(data["source_of_truth"])
  required_files += source_of_truth
  workflow_entry = resolve_workflow(workflows, workflow, default_workflow)
  status_meta = (workflow_entry["statuses"] || {})[status] || {}
  transitions = workflow_entry["transitions"].is_a?(Array) ? workflow_entry["transitions"] : []
  valid_next = transitions.select do |transition|
    roles = list(transition["allowed_roles"])
    profiles = list(transition["profiles"])
    transition.is_a?(Hash) &&
      transition["from"] == status &&
      (roles.include?(role) || roles.include?("any")) &&
      (profiles.empty? || profiles.include?(risk_profile))
  end.map do |transition|
    to = transition["to"]
    meta = (workflow_entry["statuses"] || {})[to] || {}
    {
      "to" => to,
      "next_role" => transition["next_role"],
      "checkpoint" => meta["checkpoint"],
      "canonical_publish" => meta["canonical_publish"],
      "meaning" => meta["meaning"]
    }
  end
  task = {
    "id" => data["id"] || task_id,
    "path" => task_file.sub(%r{\A#{Regexp.escape(target)}/?}, ""),
    "title" => data["title"],
    "status" => status,
    "workflow" => workflow,
    "status_meaning" => status_meta["meaning"],
    "checkpoint" => status_meta["checkpoint"],
    "canonical_publish" => status_meta["canonical_publish"],
    "target_role" => target_role,
    "target_agent_id" => target_agent_id,
    "target_agent" => target_agent,
    "allowed_paths" => allowed_paths,
    "source_of_truth" => source_of_truth,
    "locked_by" => data["locked_by"] || legacy_field(task_file, "locked_by"),
    "lock_session" => data["lock_session"] || legacy_field(task_file, "lock_session"),
    "status_ref" => data["status_ref"] || legacy_field(task_file, "status_ref"),
    "status_ref_sha" => data["status_ref_sha"] || legacy_field(task_file, "status_ref_sha")
  }
end

forbidden_actions = [
  "commit without explicit user approval",
  "push without explicit user approval",
  "merge without explicit user approval",
  "deploy without explicit user approval",
  "edit .ai/ core instructions unless the operator explicitly approved core changes"
]
forbidden_actions << "edit outside allowed_paths" unless allowed_paths.empty?

contract = normalize({
  "schema" => "aiops.project_context.v1",
  "target" => target,
  "role" => role,
  "project" => {
    "name" => value_from(operating, operating_path, "project") || File.basename(target),
    "operating_mode" => value_from(operating, operating_path, "operating_mode") || "unknown",
    "workflow_policy" => value_from(operating, operating_path, "workflow_policy") || "unknown",
    "knowledge_mode" => value_from(operating, operating_path, "knowledge_mode") || "unknown"
  },
  "git" => {
    "inside_worktree" => git_inside,
    "branch" => git_inside ? git(target, "rev-parse", "--abbrev-ref", "HEAD") : nil,
    "head" => git_inside ? git(target, "rev-parse", "--short", "HEAD") : nil,
    "canonical_status_ref" => status_ref,
    "canonical_status_sha" => status_ref_sha
  },
  "task" => task,
  "required_files" => required_files.uniq,
  "allowed_paths" => allowed_paths,
  "source_of_truth" => source_of_truth,
  "valid_next_transitions" => valid_next,
  "handoff_target" => valid_next.map { |transition| transition["next_role"] }.compact.uniq,
  "approval_required_for" => ["commit", "push", "create_pr", "merge", "deploy", "external configuration changes"],
  "forbidden_actions" => forbidden_actions,
  "recommended_checks" => begin
    escaped_target = command_target(target)
    checks = ["aiops project snapshot --target #{escaped_target} --json", "aiops project inspect --target #{escaped_target}", "aiops validate project --target #{escaped_target} --strict"]
    checks << "aiops status-ref --target #{escaped_target}" if status_ref
    checks << "aiops sync-status --target #{escaped_target}" if status_ref
    checks << "aiops task status #{task["id"]} --target #{escaped_target}" if task
    checks << "aiops task status #{task["id"]} --target #{escaped_target} --source canonical" if task && status_ref
    checks
  end
})

if as_json
  puts JSON.pretty_generate(contract)
  exit 0
end

puts "AI Ops project context"
puts "target: #{contract["target"]}"
puts "role: #{contract["role"]}"
puts "project: #{contract["project"]["name"]}"
puts "operating_mode: #{contract["project"]["operating_mode"]}"
puts "workflow_policy: #{contract["project"]["workflow_policy"]}"
puts ""
puts "git:"
puts "  branch: #{contract["git"]["branch"] || "unknown"}"
puts "  head: #{contract["git"]["head"] || "unknown"}"
puts "  canonical_status_ref: #{contract["git"]["canonical_status_ref"] || "unresolved"}"
puts "  canonical_status_sha: #{contract["git"]["canonical_status_sha"] || "unresolved"}"

if contract["task"]
  t = contract["task"]
  puts ""
  puts "task:"
  puts "  id: #{t["id"]}"
  puts "  path: #{t["path"]}"
  puts "  status: #{t["status"]}"
  puts "  workflow: #{t["workflow"]}"
  puts "  status_meaning: #{t["status_meaning"] || "unknown"}"
  puts "  checkpoint: #{t["checkpoint"].nil? ? "unknown" : t["checkpoint"]}"
  puts "  canonical_publish: #{t["canonical_publish"] || "unknown"}"
  puts "  target_role: #{t["target_role"] || "unassigned"}"
  puts "  target_agent: #{t["target_agent"] || "unassigned"}"
  puts "  locked_by: #{t["locked_by"] || "none"}"
  puts "  status_ref: #{t["status_ref"] || "unresolved"}"
  puts "  status_ref_sha: #{t["status_ref_sha"] || "unresolved"}"
end

puts ""
puts "required_files:"
contract["required_files"].each { |file| puts "  - #{file}" }
puts ""
puts "allowed_paths:"
if contract["allowed_paths"].empty?
  puts "  - unrestricted_by_task"
else
  contract["allowed_paths"].each { |path| puts "  - #{path}" }
end
puts ""
puts "valid_next_transitions:"
if contract["valid_next_transitions"].empty?
  puts "  - none"
else
  contract["valid_next_transitions"].each do |transition|
    puts "  - to: #{transition["to"]}"
    puts "    next_role: #{transition["next_role"] || "none"}"
    puts "    checkpoint: #{transition["checkpoint"]}"
    puts "    canonical_publish: #{transition["canonical_publish"]}"
  end
end
puts ""
puts "handoff_target: #{contract["handoff_target"].empty? ? "none" : contract["handoff_target"].join(", ")}"
puts ""
puts "forbidden_actions:"
contract["forbidden_actions"].each { |action| puts "  - #{action}" }
puts ""
puts "recommended_checks:"
contract["recommended_checks"].each { |check| puts "  - #{check}" }

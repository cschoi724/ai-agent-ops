# frozen_string_literal: false

# Extracted from bin/aiops (aiops project inspect).
# Arguments are passed positionally by bin/aiops.

require "yaml"
require "json"
require "date"
require "time"
require "find"
require "open3"
require_relative "project_model"
include ProjectModel

target = ARGV[0]
json = ARGV[1] == "yes"

project_dir = File.join(target, ".ai_project")
ai_path = File.join(target, ".ai")
operating_path = File.join(project_dir, "operating_model.md")
registry_path = File.join(project_dir, "agent_registry.md")
operating = front_matter(operating_path)
registry = front_matter(registry_path)

core = {
  "present" => File.exist?(ai_path),
  "source" => core_source(ai_path),
  "version" => File.file?(File.join(ai_path, "VERSION")) ? File.read(File.join(ai_path, "VERSION")).strip : "unknown",
  "adapters" => {
    "codex" => File.file?(File.join(target, "AGENTS.md")),
    "claude" => File.file?(File.join(target, "CLAUDE.md"))
  }
}

status_ref = value_from(operating, operating_path, "canonical_status_ref")
git_inside = git(target, "rev-parse", "--is-inside-work-tree") == "true"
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
  relative = path.sub(%r{\A#{Regexp.escape(target)}/?}, "")
  queue = relative[%r{\.ai_project/tasks/([^/]+)/}, 1] || "unknown"
  {
    "id" => data["id"] || File.basename(path, ".md"),
    "title" => data["title"],
    "status" => data["status"] || legacy_field(path, "status"),
    "workflow" => data["workflow"] || legacy_field(path, "workflow"),
    "target_role" => data["target_role"] || legacy_field(path, "target_role"),
    "target_agent_id" => data["target_agent_id"] || legacy_field(path, "target_agent_id"),
    "target_agent" => data["target_agent"] || legacy_field(path, "target_agent"),
    "queue" => queue,
    "path" => relative
  }
end

task_counts_by_queue = Hash.new(0)
task_counts_by_status = Hash.new(0)
tasks.each do |task|
  task_counts_by_queue[task["queue"] || "unknown"] += 1
  task_counts_by_status[task["status"] || "unknown"] += 1
end

agents = registry["agents"].is_a?(Array) ? registry["agents"] : []
active_roles = operating["active_roles"]
unless active_roles.is_a?(Array)
  active_roles = agents.flat_map { |agent| agent.is_a?(Hash) && agent["status"] == "enabled" ? Array(agent["roles"]) : [] }.uniq
end

project = {
  "present" => Dir.exist?(project_dir),
  "name" => value_from(operating, operating_path, "project") || File.basename(target),
  "bootstrap_mode" => value_from(operating, operating_path, "bootstrap_mode") || "unknown",
  "core_version" => value_from(operating, operating_path, "core_version") || "unknown",
  "start_context" => value_from(operating, operating_path, "start_context") || "unknown",
  "readiness_level" => value_from(operating, operating_path, "readiness_level") || "unknown",
  "operating_mode" => value_from(operating, operating_path, "operating_mode") || "unknown",
  "team_pattern" => value_from(operating, operating_path, "team_pattern") || "unknown",
  "workflow_policy" => value_from(operating, operating_path, "workflow_policy") || "unknown",
  "ownership_model" => value_from(operating, operating_path, "ownership_model") || "unknown",
  "coordination" => value_from(operating, operating_path, "coordination") || "unknown",
  "board_model" => value_from(operating, operating_path, "board_model") || "unknown",
  "knowledge_mode" => value_from(operating, operating_path, "knowledge_mode") || "unknown"
}

state = normalize({
  "schema" => "aiops.project_inspect.v1",
  "target" => target,
  "core" => core,
  "project" => project,
  "git" => {
    "inside_worktree" => git_inside,
    "branch" => git_branch,
    "head" => git_head,
    "canonical_status_ref" => status_ref,
    "canonical_status_sha" => status_ref_sha,
    "recorded_status_ref" => runtime_ref["status_ref"],
    "recorded_status_sha" => runtime_sha,
    "recorded_checked_at" => runtime_ref["checked_at"],
    "status_ref_state" => status_ref_state
  },
  "agents" => {
    "count" => agents.length,
    "active_roles" => active_roles || []
  },
  "tasks" => {
    "total" => tasks.length,
    "by_queue" => task_counts_by_queue.sort.to_h,
    "by_status" => task_counts_by_status.sort.to_h,
    "items" => tasks
  },
  "next" => begin
    notes = []
    notes << "run aiops seed before bootstrap" unless core["present"]
    notes << "run AI Ops bootstrap before task work" unless project["present"]
    notes << "set canonical_status_ref for multi-worktree projects" if project["present"] && !status_ref
    notes << "run aiops sync-status to record latest canonical SHA" if status_ref && status_ref_state != "recorded_current"
    notes
  end
})

if json
  puts JSON.pretty_generate(state)
  exit 0
end

puts "AI Ops project inspect"
puts "target: #{state["target"]}"
puts ""
puts "core:"
puts "  present: #{state["core"]["present"]}"
puts "  source: #{state["core"]["source"]}"
puts "  version: #{state["core"]["version"]}"
puts "  adapters: codex=#{state["core"]["adapters"]["codex"]}, claude=#{state["core"]["adapters"]["claude"]}"
puts ""
puts "project:"
puts "  present: #{state["project"]["present"]}"
puts "  name: #{state["project"]["name"]}"
puts "  bootstrap_mode: #{state["project"]["bootstrap_mode"]}"
puts "  readiness_level: #{state["project"]["readiness_level"]}"
puts "  operating_mode: #{state["project"]["operating_mode"]}"
puts "  team_pattern: #{state["project"]["team_pattern"]}"
puts "  workflow_policy: #{state["project"]["workflow_policy"]}"
puts "  knowledge_mode: #{state["project"]["knowledge_mode"]}"
puts ""
puts "git:"
puts "  inside_worktree: #{state["git"]["inside_worktree"]}"
puts "  branch: #{state["git"]["branch"] || "unknown"}"
puts "  head: #{state["git"]["head"] || "unknown"}"
puts "  canonical_status_ref: #{state["git"]["canonical_status_ref"] || "unresolved"}"
puts "  canonical_status_sha: #{state["git"]["canonical_status_sha"] || "unresolved"}"
puts "  recorded_status_sha: #{state["git"]["recorded_status_sha"] || "unrecorded"}"
puts "  status_ref_state: #{state["git"]["status_ref_state"]}"
puts ""
puts "agents:"
puts "  count: #{state["agents"]["count"]}"
puts "  active_roles: #{Array(state["agents"]["active_roles"]).join(", ")}"
puts ""
puts "tasks:"
puts "  total: #{state["tasks"]["total"]}"
puts "  by_queue: #{state["tasks"]["by_queue"].map { |key, value| "#{key}=#{value}" }.join(", ")}"
puts "  by_status: #{state["tasks"]["by_status"].map { |key, value| "#{key}=#{value}" }.join(", ")}"
unless state["next"].empty?
  puts ""
  puts "next:"
  state["next"].each { |note| puts "  - #{note}" }
end

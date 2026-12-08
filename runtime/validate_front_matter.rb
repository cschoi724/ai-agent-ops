# frozen_string_literal: false

# Extracted from bin/aiops (aiops validate front matter).
# Arguments are passed positionally by bin/aiops.

require "yaml"
require "date"

subject = ARGV[0]
path = ARGV[1]
strict = ARGV[2] == "yes"

statuses = %w[
  proposed scoped approved in_progress verification_ready
  verification_in_progress verification_passed completion_review done
  blocked rework_requested cancelled
]
roles = [
  "Direction Role", "Lead Role", "Execution Role", "Verification Role",
  "Completion Role", "Release Role", "Ops Governance Role", "Product Owner",
  "any", nil
]
task_id_pattern = /\AT-[0-9]{8}-[0-9]{3,}\z/
agent_id_pattern = /\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/

def say(message)
  STDOUT.puts(message)
end

def fail_with(message)
  STDOUT.puts(message)
  exit 1
end

def extract_front_matter(path)
  text = File.read(path)
  return [nil, text] unless text.start_with?("---\n")
  lines = text.lines
  closing = nil
  lines[1..].each_with_index do |line, idx|
    if line.strip == "---"
      closing = idx + 1
      break
    end
  end
  return [nil, text] unless closing
  [lines[1...closing].join, lines[(closing + 1)..]&.join.to_s]
end

def parse_yaml_map(source, path)
  data = YAML.safe_load(source, permitted_classes: [Date, Time, Symbol], aliases: true)
  return {} if data.nil?
  return data if data.is_a?(Hash)
  fail_with("schema_error: front matter is not a mapping: #{path}")
rescue Psych::SyntaxError => e
  fail_with("schema_error: invalid YAML front matter: #{path}: #{e.message.lines.first.to_s.strip}")
end

def scalar_present?(value)
  !value.nil? && !(value.respond_to?(:empty?) && value.empty?)
end

def array_present?(value)
  value.is_a?(Array) && value.any?
end

front, body = extract_front_matter(path)
if front
  data = parse_yaml_map(front, path)
else
  # Backward compatibility for older task files that were plain metadata
  # lines without YAML front matter.
  data = parse_yaml_map(body, path)
  say("note: YAML front matter missing; legacy metadata mode")
end

failed = false

case subject
when "task"
  required = %w[id status workflow target_role required_capabilities]
  if front
    required = ["schema"] + required
  end
  required.each do |field|
    ok =
      if field == "required_capabilities"
        array_present?(data[field])
      elsif field == "target_role"
        data.key?(field)
      else
        scalar_present?(data[field])
      end
    if ok
      say("ok: #{field}")
    else
      say("missing: #{field}")
      failed = true
    end
  end

  if front && data["schema"] && data["schema"] != "aiops.task.v1"
    say("schema_error: schema must be aiops.task.v1")
    failed = true
  end
  if data["id"] && data["id"] !~ task_id_pattern
    say("schema_error: invalid id #{data["id"]}")
    failed = true
  end
  if data["status"] && !statuses.include?(data["status"])
    say("schema_error: invalid status #{data["status"]}")
    failed = true
  end
  if data["target_role"] && !roles.include?(data["target_role"])
    say("schema_error: invalid target_role #{data["target_role"]}")
    failed = true
  end
  if data["target_agent_id"] && data["target_agent_id"] !~ agent_id_pattern
    say("schema_error: invalid target_agent_id #{data["target_agent_id"]}")
    failed = true
  end
  if !%w[done cancelled].include?(data["status"]) && !scalar_present?(data["target_role"])
    say("schema_error: target_role required for status #{data["status"]}")
    failed = true
  end
  if data.key?("required_capabilities") && !array_present?(data["required_capabilities"])
    say("schema_error: required_capabilities must be a non-empty list")
    failed = true
  end

  case data["status"]
  when "approved", "in_progress"
    %w[allowed_paths source_of_truth report_to].each do |field|
      ok = field == "report_to" ? scalar_present?(data[field]) : array_present?(data[field])
      if ok
        say("ok: #{field}")
      else
        say("missing: #{field} required for status #{data["status"]}")
        failed = true
      end
    end
  when "verification_ready", "verification_in_progress", "verification_passed"
    if scalar_present?(data["qa_to"])
      say("ok: qa_to")
    else
      say("missing: qa_to required for status #{data["status"]}")
      failed = true
    end
  when "blocked"
    %w[blocker next_decision].each do |field|
      if scalar_present?(data[field])
        say("ok: #{field}")
      else
        say("missing: #{field} required for status blocked")
        failed = true
      end
    end
  end
when "operating_model"
  required = %w[
    schema project bootstrap_mode core_version start_context readiness_level
    operating_mode team_pattern workflow_policy ownership_model coordination
    board_model knowledge_mode
  ]
  required.each do |field|
    if scalar_present?(data[field])
      say("ok: #{field}")
    else
      say("missing: #{field}")
      failed = true
    end
  end

  enums = {
    "schema" => ["aiops.operating_model.v1"],
    "bootstrap_mode" => %w[fast_track guided_full manual migrated],
    "start_context" => %w[
      new_project_with_requirement assigned_or_existing_project blank_slate_discovery
      rescue_or_recovery migration_or_modernization ops_setup_only
      scale_up_existing_ops custom_start_context
    ],
    "readiness_level" => %w[
      idea_only idea_structured planning_ready implementation_ready
      existing_project_scan_required discovery_required recovery_required ops_only
    ],
    "operating_mode" => %w[solo_light team_basic team_pr multi_team enterprise],
    "team_pattern" => %w[single_team functional_teams platform_teams cross_functional custom],
    "workflow_policy" => %w[standard_vnext skip_scoped_for_simple_tasks custom],
    "ownership_model" => %w[path_only path_plus_domain document_ownership strict_parallel_control custom],
    "coordination" => %w[single_active_task parallel_with_locks team_board_coordination custom],
    "board_model" => %w[project_board_only project_plus_team_board custom_views],
    "knowledge_mode" => %w[minimal indexed context_packs external_source_of_truth custom]
  }
  enums.each do |field, allowed|
    next unless data[field]
    next if allowed.include?(data[field])
    say("schema_error: invalid #{field} #{data[field]}")
    failed = true
  end
when "agent_registry"
  %w[schema project agents].each do |field|
    ok = field == "agents" ? array_present?(data[field]) : scalar_present?(data[field])
    if ok
      say("ok: #{field}")
    else
      say("missing: #{field}")
      failed = true
    end
  end
  if data["schema"] && data["schema"] != "aiops.agent_registry.v1"
    say("schema_error: schema must be aiops.agent_registry.v1")
    failed = true
  end
  if data["agents"].is_a?(Array)
    identity_tokens = Hash.new { |hash, key| hash[key] = [] }
    data["agents"].each_with_index do |agent, idx|
      unless agent.is_a?(Hash)
        say("schema_error: agents[#{idx}] must be a mapping")
        failed = true
        next
      end
      %w[agent status roles].each do |field|
        ok = field == "roles" ? array_present?(agent[field]) : scalar_present?(agent[field])
        unless ok
          say("missing: agents[#{idx}].#{field}")
          failed = true
        end
      end
      if agent["roles"].is_a?(Array)
        agent["roles"].each do |role|
          if role == "Owner Role"
            say("schema_error: agents[#{idx}].roles Owner Role belongs only to the user and cannot be registered for an Agent")
            failed = true
            next
          end
          next if role == "Operator Role"
          next if roles.include?(role) && role != "Product Owner" && role != "any"
          say("schema_error: invalid agents[#{idx}].roles #{role}")
          failed = true
        end
        if agent["roles"].include?("Operator Role") && (agent["roles"] - ["Operator Role"]).empty?
          say("schema_error: agents[#{idx}] Operator Role is a permission added to an existing Role; assign at least one workflow Role")
          failed = true
        end
      end
      { "provider" => %w[codex claude-code any], "runtime" => %w[session subagent] }.each do |field, allowed|
        next unless agent.key?(field)
        next if allowed.include?(agent[field])
        say("schema_error: invalid agents[#{idx}].#{field} #{agent[field]}; expected one of #{allowed.join(", ")}")
        failed = true
      end
      if agent.key?("id") && (!agent["id"].is_a?(String) || agent["id"] !~ agent_id_pattern)
        say("schema_error: invalid agents[#{idx}].id #{agent["id"]}")
        failed = true
      end
      if agent.key?("aliases")
        aliases = agent["aliases"]
        unless aliases.is_a?(Array) && aliases.all? { |value| value.is_a?(String) && !value.empty? && !value.match?(/[[:cntrl:]]/) } && aliases.uniq.length == aliases.length
          say("schema_error: agents[#{idx}].aliases must be a unique list of non-empty strings")
          failed = true
          aliases = []
        end
      else
        aliases = []
      end
      [["id", agent["id"]], ["name", agent["agent"]], *aliases.map { |value| ["alias", value] }].each do |kind, value|
        identity_tokens[value] << [idx, "agents[#{idx}].#{kind}"] if value.is_a?(String) && !value.empty?
      end
    end
    identity_tokens.each do |value, entries|
      next if entries.map(&:first).uniq.length == 1
      locations = entries.map(&:last)
      say("schema_error: Agent identity token #{value} is not unique: #{locations.join(", ")}")
      failed = true
    end
  end
when "handoff"
  required = %w[
    schema task_id from_role to_role current_status next_action
    source_of_truth allowed_paths
  ]
  required.each do |field|
    ok =
      case field
      when "source_of_truth", "allowed_paths" then array_present?(data[field])
      else scalar_present?(data[field])
      end
    if ok
      say("ok: #{field}")
    else
      say("missing: #{field}")
      failed = true
    end
  end
  if data["schema"] && data["schema"] != "aiops.handoff.v1"
    say("schema_error: schema must be aiops.handoff.v1")
    failed = true
  end
  if data["task_id"] && data["task_id"] !~ task_id_pattern
    say("schema_error: invalid task_id #{data["task_id"]}")
    failed = true
  end
  if data["current_status"] && !statuses.include?(data["current_status"])
    say("schema_error: invalid current_status #{data["current_status"]}")
    failed = true
  end
  %w[from_agent_id to_agent_id].each do |field|
    next unless data.key?(field) && !data[field].nil?
    unless data[field].is_a?(String) && data[field].match?(agent_id_pattern)
      say("schema_error: invalid #{field} #{data[field]}")
      failed = true
    end
  end
  %w[from_role to_role].each do |field|
    next unless data[field]
    next if roles.include?(data[field]) && data[field] != "any"
    say("schema_error: invalid #{field} #{data[field]}")
    failed = true
  end
else
  fail_with("schema_error: unknown validate subject #{subject}")
end

if strict && front.nil?
  say("schema_error: YAML front matter required in strict mode")
  failed = true
end

exit(failed ? 1 : 0)

# frozen_string_literal: false

# Extracted from bin/aiops (aiops validate identity audit).
# Arguments are passed positionally by bin/aiops.

require "json"

data = JSON.parse(File.read(ARGV[0]))
issues = data.fetch("issues")
references = data.fetch("references")
agents = data.fetch("agents")
summary = data.fetch("summary")
errors = issues.count { |issue| issue.fetch("level") == "error" }
warnings = issues.count { |issue| issue.fetch("level") == "warning" }
abort("schema_error: $.ready must match Agent identity errors") unless data.fetch("ready") == errors.zero?
abort("schema_error: $.summary.errors does not match issues") unless summary.fetch("errors") == errors
abort("schema_error: $.summary.warnings does not match issues") unless summary.fetch("warnings") == warnings
abort("schema_error: $.summary.agents does not match agents") unless summary.fetch("agents") == agents.length

current = references.count { |reference| %w[active backlog].include?(reference.fetch("scope")) && (reference["target_agent"] || reference["target_agent_id"]) }
historical = references.count { |reference| reference.fetch("scope") == "archive" && (reference["target_agent"] || reference["target_agent_id"]) }
migration_required = references.count { |reference| %w[active backlog].include?(reference.fetch("scope")) && reference.fetch("migration_required") }
abort("schema_error: $.summary.current_references does not match references") unless summary.fetch("current_references") == current
abort("schema_error: $.summary.historical_references does not match references") unless summary.fetch("historical_references") == historical
abort("schema_error: $.summary.migration_required does not match references") unless summary.fetch("migration_required") == migration_required
abort("schema_error: $.summary.agents_without_id does not match agents") unless summary.fetch("agents_without_id") == agents.count { |agent| agent["id"].nil? }

references.each do |reference|
  state = reference.fetch("state")
  target = reference["target_agent"]
  target_id = reference["target_agent_id"]
  resolved = reference["resolved_agent"]
  resolved_id = reference["resolved_agent_id"]
  migration = reference.fetch("migration_required")
  unless resolved.to_s.empty?
    matching_agents = agents.select { |agent| agent.fetch("name") == resolved }
    abort("schema_error: resolved Agent name #{resolved} must identify exactly one Agent record") unless matching_agents.length == 1
    expected_id = matching_agents.first["id"]
    abort("schema_error: resolved_agent_id does not match resolved_agent #{resolved}") unless resolved_id == expected_id
  end
  unless resolved_id.to_s.empty?
    matching_ids = agents.select { |agent| agent["id"] == resolved_id }
    abort("schema_error: resolved Agent ID #{resolved_id} must identify exactly one Agent record") unless matching_ids.length == 1
    abort("schema_error: resolved_agent does not match resolved_agent_id #{resolved_id}") unless matching_ids.first.fetch("name") == resolved
  end
  if state == "resolved"
    abort("schema_error: resolved Agent reference requires an ID or name and resolved_agent") if (target.to_s.empty? && target_id.to_s.empty?) || resolved.to_s.empty?
    abort("schema_error: resolved Agent reference must not require migration") if migration
    abort("schema_error: target_agent_id does not match resolved_agent_id") if !target_id.to_s.empty? && target_id != resolved_id
  elsif state == "legacy"
    abort("schema_error: legacy Agent reference requires a name without target_agent_id") if target.to_s.empty? || !target_id.to_s.empty?
    abort("schema_error: legacy Agent reference requires resolved_agent") if resolved.to_s.empty?
    abort("schema_error: legacy Agent reference must match by name") unless reference["matched_by"] == "name"
    current_scope = %w[active backlog].include?(reference.fetch("scope"))
    abort("schema_error: current legacy reference must require migration") if current_scope && !migration
  elsif state == "alias"
    abort("schema_error: alias Agent reference requires target and resolved_agent") if target.to_s.empty? || resolved.to_s.empty?
    abort("schema_error: alias Agent reference must match by ID or alias") unless %w[id alias].include?(reference["matched_by"])
    abort("schema_error: alias target_agent_id does not match resolved_agent_id") if !target_id.to_s.empty? && target_id != resolved_id
    current_scope = %w[active backlog].include?(reference.fetch("scope"))
    abort("schema_error: current alias reference must require migration") if current_scope && !migration
  elsif state == "mismatch"
    abort("schema_error: mismatched Agent reference requires both ID and name") if target.to_s.empty? || target_id.to_s.empty?
    abort("schema_error: mismatched Agent reference must match by ID") unless reference["matched_by"] == "id"
    abort("schema_error: mismatched Agent reference must not resolve") if resolved || resolved_id || migration
  elsif state == "unassigned"
    abort("schema_error: unassigned Agent reference must not contain identity values") if target || target_id || resolved || resolved_id || migration
  else
    abort("schema_error: unresolved or ambiguous Agent reference requires an ID or name") if target.to_s.empty? && target_id.to_s.empty?
    abort("schema_error: unresolved or ambiguous Agent reference must not contain resolved_agent") if resolved || resolved_id || migration
  end

  next if %w[resolved unassigned].include?(state)
  historical_reference = reference.fetch("scope") == "archive"
  next if historical_reference && %w[legacy alias].include?(state)
  expected_level = if %w[legacy alias].include?(state)
                     "warning"
                   elsif historical_reference
                     "warning"
                   else
                     "error"
                   end
  matched = issues.any? do |issue|
    issue.fetch("level") == expected_level && issue["task_id"] == reference.fetch("task_id") &&
      (issue["agent"] == target || issue["agent_id"] == target_id)
  end
  abort("schema_error: Agent reference issue missing for #{reference.fetch("task_id")}") unless matched
end

agents.each do |agent|
  expected = references.count do |reference|
    %w[active backlog].include?(reference.fetch("scope")) && reference["resolved_agent"] == agent.fetch("name")
  end
  abort("schema_error: Agent current_reference_count mismatch for #{agent.fetch("name")}") unless agent.fetch("current_reference_count") == expected
end
puts "ok: Agent identity audit semantics"

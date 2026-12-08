# frozen_string_literal: false

# Extracted from bin/aiops (aiops validate workflow catalog).
# Arguments are passed positionally by bin/aiops.

require "json"

path = ARGV[0]
catalog = JSON.parse(File.read(path))
abort("schema_error: catalog must be an object") unless catalog.is_a?(Hash)
id_pattern = /\A[a-z][a-z0-9_\/-]*\z/
allowed_top_level = %w[schema version default_workflow generated_from workflows]
extra_top_level = catalog.keys - allowed_top_level
abort("schema_error: unknown top-level keys #{extra_top_level.join(", ")}") unless extra_top_level.empty?
abort("schema_error: schema must be aiops.workflow_catalog.v1") unless catalog["schema"] == "aiops.workflow_catalog.v1"
abort("schema_error: version must be a non-empty string") unless catalog["version"].is_a?(String) && !catalog["version"].empty?
if catalog.key?("generated_from")
  generated_from = catalog["generated_from"]
  abort("schema_error: generated_from must be an array") unless generated_from.is_a?(Array)
  abort("schema_error: generated_from must contain strings") unless generated_from.all? { |item| item.is_a?(String) && !item.empty? }
  abort("schema_error: generated_from must be unique") unless generated_from.uniq.length == generated_from.length
end
workflows = catalog["workflows"]
abort("schema_error: workflows must be an object") unless workflows.is_a?(Hash) && !workflows.empty?
default_workflow = catalog["default_workflow"]
abort("schema_error: default_workflow must be a string") unless default_workflow.is_a?(String) && !default_workflow.empty?
abort("schema_error: default_workflow pattern invalid #{default_workflow}") unless default_workflow.match?(id_pattern)
abort("schema_error: default_workflow missing") unless workflows.key?(default_workflow)

allowed_publish = %w[not_required optional recommended required]
allowed_statuses = %w[
  proposed scoped approved in_progress verification_ready
  verification_in_progress verification_passed completion_review done
  blocked rework_requested cancelled
]
allowed_roles = [
  nil, "Direction Role", "Lead Role", "Execution Role", "Verification Role",
  "Completion Role", "Release Role", "Ops Governance Role", "Product Owner", "any"
]

def resolve_workflow(workflows, workflow_id, seen = [])
  abort("schema_error: circular workflow inheritance #{workflow_id}") if seen.include?(workflow_id)
  entry = workflows[workflow_id]
  abort("schema_error: missing inherited workflow #{workflow_id}") unless entry.is_a?(Hash)
  if entry["inherits"]
    parent = resolve_workflow(workflows, entry["inherits"], seen + [workflow_id])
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

workflows.each do |workflow_id, entry|
  abort("schema_error: workflow id pattern invalid #{workflow_id}") unless workflow_id.match?(id_pattern)
  abort("schema_error: workflow #{workflow_id} must be an object") unless entry.is_a?(Hash)
  workflow_keys = %w[label description inherits default_profile statuses transitions]
  extra_workflow_keys = entry.keys - workflow_keys
  abort("schema_error: workflow #{workflow_id} unknown keys #{extra_workflow_keys.join(", ")}") unless extra_workflow_keys.empty?
  abort("schema_error: workflow #{workflow_id} label missing") unless entry["label"].is_a?(String) && !entry["label"].empty?
  abort("schema_error: workflow #{workflow_id} description missing") unless entry["description"].is_a?(String) && !entry["description"].empty?
  if entry.key?("default_profile")
    abort("schema_error: workflow #{workflow_id} default_profile invalid") unless %w[light standard strict].include?(entry["default_profile"])
  end
  if entry.key?("inherits")
    abort("schema_error: workflow #{workflow_id} inherits must be string or null") unless entry["inherits"].nil? || entry["inherits"].is_a?(String)
    abort("schema_error: workflow #{workflow_id} inherits pattern invalid #{entry["inherits"]}") if entry["inherits"].is_a?(String) && !entry["inherits"].match?(id_pattern)
    abort("schema_error: workflow #{workflow_id} inherits missing workflow #{entry["inherits"]}") if entry["inherits"].is_a?(String) && !workflows.key?(entry["inherits"])
  else
    abort("schema_error: workflow #{workflow_id} statuses missing") unless entry["statuses"].is_a?(Hash) && !entry["statuses"].empty?
    abort("schema_error: workflow #{workflow_id} transitions missing") unless entry["transitions"].is_a?(Array) && !entry["transitions"].empty?
  end
  if entry.key?("statuses")
    abort("schema_error: workflow #{workflow_id} statuses must be an object") unless entry["statuses"].is_a?(Hash)
  end
  if entry.key?("transitions")
    abort("schema_error: workflow #{workflow_id} transitions must be an array") unless entry["transitions"].is_a?(Array)
  end
  resolved = resolve_workflow(workflows, workflow_id)
  statuses = resolved["statuses"]
  transitions = resolved["transitions"]
  abort("schema_error: workflow #{workflow_id} statuses missing") unless statuses.is_a?(Hash) && !statuses.empty?
  abort("schema_error: workflow #{workflow_id} transitions missing") unless transitions.is_a?(Array) && !transitions.empty?

  statuses.each do |status, meta|
    abort("schema_error: invalid status #{workflow_id}.#{status}") unless allowed_statuses.include?(status)
    abort("schema_error: #{workflow_id}.#{status} must be an object") unless meta.is_a?(Hash)
    status_keys = %w[checkpoint canonical_publish meaning]
    extra_status_keys = meta.keys - status_keys
    abort("schema_error: #{workflow_id}.#{status} unknown keys #{extra_status_keys.join(", ")}") unless extra_status_keys.empty?
    abort("schema_error: #{workflow_id}.#{status} checkpoint must be boolean") unless meta["checkpoint"] == true || meta["checkpoint"] == false
    abort("schema_error: #{workflow_id}.#{status} canonical_publish invalid") unless meta["canonical_publish"].is_a?(String) && allowed_publish.include?(meta["canonical_publish"])
    abort("schema_error: #{workflow_id}.#{status} meaning missing") unless meta["meaning"].is_a?(String) && !meta["meaning"].empty?
  end

  transitions.each do |transition|
    abort("schema_error: transition must be an object #{workflow_id}") unless transition.is_a?(Hash)
    transition_keys = %w[from to allowed_roles next_role profiles]
    extra_transition_keys = transition.keys - transition_keys
    abort("schema_error: transition unknown keys #{workflow_id}: #{extra_transition_keys.join(", ")}") unless extra_transition_keys.empty?
    from = transition["from"]
    to = transition["to"]
    roles = transition["allowed_roles"]
    abort("schema_error: transition from missing #{workflow_id}") unless from.is_a?(String) && !from.empty?
    abort("schema_error: transition to missing #{workflow_id}") unless to.is_a?(String) && !to.empty?
    abort("schema_error: transition from invalid #{workflow_id}: #{from}") unless statuses.key?(from)
    abort("schema_error: transition to invalid #{workflow_id}: #{to}") unless statuses.key?(to)
    abort("schema_error: transition roles missing #{workflow_id}: #{from}->#{to}") unless roles.is_a?(Array) && !roles.empty?
    abort("schema_error: transition roles must be unique #{workflow_id}: #{from}->#{to}") unless roles.uniq.length == roles.length
    roles.each do |role|
      abort("schema_error: transition role invalid #{workflow_id}: #{role}") unless allowed_roles.include?(role)
    end
    next_role = transition["next_role"]
    abort("schema_error: next_role invalid #{workflow_id}: #{next_role}") unless allowed_roles.include?(next_role)
    if transition.key?("profiles")
      profiles = transition["profiles"]
      abort("schema_error: transition profiles missing #{workflow_id}: #{from}->#{to}") unless profiles.is_a?(Array) && !profiles.empty?
      abort("schema_error: transition profiles invalid #{workflow_id}: #{from}->#{to}") unless profiles.all? { |profile| %w[light standard strict].include?(profile) }
      abort("schema_error: transition profiles must be unique #{workflow_id}: #{from}->#{to}") unless profiles.uniq.length == profiles.length
    end
  end
end

puts "ok: schema"
puts "ok: workflows #{workflows.keys.sort.join(", ")}"
puts "ok: checkpoint metadata"

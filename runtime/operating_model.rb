# frozen_string_literal: true

# Settings read from .ai_project/operating_model.md by the lifecycle engine
# and the orchestrator, and the workflow shortcut that depends on them.
#
#   OperatingModel.value(target, key)  -> the setting, or nil
#   OperatingModel.catalog(target)     -> the workflow catalog (project copy first)
#   OperatingModel.resolve_workflow(catalog, id)
#   OperatingModel.skip_scoped?(target, workflow, risk_profile)
#
# The reader is lenient: a model without front matter (older table style or
# key: value lines) is read line by line, and a broken file reads as unset,
# so a bad operating model never stops a Task transition by itself.

require "json"
require_relative "front_matter"

module OperatingModel
  SKIP_SCOPED_POLICY = "skip_scoped_for_simple_tasks"

  module_function

  def value(target, key)
    path = File.join(target, ".ai_project", "operating_model.md")
    return nil unless File.file?(path)

    text = File.read(path, encoding: "UTF-8")
    data = FrontMatter.data(text)
    return data[key] if data

    text.each_line do |line|
      if line.include?("|")
        cells = line.split("|").map { |cell| cell.strip.gsub(/\A`|`\z/, "") }
        return cells[2] if cells.length >= 4 && cells[1] == key && !cells[2].empty?
      elsif (match = line.match(/\A\s*#{Regexp.escape(key)}:\s*(.+?)\s*\z/))
        return match[1].gsub(/\A`|`\z/, "")
      end
    end
    nil
  rescue ArgumentError, SystemCallError
    nil
  end

  def catalog(target)
    project_copy = File.join(target, ".ai", "runtime", "workflows.json")
    path = File.file?(project_copy) ? project_copy : File.join(__dir__, "workflows.json")
    JSON.parse(File.read(path))
  end

  def resolve_workflow(catalog, workflow_id, seen = [])
    return {} if workflow_id.nil? || seen.include?(workflow_id)

    workflows = catalog.fetch("workflows", {})
    entry = workflows[workflow_id] || workflows[catalog["default_workflow"]] || {}
    return entry unless entry["inherits"]

    parent = resolve_workflow(catalog, entry["inherits"], seen + [workflow_id])
    parent.merge(entry) do |key, parent_value, child_value|
      key == "statuses" ? parent_value.merge(child_value || {}) : (child_value.nil? ? parent_value : child_value)
    end
  end

  # workflow_policy skip_scoped_for_simple_tasks lets a simple (light risk
  # profile) Task go from proposed straight to approved when its workflow
  # has that transition. Approval rules still apply to entering approved.
  def skip_scoped?(target, workflow, risk_profile)
    return false unless risk_profile.is_a?(Hash) && risk_profile["selected_profile"] == "light"
    return false unless value(target, "workflow_policy").to_s.strip == SKIP_SCOPED_POLICY

    Array(workflow["transitions"]).any? { |entry| entry["from"] == "proposed" && entry["to"] == "approved" }
  end
end

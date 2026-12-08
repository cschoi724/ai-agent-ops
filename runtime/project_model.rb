# frozen_string_literal: false

# Shared readers for the project commands (runtime/project_snapshot.rb,
# project_inspect.rb, project_context.rb, project_health.rb). Each script
# does `include ProjectModel` at the top level so the helpers are called
# the same way they were when the code lived inline in bin/aiops. A script
# that needs a different rule defines its own method of the same name,
# which takes precedence over the included one.

require "date"
require "find"
require "open3"
require "yaml"
require_relative "front_matter"

module ProjectModel
  def scalar_string(value)
    return nil unless value.is_a?(String) || value.is_a?(Integer) || value.is_a?(Float) || value == true || value == false
    string = value.to_s.strip
    if string.length >= 2
      quote_pairs = { 34.chr => 34.chr, 39.chr => 39.chr, 96.chr => 96.chr }
      first = string[0]
      string = string[1...-1].strip if quote_pairs[first] == string[-1]
    end
    string
  end

  def front_matter(path)
    return {} unless File.file?(path)
    FrontMatter.data(File.read(path, encoding: "UTF-8")) || {}
  end

  def legacy_field(path, key)
    return nil unless File.file?(path)
    File.foreach(path) do |line|
      if line =~ /^[[:space:]]*#{Regexp.escape(key)}:[[:space:]]*(.*)$/
        value = Regexp.last_match(1).strip
        return nil if value.empty?
        return value.gsub(/\A`|`\z/, "")
      end
    end
    nil
  end

  def table_value(path, key)
    return nil unless File.file?(path)
    File.foreach(path) do |line|
      next unless line.include?("|")
      cells = line.split("|").map { |cell| cell.strip.gsub(/\A`|`\z/, "") }
      next unless cells.length >= 4
      return cells[2] if cells[1] == key && !cells[2].empty?
    end
    nil
  end

  def value_from(data, path, key)
    value = data[key]
    value = legacy_field(path, key) || table_value(path, key) if value.nil? || value == ""
    return nil if value.nil?
    value = scalar_string(value)
    return nil if value.nil?
    return nil if value.empty?
    return nil if %w[null unresolved pending_decision {{CANONICAL_STATUS_REF}}].include?(value)
    value
  end

  def list(value)
    case value
    when Array then value.compact.map(&:to_s).reject(&:empty?)
    when nil then []
    else value.to_s.split(",").map(&:strip).reject(&:empty?)
    end
  end

  def git(target, *args)
    stdout, _stderr, status = Open3.capture3("git", "-C", target, *args)
    return nil unless status.success?
    stdout.strip
  end

  def git_tracked?(target, path)
    _stdout, _stderr, status = Open3.capture3("git", "-C", target, "ls-files", "--error-unmatch", path)
    status.success?
  end

  def files_under(path)
    return [] unless Dir.exist?(path)
    files = []
    Find.find(path) do |entry|
      files << entry if File.file?(entry) && File.basename(entry).end_with?(".md")
    end
    files.sort
  end

  def core_source(ai_path)
    if File.symlink?(ai_path)
      link = File.readlink(ai_path)
      if link.include?("homebrew") || link.include?("/Cellar/") || link.include?("/opt/ai-agent-ops")
        "homebrew"
      else
        "symlink"
      end
    elsif Dir.exist?(ai_path)
      "project_local_copy"
    else
      "missing"
    end
  end

  def runtime_status_ref(path)
    data = {}
    return data unless File.file?(path)
    File.foreach(path) do |line|
      key, value = line.split(":", 2)
      next unless key && value
      data[key.strip] = value.strip
    end
    data
  end

  def normalize(value)
    case value
    when Hash
      value.each_with_object({}) { |(key, item), out| out[key.to_s] = normalize(item) }
    when Array
      value.map { |item| normalize(item) }
    when Date, Time
      value.to_s
    else
      value
    end
  end

  def conditional_project_file_required?(file_name, project)
    case file_name
    when "branch_pr_strategy.md"
      value = project["branch_pr"].to_s
      !value.empty? && !%w[null unresolved pending pending_decision none unknown].include?(value)
    when "workflow_overrides.md"
      project["workflow_policy"].to_s == "custom" ||
        project["workflow_override"].to_s == "true" ||
        project["workflow_overrides"].to_s == "true"
    when "ops_migration_plan.md"
      bootstrap_mode = project["bootstrap_mode"].to_s
      bootstrap_mode == "migrated" || bootstrap_mode.include?("migration")
    else
      true
    end
  end

  def conditional_project_file_reason(file_name, project)
    case file_name
    when "branch_pr_strategy.md"
      "branch_pr #{project["branch_pr"] || "pending_decision"}"
    when "workflow_overrides.md"
      "workflow_policy #{project["workflow_policy"] || "unknown"}"
    when "ops_migration_plan.md"
      "bootstrap_mode #{project["bootstrap_mode"] || "unknown"}"
    else
      "conditional project file"
    end
  end
end

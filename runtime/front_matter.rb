# frozen_string_literal: true

# One reader for the YAML front matter of AI Ops documents (Tasks, the Agent
# Registry, the operating model, handoffs, history records).
#
#   FrontMatter.split(text, label)  -> [data, body]; raises FrontMatter::Error
#   FrontMatter.read(path, label)   -> [data, body]; raises FrontMatter::Error
#   FrontMatter.data(text)          -> data or nil (missing or broken)
#   FrontMatter.problem(text)       -> nil, or why the front matter is unusable
#
# Use split/read where a wrong value must stop the command (state changes)
# and data where a broken file should not stop a listing; callers that skip
# broken files should report them (aiops doctor lists broken Task files).

require "date"
require "yaml"

module FrontMatter
  class Error < StandardError; end

  PERMITTED_CLASSES = [Date, Time, Symbol].freeze

  module_function

  # CRLF files and spaces after the opening marker are accepted; the body
  # comes back with LF line endings.
  def split(text, label)
    text = text.gsub("\r\n", "\n")
    raise Error, "YAML front matter required: #{label}" unless text.match?(/\A---[ \t]*\n/)

    lines = text.lines
    closing = lines[1..-1].find_index { |line| line.strip == "---" }
    raise Error, "YAML front matter closing marker missing: #{label}" unless closing

    closing += 1
    data = begin
      YAML.safe_load(lines[1...closing].join, permitted_classes: PERMITTED_CLASSES, aliases: true)
    rescue Psych::Exception => e
      raise Error, "YAML front matter is not valid in #{label}: #{e.message.lines.first.to_s.strip}"
    end
    raise Error, "front matter must be an object: #{label}" unless data.is_a?(Hash)

    [data, lines[(closing + 1)..-1].to_a.join]
  end

  def read(path, label = path)
    split(File.read(path, encoding: "UTF-8"), label)
  end

  def data(text)
    split(text, "document").first
  rescue Error, ArgumentError
    nil
  end

  def problem(text)
    split(text, "document")
    nil
  rescue Error => e
    e.message.sub(/:? ?document\z/, "").sub(" in document", "")
  rescue ArgumentError => e
    e.message
  end
end

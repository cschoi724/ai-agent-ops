# frozen_string_literal: false

# Extracted from bin/aiops (aiops validate schema).
# Arguments are passed positionally by bin/aiops.

require "json"

def read_json(path, label)
  JSON.parse(File.read(path))
rescue JSON::ParserError => error
  warn "schema_error: invalid JSON in #{label} #{path}: #{error.message}"
  exit 1
rescue SystemCallError => error
  warn "schema_error: cannot read #{label} #{path}: #{error.message}"
  exit 1
end

data = read_json(ARGV[0], "input")
schema = read_json(ARGV[1], "schema")
errors = []

def valid_type?(value, type)
  case type
  when "object" then value.is_a?(Hash)
  when "array" then value.is_a?(Array)
  when "string" then value.is_a?(String)
  when "integer" then value.is_a?(Integer)
  when "number" then value.is_a?(Numeric)
  when "boolean" then value == true || value == false
  when "null" then value.nil?
  else true
  end
end

def validate_schema(value, schema, path, errors)
  return unless schema.is_a?(Hash)

  if schema.key?("$ref")
    prefix = "#/$defs/"
    reference = schema["$ref"].to_s
    unless reference.start_with?(prefix) && $schema_defs.key?(reference.delete_prefix(prefix))
      errors << "#{path}: unresolved schema reference #{reference.inspect}"
      return
    end
    validate_schema(value, $schema_defs.fetch(reference.delete_prefix(prefix)), path, errors)
    return
  end

  if schema["allOf"].is_a?(Array)
    schema["allOf"].each { |candidate| validate_schema(value, candidate, path, errors) }
  end

  if schema["anyOf"].is_a?(Array)
    matched = schema["anyOf"].any? do |candidate|
      candidate_errors = []
      validate_schema(value, candidate, path, candidate_errors)
      candidate_errors.empty?
    end
    errors << "#{path}: did not match anyOf" unless matched
  end

  if schema["oneOf"].is_a?(Array)
    matches = schema["oneOf"].count do |candidate|
      candidate_errors = []
      validate_schema(value, candidate, path, candidate_errors)
      candidate_errors.empty?
    end
    errors << "#{path}: expected exactly one matching oneOf schema, got #{matches}" unless matches == 1
  end

  if schema.key?("const") && value != schema["const"]
    errors << "#{path}: expected const #{schema["const"].inspect}, got #{value.inspect}"
  end

  if schema.key?("enum") && !schema["enum"].include?(value)
    errors << "#{path}: expected one of #{schema["enum"].inspect}, got #{value.inspect}"
  end

  if schema.key?("type")
    types = Array(schema["type"])
    unless types.any? { |type| valid_type?(value, type) }
      errors << "#{path}: expected type #{types.join("|")}, got #{value.class}"
      return
    end
  end

  if value.is_a?(String) && schema.key?("minLength") && value.length < schema["minLength"].to_i
    errors << "#{path}: shorter than minLength #{schema["minLength"]}"
  end

  if value.is_a?(String) && schema.key?("maxLength") && value.length > schema["maxLength"].to_i
    errors << "#{path}: longer than maxLength #{schema["maxLength"]}"
  end

  if value.is_a?(String) && schema.key?("pattern") && !value.match?(Regexp.new(schema["pattern"]))
    errors << "#{path}: pattern mismatch"
  end

  if value.is_a?(Numeric) && schema.key?("minimum") && value < schema["minimum"]
    errors << "#{path}: smaller than minimum #{schema["minimum"]}"
  end

  if value.is_a?(Numeric) && schema.key?("maximum") && value > schema["maximum"]
    errors << "#{path}: greater than maximum #{schema["maximum"]}"
  end

  if value.is_a?(Array)
    if schema.key?("minItems") && value.length < schema["minItems"].to_i
      errors << "#{path}: fewer than minItems #{schema["minItems"]}"
    end
    if schema.key?("maxItems") && value.length > schema["maxItems"].to_i
      errors << "#{path}: more than maxItems #{schema["maxItems"]}"
    end
    if schema["uniqueItems"] && value.uniq.length != value.length
      errors << "#{path}: array items must be unique"
    end
    if schema["items"].is_a?(Hash)
      value.each_with_index do |item, index|
        validate_schema(item, schema["items"], "#{path}[#{index}]", errors)
      end
    end
  end

  if value.is_a?(Hash)
    if schema.key?("minProperties") && value.length < schema["minProperties"].to_i
      errors << "#{path}: fewer than minProperties #{schema["minProperties"]}"
    end
    if schema.key?("maxProperties") && value.length > schema["maxProperties"].to_i
      errors << "#{path}: more than maxProperties #{schema["maxProperties"]}"
    end
    if schema["propertyNames"].is_a?(Hash)
      value.each_key do |key|
        validate_schema(key, schema["propertyNames"], "#{path}.#{key}", errors)
      end
    end

    Array(schema["required"]).each do |key|
      errors << "#{path}.#{key}: required property missing" unless value.key?(key)
    end

    properties = schema["properties"].is_a?(Hash) ? schema["properties"] : {}
    properties.each do |key, child_schema|
      validate_schema(value[key], child_schema, "#{path}.#{key}", errors) if value.key?(key)
    end

    additional = schema.fetch("additionalProperties", true)
    extra_keys = value.keys - properties.keys
    if additional == false && !extra_keys.empty?
      errors << "#{path}: unknown properties #{extra_keys.join(", ")}"
    elsif additional.is_a?(Hash)
      extra_keys.each do |key|
        validate_schema(value[key], additional, "#{path}.#{key}", errors)
      end
    end
  end
end

$schema_defs = schema["$defs"].is_a?(Hash) ? schema["$defs"] : {}
validate_schema(data, schema, "$", errors)
abort("schema_error:\n" + errors.join("\n")) unless errors.empty?
puts "ok: schema"

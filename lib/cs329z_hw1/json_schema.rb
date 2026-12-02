# frozen_string_literal: true

module Cs329zHw1
  module JsonSchema
    module_function

    def validate(instance, schema)
      return nil unless schema.is_a?(Hash)

      type = schema["type"]
      if type
        ok = case type
             when "object" then instance.is_a?(Hash)
             when "array" then instance.is_a?(Array)
             when "string" then instance.is_a?(String)
             when "integer" then instance.is_a?(Integer)
             when "number" then instance.is_a?(Numeric) && !instance.is_a?(TrueClass) && !instance.is_a?(FalseClass)
             when "boolean" then instance == true || instance == false
             when "null" then instance.nil?
             else true
             end
        return "expected #{type}, got #{json_type(instance)}" unless ok
      end

      if schema.key?("enum") && !schema["enum"].any? { |v| same_json?(v, instance) }
        return "expected one of #{schema['enum'].inspect}"
      end

      if instance.is_a?(String)
        if schema["pattern"]
          begin
            return "does not match pattern #{schema['pattern'].inspect}" unless Regexp.new(schema["pattern"]).match?(instance)
          rescue RegexpError
            return "invalid pattern in schema"
          end
        end
        return "shorter than minLength" if schema["minLength"] && instance.length < schema["minLength"]
        return "longer than maxLength" if schema["maxLength"] && instance.length > schema["maxLength"]
      end

      if instance.is_a?(Numeric) && !instance.is_a?(TrueClass) && !instance.is_a?(FalseClass)
        return "less than minimum" if schema.key?("minimum") && instance < schema["minimum"]
        return "greater than maximum" if schema.key?("maximum") && instance > schema["maximum"]
        return "less than exclusiveMinimum" if schema.key?("exclusiveMinimum") && instance <= schema["exclusiveMinimum"]
        return "greater than exclusiveMaximum" if schema.key?("exclusiveMaximum") && instance >= schema["exclusiveMaximum"]
      end

      if instance.is_a?(Array)
        if schema["items"].is_a?(Hash)
          instance.each_with_index do |item, index|
            error = validate(item, schema["items"])
            return "item #{index}: #{error}" if error
          end
        end
        return "fewer items than minItems" if schema["minItems"] && instance.length < schema["minItems"]
        return "more items than maxItems" if schema["maxItems"] && instance.length > schema["maxItems"]
      end

      if instance.is_a?(Hash)
        properties = schema["properties"] || {}
        Array(schema["required"]).each do |key|
          return "missing required property #{key.inspect}" unless instance.key?(key)
        end
        if schema["additionalProperties"] == false
          extra = instance.keys - properties.keys
          return "unexpected property#{extra.length == 1 ? '' : 's'} #{extra.inspect}" unless extra.empty?
        end
        properties.each do |key, subschema|
          next unless instance.key?(key)

          error = validate(instance[key], subschema)
          return "property #{key.inspect}: #{error}" if error
        end
        if schema["additionalProperties"].is_a?(Hash)
          (instance.keys - properties.keys).each do |key|
            error = validate(instance[key], schema["additionalProperties"])
            return "additional property #{key.inspect}: #{error}" if error
          end
        end
      end

      Array(schema["allOf"]).each do |subschema|
        error = validate(instance, subschema)
        return error if error
      end
      if schema["anyOf"].is_a?(Array)
        return "does not match any allowed schema" unless schema["anyOf"].any? { |s| validate(instance, s).nil? }
      end
      if schema["oneOf"].is_a?(Array)
        return "does not match exactly one allowed schema" unless schema["oneOf"].count { |s| validate(instance, s).nil? } == 1
      end
      nil
    end

    def same_json?(a, b)
      return false unless json_type(a) == json_type(b)

      a == b
    end

    def json_type(value)
      case value
      when Hash then "object"
      when Array then "array"
      when String then "string"
      when Integer then "integer"
      when Numeric then "number"
      when TrueClass, FalseClass then "boolean"
      when NilClass then "null"
      else value.class.name
      end
    end
  end
end

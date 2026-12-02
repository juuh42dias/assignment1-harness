# frozen_string_literal: true

module Cs329zHw1
  module Agent
    class Registry
      def initialize(tools)
        @tools = tools.dup
        @by_name = {}
        tools.each { |tool| @by_name[tool.name] = tool }
      end

      def schemas
        @tools.map do |tool|
          {
            "name" => tool.name,
            "description" => tool.description,
            "parameters" => Marshal.load(Marshal.dump(tool.parameters))
          }
        end
      end

      def validate(name, args)
        tool = @by_name[name]
        return ToolResult.new(status: "unknown_tool", content: "Unknown tool #{name.inspect}. Registered tools: #{@tools.map(&:name).join(', ')}") if tool.nil?

        args = {} if args.nil?
        unless args.is_a?(Hash)
          return ToolResult.new(status: "invalid_args", content: "Arguments for #{name} must be an object.")
        end

        error = JsonSchema.validate(stringify_keys(args), tool.parameters)
        return ToolResult.new(status: "invalid_args", content: "Invalid arguments for #{name}: #{error}") if error

        nil
      rescue StandardError => e
        ToolResult.new(status: "invalid_args", content: "Invalid arguments for #{name}: #{e.message}")
      end

      def execute(name, args)
        checked = validate(name, args)
        return checked if checked

        tool = @by_name[name]
        args = {} if args.nil?
        kwargs = args.each_with_object({}) { |(key, value), out| out[key.to_sym] = value }
        value = tool.fn.call(**kwargs)
        if value.is_a?(ToolResult)
          value
        else
          ToolResult.new(status: "ok", content: value.to_s)
        end
      rescue StandardError => e
        ToolResult.new(status: "tool_error", content: "#{e.class}: #{e.message}")
      end

      def [](name)
        @by_name[name]
      end

      def read_only?(name)
        tool = @by_name[name]
        tool && tool.read_only
      end

      private

      def stringify_keys(value)
        case value
        when Hash
          value.each_with_object({}) { |(key, item), out| out[key.to_s] = stringify_keys(item) }
        when Array
          value.map { |item| stringify_keys(item) }
        else
          value
        end
      end
    end
  end
end

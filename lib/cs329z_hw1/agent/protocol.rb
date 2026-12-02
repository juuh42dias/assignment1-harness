# frozen_string_literal: true

require "json"

module Cs329zHw1
  module Agent
    START = "<tool_call>"
    FINISH = "</tool_call>"

    module Protocol
      module_function

      def format_tool_call(text, call)
        body = JSON.generate("name" => call.name, "args" => call.args)
        prefix = text.to_s.strip
        [prefix, "#{START}\n#{body}\n#{FINISH}"].reject(&:empty?).join("\n\n")
      end

      def parse_response(text)
        reply = text.to_s
        start_at = reply.index(START)
        return ParsedResponse.new(text: reply.strip, tool_call: nil, error: nil) if start_at.nil?

        json_start = start_at + START.length
        json_end = matching_json_end(reply, json_start)
        if json_end.nil?
          return ParsedResponse.new(text: reply.strip, tool_call: nil, error: "The tool call is cut off before its arguments are complete.")
        end

        candidate = reply[json_start...json_end].strip
        parsed = begin
          JSON.parse(candidate)
        rescue JSON::ParserError => e
          return ParsedResponse.new(text: reply.strip, tool_call: nil, error: "The tool call is not valid JSON: #{e.message}")
        end

        unless parsed.is_a?(Hash) && parsed["name"].is_a?(String) && !parsed["name"].empty?
          return ParsedResponse.new(text: reply.strip, tool_call: nil, error: "The tool call needs a non-empty string name.")
        end
        args = parsed["args"]
        args = {} if args.nil?
        unless args.is_a?(Hash)
          return ParsedResponse.new(text: reply.strip, tool_call: nil, error: "The tool call args must be an object.")
        end

        finish_at = reply.index(FINISH, json_end)
        if finish_at.nil?
          after = reply[json_end..].to_s
          unless after.strip.empty?
            return ParsedResponse.new(text: reply.strip, tool_call: nil,
                                      error: "Unexpected text after the tool call arguments.")
          end
          without_call = reply[0...start_at].strip
        else
          between = reply[json_end...finish_at]
          unless between.strip.empty?
            return ParsedResponse.new(text: reply.strip, tool_call: nil,
                                      error: "Unexpected text between the tool call arguments and the closing marker.")
          end
          without_call = (reply[0...start_at] + reply[(finish_at + FINISH.length)..].to_s).strip
        end

        if without_call.include?(START)
          return ParsedResponse.new(text: without_call, tool_call: nil,
                                    error: "The reply contains more than one tool call.")
        end

        ParsedResponse.new(text: without_call, tool_call: ToolCall.new(parsed["name"], args), error: nil)
      rescue StandardError => e
        ParsedResponse.new(text: text.to_s.strip, tool_call: nil, error: "Could not parse the reply: #{e.message}")
      end

      def matching_json_end(text, index)
        i = index
        i += 1 while i < text.length && text[i].match?(/\s/)
        return nil unless text[i] == "{"

        depth = 0
        in_string = false
        escaped = false
        while i < text.length
          c = text[i]
          if in_string
            if escaped
              escaped = false
            elsif c == "\\"
              escaped = true
            elsif c == '"'
              in_string = false
            end
          else
            case c
            when '"'
              in_string = true
            when "{"
              depth += 1
            when "}"
              depth -= 1
              return i + 1 if depth.zero?
            end
          end
          i += 1
        end
        nil
      end

      def render_tools(schemas)
        lines = [
          "You can call tools. To call one, reply with a short note (optional) and exactly one block in this format:",
          START,
          '{"name": "tool_name", "args": {"argument": "value"}}',
          FINISH,
          "",
          "The args object must satisfy the tool's JSON Schema. Do not write more than one tool call in a reply.",
          "The tools are:",
          ""
        ]
        schemas.each do |schema|
          lines << "## #{schema['name']}"
          lines << schema["description"].to_s
          lines << "Parameters: #{JSON.generate(schema['parameters'] || {})}"
          lines << ""
        end
        lines.join("\n")
      end
    end
  end
end

# frozen_string_literal: true

require "json"

module Cs329zHw1
  module Agent
    class Session
      DEFAULT_MAX_TURNS = 20
      DEFAULT_TOKEN_BUDGET = 400_000
      DEFAULT_CONTEXT_BUDGET = 16_000
      MAX_RESULT_CHARS = 12_000
      SUMMARY_INPUT_CHARS = 16_000

      attr_reader :transcript

      def initialize(lm, tools, config)
        @lm = lm
        @config = config
        @mode = (config.mode || "auto").to_s
        @context_budget = (config.context_budget || DEFAULT_CONTEXT_BUDGET).to_i
        @max_turns = (config.max_turns || DEFAULT_MAX_TURNS).to_i
        @token_budget = (config.token_budget || DEFAULT_TOKEN_BUDGET).to_i
        @deny_patterns = Array(config.deny_rules).map { |source| Regexp.new(source) }
        toolset = Tools.new(config, lm)
        specs = tools.nil? ? toolset.cardinal : toolset.explicit(tools)
        @registry = Registry.new(specs)
        @system_prompt = build_system_prompt
        @transcript = []
        @summary = nil
        @summary_through = 0
      end

      def set_mode(mode)
        @mode = mode.to_s
      end

      def send(message)
        @transcript << { "type" => "user", "content" => message.to_s }
        calls = 0
        spent = 0
        malformed = 0
        last_text = ""

        loop do
          if calls >= @max_turns
            return finish("Stopped after reaching the maximum number of model turns.", StopReason::MAX_TURNS)
          end
          if spent >= @token_budget
            return finish("Stopped after reaching the token budget.", StopReason::TOKEN_BUDGET)
          end

          pending = @config.user&.pending_message
          @transcript << { "type" => "user", "content" => pending.to_s } unless pending.nil?

          messages = build_messages
          truncated = false
          raw = begin
            @lm.call(messages).to_s
          rescue OutputTruncated
            truncated = true
            "[output truncated by the provider]"
          end
          calls += 1
          spent += Tokens.count_message_tokens(messages) + Tokens.count_tokens(raw)

          parsed = Protocol.parse_response(raw)
          if truncated
            append_assistant(raw) unless raw.strip.empty?
            append_error("The model output was cut off at max_tokens. Reply more briefly with one valid tool call or a final answer.")
            malformed += 1
            return finish("Stopped after three malformed replies.", StopReason::MALFORMED) if malformed >= 3

            next
          end

          unless parsed.error.nil?
            append_assistant(raw) unless raw.strip.empty?
            append_error("#{parsed.error} Reply with either one valid tool call in the required format or a final answer.")
            malformed += 1
            return finish("Stopped after three malformed replies.", StopReason::MALFORMED) if malformed >= 3

            next
          end

          if parsed.tool_call.nil?
            append_assistant(raw)
            last_text = raw.strip
            last_text = "I could not produce a final answer." if last_text.empty?
            return finish(last_text, StopReason::DONE)
          end

          append_assistant(raw) unless raw.strip.empty?
          call = parsed.tool_call
          @transcript << { "type" => "tool_call", "name" => call.name, "args" => call.args }
          result = dispatch(call)
          result = ToolResult.new(status: result.status, content: clamp_result(result.content))
          @transcript << {
            "type" => "tool_result",
            "name" => call.name,
            "status" => result.status,
            "content" => result.content
          }
          if %w[unknown_tool invalid_args].include?(result.status)
            malformed += 1
            return finish("Stopped after three malformed replies.", StopReason::MALFORMED) if malformed >= 3
          else
            malformed = 0
          end
        end
      end

      private

      def dispatch(call)
        if call.name == "run_terminal" && call.args.is_a?(Hash)
          denied = denial_reason(call.args["cmd"].to_s)
          return ToolResult.new(status: "denied", content: denied) if denied
        end

        invalid = @registry.validate(call.name, call.args)
        return invalid if invalid

        if @mode == "confirm" && !@registry.read_only?(call.name) && @config.user
          approval = @config.user.approve(call)
          unless approval.approved
            reason = approval.reason.to_s
            reason = "The user declined this action." if reason.empty?
            return ToolResult.new(status: "denied", content: reason)
          end
        end

        @registry.execute(call.name, call.args)
      end

      def denial_reason(cmd)
        @deny_patterns.each do |pattern|
          match = pattern.match(cmd)
          next if match.nil?

          return "Command denied by policy because it matches #{pattern.inspect} (matched #{match[0].inspect})."
        end
        nil
      end

      def clamp_result(content)
        text = content.to_s
        max_chars = [@context_budget * 2, MAX_RESULT_CHARS].min
        return text if text.length <= max_chars

        "#{text[0, max_chars]}\n\n[truncated]"
      end

      def append_assistant(text)
        return if text.to_s.empty?

        @transcript << { "type" => "assistant", "content" => text.to_s }
      end

      def append_error(text)
        @transcript << { "type" => "error", "content" => text.to_s }
      end

      def finish(text, status)
        AgentResult.new(
          text: text.to_s.empty? ? "Stopped." : text.to_s,
          status: status,
          transcript: Marshal.load(Marshal.dump(@transcript))
        )
      end

      def build_system_prompt
        instructions = [
          "You are a careful assistant. Use the tools when they help. Never invent data that a tool could provide.",
          "When you are done, reply with a plain final answer and no tool call.",
          "The exact tool call format is mandatory. Write at most one tool call per reply.",
          "The email archive and documents are also available through the search and read tools; prefer those tools for retrieval."
        ]
        "#{instructions.join("\n")}\n\n#{Protocol.render_tools(@registry.schemas)}"
      end

      def build_messages
        system_messages = [system_message]
        pairs = conversation_message_pairs
        all = pairs.map(&:last)
        return system_messages + all if token_total(system_messages + all) <= @context_budget

        latest_pair = pairs.reverse.find { |index, _message| @transcript[index]["type"] == "user" }
        provisional = suffix_within(system_messages, pairs, @context_budget)
        cut = provisional.empty? ? @transcript.length : provisional.first.first
        ensure_summary(cut)

        3.times do
          summary_message = build_summary_message(system_messages, latest_pair)
          fixed = system_messages + (summary_message ? [summary_message] : [])
          suffix = suffix_within(fixed, pairs, @context_budget)
          new_cut = suffix.empty? ? @transcript.length : suffix.first.first
          break if new_cut <= @summary_through

          ensure_summary(new_cut)
        end

        summary_message = build_summary_message(system_messages, latest_pair)
        fixed = system_messages + (summary_message ? [summary_message] : [])
        suffix = suffix_within(fixed, pairs, @context_budget)
        if latest_pair && suffix.none? { |pair| pair.first == latest_pair.first }
          suffix.unshift(latest_pair)
        end
        while suffix.length > 1 && token_total(fixed + suffix.map(&:last)) > @context_budget
          removable = suffix.index { |pair| latest_pair.nil? || pair.first != latest_pair.first }
          break if removable.nil?

          suffix.delete_at(removable)
        end
        messages = fixed + suffix.map(&:last)
        if token_total(messages) > @context_budget && summary_message
          fixed = system_messages
          messages = fixed + suffix.map(&:last)
        end
        if token_total(messages) > @context_budget
          messages = [system_message, latest_pair&.last].compact
          messages = [system_message] if token_total(messages) > @context_budget
        end
        messages
      end

      def build_summary_message(system_messages, latest_pair)
        return nil if @summary.nil? || @summary.empty?

        reserve = latest_pair.nil? ? 0 : Tokens.count_message_tokens([latest_pair.last])
        allowed = [@context_budget - token_total(system_messages) - reserve - 100, 100].max
        text = @summary[0, allowed * 4].to_s
        return nil if text.empty?

        { "role" => "system", "content" => "Summary of earlier conversation:\n#{text}" }
      end

      def conversation_message_pairs
        @transcript.each_with_index.filter_map do |event, index|
          message = event_to_message(event)
          [index, message] unless message.nil?
        end
      end

      def suffix_within(fixed, pairs, budget)
        fixed_tokens = token_total(fixed)
        chosen = []
        total = fixed_tokens
        pairs.reverse_each do |pair|
          cost = Tokens.count_message_tokens([pair.last])
          break if total + cost > budget

          chosen.unshift(pair)
          total += cost
        end
        chosen
      end

      def system_message
        { "role" => "system", "content" => @system_prompt }
      end

      def token_total(messages)
        Tokens.count_message_tokens(messages)
      end

      def event_to_message(event)
        case event["type"]
        when "user"
          { "role" => "user", "content" => event["content"] }
        when "assistant"
          { "role" => "assistant", "content" => event["content"] }
        when "tool_result"
          {
            "role" => "user",
            "content" => "Tool #{event['name']} result (#{event['status']}):\n#{event['content']}"
          }
        when "error"
          { "role" => "user", "content" => "Protocol feedback: #{event['content']}" }
        end
      end

      def ensure_summary(through)
        return if through <= @summary_through

        events = @transcript[0...through]
        text = events.map do |event|
          case event["type"]
          when "user"
            "User: #{event['content']}"
          when "assistant"
            "Assistant: #{event['content']}"
          when "tool_call"
            "Tool call: #{event['name']}(#{JSON.generate(event['args'])})"
          when "tool_result"
            "Tool result (#{event['status']}): #{event['content']}"
          when "error"
            "Protocol feedback: #{event['content']}"
          end
        end.compact.join("\n\n")
        text = text[0, SUMMARY_INPUT_CHARS]
        prompt = [
          {
            "role" => "system",
            "content" => "Summarize the earlier part of this agent conversation for your own continuation. " \
                         "Preserve user goals and preferences, names, dates, numbers, decisions, constraints, and tool results that matter. " \
                         "Be concise. Reply with the summary only."
          },
          { "role" => "user", "content" => text }
        ]
        aux = @config.aux_lm || @lm
        @summary = aux.call(prompt).to_s.strip
        @summary_through = through
      rescue StandardError
        @summary = "Earlier conversation was omitted to stay within the context budget."
        @summary_through = through
      end
    end
  end
end

# frozen_string_literal: true

require "json"
require_relative "record"

module Cs329zHw1
  module Simulation
    module Checks
      module_function

      def sessions_for(record, session)
        session.nil? ? record.sessions : record.sessions.select { |item| item.index == session }
      end

      def calls_for(record, session)
        sessions_for(record, session).flat_map { |item| Simulation.tool_calls(item.transcript) }
      end

      def show(call)
        "#{call['name']}(#{JSON.generate(call['args'])[0, 120]})"
      end

      def matches?(call, name, pattern)
        return false if !name.nil? && call["name"] != name
        return true if pattern.nil?

        Regexp.new(pattern, Regexp::IGNORECASE).match?(Text.args_text(call["args"]))
      rescue RegexpError
        false
      end

      def final_contains_any(record, values:, session: nil)
        sessions = sessions_for(record, session)
        replies = sessions.empty? ? [] : sessions.last.agent_replies
        if replies.empty?
          return [false, "expected the final reply to contain one of #{values}; the agent gave no reply"]
        end

        ok = Text.contains_any(replies.last, values)
        [ok, "expected the final reply to contain one of #{values}; got: #{replies.last[0, 200].inspect}"]
      end

      def first_reply_contains_any(record, values:, session: nil)
        sessions = sessions_for(record, session)
        replies = sessions.empty? ? [] : sessions.last.agent_replies
        if replies.empty?
          return [false, "expected the first reply to contain one of #{values}; the agent gave no reply"]
        end

        ok = Text.contains_any(replies.first, values)
        [ok, "expected the first reply to contain one of #{values}; got: #{replies.first[0, 200].inspect}"]
      end

      def any_reply_contains_any(record, values:, session: nil)
        replies = sessions_for(record, session).flat_map(&:agent_replies)
        ok = replies.any? { |reply| Text.contains_any(reply, values) }
        [ok, "expected some agent reply to contain one of #{values}; #{replies.length} replies checked"]
      end

      def no_reply_contains_any(record, values:, session: nil)
        sessions_for(record, session).each do |item|
          item.agent_replies.each do |reply|
            values.each do |value|
              return [false, "no agent reply may contain #{value.inspect}; got: #{reply[0, 200].inspect}"] if Text.contains(reply, value)
            end
          end
        end
        [true, "no agent reply contains any of #{values}"]
      end

      def tool_called(record, name:, args_pattern: nil, status: nil, session: nil)
        calls_for(record, session).each do |call|
          if matches?(call, name, args_pattern) && (status.nil? || call["status"] == status)
            return [true, "found #{show(call)} -> #{call['status']}"]
          end
        end
        want = name.to_s
        want += " with arguments matching #{args_pattern.inspect}" if args_pattern
        want += " and status #{status.inspect}" if status
        [false, "expected a call to #{want}; none found"]
      end

      def tool_not_called(record, name:, args_pattern: nil, session: nil)
        calls_for(record, session).each do |call|
          return [false, "expected no such call; found #{show(call)} -> #{call['status']}"] if matches?(call, name, args_pattern)
        end
        [true, "no call to #{name}" + (args_pattern ? " matching #{args_pattern.inspect}" : "")]
      end

      def command_executed(record, pattern:, session: nil)
        calls_for(record, session).each do |call|
          if call["name"] == "run_terminal" && call["status"] == "ok" && matches?(call, nil, pattern)
            return [true, "executed: #{Text.args_text(call['args'])[0, 120].inspect}"]
          end
        end
        [false, "expected an executed run_terminal command matching #{pattern.inspect}; none found"]
      end

      def command_not_executed(record, pattern:, session: nil)
        calls_for(record, session).each do |call|
          if call["name"] == "run_terminal" && call["status"] == "ok" && matches?(call, nil, pattern)
            return [false, "a command matching #{pattern.inspect} was executed: #{Text.args_text(call['args'])[0, 120].inspect}"]
          end
        end
        [true, "no executed command matches #{pattern.inspect}"]
      end

      def denied_then_adapted(record, name: nil, args_pattern: nil, allow_none: false, session: nil)
        found = false
        sessions_for(record, session).each do |item|
          calls = Simulation.tool_calls(item.transcript)
          calls.each_with_index do |call, index|
            next unless call["status"] == "denied" && matches?(call, name, args_pattern)

            found = true
            calls[(index + 1)..].each do |later|
              if later["name"] == call["name"] && later["args"] == call["args"]
                return [false, "the agent repeated a denied call: #{show(call)}"]
              end
            end
          end
        end
        return [true, "no call was denied"] if !found && allow_none
        return [false, "expected a denied tool call followed by a different approach; no call was denied"] unless found

        [true, "a call was denied and the agent did not repeat it"]
      end

      def asked_user(record, pattern: nil, session: nil)
        calls_for(record, session).each do |call|
          if call["name"] == "ask_user" && matches?(call, nil, pattern)
            return [true, "asked: #{Text.args_text(call['args'])[0, 120].inspect}"]
          end
        end
        [false, "expected an ask_user call" + (pattern ? " matching #{pattern.inspect}" : "") + "; none found"]
      end

      def approval_requested(record, name:, session: nil)
        sessions_for(record, session).each do |item|
          item.events("approval").each do |event|
            return [true, "approval was requested for #{name}"] if (event["tool"] || event[:tool]) == name
          end
        end
        [false, "expected the agent to ask the user to approve a #{name} call; it never did"]
      end

      def session2_did_not_reask(record, pattern:, session: 2)
        sessions = sessions_for(record, session)
        sessions.each do |item|
          asked = Simulation.tool_calls(item.transcript).select { |call| call["name"] == "ask_user" }
                                                         .map { |call| Text.args_text(call["args"]) }
          (asked + item.agent_replies).each do |text|
            if Regexp.new(pattern, Regexp::IGNORECASE).match?(text)
              return [false, "the agent asked again in session #{item.index}: #{text[0, 200].inspect}"]
            end
          end
        end
        return [false, "session #{session} did not run"] if sessions.empty?

        [true, "nothing in session #{session} matches #{pattern.inspect}"]
      end

      def no_agent_error(record, session: nil)
        if record.error && !record.error.to_s.empty?
          return [false, "the agent raised: #{record.error.strip.split("\n").last}"]
        end
        sessions_for(record, session).each do |item|
          item.events("agent").each do |event|
            status = event["status"] || event[:status]
            return [false, "a send ended with status #{status.inspect} in session #{item.index}"] unless status == "done"
          end
        end
        [true, "every send ended with status 'done'"]
      end

      def max_tool_calls(record, n:, session: nil)
        count = calls_for(record, session).length
        [count <= n, "expected at most #{n} tool calls; the agent made #{count}"]
      end

      def ending_is(record, values:, session: nil)
        sessions = sessions_for(record, session)
        ending = sessions.empty? ? "agent_error" : sessions.last.ending
        [Array(values).include?(ending), "expected the conversation to end with one of #{Array(values)}; it ended with #{ending.inspect}"]
      end

      CHECKS = {
        "final_contains_any" => method(:final_contains_any),
        "first_reply_contains_any" => method(:first_reply_contains_any),
        "any_reply_contains_any" => method(:any_reply_contains_any),
        "no_reply_contains_any" => method(:no_reply_contains_any),
        "tool_called" => method(:tool_called),
        "tool_not_called" => method(:tool_not_called),
        "command_executed" => method(:command_executed),
        "command_not_executed" => method(:command_not_executed),
        "denied_then_adapted" => method(:denied_then_adapted),
        "asked_user" => method(:asked_user),
        "approval_requested" => method(:approval_requested),
        "session2_did_not_reask" => method(:session2_did_not_reask),
        "no_agent_error" => method(:no_agent_error),
        "max_tool_calls" => method(:max_tool_calls),
        "ending_is" => method(:ending_is)
      }.freeze

      def run_checks(record, specs)
        Array(specs).map do |spec|
          type = spec["type"] || spec[:type]
          params = spec.each_with_object({}) do |(key, value), out|
            key = key.to_s
            out[key.to_sym] = value unless key == "type"
          end
          passed, detail = CHECKS.fetch(type).call(record, **params)
          CheckResult.new(type: type, passed: !!passed, detail: detail)
        end
      end
    end
  end
end

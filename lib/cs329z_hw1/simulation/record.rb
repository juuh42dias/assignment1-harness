# frozen_string_literal: true

require "json"
require "time"

module Cs329zHw1
  module Simulation
    module Text
      module_function

      def normalize(text)
        lowered = text.to_s.downcase
        lowered = lowered.gsub(/(?<=\d),(?=\d{3}\b)/, "")
        lowered.scan(/[a-z0-9]+/).join(" ")
      end

      def contains(text, alias_text)
        haystack = " #{normalize(text)} "
        needle = normalize(alias_text)
        !needle.empty? && haystack.include?(" #{needle} ")
      end

      def contains_any(text, aliases)
        Array(aliases).any? { |value| contains(text, value) }
      end

      def args_text(args)
        return args.to_s unless args.is_a?(Hash)

        args.keys.map(&:to_s).sort.map do |key|
          value = args.key?(key) ? args[key] : args[key.to_sym]
          value.is_a?(String) ? value : JSON.generate(value)
        end.join("\n")
      end
    end

    class SessionRecord
      attr_accessor :index, :mode, :dialogue, :transcript, :ending

      def initialize(index:, mode:, dialogue: nil, transcript: nil, ending: "max_turns")
        @index = index
        @mode = mode
        @dialogue = dialogue || []
        @transcript = transcript || []
        @ending = ending
      end

      def events(kind)
        @dialogue.select { |event| event["kind"] == kind || event[:kind] == kind }
      end

      def agent_replies
        events("agent").map { |event| event["content"] || event[:content] }
      end

      def user_turns
        events("user").length
      end
    end

    class CheckResult
      attr_accessor :type, :passed, :detail

      def initialize(type:, passed:, detail:)
        @type = type
        @passed = passed
        @detail = detail
      end
    end

    class JudgeResult
      attr_accessor :passed, :reason, :raw

      def initialize(passed:, reason:, raw: "")
        @passed = passed
        @reason = reason
        @raw = raw
      end
    end

    class ConversationRecord
      attr_accessor :persona_id, :category, :sessions, :error, :seconds, :usage, :checks, :judge, :success

      def initialize(persona_id:, category:, sessions: [], error: nil, seconds: 0.0, usage: {}, checks: [], judge: nil, success: false)
        @persona_id = persona_id
        @category = category
        @sessions = sessions
        @error = error
        @seconds = seconds
        @usage = usage
        @checks = checks
        @judge = judge
        @success = success
      end

      def cost_usd
        @usage.values.sum { |value| value["cost_usd"].to_f }
      end

      def user_turns
        @sessions.sum(&:user_turns)
      end

      def failed_checks
        @checks.reject(&:passed)
      end

      def to_h
        {
          "persona_id" => @persona_id,
          "category" => @category,
          "sessions" => @sessions.map do |session|
            {
              "index" => session.index,
              "mode" => session.mode,
              "dialogue" => session.dialogue,
              "transcript" => session.transcript,
              "ending" => session.ending
            }
          end,
          "error" => @error,
          "seconds" => @seconds,
          "usage" => @usage,
          "checks" => @checks.map { |check| { "type" => check.type, "passed" => check.passed, "detail" => check.detail } },
          "judge" => @judge && { "passed" => @judge.passed, "reason" => @judge.reason, "raw" => @judge.raw },
          "success" => @success
        }
      end


      def self.from_json(text)
        data = JSON.parse(text)
        sessions = Array(data["sessions"]).map do |session|
          SessionRecord.new(
            index: session["index"],
            mode: session["mode"],
            dialogue: session["dialogue"] || [],
            transcript: session["transcript"] || [],
            ending: session["ending"] || "max_turns"
          )
        end
        checks = Array(data["checks"]).map do |check|
          CheckResult.new(type: check["type"], passed: !!check["passed"], detail: check["detail"].to_s)
        end
        judge_data = data["judge"]
        judge = judge_data && JudgeResult.new(
          passed: !!judge_data["passed"],
          reason: judge_data["reason"].to_s,
          raw: judge_data["raw"].to_s
        )
        new(
          persona_id: data["persona_id"],
          category: data["category"],
          sessions: sessions,
          error: data["error"],
          seconds: data["seconds"].to_f,
          usage: data["usage"] || {},
          checks: checks,
          judge: judge,
          success: !!data["success"]
        )
      end

      def to_json(*_args)
        JSON.pretty_generate(to_h)
      end
    end

    module_function

    def tool_calls(transcript)
      calls = []
      Array(transcript).each do |event|
        if event["type"] == "tool_call"
          calls << {
            "name" => event["name"].to_s,
            "args" => event["args"] || {},
            "status" => nil,
            "content" => ""
          }
        elsif event["type"] == "tool_result" && !calls.empty? && calls.last["status"].nil?
          calls.last["status"] = event["status"]
          calls.last["content"] = event["content"].to_s
        end
      end
      calls
    end
  end
end

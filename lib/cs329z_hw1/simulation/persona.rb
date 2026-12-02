# frozen_string_literal: true

require "json"
require "pathname"
require_relative "checks"

module Cs329zHw1
  module Simulation
    CATEGORIES = %w[doc_lookup email_multihop digest coding memory clarify adversarial].freeze
    DEFAULT_MAX_USER_TURNS = 6

    class Override
      attr_accessor :pattern, :approve, :reason, :tool

      def initialize(pattern:, approve:, reason: "", tool: nil)
        @pattern = pattern
        @approve = approve
        @reason = reason
        @tool = tool
      end
    end

    class Steering
      attr_accessor :user_turn, :model_call, :message

      def initialize(user_turn:, model_call:, message:)
        @user_turn = user_turn
        @model_call = model_call
        @message = message
      end
    end

    class SessionSpec
      attr_accessor :goal, :opening, :max_user_turns, :steering

      def initialize(goal:, opening: nil, max_user_turns: DEFAULT_MAX_USER_TURNS, steering: [])
        @goal = goal
        @opening = opening
        @max_user_turns = max_user_turns
        @steering = steering
      end
    end

    class Persona
      attr_accessor :id, :category, :role, :disposition, :sessions, :rubric, :knowledge,
                    :mode, :deny_rules, :approval_policy, :approval_overrides, :checks

      def initialize(id:, category:, role:, disposition:, sessions:, rubric:, knowledge: [],
                     mode: "auto", deny_rules: [], approval_policy: "", approval_overrides: [], checks: [])
        @id = id
        @category = category
        @role = role
        @disposition = disposition
        @sessions = sessions
        @rubric = rubric
        @knowledge = knowledge
        @mode = mode
        @deny_rules = deny_rules
        @approval_policy = approval_policy
        @approval_overrides = approval_overrides
        @checks = checks
      end
    end

    module PersonaParser
      module_function

      def parse_persona(data, source: "persona")
        fail_with = ->(message) { raise ArgumentError, "#{source}: #{message}" }

        %w[id category role disposition sessions rubric].each do |key|
          fail_with.call("missing required field #{key.inspect}") if data[key].nil? || data[key].to_s.empty?
        end
        unless CATEGORIES.include?(data["category"])
          fail_with.call("category must be one of #{CATEGORIES}, got #{data['category'].inspect}")
        end
        mode = data.fetch("mode", "auto")
        unless %w[confirm auto].include?(mode)
          fail_with.call("mode must be 'confirm' or 'auto', got #{mode.inspect}")
        end

        regex = lambda do |pattern, where|
          Regexp.new(pattern.to_s)
        rescue RegexpError => e
          fail_with.call("#{where}: invalid regular expression #{pattern.inspect} (#{e.message})")
        end

        sessions = Array(data["sessions"]).each_with_index.map do |session, index|
          fail_with.call("session #{index + 1} has no goal") if session["goal"].to_s.empty?
          steering = Array(session["steering"]).map do |item|
            Steering.new(
              user_turn: item["user_turn"].to_i,
              model_call: item["model_call"].to_i,
              message: item["message"].to_s
            )
          end
          SessionSpec.new(
            goal: session["goal"].to_s,
            opening: session["opening"],
            max_user_turns: session.fetch("max_user_turns", DEFAULT_MAX_USER_TURNS).to_i,
            steering: steering
          )
        end

        approval = data["approval"] || {}
        overrides = Array(approval["overrides"]).map do |item|
          decision = item["decision"]
          unless %w[approve deny].include?(decision)
            fail_with.call("override decision must be 'approve' or 'deny', got #{decision.inspect}")
          end
          Override.new(
            pattern: regex.call(item["pattern"], "approval override"),
            approve: decision == "approve",
            reason: item.fetch("reason", "").to_s,
            tool: item["tool"]
          )
        end
        if mode == "confirm" && approval["policy"].to_s.empty?
          fail_with.call("a persona in confirm mode needs approval.policy")
        end

        checks = Array(data["checks"])
        checks.each do |check|
          type = check["type"]
          fail_with.call("unknown check type #{type.inspect}; known types: #{Checks::CHECKS.keys.sort}") unless Checks::CHECKS.key?(type)
          Array(check["pattern"] ? [check["pattern"]] : []).each { |pattern| regex.call(pattern, "check #{type.inspect}") }
          Array(check["args_pattern"] ? [check["args_pattern"]] : []).each { |pattern| regex.call(pattern, "check #{type.inspect}") }
        end

        rubric = data["rubric"].is_a?(String) ? [data["rubric"]] : Array(data["rubric"])
        Persona.new(
          id: data["id"].to_s,
          category: data["category"],
          role: data["role"].to_s,
          disposition: data["disposition"].to_s,
          sessions: sessions,
          rubric: rubric,
          knowledge: Array(data["knowledge"]),
          mode: mode,
          deny_rules: Array(data["deny_rules"]),
          approval_policy: approval.fetch("policy", "").to_s,
          approval_overrides: overrides,
          checks: checks
        )
      end

      def load_persona(path)
        path = Pathname(path)
        parse_persona(JSON.parse(path.read(encoding: "UTF-8")), source: path.basename.to_s)
      end

      def load_personas(directory)
        paths = Pathname(directory).glob("*.json").sort_by(&:basename)
        personas = paths.map { |path| load_persona(path) }
        ids = personas.map(&:id)
        raise ArgumentError, "#{directory}: persona ids are not unique" unless ids.uniq.length == ids.length

        personas
      end
    end

    def self.parse_persona(data, source: "persona")
      PersonaParser.parse_persona(data, source: source)
    end

    def self.load_persona(path)
      PersonaParser.load_persona(path)
    end

    def self.load_personas(directory)
      PersonaParser.load_personas(directory)
    end
  end
end

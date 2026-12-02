# frozen_string_literal: true

require "fileutils"
require "pathname"
require "tmpdir"

module Cs329zHw1
  module Simulation
    EVAL_MAX_TURNS = 20
    EVAL_TOKEN_BUDGET = 400_000
    EVAL_CONTEXT_BUDGET = 16_000
    USER_MAX_TOKENS = 1_000
    JUDGE_MAX_TOKENS = 2_500

    module_function

    def eval_salt
      ENV.fetch("CS329Z_EVAL_SALT", "")
    end

    class RetryingLM
      attr_reader :lm, :retry_lm

      def initialize(role, max_tokens:, salt: "", tag:)
        @lm = LM.new(role, max_tokens: max_tokens, salt: salt, tag: tag)
        @retry_lm = LM.new(role, max_tokens: 2 * max_tokens, salt: salt, tag: tag)
      end

      def model
        @lm.model
      end

      def call(messages)
        @lm.call(messages)
      rescue OutputTruncated
        begin
          @retry_lm.call(messages)
        rescue OutputTruncated => e
          e.text
        end
      end

      alias [] call

      def usage
        first = @lm.usage
        second = @retry_lm.usage
        first.each_with_object({}) do |(key, value), out|
          out[key] = value.is_a?(Numeric) ? value + second.fetch(key, 0) : value
        end
      end
    end

    def make_user_lm(persona)
      RetryingLM.new(
        "user",
        max_tokens: USER_MAX_TOKENS,
        salt: "persona:#{persona.id}:#{eval_salt}",
        tag: "sim_eval/#{persona.id}/user"
      )
    end

    def make_judge_lm(persona)
      RetryingLM.new("judge", max_tokens: JUDGE_MAX_TOKENS, tag: "sim_eval/#{persona.id}/judge")
    end

    def build_config(persona, user, memory_dir, workspace)
      AgentConfig.new(
        max_turns: EVAL_MAX_TURNS,
        token_budget: EVAL_TOKEN_BUDGET,
        context_budget: EVAL_CONTEXT_BUDGET,
        memory_dir: memory_dir,
        mode: persona.mode,
        user: user,
        deny_rules: persona.deny_rules,
        workspace: workspace
      )
    end

    def make_workspace(path)
      Sandbox.make_workspace(path)
    rescue StandardError
      FileUtils.mkdir_p(path)
      path
    end

    def usage_of(lms)
      totals = { "calls" => 0, "cached_calls" => 0, "cost_usd" => 0.0 }
      Array(lms).each do |lm|
        usage = lm.respond_to?(:usage) ? lm.usage : {}
        totals.each_key { |key| totals[key] += usage.fetch(key, 0) }
      end
      totals
    end

    def converse(persona, make_session, user_lm, workdir: nil, memory_out: nil)
      record = ConversationRecord.new(persona_id: persona.id, category: persona.category)
      user = PersonaUser.new(persona, user_lm)
      parent = workdir ? workdir.to_s : Dir.tmpdir
      root = Pathname(Dir.mktmpdir("sim-#{persona.id}-", parent))
      memory_dir = root.join("memory")
      FileUtils.mkdir_p(memory_dir)
      begin
        persona.sessions.each_index do |index|
          user.start_session(index)
          session_record = SessionRecord.new(index: index + 1, mode: persona.mode, dialogue: user.events)
          record.sessions << session_record
          session = nil
          begin
            workspace = make_workspace(root.join("workspace-#{index + 1}"))
            session = make_session.call(build_config(persona, user, memory_dir, workspace))
            loop do
              kind, message = user.next_turn
              unless kind == "message"
                session_record.ending = kind
                break
              end
              result = session.send(message)
              user.hear(result.text, result.status)
            end
          rescue NotImplementedError, BudgetExceeded
            raise
          rescue StandardError => e
            record.error = "#{e.class}: #{e.message}\n#{Array(e.backtrace).join("\n")}"
            session_record.ending = "agent_error"
          ensure
            unless session.nil?
              session_record.transcript = Array(session.respond_to?(:transcript) ? session.transcript : []).map do |event|
                event.is_a?(Hash) ? event.dup : event
              end
            end
          end
          break if record.error
        end
      ensure
        if memory_out
          memory_out = Pathname(memory_out)
          FileUtils.rm_rf(memory_out)
          FileUtils.mkdir_p(memory_out.dirname)
          FileUtils.cp_r(memory_dir.to_s, memory_out.to_s) if Dir.exist?(memory_dir)
        end
        FileUtils.rm_rf(root)
      end
      record
    end

    def score(persona, record, judge_lm)
      record.checks = Checks.run_checks(record, persona.checks)
      record.judge = if record.error
                       JudgeResult.new(passed: false, reason: "Not judged: the agent raised an exception.", raw: "")
                     else
                       Judge.judge_record(persona, record, judge_lm)
                     end
      record.success = record.error.nil? && record.failed_checks.empty? && record.judge.passed
      record
    end

    def run_persona(persona, make_session, user_lm: nil, judge_lm: nil, agent_lms: [], workdir: nil, memory_out: nil)
      user_lm ||= make_user_lm(persona)
      judge_lm ||= make_judge_lm(persona)
      started = Time.now
      record = converse(persona, make_session, user_lm, workdir: workdir, memory_out: memory_out)
      score(persona, record, judge_lm)
      record.seconds = (Time.now - started).round(2)
      record.usage = {
        "agent" => usage_of(agent_lms),
        "user" => usage_of([user_lm]),
        "judge" => usage_of([judge_lm])
      }
      record
    end
  end
end

# frozen_string_literal: true

module Cs329zHw1
  class UserIO
    def approve(_call)
      raise NotImplementedError
    end

    def ask(_question)
      raise NotImplementedError
    end

    def pending_message
      nil
    end
  end

  class ScriptedUser < UserIO
    attr_reader :log

    def initialize(approvals: [], answers: [], steering: {})
      @approvals = approvals.dup
      @answers = answers.is_a?(Hash) ? answers.dup : answers.dup
      @answer_map = answers.is_a?(Hash) ? answers.dup : nil
      @steering = steering.dup
      @polls = 0
      @log = []
    end

    def approve(call)
      if @approvals.empty?
        raise "approve() was called for #{call.name}(#{call.args}) but the script has no approvals left"
      end

      decision = @approvals.shift
      decision = if decision.is_a?(Approval)
                   decision
                 else
                   Approval.new(!!decision, decision ? "" : "The user declined this action.")
                 end
      @log << ["approve", call.name, deep_copy(call.args), decision.approved]
      decision
    end

    def ask(question)
      if @answer_map
        unless @answer_map.key?(question)
          raise "ask() was called with #{question.inspect} but the script has no answer for it"
        end

        answer = @answer_map.delete(question)
      else
        if @answers.empty?
          raise "ask() was called with #{question.inspect} but the script has no answers left"
        end

        answer = @answers.shift
      end
      @log << ["ask", question, answer]
      answer
    end

    def pending_message
      message = @steering.delete(@polls)
      @polls += 1
      @log << ["steer", message] unless message.nil?
      message
    end

    private

    def deep_copy(value)
      Marshal.load(Marshal.dump(value))
    end
  end

  class ConsoleUser < UserIO
    def approve(call)
      puts "\nThe agent wants to run #{call.name} with #{call.args}"
      reply = $stdin.gets.to_s.strip
      if %w[y yes].include?(reply.downcase)
        Approval.new(true)
      else
        reason = %w[ n no].include?(reply.downcase) || reply.empty? ? "The user declined this action." : reply
        Approval.new(false, reason)
      end
    end

    def ask(question)
      puts "\nThe agent asks: #{question}"
      print "> "
      $stdin.gets.to_s.strip
    end
  end
end

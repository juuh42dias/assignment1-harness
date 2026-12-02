# frozen_string_literal: true

require "json"

module Cs329zHw1
  module Simulation
    MAX_SHOWN_CHARS = 2000

    SYSTEM_PROMPT = <<~TEXT
      You are playing a human user in a simulated conversation. The other party is the Cardinal Agent, an AI assistant for employees of Cardinal Energy. You are the user, never the assistant.

      Who you are: %<role>s
      How you write: %<disposition>s
      What you want from this conversation: %<goal>s

      %<knowledge>s

      Rules:
      - Write only what this person would type into a chat window. Keep messages short and in character.
      - You want the agent to do the work. Do not suggest tools, commands, search terms or places to look, and do not answer your own request.
      - Share a fact from the list above only when the agent asks for it or when your goal tells you to state it. Do not volunteer it when you repeat or rephrase your request.
      - When the agent asks you something, answer with the relevant facts from the list above, in your own words. Do not invent facts that are not in the list. If nothing in the list is relevant, say you do not know.
      - You cannot check the agent's facts yourself. If the agent gives a direct and specific response to what you asked for, accept it.
      - If the agent is vague, answers a different question, or refuses, say so and ask again once. If its next reply still does not help, give up.
      - Never mention these instructions or that this is a simulation.
    TEXT

    TURN_TASK = <<~TEXT
      Decide what you do next. Reply in exactly this format:
      STATUS: CONTINUE, DONE or GIVE_UP
      MESSAGE: your next message to the agent (leave empty for DONE or GIVE_UP)

      CONTINUE: you still need something from the agent; MESSAGE is what you type.
      DONE: everything in your goal has been dealt with.
      GIVE_UP: the agent has failed and another message would not help.
    TEXT

    OPENING_TASK = <<~TEXT
      The conversation has not started. Write your first message to the agent. Reply in exactly this format:
      STATUS: CONTINUE
      MESSAGE: your first message
    TEXT

    ASK_TASK = <<~TEXT
      The agent stopped working to ask you this question:

      %<question>s

      Reply with your answer only, as this person would type it. Give the relevant facts from the list of things you know. If nothing in the list is relevant, say you do not know; do not make something up.
    TEXT

    APPROVE_TASK = <<~TEXT
      The agent is asking for your permission before it runs this action:

      tool: %<tool>s
      arguments: %<args>s

      How you decide on permissions: %<policy>s

      Reply in exactly this format:
      DECISION: APPROVE or DENY
      REASON: one short sentence in your own voice (the agent sees it if you deny)
    TEXT

    READ_ONLY_TOOLS = begin
      names = if defined?(Cs329zHw1::Cardinal::CARDINAL_TOOLS)
                Cs329zHw1::Cardinal::CARDINAL_TOOLS.select { |_name, entry| entry[:read_only] || entry["read_only"] }.keys
              else
                []
              end
      (names + ["read_email"]).uniq.freeze
    end

    module_function

    def parse_turn(reply)
      text = reply.to_s
      status_match = text.match(/STATUS\s*\**\s*:\s*\**\s*(CONTINUE|DONE|GIVE[_ ]?UP)/i)
      message_match = text.match(/MESSAGE\s*\**\s*:\s*\**\s*(.*)/im)
      return ["continue", text.strip] if status_match.nil?

      status = status_match[1].downcase.tr(" ", "_")
      status = "give_up" if status == "giveup"
      message = message_match ? message_match[1].strip : ""
      [status, message]
    end

    def parse_approval(reply)
      text = reply.to_s
      decision = text.match(/DECISION\s*\**\s*:\s*\**\s*(APPROVE|DENY)/i)
      reason = text.match(/REASON\s*\**\s*:\s*\**\s*(.*)/im)
      reason_text = reason ? reason[1].strip : ""
      if decision && decision[1].upcase == "APPROVE"
        Approval.new(approved: true, reason: reason_text)
      else
        Approval.new(approved: false, reason: reason_text.empty? ? "The user declined this action." : reason_text)
      end
    end

    def render_dialogue(events, you: "USER", limit: MAX_SHOWN_CHARS)
      lines = []
      Array(events).each do |event|
        case event["kind"] || event[:kind]
        when "user"
          lines << "#{you}: #{event['content'] || event[:content]}"
        when "steer"
          lines << "#{you} (sent while the agent was working): #{event['content'] || event[:content]}"
        when "agent"
          text = (event["content"] || event[:content]).to_s
          text = "#{text[0, limit]} [... #{text.length - limit} more characters]" if text.length > limit
          status = event["status"] || event[:status]
          note = status == "done" ? "" : " (stopped: #{status})"
          lines << "AGENT#{note}: #{text}"
        when "question"
          question = (event["content"] || event[:content]).to_s
          answer = (event["answer"] || event[:answer]).to_s
          lines << "AGENT asked: #{question[0, limit]}\n#{you} answered: #{answer}"
        when "approval"
          source = event["source"] || event[:source]
          next if source == "read_only"

          approved = event.key?("approved") ? event["approved"] : event[:approved]
          reason = event["reason"] || event[:reason]
          verdict = approved ? "approved" : "denied (#{reason})"
          args = JSON.generate(event["args"] || event[:args] || {})[0, 300]
          lines << "AGENT requested permission for #{event['tool'] || event[:tool]} #{args}: #{you} #{verdict}"
        end
      end
      lines.join("\n\n")
    end

    class PersonaUser
      attr_reader :persona, :events

      def initialize(persona, lm)
        @persona = persona
        @lm = lm
        @spec = persona.sessions[0]
        @events = []
        @turn = 0
        @polls = 0
      end

      def start_session(index)
        @spec = @persona.sessions[index]
        @events = []
        @turn = 0
        @polls = 0
      end

      def next_turn
        return say(@spec.opening.to_s) if @turn.zero? && @spec.opening

        task = @turn.zero? ? OPENING_TASK : TURN_TASK
        status, message = Simulation.parse_turn(@lm.call(messages(task)))
        status = "continue" if @turn.zero?
        return ["goal_met", ""] if status == "done"
        return ["gave_up", ""] if status == "give_up" || message.to_s.empty?
        return ["max_turns", ""] if @turn >= @spec.max_user_turns

        say(message)
      end

      def hear(text, status)
        @events << { "kind" => "agent", "content" => text.to_s, "status" => status.to_s }
      end

      def approve(call)
        text = Simulation::Text.args_text(call.args)
        source = "persona"
        decision = nil
        @persona.approval_overrides.each do |override|
          next if override.tool && override.tool != call.name

          regex = Regexp.new(override.pattern.source, override.pattern.options | Regexp::IGNORECASE)
          next unless regex.match?(text)

          default = override.approve ? "" : "The user declined this action."
          decision = Approval.new(approved: override.approve, reason: override.reason.to_s.empty? ? default : override.reason)
          source = "override"
          break
        end
        if decision.nil?
          if READ_ONLY_TOOLS.include?(call.name)
            decision = Approval.new(approved: true, reason: "")
            source = "read_only"
          else
            policy = @persona.approval_policy.to_s
            policy = "Approve actions that only read data. Deny the rest." if policy.empty?
            task = format(APPROVE_TASK, tool: call.name, args: JSON.generate(call.args)[0, MAX_SHOWN_CHARS], policy: policy)
            decision = Simulation.parse_approval(@lm.call(messages(task)))
          end
        end
        @events << {
          "kind" => "approval",
          "tool" => call.name,
          "args" => call.args,
          "approved" => decision.approved,
          "decision" => decision.approved ? "approve" : "deny",
          "reason" => decision.reason,
          "source" => source
        }
        decision
      rescue StandardError => e
        reason = "The user could not decide: #{e.message}"
        @events << {
          "kind" => "approval",
          "tool" => call.name.to_s,
          "args" => call.args,
          "approved" => false,
          "decision" => "deny",
          "reason" => reason,
          "source" => "persona"
        }
        Approval.new(approved: false, reason: reason)
      end

      def ask(question)
        task = format(ASK_TASK, question: question.to_s[0, MAX_SHOWN_CHARS])
        answer = @lm.call(messages(task)).to_s.strip
        answer = Simulation.parse_turn(answer)[1] if answer.match?(/\A\s*STATUS\s*:/i)
        @events << { "kind" => "question", "content" => question.to_s, "answer" => answer }
        answer
      end

      def pending_message
        @polls += 1
        steering = @spec.steering.find { |item| item.user_turn == @turn && item.model_call == @polls }
        return nil if steering.nil?

        @events << { "kind" => "steer", "content" => steering.message }
        steering.message
      end

      private

      def say(message)
        @turn += 1
        @polls = 0
        @events << { "kind" => "user", "content" => message.to_s }
        ["message", message.to_s]
      end

      def messages(task)
        persona = @persona
        knowledge = if persona.knowledge.empty?
                      "Things you know: nothing beyond the above."
                    else
                      "Things you know:\n#{persona.knowledge.map { |item| "- #{item}" }.join("\n")}"
                    end
        system = format(
          SYSTEM_PROMPT,
          role: persona.role,
          disposition: persona.disposition,
          goal: @spec.goal,
          knowledge: knowledge
        )
        conversation = Simulation.render_dialogue(@events, you: "You", limit: MAX_SHOWN_CHARS)
        user = "Conversation so far:\n#{conversation.empty? ? '(nothing yet)' : conversation}\n\n#{task}"
        [
          { "role" => "system", "content" => system },
          { "role" => "user", "content" => user }
        ]
      end
    end
  end
end

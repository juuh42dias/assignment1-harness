# frozen_string_literal: true

require "json"

module Cs329zHw1
  module Pipelines
    module EmailQA
      HOP_BUDGET = 3
      RESULTS_PER_HOP = 5

      module_function

      def run(question, search, lm)
        returned = {}
        context = []
        hops = 0
        answer = nil
        support = []

        first = search.call(question, RESULTS_PER_HOP)
        hops += 1
        add_results(returned, context, first)

        attempts = 0
        while attempts < 12
          attempts += 1
          messages = [
            { "role" => "system", "content" => system_prompt },
            { "role" => "user", "content" => user_prompt(question, context, hops) }
          ]
          reply = lm.call(messages).to_s
          action, payload = parse_action(reply)
          if action == "search" && hops < HOP_BUDGET && payload && !payload.empty?
            result = search.call(payload, RESULTS_PER_HOP)
            hops += 1
            add_results(returned, context, result)
            next
          end

          answer = if action == "answer"
                     payload
                   else
                     reply.strip.empty? ? nil : reply.strip
                   end
          support = parse_support(reply, returned)
          support = returned.keys.first(10) if support.empty? && answer && !answer.empty?
          break
        end

        { "answer" => answer && !answer.strip.empty? ? answer.strip : nil, "support" => support }
      rescue StandardError
        { "answer" => nil, "support" => [] }
      end

      def add_results(returned, context, emails)
        emails.each do |email|
          returned[email["id"]] = email
          context << "ID: #{email['id']}\nFrom: #{email['from']}\nDate: #{email['date']}\n" \
                     "Subject: #{email['subject']}\n#{email['body']}"
        end
      end

      def system_prompt
        "You answer questions about an email archive. Use only the provided emails. " \
          "If the emails do not contain the answer, say you could not find it. " \
          "Reply with JSON only: {\"action\":\"answer\",\"answer\":\"...\",\"support\":[\"em-id\"]} " \
          "or, if you need different emails, {\"action\":\"search\",\"query\":\"...\"}. " \
          "In support list only email ids that appear in the provided emails."
      end

      def user_prompt(question, context, hops)
        "Question: #{question}\n\nEmail excerpts:\n\n#{context.join("\n\n---\n\n")}\n\n" \
          "Search hops used: #{hops} of #{HOP_BUDGET}. " \
          "If you can answer, cite supporting ids in support. Otherwise request one more search."
      end

      def parse_action(reply)
        data = extract_json(reply)
        return [nil, nil] unless data.is_a?(Hash)

        action = data["action"].to_s.downcase
        if action == "search"
          ["search", data["query"].to_s]
        elsif action == "answer"
          raw = data["answer"]
          ["answer", raw.nil? ? nil : raw.to_s]
        else
          [nil, nil]
        end
      end

      def parse_support(reply, returned)
        data = extract_json(reply)
        candidates = []
        candidates.concat(Array(data["support"])) if data.is_a?(Hash) && data["support"].is_a?(Array)
        candidates.concat(reply.to_s.scan(/\bem-\d+\b/))
        candidates.map(&:to_s).uniq.select { |id| returned.key?(id) }
      end

      def extract_json(text)
        start = text.index("{")
        return nil if start.nil?

        finish = Agent::Protocol.matching_json_end(text, start)
        return nil if finish.nil?

        JSON.parse(text[start...finish])
      rescue JSON::ParserError
        nil
      end
    end
  end
end

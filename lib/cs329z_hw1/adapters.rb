# frozen_string_literal: true

module Cs329zHw1
  module Adapters
    CATEGORIES = %w[urgent normal ignore].freeze

    module_function

    def run_priority(email, lm)
      subject = email["subject"].to_s
      body = email["body"].to_s
      sender = email["from"].to_s
      prompt = [
        {
          "role" => "system",
          "content" => "You label one email for its recipient. Choose exactly one category:\n" \
                       "urgent: needs action soon, has a deadline, an outage, a decision, or a direct request.\n" \
                       "normal: legitimate work mail that is not time-critical.\n" \
                       "ignore: spam, marketing, newsletters, automated noise, or no useful content.\n" \
                       "Reply with the category word only. Do not explain."
        },
        {
          "role" => "user",
          "content" => "From: #{sender}\nSubject: #{subject}\n\n#{body}"
        }
      ]
      reply = lm.call(prompt).to_s
      category = find_category(reply)
      reason = reply.strip
      reason = fallback_reason(category) if reason.empty?
      { "category" => category || "unknown", "reason" => reason }
    rescue StandardError => e
      { "category" => "unknown", "reason" => "Could not classify the email: #{e.message}" }
    end

    def find_category(reply)
      lower = reply.downcase
      CATEGORIES
        .flat_map { |category| [[lower.index(/\b#{category}\b/), category]] }
        .reject { |index, _| index.nil? }
        .sort_by(&:first)
        .first
        &.last
    end

    def fallback_reason(category)
      category ? "The model chose #{category}." : "The model did not state a category."
    end

    def run_daily_digest(emails, lm)
      if emails.empty?
        prompt = [
          { "role" => "system", "content" => "Write a brief morning email digest. There are no emails today. Reply with one short sentence saying so." },
          { "role" => "user", "content" => "No emails." }
        ]
        return lm.call(prompt).to_s
      end

      lines = emails.map do |email|
        "ID: #{email['id']}\nFrom: #{email['from']}\nDate: #{email['date']}\n" \
          "Subject: #{email['subject']}\n#{email['body']}"
      end
      prompt = [
        {
          "role" => "system",
          "content" => "You write a concise morning digest of a day's email for a busy employee. " \
                       "Use at most 300 words. Lead with urgent items that need action, mentioning the company, " \
                       "project, site, person, date, or amount each one is about. Mention normal work items briefly. " \
                       "Leave out spam, marketing, newsletters, and automated noise. " \
                       "Write plain text; do not invent facts that are not in the emails."
        },
        { "role" => "user", "content" => "Emails from the day:\n\n#{lines.join("\n\n---\n\n")}" }
      ]
      lm.call(prompt).to_s
    rescue StandardError
      ""
    end

    def run_bm25_build(docs)
      Pipelines::Bm25Index.new(docs)
    end

    def run_bm25_search(index, query, k)
      index.search(query, k)
    end

    def run_email_qa(question, search, lm)
      Pipelines::EmailQA.run(question, search, lm)
    end

    def run_tool_registry(tools)
      Agent::Registry.new(tools)
    end

    def run_render_tools(schemas)
      Agent::Protocol.render_tools(schemas)
    end

    def run_parse_response(text)
      Agent::Protocol.parse_response(text)
    end

    def run_format_tool_call(text, call)
      Agent::Protocol.format_tool_call(text, call)
    end

    def run_agent_session(lm, tools, config)
      Agent::Session.new(lm, tools, config)
    end

    def run_build_doc_index(docs)
      Pipelines::DocIndex.new(docs)
    end

    def run_search_docs(index, query, k = 5)
      index.search(query, k)
    end

    def run_read_doc(index, doc_id, start_line = 1)
      index.read(doc_id, start_line)
    end
  end
end

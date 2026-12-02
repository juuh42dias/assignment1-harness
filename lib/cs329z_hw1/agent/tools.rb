# frozen_string_literal: true

require "fileutils"
require "json"
require "pathname"
require "time"

module Cs329zHw1
  module Agent
    class Tools
      def initialize(config, agent_lm)
        @config = config
        @aux_lm = config.aux_lm || agent_lm
      end

      def explicit(tools)
        result = tools.dup
        names = result.map(&:name)
        result << ask_user_spec if @config.user && !names.include?("ask_user")
        if @config.memory_dir
          result << remember_spec unless names.include?("remember")
          result << recall_spec unless names.include?("recall")
        end
        result
      end

      def cardinal
        [
          Cardinal.cardinal_spec(
            "search_emails",
            "Search the email archive with BM25. Returns matching email ids, senders, dates, subjects, and excerpts. Use this first for questions about mail.",
            ->(query:, k: 5) { search_emails(query, k) }
          ),
          Cardinal.cardinal_spec(
            "read_email",
            "Read one email by its id (for example em-00001). Returns the full headers and body.",
            ->(email_id:) { read_email(email_id) }
          ),
          Cardinal.cardinal_spec(
            "email_qa",
            "Answer a question from the email archive using several searches. Returns an answer and supporting email ids.",
            ->(question:) { email_qa(question) }
          ),
          Cardinal.cardinal_spec(
            "daily_digest",
            "Write the morning digest for one UTC date, formatted YYYY-MM-DD.",
            ->(date:) { daily_digest(date) }
          ),
          Cardinal.cardinal_spec(
            "search_docs",
            "Search the Cardinal Energy company documents. Returns document ids, titles, and short snippets.",
            ->(query:, k: 5) { search_docs(query, k) }
          ),
          Cardinal.cardinal_spec(
            "read_doc",
            "Read a bounded window of a company document by doc_id, starting at a 1-based line number.",
            ->(doc_id:, start_line: 1) { read_doc(doc_id, start_line) }
          ),
          Cardinal.cardinal_spec(
            "run_terminal",
            "Run one shell command in a restricted sandbox whose working directory holds the email archive and docs. Only allowlisted programs are available.",
            ->(cmd:) { run_terminal(cmd) }
          ),
          remember_spec,
          recall_spec,
          ask_user_spec
        ]
      end

      def remember_spec
        Cardinal.cardinal_spec(
          "remember",
          "Store one durable fact about the user for later sessions. Use for preferences, identifiers, and constraints.",
          ->(fact:) { remember(fact) }
        )
      end

      def recall_spec
        Cardinal.cardinal_spec(
          "recall",
          "Search durable facts stored about the user in earlier sessions.",
          ->(query:) { recall(query) }
        )
      end

      def ask_user_spec
        Cardinal.cardinal_spec(
          "ask_user",
          "Ask the human user a clarifying question and return their answer.",
          ->(question:) { ask_user(question) }
        )
      end

      def email_index
        @email_index ||= begin
          emails = Data.load_emails
          [emails, Pipelines::Bm25Index.new(emails.map { |email| Data.email_text(email) })]
        end
      end

      def doc_index
        @doc_index ||= Pipelines::DocIndex.new(Data.load_docs)
      end

      def search_emails(query, k = 5)
        emails, index = email_index
        hits = index.search(query, k.to_i)
        return "No emails matched #{query.inspect}." if hits.empty?

        hits.map do |doc_id, score|
          email = emails[doc_id]
          body = email["body"].to_s.gsub(/\s+/, " ")[0, 300]
          "#{email['id']}  score=#{format('%.3f', score)}  #{email['date']}\n" \
            "From: #{email['from']}\nSubject: #{email['subject']}\n#{body}"
        end.join("\n\n---\n\n")
      end

      def read_email(email_id)
        email = Data.load_emails.find { |item| item["id"] == email_id }
        raise KeyError, "No email with id #{email_id.inspect}" if email.nil?

        "ID: #{email['id']}\nThread: #{email['thread_id']}\nFrom: #{email['from']}\n" \
          "To: #{Array(email['to']).join(', ')}\nDate: #{email['date']}\n" \
          "Subject: #{email['subject']}\n\n#{email['body']}"
      end

      def email_qa(question)
        emails, index = email_index
        search = lambda do |query, k = 5|
          index.search(query, k.to_i).map { |doc_id, _| emails[doc_id] }
        end
        result = Adapters.run_email_qa(question, search, @aux_lm)
        answer = result["answer"] || "(no answer found)"
        support = Array(result["support"])
        "Answer: #{answer}\nSupport: #{support.empty? ? '(none)' : support.join(', ')}"
      end

      def daily_digest(date)
        emails = Data.emails_on(date)
        return "No emails on #{date}." if emails.empty?

        Adapters.run_daily_digest(emails, @aux_lm)
      end

      def search_docs(query, k = 5)
        results = doc_index.search(query, k.to_i)
        return "No documents matched #{query.inspect}." if results.empty?

        results.map do |result|
          "#{result['doc_id']}  (#{result['title']})\n#{result['snippet']}"
        end.join("\n\n---\n\n")
      end

      def read_doc(doc_id, start_line = 1)
        window = doc_index.read(doc_id, start_line)
        "Document: #{window['doc_id']} (lines #{window['start_line']}-#{window['end_line']} of #{window['total_lines']})\n" \
          "#{window['text']}"
      end

      def run_terminal(cmd)
        result = Sandbox.run_terminal(
          cmd,
          workspace: @config.workspace,
          timeout: @config.terminal_timeout
        )
        content = +"Exit code: #{result.exit_code.nil? ? 'none' : result.exit_code}\n"
        content << "Timed out: #{result.timed_out ? 'yes' : 'no'}\n"
        content << "Rejected: #{result.rejected ? 'yes' : 'no'}\n"
        content << "Reason: #{result.reason}\n" unless result.reason.empty?
        content << "\nSTDOUT:\n#{result.stdout}\n\nSTDERR:\n#{result.stderr}"
        status = result.ok? ? "ok" : "tool_error"
        ToolResult.new(status: status, content: content)
      end

      def memory_dir
        return nil if @config.memory_dir.nil?

        Pathname(@config.memory_dir.to_s)
      end

      def memory_file
        memory_dir.join("memory.jsonl")
      end

      def remember(fact)
        raise ArgumentError, "No memory directory is configured" if memory_dir.nil?

        FileUtils.mkdir_p(memory_dir)
        File.open(memory_file, "a", encoding: "UTF-8") do |file|
          file.puts(JSON.generate("fact" => fact.to_s, "ts" => Time.now.utc.iso8601))
        end
        "Remembered: #{fact}"
      end

      def recall(query)
        return "No facts are stored yet." if memory_dir.nil? || !memory_file.file?

        facts = memory_file.read(encoding: "UTF-8").lines.filter_map do |line|
          next if line.strip.empty?

          begin
            JSON.parse(line)["fact"]
          rescue JSON::ParserError
            nil
          end
        end
        return "No facts are stored yet." if facts.empty?

        query_tokens = Tokenizer.tokenize(query).uniq
        ranked = facts.map do |fact|
          fact_tokens = Tokenizer.tokenize(fact)
          overlap = query_tokens.count { |token| fact_tokens.include?(token) }
          [overlap, fact]
        end
        ranked.sort_by! { |overlap, fact| [-overlap, fact] }
        top = ranked.first(5).map { |_, fact| fact }
        top.join("\n")
      end

      def ask_user(question)
        raise "No user is available to answer questions" if @config.user.nil?

        @config.user.ask(question)
      end
    end
  end
end

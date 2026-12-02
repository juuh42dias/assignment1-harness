#!/usr/bin/env ruby
# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("lib", __dir__))
require "cs329z_hw1"
require "optparse"
require "pathname"

module Cs329zHw1
  module ShowCLI
    @archive_index = nil
    @archive = nil
    @doc_index = nil

    class << self
      attr_reader :archive_index, :archive, :doc_index

      def archive_index!
        return [@archive, @archive_index] if @archive_index

        @archive = Data.load_emails
        started = Time.now
        @archive_index = Pipelines::Bm25Index.new(@archive.map { |email| Data.email_text(email) })
        warn format("[index built over %d emails in %.1f s]", @archive.length, Time.now - started)
        [@archive, @archive_index]
      end

      def doc_index!
        @doc_index ||= Pipelines::DocIndex.new(Data.load_docs)
      end

      def finish(lm, started)
        usage = lm.usage
        cached = usage["cached_calls"].to_i.positive? ? ", #{usage['cached_calls']} from the cache" : ""
        puts format("\n[%d model calls%s; $%.4f; %.1f s]", usage["calls"], cached, usage["cost_usd"], Time.now - started)
      end

      def email_header(email)
        "#{email['id']}  #{email['date'].to_s[0, 16]}  from #{email['from']}\n  subject: #{email['subject'].to_s.empty? ? '(no subject)' : email['subject']}"
      end

      def priority(args)
        by_id = Data.load_emails.to_h { |email| [email["id"], email] }
        lm = LLM::LM.new(nil, tag: "show/priority")
        started = Time.now
        args.each do |email_id|
          email = by_id[email_id]
          if email.nil?
            puts "#{email_id}: no such email"
            next
          end
          result = Adapters.run_priority(email, lm)
          body = email["body"].to_s.split.join(" ")
          puts email_header(email)
          puts "  body: #{body[0, 300]}#{body.length > 300 ? '...' : ''}"
          puts "  -> #{result['category']}: #{result['reason']}\n\n"
        end
        finish(lm, started)
      end

      def digest(date, labels: false, limit: nil)
        emails = Data.emails_on(date)
        if emails.empty?
          warn "No emails on #{date}. The archive covers 2001-06-01 to 2001-08-31."
          return 1
        end
        total = emails.length
        emails = emails.first(limit) if limit
        puts "Running the digest on #{emails.length} of the #{total} emails of #{date}..."
        lm = LLM::LM.new(nil, tag: "show/digest")
        started = Time.now
        text = Adapters.run_daily_digest(emails, lm)
        puts "\nDigest for #{date} (#{emails.length} emails, #{text.split.length} words):\n\n#{text}"
        if labels
          puts "\nLabels from run_priority:"
          emails.each do |email|
            result = Adapters.run_priority(email, lm)
            puts format("  %-8s %s  %s", result["category"], email["id"], email["subject"].to_s.empty? ? "(no subject)" : email["subject"])
          end
        end
        finish(lm, started)
        0
      end

      def bm25(query, k)
        archive, index = archive_index!
        started = Time.now
        hits = index.search(query, k)
        puts format("bm25(%p, k=%d) -> %d results in %.1f ms\n", query, k, hits.length, (Time.now - started) * 1000)
        hits.each do |doc_id, score|
          email = archive[doc_id]
          words = email["body"].to_s.split
          body = words.first(100).join(" ") + (words.length > 100 ? " ..." : "")
          puts format("%8.3f  %s\n  %s\n", score, email_header(email), body)
        end
        0
      end

      def email_qa(question)
        archive, index = archive_index!
        lm = LLM::LM.new(nil, tag: "show/email_qa")
        started = Time.now
        returned = {}
        hops = 0
        search = lambda do |query, k = 5|
          hops += 1
          hits = index.search(query, k).map { |doc_id, _score| archive[doc_id] }
          puts "search #{hops}: #{query} (k=#{k}, #{hits.length} results)"
          hits.first(5).each { |email| puts "    #{email['id']}  #{email['subject']}" }
          puts "    ... and #{hits.length - 5} more" if hits.length > 5
          hits.each { |email| returned[email["id"]] = email }
          hits
        end
        puts "Question: #{question}\n\n"
        result = Adapters.run_email_qa(question, search, lm)
        puts "\nAnswer: #{result['answer'] || '(none found)'}"
        puts "Support:"
        result["support"].each do |email_id|
          email = returned[email_id]
          puts email ? email_header(email) : "#{email_id}  (not returned by search)"
        end
        finish(lm, started)
        0
      end

      def search_docs(query, k)
        index = doc_index!
        results = index.search(query, k)
        puts format("search_docs(%p, %d) -> %d results\n\n", query, k, results.length)
        results.each { |result| puts "#{result['doc_id']}  (#{result['title']})\n  #{result['snippet']}\n" }
        0
      end

      def print_store(store, label)
        files = Pathname(store).glob("**/*").select(&:file?).sort
        puts "#{label}  #{files.empty? ? '(empty)' : ''}"
        files.each do |file|
          text = file.read(encoding: "UTF-8", invalid: :replace, undef: :replace)
          puts "  #{file.relative_path_from(Pathname(store))}"
          text.each_line { |line| puts "    #{line.chomp}" }
        end
        puts
      end

      def memory(path)
        if path
          store = Pathname(path)
        else
          candidates = Pathname("runs").glob("sim-*").select(&:directory?)
          store = candidates.max_by { |candidate| candidate.mtime }
        end
        if store.nil? || !store.directory?
          warn "No such directory: #{store || 'runs/sim-*'}. Give a memory directory or an evaluation run."
          return 1
        end
        stores = store.glob("*.memory").select(&:directory?).sort
        if stores.empty?
          print_store(store, store.to_s)
        else
          puts "Memory after #{store}: #{stores.length} personas\n\n"
          stores.each { |memory_store| print_store(memory_store, memory_store.basename(".memory").to_s) }
        end
        0
      end
    end

    def self.main(argv = ARGV)
      command = argv.shift
      case command
      when "priority"
        if argv.empty?
          warn "usage: ruby show.rb priority EMAIL_ID [EMAIL_ID ...]"
          return 2
        end
        priority(argv)
      when "digest"
        date = argv.shift
        labels = false
        limit = nil
        OptionParser.new do |opts|
          opts.on("--labels") { labels = true }
          opts.on("--limit N", Integer) { |value| limit = value }
        end.parse!(argv)
        return 2 if date.nil?
        digest(date, labels: labels, limit: limit)
      when "bm25"
        k = 5
        OptionParser.new { |opts| opts.on("--k N", Integer) { |value| k = value } }.parse!(argv)
        query = argv.join(" ")
        return 2 if query.empty?
        bm25(query, k)
      when "email_qa"
        question = argv.join(" ")
        return 2 if question.empty?
        email_qa(question)
      when "search_docs"
        k = 5
        OptionParser.new { |opts| opts.on("--k N", Integer) { |value| k = value } }.parse!(argv)
        query = argv.join(" ")
        return 2 if query.empty?
        search_docs(query, k)
      when "memory"
        memory(argv.shift)
      when nil, "-h", "--help"
        puts <<~TEXT
          Usage: ruby show.rb COMMAND [args]

          Commands:
            priority EMAIL_ID [...]          label one or more emails
            digest DATE [--labels] [--limit N]
            bm25 QUERY [--k N]
            email_qa QUESTION
            search_docs QUERY [--k N]
            memory [DIR]                     show a memory store or an evaluation run
        TEXT
        0
      else
        warn "unknown command #{command.inspect}; run ruby show.rb --help"
        2
      end
    end
  end
end

exit(Cs329zHw1::ShowCLI.main) if $PROGRAM_NAME == __FILE__

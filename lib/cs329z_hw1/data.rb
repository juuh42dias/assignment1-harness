# frozen_string_literal: true

require "json"

module Cs329zHw1
  module Data
    REPO_ROOT = File.expand_path("../..", __dir__)
    EMAILS_PATH = File.join(REPO_ROOT, "data", "emails", "emails.jsonl")
    DOCS_DIR = File.join(REPO_ROOT, "data", "docs")

    @cache = {}

    class << self
      attr_writer :emails_path

      def emails_path
        @emails_path || EMAILS_PATH
      end

      def load_emails
        read_emails.first
      end

      def emails_on(date)
        (read_emails[1][date] || []).dup
      end

      def email_text(email)
        "#{email['subject']}\n#{email['body']}"
      end

      def load_docs
        Dir.glob(File.join(DOCS_DIR, "*.md")).sort_by { |p| File.basename(p, ".md") }.map do |path|
          text = File.read(path, encoding: "UTF-8")
          doc_id = File.basename(path, ".md")
          title = text.lines.map(&:chomp).find { |line| line.start_with?("# ") }
          title = title ? title[2..].strip : doc_id
          { "doc_id" => doc_id, "title" => title, "text" => text }
        end
      end

      def reset_cache!
        @cache = {}
      end

      private

      def read_emails
        path = emails_path
        cached = @cache[path]
        return cached if cached

        unless File.exist?(path)
          raise Errno::ENOENT,
                "#{path} is missing. Run `ruby data/download.rb` to install the email archive."
        end

        emails = []
        by_date = Hash.new { |h, k| h[k] = [] }
        File.foreach(path, encoding: "UTF-8") do |line|
          next if line.strip.empty?

          email = JSON.parse(line)
          emails << email
          by_date[email["date"][0, 10]] << email
        end
        @cache[path] = [emails, by_date]
      end
    end
  end
end

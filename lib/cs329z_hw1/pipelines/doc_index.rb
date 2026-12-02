# frozen_string_literal: true

module Cs329zHw1
  module Pipelines
    class DocIndex
      SNIPPET_TOKENS = 150
      WINDOW_TOKENS = 1500

      attr_reader :docs, :by_id

      def initialize(docs)
        @docs = docs
        @by_id = docs.to_h { |doc| [doc["doc_id"], doc] }
        @bm25 = Bm25Index.new(docs.map { |doc| doc["text"] })
        @tokens = docs.map { |doc| Tokenizer.tokenize(doc["text"]) }
      end

      def search(query, k = 5)
        terms = Tokenizer.tokenize(query)
        return [] if terms.empty?

        hits = @bm25.search(query, [k.to_i, @docs.length].max)
        hits.map do |doc_id, _score|
          snippet = snippet_for(doc_id, terms)
          doc = @docs[doc_id]
          { "doc_id" => doc["doc_id"], "title" => doc["title"], "snippet" => snippet }
        end.first(k.to_i)
      end

      def read(doc_id, start_line = 1)
        doc = @by_id[doc_id]
        raise KeyError, "Unknown document #{doc_id.inspect}" if doc.nil?

        lines = split_lines(doc["text"])
        total = lines.length
        start_line = start_line.to_i
        raise ArgumentError, "start_line must be between 1 and #{total}" if start_line < 1 || start_line > total

        chosen = []
        index = start_line - 1
        while index < total
          candidate = chosen + [lines[index]]
          break if !chosen.empty? && Tokens.count_tokens(candidate.join("\n")) > WINDOW_TOKENS

          chosen = candidate
          index += 1
        end
        {
          "doc_id" => doc_id,
          "start_line" => start_line,
          "end_line" => start_line + chosen.length - 1,
          "total_lines" => total,
          "text" => chosen.join("\n")
        }
      end

      private

      def split_lines(text)
        lines = text.lines(chomp: true)
        lines = [""] if lines.empty?
        lines
      end

      def snippet_for(doc_id, terms)
        tokens = @tokens[doc_id]
        return "" if tokens.empty?

        at = tokens.index { |token| terms.include?(token) } || 0
        half = SNIPPET_TOKENS / 2
        start = [at - half, 0].max
        finish = [start + SNIPPET_TOKENS, tokens.length].min
        start = [finish - SNIPPET_TOKENS, 0].max
        while finish - start > 1 && Tokens.count_tokens(tokens[start...finish].join(" ")) > SNIPPET_TOKENS
          if at - start > finish - 1 - at
            start += 1
          else
            finish -= 1
          end
        end
        tokens[start...finish].join(" ")
      end
    end
  end
end

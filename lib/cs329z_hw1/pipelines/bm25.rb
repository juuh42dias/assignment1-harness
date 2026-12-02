# frozen_string_literal: true

module Cs329zHw1
  module Pipelines
    class Bm25Index
      K1 = 1.5
      B = 0.75
      attr_reader :n, :avgdl, :postings, :doc_lengths

      def initialize(docs)
        @n = docs.length
        @doc_lengths = Array.new(@n, 0)
        @postings = Hash.new { |h, k| h[k] = [] }
        total = 0
        docs.each_with_index do |doc, doc_id|
          tokens = Tokenizer.tokenize(doc)
          @doc_lengths[doc_id] = tokens.length
          total += tokens.length
          counts = Hash.new(0)
          tokens.each { |token| counts[token] += 1 }
          counts.each { |token, tf| @postings[token] << [doc_id, tf] }
        end
        @avgdl = @n.zero? ? 0.0 : total.to_f / @n
      end

      def search(query, k)
        return [] if k.nil? || k <= 0

        terms = Tokenizer.tokenize(query).uniq
        scores = {}
        terms.each do |term|
          postings = @postings[term]
          next if postings.nil? || postings.empty?

          df = postings.length
          idf = Math.log(1.0 + (@n - df + 0.5) / (df + 0.5))
          postings.each do |doc_id, tf|
            dl = @doc_lengths[doc_id]
            denom = tf + K1 * (1 - B + (B * dl / @avgdl))
            scores[doc_id] = (scores[doc_id] || 0.0) + idf * tf * (K1 + 1) / denom
          end
        end
        scores.sort_by { |doc_id, score| [-score, doc_id] }.first(k).map { |doc_id, score| [doc_id, score.to_f] }
      end
    end
  end
end

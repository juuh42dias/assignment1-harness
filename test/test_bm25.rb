# frozen_string_literal: true

require_relative "test_helper"

class Bm25Test < Minitest::Test
  TOY = [
    "apple banana apple",
    "banana cherry",
    "cherry cherry cherry date",
    "Banana, CHERRY!",
    "date egg fig grape"
  ].freeze

  K1 = 1.5
  B = 0.75
  N = 5
  AVGDL = 3.0

  def idf(n)
    Math.log((N - n + 0.5) / (n + 0.5) + 1)
  end

  def term_score(n, tf, length)
    idf(n) * tf * (K1 + 1) / (tf + K1 * (1 - B + (B * length / AVGDL)))
  end


  def toy_search(query, k)
    index = Cs329zHw1::Adapters.run_bm25_build(TOY)
    Cs329zHw1::Adapters.run_bm25_search(index, query, k)
  end

  def assert_results(query, k, expected)
    got = toy_search(query, k)
    assert_equal expected.map(&:first), got.map(&:first), "wrong documents for #{query.inspect}"
    expected.zip(got).each do |(doc_id, want), (_got_id, score)|
      assert_in_delta want, score, 1e-6, "wrong score for document #{doc_id} for #{query.inspect}"
    end
  end

  def test_toy_single_term
    assert_results("apple", 10, [[0, term_score(1, 2, 3)]])
  end

  def test_toy_length_and_tie_break
    assert_results("banana", 10, [
      [1, term_score(3, 1, 2)],
      [3, term_score(3, 1, 2)],
      [0, term_score(3, 1, 3)]
    ])
  end

  def test_toy_two_terms_sum
    assert_results("cherry date", 10, [
      [2, term_score(3, 3, 4) + term_score(2, 1, 4)],
      [4, term_score(2, 1, 4)],
      [1, term_score(3, 1, 2)],
      [3, term_score(3, 1, 2)]
    ])
  end

  def test_toy_tokenization_top_k_and_ties
    assert_results("BANANA... apple?", 1, [[0, term_score(1, 2, 3) + term_score(3, 1, 3)]])
    assert_results("cherry date", 2, [
      [2, term_score(3, 3, 4) + term_score(2, 1, 4)],
      [4, term_score(2, 1, 4)]
    ])
    assert_results("banana", 1, [[1, term_score(3, 1, 2)]])
  end

  def test_toy_k_larger_than_matches_and_unknown_terms
    assert_equal [2, 4], toy_search("date", 100).map(&:first)
    assert_equal [], toy_search("zucchini", 5)
    assert_results("zucchini apple", 5, [[0, term_score(1, 2, 3)]])
    assert_results("apple apple APPLE", 5, [[0, term_score(1, 2, 3)]])
  end

  def test_toy_empty_queries
    ["", "   ", "?!"].each { |query| assert_equal [], toy_search(query, 5) }
  end

  def test_result_types
    got = Cs329zHw1::Adapters.run_bm25_search(Cs329zHw1::Adapters.run_bm25_build(TOY), "cherry", 3)
    assert_instance_of Array, got
    got.each do |doc_id, score|
      assert_instance_of Integer, doc_id
      assert_instance_of Float, score
    end
  end

  def test_empty_documents_are_indexed
    index = Cs329zHw1::Adapters.run_bm25_build(["", "apple", "   ", "apple apple"])
    got = Cs329zHw1::Adapters.run_bm25_search(index, "apple", 10)
    assert_equal [1, 3], got.map(&:first).sort
  end

  def test_search_reads_only_matching_postings
    docs = ["common filler"] * 200_000
    rare = [7, 100_000, 199_999]
    rare.each { |index| docs[index] = "common quokka" }
    index = Cs329zHw1::Adapters.run_bm25_build(docs)
    best = Float::INFINITY
    5.times do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      got = Cs329zHw1::Adapters.run_bm25_search(index, "quokka", 10)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      best = [best, elapsed].min
      assert_equal rare, got.map(&:first)
    end
    assert_operator best, :<, 0.002, "rare-term query took #{best * 1000} ms"
  end

  ARCHIVE_CACHE = {}

  def archive_index
    ARCHIVE_CACHE[:archive] ||= Cs329zHw1::Data.load_emails
    unless ARCHIVE_CACHE[:index]
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      ARCHIVE_CACHE[:index] = Cs329zHw1::Adapters.run_bm25_build(ARCHIVE_CACHE[:archive].map { |email| Cs329zHw1::Data.email_text(email) })
      ARCHIVE_CACHE[:seconds] = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end
    ARCHIVE_CACHE[:index]
  end

  def test_archive_build_time
    archive_index
    assert_operator ARCHIVE_CACHE[:seconds], :<, 15.0
  end

  def test_archive_recall
    index = archive_index
    archive = ARCHIVE_CACHE[:archive]
    queries = load_fixture("bm25_queries.json")
    recalls = queries.map do |item|
      top = Cs329zHw1::Adapters.run_bm25_search(index, item["query"], 10).map { |doc_id, _| archive[doc_id]["id"] }
      found = item["relevant"].count { |email_id| top.include?(email_id) }
      found.to_f / item["relevant"].length
    end
    recall = recalls.sum / recalls.length
    assert_operator recall, :>=, 0.90, "mean recall@10 is #{recall}"
  end

  def test_archive_sorted_and_unique
    index = archive_index
    load_fixture("bm25_queries.json").each do |item|
      got = Cs329zHw1::Adapters.run_bm25_search(index, item["query"], 50)
      assert_equal got.sort_by { |doc_id, score| [-score, doc_id] }, got
      assert_equal got.length, got.map(&:first).uniq.length
    end
  end

  def test_archive_query_time
    index = archive_index
    queries = load_fixture("bm25_queries.json").map { |item| item["query"] }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    queries.each { |query| Cs329zHw1::Adapters.run_bm25_search(index, query, 10) }
    mean = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) / queries.length
    assert_operator mean, :<, 0.020, "mean query time is #{mean * 1000} ms"
  end
end

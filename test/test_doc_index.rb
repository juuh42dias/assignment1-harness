# frozen_string_literal: true

require_relative "test_helper"

class DocIndexTest < Minitest::Test
  SNIPPET_MAX_TOKENS = 150
  WINDOW_MAX_TOKENS = 1500
  SNIPPET_SHARED_RUN = 4

  QUERIES = [
    "parental leave",
    "password length",
    "meal limit travel",
    "on-call stipend",
    "API rate limit",
    "office days hybrid",
    "firmware update error code"
  ].freeze

  INDEX_CACHE = {}

  def docs
    @docs ||= Cs329zHw1::Data.load_docs
  end

  def docs_by_id
    @docs_by_id ||= docs.to_h { |doc| [doc["doc_id"], doc] }
  end

  def index
    INDEX_CACHE[:index] ||= Cs329zHw1::Adapters.run_build_doc_index(docs)
  end

  def search(query, k = 5)
    results = Cs329zHw1::Adapters.run_search_docs(index, query, k)
    assert_instance_of Array, results
    results
  end

  def read(doc_id, start_line = 1)
    window = Cs329zHw1::Adapters.run_read_doc(index, doc_id, start_line)
    assert_instance_of Hash, window
    %w[doc_id start_line end_line total_lines text].each do |key|
      assert_includes window.keys, key
    end
    window
  end

  def shares_run?(snippet, text, n)
    s = Cs329zHw1::Tokenizer.tokenize(snippet)
    t = Cs329zHw1::Tokenizer.tokenize(text)
    runs = t.each_cons(n).to_h { |run| [run, true] }
    s.each_cons(n).any? { |run| runs.key?(run) }
  end

  def single_document_terms(limit = 6)
    homes = Hash.new { |hash, key| hash[key] = [] }
    docs.each do |doc|
      Cs329zHw1::Tokenizer.tokenize(doc["text"]).uniq.each { |term| homes[term] << doc["doc_id"] }
    end
    pairs = homes.select { |term, ids| ids.uniq.length == 1 && term.length >= 7 && term.match?(/\A[a-z]+\z/) }
                 .map { |term, ids| [term, ids.first] }
                 .sort
    step = [pairs.length / limit, 1].max
    pairs.each_slice(step).map(&:first).first(limit)
  end

  def check_window(window, doc, start_line)
    lines = doc["text"].lines(chomp: true)
    doc_id = doc["doc_id"]
    assert_equal doc_id, window["doc_id"]
    assert_equal lines.length, window["total_lines"]
    assert_equal start_line, window["start_line"]
    assert_operator window["end_line"], :>=, start_line
    assert_operator window["end_line"], :<=, lines.length
    expected = lines[start_line - 1...window["end_line"]]
    assert_equal expected.join("\n"), window["text"]
    assert_operator Cs329zHw1::Tokens.count_tokens(window["text"]), :<=, WINDOW_MAX_TOKENS
  end

  def test_search_results_have_the_right_shape_and_point_to_real_documents
    QUERIES.each do |query|
      results = search(query, 5)
      refute_empty results, "no results for #{query.inspect}"
      assert_operator results.length, :<=, 5
      results.each do |result|
        assert_includes result.keys, "doc_id"
        assert_includes result.keys, "title"
        assert_includes result.keys, "snippet"
        assert_includes docs_by_id.keys, result["doc_id"]
        assert_equal docs_by_id[result["doc_id"]]["title"], result["title"]
        assert_kind_of String, result["snippet"]
        refute_empty result["snippet"].strip
      end
    end
  end

  def test_snippets_are_short_and_come_from_the_document
    QUERIES.each do |query|
      search(query, 5).each do |result|
        size = Cs329zHw1::Tokens.count_tokens(result["snippet"])
        assert_operator size, :<=, SNIPPET_MAX_TOKENS, "snippet is #{size} tokens"
        assert shares_run?(result["snippet"], docs_by_id[result["doc_id"]]["text"], SNIPPET_SHARED_RUN),
               "snippet for #{result['doc_id']} does not quote its document"
      end
    end
  end

  def test_a_word_found_in_one_document_finds_that_document
    pairs = single_document_terms
    refute_empty pairs
    pairs.each do |term, doc_id|
      results = search(term, 3)
      refute_empty results, "#{term.inspect} occurs only in #{doc_id}"
      assert_equal doc_id, results.first["doc_id"]
      assert_includes Cs329zHw1::Tokenizer.tokenize(results.first["snippet"]), term
    end
  end

  def test_search_returns_at_most_k_results
    [1, 2, 8].each do |k|
      results = search("policy employees", k)
      assert_operator results.length, :>=, 1
      assert_operator results.length, :<=, k
    end
  end

  def test_no_match_is_an_empty_list
    ["zzqxv wvvqk", "qqqqzzzz", ""].each { |query| assert_equal [], search(query, 5) }
  end

  def test_search_is_stable
    QUERIES.first(3).each { |query| assert_equal search(query, 5), search(query, 5) }
  end

  def test_read_doc_first_window
    docs.each { |doc| check_window(read(doc["doc_id"], 1), doc, 1) }
  end

  def test_read_doc_default_start_line_is_1
    doc = docs_by_id["employee-handbook"]
    check_window(Cs329zHw1::Adapters.run_read_doc(index, "employee-handbook"), doc, 1)
  end

  def test_read_doc_from_the_middle
    doc = docs_by_id["employee-handbook"]
    total = doc["text"].lines(chomp: true).length
    [2, 57, total / 2, total].each { |start| check_window(read("employee-handbook", start), doc, start) }
  end

  def test_long_document_needs_several_windows
    window = read("employee-handbook", 1)
    assert_operator window["end_line"], :<, window["total_lines"]
  end

  def test_consecutive_windows_cover_the_document_without_gaps
    docs.each do |doc|
      total = doc["text"].lines(chomp: true).length
      start = 1
      collected = []
      windows = 0
      while start <= total
        window = read(doc["doc_id"], start)
        check_window(window, doc, start)
        collected.concat(doc["text"].lines(chomp: true)[start - 1...window["end_line"]])
        start = window["end_line"] + 1
        windows += 1
        assert_operator windows, :<=, total
      end
      assert_equal doc["text"].lines(chomp: true), collected
    end
  end

  def test_start_line_outside_the_document_raises
    [0, -3, 100_000].each do |start|
      assert_raises(ArgumentError, KeyError) { read("employee-handbook", start) }
    end
  end

  def test_start_line_one_past_the_end_raises
    total = docs_by_id["pto-policy"]["text"].lines(chomp: true).length
    read("pto-policy", total)
    assert_raises(ArgumentError) { read("pto-policy", total + 1) }
  end

  def test_unknown_doc_id_raises
    ["no-such-document", "", "employee-handbook.md", "EMPLOYEE-HANDBOOK"].each do |doc_id|
      assert_raises(KeyError) { read(doc_id, 1) }
    end
  end

  def test_read_doc_is_stable
    assert_equal read("it-security-policy", 20), read("it-security-policy", 20)
  end
end

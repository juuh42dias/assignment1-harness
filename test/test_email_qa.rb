# frozen_string_literal: true

require_relative "test_helper"

class EmailQaTest < Minitest::Test
  HOP_BUDGET = 3

  class FakeSearch
    attr_reader :queries, :returned_ids

    def initialize(empty: false)
      @empty = empty
      @queries = []
      @returned_ids = []
    end

    def call(query, k = 5)
      @queries << query
      return [] if @empty

      emails = []
      k.times do
        n = @returned_ids.length + 1
        email = {
          "id" => format("em-8%04d", n),
          "thread_id" => format("th-8%04d", n),
          "reply_to" => nil,
          "from" => "person#{n}@cardinal.example",
          "to" => ["sam.lee@cardinal.example"],
          "date" => format("2001-05-%02dT09:00:00Z", 1 + (n % 28)),
          "subject" => n % 4 == 0 ? "" : "Status note #{n}",
          "body" => "Note #{n}: the review moved to room #{100 + n}.\n"
        }
        @returned_ids << email["id"]
        emails << email
      end
      emails
    end
  end

  REPLIES = {
    "garbage" => "%%% <<>> lorem ipsum {]",
    "empty" => "",
    "wants_search_1" => "SEARCH: budget review room",
    "wants_search_2" => "I need more information. Next query: budget review room",
    "wants_search_3" => '{"action": "search", "query": "budget review room"}',
    "wants_search_4" => "<search>budget review room</search>",
    "unknown_id" => "The answer is room 101, based on em-99999 and em-00000.",
    "every_keyword" => "ANSWER SEARCH QUERY FINAL SUPPORT em-99999 answer: search: query: final:",
    "long" => "I am not sure. " * 300
  }.freeze

  def check_shape(result, search)
    assert_instance_of Hash, result
    assert_includes result.keys, "answer"
    assert_includes result.keys, "support"
    assert result["answer"].nil? || result["answer"].is_a?(String)
    assert_instance_of Array, result["support"]
    result["support"].each { |id| assert_instance_of String, id }
    unknown = result["support"] - search.returned_ids
    assert_empty unknown, "support contains ids search did not return: #{unknown.inspect}"
  end

  def test_hop_budget_and_shape_for_any_reply
    REPLIES.each do |name, reply|
      search = FakeSearch.new
      lm = Cs329zHw1::LLM::ScriptedLM.new([reply], repeat_last: true)
      result = Cs329zHw1::Adapters.run_email_qa("Which room did the budget review move to?", search, lm)
      assert_operator search.queries.length, :<=, HOP_BUDGET, "reply #{name} exceeded the hop budget"
      check_shape(result, search)
    end
  end

  def test_search_returns_nothing
    %w[garbage wants_search_1 unknown_id].each do |name|
      search = FakeSearch.new(empty: true)
      lm = Cs329zHw1::LLM::ScriptedLM.new([REPLIES.fetch(name)], repeat_last: true)
      result = Cs329zHw1::Adapters.run_email_qa("Which room did the budget review move to?", search, lm)
      assert_operator search.queries.length, :<=, HOP_BUDGET
      check_shape(result, search)
    end
  end
end

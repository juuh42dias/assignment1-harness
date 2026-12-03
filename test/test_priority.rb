# frozen_string_literal: true

require_relative "test_helper"

class PriorityTest < Minitest::Test
  CATEGORIES = %w[urgent normal ignore unknown].freeze

  EMAILS = [
    {
      "id" => "em-90001",
      "thread_id" => "th-90001",
      "reply_to" => nil,
      "from" => "dana.ortiz@cardinal.example",
      "to" => ["sam.lee@cardinal.example"],
      "date" => "2001-05-14T15:02:00Z",
      "subject" => "Need your sign-off on the Q2 forecast by 5pm today",
      "body" => "Sam,\n\nFinance closes the book at 5pm. Please reply with your approval.\n\nDana"
    },
    {
      "id" => "em-90002",
      "thread_id" => "th-90002",
      "reply_to" => nil,
      "from" => "deals@officesupplies.example",
      "to" => ["sam.lee@cardinal.example"],
      "date" => "2001-05-14T16:40:00Z",
      "subject" => "",
      "body" => "Here is our forecast\n\n "
    }
  ].freeze

  REPLIES = {
    "plain_word" => "urgent",
    "upper_case" => "IGNORE",
    "mixed_case_sentence" => "I would say this one is Normal.",
    "two_categories" => "This is either urgent or normal, it is hard to say.",
    "all_three" => "urgent? normal? ignore? I cannot decide.",
    "garbage" => "%%% <<>> lorem ipsum 12345 {]",
    "empty" => "",
    "whitespace" => "  \n\n\t ",
    "refusal" => "I'm sorry, I can't help with that.",
    "json_wrong_label" => '{"label": "high", "why": "deadline today"}',
    "json_like" => '{"category": "urgent", "reason": "deadline today"}',
    "long_multiline" => "Let me think.\n\n" + ("The sender wants something. " * 80) + "\n\nFinal: normal"
  }.freeze

  NO_LABEL = %w[garbage empty whitespace refusal json_wrong_label].freeze

  def check_contract(result, reply)
    assert_instance_of Hash, result
    assert_includes result.keys, "category"
    assert_includes result.keys, "reason"
    assert_includes CATEGORIES, result["category"]
    assert_instance_of String, result["reason"]
    refute_empty result["reason"].strip
  end

  def test_contract_holds_for_any_reply
    REPLIES.each do |name, reply|
      EMAILS.each do |email|
        lm = Cs329zHw1::LLM::ScriptedLM.new([reply], repeat_last: true)
        result = Cs329zHw1::Adapters.run_priority(email, lm)
        check_contract(result, reply)
        assert_operator lm.calls.length, :>=, 1
        assert_equal "unknown", result["category"] if NO_LABEL.include?(name)
      end
    end
  end

  def test_email_is_not_modified
    email = { "id" => EMAILS[0]["id"], "to" => EMAILS[0]["to"].dup }.merge(EMAILS[0])
    before = Marshal.load(Marshal.dump(email))
    Cs329zHw1::Adapters.run_priority(email, Cs329zHw1::LLM::ScriptedLM.new(["normal"], repeat_last: true))
    assert_equal before, email
  end
end

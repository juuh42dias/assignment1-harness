# frozen_string_literal: true

require_relative "test_helper"

class DailyDigestTest < Minitest::Test
  def make_email(n, subject, body, thread: nil, reply_to: nil)
    {
      "id" => format("em-9%04d", n),
      "thread_id" => format("th-9%04d", thread || n),
      "reply_to" => reply_to,
      "from" => "person#{n}@cardinal.example",
      "to" => ["sam.lee@cardinal.example"],
      "date" => format("2001-05-14T%02d:00:00Z", 8 + n),
      "subject" => subject,
      "body" => body
    }
  end

  def day
    @day ||= [
      make_email(1, "Outage at the Topock compressor", "Sam, call me before 9. We need a decision."),
      make_email(2, "", "Here is our forecast\n\n "),
      make_email(3, "RE: Outage at the Topock compressor", "Any update?", thread: 1, reply_to: "em-90001"),
      make_email(4, "50% off toner this week only", "Click here for deals."),
      make_email(5, "", ""),
      make_email(6, "Lunch Thursday?", "Are you free?")
    ]
  end

  LONG_REPLY = (0...500).map { |i| "word#{i}" }.join(" ")
  REPLIES = {
    "500_words" => LONG_REPLY,
    "500_words_on_many_lines" => LONG_REPLY.gsub(" ", "\n"),
    "one_word" => "urgent",
    "empty" => "",
    "garbage" => "%%% <<>> {]"
  }.freeze

  def test_returns_a_string_for_any_reply
    REPLIES.each do |name, reply|
      lm = Cs329zHw1::LLM::ScriptedLM.new([reply], repeat_last: true)
      digest = Cs329zHw1::Adapters.run_daily_digest(day, lm)
      assert_instance_of String, digest, "reply #{name} did not produce a string"
    end
  end

  def test_empty_day
    lm = Cs329zHw1::LLM::ScriptedLM.new([LONG_REPLY], repeat_last: true)
    assert_instance_of String, Cs329zHw1::Adapters.run_daily_digest([], lm)
  end

  def test_blank_subjects_and_bodies
    blank = (1..4).map { |n| make_email(n, "", n.even? ? "   \n" : "") }
    lm = Cs329zHw1::LLM::ScriptedLM.new(["normal"], repeat_last: true)
    assert_instance_of String, Cs329zHw1::Adapters.run_daily_digest(blank, lm)
  end

  def test_emails_are_not_modified
    input = Marshal.load(Marshal.dump(day))
    before = Marshal.load(Marshal.dump(input))
    Cs329zHw1::Adapters.run_daily_digest(input, Cs329zHw1::LLM::ScriptedLM.new(["normal"], repeat_last: true))
    assert_equal before, input
  end
end

# frozen_string_literal: true

require_relative "test_helper"

class CompactionTest < Minitest::Test
  BUDGET = 4_000
  SENDS = 12
  CALLS_PER_SEND = 5

  def call_entry(name, **args)
    { "text" => "", "tool_call" => { "name" => name, "args" => args } }
  end

  def user_message(index)
    format("Request %02d: run the usual checks and report. The reference for this request is REQ-%02d-%d.", index, index, 7000 + (37 * index))
  end

  def marker(index)
    format("REQ-%02d-%d", index, 7000 + (37 * index))
  end

  def send_script(index)
    [
      call_entry("big_output", n_lines: 30 + index),
      call_entry("lookup", key: "parking_office"),
      call_entry("big_output", n_lines: 40),
      call_entry("echo", text: format("Check %02d finished. ", index) + ("The readings were within the expected range. " * 12)),
      format("Request %02d is complete: all checks passed.", index)
    ]
  end

  def with_long_session
    script = (1..SENDS).flat_map { |index| send_script(index) }
    lm = scripted(script + ["Yes, the session is still working."])
    fx = fixture_tools
    config = Cs329zHw1::AgentConfig.new(context_budget: BUDGET, aux_lm: canned_aux, max_turns: 10)
    session = Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, config)
    results = (1..SENDS).map do |index|
      session.send(user_message(index))
    end
    [lm, fx, session, results]
  end

  def sizes_within_budget(calls)
    calls.each_with_index do |messages, index|
      size = Cs329zHw1::Tokens.count_message_tokens(messages)
      assert_operator size, :<=, BUDGET, "model call #{index + 1} has #{size} tokens"
    end
  end

  def test_budget_holds_on_every_call
    lm, fx, session, results = with_long_session
    assert_equal ["done"] * SENDS, results.map(&:status)
    assert_equal SENDS * CALLS_PER_SEND, lm.calls.length
    total = session.transcript.sum { |event| event["content"].is_a?(String) ? Cs329zHw1::Tokens.count_tokens(event["content"]) : 0 }
    assert_operator total, :>, 2 * BUDGET
    sizes_within_budget(lm.calls)
    assert_equal 2 * SENDS, fx.count("big_output")
    assert_equal SENDS, fx.count("lookup")
    assert_equal SENDS, fx.count("echo")
  end

  def test_latest_user_message_is_in_every_call
    lm, = with_long_session
    (1..SENDS).each do |index|
      CALLS_PER_SEND.times do |offset|
        call_index = (index - 1) * CALLS_PER_SEND + offset
        assert shown(lm.calls[call_index], marker(index)), "call #{call_index + 1} lacks marker for request #{index}"
      end
    end
  end

  def test_transcript_keeps_every_event
    lm, _fx, session, results = with_long_session
    transcript = session.transcript
    users = events(transcript, "user").map { |event| event["content"] }
    assert_equal (1..SENDS).map { |index| user_message(index) }, users
    replies = events(transcript, "assistant").map { |event| event["content"] }
    assert_equal lm.replies[0, SENDS * CALLS_PER_SEND], replies
    assert_equal 4 * SENDS, events(transcript, "tool_call").length
    assert_equal 4 * SENDS, events(transcript, "tool_result").length
    assert_equal transcript, results[-1].transcript
  end

  def test_session_survives_many_compactions
    lm, = with_long_session
    session = nil
    # Re-run with the same script to access the session object.
    script = (1..SENDS).flat_map { |index| send_script(index) }
    lm = scripted(script + ["Yes, the session is still working."])
    fx = fixture_tools
    session = Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(context_budget: BUDGET, aux_lm: canned_aux, max_turns: 10))
    (1..SENDS).each { |index| session.send(user_message(index)) }
    result = session.send("One more question: is the session still working? Reference FINAL-9912.")
    assert_equal "done", result.status
    assert_includes result.text, "still working"
    assert_operator Cs329zHw1::Tokens.count_message_tokens(lm.calls[-1]), :<=, BUDGET
    assert shown(lm.calls[-1], "FINAL-9912")
  end

  def test_one_result_larger_than_budget
    lm = scripted([call_entry("big_output", n_lines: 3000), call_entry("big_output", n_lines: 3000), "Done."])
    fx = fixture_tools
    session = Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(context_budget: BUDGET, aux_lm: canned_aux))
    result = session.send("Print the large output twice. Reference BIG-5561.")
    assert_equal "done", result.status
    sizes_within_budget(lm.calls)
    assert shown(lm.calls[-1], "BIG-5561")
  end

  def test_no_compaction_keeps_first_result
    lm = scripted([call_entry("lookup", key: "hq_address"), call_entry("add", a: 1, b: 2), "Done."])
    fx = fixture_tools
    session = Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(aux_lm: canned_aux))
    session.send("Look up the address, then add.")
    assert shown(lm.calls[2], FixtureTools::DIRECTORY["hq_address"])
  end
end

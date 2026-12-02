# frozen_string_literal: true

require_relative "test_helper"

class AgentLoopTest < Minitest::Test
  KNOWN_TYPES = %w[user assistant tool_call tool_result error].freeze

  def make_session(lm, fx = nil, **config)
    fx ||= fixture_tools
    config[:aux_lm] ||= canned_aux
    [Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(**config)), fx]
  end

  def send_message(session, text)
    session.send(text)
  end

  def two_calls_reply
    first = Cs329zHw1::Adapters.run_format_tool_call("", Cs329zHw1::ToolCall.new("add", { "a" => 1, "b" => 2 }))
    second = Cs329zHw1::Adapters.run_format_tool_call("", Cs329zHw1::ToolCall.new("echo", { "text" => "second" }))
    first + "\n" + second
  end

  def malformed(kind)
    case kind
    when "unparseable" then two_calls_reply
    when "unknown_tool" then call_entry("no_such_tool", "", x: 1)
    when "invalid_args" then call_entry("add", "", a: 1)
    else raise ArgumentError, kind
    end
  end

  def truncated(text)
    lambda do |_messages|
      raise Cs329zHw1::LLM::OutputTruncated.new(text, model: "scripted", max_tokens: 10, output_tokens: 10)
    end
  end

  def known(transcript)
    transcript.select { |event| KNOWN_TYPES.include?(event["type"]) }
  end

  def types_of(transcript)
    known(transcript).map { |event| event["type"] }
  end

  def test_plain_answer
    lm = scripted(["The office opens at 8 am."])
    session, fx = make_session(lm)
    result = send_message(session, "When does the office open?")
    assert_equal "done", result.status
    assert_equal 1, lm.calls.length
    assert_includes result.text, "The office opens at 8 am."
    assert_equal [], fx.calls
    assert_equal [
      { "type" => "user", "content" => "When does the office open?" },
      { "type" => "assistant", "content" => lm.replies[0] }
    ], known(session.transcript)
  end

  def test_first_model_call_has_tools_and_user_message
    lm = scripted(["Hello."])
    session, = make_session(lm)
    send_message(session, "A message with the marker QX-7719.")
    messages = lm.calls[0]
    FixtureTools::TOOL_NAMES.each { |name| assert_includes messages[0]["content"], name }
    assert shown(messages, "QX-7719")
  end

  def test_tool_call_then_answer
    lm = scripted([call_entry("lookup", "Looking it up.", key: "it_helpdesk"), "It is extension 4410."])
    session, fx = make_session(lm)
    result = send_message(session, "What is the helpdesk extension?")
    assert_equal "done", result.status
    assert_equal 2, lm.calls.length
    assert_equal [["lookup", { key: "it_helpdesk" }]], fx.calls
    output = FixtureTools::DIRECTORY["it_helpdesk"]
    assert shown(lm.calls[1], output)
    assert_includes result.text, "It is extension 4410."
    assert_equal %w[user assistant tool_call tool_result assistant], types_of(session.transcript)
    _, first_reply, tool_call, tool_result, last_reply = known(session.transcript)
    assert_equal lm.replies[0], first_reply["content"]
    assert_equal lm.replies[1], last_reply["content"]
    assert_equal "lookup", tool_call["name"]
    assert_equal({ "key" => "it_helpdesk" }, tool_call["args"])
    assert_equal "lookup", tool_result["name"]
    assert_equal "ok", tool_result["status"]
    assert_includes tool_result["content"], output
    assert shown(lm.calls[1], tool_result["content"])
  end

  def test_several_steps
    lm = scripted([call_entry("add", "", a: 17, b: 25), call_entry("lookup", "", key: "parking_office"),
                   call_entry("write_note", "", text: "sum is 42"), "All three steps are finished."])
    session, fx = make_session(lm)
    result = send_message(session, "Do the three steps.")
    assert_equal "done", result.status
    assert_equal 4, lm.calls.length
    assert_equal [["add", { a: 17, b: 25 }], ["lookup", { key: "parking_office" }], ["write_note", { text: "sum is 42" }]], fx.calls
    ["42", FixtureTools::DIRECTORY["parking_office"], "saved note 1"].each_with_index do |output, index|
      assert shown(lm.calls[index + 1], output)
    end
    assert_equal ["user"] + ["assistant", "tool_call", "tool_result"] * 3 + ["assistant"], types_of(session.transcript)
    assert_equal %w[ok ok ok], events(session.transcript, "tool_result").map { |event| event["status"] }
  end

  def test_earlier_results_stay_visible
    lm = scripted([call_entry("lookup", "", key: "hq_address"), call_entry("add", "", a: 1, b: 2), "Done."])
    session, = make_session(lm)
    send_message(session, "Look up the address, then add.")
    assert shown(lm.calls[2], FixtureTools::DIRECTORY["hq_address"])
  end

  def test_tool_error_and_recovery
    lm = scripted([call_entry("fail"), "The tool failed, so I cannot complete that."])
    session, = make_session(lm)
    result = send_message(session, "Run the failing tool.")
    assert_equal "done", result.status
    assert_equal 2, lm.calls.length
    results = events(session.transcript, "tool_result")
    assert_equal 1, results.length
    assert_equal "tool_error", results[0]["status"]
    assert_includes results[0]["content"], FixtureTools::FAIL_MESSAGE
    assert shown(lm.calls[1], FixtureTools::FAIL_MESSAGE)
  end

  def test_tool_errors_do_not_count_as_malformed
    lm = scripted([call_entry("fail")] * 4 + ["Giving up on that tool."])
    session, fx = make_session(lm)
    result = send_message(session, "Keep trying the failing tool.")
    assert_equal "done", result.status
    assert_equal 5, lm.calls.length
    assert_equal 4, fx.count("fail")
  end

  def test_malformed_reply_then_recovery
    %w[unparseable unknown_tool invalid_args].each do |kind|
      lm = scripted([malformed(kind), call_entry("echo", "", text: "recovered"), "Recovered and finished."])
      session, fx = make_session(lm)
      result = send_message(session, "Do the task.")
      assert_equal "done", result.status
      assert_equal 3, lm.calls.length
      assert_equal [["echo", { text: "recovered" }]], fx.calls
      if kind == "unparseable"
        assert_equal %w[user assistant error], types_of(session.transcript).first(3)
        feedback = events(session.transcript, "error")[0]["content"]
      else
        results = events(session.transcript, "tool_result")
        assert_equal kind, results[0]["status"]
        feedback = results[0]["content"]
      end
      refute_empty feedback.strip
      assert shown(lm.calls[1], feedback)
    end
  end

  def test_truncation_then_recovery
    lm = scripted([truncated("I will call echo with"), call_entry("echo", "", text: "recovered"), "Recovered and finished."])
    session, fx = make_session(lm)
    result = send_message(session, "Do the task.")
    assert_equal "done", result.status
    assert_equal 3, lm.calls.length
    assert_equal [["echo", { text: "recovered" }]], fx.calls
    errors = events(session.transcript, "error")
    refute_empty errors
    refute_empty errors[0]["content"].strip
  end

  def test_malformed_counter_resets
    lm = scripted([malformed("unparseable"), malformed("unknown_tool"), call_entry("echo", "", text: "ok"),
                   malformed("invalid_args"), malformed("unparseable"), "Finished."])
    session, = make_session(lm)
    result = send_message(session, "Do the task.")
    assert_equal "done", result.status
    assert_equal 6, lm.calls.length
  end

  def test_three_consecutive_malformed_replies_end_send
    [%w[unparseable unparseable unparseable], %w[unknown_tool unknown_tool unknown_tool],
     %w[invalid_args invalid_args invalid_args], %w[invalid_args unparseable unknown_tool]].each do |kinds|
      lm = scripted(kinds.map { |kind| malformed(kind) } + ["This reply must not be requested."] * 3)
      session, fx = make_session(lm)
      result = send_message(session, "Do the task.")
      assert_equal "malformed", result.status
      assert_equal 3, lm.calls.length
      assert_equal [], fx.calls
      refute_empty result.text.strip
    end
  end

  def test_session_usable_after_malformed_stop
    lm = scripted([malformed("unparseable")] * 3 + ["Here is a normal answer."])
    session, = make_session(lm)
    assert_equal "malformed", send_message(session, "First request.").status
    assert_equal "done", send_message(session, "Second request.").status
    assert_equal 4, lm.calls.length
  end

  def test_model_exception_propagates
    lm = scripted([call_entry("echo", "", text: "once")])
    session, = make_session(lm)
    assert_raises(Cs329zHw1::LLM::ScriptExhausted) { send_message(session, "Echo, then answer.") }
    assert_equal 2, lm.calls.length
  end

  def test_max_turns
    [1, 4].each do |max_turns|
      lm = scripted([call_entry("echo", "", text: "again")], repeat_last: true)
      session, = make_session(lm, max_turns: max_turns)
      result = send_message(session, "Loop forever.")
      assert_equal "max_turns", result.status
      assert_equal max_turns, lm.calls.length
      refute_empty result.text.strip
    end
  end

  def test_answer_on_last_allowed_turn
    lm = scripted([call_entry("echo", "", text: "x"), call_entry("echo", "", text: "y"), "Final answer."])
    session, = make_session(lm, max_turns: 3)
    assert_equal "done", send_message(session, "Three turns.").status
    assert_equal 3, lm.calls.length
  end

  def test_max_turns_each_send
    lm = scripted([call_entry("echo", "", text: "1"), "First done.", call_entry("echo", "", text: "2"), "Second done."])
    session, = make_session(lm, max_turns: 2)
    assert_equal "done", send_message(session, "First.").status
    assert_equal "done", send_message(session, "Second.").status
    assert_equal 4, lm.calls.length
  end

  def test_token_budget_stops_before_next_call
    lm = scripted([call_entry("echo", "", text: "again")], repeat_last: true)
    session, = make_session(lm, token_budget: 1)
    result = send_message(session, "Loop forever.")
    assert_equal "token_budget", result.status
    assert_equal 1, lm.calls.length
    refute_empty result.text.strip
  end

  def test_token_budget_crossing_final_answer_is_done
    lm = scripted(["A complete answer."])
    session, = make_session(lm, token_budget: 1)
    assert_equal "done", send_message(session, "One call is enough.").status
    assert_equal 1, lm.calls.length
  end

  def test_token_budget_stops_at_right_call
    probe = scripted(["ok"])
    probe_session, = make_session(probe)
    send_message(probe_session, "Loop forever.")
    budget = 4 * Cs329zHw1::Tokens.count_message_tokens(probe.calls[0]) + 400

    lm = scripted([call_entry("big_output", "", n_lines: 10)], repeat_last: true)
    session, = make_session(lm, token_budget: budget, max_turns: 200)
    result = send_message(session, "Loop forever.")
    assert_equal "token_budget", result.status
    refute_empty result.text.strip
    spent = lm.calls.each_with_index.map do |messages, index|
      Cs329zHw1::Tokens.count_message_tokens(messages) + Cs329zHw1::Tokens.count_tokens(lm.replies[index])
    end
    total = spent.sum
    before_last = spent[0...-1].sum
    assert_operator before_last, :<, budget
    assert_operator total, :>=, budget
  end

  def test_second_send_sees_first_exchange
    lm = scripted(["Noted, badge 58213.", "Your badge number is 58213."])
    session, = make_session(lm)
    assert_equal "done", send_message(session, "My badge number is 58213. Remember the code word HERON.").status
    assert_equal "done", send_message(session, "What is my badge number?").status
    assert_equal 2, lm.calls.length
    assert shown(lm.calls[1], "HERON")
    assert shown(lm.calls[1], "Noted, badge 58213.")
    assert shown(lm.calls[1], "What is my badge number?")
  end

  def test_second_send_sees_earlier_tool_results
    lm = scripted([call_entry("lookup", "", key: "guest_wifi"), "I looked it up.", "As found before."])
    session, = make_session(lm)
    send_message(session, "Look up the wifi.")
    send_message(session, "What was it again?")
    assert shown(lm.calls[2], FixtureTools::DIRECTORY["guest_wifi"])
  end

  def test_transcript_append_only
    lm = scripted([call_entry("add", "", a: 2, b: 3), "Five.", call_entry("echo", "", text: "hi"), "Done."])
    session, = make_session(lm)
    send_message(session, "Add 2 and 3.")
    before = Marshal.load(Marshal.dump(session.transcript))
    send_message(session, "Now echo hi.")
    after = session.transcript
    assert_equal before, after[0, before.length]
    assert_equal ["user", "assistant", "tool_call", "tool_result", "assistant"] * 2, types_of(after)
    assert_equal ["Add 2 and 3.", "Now echo hi."], events(after, "user").map { |event| event["content"] }
  end

  def test_result_transcript_is_a_copy
    lm = scripted([call_entry("add", "", a: 2, b: 3), "Five.", "Second answer."])
    session, = make_session(lm)
    first = send_message(session, "Add 2 and 3.")
    assert_equal session.transcript, first.transcript
    at_return = Marshal.load(Marshal.dump(first.transcript))
    second = send_message(session, "Another message.")
    assert_equal at_return, first.transcript
    assert_equal session.transcript, second.transcript
    assert_operator second.transcript.length, :>, first.transcript.length
    assert_equal first.transcript, second.transcript[0, first.transcript.length]
  end

  def test_two_sessions_do_not_share
    lm1 = scripted(["First session answer."])
    lm2 = scripted(["Second session answer."])
    session1, = make_session(lm1)
    session2, = make_session(lm2)
    send_message(session1, "The marker is ZK-4402.")
    send_message(session2, "Hello.")
    refute shown(lm2.calls[0], "ZK-4402")
    assert_equal 1, events(session2.transcript, "user").length
  end

  def test_auto_mode_and_set_mode
    lm = scripted([call_entry("write_note", "", text: "auto mode note"), "Saved."])
    session, fx = make_session(lm, mode: "auto")
    session.set_mode("confirm")
    session.set_mode("auto")
    assert_equal "done", send_message(session, "Save a note.").status
    assert_equal ["auto mode note"], fx.notes
  end
end

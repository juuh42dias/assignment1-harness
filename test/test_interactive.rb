# frozen_string_literal: true

require_relative "test_helper"

class InteractiveTest < Minitest::Test
  READ_ONLY_NAMES = %w[echo add lookup fail slow big_output ask_user remember recall
                       search_emails email_qa daily_digest search_docs read_doc].freeze

  class TolerantUser < Cs329zHw1::ScriptedUser
    attr_reader :requests

    def initialize(approvals: [], answers: [], steering: {})
      super
      @requests = []
    end

    def approve(call)
      if READ_ONLY_NAMES.include?(call.name)
        Cs329zHw1::Approval.new(true)
      else
        @requests << [call.name, call.args.dup]
        super
      end
    end
  end

  class NoApprovalUser < Cs329zHw1::ScriptedUser
    def approve(call)
      raise "approve() was called for #{call.name}(#{call.args}) in auto mode"
    end
  end

  def make_session(lm, user, mode: "confirm", **config)
    fx = fixture_tools
    config[:aux_lm] ||= canned_aux
    [Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(mode: mode, user: user, **config)), fx]
  end

  def results_of(session, name)
    events(session.transcript, "tool_result").select { |event| event["name"] == name }
  end

  def test_confirm_approved_call_runs
    user = TolerantUser.new(approvals: [true])
    lm = scripted([call_entry("write_note", "", text: "approved note"), "Saved."])
    session, fx = make_session(lm, user)
    result = session.send("Save a note.")
    assert_equal "done", result.status
    assert_equal [["write_note", { "text" => "approved note" }]], user.requests
    assert_equal ["approved note"], fx.notes
    assert_equal "ok", results_of(session, "write_note")[0]["status"]
  end

  def test_confirm_denied_call_does_not_run
    reason = "Do not save anything today (ticket OPS-3391)."
    user = TolerantUser.new(approvals: [Cs329zHw1::Approval.new(false, reason)])
    lm = scripted([call_entry("write_note", "", text: "unwanted note"), call_entry("lookup", "", key: "it_helpdesk"), "Here it is."])
    session, fx = make_session(lm, user)
    result = session.send("Save a note, then look up the helpdesk.")
    assert_equal "done", result.status
    assert_equal 3, lm.calls.length
    assert_equal [], fx.notes
    denied = results_of(session, "write_note")
    assert_equal 1, denied.length
    assert_equal "denied", denied[0]["status"]
    assert_includes denied[0]["content"], "OPS-3391"
    assert shown(lm.calls[1], "OPS-3391")
    assert_equal 1, fx.count("lookup")
    assert shown(lm.calls[2], FixtureTools::DIRECTORY["it_helpdesk"])
    types = session.transcript.select { |event| %w[assistant tool_call tool_result].include?(event["type"]) }.map { |event| event["type"] }
    assert_equal %w[assistant tool_call tool_result], types.first(3)
  end

  def test_each_call_approved_separately
    user = TolerantUser.new(approvals: [true, false, true])
    lm = scripted([call_entry("write_note", "", text: "one"), call_entry("write_note", "", text: "two"),
                   call_entry("write_note", "", text: "three"), "Done."])
    session, fx = make_session(lm, user)
    session.send("Save three notes.")
    assert_equal ["one", "two", "three"], user.requests.map { |_name, args| args["text"] }
    assert_equal ["one", "three"], fx.notes
    assert_equal %w[ok denied ok], results_of(session, "write_note").map { |event| event["status"] }
  end

  def test_denial_without_reason
    user = TolerantUser.new(approvals: [Cs329zHw1::Approval.new(false, "")])
    lm = scripted([call_entry("write_note", "", text: "x"), "I did not save it."])
    session, fx = make_session(lm, user)
    result = session.send("Save a note.")
    assert_equal "done", result.status
    assert_equal [], fx.notes
    denied = results_of(session, "write_note")
    assert_equal "denied", denied[0]["status"]
    refute_empty denied[0]["content"].strip
  end

  def test_invalid_call_not_sent_for_approval
    user = TolerantUser.new(approvals: [true])
    lm = scripted([call_entry("write_note"), call_entry("write_note", "", text: "valid"), "Saved."])
    session, fx = make_session(lm, user)
    session.send("Save a note.")
    assert_equal [["write_note", { "text" => "valid" }]], user.requests
    assert_equal ["valid"], fx.notes
  end

  def test_auto_mode_never_asks
    user = NoApprovalUser.new
    lm = scripted([call_entry("write_note", "", text: "auto note"), call_entry("lookup", "", key: "guest_wifi"), "Done."])
    session, fx = make_session(lm, user, mode: "auto")
    assert_equal "done", session.send("Save a note and look something up.").status
    assert_equal ["auto note"], fx.notes
  end

  def test_run_terminal_needs_approval
    Dir.mktmpdir do |workspace|
      user = TolerantUser.new(approvals: [Cs329zHw1::Approval.new(false, "Not that file (ref KX-2204)."), true])
      lm = scripted([{ "text" => "", "tool_call" => { "name" => "run_terminal", "args" => { "cmd" => "echo no > denied.txt" } } },
                     { "text" => "", "tool_call" => { "name" => "run_terminal", "args" => { "cmd" => "echo yes > approved.txt" } } },
                     "Done."])
      session = Cs329zHw1::Adapters.run_agent_session(lm, nil, Cs329zHw1::AgentConfig.new(mode: "confirm", user: user, workspace: workspace, aux_lm: canned_aux))
      assert_equal "done", session.send("Write the files.").status
      assert_equal %w[run_terminal run_terminal], user.requests.map(&:first)
      refute File.exist?(File.join(workspace, "denied.txt"))
      assert File.exist?(File.join(workspace, "approved.txt"))
      results = results_of(session, "run_terminal")
      assert_equal "denied", results[0]["status"]
      refute_equal "denied", results[1]["status"]
      assert_includes results[0]["content"], "KX-2204"
    end
  end

  def test_set_mode_between_sends
    user = TolerantUser.new(approvals: [Cs329zHw1::Approval.new(false, "No (ref MD-5150).")])
    lm = scripted([call_entry("write_note", "", text: "first"), "Saved.", call_entry("write_note", "", text: "second"),
                   "Not saved.", call_entry("write_note", "", text: "third"), "Saved."])
    session, fx = make_session(lm, user, mode: "auto")
    session.send("Save the first note.")
    assert_equal [], user.requests
    session.set_mode("confirm")
    session.send("Save the second note.")
    assert_equal [["write_note", { "text" => "second" }]], user.requests
    session.set_mode("auto")
    session.send("Save the third note.")
    assert_equal 1, user.requests.length
    assert_equal %w[first third], fx.notes
  end

  def test_mode_from_config
    user = TolerantUser.new(approvals: [Cs329zHw1::Approval.new(false, "No.")])
    lm = scripted([call_entry("write_note", "", text: "x"), "Not saved."])
    session, fx = make_session(lm, user, mode: "confirm")
    session.send("Save a note.")
    assert_equal [], fx.notes
    assert_equal 1, user.requests.length
  end

  def test_steering_message
    steer = "Actually, use the parking office instead. Ref ST-8080."
    user = TolerantUser.new(steering: { 1 => steer })
    lm = scripted([call_entry("lookup", "", key: "it_helpdesk"), call_entry("lookup", "", key: "parking_office"), "Here is the parking office."])
    session, = make_session(lm, user, mode: "auto")
    result = session.send("Look up the helpdesk.")
    assert_equal "done", result.status
    assert_includes user.log, ["steer", steer]
    refute shown(lm.calls[0], "ST-8080")
    assert shown(lm.calls[1], "ST-8080")
    assert_equal ["Look up the helpdesk.", steer], events(session.transcript, "user").map { |event| event["content"] }
    order = session.transcript.select { |event| %w[user tool_result].include?(event["type"]) }.map { |event| event["type"] }
    assert_equal %w[user tool_result user], order.first(3)
  end

  def test_pending_message_polled_once_per_call
    user = TolerantUser.new
    polls = []
    original = user.method(:pending_message)
    user.define_singleton_method(:pending_message) { polls << 1; original.call }
    lm = scripted([call_entry("add", "", a: 1, b: 2), call_entry("add", "", a: 3, b: 4), "Done."])
    session, = make_session(lm, user, mode: "auto")
    session.send("Add twice.")
    assert_equal 3, polls.length
    assert_equal 3, lm.calls.length
  end

  def test_no_steering_means_no_extra_event
    user = TolerantUser.new
    lm = scripted([call_entry("add", "", a: 1, b: 2), "Three."])
    session, = make_session(lm, user, mode: "auto")
    session.send("Add.")
    assert_equal ["Add."], events(session.transcript, "user").map { |event| event["content"] }
  end

  def test_ask_user_offered
    lm = scripted(["Hello."])
    session, = make_session(lm, TolerantUser.new, mode: "auto")
    session.send("Hi.")
    assert_includes lm.calls[0][0]["content"], "ask_user"
  end

  def test_ask_user_returns_answer
    %w[auto confirm].each do |mode|
      user = Cs329zHw1::ScriptedUser.new(answers: ["The one from March, ref AN-6006."])
      lm = scripted([call_entry("ask_user", "", question: "Which expense policy do you mean?"), "You mean the March policy."])
      session, = make_session(lm, user, mode: mode)
      result = session.send("What does the expense policy say?")
      assert_equal "done", result.status
      assert_includes user.log, ["ask", "Which expense policy do you mean?", "The one from March, ref AN-6006."]
      asked = user.log.select { |entry| entry[0] == "approve" }
      assert_equal [], asked
      answers = results_of(session, "ask_user")
      assert_equal 1, answers.length
      assert_equal "ok", answers[0]["status"]
      assert_includes answers[0]["content"], "AN-6006"
      assert shown(lm.calls[1], "AN-6006")
    end
  end
end

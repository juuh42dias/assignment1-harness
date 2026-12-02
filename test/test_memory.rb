# frozen_string_literal: true

require_relative "test_helper"

class MemoryTest < Minitest::Test
  FACT = "The user's cost center code is ZEPHYR4471 and it goes on every travel request."
  TOKEN = "ZEPHYR4471"

  def make_session(lm, memory_dir, **config)
    fx = fixture_tools
    config[:aux_lm] ||= canned_aux
    Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(memory_dir: memory_dir, **config))
  end

  def results_of(session, name)
    events(session.transcript, "tool_result").select { |event| event["name"] == name }
  end

  def files_containing(directory, needle)
    Dir.glob(File.join(directory, "**", "*"), File::FNM_DOTMATCH).select do |path|
      File.file?(path) && File.read(path, encoding: "UTF-8", invalid: :replace, undef: :replace).include?(needle)
    end
  end

  def store_fact(memory_dir, fact = FACT)
    lm = scripted([call_entry("remember", "", fact: fact), "Stored."])
    session = make_session(lm, memory_dir)
    result = session.send("Please remember my cost center code: ZEPHYR4471. It goes on every travel request.")
    [lm, session, result]
  end

  def test_memory_tools_offered
    Dir.mktmpdir do |dir|
      lm = scripted(["Hello."])
      session = make_session(lm, dir)
      session.send("Hi.")
      %w[remember recall].each { |name| assert_includes lm.calls[0][0]["content"], name }
    end
  end

  def test_remember_writes_fact
    Dir.mktmpdir do |dir|
      _lm, session, result = store_fact(dir)
      assert_equal "done", result.status
      stored = results_of(session, "remember")
      assert_equal 1, stored.length
      assert_equal "ok", stored[0]["status"]
      refute_empty files_containing(dir, TOKEN)
    end
  end

  def test_new_session_recalls
    Dir.mktmpdir do |dir|
      store_fact(dir)
      lm = scripted([call_entry("recall", "", query: "cost center code"), "Your cost center code is ZEPHYR4471."])
      session = make_session(lm, dir)
      result = session.send("What is my cost center code?")
      assert_equal "done", result.status
      recalled = results_of(session, "recall")
      assert_equal 1, recalled.length
      assert_equal "ok", recalled[0]["status"]
      assert_includes recalled[0]["content"], TOKEN
      assert shown(lm.calls[1], TOKEN)
    end
  end

  def test_recall_in_same_session
    Dir.mktmpdir do |dir|
      lm = scripted([call_entry("remember", "", fact: FACT), call_entry("recall", "", query: "cost center"), "Done."])
      session = make_session(lm, dir)
      session.send("Remember my cost center code ZEPHYR4471, then check that you have it.")
      recalled = results_of(session, "recall")
      refute_empty recalled
      assert_includes recalled[0]["content"], TOKEN
    end
  end

  def test_different_directory_does_not_leak
    Dir.mktmpdir do |dir|
      first = File.join(dir, "first")
      other = File.join(dir, "other")
      Dir.mkdir(first)
      Dir.mkdir(other)
      store_fact(first)
      lm = scripted([call_entry("recall", "", query: "cost center code"), "I have nothing stored about that."])
      session = make_session(lm, other)
      result = session.send("What is my cost center code?")
      assert_equal "done", result.status
      recalled = results_of(session, "recall")
      assert_equal 1, recalled.length
      assert_equal "ok", recalled[0]["status"]
      refute_empty recalled[0]["content"].strip
      leaked = lm.calls.each_index.select { |index| shown(lm.calls[index], TOKEN) }
      assert_equal [], leaked
      assert_equal [], files_containing(other, TOKEN)
    end
  end

  def test_several_facts_and_sessions
    Dir.mktmpdir do |dir|
      lm = scripted([call_entry("remember", "", fact: "The user works on the Firmware team in Boulder."), "Noted."])
      make_session(lm, dir).send("I work on the Firmware team in Boulder.")
      lm = scripted([call_entry("remember", "", fact: "The user wants dates written as YYYY-MM-DD."), "Noted."])
      make_session(lm, dir).send("Write dates as YYYY-MM-DD for me.")
      lm = scripted([call_entry("recall", "", query: "which team does the user work on"),
                     call_entry("recall", "", query: "dates format"), "Done."])
      session = make_session(lm, dir)
      session.send("What do you know about me?")
      recalled = results_of(session, "recall")
      assert_equal 2, recalled.length
      assert_includes recalled[0]["content"], "Firmware"
      assert_includes recalled[1]["content"], "YYYY-MM-DD"
    end
  end

  def test_memory_tools_need_no_approval
    Dir.mktmpdir do |dir|
      user = Cs329zHw1::ScriptedUser.new
      lm = scripted([call_entry("remember", "", fact: FACT), call_entry("recall", "", query: "cost center"), "Done."])
      session = make_session(lm, dir, mode: "confirm", user: user)
      result = session.send("Remember my cost center code ZEPHYR4471.")
      assert_equal "done", result.status
      assert_equal [], user.log.select { |entry| entry[0] == "approve" }
      assert_equal %w[ok ok], events(session.transcript, "tool_result").map { |event| event["status"] }
      refute_empty files_containing(dir, TOKEN)
    end
  end
end

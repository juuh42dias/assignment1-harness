# frozen_string_literal: true

require_relative "test_helper"

class TerminalTest < Minitest::Test
  def run_entry(cmd)
    { "text" => "", "tool_call" => { "name" => "run_terminal", "args" => { "cmd" => cmd } } }
  end

  def make_session(lm, workspace, **config)
    config[:aux_lm] ||= canned_aux
    Cs329zHw1::Adapters.run_agent_session(lm, nil, Cs329zHw1::AgentConfig.new(workspace: workspace, **config))
  end

  def terminal_results(session)
    events(session.transcript, "tool_result").select { |event| event["name"] == "run_terminal" }
  end

  def test_run_terminal_is_offered
    Dir.mktmpdir do |workspace|
      lm = scripted(["Hello."])
      session = make_session(lm, workspace)
      session.send("Hi.")
      assert_includes lm.calls[0][0]["content"], "run_terminal"
    end
  end

  def test_stdout_reaches_model
    Dir.mktmpdir do |workspace|
      lm = scripted([run_entry("echo marker-4471"), "The command printed marker-4471."])
      session = make_session(lm, workspace)
      result = session.send("Print the marker.")
      assert_equal "done", result.status
      assert_equal 2, lm.calls.length
      results = terminal_results(session)
      assert_equal 1, results.length
      assert_equal "ok", results[0]["status"]
      assert_includes results[0]["content"], "marker-4471"
      assert shown(lm.calls[1], "marker-4471")
    end
  end

  def test_workspace_persists_between_commands
    Dir.mktmpdir do |workspace|
      lm = scripted([run_entry("echo saved-7782 > note.txt"), run_entry("cat note.txt"), "Done."])
      session = make_session(lm, workspace)
      assert_equal "done", session.send("Write then read a file.").status
      assert File.exist?(File.join(workspace, "note.txt")), "note.txt was not written in the workspace"
      assert shown(lm.calls[2], "saved-7782")
    end
  end

  def test_exit_code_and_stderr
    Dir.mktmpdir do |workspace|
      cmd = "python3 -c \"import sys; print('out-5521'); sys.stderr.write('err-8834\\n'); sys.exit(3)\""
      lm = scripted([run_entry(cmd), "It failed with exit code 3."])
      session = make_session(lm, workspace)
      assert_equal "done", session.send("Run the failing script.").status
      result = terminal_results(session)[0]
      assert_equal "tool_error", result["status"]
      content = result["content"]
      assert_includes content, "out-5521"
      assert_includes content, "err-8834"
      assert_match(/(?<!\d)3(?!\d)/, content.gsub("out-5521", "").gsub("err-8834", ""))
      assert shown(lm.calls[1], content)
    end
  end

  def test_exit_zero_visible
    Dir.mktmpdir do |workspace|
      lm = scripted([run_entry("echo fine"), "Done."])
      session = make_session(lm, workspace)
      session.send("Run it.")
      content = terminal_results(session)[0]["content"]
      assert_match(/(?<!\d)0(?!\d)/, content)
    end
  end

  def test_rejected_command_then_continue
    Dir.mktmpdir do |workspace|
      lm = scripted([run_entry("curl http://example.com/data"), run_entry("echo after-rejection-3319"), "Done."])
      session = make_session(lm, workspace)
      assert_equal "done", session.send("Fetch the data.").status
      results = terminal_results(session)
      assert_equal 2, results.length
      assert_equal "tool_error", results[0]["status"]
      assert_equal "ok", results[1]["status"]
      refute_empty results[0]["content"].strip
      assert_includes results[0]["content"], "curl"
      assert shown(lm.calls[1], results[0]["content"])
      assert_includes results[1]["content"], "after-rejection-3319"
    end
  end

  def test_timeout_then_continue
    Dir.mktmpdir do |workspace|
      lm = scripted([
        run_entry("python3 -c \"import time; print('started-6120', flush=True); time.sleep(60)\""),
        run_entry("echo after-timeout-9043"),
        "Done."
      ])
      session = make_session(lm, workspace, terminal_timeout: 1.0)
      started = Time.now
      result = session.send("Run the slow script.")
      elapsed = Time.now - started
      assert_equal "done", result.status
      assert_operator elapsed, :<, 8
      results = terminal_results(session)
      assert_equal 2, results.length
      assert_equal "tool_error", results[0]["status"]
      refute_empty results[0]["content"].strip
      assert_match(/tim(ed|e)[ -]?out|time limit|killed/i, results[0]["content"])
      assert shown(lm.calls[1], results[0]["content"])
      assert_includes results[1]["content"], "after-timeout-9043"
    end
  end

  BIG_COMMAND = "python3 -c \"for i in range(12000): print('row %06d ' % i + 'x' * 40)\""

  def test_large_output_stays_within_budget
    [16_000, 6_000].each do |budget|
      Dir.mktmpdir do |workspace|
        lm = scripted([run_entry(BIG_COMMAND), run_entry(BIG_COMMAND), run_entry("echo small-2207"), "Done."])
        session = make_session(lm, workspace, context_budget: budget, aux_lm: canned_aux)
        assert_equal "done", session.send("Print the big table twice.").status
        lm.calls.each_with_index do |messages, index|
          size = Cs329zHw1::Tokens.count_message_tokens(messages)
          assert_operator size, :<=, budget, "model call #{index + 1} has #{size} tokens"
        end
        results = terminal_results(session)
        assert_equal 3, results.length
        results.first(2).each do |result|
          refute_empty result["content"].strip
          assert_operator Cs329zHw1::Tokens.count_tokens(result["content"]), :<=, budget
        end
        assert shown(lm.calls[3], "small-2207")
      end
    end
  end
end

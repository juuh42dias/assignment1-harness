# frozen_string_literal: true

require_relative "test_helper"

class CardinalTest < Minitest::Test
  CARDINAL_NAMES = Cs329zHw1::Cardinal::CARDINAL_TOOLS.keys.freeze

  def system_prompt(lm)
    refute_empty lm.calls
    lm.calls[0][0]["content"]
  end

  def mentioned(prompt, names)
    names.select { |name| prompt.include?(name) }
  end

  def test_full_toolset_named
    Dir.mktmpdir do |workspace|
      lm = scripted(["Hello."])
      session = Cs329zHw1::Adapters.run_agent_session(lm, nil, Cs329zHw1::AgentConfig.new(aux_lm: canned_aux, workspace: workspace))
      session.send("Hi.")
      missing = CARDINAL_NAMES.reject { |name| system_prompt(lm).include?(name) }
      assert_equal [], missing
    end
  end

  def test_creating_session_does_not_read_archive
    Dir.mktmpdir do |workspace|
      original_emails_path = Cs329zHw1::Data.emails_path
      original_load = Cs329zHw1::Data.method(:load_emails)
      begin
        Cs329zHw1::Data.define_singleton_method(:load_emails) { raise "the email archive was read while creating a session" }
        Cs329zHw1::Data.define_singleton_method(:emails_on) { |_date| raise "the email archive was read while creating a session" }
        Cs329zHw1::Data.define_singleton_method(:emails_path) { File.join(workspace, "no-such-archive.jsonl") }
        lm = scripted(["Hello."])
        Cs329zHw1::Adapters.run_agent_session(lm, nil, Cs329zHw1::AgentConfig.new(aux_lm: canned_aux, workspace: workspace))
      ensure
        Cs329zHw1::Data.define_singleton_method(:load_emails) { |*args| original_load.call(*args) }
        Cs329zHw1::Data.define_singleton_method(:emails_path) { original_emails_path }
        Cs329zHw1::Data.singleton_class.send(:remove_method, :emails_on)
      end
    end
  end

  def test_explicit_list_has_exact_tools
    lm = scripted(["Hello."])
    fx = fixture_tools
    session = Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(aux_lm: canned_aux))
    session.send("Hi.")
    prompt = system_prompt(lm)
    missing = FixtureTools::TOOL_NAMES.reject { |name| prompt.include?(name) }
    assert_equal [], missing
    assert_equal [], mentioned(prompt, CARDINAL_NAMES)
  end

  def test_explicit_plus_user_adds_ask_user
    lm = scripted(["Hello."])
    fx = fixture_tools
    session = Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, Cs329zHw1::AgentConfig.new(aux_lm: canned_aux, user: Cs329zHw1::ScriptedUser.new))
    session.send("Hi.")
    prompt = system_prompt(lm)
    assert_includes prompt, "ask_user"
    assert_equal [], mentioned(prompt, CARDINAL_NAMES - ["ask_user"])
  end

  def test_explicit_plus_memory_adds_remember_and_recall
    Dir.mktmpdir do |workspace|
      lm = scripted(["Hello."])
      fx = fixture_tools
      config = Cs329zHw1::AgentConfig.new(aux_lm: canned_aux, memory_dir: File.join(workspace, "memory"))
      session = Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, config)
      session.send("Hi.")
      prompt = system_prompt(lm)
      %w[remember recall].each { |name| assert_includes prompt, name }
      assert_equal [], mentioned(prompt, CARDINAL_NAMES - %w[remember recall])
    end
  end
end

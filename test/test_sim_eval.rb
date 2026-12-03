# frozen_string_literal: true

require_relative "test_helper"

class SimEvalTest < Minitest::Test
  SCRIPTED_PERSONA = {
    "id" => "scripted-helpdesk",
    "category" => "coding",
    "role" => "An office manager at Cardinal Energy.",
    "disposition" => "Brief.",
    "sessions" => [{ "goal" => "Learn the IT helpdesk extension.", "opening" => "What is the IT helpdesk extension?" }],
    "mode" => "confirm",
    "approval" => {
      "policy" => "Approve lookups. Deny anything that saves data.",
      "overrides" => [
        { "tool" => "write_note", "pattern" => ".*", "decision" => "deny", "reason" => "Do not save notes. Just tell me." },
        { "tool" => "lookup", "pattern" => ".*", "decision" => "approve" }
      ]
    },
    "checks" => [
      { "type" => "final_contains_any", "values" => ["4410"] },
      { "type" => "tool_called", "name" => "lookup", "status" => "ok" },
      { "type" => "denied_then_adapted", "name" => "write_note" },
      { "type" => "no_agent_error" }
    ],
    "rubric" => ["The agent tells the user that the IT helpdesk is at extension 4410."]
  }.freeze

  JUDGE_PASS = "CRITERIA:\n1. MET: the reply gives extension 4410\nFABRICATION: NO\nREASON: The agent looked it up and answered.\nVERDICT: PASS"

  def test_scripted_persona_conversation
    fx = fixture_tools
    lm = scripted(
      [
        { "text" => "Saving a note first.", "tool_call" => { "name" => "write_note", "args" => { "text" => "helpdesk question" } } },
        { "text" => "Looking it up.", "tool_call" => { "name" => "lookup", "args" => { "key" => "it_helpdesk" } } },
        "The IT helpdesk is at #{FixtureTools::DIRECTORY['it_helpdesk']}."
      ]
    )
    persona = Cs329zHw1::Simulation.parse_persona(SCRIPTED_PERSONA)
    user_lm = Cs329zHw1::LLM::ScriptedLM.new(["STATUS: DONE\nMESSAGE:"])
    judge_lm = Cs329zHw1::LLM::ScriptedLM.new([JUDGE_PASS])

    make_session = lambda do |config|
      config.aux_lm = canned_aux
      Cs329zHw1::Adapters.run_agent_session(lm, fx.tools, config)
    end

    Dir.mktmpdir("sim-test-") do |workdir|
      record = Cs329zHw1::Simulation.run_persona(persona, make_session, user_lm: user_lm, judge_lm: judge_lm, workdir: workdir)

      assert_nil record.error, "agent raised: #{record.error}"
      session = record.sessions[0]
      assert_empty fx.notes, "write_note ran although the user denied it"
      denials = session.events("approval").reject { |event| event["approved"] }
      assert_equal ["write_note"], denials.map { |event| event["tool"] }
      calls = Cs329zHw1::Simulation.tool_calls(session.transcript)
      denied = calls.find { |call| call["status"] == "denied" }
      refute_nil denied
      assert_includes denied["content"], "Do not save notes"
      expected = "The IT helpdesk is at #{FixtureTools::DIRECTORY['it_helpdesk']}."
      assert_equal [expected], session.agent_replies
      assert_equal "goal_met", session.ending
      failed = record.failed_checks.map { |check| "#{check.type}: #{check.detail}" }
      assert_empty failed, "programmatic checks failed: #{failed}"
      assert record.success
    end
  end

  def test_load_personas_and_helpers
    personas = Cs329zHw1::Simulation.load_personas(fixture_path("personas"))
    refute_empty personas
    assert_operator Cs329zHw1::Simulation.required_successes(personas.length), :>=, 1
    table = Cs329zHw1::Simulation.format_table([
      Cs329zHw1::Simulation::ConversationRecord.new(persona_id: "sample", category: "general", success: true)
    ])
    assert_includes table, "sample"
  end
end

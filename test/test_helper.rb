# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
$LOAD_PATH.unshift(__dir__)

require "minitest/autorun"
require "json"
require "tmpdir"
require "time"
require "cs329z_hw1"
require "fixture_tools"

module TestHelpers
  ROOT = File.expand_path("..", __dir__)
  FIXTURES = File.join(__dir__, "fixtures")

  def scripted(entries, **options)
    options[:formatter] ||= Cs329zHw1::Adapters.method(:run_format_tool_call)
    Cs329zHw1::LLM::ScriptedLM.new(entries, **options)
  end

  def canned_aux
    Cs329zHw1::LLM::ScriptedLM.new(["The earlier conversation is summarized."], repeat_last: true)
  end

  def fixture_tools
    FixtureTools.make
  end

  def call_entry(name, text = "", **args)
    { "text" => text, "tool_call" => { "name" => name, "args" => args } }
  end

  def events(transcript, type)
    Array(transcript).select { |event| event["type"] == type }
  end

  def shown(messages, needle)
    Array(messages).any? { |message| message["content"].to_s.include?(needle) }
  end

  def load_fixture(name)
    JSON.parse(File.read(File.join(FIXTURES, name), encoding: "UTF-8"))
  end

  def fixture_path(*parts)
    File.join(FIXTURES, *parts)
  end
end

class Minitest::Test
  include TestHelpers
end

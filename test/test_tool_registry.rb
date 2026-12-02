# frozen_string_literal: true

require_relative "test_helper"

class ToolRegistryTest < Minitest::Test
  def build
    fx = fixture_tools
    [Cs329zHw1::Adapters.run_tool_registry(fx.tools), fx]
  end

  def test_schemas_are_in_registration_order_and_trimmed
    registry, fx = build
    schemas = registry.schemas
    assert_equal FixtureTools::TOOL_NAMES, schemas.map { |schema| schema["name"] }
    schemas.each_with_index do |schema, index|
      spec = fx.tools[index]
      assert_equal %w[description name parameters], schema.keys.sort
      assert_equal spec.description, schema["description"]
      assert_equal spec.parameters, schema["parameters"]
    end
  end

  def test_reordered_and_empty_registry
    fx = fixture_tools
    reversed = Cs329zHw1::Adapters.run_tool_registry(fx.tools.reverse)
    assert_equal fx.tools.reverse.map(&:name), reversed.schemas.map { |schema| schema["name"] }

    empty = Cs329zHw1::Adapters.run_tool_registry([])
    assert_equal [], empty.schemas
    result = empty.execute("echo", { "text" => "hi" })
    assert_equal "unknown_tool", result.status
  end

  def test_execute_ok_and_calls_once
    registry, fx = build
    result = registry.execute("add", { "a" => 17, "b" => 25 })
    assert_equal "ok", result.status
    assert_equal "42", result.content
    assert_equal [["add", { a: 17, b: 25 }]], fx.calls
  end

  def test_execute_content_conversion
    cases = [
      ["echo", { "text" => "hello\nworld" }, "hello\nworld"],
      ["add", { "a" => 1.5, "b" => 2 }, "3.5"],
      ["lookup", { "key" => "it_helpdesk" }, FixtureTools::DIRECTORY["it_helpdesk"]],
      ["big_output", { "n_lines" => 0 }, ""],
      ["write_note", { "text" => "first" }, "saved note 1"]
    ]
    cases.each do |name, args, expected|
      registry, = build
      result = registry.execute(name, args)
      assert_equal "ok", result.status
      assert_equal expected, result.content
    end
  end

  def test_non_string_values_use_to_s
    spec = Cs329zHw1::ToolSpec.new(
      name: "constant", description: "Return a fixed value.",
      parameters: { "type" => "object", "properties" => {}, "additionalProperties" => false },
      fn: -> { [1, "a"] }, read_only: true
    )
    result = Cs329zHw1::Adapters.run_tool_registry([spec]).execute("constant", {})
    assert_equal "ok", result.status
    assert_equal [1, "a"].to_s, result.content
  end

  def test_side_effects
    registry, fx = build
    registry.execute("write_note", { "text" => "one" })
    registry.execute("write_note", { "text" => "two" })
    assert_equal ["one", "two"], fx.notes
  end

  def test_validate_good_call_does_not_run
    registry, fx = build
    assert_nil registry.validate("echo", { "text" => "hi" })
    assert_nil registry.validate("add", { "a" => 1, "b" => 2 })
    assert_equal [], fx.calls
  end

  def test_validate_unknown_and_invalid
    registry, fx = build
    unknown = registry.validate("no_such_tool", { "text" => "hi" })
    assert_equal "unknown_tool", unknown.status
    refute_empty unknown.content.strip

    [["add", { "a" => 1 }], ["echo", { "text" => 5 }], ["lookup", { "key" => "not_a_key" }]].each do |name, args|
      result = registry.validate(name, args)
      assert_equal "invalid_args", result.status
      refute_empty result.content.strip
    end
    assert_equal [], fx.calls
  end

  def test_validate_and_execute_agree
    registry, = build
    [["echo", { "text" => "hi" }], ["no_such_tool", {}], ["add", { "a" => 1 }]].each do |name, args|
      checked = registry.validate(name, args)
      ran = registry.execute(name, args)
      if checked.nil?
        assert_equal "ok", ran.status
      else
        assert_equal checked.status, ran.status
      end
    end
  end

  def test_unknown_names
    ["no_such_tool", "", "Echo", "echo "].each do |name|
      registry, fx = build
      result = registry.execute(name, { "text" => "hi" })
      assert_equal "unknown_tool", result.status
      refute_empty result.content.strip
      assert_equal [], fx.calls
    end
  end

  INVALID = [
    ["add", { "a" => 1 }], ["add", {}], ["add", { "a" => "1", "b" => 2 }],
    ["echo", { "text" => 5 }], ["big_output", { "n_lines" => 2.5 }], ["big_output", { "n_lines" => "3" }],
    ["add", { "a" => 1, "b" => 2, "c" => 3 }], ["fail", { "why" => "x" }],
    ["lookup", { "key" => "not_a_key" }], ["slow", { "seconds" => 60 }], ["echo", { "text" => nil }]
  ].freeze

  def test_invalid_args_do_not_run
    INVALID.each do |name, args|
      registry, fx = build
      result = registry.execute(name, args)
      assert_equal "invalid_args", result.status
      refute_empty result.content.strip
      assert_equal [], fx.calls
    end
  end

  def test_recovery_after_invalid
    registry, = build
    registry.execute("add", { "a" => 1 })
    result = registry.execute("add", { "a" => 1, "b" => 2 })
    assert_equal "ok", result.status
    assert_equal "3", result.content
  end

  def test_tool_error_contains_message_and_recovers
    registry, fx = build
    result = registry.execute("fail", {})
    assert_equal "tool_error", result.status
    assert_includes result.content, FixtureTools::FAIL_MESSAGE
    assert_equal 1, fx.count("fail")
    okay = registry.execute("echo", { "text" => "still here" })
    assert_equal "ok", okay.status
    assert_equal "still here", okay.content
  end

  def test_any_exception_type
    [RuntimeError.new("bad value 9127"), KeyError.new("missing key 9127"), ZeroDivisionError.new("division 9127")].each do |exception|
      spec = Cs329zHw1::ToolSpec.new(
        name: "boom", description: "Raise an exception.",
        parameters: { "type" => "object", "properties" => {}, "additionalProperties" => false },
        fn: -> { raise exception }, read_only: true
      )
      result = Cs329zHw1::Adapters.run_tool_registry([spec]).execute("boom", {})
      assert_equal "tool_error", result.status
      assert_includes result.content, "9127"
    end
  end

  def test_symbol_keys_are_validated
    registry, = build
    result = registry.execute("echo", { text: "symbol" })
    assert_equal "ok", result.status
    assert_equal "symbol", result.content
  end
end

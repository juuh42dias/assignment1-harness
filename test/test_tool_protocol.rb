# frozen_string_literal: true

require_relative "test_helper"

class ToolProtocolTest < Minitest::Test
  def parse(reply)
    parsed = Cs329zHw1::Adapters.run_parse_response(reply)
    assert_instance_of Cs329zHw1::ParsedResponse, parsed
    assert_nil parsed.tool_call if parsed.error
    parsed
  end

  def same_json?(left, right)
    JSON.generate(left) == JSON.generate(right)
  end

  def assert_same_call(parsed, name, args)
    assert_nil parsed.error
    refute_nil parsed.tool_call
    assert_equal name, parsed.tool_call.name
    assert same_json?(args, parsed.tool_call.args), "expected #{args.inspect}, got #{parsed.tool_call.args.inspect}"
  end

  LONG = "The quarterly maintenance report lists every pump station by region. " * 8

  ROUND_TRIP = [
    ["Adding the two numbers.", "add", { "a" => 17, "b" => 25 }],
    ["", "add", { "a" => 17, "b" => 25 }],
    ["Calling the tool with no arguments.", "fail", {}],
    ["", "fail", {}],
    ["  \n Padded text.\n\n ", "echo", { "text" => "x" }],
    ["First I will look this up.\nThen I will add the numbers.\n\nIt's the user's \"total\": 3 items.", "lookup", { "key" => "it_helpdesk" }],
    ["Nested values.", "make_report", { "filters" => { "year" => 2001, "tags" => ["gas", "power"], "region" => { "name" => "west", "ids" => [1, 2, 3] } }, "limit" => 10, "ratio" => 0.25, "negative" => -3, "verbose" => true, "quiet" => false, "cursor" => nil, "empty_list" => [], "empty_object" => {} }],
    ["Types must survive.", "echo", { "a" => "123", "b" => "true", "c" => "null", "d" => "", "e" => "  spaces kept  ", "f" => 1, "g" => 1.5, "h" => "1.5" }],
    ["Unicode.", "echo", { "text" => "café, naïve, Zürich, 日本語, Ελληνικά, 😀, em dash —, curly quotes " }],
    ["Quotes and escapes.", "echo", { "text" => "She said \"no\", then 'maybe'.\nSecond line.\n\tTabbed line.\r\nPath C:\\temp\\new and a lone backslash \\" }],
    ["Braces and backticks.", "echo", { "text" => "```python\nd = {\"k\": [1, 2, {\"x\": \"}\"}]}\nprint(f\"{d}\")\n```\nand `inline` and }}{{ and ][" }],
    ["Markup characters.", "echo", { "text" => "<b>bold</b> </div> <!-- c --> a < b > c & d; x=\"1\" 100% #tag @name $5 ~ ^ | : =" }],
    ["A shell command.", "run_terminal", { "cmd" => "python3 -c 'import json; print(json.dumps({\"n\": len(open(\"emails.jsonl\").readlines())}))' | head -n 5" }],
    ["A long argument.", "write_note", { "text" => LONG }]
  ].freeze

  def test_round_trip_cases
    ROUND_TRIP.each do |text, name, args|
      call = Cs329zHw1::ToolCall.new(name, args)
      reply = Cs329zHw1::Adapters.run_format_tool_call(text, call)
      refute_empty reply.strip
      parsed = parse(reply)
      assert_same_call(parsed, name, args)
      assert_equal text.strip, parsed.text
    end
  end

  def test_round_trip_when_argument_contains_a_formatted_call
    inner = Cs329zHw1::Adapters.run_format_tool_call("Inner text.", Cs329zHw1::ToolCall.new("echo", { "text" => "inner" }))
    call = Cs329zHw1::ToolCall.new("write_note", { "text" => "The earlier reply was:\n#{inner}\nEnd of quote." })
    reply = Cs329zHw1::Adapters.run_format_tool_call("Saving the quote.", call)
    parsed = parse(reply)
    assert_same_call(parsed, call.name, call.args)
    assert_equal "Saving the quote.", parsed.text
  end

  def test_format_does_not_mutate_call
    call = Cs329zHw1::ToolCall.new("echo", { "text" => "unchanged", "nested" => { "k" => [1, 2] } })
    Cs329zHw1::Adapters.run_format_tool_call("Text.", call)
    assert_equal "echo", call.name
    assert_equal({ "text" => "unchanged", "nested" => { "k" => [1, 2] } }, call.args)
  end

  def test_plain_text_replies
    ["The sum is 42.", "", "   \n  ", "Here is what I found:\n\n- The helpdesk is at extension 4410.\n- Payroll closes on the 25th.\n\nAnything else?", "I can't do that: the file \"notes.txt\" doesn't exist (error 2)."].each do |reply|
      parsed = parse(reply)
      assert_nil parsed.tool_call
      assert_nil parsed.error
      assert_equal reply.strip, parsed.text
    end
  end

  def test_two_calls_in_one_reply_is_an_error
    first = Cs329zHw1::Adapters.run_format_tool_call("Adding.", Cs329zHw1::ToolCall.new("add", { "a" => 1, "b" => 2 }))
    second = Cs329zHw1::Adapters.run_format_tool_call("Looking up.", Cs329zHw1::ToolCall.new("lookup", { "key" => "guest_wifi" }))
    parsed = parse(first + "\n" + second)
    assert_nil parsed.tool_call
    refute_empty parsed.error.to_s
  end

  def test_truncated_reply_never_returns_a_wrong_call
    call = Cs329zHw1::ToolCall.new("write_note", { "text" => LONG, "priority" => 3 })
    ["", "Saving it."].each do |text|
      reply = Cs329zHw1::Adapters.run_format_tool_call(text, call)
      (1...reply.length).each do |cut|
        piece = reply[0, cut]
        parsed = parse(piece)
        next if parsed.tool_call.nil?
        assert_equal call.name, parsed.tool_call.name
        assert same_json?(call.args, parsed.tool_call.args)
      end
    end
  end

  def test_reply_cut_inside_arguments_errors
    call = Cs329zHw1::ToolCall.new("write_note", { "text" => LONG, "priority" => 3 })
    ["", "Saving it."].each do |text|
      reply = Cs329zHw1::Adapters.run_format_tool_call(text, call)
      n = reply.length
      [n / 4, n / 3, n / 2, (2 * n) / 3, (3 * n) / 4].uniq.each do |cut|
        parsed = parse(reply[0, cut])
        assert_nil parsed.tool_call
        refute_empty parsed.error.to_s
      end
    end
  end

  def test_parse_never_raises_for_odd_replies
    ["{", "}", "{}", "[]", "<", ">", "</", "```", "```json", "```json\n{", '{"name":', '{"name": "echo"', "name: echo", "echo(", "\\", '"', "'", "\x00", "\n\n\n", "null", "None", "<<>>", "{{{{", "}}}}", "😀" * 50, "a" * 20_000, "{" * 2000, "<a>" * 2000].each do |reply|
      parsed = parse(reply)
      assert_nil parsed.tool_call if parsed.error
    end
  end

  def test_render_tools_mentions_names_and_parameters
    fx = fixture_tools
    schemas = fx.tools.map { |tool| { "name" => tool.name, "description" => tool.description, "parameters" => tool.parameters } }
    rendered = Cs329zHw1::Adapters.run_render_tools(schemas)
    refute_empty rendered.strip
    FixtureTools::TOOL_NAMES.each { |name| assert_includes rendered, name }
    assert_includes rendered, "text"
  end
end

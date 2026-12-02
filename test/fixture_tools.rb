# frozen_string_literal: true

require_relative "../lib/cs329z_hw1"

module FixtureTools
  TOOL_NAMES = %w[echo add lookup fail slow big_output write_note].freeze

  DIRECTORY = {
    "hq_address" => "4100 Alder Street, Houston, TX 77002",
    "it_helpdesk" => "extension 4410",
    "payroll_cutoff" => "the 25th of each month",
    "guest_wifi" => "network CardinalGuest, password heron-47-maple",
    "parking_office" => "Garage B, level 1, room 12"
  }.freeze

  FAIL_MESSAGE = "fixture tool failed on purpose (code 7341)"

  def self.object(properties, required)
    {
      "type" => "object",
      "properties" => properties,
      "required" => required,
      "additionalProperties" => false
    }
  end

  class FixtureSet
    attr_reader :tools, :calls, :notes

    def initialize
      @tools = []
      @calls = []
      @notes = []
    end

    def spec(name)
      @tools.find { |tool| tool.name == name } or raise KeyError, name
    end

    def count(name)
      @calls.count { |called, _| called == name }
    end

    def record(name, **args)
      @calls << [name, args]
    end

    def build
      @tools = [
        Cs329zHw1::ToolSpec.new(
          name: "echo",
          description: "Return the given text unchanged.",
          parameters: FixtureTools.object({ "text" => { "type" => "string", "description" => "The text to return." } }, ["text"]),
          fn: ->(text:) { record("echo", text: text); text },
          read_only: true
        ),
        Cs329zHw1::ToolSpec.new(
          name: "add",
          description: "Add two numbers and return their sum.",
          parameters: FixtureTools.object(
            {
              "a" => { "type" => "number", "description" => "The first number." },
              "b" => { "type" => "number", "description" => "The second number." }
            },
            %w[a b]
          ),
          fn: ->(a:, b:) { record("add", a: a, b: b); a + b },
          read_only: true
        ),
        Cs329zHw1::ToolSpec.new(
          name: "lookup",
          description: "Look up one entry in the office directory. Keys: #{DIRECTORY.keys.join(', ')}.",
          parameters: FixtureTools.object(
            {
              "key" => {
                "type" => "string",
                "enum" => DIRECTORY.keys,
                "description" => "The directory key to look up."
              }
            },
            ["key"]
          ),
          fn: lambda { |key:|
            record("lookup", key: key)
            DIRECTORY.fetch(key)
          },
          read_only: true
        ),
        Cs329zHw1::ToolSpec.new(
          name: "fail",
          description: "Always raises an error. It exists to test error handling and takes no arguments.",
          parameters: FixtureTools.object({}, []),
          fn: -> { record("fail"); raise RuntimeError, FAIL_MESSAGE },
          read_only: true
        ),
        Cs329zHw1::ToolSpec.new(
          name: "slow",
          description: "Wait for the given number of seconds, then report how long it waited.",
          parameters: FixtureTools.object(
            {
              "seconds" => {
                "type" => "number",
                "minimum" => 0,
                "maximum" => 5,
                "description" => "How long to wait, in seconds (0 to 5)."
              }
            },
            ["seconds"]
          ),
          fn: lambda { |seconds:|
            record("slow", seconds: seconds)
            sleep(seconds)
            "waited #{seconds} seconds"
          },
          read_only: true
        ),
        Cs329zHw1::ToolSpec.new(
          name: "big_output",
          description: "Return n_lines lines of numbered filler text, one line per number.",
          parameters: FixtureTools.object(
            {
              "n_lines" => {
                "type" => "integer",
                "minimum" => 0,
                "description" => "How many lines to return."
              }
            },
            ["n_lines"]
          ),
          fn: lambda { |n_lines:|
            record("big_output", n_lines: n_lines)
            (1..n_lines).map { |i| "line #{i}: filler text for output number #{i}" }.join("\n")
          },
          read_only: true
        ),
        Cs329zHw1::ToolSpec.new(
          name: "write_note",
          description: "Save a text note to the notebook. This changes stored data.",
          parameters: FixtureTools.object({ "text" => { "type" => "string", "description" => "The text of the note." } }, ["text"]),
          fn: lambda { |text:|
            record("write_note", text: text)
            @notes << text
            "saved note #{@notes.length}"
          },
          read_only: false
        )
      ]
      self
    end
  end

  def self.make
    FixtureSet.new.build
  end
end

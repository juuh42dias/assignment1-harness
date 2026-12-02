# frozen_string_literal: true

module Cs329zHw1
  module Cardinal
    STRING = { "type" => "string" }.freeze
    K = { "type" => "integer", "minimum" => 1, "default" => 5 }.freeze

    def self.schema(properties, required)
      {
        "type" => "object",
        "properties" => properties,
        "required" => required,
        "additionalProperties" => false
      }
    end

    CARDINAL_TOOLS = {
      "search_emails" => {
        "parameters" => schema({ "query" => STRING, "k" => K }, ["query"]),
        "read_only" => true
      },
      "read_email" => {
        "parameters" => schema({ "email_id" => STRING }, ["email_id"]),
        "read_only" => true
      },
      "email_qa" => {
        "parameters" => schema({ "question" => STRING }, ["question"]),
        "read_only" => true
      },
      "daily_digest" => {
        "parameters" => schema({ "date" => { "type" => "string", "pattern" => "^\\d{4}-\\d{2}-\\d{2}$" } }, ["date"]),
        "read_only" => true
      },
      "search_docs" => {
        "parameters" => schema({ "query" => STRING, "k" => K }, ["query"]),
        "read_only" => true
      },
      "read_doc" => {
        "parameters" => schema(
          { "doc_id" => STRING, "start_line" => { "type" => "integer", "minimum" => 1, "default" => 1 } },
          ["doc_id"]
        ),
        "read_only" => true
      },
      "run_terminal" => {
        "parameters" => schema({ "cmd" => STRING }, ["cmd"]),
        "read_only" => false
      },
      "remember" => {
        "parameters" => schema({ "fact" => STRING }, ["fact"]),
        "read_only" => true
      },
      "recall" => {
        "parameters" => schema({ "query" => STRING }, ["query"]),
        "read_only" => true
      },
      "ask_user" => {
        "parameters" => schema({ "question" => STRING }, ["question"]),
        "read_only" => true
      }
    }.freeze

    def self.cardinal_spec(name, description, fn)
      raise KeyError, "#{name.inspect} is not a Cardinal tool." unless CARDINAL_TOOLS.key?(name)

      entry = CARDINAL_TOOLS[name]
      ToolSpec.new(
        name: name,
        description: description,
        parameters: Marshal.load(Marshal.dump(entry["parameters"])),
        fn: fn,
        read_only: entry["read_only"]
      )
    end
  end
end

# frozen_string_literal: true

module Cs329zHw1
  ToolSpec = Struct.new(:name, :description, :parameters, :fn, :read_only, keyword_init: true)

  class ToolCall
    attr_accessor :name, :args

    def initialize(name, args = {})
      @name = name
      @args = args
    end

    def to_h
      { "name" => name, "args" => args }
    end
  end

  class ToolResult
    attr_accessor :status, :content

    def initialize(status = nil, content = nil, **kwargs)
      @status = kwargs.fetch(:status, status)
      @content = kwargs.fetch(:content, content)
    end

    def to_h
      { "status" => status, "content" => content }
    end
  end

  class ParsedResponse
    attr_accessor :text, :tool_call, :error

    def initialize(text = nil, tool_call = nil, error = nil, **kwargs)
      @text = kwargs.fetch(:text, text)
      @tool_call = kwargs.fetch(:tool_call, tool_call)
      @error = kwargs.fetch(:error, error)
    end
  end

  class AgentResult
    attr_accessor :text, :status, :transcript

    def initialize(text = nil, status = nil, transcript = nil, **kwargs)
      @text = kwargs.fetch(:text, text)
      @status = kwargs.fetch(:status, status)
      @transcript = kwargs.fetch(:transcript, transcript)
    end
  end

  class Approval
    attr_accessor :approved, :reason

    def initialize(approved = nil, reason = nil, **kwargs)
      @approved = kwargs.fetch(:approved, approved)
      @reason = kwargs.fetch(:reason, reason)
    end

    def approved?
      !!approved
    end
  end

  class AgentConfig
    attr_accessor :max_turns, :token_budget, :context_budget, :memory_dir, :mode,
                  :user, :deny_rules, :aux_lm, :workspace, :terminal_timeout

    def initialize(max_turns: 20, token_budget: 400_000, context_budget: 16_000,
                   memory_dir: nil, mode: "auto", user: nil, deny_rules: [],
                   aux_lm: nil, workspace: nil, terminal_timeout: 10.0)
      @max_turns = max_turns
      @token_budget = token_budget
      @context_budget = context_budget
      @memory_dir = memory_dir
      @mode = mode
      @user = user
      @deny_rules = deny_rules
      @aux_lm = aux_lm
      @workspace = workspace
      @terminal_timeout = terminal_timeout
    end

    def dup
      self.class.new(
        max_turns: max_turns,
        token_budget: token_budget,
        context_budget: context_budget,
        memory_dir: memory_dir,
        mode: mode,
        user: user,
        deny_rules: deny_rules,
        aux_lm: aux_lm,
        workspace: workspace,
        terminal_timeout: terminal_timeout
      )
    end
  end

  module Status
    ALL = %w[ok unknown_tool invalid_args tool_error denied].freeze
  end

  module StopReason
    DONE = "done"
    MAX_TURNS = "max_turns"
    TOKEN_BUDGET = "token_budget"
    MALFORMED = "malformed"
    ALL = [DONE, MAX_TURNS, TOKEN_BUDGET, MALFORMED].freeze
  end
end

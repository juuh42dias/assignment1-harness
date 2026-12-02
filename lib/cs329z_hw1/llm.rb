# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "net/http"
require "openssl"
require "pathname"
require "uri"

module Cs329zHw1
  module LLM
    REPO_ROOT = File.expand_path("../..", __dir__)

    DEFAULT_MODELS = {
      "grading" => "openai/gpt-6-luna",
      "user" => "openai/gpt-6-luna",
      "judge" => "openai/gpt-6-sol"
    }.freeze

    OPENROUTER_URL = "https://openrouter.ai/api/v1"
    DEFAULT_REASONING_EFFORT = "low"
    VALID_ROLES = %w[system user assistant].freeze

    PRICES = {
      "gpt-4.1" => [2.00, 0.50, 8.00],
      "gpt-4.1-mini" => [0.40, 0.10, 1.60],
      "gpt-4.1-nano" => [0.10, 0.025, 0.40],
      "gpt-4o-mini" => [0.15, 0.075, 0.60],
      "gpt-5-mini" => [0.25, 0.025, 2.00],
      "gpt-5-nano" => [0.05, 0.005, 0.40],
      "gpt-5.4" => [2.50, 0.25, 15.00],
      "gpt-5.4-mini" => [0.75, 0.075, 4.50],
      "gpt-5.4-nano" => [0.20, 0.02, 1.25],
      "gpt-5.6-luna" => [0.20, 0.02, 1.20],
      "gpt-5.6-terra" => [2.00, 0.20, 12.00],
      "gpt-6-astra" => [10.00, 1.00, 50.00],
      "gpt-5.5" => [5.00, 0.50, 30.00],
      "gpt-6-luna" => [0.10, 0.01, 0.50],
      "gpt-6-sol" => [2.00, 0.20, 10.00]
    }.freeze

    class BudgetExceeded < StandardError; end
    class ScriptExhausted < StandardError; end

    class OutputTruncated < StandardError
      attr_reader :text, :model, :max_tokens, :output_tokens, :reasoning_tokens

      def initialize(text, model:, max_tokens:, output_tokens:, reasoning_tokens: 0)
        @text = text
        @model = model
        @max_tokens = max_tokens
        @output_tokens = output_tokens
        @reasoning_tokens = reasoning_tokens
        shown = text.empty? ? "no visible text" : "#{text.length} characters of text"
        super(
          "#{model} stopped at max_tokens=#{max_tokens} with #{shown} " \
          "(#{output_tokens} output tokens, #{reasoning_tokens} of them hidden reasoning). " \
          "Ask for a shorter reply, or call again with a larger max_tokens."
        )
      end
    end

    module_function

    def load_env(repo_root = REPO_ROOT)
      path = File.join(repo_root, ".env")
      return unless File.file?(path)

      File.foreach(path) do |line|
        line = line.strip
        next if line.empty? || line.start_with?("#")

        key, value = line.split("=", 2)
        next unless key && value

        key = key.strip
        value = value.strip
        value = value[1..-2] if value.length >= 2 && ((value.start_with?('"') && value.end_with?('"')) || (value.start_with?("'") && value.end_with?("'")))
        ENV[key] ||= value
      end
    end

    def resolve_model(role_or_model = nil)
      name = role_or_model || "grading"
      return ENV.fetch("CS329Z_#{name.upcase}_MODEL", DEFAULT_MODELS[name]) if DEFAULT_MODELS.key?(name)

      name
    end

    def price(model)
      short = model.to_s.split("/").last
      best = nil
      PRICES.each do |prefix, values|
        next unless short == prefix || short.start_with?("#{prefix}-20")

        best = [prefix, values] if best.nil? || prefix.length > best[0].length
      end
      raise KeyError, "No price on file for model #{short.inspect}. Add it to PRICES in cs329z_hw1/llm.rb." unless best

      best[1]
    end

    def cost_usd(model, input_tokens, cached_tokens, output_tokens)
      p_in, p_cached, p_out = price(model)
      fresh = [input_tokens - cached_tokens, 0].max
      (fresh * p_in + cached_tokens * p_cached + output_tokens * p_out) / 1_000_000.0
    end

    def cache_dir
      Pathname(ENV.fetch("CS329Z_CACHE_DIR", File.join(REPO_ROOT, ".lm_cache")))
    end

    def read_ledger
      path = cache_dir.join("ledger.jsonl")
      return [] unless path.file?

      path.read(encoding: "UTF-8").lines.filter_map do |line|
        line = line.strip
        next if line.empty?

        begin
          JSON.parse(line)
        rescue JSON::ParserError
          nil
        end
      end
    end

    def total_spend
      read_ledger.sum { |row| row.fetch("cost_usd", 0.0) }
    end

    def append_ledger(row)
      path = cache_dir.join("ledger.jsonl")
      FileUtils.mkdir_p(path.dirname)
      File.open(path, "a", encoding: "UTF-8") { |f| f.puts(JSON.generate(row)) }
    end

    def validate_messages(messages)
      unless messages.is_a?(Array) && !messages.empty?
        raise ArgumentError, "messages must be a non-empty list of {'role', 'content'} hashes"
      end

      messages.each do |m|
        unless m.is_a?(Hash) && m.keys.map(&:to_s).sort == %w[content role]
          raise ArgumentError, "each message must have exactly the keys 'role' and 'content', got #{m.inspect}"
        end
        role = m["role"] || m[:role]
        content = m["content"] || m[:content]
        raise ArgumentError, "role must be one of #{VALID_ROLES}, got #{role.inspect}" unless VALID_ROLES.include?(role)
        raise ArgumentError, "message content must be a string" unless content.is_a?(String)
      end
    end

    class LM
      attr_reader :model, :temperature, :max_tokens, :tag, :salt
      attr_accessor :calls, :cached_calls, :input_tokens, :output_tokens, :cost_usd, :seconds

      def initialize(model = nil, temperature: 0.0, max_tokens: 4096, tag: nil, cache: true, salt: "")
        LLM.load_env
        @model = LLM.resolve_model(model)
        LLM.price(@model)
        @temperature = temperature
        @max_tokens = max_tokens
        @tag = tag
        @cache = cache
        @salt = salt
        @calls = 0
        @cached_calls = 0
        @input_tokens = 0
        @output_tokens = 0
        @cost_usd = 0.0
        @seconds = 0.0
        @no_temperature = false
        @no_effort = false
        @client = nil
      end

      def cache?
        @cache
      end

      def call(messages)
        LLM.validate_messages(messages)
        normalized = messages.map { |m| { "role" => m["role"] || m[:role], "content" => m["content"] || m[:content] } }
        key = cache_key(normalized)
        path = LLM.cache_dir.join(key[0, 2], "#{key}.json")
        self.calls += 1
        if @cache && path.file?
          self.cached_calls += 1
          return JSON.parse(path.read(encoding: "UTF-8"))["text"]
        end

        check_budget
        started = Time.now
        text, usage = complete(normalized)
        elapsed = Time.now - started
        cost = usage["cost"] || LLM.cost_usd(@model, usage["input"], usage["cached"], usage["output"])
        self.input_tokens += usage["input"]
        self.output_tokens += usage["output"]
        self.cost_usd += cost
        self.seconds += elapsed
        truncated = usage["finish_reason"] == "length"
        LLM.append_ledger(
          "ts" => started.to_f.round(3),
          "model" => @model,
          "tag" => @tag || ENV.fetch("CS329Z_TAG", ""),
          "input_tokens" => usage["input"],
          "cached_tokens" => usage["cached"],
          "output_tokens" => usage["output"],
          "cost_usd" => cost,
          "seconds" => elapsed.round(3),
          "finish_reason" => usage["finish_reason"]
        )
        if truncated
          raise OutputTruncated.new(
            text,
            model: @model,
            max_tokens: @max_tokens,
            output_tokens: usage["output"],
            reasoning_tokens: usage["reasoning"] || 0
          )
        end
        if @cache && !text.strip.empty?
          FileUtils.mkdir_p(path.dirname)
          tmp = path.sub_ext(".#{Process.pid}.#{Thread.current.object_id}.tmp")
          tmp.write(JSON.generate("text" => text, "model" => @model), encoding: "UTF-8")
          File.rename(tmp, path)
        end
        text
      end

      alias [] call

      def usage
        {
          "model" => @model,
          "calls" => @calls,
          "cached_calls" => @cached_calls,
          "input_tokens" => @input_tokens,
          "output_tokens" => @output_tokens,
          "cost_usd" => @cost_usd,
          "seconds" => @seconds
        }
      end

      private

      def cache_key(messages)
        effort = ENV.fetch("CS329Z_REASONING_EFFORT", DEFAULT_REASONING_EFFORT)
        blob = JSON.generate([@model, @temperature, @max_tokens, effort, @salt, messages])
        Digest::SHA256.hexdigest(blob)
      end

      def check_budget
        cap = ENV["CS329Z_BUDGET_USD"]
        return unless cap && !cap.empty?

        spent = LLM.total_spend
        cap_value = Float(cap)
        return unless spent >= cap_value

        raise BudgetExceeded,
              format("Spent $%.2f of the $%.2f cap set by CS329Z_BUDGET_USD. Raise the cap in .env if you mean to continue.",
                     spent, cap_value)
      end

      def complete(messages)
        key = ENV["OPENROUTER_API_KEY"]
        raise "OPENROUTER_API_KEY is not set. Copy .env.example to .env and add your key." if key.nil? || key.empty?

        uri = URI("#{OPENROUTER_URL}/chat/completions")
        body = {
          "model" => @model,
          "messages" => messages,
          "max_tokens" => @max_tokens,
          "usage" => { "include" => true }
        }
        body["temperature"] = @temperature unless @no_temperature
        effort = ENV.fetch("CS329Z_REASONING_EFFORT", DEFAULT_REASONING_EFFORT)
        body["reasoning"] = { "effort" => effort } if !effort.empty? && !@no_effort

        response = post_json(uri, body, key)
        if response.code.to_i >= 400
          text = response.body.to_s
          if text.include?("temperature") && body.key?("temperature")
            @no_temperature = true
            body.delete("temperature")
            response = post_json(uri, body, key)
          elsif text.include?("reasoning") && body.key?("reasoning")
            @no_effort = true
            body.delete("reasoning")
            response = post_json(uri, body, key)
          end
        end
        unless response.code.to_i.between?(200, 299)
          raise "OpenRouter error #{response.code}: #{response.body.to_s[0, 1000]}"
        end

        data = JSON.parse(response.body)
        choice = data.fetch("choices", []).first || {}
        text = choice.dig("message", "content").to_s
        u = data["usage"] || {}
        details = u["prompt_tokens_details"] || {}
        out_details = u["completion_tokens_details"] || {}
        usage = {
          "input" => u["prompt_tokens"].to_i,
          "cached" => details["cached_tokens"].to_i,
          "output" => u["completion_tokens"].to_i,
          "reasoning" => out_details["reasoning_tokens"].to_i,
          "finish_reason" => choice["finish_reason"]
        }
        usage["cost"] = u["cost"].to_f if u["cost"].is_a?(Numeric)
        [text, usage]
      end

      def post_json(uri, body, key)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.read_timeout = 120
        http.open_timeout = 30
        request = Net::HTTP::Post.new(uri.request_uri)
        request["Authorization"] = "Bearer #{key}"
        request["Content-Type"] = "application/json"
        request["HTTP-Referer"] = "https://github.com/juuh42dias/assignment1-harness"
        request["X-Title"] = "CS329Z HW1"
        request.body = JSON.generate(body)
        http.request(request)
      end
    end

    class ScriptedLM
      attr_reader :script, :formatter, :calls, :replies

      def initialize(script, formatter: nil, repeat_last: false)
        @script = script.dup
        @formatter = formatter
        @repeat_last = repeat_last
        @calls = []
        @replies = []
      end

      def model
        "scripted"
      end

      def call(messages)
        LLM.validate_messages(messages)
        index = @calls.length
        @calls << deep_copy(messages)
        if index >= @script.length
          unless @repeat_last && !@script.empty?
            raise ScriptExhausted,
                  "ScriptedLM was called #{index + 1} times but the script has #{@script.length} entries. " \
                  "Your code made a model call the test did not expect."
          end
          index = @script.length - 1
        end
        entry = @script[index]
        reply = if entry.respond_to?(:call)
                  entry.call(@calls.last)
                elsif entry.is_a?(Hash)
                  render(entry)
                else
                  entry.to_s
                end
        @replies << reply
        reply
      end

      alias [] call

      def remaining
        [@script.length - @calls.length, 0].max
      end

      def usage
        { "model" => "scripted", "calls" => @calls.length, "cost_usd" => 0.0 }
      end

      private

      def render(entry)
        text = entry["text"] || entry[:text] || ""
        call = entry["tool_call"] || entry[:tool_call]
        return text if call.nil?

        raise "ScriptedLM needs a formatter to render scripted tool calls" if @formatter.nil?

        name = call["name"] || call[:name]
        args = call["args"] || call[:args] || {}
        @formatter.call(text, ToolCall.new(name, args))
      end

      def deep_copy(value)
        Marshal.load(Marshal.dump(value))
      end
    end

    def spending_report(rows = nil)
      rows = read_ledger if rows.nil?
      return "No LLM calls recorded yet." if rows.empty?

      by_model = Hash.new { |h, k| h[k] = { "calls" => 0, "cut" => 0, "in" => 0, "out" => 0, "usd" => 0.0, "sec" => 0.0 } }
      by_tag = Hash.new { |h, k| h[k] = { "calls" => 0, "cut" => 0, "in" => 0, "out" => 0, "usd" => 0.0, "sec" => 0.0 } }
      rows.each do |row|
        model = row.fetch("model", "?")
        short = model.split("-20").first
        tag_key = "#{row['tag'].to_s.empty? ? '(untagged)' : row['tag']} [#{short}]"
        [[by_model, model], [by_tag, tag_key]].each do |table, key|
          agg = table[key]
          agg["calls"] += 1
          agg["cut"] += row["finish_reason"] == "length" ? 1 : 0
          agg["in"] += row.fetch("input_tokens", 0)
          agg["out"] += row.fetch("output_tokens", 0)
          agg["usd"] += row.fetch("cost_usd", 0.0)
          agg["sec"] += row.fetch("seconds", 0.0)
        end
      end
      lines = []
      [["By model", by_model], ["By tag and model", by_tag]].each do |title, table|
        lines << title
        lines << format("  %-72s%7s%5s%12s%10s%9s%8s", "name", "calls", "cut", "in tok", "out tok", "USD", "sec")
        table.sort_by { |_, agg| -agg["usd"] }.each do |key, agg|
          lines << format("  %-72s%7d%5s%12d%10d%9.3f%8.0f",
                          key[-71..] || key, agg["calls"], agg["cut"].zero? ? "" : agg["cut"],
                          agg["in"], agg["out"], agg["usd"], agg["sec"])
        end
        lines << ""
      end
      total = rows.sum { |r| r.fetch("cost_usd", 0.0) }
      cut = rows.count { |r| r["finish_reason"] == "length" }
      lines << format("Total: %d calls, $%.3f%s", rows.length, total, cut.zero? ? "" : "; #{cut} cut off at max_tokens")
      lines.join("\n")
    end
  end

  LM = LLM::LM
  ScriptedLM = LLM::ScriptedLM
  OutputTruncated = LLM::OutputTruncated
  BudgetExceeded = LLM::BudgetExceeded
  ScriptExhausted = LLM::ScriptExhausted
end

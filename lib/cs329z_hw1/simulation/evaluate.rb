# frozen_string_literal: true

require "fileutils"
require "pathname"
require "time"

module Cs329zHw1
  module Simulation
    EVAL_SIZE = 20
    FULL_CREDIT = 16
    MAX_POINTS = 10
    DEFAULT_CONCURRENCY = 4

    module_function

    def adapter_agent_factory(adapters, model: nil)
      lambda do |persona|
        lm = LM.new(model, tag: "sim_eval/#{persona.id}/agent", salt: eval_salt)
        aux = LM.new(model, tag: "sim_eval/#{persona.id}/agent_aux", salt: eval_salt)
        make_session = lambda do |config|
          session_config = config.dup
          session_config.aux_lm = aux
          adapters.run_agent_session(lm, nil, session_config)
        end
        [make_session, [lm, aux]]
      end
    end

    def run_eval(personas, agent_factory, concurrency: DEFAULT_CONCURRENCY, out_dir: nil, workdir: nil)
      out_dir = Pathname(out_dir) unless out_dir.nil?
      FileUtils.mkdir_p(out_dir) unless out_dir.nil?
      queue = Queue.new
      personas.each_with_index { |persona, index| queue << [index, persona] }
      results = Array.new(personas.length)
      lock = Mutex.new
      worker_count = [concurrency.to_i, 1].max
      workers = Array.new([worker_count, personas.length].min) do
        Thread.new do
          loop do
            index, persona = begin
              queue.pop(true)
            rescue ThreadError
              break
            end
            make_session, agent_lms = agent_factory.call(persona)
            memory_out = out_dir && out_dir.join("#{persona.id}.memory")
            record = run_persona(persona, make_session, agent_lms: agent_lms, workdir: workdir, memory_out: memory_out)
            unless out_dir.nil?
              out_dir.join("#{persona.id}.json").write(record.to_json, encoding: "UTF-8")
            end
            lock.synchronize { results[index] = record }
          end
        end
      end
      workers.each(&:value)
      unless out_dir.nil?
        out_dir.join("summary.txt").write("#{format_table(results)}\n", encoding: "UTF-8")
      end
      results
    end

    def required_successes(n, full_credit: FULL_CREDIT, eval_size: EVAL_SIZE)
      (full_credit * n) / eval_size
    end

    def points(successes, n = EVAL_SIZE)
      [0, MAX_POINTS - [0, required_successes(n) - successes].max].max
    end

    def format_table(records, verbose: false)
      width = ([records.map(&:persona_id).map(&:length).max] + [7]).max
      lines = [format("%-#{width}s  %-15s%-7s%5s%6s%9s%7s", "persona", "category", "result", "turns", "tools", "new USD", "sec")]
      records.each do |record|
        tools = record.sessions.sum do |session|
          Array(session.transcript).count { |event| event["type"] == "tool_call" }
        end
        lines << format(
          "%-#{width}s  %-15s%-7s%5d%6d%9.4f%7.1f",
          record.persona_id,
          record.category,
          record.success ? "PASS" : "FAIL",
          record.user_turns,
          tools,
          record.cost_usd,
          record.seconds
        )
        if record.error
          lines << "    agent raised: #{record.error.strip.split("\n").last}"
        end
        record.failed_checks.each do |check|
          lines << "    check failed: #{check.type}: #{check.detail}"
        end
        if record.judge && !record.error && (verbose || !record.judge.passed)
          lines << "    judge #{record.judge.passed ? 'PASS' : 'FAIL'}: #{record.judge.reason}"
        end
      end
      n = records.length
      successes = records.count(&:success)
      cost = records.sum(&:cost_usd)
      lines << ""
      lines << "Successful conversations: #{successes} of #{n} (full credit at this size needs #{required_successes(n)}). New spending: $#{format('%.4f', cost)}."
      lines << "\"new USD\" is what this run added to your bill. A conversation whose model calls were all in the cache shows 0.0000: it was replayed from the cache. Any change to your agent's prompt or tool descriptions changes its model calls, so the conversation runs again and is charged."
      lines << "Points under the handout's rule: #{points(successes)} of #{MAX_POINTS}." if n == EVAL_SIZE
      lines.join("\n")
    end

    def new_run_dir(base = "runs")
      Pathname(base).join(Time.now.strftime("sim-%Y%m%d-%H%M%S"))
    end
  end
end

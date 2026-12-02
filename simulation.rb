#!/usr/bin/env ruby
# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("lib", __dir__))
require "cs329z_hw1"
require "optparse"
require "pathname"

module Cs329zHw1
  module SimulationCLI
    DEFAULT_PERSONA_DIR = "test/fixtures/personas"

    module_function

    def main(argv = ARGV)
      personas_dir = DEFAULT_PERSONA_DIR
      slice = nil
      only = nil
      out_dir = nil
      concurrency = Simulation::DEFAULT_CONCURRENCY
      model = nil
      verbose = false
      rescore = nil
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: ruby simulation.rb [PERSONAS_DIR] [options]"
        opts.on("--slice N", Integer, "run only the first N personas (default: CS329Z_EVAL_SLICE, else all)") { |v| slice = v }
        opts.on("--only TEXT", "run only personas whose id or category contains this text") { |v| only = v }
        opts.on("--out DIR", "directory for the records (default: runs/sim-<time>)") { |v| out_dir = Pathname(v) }
        opts.on("--concurrency N", Integer, "conversations run at the same time") { |v| concurrency = v }
        opts.on("--model NAME", 'agent model: "grading" (default) or a model name') { |v| model = v }
        opts.on("--salt STRING", "repeat the run without the cache") { |v| ENV["CS329Z_EVAL_SALT"] = v }
        opts.on("--verbose", "print the judge's reason for passed conversations too") { verbose = true }
        opts.on("--rescore DIR", "score the saved records in this directory again without running the agent") { |v| rescore = Pathname(v) }
        opts.on("-h", "--help") do
          puts opts
          puts
          puts "Examples:"
          puts "  ruby simulation.rb"
          puts "  ruby simulation.rb --slice 3"
          puts "  ruby simulation.rb --only coding"
          puts "  ruby simulation.rb --rescore runs/sim-20261202-120000"
          return 0
        end
      end
      parser.parse!(argv)
      personas_dir = argv.shift unless argv.empty?

      personas = Simulation.load_personas(personas_dir)
      if personas.empty?
        warn "No persona files (*.json) found in #{personas_dir}."
        return 2
      end
      if only
        personas = personas.select { |persona| persona.id.include?(only) || persona.category.include?(only) }
      end
      n = slice
      n = (ENV["CS329Z_EVAL_SLICE"] || "0").to_i if n.nil?
      personas = personas.first(n) if n.to_i.positive?

      if rescore
        records = rescore_records(personas, rescore)
        if records.empty?
          warn "No saved records for these personas in #{rescore}."
          return 2
        end
        puts Simulation.format_table(records, verbose: verbose)
        return 0
      end

      out_dir ||= Simulation.new_run_dir
      factory = Simulation.adapter_agent_factory(Adapters, model: model)
      records = Simulation.run_eval(
        personas,
        factory,
        concurrency: concurrency,
        out_dir: out_dir
      )
      puts Simulation.format_table(records, verbose: verbose)
      puts "Records saved in #{out_dir}/"
      0
    end

    def rescore_records(personas, directory)
      records = []
      personas.each do |persona|
        path = directory.join("#{persona.id}.json")
        next unless path.file?

        record = Simulation::ConversationRecord.from_json(path.read(encoding: "UTF-8"))
        judge = Simulation.make_judge_lm(persona)
        Simulation.score(persona, record, judge)
        record.usage = { "judge" => judge.usage }
        path.write(record.to_json, encoding: "UTF-8")
        records << record
      end
      records
    end
  end
end

exit(Cs329zHw1::SimulationCLI.main) if $PROGRAM_NAME == __FILE__

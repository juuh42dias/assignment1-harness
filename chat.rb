#!/usr/bin/env ruby
# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("lib", __dir__))
require "cs329z_hw1"
require "json"
require "optparse"
require "pathname"
require "time"

module Cs329zHw1
  module ChatCLI
    module_function

    def main(argv = ARGV)
      mode = "confirm"
      memory_dir = ".lm_cache/chat_memory"
      out_dir = "runs"
      OptionParser.new do |opts|
        opts.banner = "Usage: ruby chat.rb [options]"
        opts.on("--mode MODE", %w[confirm auto], "confirm (default) or auto") { |value| mode = value }
        opts.on("--memory-dir DIR", "where durable memory is stored") { |value| memory_dir = value }
        opts.on("--out DIR", "where the conversation JSON is saved") { |value| out_dir = value }
        opts.on("-h", "--help") do
          puts opts
          return 0
        end
      end.parse!(argv)

      user = ConsoleUser.new
      aux = LLM::LM.new(nil, tag: "chat/aux")
      lm = LLM::LM.new(nil, tag: "chat")
      config = AgentConfig.new(mode: mode, user: user, memory_dir: memory_dir, aux_lm: aux)
      session = Adapters.run_agent_session(lm, nil, config)

      puts "Cardinal Agent (#{mode} mode, memory in #{memory_dir}). Type exit to leave."
      started = Time.now.strftime("%Y%m%d-%H%M%S")
      turns = []
      loop do
        print "\nyou> "
        $stdout.flush
        line = $stdin.gets
        break if line.nil?

        message = line.strip
        break if %w[exit quit].include?(message.downcase)
        next if message.empty?

        result = session.send(message)
        note = result.status == "done" ? "" : " [stopped: #{result.status}]"
        puts "\nagent#{note}> #{result.text}"
        turns << { "user" => message, "agent" => result.text, "status" => result.status }
      end

      if turns.empty?
        puts
        return 0
      end

      Pathname(out_dir).mkpath
      path = Pathname(out_dir).join("chat-#{started}.json")
      record = {
        "started" => started,
        "mode" => mode,
        "model" => lm.model,
        "turns" => turns,
        "transcript" => session.transcript,
        "usage" => { "agent" => lm.usage, "aux" => aux.usage }
      }
      path.write(JSON.pretty_generate(record), encoding: "UTF-8")
      puts "Saved this conversation to #{path}"
      0
    end
  end
end

exit(Cs329zHw1::ChatCLI.main) if $PROGRAM_NAME == __FILE__

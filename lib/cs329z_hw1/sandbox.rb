# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "pathname"
require "shellwords"
require "tmpdir"

module Cs329zHw1
  module Sandbox
    ALLOWED_PROGRAMS = %w[
      python3 python cat head tail grep wc sort uniq cut sed awk tr ls find jq diff comm paste join nl
      tee xargs basename dirname date seq mkdir
    ].freeze
    SHELL_BUILTINS = ["cd", "echo", "printf", "pwd", "read", "test", "[", "true", "false"].freeze
    MAX_OUTPUT_BYTES = 4_000_000
    KEYWORDS = %w[if then elif else fi while until do done ! { }].freeze
    SYSTEM_PATH = "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"
    SHELL = File.exist?("/bin/bash") ? "/bin/bash" : "/bin/sh"

    class TerminalResult
      attr_accessor :stdout, :stderr, :exit_code, :timed_out, :rejected, :reason

      def initialize(stdout: "", stderr: "", exit_code: nil, timed_out: false, rejected: false, reason: "")
        @stdout = stdout
        @stderr = stderr
        @exit_code = exit_code
        @timed_out = timed_out
        @rejected = rejected
        @reason = reason
      end

      def ok?
        !rejected && !timed_out && exit_code == 0
      end
    end

    module_function

    def simple_commands(cmd)
      parts = []
      current = +""
      quote = nil
      i = 0
      while i < cmd.length
        c = cmd[i]
        if quote == "'"
          quote = nil if c == "'"
        elsif c == "\\"
          nxt = cmd[i + 1] || ""
          current << c << nxt
          i += 2
          next
        elsif c == "`" || cmd[i, 2] == "$(" || cmd[i, 2] == "$'"
          raise ArgumentError, "command substitution ($(...) or backticks) and $'...' are not supported"
        elsif quote == '"'
          quote = nil if c == '"'
        elsif c == "'" || c == '"'
          quote = c
        elsif cmd[i, 2] == "<<"
          raise ArgumentError, "here-documents (<<) are not supported; use python3 -c '...' instead"
        elsif c == "#" && (i.zero? || " \t\n;|&()".include?(cmd[i - 1]))
          newline = cmd.index("\n", i)
          i = newline ? newline : cmd.length
          next
        elsif "|;()\n".include?(c) || (c == "&" && cmd[i - 1] != "<" && cmd[i - 1] != ">" && cmd[i + 1] != ">")
          parts << current
          current = +" "
          c = " "
        end
        current << c
        i += 1
      end
      raise ArgumentError, "unbalanced quote" if quote

      parts << current
    end

    def program(simple_command)
      words = Shellwords.split(simple_command)
      until words.empty?
        word = words.shift
        return nil if word == "for"

        if word.match?(/\A\d*[<>]|&>/)
          words.shift if word[-1] == "<" || word[-1] == ">" || word[-1] == "&"
        elsif !KEYWORDS.include?(word)
          return word
        end
      end
      nil
    end

    def check_command(cmd)
      allowed = ALLOWED_PROGRAMS + SHELL_BUILTINS
      programs = simple_commands(cmd).map { |part| program(part) }
      programs.each do |name|
        next if name.nil?
        next if allowed.include?(name)

        return "Command rejected: #{name.inspect} is not an allowed program. Allowed: #{allowed.join(', ')}."
      end
      return "Command rejected: it contains no program to run." unless programs.any?

      ""
    rescue ArgumentError => e
      "Command rejected: #{e.message}."
    end

    def state_dir
      @state_dir ||= begin
        dir = Dir.mktmpdir("cs329z_hw1_sandbox_")
        at_exit { FileUtils.rm_rf(dir) }
        File.realpath(dir)
      end
    end

    def bin_dir
      @bin_dir ||= begin
        dir = File.join(state_dir, "bin")
        FileUtils.mkdir_p(dir)
        python = find_program("python3") || find_program("python")
        ALLOWED_PROGRAMS.each do |name|
          target = if name.start_with?("python")
                     python
                   else
                     find_program(name)
                   end
          next unless target

          link = File.join(dir, name)
          File.symlink(target, link) unless File.exist?(link)
        end
        dir
      end
    end

    def find_program(name)
      ENV.fetch("PATH", SYSTEM_PATH).split(File::PATH_SEPARATOR).each do |dir|
        path = File.join(dir, name)
        return path if File.file?(path) && File.executable?(path)
      end
      SYSTEM_PATH.split(":").each do |dir|
        path = File.join(dir, name)
        return path if File.file?(path) && File.executable?(path)
      end
      nil
    end

    def make_workspace(path = nil)
      ws = path.nil? ? Dir.mktmpdir("cs329z_hw1_ws_") : File.expand_path(path)
      FileUtils.mkdir_p(ws)
      emails = File.join(ws, "emails.jsonl")
      docs = File.join(ws, "docs")
      if File.file?(Data.emails_path) && !File.exist?(emails) && !File.symlink?(emails)
        cloned = false
        if RUBY_PLATFORM.include?("darwin")
          cloned = system("cp", "-c", Data.emails_path, emails, out: File::NULL, err: File::NULL)
        end
        unless cloned
          begin
            File.symlink(File.realpath(Data.emails_path), emails)
            File.chmod(0o444, Data.emails_path)
          rescue StandardError
            FileUtils.cp(Data.emails_path, emails)
          end
        end
      end
      if Dir.exist?(Data::DOCS_DIR) && !File.exist?(docs)
        FileUtils.cp_r(Data::DOCS_DIR, docs)
      end
      ws
    end

    def default_workspace
      @default_workspace ||= make_workspace(File.join(state_dir, "workspace"))
    end

    def jail_argv(workspace)
      return [] unless RUBY_PLATFORM.include?("darwin") && File.exist?("/usr/bin/sandbox-exec")

      ws = File.realpath(workspace)
      home = File.realpath(Dir.home)
      repo = File.realpath(Data::REPO_ROOT)
      py = File.realpath(RbConfig::CONFIG["prefix"])
      bin = File.realpath(bin_dir)
      emails = File.realpath(Data.emails_path) rescue File.expand_path(Data.emails_path)
      q = ->(value) { JSON.generate(value) }
      profile = "(version 1)(allow default)(deny network*)" \
                "(deny file-write*)(allow file-write* (subpath #{q.call(ws)}) (subpath \"/dev/fd\")" \
                "(literal \"/dev/null\") (literal \"/dev/stdout\") (literal \"/dev/stderr\"))" \
                "(deny file-read* (subpath #{q.call(home)}) (subpath #{q.call(repo)}))" \
                "(allow file-read* (subpath #{q.call(ws)}) (subpath #{q.call(py)}) (literal #{q.call(emails)}))"
      ["/usr/bin/sandbox-exec", "-p", profile]
    end

    def jail
      @jail ||= begin
        argv = jail_argv(state_dir)
        if argv.empty?
          "none"
        else
          _out, _err, status = Open3.capture3(*argv, SHELL, "-c", "true")
          status.success? ? File.basename(argv.first) : "none"
        end
      rescue StandardError
        "none"
      end
    end

    def truncate_output(bytes)
      note = bytes.bytesize >= MAX_OUTPUT_BYTES ? "\n[sandbox: output cut off after #{MAX_OUTPUT_BYTES} bytes]" : ""
      bytes.dup.force_encoding("UTF-8").scrub + note
    end

    def run_terminal(cmd, workspace: nil, timeout: 10.0)
      reason = check_command(cmd)
      return TerminalResult.new(rejected: true, reason: reason) unless reason.empty?

      ws = workspace.nil? ? default_workspace : make_workspace(workspace)
      env = {
        "PATH" => bin_dir,
        "HOME" => ws,
        "TMPDIR" => ws,
        "LC_ALL" => "C",
        "PYTHONUTF8" => "1",
        "PYTHONDONTWRITEBYTECODE" => "1"
      }
      argv = (jail == "none" ? [] : jail_argv(ws)) + [SHELL, "-c", cmd]
      out_file = File.join(state_dir, "out-#{Process.pid}-#{Thread.current.object_id}-#{rand(1_000_000)}")
      err_file = File.join(state_dir, "err-#{Process.pid}-#{Thread.current.object_id}-#{rand(1_000_000)}")
      timed_out = false
      pid = Process.spawn(env, *argv, chdir: ws, in: File::NULL, out: out_file, err: err_file, pgroup: true)
      status = nil
      deadline = Time.now + timeout
      loop do
        _pid, status = Process.waitpid2(pid, Process::WNOHANG)
        break if status

        if Time.now >= deadline
          timed_out = true
          begin
            Process.kill("KILL", -pid)
          rescue Errno::ESRCH, Errno::EPERM
            nil
          end
          _pid, status = Process.waitpid2(pid)
          break
        end
        sleep 0.01
      end
      out = File.exist?(out_file) ? File.binread(out_file)[0, MAX_OUTPUT_BYTES] : ""
      err = File.exist?(err_file) ? File.binread(err_file)[0, MAX_OUTPUT_BYTES] : ""
      FileUtils.rm_f([out_file, err_file])
      TerminalResult.new(
        stdout: truncate_output(out),
        stderr: truncate_output(err),
        exit_code: timed_out ? nil : status.exitstatus,
        timed_out: timed_out,
        reason: timed_out ? format("Timed out after %g seconds; the command was killed.", timeout) : ""
      )
    rescue Errno::ENOENT => e
      TerminalResult.new(rejected: true, reason: "Command rejected: #{e.message}.")
    end
  end
end

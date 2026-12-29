#!/usr/bin/env ruby
# frozen_string_literal: true

# aiops owner-run: runs one Owner-only aiops command for an Owner slash command
# (.claude/skills/aiops-approve, aiops-allow-structure-edit, aiops-owner).
#
#   aiops owner-run --project DIR WORDS... 'ARGUMENT STRING'
#
# Claude Code runs the skill's !`...` line when the user types the slash
# command, also from the Claude app over Remote Control, where `! command`
# shell mode is not available. The skills set disable-model-invocation, and
# the guard blocks agents from running owner-run, so only the Owner reaches it.
#
# Every argument is split shell-style (the slash command's argument string
# arrives as one quoted word), only the Owner commands below are accepted, and
# the command runs without a shell. The output and the exit status are printed
# and owner-run itself exits 0, so the slash command always shows the result.

require "open3"
require "shellwords"

module OwnerRun
  # [words the command starts with, how it reads to the user]
  COMMANDS = [
    [%w[approve], "Task 승인"],
    [%w[orchestrate approve], "Task 승인"],
    [%w[guard allow-structure-edit], "Agent Registry 구조 변경 허용"],
    [%w[seed], "어댑터·core 다시 만들기"],
    [%w[migrate], "운영 기록 이전"],
    [%w[feedback config], "피드백 보낼 GitHub 계정"],
    [%w[agent rename], "Agent 이름 바꾸기"],
    [%w[agent migrate-identities], "Agent ID 이전"]
  ].freeze
  UNSUBSTITUTED = "$ARGUMENTS"

  class Error < StandardError; end

  module_function

  def parse(argv)
    argv = argv.dup
    project = nil
    if argv.first == "--project"
      argv.shift
      project = argv.shift
      raise Error, "--project needs a directory" if project.to_s.empty?
    end
    words = argv.flat_map do |arg|
      raise Error, "슬래시 명령의 인자가 전달되지 않았습니다($ARGUMENTS 그대로)." if arg.include?(UNSUBSTITUTED)

      Shellwords.split(arg)
    end
    [project, words]
  rescue ArgumentError => e
    raise Error, "인자를 읽을 수 없습니다: #{e.message}"
  end

  def allowed?(words)
    COMMANDS.any? { |prefix, _label| words.first(prefix.length) == prefix }
  end

  def usage
    lines = ["Owner 슬래시 명령으로 실행할 수 있는 aiops 명령:"]
    COMMANDS.each { |prefix, label| lines << "  aiops #{prefix.join(' ')} ...  (#{label})" }
    lines.join("\n")
  end

  def run(aiops, argv)
    project, words = parse(argv)
    raise Error, "실행할 aiops 명령이 없습니다.\n#{usage}" if words.empty?
    raise Error, "aiops #{words.first(2).join(' ')} 는 Owner 슬래시 명령으로 실행하지 않습니다.\n#{usage}" unless allowed?(words)
    raise Error, "프로젝트 폴더가 없습니다: #{project}" if project && !Dir.exist?(project)

    dir = project || Dir.pwd
    puts "$ aiops #{Shellwords.join(words)}"
    puts "(폴더: #{dir})"
    output, status = Open3.capture2e(aiops, *words, chdir: dir)
    puts output unless output.empty?
    puts status.success? ? "결과: 성공 (exit 0)" : "결과: 실패 (exit #{status.exitstatus})"
  rescue Error => e
    puts "결과: 실행하지 않음"
    puts e.message
  end
end

if $PROGRAM_NAME == __FILE__
  aiops = ARGV.shift.to_s
  abort "usage: owner_run.rb AIOPS_PATH [--project DIR] WORDS..." if aiops.empty?
  aiops = File.expand_path(aiops)
  # Run the real aiops, not the project's .ai link, so seed --force never relinks .ai to itself.
  aiops = File.realpath(aiops) if File.exist?(aiops)
  OwnerRun.run(aiops, ARGV)
  exit 0
end

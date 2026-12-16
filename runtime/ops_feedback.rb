#!/usr/bin/env ruby
# frozen_string_literal: true

# aiops feedback: problems with aiops itself (not with the project), recorded
# by project agents and sent to the ai-agent-ops GitHub repository as issues.
#
#   aiops feedback new   - an agent records what went wrong in
#                          .ai_project/ops_feedback/FB-YYYYMMDD-NNN.md
#   aiops feedback send  - shows the masked issue text; with --yes (after the
#                          Owner says to send) creates the GitHub issue, or
#                          prints a prefilled issue link when gh is missing
#
# Judging and fixing the feedback happens in the ai-agent-ops repository, so
# there is no list or resolve command here.

require "date"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "rbconfig"
require "tempfile"
require "uri"
require_relative "front_matter"
require_relative "history"

module OpsFeedback
  SCHEMA = "aiops.ops_feedback.v1"
  DIR = ".ai_project/ops_feedback"
  DEFAULT_REPO = "cschoi724/ai-agent-ops"
  TITLE_PREFIX = "[aiops-feedback]"
  MARKER = "<!-- aiops-feedback v1 -->"
  PLACEHOLDER = "(작성 전)"
  KINDS = { "bug" => "오류", "confusing" => "사용법 혼동", "request" => "기능 요청", "other" => "기타" }.freeze
  SECTIONS = [
    ["happened", "현상"],
    ["steps", "재현 방법"],
    ["expected", "기대 동작"],
    ["cause", "추정 원인"],
    ["workaround", "임시 조치"]
  ].freeze
  URL_BODY_LIMIT = 6000
  PRIVATE_WORDS = "private_words.txt"
  PRIVATE_WORDS_HEADER = <<~TXT
    # aiops feedback 로 보내면 안 되는 말(고객사, 제품·기능 이름, 내부 시스템 이름 등)을 한 줄에 하나씩 적는다.
    # aiops feedback send 는 이 말이 들어 있으면 보내지 않는다. '#' 으로 시작하는 줄은 무시한다.
  TXT
  PRODUCT_FILE = /(?<![\w.-])[\w.-]+\.(?:swift|kt|kts|java|m|mm|h|hpp|c|cc|cpp|cs|js|mjs|ts|tsx|jsx|vue|py|go|rs|php|dart|scala|gradle|xib|storyboard|plist|xcconfig|pbxproj|entitlements|json|ya?ml|xml|toml|ini|env|properties|sql|html|css|scss|sh|lock|log|csv|apk|ipa|aar|jar)(?![0-9A-Za-z_])/i
  HEX_ID = /(?<![0-9A-Za-z])(?=[0-9a-f]*[0-9])(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}(?![0-9A-Za-z])/i
  URL = %r{https?://\S+}i
  ALLOWED_URL = %r{\Ahttps?://github\.com/cschoi724/ai-agent-ops(?:[/?#]\S*)?\z}i
  LONG_LINE = 300
  # "<Name> Agent" names that are not in the registry (renamed or removed
  # Agents); generic Role words stay.
  AGENT_NAME = /(?<![A-Za-z0-9_])((?:[A-Z][A-Za-z0-9_-]*\s+){1,3})Agent(?![A-Za-z0-9_])/
  GENERIC_AGENT_WORDS = %w[Lead Direction Execution Verification Completion Operator Role Project AI Ops Agent Owner Next The A An].freeze
  LONG_SECTION_LINES = 40

  class Error < StandardError; end

  module_function

  def core_dir
    File.expand_path("..", __dir__)
  end

  def core_version
    File.read(File.join(core_dir, "VERSION")).strip
  rescue SystemCallError
    "unknown"
  end

  def install_method
    path = core_dir
    return "homebrew" if path.include?("/Cellar/") || path.include?("/opt/homebrew/") || path.include?("/linuxbrew/")
    return "git" if File.directory?(File.join(path, ".git"))

    "copy"
  end

  def os_label
    "#{RbConfig::CONFIG['host_os']} / ruby #{RUBY_VERSION}"
  end

  def find_root(start)
    dir = start
    loop do
      return dir if File.directory?(File.join(dir, ".ai_project"))

      parent = File.dirname(dir)
      raise Error, ".ai_project not found from #{start}; pass --target" if parent == dir

      dir = parent
    end
  end

  def path_for(root, id)
    raise Error, "feedback ID looks like FB-YYYYMMDD-NNN: #{id}" unless id.match?(/\AFB-\d{8}-\d{3,}\z/)

    File.join(root, DIR, "#{id}.md")
  end

  # Creates the record file without overwriting a record another agent wrote
  # at the same moment.
  def create(root, fields, today = Date.today)
    dir = File.join(root, DIR)
    FileUtils.mkdir_p(dir)
    stamp = today.strftime("%Y%m%d")
    number = Dir.glob(File.join(dir, "FB-#{stamp}-*.md")).map { |path| path[/-(\d+)\.md\z/, 1].to_i }.max.to_i
    loop do
      number += 1
      id = format("FB-%s-%03d", stamp, number)
      path = File.join(dir, "#{id}.md")
      begin
        File.open(path, File::WRONLY | File::CREAT | File::EXCL) { |io| io.write(render_record(id, fields, today)) }
        return [id, path]
      rescue Errno::EEXIST
        next
      end
    end
  end

  def render_record(id, fields, today)
    lines = [
      "---",
      "schema: #{SCHEMA}",
      "id: #{id}",
      "title: #{yaml_line(fields['title'])}",
      "kind: #{fields['kind']}",
      "reported_by: #{yaml_line(fields['by'])}",
      "created_at: #{today.iso8601}",
      "aiops_version: #{core_version}",
      "install: #{install_method}",
      "os: #{yaml_line(os_label)}",
      "issue_url:",
      "sent_at:",
      "---",
      "",
      "# #{fields['title']}",
      ""
    ]
    SECTIONS.each do |key, heading|
      value = fields[key].to_s.strip
      lines << "## #{heading}" << "" << (value.empty? ? PLACEHOLDER : value) << ""
    end
    lines.join("\n")
  end

  def yaml_line(value)
    text = value.to_s.gsub(/\s+/, " ").strip
    return "" if text.empty?
    return text if text.match?(%r{\A[\p{L}\p{N}][\p{L}\p{N} ._()/+-]*\z})

    JSON.generate(text)
  end

  def read_record(path)
    raise Error, "feedback not found: #{path}" unless File.file?(path)

    data, body = begin
      FrontMatter.read(path, File.basename(path))
    rescue FrontMatter::Error => e
      raise Error, e.message
    end
    raise Error, "#{File.basename(path)} is not an aiops feedback record" unless data["schema"] == SCHEMA

    [data, body]
  end

  def section(body, heading)
    value = body[/^##\s+#{Regexp.escape(heading)}\s*\n(.*?)(?=^##\s|\z)/m, 1].to_s.strip
    value == PLACEHOLDER ? "" : value
  end

  def private_words_path(root)
    File.join(root, DIR, PRIVATE_WORDS)
  end

  def ensure_private_words_file(root)
    path = private_words_path(root)
    File.write(path, PRIVATE_WORDS_HEADER) unless File.exist?(path)
    path
  end

  def listed_private_words(root)
    path = private_words_path(root)
    return [] unless File.file?(path)

    File.readlines(path, encoding: "UTF-8").map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
  end

  # aiops' own file names may be mentioned; product files may not.
  def aiops_file_names
    @aiops_file_names ||= Dir.glob(File.join(core_dir, "**", "*"), File::FNM_DOTMATCH)
                             .select { |path| File.file?(path) }
                             .map { |path| File.basename(path).downcase }
                             .uniq
  end

  # Things that tell about the project rather than about aiops. Masking cannot
  # catch them, so send stops and the agent rewrites them in general terms.
  def findings(root, data, body)
    blocked = listed_private_words(root)
    texts = [["제목", data["title"].to_s]] + SECTIONS.map { |_key, heading| [heading, section(body, heading)] }
    found = []
    texts.each do |heading, text|
      found << [heading, "#{text.lines.length}줄: 로그나 출력 원문은 붙이지 말고 aiops 메시지만 요약한다"] if text.lines.length > LONG_SECTION_LINES
      found << [heading, "코드 블록: 제품 코드와 로그 원문은 넣지 않는다"] if text.match?(/^\s*(```|~~~)/)
      text.each_line do |line|
        line = line.chomp
        found << [heading, "#{LONG_LINE}자가 넘는 줄: 로그 원문 대신 요약한다"] if line.length > LONG_LINE
        line.scan(URL).each do |url|
          found << [heading, "주소 #{url}: ai-agent-ops 레포 밖 주소는 넣지 않는다"] unless url.sub(/[).,]+\z/, "").match?(ALLOWED_URL)
        end
        line.scan(HEX_ID).each { |hex| found << [heading, "커밋 번호 같은 값 #{hex}: 지운다"] }
        line.scan(PRODUCT_FILE).each do |name|
          found << [heading, "파일 이름 #{name}: 제품 파일 이름 대신 '설정 파일', '소스 파일'처럼 쓴다"] unless aiops_file_names.include?(name.downcase)
        end
        History::SECRET_PATTERNS.each do |kind, pattern|
          found << [heading, "#{kind}: 비밀값은 지운다"] if line.match?(pattern)
        end
        blocked.each do |word|
          found << [heading, "숨길 말 '#{word}' (#{PRIVATE_WORDS})"] if line.downcase.include?(word.downcase)
        end
      end
    end
    found.uniq
  end

  # Words that name the project, its teams, and its Agents; the issue is
  # public, so they are masked along with paths, emails, and credentials.
  def private_words(root, extra)
    words = []
    registry = File.join(root, ".ai_project/agent_registry.md")
    if File.file?(registry)
      data = FrontMatter.data(File.read(registry)) || {}
      words << [data["project"], "<project>"]
      Array(data["agents"]).each do |agent|
        next unless agent.is_a?(Hash)

        words << [agent["agent"], "<agent>"]
        words << [agent["team"], "<team>"]
      end
    end
    words << [File.basename(root), "<project>"]
    words << [ENV["USER"], "<user>"]
    extra.each { |word| words << [word, "<hidden>"] }
    words.map { |word, label| [word.to_s.strip, label] }
         .reject { |word, _label| word.length < 3 }
         .uniq(&:first)
         .sort_by { |word, _label| -word.length }
  end

  def mask(text, root, words)
    masked = text.dup
    roots = [root, File.realpath(root)].uniq.sort_by { |path| -path.length }
    roots.each { |path| masked = masked.gsub(path, "<project>") }
    home = ENV["HOME"].to_s
    masked = masked.gsub(home, "~") if home.length > 1
    masked = masked.gsub(%r{/(Users|home)/[^/\s]+}, '/\1/<user>')
    masked = masked.gsub(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/, "<email>")
    History::SECRET_PATTERNS.each_value { |pattern| masked = masked.gsub(pattern, "<secret>") }
    words.each do |word, label|
      masked = masked.gsub(/(?<![A-Za-z0-9_])#{Regexp.escape(word)}(?![A-Za-z0-9_])/i, label)
    end
    masked.gsub(AGENT_NAME) do
      name_words = Regexp.last_match(1).split
      name_words.all? { |word| GENERIC_AGENT_WORDS.include?(word) } ? Regexp.last_match(0) : "<agent>"
    end
  end

  def issue(root, data, body, extra_words)
    words = private_words(root, extra_words)
    sections = SECTIONS.map { |_key, heading| [heading, section(body, heading)] }
    raise Error, "#{data['id']}: write 현상 before sending" if sections.first[1].empty?

    kind = data["kind"].to_s
    text = []
    text << MARKER
    text << "- aiops: #{data['aiops_version']} (#{data['install']})"
    text << "- OS: #{data['os']}"
    text << "- 유형: #{kind} (#{KINDS.fetch(kind, kind)})"
    text << "- 기록: #{data['id']} (#{data['created_at']})"
    text << ""
    sections.each do |heading, value|
      next if value.empty?

      text << "## #{heading}" << "" << value << ""
    end
    text << "---"
    text << "Sent with `aiops feedback send`. Project names, Agent names, paths, emails, and credentials were masked before sending."
    title = "#{TITLE_PREFIX} #{mask(data['title'].to_s, root, words)}"
    [title, mask(text.join("\n"), root, words)]
  end

  def mark_sent(path, url, today = Date.today)
    text = File.read(path)
    head = text[/\A---[ \t]*\r?\n.*?^---[ \t]*$/m]
    raise Error, "front matter missing: #{path}" unless head

    updated = head.sub(/^issue_url:.*$/, "issue_url: #{url}").sub(/^sent_at:.*$/, "sent_at: #{today.iso8601}")
    File.write(path, updated + text[head.length..-1])
  end

  def gh_env(gh_user)
    return {} unless gh_user

    token, status = Open3.capture2("gh", "auth", "token", "--user", gh_user)
    raise Error, "gh has no login for #{gh_user}" unless status.success? && !token.strip.empty?

    { "GH_TOKEN" => token.strip }
  end

  # User-level settings shared by every project on this machine (not inside a
  # project, so a project agent and a re-seed never change them).
  def config_path
    base = ENV["XDG_CONFIG_HOME"].to_s.empty? ? File.join(Dir.home, ".config") : ENV["XDG_CONFIG_HOME"]
    File.join(base, "aiops", "config.json")
  end

  def read_config
    path = config_path
    return {} unless File.file?(path)

    data = JSON.parse(File.read(path))
    data.is_a?(Hash) ? data : {}
  rescue JSON::ParserError
    raise Error, "#{path} is not valid JSON"
  end

  def write_config(data)
    path = config_path
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.pretty_generate(data) + "\n")
    path
  end

  # GitHub accounts gh is logged in to on github.com. Empty when gh cannot say.
  def gh_accounts
    out, err, _status = Open3.capture3("gh", "auth", "status", "--hostname", "github.com")
    (out + err).scan(/Logged in to github\.com (?:account|as) ([A-Za-z0-9-]+)/).flatten.uniq
  rescue SystemCallError
    []
  end

  # Which account sends the issue: --gh-user, then AIOPS_FEEDBACK_GH_USER, then
  # the user config. With none set, a single gh login is used; several logins
  # stop the send so an issue never goes out under an unintended account.
  # Returns [login or nil, source, accounts].
  def resolve_gh_user(flag)
    return [flag, "--gh-user", nil] unless flag.to_s.empty?

    env = ENV["AIOPS_FEEDBACK_GH_USER"].to_s
    return [env, "AIOPS_FEEDBACK_GH_USER", nil] unless env.empty?

    saved = read_config["feedback_gh_user"].to_s
    return [saved, config_path, nil] unless saved.empty?

    accounts = gh_available? ? gh_accounts : []
    return [accounts.first, "gh 로그인 계정", accounts] if accounts.length == 1

    [nil, nil, accounts]
  end

  def gh_available?
    ENV["PATH"].to_s.split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, "gh")) }
  end

  def issue_link(repo, title, body)
    body = "#{body[0, URL_BODY_LIMIT]}\n\n(잘림: 전체 내용은 기록 파일에 있습니다)" if body.length > URL_BODY_LIMIT
    "https://github.com/#{repo}/issues/new?#{URI.encode_www_form('title' => title, 'body' => body, 'labels' => 'aiops-feedback')}"
  end

  class CLI
    def initialize(argv)
      @argv = argv.dup
      @action = @argv.shift
      @fields = { "kind" => "bug" }
      @hide = []
    end

    def run
      case @action
      when "new" then run_new
      when "send" then run_send
      when "config" then run_config
      else
        raise Error, "usage: aiops feedback new|send|config (see aiops help feedback)"
      end
      0
    rescue Error, OptionParser::ParseError => e
      warn "error: #{e.message}"
      1
    end

    private

    def target
      @target ||= OpsFeedback.find_root(Dir.pwd)
    end

    def run_new
      OptionParser.new do |opts|
        opts.banner = "usage: aiops feedback new --title TEXT [--kind bug|confusing|request|other] [--by AGENT] [--happened TEXT] [--steps TEXT] [--expected TEXT] [--cause TEXT] [--workaround TEXT] [--target DIR]"
        opts.on("--target DIR") { |value| @target = File.expand_path(value) }
        opts.on("--title TEXT") { |value| @fields["title"] = value }
        opts.on("--kind KIND") { |value| @fields["kind"] = value }
        opts.on("--by AGENT") { |value| @fields["by"] = value }
        SECTIONS.each { |key, _heading| opts.on("--#{key} TEXT") { |value| @fields[key] = value } }
      end.parse!(@argv)
      raise Error, "--title is required" if @fields["title"].to_s.strip.empty?
      raise Error, "--kind must be one of #{KINDS.keys.join(', ')}" unless KINDS.key?(@fields["kind"])

      id, path = OpsFeedback.create(target, @fields)
      OpsFeedback.ensure_private_words_file(target)
      puts "created: #{path.sub("#{target}/", '')}"
      puts "다음: #{PLACEHOLDER} 로 남은 칸을 기록 파일에서 채운 뒤 Owner에게 보낼지 물어본다."
      puts "  보낼 내용 미리 보기: aiops feedback send #{id}"
      puts "  Owner가 보내라고 하면: aiops feedback send #{id} --yes"
    end

    def run_config
      gh_user = nil
      clear = false
      OptionParser.new do |opts|
        opts.banner = "usage: aiops feedback config [--gh-user LOGIN | --clear]"
        opts.on("--gh-user LOGIN") { |value| gh_user = value }
        opts.on("--clear") { clear = true }
      end.parse!(@argv)
      raise Error, "usage: aiops feedback config [--gh-user LOGIN | --clear]" unless @argv.empty?
      raise Error, "--gh-user and --clear cannot be used together" if gh_user && clear
      raise Error, "--gh-user needs a GitHub login" if gh_user && gh_user !~ /\A[A-Za-z0-9-]+\z/

      if gh_user || clear
        data = OpsFeedback.read_config
        clear ? data.delete("feedback_gh_user") : data["feedback_gh_user"] = gh_user
        path = OpsFeedback.write_config(data)
        puts clear ? "cleared: feedback_gh_user (#{path})" : "saved: feedback_gh_user = #{gh_user} (#{path})"
        return
      end

      saved = OpsFeedback.read_config["feedback_gh_user"].to_s
      puts "config: #{OpsFeedback.config_path}"
      puts "feedback_gh_user: #{saved.empty? ? '(없음)' : saved}"
      env = ENV["AIOPS_FEEDBACK_GH_USER"].to_s
      puts "AIOPS_FEEDBACK_GH_USER: #{env} (설정 파일보다 먼저 씀)" unless env.empty?
    end

    def run_send
      yes = false
      gh_user = nil
      repo = ENV["AIOPS_FEEDBACK_REPO"].to_s.empty? ? DEFAULT_REPO : ENV["AIOPS_FEEDBACK_REPO"]
      OptionParser.new do |opts|
        opts.banner = "usage: aiops feedback send FB-ID [--yes] [--hide WORD]... [--gh-user LOGIN] [--target DIR]"
        opts.on("--target DIR") { |value| @target = File.expand_path(value) }
        opts.on("--yes") { yes = true }
        opts.on("--hide WORD") { |value| @hide << value }
        opts.on("--gh-user LOGIN") { |value| gh_user = value }
      end.parse!(@argv)
      id = @argv.shift
      raise Error, "usage: aiops feedback send FB-ID [--yes]" if id.to_s.empty? || !@argv.empty?

      path = OpsFeedback.path_for(target, id)
      data, body = OpsFeedback.read_record(path)
      sent = data["issue_url"].to_s.strip
      raise Error, "#{id} was already sent: #{sent}" unless sent.empty?

      found = OpsFeedback.findings(target, data, body)
      unless found.empty?
        warn "#{id} 에 프로젝트 내용으로 보이는 부분이 있어 보내지 않습니다 (이슈는 공개됩니다):"
        found.each { |heading, reason| warn "  - #{heading}: #{reason}" }
        warn "#{path.sub("#{target}/", '')} 를 aiops 동작만 남기고 일반적인 말로 고쳐 쓴 뒤 다시 실행합니다."
        raise Error, "feedback check failed"
      end
      title, issue_body = OpsFeedback.issue(target, data, body, @hide)
      account, source, accounts = OpsFeedback.resolve_gh_user(gh_user)
      unless yes
        puts "보낼 곳: https://github.com/#{repo}/issues (공개)"
        puts account_line(account, source, accounts)
        puts "제목: #{title}"
        puts "----- 본문 (가린 뒤) -----"
        puts issue_body
        puts "-------------------------"
        puts "더 가릴 말이 있으면 --hide WORD 를 붙인다. Owner가 보내라고 하면: aiops feedback send #{id} --yes"
        return
      end

      if account.nil? && accounts.length > 1
        warn account_line(account, source, accounts)
        raise Error, "feedback not sent: choose the GitHub account"
      end
      puts "보낼 계정: #{account} (#{source})" if account
      send_issue(path, id, repo, title, issue_body, source == "gh 로그인 계정" ? nil : account)
    end

    def account_line(account, source, accounts)
      return "보낼 계정: #{account} (#{source})" if account
      return "보낼 계정: gh 기본 계정 (gh 로그인을 확인하지 못함)" if accounts.empty?

      ["보낼 계정: 정해지지 않음. gh에 로그인된 계정이 여럿입니다: #{accounts.join(', ')}",
       "  Owner에게 어느 계정으로 보낼지 물어본 뒤 --gh-user LOGIN 을 붙이거나,",
       "  Owner가 aiops feedback config --gh-user LOGIN 으로 한 번 정해 둡니다."].join("\n")
    end

    def send_issue(path, id, repo, title, body, gh_user)
      if OpsFeedback.gh_available?
        Tempfile.create(["aiops-feedback", ".md"]) do |file|
          file.write(body)
          file.flush
          out, err, status = Open3.capture3(OpsFeedback.gh_env(gh_user), "gh", "issue", "create", "--repo", repo, "--title", title, "--body-file", file.path)
          url = out.lines.map(&:strip).reverse.find { |line| line.start_with?("https://") }
          if status.success? && url
            OpsFeedback.mark_sent(path, url)
            puts "sent: #{id} -> #{url}"
            return
          end
          warn "gh issue create failed: #{(err.strip.empty? ? out : err).strip.lines.last.to_s.strip}"
        end
      end
      puts "gh로 보내지 못했습니다. 아래 링크를 Owner가 브라우저에서 열어 확인하고 제출합니다:"
      puts OpsFeedback.issue_link(repo, title, body)
      puts "제출한 뒤 이슈 주소를 #{path.sub("#{target}/", '')} 의 issue_url 에 적는다."
    end
  end
end

exit OpsFeedback::CLI.new(ARGV).run if $PROGRAM_NAME == __FILE__

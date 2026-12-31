#!/usr/bin/env ruby
# frozen_string_literal: true

require "date"
require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "pathname"
require "tempfile"
require "tmpdir"
require "yaml"
require_relative "front_matter"
require_relative "operating_model"
require_relative "agent_identity"
require_relative "guard"
require_relative "task_risk_profile"

class LifecycleError < StandardError; end

class TaskLifecycle
  HAPPY_PATH = {
    "proposed" => "scoped",
    "scoped" => "approved",
    "approved" => "in_progress",
    "in_progress" => "verification_ready",
    "verification_ready" => "verification_in_progress",
    "verification_in_progress" => "verification_passed",
    "verification_passed" => "completion_review",
    "completion_review" => "done",
    "rework_requested" => "scoped",
    # Resuming a blocked Task: its Execution Agent picks the work up again.
    "blocked" => "in_progress"
  }.freeze

  ACCEPT_FROM = %w[approved blocked verification_ready verification_passed].freeze
  # Statuses a Task reaches only after approval; a blocked Task resumes only
  # when it was blocked from one of them.
  STARTED_STATUSES = %w[approved in_progress verification_ready verification_in_progress verification_passed completion_review].freeze
  ROLE_CAPABILITY = {
    "Direction Role" => /direction|priority|approval|scope/,
    "Lead Role" => /planning|scope|dependency|coordination|lead/,
    "Execution Role" => /implementation|development|refactor|documentation|design|research|test/,
    "Verification Role" => /qa|review|test|verification|validation|check/,
    "Completion Role" => /completion|merge|approval|parent_task|child_completion/,
    "Release Role" => /release|deploy|distribution/,
    "Ops Governance Role" => /ops|governance|migration|audit/
  }.freeze

  def initialize(command, argv)
    @command = command
    @options = {
      target: Dir.pwd,
      check: false,
      json: false,
      evidence: [],
      risks: [],
      blockers: []
    }
    parse_options!(argv)
    @target = File.expand_path(@options[:target])
    @task_id = @options[:task_id]
    @checks = []
    @notes = []
  end

  def run
    with_task_lock do
      validate_option_text
      load_context
      resolve_transition
      validate_readiness
      build_outputs
      apply_bundle unless @options[:check]
      render
    end
  rescue LifecycleError => e
    warn "error: #{e.message}"
    exit 1
  rescue JSON::ParserError, Psych::SyntaxError => e
    warn "error: invalid lifecycle input: #{e.message.lines.first.to_s.strip}"
    exit 1
  rescue SystemCallError => e
    warn "error: task lifecycle I/O failed: #{e.message}"
    exit 1
  end

  private

  def parse_options!(argv)
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: aiops task #{@command} TASK_ID [options]"
      opts.on("--target DIR") { |value| @options[:target] = value }
      opts.on("--by AGENT") { |value| @options[:actor] = value }
      opts.on("--role ROLE") { |value| @options[:role] = value }
      opts.on("--next-agent AGENT") { |value| @options[:next_agent] = value }
      opts.on("--dispatched-by AGENT") { |value| @options[:dispatched_by] = value }
      opts.on("--owner-approved") { @options[:owner_approved] = true }
      opts.on("--summary TEXT") { |value| @options[:summary] = value }
      opts.on("--next-action TEXT") { |value| @options[:next_action] = value }
      opts.on("--evidence PATH") { |value| @options[:evidence] << value }
      opts.on("--validation-skip-reason TEXT") { |value| @options[:validation_skip_reason] = value }
      opts.on("--risk TEXT") { |value| @options[:risks] << value }
      opts.on("--blocker TEXT") { |value| @options[:blockers] << value }
      opts.on("--check") { @options[:check] = true }
      opts.on("--json") { @options[:json] = true }
      opts.on("-h", "--help") do
        puts opts
        exit 0
      end
    end
    remaining = parser.parse(argv)
    raise LifecycleError, "task #{@command} requires exactly one TASK_ID" unless remaining.length == 1
    @options[:task_id] = remaining.first
    unless @options[:task_id].match?(/\AT-\d{8}-\d{3,}\z/)
      raise LifecycleError, "invalid Task ID: #{@options[:task_id]}"
    end
  rescue OptionParser::ParseError => e
    raise LifecycleError, e.message
  end

  def with_task_lock
    lock_root = git_common_dir || File.join(Dir.tmpdir, "aiops-task-locks", Digest::SHA256.hexdigest(@target)[0, 16])
    FileUtils.mkdir_p(File.join(lock_root, "aiops-locks"))
    lock_path = File.join(lock_root, "aiops-locks", "#{@task_id}.lock")
    File.open(lock_path, File::RDWR | File::CREAT, 0o600) do |file|
      unless file.flock(File::LOCK_EX | File::LOCK_NB)
        raise LifecycleError, "Task #{@task_id} is being transitioned in another worktree or process"
      end
      sleep ENV.fetch("AIOPS_TEST_LIFECYCLE_HOLD_SECONDS", "0").to_f
      yield
    ensure
      file&.flock(File::LOCK_UN)
    end
  end

  def git_common_dir
    output, _error, status = Open3.capture3("git", "-C", @target, "rev-parse", "--git-common-dir")
    return nil unless status.success?

    path = output.strip
    File.expand_path(path, @target)
  end

  def load_context
    task_candidates = Dir.glob(File.join(@target, ".ai_project", "tasks", "**", "#{@task_id}*.md")).sort
    raise LifecycleError, "task not found: #{@task_id}" if task_candidates.empty?
    raise LifecycleError, "multiple Task files found for #{@task_id}" if task_candidates.length > 1

    @task_path = task_candidates.first
    @task_original = File.binread(@task_path)
    @task, @task_body = read_front_matter(@task_path)
    raise LifecycleError, "Task ID mismatch in #{@task_path}" unless @task["id"] == @task_id

    registry_path = File.join(@target, ".ai_project", "agent_registry.md")
    raise LifecycleError, ".ai_project/agent_registry.md is required for task #{@command}" unless File.file?(registry_path)
    registry, = read_front_matter(registry_path)
    @agents = Array(registry["agents"]).select { |entry| entry.is_a?(Hash) }
    @agent_identity = AgentIdentity::Registry.new(@agents)
    unless @agent_identity.unnamed_agents.empty?
      raise LifecycleError, "agent registry contains an Agent without a name"
    end
    duplicates = @agent_identity.duplicate_names
    unless duplicates.empty?
      raise LifecycleError, "agent registry has duplicate Agent name: #{duplicates.join(', ')}"
    end
    duplicate_ids = @agent_identity.duplicate_ids
    unless duplicate_ids.empty?
      raise LifecycleError, "agent registry has duplicate Agent ID: #{duplicate_ids.join(', ')}"
    end
    invalid_ids = @agent_identity.invalid_ids
    unless invalid_ids.empty?
      raise LifecycleError, "agent registry has invalid Agent ID: #{invalid_ids.join(', ')}"
    end
    unless @agent_identity.invalid_alias_entries.empty?
      raise LifecycleError, "agent registry aliases must be arrays"
    end
    unless @agent_identity.invalid_alias_values.empty?
      raise LifecycleError, "agent registry aliases must be unique non-empty strings without control characters"
    end
    collisions = @agent_identity.identity_collisions.keys.sort
    unless collisions.empty?
      raise LifecycleError, "agent registry identity token is not unique: #{collisions.join(', ')}"
    end

    @catalog = OperatingModel.catalog(@target)
    @workflow = resolve_workflow(@task["workflow"])
    raise LifecycleError, "workflow not found: #{@task['workflow']}" if @workflow.empty?
    @risk_profile = TaskRiskProfiles.evaluate(task: @task, target: @target, catalog: @catalog)
    unless @risk_profile["ready"]
      raise LifecycleError, "risk profile is not ready: #{@risk_profile['blockers'].join('; ')}"
    end
  end

  def read_front_matter(path)
    FrontMatter.read(path, relative(path))
  rescue FrontMatter::Error => e
    raise LifecycleError, e.message
  end

  def resolve_workflow(workflow_id)
    OperatingModel.resolve_workflow(@catalog, workflow_id)
  end

  def resolve_transition
    @from = @task["status"].to_s
    @to = if @command == "advance" && @from == "in_progress" && @risk_profile["selected_profile"] == "light"
            "completion_review"
          elsif @command == "advance" && @from == "proposed" && OperatingModel.skip_scoped?(@target, @workflow, @risk_profile)
            "approved"
          else
            HAPPY_PATH[@from]
          end
    raise LifecycleError, "no automatic #{@command} transition from #{@from}" unless @to

    if @command == "accept" && !ACCEPT_FROM.include?(@from)
      raise LifecycleError, "task accept is only valid from #{ACCEPT_FROM.join(', ')}; use task advance for #{@from}"
    end
    if @command == "advance" && ACCEPT_FROM.include?(@from)
      raise LifecycleError, "task #{@task_id} is waiting for its assigned owner; use task accept"
    end
    if @from == "blocked" && !resumable_after_block?
      raise LifecycleError, "#{@task_id} was blocked before it was approved, so task accept cannot start it; move it to scoped as Lead Role (aiops task transition #{@task_id} --to scoped) and approve it again"
    end

    transitions = Array(@workflow["transitions"])
    @transition = transitions.find do |entry|
      profiles = Array(entry["profiles"])
      entry["from"] == @from && entry["to"] == @to && (profiles.empty? || profiles.include?(@risk_profile["selected_profile"]))
    end
    raise LifecycleError, "workflow does not allow automatic transition: #{@from} -> #{@to}" unless @transition

    allowed_roles = Array(@transition["allowed_roles"])
    @actor_role = (@options[:role] || @task["target_role"]).to_s
    # Blocking hands the Task to the Lead Role; resuming hands it back to the
    # Role that works in the resumed status.
    if @from == "blocked" && @options[:role].nil? && !allowed_roles.include?(@actor_role)
      @actor_role = @transition["next_role"].to_s
    end
    unless allowed_roles.include?(@actor_role) || allowed_roles.include?("any")
      raise LifecycleError, "#{@actor_role} cannot transition #{@from} -> #{@to}"
    end

    resolve_actor
    @next_role = @transition["next_role"]
    resolve_receiver
  end

  def resolve_actor
    assigned = @task["target_agent"].to_s
    assigned_id = @task["target_agent_id"].to_s
    requested = @options[:actor].to_s
    assigned_resolution = @agent_identity.resolve(assigned, assigned_id)
    case assigned_resolution.state
    when "unresolved"
      reference = assigned_id.empty? ? assigned : assigned_id
      raise LifecycleError, "actor is not registered: #{reference}" unless reference.empty?
    when "ambiguous"
      reference = assigned_id.empty? ? assigned : assigned_id
      raise LifecycleError, "agent reference is ambiguous: #{reference}"
    when "mismatch"
      raise LifecycleError, "Task target_agent_id #{assigned_id} does not match target_agent #{assigned}"
    end

    requested_agent = requested.empty? ? nil : find_agent(requested)
    raise LifecycleError, "actor is not registered: #{requested}" if !requested.empty? && requested_agent.nil?
    if assigned_resolution.agent && requested_agent && assigned_resolution.agent != requested_agent
      raise LifecycleError, "--by #{requested} conflicts with Task target_agent #{assigned}"
    end

    @actor = requested_agent || assigned_resolution.agent
    unless @actor
      candidates = eligible_agents(@actor_role)
      # A resumed Task has no target_agent; the Lead's execution_agent names it.
      named = @from == "blocked" ? @task[RECEIVER_HINT_FIELDS[@actor_role].to_s].to_s.strip : ""
      candidates = [find_agent(named)].compact unless named.empty?
      if candidates.length != 1
        names = candidates.map { |agent| agent_name(agent) }.join(", ")
        raise LifecycleError, "cannot choose #{@actor_role} actor#{names.empty? ? '' : ": #{names}"}; set Task target_agent or use --by"
      end
      @actor = candidates.first
    end
    @actor_name = agent_name(@actor)
    @actor_id = agent_id(@actor)
    raise LifecycleError, "actor is not enabled: #{@actor_name}" unless @actor["status"] == "enabled"
    unless Array(@actor["roles"]).include?(@actor_role)
      raise LifecycleError, "#{@actor_name} is not assigned #{@actor_role}"
    end
    ensure_capability(@actor, @actor_role, "sender")
  end

  def resolve_receiver
    if @next_role.nil?
      raise LifecycleError, "terminal transition does not accept --next-agent" if @options[:next_agent]
      @next_agent_name = nil
      return
    end

    if @next_role == @actor_role
      requested_next = @options[:next_agent] ? find_agent(@options[:next_agent]) : nil
      if @options[:next_agent] && requested_next != @actor
        raise LifecycleError, "task accept keeps ownership with #{@actor_name}; --next-agent cannot change it"
      end
      @next_agent = @actor
      @next_agent_name = @actor_name
      @next_agent_id = @actor_id
      return
    end

    if @options[:next_agent]
      @next_agent = find_agent(@options[:next_agent])
      raise LifecycleError, "next Agent is not registered: #{@options[:next_agent]}" unless @next_agent
      @next_agent_name = agent_name(@next_agent)
    elsif (hint = receiver_hint)
      field, name = hint
      @next_agent = find_agent(name)
      raise LifecycleError, "Task #{field} names an Agent that is not registered: #{name}" unless @next_agent
      @next_agent_name = agent_name(@next_agent)
    else
      candidates = eligible_agents(@next_role)
      candidates = candidates.reject { |agent| agent_name(agent) == @actor_name } if separation_required?
      @next_agent = choose_receiver(candidates)
      unless @next_agent
        names = tied_receivers(candidates).map { |agent| agent_name(agent) }.join(", ")
        field = RECEIVER_HINT_FIELDS[@next_role]
        hint = field ? "the Lead Agent sets #{field} on the Task by Role, or " : ""
        raise LifecycleError, "cannot choose next #{@next_role} Agent#{names.empty? ? '' : ": #{names}"}; #{hint}use --next-agent AGENT"
      end
      @next_agent_name = agent_name(@next_agent)
    end
    @next_agent_id = agent_id(@next_agent)

    raise LifecycleError, "next Agent is not enabled: #{@next_agent_name}" unless @next_agent["status"] == "enabled"
    unless Array(@next_agent["roles"]).include?(@next_role)
      raise LifecycleError, "#{@next_agent_name} is not assigned #{@next_role}"
    end
    if @actor == @next_agent && separation_required?
      raise LifecycleError, "#{@actor_role} and #{@next_role} must use different Agents"
    end
    ensure_capability(@next_agent, @next_role, "receiver")
  end

  # A Lead can name the next Execution or Verification Agent on the Task
  # (execution_agent / verification_agent) when a team has several Agents
  # with that Role. --next-agent still wins.
  RECEIVER_HINT_FIELDS = {
    "Execution Role" => "execution_agent",
    "Verification Role" => "verification_agent"
  }.freeze

  def receiver_hint
    field = RECEIVER_HINT_FIELDS[@next_role]
    return nil unless field

    name = @task[field].to_s.strip
    name.empty? ? nil : [field, name]
  end

  def eligible_agents(role)
    @agents.select { |agent| agent["status"] == "enabled" && Array(agent["roles"]).include?(role) }
  end

  def choose_receiver(candidates)
    return candidates.first if candidates.length == 1
    return nil if candidates.empty?

    scored = candidates.map { |agent| [receiver_score(agent), agent] }
    maximum = scored.map(&:first).max
    best = scored.select { |score, _agent| score == maximum }.map(&:last)
    maximum.positive? && best.length == 1 ? best.first : nil
  end

  # The Agents sharing the best positive score; every candidate when none
  # scores, so the message names who the Lead Agent chooses from.
  def tied_receivers(candidates)
    scored = candidates.map { |agent| [receiver_score(agent), agent] }
    maximum = scored.map(&:first).max.to_i
    return candidates unless maximum.positive?

    scored.select { |score, _agent| score == maximum }.map(&:last)
  end

  def receiver_score(agent)
    score = 0
    task_team = @task["team"].to_s.downcase
    score += 30 if !task_team.empty? && agent["team"].to_s.downcase == task_team
    signals = [@task["title"], @task["team"], *@task.fetch("allowed_paths", []), *@task.fetch("required_capabilities", [])].join(" ").downcase
    agent_signals = [agent_name(agent), agent["team"], *Array(agent["capabilities"])].join(" ").downcase
    %w[ios android backend design product web data security].each do |token|
      score += 20 if signals.include?(token) && agent_signals.include?(token)
    end
    # Each required capability the Agent declares breaks ties between Agents
    # of the same team and Role.
    required = Array(@task["required_capabilities"]).map { |value| value.to_s.strip.downcase }.reject(&:empty?)
    declared = Array(agent["capabilities"]).map { |value| value.to_s.strip.downcase }
    score += 10 * (required & declared).length
    score
  end

  def ensure_capability(agent, role, side)
    capabilities = Array(agent["capabilities"]).map(&:to_s).reject(&:empty?)
    raise LifecycleError, "#{side} Agent #{agent_name(agent)} has no declared capabilities" if capabilities.empty?
    pattern = ROLE_CAPABILITY[role]
    return unless pattern && capabilities.none? { |capability| capability.match?(pattern) }
    raise LifecycleError, "#{side} Agent #{agent_name(agent)} lacks a capability for #{role}"
  end

  def separation_required?
    [@actor_role, @next_role].sort == ["Execution Role", "Verification Role"].sort
  end

  def validate_readiness
    check("task", true, "Task metadata loaded")
    check("risk_profile", true, "#{@risk_profile['selected_profile']} profile selected from #{@risk_profile['selection_source']}")
    validate_core_integrity
    validate_dispatch
    validate_owner_approval
    validate_dependencies
    validate_parallel
    validate_sources
    validate_changed_paths
    validate_lock
    validate_canonical
    collect_evidence
    validate_required_result
    run_project_checks
    check("sender", true, "#{@actor_name} / #{@actor_role} is ready")
    next_label = @next_role ? "#{@next_agent_name} / #{@next_role}" : "terminal"
    check("receiver", true, "#{next_label} is ready")
  end

  SEPARATED_ROLES = ["Execution Role", "Verification Role"].freeze

  # Operator Role is a permission added to an existing Agent. It lets that
  # Agent drive the workflow in one session by dispatching other Role Agents,
  # but it never performs Execution or Verification work itself.
  def validate_dispatch
    requested = @options[:dispatched_by].to_s
    if requested.empty?
      @dispatcher = nil
      return
    end
    @dispatcher = find_agent(requested)
    raise LifecycleError, "dispatcher is not registered: #{requested}" unless @dispatcher
    raise LifecycleError, "dispatcher is not enabled: #{agent_name(@dispatcher)}" unless @dispatcher["status"] == "enabled"
    unless Array(@dispatcher["roles"]).include?("Operator Role")
      raise LifecycleError, "#{agent_name(@dispatcher)} does not have Operator Role; only the Owner can grant it in the Agent Registry"
    end
    if SEPARATED_ROLES.include?(@actor_role) && @actor == @dispatcher
      raise LifecycleError, "Operator #{agent_name(@dispatcher)} cannot perform #{@actor_role} work; dispatch a separate #{@actor_role} Agent"
    end
    if @next_agent && SEPARATED_ROLES.include?(@next_role) && @next_agent == @dispatcher
      raise LifecycleError, "Operator #{agent_name(@dispatcher)} cannot receive #{@next_role} work; choose another Agent with --next-agent"
    end
    check("dispatch", true, "dispatched by #{agent_name(@dispatcher)} / Operator Role")
  end

  # Entering approved under an Operator-driven session requires the Owner's
  # explicit approval, recorded as approved_by: owner.
  DEFAULT_REWORK_LIMIT = 1

  # Task fields (approved_by, rework_limit, the CLI log) are editable by agents,
  # so Owner approval and the rework limit are read from transition receipts,
  # which agent tools cannot write (aiops guard).
  def task_receipts
    @task_receipts ||= Dir.glob(File.join(@target, ".ai_project", "reports", "#{@task_id}_*-transition-receipt.json")).sort.map do |path|
      data = JSON.parse(File.read(path))
      data.is_a?(Hash) && data["task_id"] == @task_id ? data : nil
    rescue JSON::ParserError, SystemCallError
      nil
    end.compact
  end

  # blocked_from is written by task transition --to blocked. Tasks blocked
  # before that field existed resume when a receipt shows they were approved
  # or started.
  def resumable_after_block?
    from = @task["blocked_from"].to_s.strip
    return STARTED_STATUSES.include?(from) unless from.empty?

    task_receipts.any? { |receipt| %w[approved in_progress].include?(receipt.dig("transition", "to")) }
  end

  def owner_approval_receipts
    task_receipts.select { |receipt| receipt["owner_approved"] == true && receipt.dig("transition", "to") == "approved" }
  end

  def rework_count
    logged = @task_body.scan(/->\s*rework_requested\s*\|/).length
    recorded = task_receipts.count { |receipt| receipt.dig("transition", "from") == "rework_requested" }
    [logged, recorded].max
  end

  def rework_limit
    limits = owner_approval_receipts.map { |receipt| receipt["rework_limit"] }.select { |value| value.is_a?(Integer) && value >= 0 }
    ([DEFAULT_REWORK_LIMIT] + limits).max
  end

  def operator_agents
    @agents.select { |agent| agent["status"] == "enabled" && Array(agent["roles"]).include?("Operator Role") }
  end

  def operator_in_team?(team)
    name = team.to_s.strip.downcase
    !name.empty? && operator_agents.any? { |agent| agent["team"].to_s.strip.downcase == name }
  end

  # Owner approval applies to the teams that have an Operator: Operator-driven
  # transitions, an Operator actor, Tasks of a team with an Operator, actors from
  # such a team, and every Task when the Task has no team or an Operator has no
  # team. Other teams keep their normal approval flow.
  def owner_approval_scope?
    return true if @dispatcher

    operators = operator_agents
    return false if operators.empty?
    return true if @actor && Array(@actor["roles"]).include?("Operator Role")
    return true if @task["team"].to_s.strip.empty?
    return true if operators.any? { |agent| agent["team"].to_s.strip.empty? }

    operator_in_team?(@task["team"]) || (@actor && operator_in_team?(@actor["team"]))
  end

  # Entering approved in an Operator team needs the Owner, whether or not
  # --dispatched-by is given. An earlier Owner
  # approval carries over to re-approval after rework while the rework count
  # stays within the limit (default 1). Past the limit the Owner must approve
  # again, which also raises the recorded limit.
  def validate_owner_approval
    if @to == "approved" && owner_approval_scope? && !@options[:owner_approved]
      if owner_approval_receipts.empty?
        raise LifecycleError, "Owner approval required before #{@task_id} becomes approved; show the command to the Owner (user) and let the Owner run it with --owner-approved"
      end
      if rework_count > rework_limit
        raise LifecycleError, "rework limit #{rework_limit} reached (#{rework_count} reworks); the Owner (user) must run the approval with --owner-approved to continue"
      end
    end
    if @options[:owner_approved] && @to != "approved"
      raise LifecycleError, "--owner-approved only applies to transitions into approved"
    end
    # Starting work re-checks the approval itself: the Task file is editable,
    # but transition receipts are not, so a status edited to approved by hand
    # (or set by an older command) cannot start without the Owner.
    if %w[approved blocked].include?(@from) && @to == "in_progress" && owner_approval_scope? && owner_approval_receipts.empty?
      steps = @from == "blocked" ? "move it to scoped as Lead Role (aiops task transition #{@task_id} --to scoped)" : "move it back (aiops task transition #{@task_id} --to blocked, then --to scoped as Lead Role)"
      raise LifecycleError, "#{@task_id} has no Owner approval record, so it cannot start; #{steps} and let the Owner (user) run aiops approve"
    end
    check("owner_approval", true, @options[:owner_approved] ? "Owner approved the Task" : "Owner approval not required for this transition")
  end

  def validate_core_integrity
    state = AiopsGuard.core_state(AiopsGuard::Project.new(@target))
    if state["state"] == "modified"
      raise LifecycleError, "AI Ops core (.ai/) was modified: #{state['detail']}"
    end
    check("core_integrity", true, ".ai core #{state['state']}")
  end

  def validate_dependencies
    # Dependencies gate starting work only (runtime/task_queue.md: a Task
    # runs when its depends_on are done). Scoping and approving a Task
    # while an earlier one is still open is allowed, so an ordered set of
    # Tasks can be scoped and approved together.
    if @to != "in_progress"
      return check("dependencies", true, "dependencies are checked when work starts")
    end
    Array(@task["depends_on"]).each do |dependency_id|
      path = Dir.glob(File.join(@target, ".ai_project", "tasks", "**", "#{dependency_id}*.md")).sort.first
      raise LifecycleError, "dependency Task missing: #{dependency_id}" unless path
      data, = read_front_matter(path)
      unless %w[done cancelled].include?(data["status"])
        raise LifecycleError, "dependency #{dependency_id} is not complete: #{data['status']}"
      end
    end
    check("dependencies", true, "all dependencies are complete")
  end

  def validate_sources
    sources = Array(@task["source_of_truth"]).map(&:to_s).reject(&:empty?)
    raise LifecycleError, "Task source_of_truth is missing" if sources.empty?
    missing = sources.select do |source|
      next false if source.match?(%r{\Ahttps?://})
      path_like = source.start_with?(".") ||
        source.match?(%r{\A[[:alnum:]_.-]+/[^ ]+\z}) ||
        source.match?(/\A[^[:space:]\/]+\.(?:md|markdown|json|ya?ml|toml|txt|csv|xml|html?|pdf)\z/i)
      path_like && !File.exist?(project_path(source, "source_of_truth"))
    end
    raise LifecycleError, "source_of_truth path missing: #{missing.join(', ')}" unless missing.empty?
    check("source_of_truth", true, "source references are available")
  end

  def validate_changed_paths
    changes = TaskRiskProfiles.git_change_set(@task, @target)
    return check("allowed_paths", true, "non-Git project; path check uses compatibility mode") unless changes["repository"]
    if changes["base"] && !changes["base_resolved"]
      raise LifecycleError, "recorded Git base cannot be resolved: #{changes['base']}; refresh Task base metadata"
    end

    commits = changes["base"] ? commits_since(changes["folder"], changes["base"]) : []
    changed = changes["base"] ? uncommitted_paths(changes["folder"]) : changes["paths"]
    allowed = Array(@task["allowed_paths"]).map { |path| path.to_s.sub(%r{/+\z}, "") }.reject(&:empty?)
    # Changes inside paths of other running Tasks in the same folder belong to them.
    neighbors = TaskWorktree.neighbor_paths(@target, @task)
    in_scope = lambda do |path, prefixes|
      prefixes.any? { |prefix| prefix == "." || path == prefix || path.start_with?("#{prefix}/") }
    end
    outside_scope = lambda do |paths|
      paths.reject { |path| tool_setup_path?(path) || in_scope.call(path, allowed) || in_scope.call(path, neighbors) }
    end
    outside = outside_scope.call(changed)
    raise LifecycleError, "changed paths outside Task allowed_paths: #{outside.join(', ')}" unless outside.empty?

    # Teams share one main, so commits after the base may belong to anyone. A
    # commit is checked as this Task's work when it changes the Task's product
    # paths or names only this Task; the others are only mentioned.
    product = allowed.reject { |path| tool_setup_path?(path) || tool_setup_path?("#{path}/") }
    still_changed = commits.empty? ? [] : git_paths(changes["folder"], "diff", "--name-only", "-z", changes["base"], "--")
    own, others = commits.partition do |commit|
      commit["task_ids"] == [@task_id] || commit["paths"].any? { |path| in_scope.call(path, product) }
    end
    problems = own.map do |commit|
      paths = outside_scope.call(commit["paths"] & still_changed).reject { |path| undone?(changes["folder"], own, path) }
      "#{paths.join(', ')} (commit #{commit['sha'][0, 10]} #{commit['subject']})" unless paths.empty?
    end.compact
    unless problems.empty?
      problem = "changed paths outside Task allowed_paths: #{problems.join('; ')}; revert those paths, or ask the Lead Role to add them to allowed_paths"
      # A blocked Task may resume to fix this; the next step still stops on it.
      raise LifecycleError, problem unless @from == "blocked"
      @notes << problem
    end
    ignored = others.reject { |commit| outside_scope.call(commit["paths"] & still_changed).empty? }
    unless ignored.empty?
      shown = ignored.first(3).map { |commit| "#{commit['sha'][0, 10]} #{commit['subject']}" }.join(", ")
      shown += " 외 #{ignored.length - 3}개" if ignored.length > 3
      @notes << "이 Task와 관련 없다고 본 커밋 #{ignored.length}개가 범위 밖 파일을 바꿈: #{shown}"
    end
    count = (changed + own.flat_map { |commit| commit["paths"] & still_changed }).uniq.length
    message = "#{count} changed path(s) are within Task scope or running neighbor Tasks"
    message += "; #{ignored.length} unrelated commit(s) outside scope not checked" unless ignored.empty?
    check("allowed_paths", true, message)
  end

  # True when this Task's commits (newest first) left the path as it was
  # before the first of them, for example after a revert.
  def undone?(folder, commits, path)
    touching = commits.select { |commit| commit["paths"].include?(path) }
    blob_at(folder, "#{touching.last['sha']}^", path) == blob_at(folder, touching.first["sha"], path)
  end

  def blob_at(folder, revision, path)
    output, _error, _status = Open3.capture3("git", "-C", folder, "rev-parse", "--verify", "--quiet", "#{revision}:#{path}")
    output.strip
  end

  def uncommitted_paths(folder)
    (git_paths(folder, "diff", "--name-only", "-z", "HEAD", "--") +
      git_paths(folder, "ls-files", "--others", "--exclude-standard", "-z")).uniq.sort
  end

  def git_paths(folder, *args)
    git_text(folder, *args).split("\0").reject(&:empty?)
  end

  def git_text(folder, *args)
    output, error, status = Open3.capture3("git", "-C", folder, *args)
    raise LifecycleError, "cannot inspect Git changes: #{error.strip}" unless status.success?

    output.force_encoding(Encoding::UTF_8).scrub
  end

  # Commits on HEAD after the base. -c lists a merge's paths only when the
  # merge itself changed them.
  def commits_since(folder, base)
    shas = git_text(folder, "rev-list", "#{base}..HEAD").split("\n")
    shas.map do |sha|
      message = git_text(folder, "show", "-s", "--format=%B", sha)
      {
        "sha" => sha,
        "subject" => message.lines.first.to_s.strip[0, 60],
        "task_ids" => message.scan(/\bT-\d{8}-\d{3,}(?!\d)/).uniq,
        "paths" => git_paths(folder, "diff-tree", "-r", "-c", "--root", "--no-commit-id", "--name-only", "-z", sha)
      }
    end
  end

  # AI Ops records and AI tool setup files (written by aiops seed / migrate)
  # are never part of a Task's product scope.
  TOOL_SETUP_DIRS = %w[.ai_project/ .claude/ .codex/ .agents/].freeze
  TOOL_SETUP_FILES = %w[AGENTS.md CLAUDE.md].freeze

  def tool_setup_path?(path)
    TOOL_SETUP_FILES.include?(path) || TOOL_SETUP_DIRS.any? { |dir| path.start_with?(dir) }
  end

  # Parallel Tasks share a team folder: a starting Task's allowed_paths must
  # not overlap with running Tasks of the same team or folder.
  def validate_parallel
    if %w[approved blocked].include?(@from) && @to == "in_progress"
      problem = TaskWorktree.start_problem(@target, @task)
      raise LifecycleError, problem if problem
    end
    check("parallel", true, "no allowed_paths overlap with running Tasks")
  end

  def validate_lock
    locked_by = @task["locked_by"].to_s
    lock_agent = locked_by.empty? ? nil : find_agent(locked_by)
    if !locked_by.empty? && lock_agent != @actor
      raise LifecycleError, "Task is locked by #{locked_by}; #{@actor_name} cannot transition it"
    end
    check("lock", true, locked_by.empty? ? "Task is unlocked" : "Task lock belongs to actor")
  end

  def validate_canonical
    ref = OperatingModel.value(@target, "canonical_status_ref").to_s.strip
    ref = "" if %w[null none unresolved pending pending_decision].include?(ref) || ref.start_with?("{{")
    return check("canonical", true, "canonical status ref is not configured") if ref.empty?

    sha, error, status = Open3.capture3("git", "-C", @target, "rev-parse", "#{ref}^{commit}")
    raise LifecycleError, "canonical status ref cannot be resolved: #{ref}#{error.empty? ? '' : "; run aiops sync-status"}" unless status.success?
    @status_ref = ref
    @status_ref_sha = sha.strip
    task_sha = @task["status_ref_sha"].to_s.strip
    stale_task_ref = !task_sha.empty? && !same_commit?(task_sha, @status_ref_sha)
    # A newer canonical commit that leaves this Task's file alone (another
    # team's records, a feedback note) does not make the local Task stale.
    # When the Task file did change there, its canonical status must still
    # match the local one. The transition then records the current SHA.
    if stale_task_ref && task_file_changed_since?(task_sha)
      validate_canonical_task_state
    end

    runtime = File.join(@target, ".ai_project", ".runtime", "status_ref")
    if File.file?(runtime)
      recorded = File.readlines(runtime).find { |line| line.start_with?("status_ref_sha:") }.to_s.split(":", 2).last.to_s.strip
      if !recorded.empty? && recorded != @status_ref_sha
        raise LifecycleError, "recorded canonical status is stale; run aiops sync-status"
      end
    end
    validate_canonical_task_state if task_sha.empty?
    check("canonical", true, "#{ref} @ #{@status_ref_sha[0, 12]} is current")
  end

  def same_commit?(recorded, current)
    return true if recorded == current
    sha, _error, status = Open3.capture3("git", "-C", @target, "rev-parse", "--verify", "--quiet", "#{recorded}^{commit}")
    status.success? && sha.strip == current
  end

  # True when the Task's file changed between the recorded canonical
  # commit and the current one, or when that cannot be told (an unknown
  # recorded commit), so the caller falls back to comparing statuses.
  def task_file_changed_since?(recorded)
    output, _error, status = Open3.capture3(
      "git", "-C", @target, "diff", "--name-only", "--no-renames", recorded, @status_ref_sha, "--", ".ai_project/tasks"
    )
    return true unless status.success?
    output.lines.map(&:strip).any? { |path| File.basename(path).start_with?(@task_id) && path.end_with?(".md") }
  end

  def validate_canonical_task_state
    output, _error, status = Open3.capture3(
      "git", "-C", @target, "ls-tree", "-r", "--name-only", @status_ref, "--", ".ai_project/tasks"
    )
    return unless status.success?
    paths = output.lines.map(&:strip).select { |path| File.basename(path).start_with?(@task_id) && path.end_with?(".md") }
    return if paths.empty?
    raise LifecycleError, "multiple canonical Task files found for #{@task_id}" if paths.length > 1

    text, _show_error, show_status = Open3.capture3("git", "-C", @target, "show", "#{@status_ref}:#{paths.first}")
    return unless show_status.success?
    canonical = parse_front_matter_text(text, "#{@status_ref}:#{paths.first}")
    canonical_status = canonical["status"].to_s
    if !canonical_status.empty? && canonical_status != @from
      raise LifecycleError, "local Task state #{@from} is stale against canonical state #{canonical_status}; reload Task state"
    end
  end

  def collect_evidence
    @evidence = @options[:evidence].dup
    if @risk_profile["selected_profile"] == "light" && @from == "in_progress" && @evidence.empty? && @options[:validation_skip_reason].to_s.empty?
      raise LifecycleError, "Light transition requires targeted validation evidence or --validation-skip-reason"
    end
    required_path = case @from
                    when "in_progress" then @task["report_to"]
                    when "verification_in_progress" then @task["qa_to"]
                    end
    if required_path && !required_path.to_s.empty? && @risk_profile["selected_profile"] != "light"
      if File.file?(File.join(@target, required_path.to_s))
        @evidence << required_path.to_s
      elsif @evidence.empty? && @options[:validation_skip_reason].to_s.empty?
        raise LifecycleError, "required transition evidence is missing: #{required_path}"
      end
    end
    @evidence << relative(@task_path) if @evidence.empty? && @options[:validation_skip_reason].to_s.empty?
    @evidence.uniq!
    @evidence.each do |path|
      next if path.match?(%r{\Ahttps?://})
      raise LifecycleError, "evidence path missing: #{path}" unless File.exist?(project_path(path, "evidence"))
    end
    check("evidence", true, @evidence.empty? ? "validation skip reason recorded" : "#{@evidence.length} evidence item(s) available")
  end

  def validate_required_result
    if @options[:blockers].any?
      raise LifecycleError, "readiness has blockers: #{@options[:blockers].join('; ')}"
    end
  end

  # Project checks (.ai_project/checks/run.sh) run once before a Task becomes
  # done, in the Task's folder. The operating model front matter decides what
  # a failure does: done_checks: warn (default; recorded as a risk), block
  # (the transition stops), or off. done_checks_timeout_minutes caps the run.
  DONE_CHECK_MODES = %w[warn block off].freeze
  DEFAULT_DONE_CHECK_TIMEOUT_MINUTES = 30
  CHECK_LOG_TAIL_LINES = 40

  # Returns [mode, minutes, problem]. An unknown mode runs as warn and the
  # problem is recorded as a risk, so a typo never stops every done.
  def done_check_settings
    value = OperatingModel.value(@target, "done_checks")
    # YAML 1.1 reads a bare `off` as false.
    mode = value == false ? "off" : (value.nil? ? "warn" : value.to_s.strip.downcase)
    problem = nil
    unless DONE_CHECK_MODES.include?(mode)
      problem = "operating model done_checks #{mode.inspect} is not one of #{DONE_CHECK_MODES.join(', ')}; ran as warn"
      mode = "warn"
    end

    minutes = OperatingModel.value(@target, "done_checks_timeout_minutes")
    minutes = Integer(minutes, exception: false) if minutes.is_a?(String)
    minutes = DEFAULT_DONE_CHECK_TIMEOUT_MINUTES unless minutes.is_a?(Numeric) && minutes.positive?
    [mode, minutes, problem]
  end

  def run_project_checks
    return unless @to == "done"

    mode, minutes, problem = done_check_settings
    @options[:risks] << problem if problem
    # Compared before anything else, so removing run.sh is reported too.
    note_check_changes(mode)
    script = File.join(@target, TaskWorktree::CHECKS_DIR, "run.sh")
    return check("project_checks", true, "#{TaskWorktree::CHECKS_DIR}/run.sh is not set up") unless File.file?(script)

    return check("project_checks", true, "done_checks: off") if mode == "off"
    return check("project_checks", true, "runs when the transition is applied (done_checks: #{mode})") if @options[:check]

    dir = TaskWorktree.folder(@target, @task)
    raise LifecycleError, "Task folder for project checks not found: #{dir}" unless File.directory?(dir)

    stamp = Time.now.utc.strftime("%Y%m%dT%H%M%S")
    log_relative = ".ai_project/reports/#{@task_id}/checks-#{stamp}.log"
    log_path = File.join(@target, log_relative)
    FileUtils.mkdir_p(File.dirname(log_path))
    status = run_checks_script(script, dir, log_path, minutes * 60)
    @project_checks = { "mode" => mode, "result" => status, "log" => log_relative, "folder" => dir }
    return check("project_checks", true, "project checks passed (#{log_relative})") if status == "passed"

    reason = status == "timed_out" ? "timed out after #{minutes} min" : "failed"
    tail = File.readlines(log_path).last(CHECK_LOG_TAIL_LINES).join rescue ""
    $stderr.puts "project checks #{reason} in #{dir}; last lines of #{log_relative}:", tail
    if mode == "block"
      raise LifecycleError, "project checks #{reason} (done_checks: block); fix them and retry, see #{log_relative}"
    end

    @options[:risks] << "project checks #{reason}: #{log_relative} (another Task's work or a folder behind its base can also cause this)"
    check("project_checks", true, "project checks #{reason}; recorded as a risk (done_checks: warn)")
  end

  # What a started Task records so done can tell whether its checks moved.
  CHECK_MODE_RANK = { "off" => 0, "warn" => 1, "block" => 2 }.freeze
  CHECK_FILE_SKIP = %r{(\A|/)(__pycache__|\.DS_Store|\.pytest_cache)(/|\z)|\.pyc\z}.freeze

  # One digest over the check files (path and content), or nil without checks.
  def project_checks_digest
    dir = File.join(@target, TaskWorktree::CHECKS_DIR)
    return nil unless File.directory?(dir)

    files = Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).sort.select do |path|
      File.file?(File.join(dir, path)) && !path.match?(CHECK_FILE_SKIP)
    end
    lines = files.map { |path| "#{path}\0#{Digest::SHA256.file(File.join(dir, path)).hexdigest}\n" }
    Digest::SHA256.hexdigest(lines.join)
  end

  def owns_project_checks?
    Array(@task["allowed_paths"]).map { |path| path.to_s.strip.sub(%r{\A\./}, "").sub(%r{/+\z}, "") }.any? do |path|
      path == "." || path == TaskWorktree::CHECKS_DIR || path.start_with?("#{TaskWorktree::CHECKS_DIR}/") || TaskWorktree::CHECKS_DIR.start_with?("#{path}/")
    end
  end

  # Agents can edit the check files and the operating model, so done reports
  # (as risks the Owner sees) checks that changed since the Task started
  # without being in its allowed_paths, and a done_checks setting that was
  # lowered. Other Tasks may change shared checks for good reasons, so this
  # never blocks.
  def note_check_changes(mode)
    started = task_receipts.select { |receipt| receipt.key?("project_checks_digest") }.max_by { |receipt| receipt["created_at"].to_s }
    return unless started

    if !owns_project_checks? && started["project_checks_digest"] != project_checks_digest
      @options[:risks] << "project checks changed since this Task started and are not in its allowed_paths; confirm who changed #{TaskWorktree::CHECKS_DIR} (another Task may have)"
    end
    before = started["done_checks_mode"].to_s
    if CHECK_MODE_RANK.key?(before) && CHECK_MODE_RANK[mode] < CHECK_MODE_RANK[before]
      @options[:risks] << "done_checks was lowered from #{before} to #{mode} after this Task started"
    end
  end

  # Runs run.sh in its own process group with output to the log, killing the
  # whole group when the time limit passes. Returns passed, failed or timed_out.
  def run_checks_script(script, dir, log_path, seconds)
    env = TaskWorktree.checks_env(@target, dir, @task_id)
    pid = File.open(log_path, "w") do |log|
      Process.spawn(env, "sh", script, chdir: dir, in: File::NULL, out: log, err: log, pgroup: true)
    end
    deadline = Time.now + seconds
    loop do
      _, status = Process.wait2(pid, Process::WNOHANG)
      return status.success? ? "passed" : "failed" if status
      break if Time.now >= deadline

      sleep 0.2
    end
    signal_group(pid, "TERM")
    20.times do
      break if Process.wait2(pid, Process::WNOHANG)

      sleep 0.1
    end
    # Children may outlive the shell; a group left with only a zombie
    # leader answers EPERM on macOS, which means there is nothing to kill.
    signal_group(pid, "KILL")
    begin
      Process.wait(pid)
    rescue Errno::ECHILD
      nil
    end
    "timed_out"
  end

  def signal_group(pid, signal)
    Process.kill(signal, -pid)
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end

  def check(code, ready, message)
    @checks << { "code" => code, "ready" => ready, "message" => message }
  end

  def build_outputs
    now = Time.now.utc
    @date = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    @date_only = @date[0, 10]
    receipt_stamp = now.strftime("%Y%m%dT%H%M%S%6N")
    @receipt_relative = ".ai_project/reports/#{@task_id}_#{@from}_to_#{@to}_#{receipt_stamp}-transition-receipt.json"
    @receipt_path = File.join(@target, @receipt_relative)
    raise LifecycleError, "transition receipt already exists: #{@receipt_relative}" if File.exist?(@receipt_path)
    @next_action = @options[:next_action] || default_next_action
    @summary = @options[:summary] || "#{@from}에서 #{@to} 상태로 전이 준비 완료"
    @result = @options[:risks].empty? ? "ready" : "pass_with_risk"
    @result = "passed" if %w[verification_passed done].include?(@to) && @options[:risks].empty?

    receipt_next_agent = @next_agent_name || @actor_name
    receipt_next_role = @next_role || @actor_role
    @receipt = {
      "schema" => "aiops.transition_receipt.v1",
      "task_id" => @task_id,
      "profile" => @risk_profile["selected_profile"],
      "transition" => { "from" => @from, "to" => @to },
      "actor" => { "agent" => @actor_name, "role" => @actor_role },
      "next" => { "agent" => receipt_next_agent, "role" => receipt_next_role, "action" => @next_action },
      "result" => @result,
      "summary" => @summary,
      "evidence" => @evidence,
      "risks" => @options[:risks].uniq,
      "blockers" => @options[:blockers].uniq,
      "receipt_path" => @receipt_relative,
      "created_at" => @date
    }
    @receipt["actor"]["agent_id"] = @actor_id unless @actor_id.to_s.empty?
    receipt_next_id = @next_agent_id || @actor_id
    @receipt["next"]["agent_id"] = receipt_next_id unless receipt_next_id.to_s.empty?
    if @dispatcher
      @receipt["dispatched_by"] = { "agent" => agent_name(@dispatcher), "role" => "Operator Role" }
      dispatcher_id = agent_id(@dispatcher)
      @receipt["dispatched_by"]["agent_id"] = dispatcher_id unless dispatcher_id.to_s.empty?
    end
    if @options[:owner_approved]
      @receipt["owner_approved"] = true
      @receipt["rework_limit"] = [rework_limit, rework_count].max
    end
    @receipt["project_checks"] = @project_checks if @project_checks
    # The baseline is taken when work starts after approval; resuming a
    # blocked Task keeps it, so a change made while blocked is still seen.
    if @from == "approved" && @to == "in_progress" && (digest = project_checks_digest)
      @receipt["project_checks_digest"] = digest
      @receipt["done_checks_mode"] = done_check_settings.first
    end
    skip_reason = @options[:validation_skip_reason].to_s
    @receipt["validation_skip_reason"] = skip_reason unless skip_reason.empty?

    @writes = build_write_set
    @projection = {
      "schema" => "aiops.task_transition_plan.v1",
      "command" => @command,
      "check_only" => @options[:check],
      "ready" => true,
      "task_id" => @task_id,
      "profile" => @risk_profile["selected_profile"],
      "transition" => @receipt["transition"],
      "actor" => @receipt["actor"],
      "next" => @receipt["next"],
      "checks" => @checks,
      "writes" => @writes.keys.map { |path| relative(path) },
      "receipt" => @receipt
    }
  end

  def build_write_set
    task = Marshal.load(Marshal.dump(@task))
    task["status"] = @to
    task["target_role"] = @next_role
    task["target_agent"] = @next_agent_name
    if @next_agent_id.to_s.empty?
      task.delete("target_agent_id")
    else
      task["target_agent_id"] = @next_agent_id
    end
    task["updated_at"] = @date_only
    task["transition_receipt_path"] = @receipt_relative
    task.delete("blocked_from") if @from == "blocked"
    if @options[:owner_approved]
      task["approved_by"] = "owner"
      task["rework_limit"] = [rework_limit, rework_count].max
    end
    if @command == "accept"
      task["locked_by"] = @actor_name
      task["locked_at"] = @date_only
    else
      task["locked_by"] = nil
      task["locked_at"] = nil
      task["lock_session"] = nil
    end
    if @status_ref
      task["status_ref"] = @status_ref
      task["status_ref_sha"] = @status_ref_sha
      unless resumes_started_work?
        task["base_ref"] = @status_ref
        task["base_sha"] = @status_ref_sha
      end
    end
    body = append_event(@task_body)
    writes = { @task_path => YAML.dump(task) + "---\n" + body, @receipt_path => JSON.pretty_generate(@receipt) + "\n" }

    if @next_role && @next_role != @actor_role
      handoff_path = File.join(@target, ".ai_project", "handoffs", "#{@task_id}_#{role_slug(@actor_role)}_to_#{role_slug(@next_role)}.md")
      writes[handoff_path] = handoff_document
    end
    board_path = File.join(@target, ".ai_project", "task_board.md")
    writes[board_path] = board_projection(board_path) if File.file?(board_path)
    writes
  end

  # Resuming started work keeps its base commit, so what it committed before
  # the block is still checked against allowed_paths.
  def resumes_started_work?
    from = @task["blocked_from"].to_s
    @from == "blocked" && !["", "approved"].include?(from) && !@task["base_sha"].to_s.empty?
  end

  def append_event(body)
    text = body.dup
    unless text.include?("## AI Ops CLI 기록")
      text << "\n## AI Ops CLI 기록\n\n| 날짜 | Actor | Event | Reason |\n|---|---|---|---|\n"
    end
    text << "| #{@date_only} | #{@actor_name} | #{@command}: #{@from} -> #{@to} | integrated lifecycle transition |\n"
    text
  end

  def handoff_document
    reports = [@task["report_to"], @task["qa_to"]].compact.map(&:to_s).reject(&:empty?).select do |path|
      File.file?(File.join(@target, path))
    end
    data = {
      "schema" => "aiops.handoff.v1",
      "task_id" => @task_id,
      "from_role" => @actor_role,
      "to_role" => @next_role,
      "from_agent" => @actor_name,
      "to_agent" => @next_agent_name,
      "current_status" => @to,
      "next_action" => @next_action,
      "status_ref" => @status_ref,
      "status_ref_sha" => @status_ref_sha,
      "worktree_path" => @target,
      "worktree_role" => nil,
      "source_of_truth" => Array(@task["source_of_truth"]),
      "allowed_paths" => Array(@task["allowed_paths"]),
      "report_paths" => reports,
      "changed_or_affected_paths" => [],
      "validation_result" => @result == "passed" ? "pass" : (@options[:risks].empty? ? "pass" : "pass_with_risk"),
      "transition_receipt_path" => @receipt_relative,
      "risks" => @options[:risks].uniq,
      "blockers" => [],
      "open_questions" => [],
      "created_at" => @date_only,
      "created_by" => @actor_name
    }
    data["from_agent_id"] = @actor_id unless @actor_id.to_s.empty?
    if @dispatcher
      data["dispatched_by"] = agent_name(@dispatcher)
      dispatcher_id = agent_id(@dispatcher)
      data["dispatched_by_id"] = dispatcher_id unless dispatcher_id.to_s.empty?
    end
    data["to_agent_id"] = @next_agent_id unless @next_agent_id.to_s.empty?
    YAML.dump(data) + <<~MD
      ---

      # Handoff: #{@task_id}

      너는 #{@next_agent_name} / #{@next_role}이야. Task #{@task_id}를 이어서 처리해줘.

      - 전이 receipt: #{@receipt_relative}
      - 현재 상태: #{@to}
      - 다음에 해야 할 일: #{@next_action}
      - 기준 문서: #{Array(@task["source_of_truth"]).join(', ')}
      - 허용 경로: #{Array(@task["allowed_paths"]).join(', ')}
    MD
  end

  def board_projection(path)
    text = File.read(path)
    start_marker = "<!-- aiops:lifecycle #{@task_id} -->"
    end_marker = "<!-- /aiops:lifecycle #{@task_id} -->"
    owner = @next_agent_name || "-"
    role = @next_role || "-"
    block = <<~MD.chomp
      #{start_marker}
      | #{@task_id} | #{@to} | #{owner} | #{role} | #{@next_action} |
      #{end_marker}
    MD
    pattern = /#{Regexp.escape(start_marker)}.*?#{Regexp.escape(end_marker)}/m
    return text.sub(pattern, block) if text.match?(pattern)
    if text.include?("## AI Ops Lifecycle Projection")
      text + "\n#{block}\n"
    else
      text + "\n\n## AI Ops Lifecycle Projection\n\n| Task | Status | Agent | Role | Next |\n|---|---|---|---|---|\n#{block}\n"
    end
  end

  def apply_bundle
    original_digest = Digest::SHA256.hexdigest(File.binread(@task_path))
    raise LifecycleError, "Task changed while readiness was evaluated; retry" unless original_digest == Digest::SHA256.hexdigest(@task_original)

    originals = {}
    staged = {}
    tempfiles = []
    applied = []
    begin
      @writes.each do |path, content|
        FileUtils.mkdir_p(File.dirname(path))
        originals[path] = if File.exist?(path)
                            stat = File.stat(path)
                            { content: File.binread(path), mode: stat.mode & 0o777, uid: stat.uid, gid: stat.gid }
                          end
        file = Tempfile.new([".aiops-lifecycle-", ".tmp"], File.dirname(path))
        tempfiles << file
        file.binmode
        # Receipts are never rewritten; read-only makes an overwrite fail outright.
        file.chmod(path == @receipt_path ? 0o444 : (originals[path] ? originals[path][:mode] : 0o644))
        if originals[path]
          begin
            file.chown(originals[path][:uid], originals[path][:gid])
          rescue Errno::EPERM
            # Existing ownership is normally the current user; privileged ownership is not required.
          end
        end
        file.write(content)
        file.flush
        file.fsync
        file.close
        staged[path] = file.path
      end
      validate_staged!(staged)
      raise LifecycleError, "injected lifecycle staging failure" if ENV["AIOPS_TEST_LIFECYCLE_FAIL"] == "before_apply"

      staged.each_with_index do |(path, temp_path), index|
        File.rename(temp_path, path)
        applied << path
        if ENV["AIOPS_TEST_LIFECYCLE_FAIL"] == "after_first_write" && index.zero?
          raise LifecycleError, "injected lifecycle write failure"
        end
      end
    rescue StandardError => e
      applied.reverse_each do |path|
        if originals[path].nil?
          File.delete(path) if File.exist?(path)
        else
          restore_atomic(path, originals[path])
        end
      end
      raise e
    ensure
      staged.each_value { |path| File.delete(path) if File.exist?(path) }
      tempfiles.each { |file| file.close! rescue nil }
    end
  end

  def validate_staged!(staged)
    cli = File.expand_path("../bin/aiops", __dir__)
    staged.each do |destination, staged_path|
      command = if destination == @task_path
                  [cli, "validate", "task", staged_path, "--strict"]
                elsif destination == @receipt_path
                  [cli, "validate", "transition-receipt", staged_path]
                elsif destination.include?("/.ai_project/handoffs/")
                  [cli, "validate", "handoff", staged_path, "--strict"]
                end
      next unless command
      environment = destination.include?("/.ai_project/handoffs/") ? { "AIOPS_SCHEMA_ONLY_HANDOFF" => "1" } : {}
      output, error, status = Open3.capture3(environment, *command)
      detail = error.strip.empty? ? output.lines.last.to_s.strip : error.strip
      raise LifecycleError, "staged #{relative(destination)} failed validation: #{detail}" unless status.success?
    end
    validate_staged_handoff_receipt!(staged)
  end

  def validate_staged_handoff_receipt!(staged)
    receipt_staged = staged[@receipt_path]
    return unless receipt_staged
    receipt = JSON.parse(File.read(receipt_staged))
    staged.each do |destination, staged_path|
      next unless destination.include?("/.ai_project/handoffs/")
      handoff, = read_front_matter(staged_path)
      unless handoff["transition_receipt_path"] == @receipt_relative &&
             handoff["task_id"] == receipt["task_id"] &&
             handoff["current_status"] == receipt.dig("transition", "to")
        raise LifecycleError, "staged handoff does not match its transition receipt: #{relative(destination)}"
      end
    end
  end

  def restore_atomic(path, original)
    file = Tempfile.new([".aiops-rollback-", ".tmp"], File.dirname(path))
    file.binmode
    file.chmod(original[:mode])
    file.write(original[:content])
    file.flush
    file.fsync
    file.close
    File.rename(file.path, path)
    begin
      File.chown(original[:uid], original[:gid], path)
    rescue Errno::EPERM
      # The file remains owned by the current process user when ownership restoration is not permitted.
    end
  ensure
    file&.close!
  end

  def render
    if @options[:json]
      puts JSON.pretty_generate(@projection)
      return
    end
    puts "AI Ops task #{@command}#{@options[:check] ? ' check' : ''}"
    puts "Task: #{@task_id}"
    puts "상태: #{@from} -> #{@to}"
    puts "처리: #{@actor_name} / #{@actor_role}"
    puts "다음: #{@next_agent_name || '없음'} / #{@next_role || '없음'}"
    puts "진행 지시: #{agent_name(@dispatcher)} / Operator Role" if @dispatcher
    puts "Owner 승인: 기록됨 (approved_by: owner)" if @options[:owner_approved]
    puts "결과: #{@options[:check] ? '전이 준비 완료, 파일 변경 없음' : @summary}"
    puts "근거: #{@evidence.empty? ? @options[:validation_skip_reason] : @evidence.join(', ')}"
    puts "위험: #{@options[:risks].empty? ? '없음' : @options[:risks].join('; ')}"
    @notes.each { |note| puts "참고: #{note}" }
    puts "점검: #{@project_checks['result']} (#{@project_checks['log']})" if @project_checks
    puts "다음 작업: #{@next_action}"
    puts "모델 추천: aiops model recommend --role \"#{@actor_role}\" --target \"#{@target}\" --task #{@task_id}" if @command == "accept"
    puts "receipt: #{@receipt_relative}" unless @options[:check]
  end

  def default_next_action
    case @to
    when "scoped" then "범위와 의존성을 검토하고 실행 승인"
    when "approved" then "배정된 Execution Agent가 작업 수락"
    when "in_progress" then "Task 범위 구현 및 자체 검증"
    when "verification_ready" then "독립 검증 시작"
    when "verification_in_progress" then "검증 수행 및 결과 기록"
    when "verification_passed" then "Completion 검토 시작"
    when "completion_review" then "완료 조건과 병합 상태 확인"
    when "done" then "후속 branch 정리 확인"
    else "Task 다음 단계 진행"
    end
  end

  def validate_option_text
    values = [
      @options[:actor],
      @options[:role],
      @options[:next_agent],
      @options[:summary],
      @options[:next_action],
      @options[:validation_skip_reason],
      *@options[:evidence],
      *@options[:risks],
      *@options[:blockers]
    ].compact
    raise LifecycleError, "lifecycle option values cannot contain control characters" if values.any? { |value| value.match?(/[[:cntrl:]]/) }
  end

  def project_path(value, label)
    raise LifecycleError, "#{label} path must be project-relative: #{value}" if Pathname.new(value).absolute?
    path = File.expand_path(value, @target)
    unless path == @target || path.start_with?("#{@target}/")
      raise LifecycleError, "#{label} path escapes project: #{value}"
    end
    path
  end

  def parse_front_matter_text(text, label)
    FrontMatter.split(text, label).first
  rescue FrontMatter::Error => e
    raise LifecycleError, e.message
  end

  def find_agent(name)
    resolution = @agent_identity.resolve_any(name)
    raise LifecycleError, "agent reference is ambiguous: #{name}" if resolution.state == "ambiguous"

    resolution.agent
  end

  def agent_name(agent)
    @agent_identity.name(agent)
  end

  def agent_id(agent)
    value = @agent_identity.id(agent)
    value.empty? ? nil : value
  end

  def role_slug(role)
    role.downcase.sub(/ role\z/, "").gsub(/[^a-z0-9]+/, "_").gsub(/\A_|_\z/, "")
  end

  def relative(path)
    path.delete_prefix("#{@target}/")
  end
end

command = ARGV.shift
unless %w[advance accept].include?(command)
  warn "error: lifecycle command must be advance or accept"
  exit 1
end

TaskLifecycle.new(command, ARGV).run

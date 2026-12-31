# frozen_string_literal: true

require 'json'
require 'optparse'
require 'digest'
require 'fileutils'
require 'tmpdir'
require 'time'
require 'pathname'

module TlaRb
  # ExecutionPlan is resolved from command-line input once and then frozen.
  # Runner objects are intentionally created only in the selected branch.
  class ExecutionPlan
    ENGINES = %w[ruby tlc dual].freeze
    attr_reader :engine

    def initialize(engine)
      raise Invalid, "unknown engine #{engine.inspect}; choose ruby, tlc, or dual" unless ENGINES.include?(engine)
      @engine = engine.freeze
      freeze
    end
  end

  class Cli
    DEFAULTS = { engine: 'ruby', timeout: 60, max_states: 10_000, max_edges: 100_000, max_labels: 1_000,
                 format: 'text' }.freeze
    EXIT = { pass: 0, violation: 1, invalid: 2, unsupported: 3, unknown: 4, mismatch: 5, error: 6 }.freeze

    def initialize(stdout: $stdout, stderr: $stderr, ruby_runner_factory: nil, tlc_runner_factory: nil, clock: nil)
      @stdout, @stderr = stdout, stderr
      @ruby_runner_factory = ruby_runner_factory || ->(model) { Core::RubyRunner.new(model) }
      @tlc_runner_factory = tlc_runner_factory || -> { Tlc::Runner.new }
      @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    end

    def run(argv)
      args = argv.dup
      @format = args.each_cons(2).find { |a, _| a == '--format' }&.last || 'text'
      command = args.shift
      return usage(2, 'expected doctor, emit, check, or replay') unless command
      return doctor(args) if command == 'doctor'
      return emit(args) if command == 'emit'
      return check(args) if command == 'check'
      return replay(args) if command == 'replay'
      usage(2, "unknown command #{command.inspect}")
    rescue OptionParser::ParseError, Invalid => e
      print_failure(command || 'check', :invalid, e)
    rescue Unsupported => e
      print_failure(command || 'check', :unsupported, e)
    rescue StandardError => e
      raise if ENV['TLA_RB_DEBUG']
      print_failure(command || 'check', :error, e)
    end

    private

    def parse_options(args, defaults:, allowed:)
      opts = defaults.dup
      engine_seen = false
      parser = OptionParser.new do |p|
        if allowed.include?(:engine)
          p.on('--engine ENGINE', ExecutionPlan::ENGINES) do |v|
            raise OptionParser::InvalidArgument, '--engine may be specified only once' if engine_seen
            engine_seen = true
            opts[:engine] = v
          end
        end
        p.on('--out DIR') { |v| opts[:out] = v } if allowed.include?(:out)
        p.on('--format FORMAT', %w[text json]) { |v| opts[:format] = v } if allowed.include?(:format)
        p.on('--timeout SECONDS', Integer) { |v| opts[:timeout] = positive(v, 'timeout') } if allowed.include?(:limits)
        p.on('--max-states COUNT', Integer) { |v| opts[:max_states] = positive(v, 'max-states') } if allowed.include?(:limits)
        p.on('--max-edges COUNT', Integer) { |v| opts[:max_edges] = positive(v, 'max-edges') } if allowed.include?(:limits)
        p.on('--max-labels COUNT', Integer) { |v| opts[:max_labels] = positive(v, 'max-labels') } if allowed.include?(:limits)
        p.on('--config FILE') { |v| opts[:config] = v } if allowed.include?(:config)
      end
      parser.parse!(args)
      [opts, args]
    end

    def positive(value, name)
      raise OptionParser::InvalidArgument, "#{name} must be a positive integer" unless value.positive?
      value
    end

    def check(args)
      opts, positional = parse_options(args, defaults: DEFAULTS, allowed: %i[engine out format limits])
      raise OptionParser::MissingArgument, 'config file' unless positional.length == 1
      plan = ExecutionPlan.new(opts[:engine])
      @last_engine = plan.engine
      model = Core.load(positional.first)
      out_dir = output_dir(opts[:out])
      started_at = @clock.call
      limits = { max_states: opts[:max_states], max_edges: opts[:max_edges], max_labels: opts[:max_labels] }
      engines = { ruby: engine_record(false), tlc: engine_record(false) }
      graphs = {}
      runners = {}
      selected_violation = nil
      replay = nil
      if plan.engine == 'ruby' || plan.engine == 'dual'
        runner = @ruby_runner_factory.call(model)
        runners[:ruby] = runner
        engines[:ruby][:started] = true
        graphs[:ruby] = runner.explore(limits: limits, timeout: opts[:timeout])
        engines[:ruby].merge!(engine_fields(graphs[:ruby]))
      end
      if plan.engine == 'tlc' || plan.engine == 'dual'
        runner = @tlc_runner_factory.call
        backend = runner.respond_to?(:backend_info) ? runner.backend_info : { backend: 'tlc', java_required: true }
        engines[:tlc][:backend] = value(backend, :backend)
        tlc_timeout = remaining(opts[:timeout], started_at)
        if tlc_timeout <= 0
          graphs[:tlc] = Tlc::Runner::RunResult.new(
            graph: nil, started: false, complete: false, version: nil,
            diagnostics: [{ code: 'tlc_timeout_before_start', message: 'whole-run deadline expired before TLC started' }],
            stdout: '', stderr: '', counts: nil, backend: value(backend, :backend)
          )
        else
          graphs[:tlc] = runner.run(model: model, work_dir: out_dir, timeout: tlc_timeout, limits: limits)
        end
        engines[:tlc].merge!(engine_fields(graphs[:tlc]))
      end
      comparison = plan.engine == 'dual' ? compare_graphs(graphs[:ruby], graphs[:tlc], model) : 'not_requested'
      ruby_graph = graph_of(graphs[:ruby]) if graphs[:ruby]
      tlc_graph = graph_of(graphs[:tlc]) if graphs[:tlc]
      observation_diagnostics = graphs.flat_map do |name, result|
        graph_contract_diagnostics(name, graph_of(result), model)
      end
      if plan.engine == 'dual' && graphs[:ruby] && graphs[:tlc] &&
          value(graph_of(graphs[:ruby]), :complete) == true && value(graph_of(graphs[:tlc]), :complete) == true &&
          value(graph_of(graphs[:ruby]), :initial_state) != value(graph_of(graphs[:tlc]), :initial_state)
        observation_diagnostics << { code: 'initial_state_mismatch', message: 'Ruby and TLC graphs have different observed initial states',
                                     path: nil, line: nil, column: nil }
      end
      if plan.engine == 'dual' && graphs.values.all? { |result| value(result, :complete) == true } && !observation_diagnostics.empty?
        comparison = 'mismatched'
      end
      witness_graph = [ruby_graph, tlc_graph].compact.find { |g| !Array(value(g, :violations)).empty? }
      selected_violation = select_violation(witness_graph, model) if witness_graph
      if selected_violation && runners[:ruby]
        if witness_graph.equal?(ruby_graph)
          replay_timeout = remaining(opts[:timeout], started_at)
          replay = if replay_timeout.positive?
                     runners[:ruby].replay(selected_violation, timeout: replay_timeout)
                   else
                     { confirmed: false, states: [], property_value: nil, reason: 'timeout before replay' }
                   end
        end
      end
      result = make_result(command: 'check', plan: plan, graphs: graphs, engines: engines, comparison: comparison,
                           model: model, started_at: started_at, out_dir: out_dir, limits: limits,
                           replay: replay, selected_violation: selected_violation,
                           witness_engine: witness_graph.equal?(tlc_graph) ? 'tlc' : plan.engine,
                           witness_graph: witness_graph, observation_diagnostics: observation_diagnostics)
      write_manifest(out_dir, model, plan, engines)
      write_trace(out_dir, model, plan, selected_violation, replay, witness_graph)
      write_engine_logs(out_dir, graphs)
      result[:artifacts] = artifact_map(out_dir, model)
      write_json(File.join(out_dir, 'result.json'), result)
      render(result, opts[:format])
    end

    def emit(args)
      opts, positional = parse_options(args, defaults: { format: 'text' }, allowed: %i[out format])
      raise OptionParser::MissingArgument, 'config file' unless positional.length == 1
      model = Core.load(positional.first)
      out_dir = output_dir(opts[:out])
      result = Tlc::Runner.new.emit(model: model, out_dir: out_dir)
      @stdout.puts(opts[:format] == 'json' ? JSON.generate({ command: 'emit', status: 'emitted', artifacts: result }) : "emitted TLA+ model to #{out_dir}")
      0
    end

    def doctor(args)
      opts, positional = parse_options(args, defaults: { format: 'text' }, allowed: %i[format])
      raise OptionParser::InvalidArgument, 'doctor takes no arguments' unless positional.empty?
      backend = @tlc_runner_factory.call.backend_info
      jar = backend[:backend].to_s == 'tlc' ? (backend[:jar] || ENV['TLA_RB_TLC_JAR']) : nil
      java = backend[:java_required] ? java_version : nil
      backend_path = backend[:executable]
      info = { ruby: RUBY_VERSION, prism: prism_version, java: java, backend: backend[:backend],
               backend_version: backend[:version], backend_executable: backend_path,
               backend_executable_sha256: backend_path && File.file?(backend_path) ? Digest::SHA256.file(backend_path).hexdigest : nil,
               java_required: backend[:java_required], tlc_jar: jar,
               tlc_jar_sha256: jar && File.file?(jar) ? Digest::SHA256.file(jar).hexdigest : nil,
               ready: { ruby: true, tlc: backend.key?(:ready) ? backend[:ready] :
                 (!!backend_path && (!backend[:java_required] || (!!jar && File.file?(jar) && !!java))) } }
      selected_ready = info[:backend].to_s == 'stla' ? info.dig(:ready, :tlc) : info.dig(:ready, :ruby)
      doctor_status = selected_ready ? 'ready' : 'not_ready'
      @stdout.puts(opts[:format] == 'json' ? JSON.generate(command: 'doctor', status: doctor_status, dependencies: info) :
        "Ruby #{info[:ruby]} / Prism #{info[:prism]}\nBackend #{info[:backend]} (#{info[:backend_version] || 'version unknown'})\n" +
        (info[:java_required] ? "Java #{info[:java] || 'not found'}\nTLC jar #{info[:tlc_jar] || 'not configured'}\n" :
          "sTLA+ executable #{info[:backend_executable]}\n"))
      0
    end

    def replay(args)
      opts, positional = parse_options(args, defaults: { format: 'text' }, allowed: %i[config format])
      raise OptionParser::MissingArgument, '--config FILE' unless opts[:config]
      raise OptionParser::MissingArgument, 'trace.json' unless positional.length == 1
      model = Core.load(opts[:config])
      trace = JSON.parse(File.binread(positional.first))
      raise Invalid, 'unsupported trace schema; expected schema_version=3' unless trace['schema_version'] == 3
      raise Invalid, 'trace source hash does not match --config' unless trace.dig('input', 'source_sha256') == model.source_sha256
      expected_config_hash = Digest::SHA256.file(model.config_path).hexdigest
      raise Invalid, 'trace config hash does not match --config' unless trace.dig('input', 'config_sha256') == expected_config_hash
      raise Invalid, 'trace initial state does not match --config' unless trace['initial_state'] == model.initial_state
      steps = trace['steps']
      raise Invalid, 'trace steps must be an array' unless steps.is_a?(Array)
      labels = steps.map do |step|
        raise Invalid, 'trace step must be an object' unless step.is_a?(Hash)
        label = model.labels.find { |item| item.action_name == step['action'] && item.args == step['args'] }
        raise Invalid, 'trace contains an unregistered action or input tuple' unless label
        label
      end
      runner = @ruby_runner_factory.call(model)
      graph = runner.explore(limits: {}, timeout: 60)
      raise RuntimeFailure, 'replay validation exploration did not complete' unless graph.complete
      violation = graph.violations.find do |candidate|
        candidate.property_id == trace.dig('violation', 'property_id') && candidate.kind.to_s == trace.dig('violation', 'kind') &&
          candidate.path.map(&:label_id) == labels.map(&:id)
      end
      raise RuntimeFailure, 'trace does not match a current counterexample' unless violation
      expected_states = [model.initial_state] + violation.path.map { |edge| graph.states.fetch(edge.dst).values }
      steps.each_with_index do |step, i|
        raise Invalid, 'trace state snapshots do not match current graph' unless step['before'] == expected_states[i] && step['after'] == expected_states[i + 1]
      end
      result = runner.replay(violation, timeout: 60)
      @stdout.puts(opts[:format] == 'json' ? JSON.generate(result) : result.to_s)
      result[:confirmed] ? 0 : 5
    end

    def make_result(command:, plan:, graphs:, engines:, comparison:, model:, started_at:, out_dir:, limits:, replay:, selected_violation:, witness_engine:, witness_graph:, observation_diagnostics: [])
      ruby_graph = graphs[:ruby]
      tlc_graph = graphs[:tlc]
      complete = graphs.values.all? { |g| value(g, :complete) == true }
      matched = comparison == 'matched'
      violations = graphs.values.flat_map { |g| Array(value(graph_of(g), :violations)) }
      failure = engine_failure(graphs)
      violation = !violations.empty?
      status = if failure == :error
                 :error
               elsif failure == :unknown
                 :unknown
               elsif graphs.values.any? { |g| value(g, :status).to_s == 'unknown' } || !complete
                 :unknown
               elsif !observation_diagnostics.empty?
                 :mismatch
               elsif plan.engine == 'dual' && !matched
                 :mismatch
               elsif violation && plan.engine == 'tlc'
                 :violation
               elsif violation && replay && value(replay, :confirmed)
                 :violation
               elsif violation && replay
                 value(replay, :reason).to_s.match?(/timeout|deadline/) ? :unknown : :mismatch
               else
                 :pass
               end
      assurance = status == :pass ? { 'ruby' => 'ruby_verified', 'tlc' => 'model_verified', 'dual' => 'cross_verified' }.fetch(plan.engine) : nil
      shortest_verified = complete && status == :violation && (plan.engine != 'dual' || matched)
      witness = witness_for(selected_violation, status, witness_engine, replay, model, witness_graph,
                            shortest_verified: shortest_verified)
      {
        schema_version: 3, engine: plan.engine, assurance: assurance, comparison: comparison,
        command: command, status: status.to_s, exit_code: EXIT.fetch(status), reason: status.to_s,
        scope: { labels: model.labels.map { |l| [l.action_name, l.args] }, atomicity: 'one action per transition',
                 limits: limits }, engines: engines,
        counts: merge_counts(ruby_graph, tlc_graph).merge(violations: complete ? Array(value(witness_graph, :violations)).length : nil), elapsed_ms: ((@clock.call - started_at) * 1000).to_i,
        artifacts: artifact_map(out_dir, model), diagnostics: diagnostics_for(graphs) + observation_diagnostics, witness: witness,
        coverage: coverage_for(graphs, model)
      }
    end

    def witness_for(v, status, engine, replay, model, graph, shortest_verified: false)
      empty = { kind: 'none', status: 'none', property_id: nil, property_kind: nil, property: nil,
                shortest: nil, trace_path: nil, steps: nil, labels: nil, states: nil, initial_state: nil, trace: nil }
      return empty unless v
      assurance = engine == 'tlc' ? 'model_confirmed' : (replay && value(replay, :confirmed) ? 'confirmed' : 'candidate')
      path = Array(value(v, :path))
      state_by_id = Array(value(graph, :states)).to_h { |s| [value(s, :id), value(s, :values)] }
      labels = path.map do |edge|
        label = model.labels.fetch(value(edge, :label_id) - 1)
        label.args.empty? ? label.action_name : "#{label.action_name}(#{label.args.map { |a| a == true ? 'true' : (a == false ? 'false' : a.to_s) }.join(',')})"
      end
      initial_state = value(graph, :initial_state) || model.initial_state
      states = [initial_state] + path.map { |edge| state_by_id[value(edge, :dst)] }
      { kind: assurance, status: assurance, property_id: value(v, :property_id),
        property_kind: value(v, :kind)&.to_s, property: value(v, :property_name),
        shortest: shortest_verified ? true : nil, trace_path: 'trace.json',
        steps: path.length, labels: labels, states: states, initial_state: initial_state,
        trace: path.map { |edge| { action: value(edge, :action_name), args: value(edge, :args) } } }
    end

    def compare_graphs(left, right, model)
      return 'incomplete' unless left && right && value(left, :complete) && value(right, :complete)
      a, b = graph_projection(graph_of(left), model), graph_projection(graph_of(right), model)
      a == b ? 'matched' : 'mismatched'
    end

    def graph_projection(graph, model)
      states = Array(value(graph, :states))
      by_id = states.to_h { |s| [value(s, :id), value(s, :values)] }
      state_rows = states.map do |s|
        { values: value(s, :values), invariants: invariant_map(value(s, :invariants), model) }
      end.sort_by { |row| JSON.generate(jsonable(row)) }
      edge_rows = Array(value(graph, :edges)).map do |e|
        { src: by_id[value(e, :src)], label_id: value(e, :label_id), action_name: value(e, :action_name),
          args: value(e, :args), dst: by_id[value(e, :dst)], step_rule_values: rule_map(value(e, :step_rule_values), e, model) }
      end.sort_by { |row| JSON.generate(jsonable(row)) }
      [value(graph, :initial_state), state_rows, edge_rows]
    end

    def graph_of(result)
      value(result, :graph) || result
    end

    def property_map(properties)
      return {} unless properties
      return properties.to_h.transform_keys(&:to_s) if properties.is_a?(Hash)
      properties.each_with_index.to_h { |item, i| [i.to_s, item] }
    end

    def invariant_map(properties, model)
      if properties.is_a?(Array)
        model.invariants.each_with_index.to_h { |inv, i| [inv.id.to_s, properties[i]] }
      else
        by_name = model.invariants.to_h { |inv| [inv.name, inv.id.to_s] }
        properties.to_h.to_h { |name, ok| [by_name.fetch(name.to_s, name.to_s), ok] }
      end
    end

    def rule_map(properties, edge, model)
      if properties.is_a?(Array)
        model.step_rules.each_with_index.to_h do |rule, i|
          encoded = properties[i]
          decoded = case encoded
                    when 0 then nil
                    when 1 then true
                    when 2 then false
                    when 3 then :boundary
                    else encoded
                    end
          # Keep decoded values for non-applicable rules too: a nonzero value
          # there is malformed engine evidence and must fail the contract check.
          [rule.id.to_s, decoded]
        end
      else
        raw = property_map(properties)
        normalized = model.step_rules.to_h { |rule| [rule.id.to_s, raw[rule.id.to_s]] }
        normalized.merge(raw.reject { |key, _value| model.step_rules.any? { |rule| rule.id.to_s == key.to_s } }.transform_keys(&:to_s))
      end
    end

    def graph_contract_diagnostics(engine, graph, model)
      return [] unless graph && value(graph, :complete) == true
      errors = []
      initial = value(graph, :initial_state)
      unless initial.is_a?(Hash) && Array(value(graph, :states)).any? { |state| value(state, :values) == initial }
        errors << { code: 'initial_state_mismatch', message: "#{engine} graph has no valid observed initial state", path: nil, line: nil, column: nil }
        return errors
      end
      expected_invariants = model.invariants.map { |item| item.id.to_s }.sort
      Array(value(graph, :states)).each do |state|
        raw = value(state, :invariants)
        map = invariant_map(raw, model)
        unless map.keys.sort == expected_invariants && map.values.all? { |v| v == true || v == false }
          errors << { code: 'invariant_observation_mismatch', message: "#{engine} graph has a missing or invalid invariant observation", path: nil, line: nil, column: nil }
          break
        end
      end
      expected_rules = model.step_rules.map { |item| item.id.to_s }.sort
      Array(value(graph, :edges)).each do |edge|
        raw = value(edge, :step_rule_values)
        if raw.is_a?(Array)
          unless raw.length == model.step_rules.length
            errors << { code: 'step_rule_observation_mismatch', message: "#{engine} graph has a step-rule vector with the wrong length", path: nil, line: nil, column: nil }
            break
          end
        elsif !raw.is_a?(Hash)
          errors << { code: 'step_rule_observation_mismatch', message: "#{engine} graph has no step-rule observation vector", path: nil, line: nil, column: nil }
          break
        end
        map = rule_map(raw, edge, model)
        action = model.actions.find { |item| item.name == value(edge, :action_name) }
        invalid = map.keys.sort != expected_rules || model.step_rules.any? do |rule|
          item = map[rule.id.to_s]
          applicable = rule.action_id == action&.id
          applicable ? (item != true && item != false) : !item.nil?
        end
        if invalid
          errors << { code: 'step_rule_observation_mismatch', message: "#{engine} graph has a missing, extra, or misapplied step-rule observation", path: nil, line: nil, column: nil }
          break
        end
      end
      errors
    rescue StandardError => e
      [{ code: 'graph_observation_mismatch', message: "#{engine} graph observations are invalid: #{e.message}", path: nil, line: nil, column: nil }]
    end

    def value(object, key)
      if object.is_a?(Hash)
        object.key?(key) ? object[key] : object[key.to_s]
      elsif object.respond_to?(key)
        object.public_send(key)
      end
    end

    def select_violation(graph, model)
      states = Array(value(graph, :states))
      edges = Array(value(graph, :edges))
      by_id = states.to_h { |state| [value(state, :id), state] }
      initial_values = value(graph, :initial_state)
      start = states.find { |s| value(s, :values) == initial_values }&.then { |s| value(s, :id) }
      return Array(value(graph, :violations)).first if !start && value(graph, :complete) != true
      return nil unless start

      outgoing = edges.group_by { |edge| value(edge, :src) }
      outgoing.each_value { |items| items.sort_by! { |edge| value(edge, :label_id) } }
      parents = { start => nil }
      frontier = [start]
      previous = []
      path_for = lambda do |sid|
        path = []
        while (entry = parents[sid])
          parent, edge = entry
          path << edge
          sid = parent
        end
        path.reverse
      end

      until frontier.empty? && previous.empty?
        # Each frontier is in lexicographic path order. The first false property
        # in each candidate family is therefore its best path at this depth.
        invariant_candidate = nil
        frontier.each do |sid|
          state = by_id.fetch(sid)
          invs = invariant_map(value(state, :invariants), model)
          inv = model.invariants.find { |item| invs[item.id.to_s] == false }
          if inv
            path = path_for.call(sid)
            invariant_candidate = [path.map { |edge| value(edge, :label_id) }, 0, inv.id,
              Core::Violation.new(kind: :invariant, property_id: inv.id, property_name: inv.name,
                state: value(state, :values), path: path, value: false)]
            break
          end
        end

        step_candidate = nil
        previous.each do |sid|
          Array(outgoing[sid]).each do |edge|
            action = model.actions.find { |item| item.name == value(edge, :action_name) }
            vals = rule_map(value(edge, :step_rule_values), edge, model)
            rule = model.step_rules.find { |item| item.action_id == action&.id && vals[item.id.to_s] == false }
            next unless rule
            path = path_for.call(sid)
            edge_path = path + [edge]
            step_candidate = [edge_path.map { |item| value(item, :label_id) }, 1, rule.id,
              Core::Violation.new(kind: :step_rule, property_id: rule.id, property_name: rule.name,
                edge: edge, state: by_id.fetch(value(edge, :dst)).then { |s| value(s, :values) },
                path: edge_path, value: false)]
            break
          end
          break if step_candidate
        end

        candidates = [invariant_candidate, step_candidate].compact
        return candidates.min_by { |labels, kind_rank, property_id, _| [labels, kind_rank, property_id] }.last unless candidates.empty?

        next_frontier = []
        frontier.each do |sid|
          Array(outgoing[sid]).each do |edge|
            dst = value(edge, :dst)
            next if parents.key?(dst)
            parents[dst] = [sid, edge]
            next_frontier << dst
          end
        end
        previous, frontier = frontier, next_frontier
      end
      nil
    end

    def write_manifest(out_dir, model, plan, engines)
      tlc_requested = %w[tlc dual].include?(plan.engine)
      tlc_started = value(engines[:tlc], :started) == true
      backend = tlc_requested ? value(engines[:tlc], :backend) : nil
      jar = tlc_requested && backend != 'stla' ? ENV['TLA_RB_TLC_JAR'] : nil
      stla_bin = tlc_requested && backend == 'stla' ? ENV['TLA_RB_STLA_BIN'] : nil
      manifest = {
        schema_version: 3, engine: plan.engine, config_path: model.config_path,
        config_sha256: Digest::SHA256.file(model.config_path).hexdigest,
        source_path: model.source_path, source_sha256: model.source_sha256,
        ruby_version: RUBY_VERSION, prism_version: prism_version,
        java_version: tlc_started && backend != 'stla' ? java_version : nil,
        backend: backend,
        stla_binary_sha256: stla_bin && File.file?(stla_bin) ? Digest::SHA256.file(stla_bin).hexdigest : nil,
        tlc_jar_sha256: jar && File.file?(jar) ? Digest::SHA256.file(jar).hexdigest : nil,
        engines: engines
      }
      write_json(File.join(out_dir, 'manifest.json'), manifest)
    end

    def write_trace(out_dir, model, plan, violation, replay, graph)
      return unless violation
      by_id = Array(value(graph, :states)).to_h { |s| [value(s, :id), value(s, :values)] }
      initial_state = value(graph, :initial_state) || model.initial_state
      source_ref = Pathname.new(model.source_path).relative_path_from(Pathname.new(File.dirname(model.config_path))).to_s
      steps = Array(value(violation, :path)).each_with_index.map do |edge, i|
        label = model.labels.fetch(value(edge, :label_id) - 1)
        action = model.actions.find { |a| a.id == label.action_id }
        {
          index: i + 1, action: label.action_name, args: label.args,
          before: by_id[value(edge, :src)], after: by_id[value(edge, :dst)],
          span: action&.span && { path: source_ref, line: action.span.line, column: action.span.column },
          label_id: label.id, rule_values: value(edge, :step_rule_values)
        }
      end
      # Snapshots are checked against the current graph before replay runs.
      property = model.invariants.find { |p| p.id == value(violation, :property_id) } || model.step_rules.find { |p| p.id == value(violation, :property_id) }
      span = property&.span
      trace = {
        schema_version: 3, engine: plan.engine,
        input: { source: source_ref, config_sha256: Digest::SHA256.file(model.config_path).hexdigest,
                 source_sha256: model.source_sha256 },
        initial_state: initial_state, steps: steps,
        violation: { kind: value(violation, :kind).to_s, property_id: value(violation, :property_id),
                     property_name: value(violation, :property_name), value: false,
                     span: span && { path: source_ref, line: span.line, column: span.column } },
        replay: replay
      }
      write_json(File.join(out_dir, 'trace.json'), trace)
    end

    def jsonable(value)
      case value
      when Hash then value.to_h { |k, v| [k.to_s, jsonable(v)] }
      when Array then value.map { |v| jsonable(v) }
      when Struct then value.to_h.transform_values { |v| jsonable(v) }
      else value
      end
    end

    def engine_record(started)
      { started: started, backend: nil, complete: false, version: nil, counts: nil }
    end

    def engine_fields(graph)
      fields = { complete: value(graph, :complete), version: value(graph, :version), counts: value(graph, :counts),
                 backend: value(graph, :backend) }
      started = value(graph, :started)
      fields[:started] = started unless started.nil?
      fields.delete(:backend) if fields[:backend].nil?
      fields
    end

    def engine_failure(graphs)
      return nil if graphs.values.all? { |g| value(g, :complete) == true }
      diagnostics = diagnostics_for(graphs)
      unknown_codes = %w[timeout budget boundary unknown limit]
      return :error if diagnostics.any? { |d| unknown_codes.none? { |word| d['code'].to_s.include?(word) } }
      :unknown
    end

    def merge_counts(ruby_graph, tlc_graph)
      selected = ruby_graph || tlc_graph
      counts = selected ? value(selected, :counts) : nil
      counts = counts.respond_to?(:to_h) ? counts.to_h : counts
      { states: counts && (counts[:states] || counts['states']), edges: counts && (counts[:edges] || counts['edges']),
        tlc_raw: tlc_graph && ((value(tlc_graph, :counts) || {})[:tlc_raw]) }
    end

    def coverage_for(graphs, model)
      return { complete: false, labels: nil, invariants: nil, step_rules: nil, warnings: [] } unless graphs.values.all? { |g| value(g, :complete) == true }
      graph = graph_of(graphs.values.first)
      states = Array(value(graph, :states))
      edges = Array(value(graph, :edges))
      state_by_id = states.to_h { |s| [value(s, :id), value(s, :values)] }
      label_rows = model.labels.to_h do |label|
        items = edges.select { |e| value(e, :label_id) == label.id }
        name = coverage_label_name(label)
        [name, { parents: items.map { |e| value(e, :src) }.uniq.length,
                 changes: items.count { |e| state_by_id[value(e, :src)] != state_by_id[value(e, :dst)] } }]
      end
      inv_rows = states.each_with_object({}) do |s, out|
        invariant_map(value(s, :invariants), model).each do |id, ok|
          inv = model.invariants.find { |item| item.id.to_s == id }
          row = (out[inv.name] ||= { 'true' => 0, 'false' => 0 })
          row[ok ? 'true' : 'false'] += 1
        end
      end
      rule_rows = {}
      model.step_rules.each do |rule|
        vals = edges.select do |e|
          action = model.actions.find { |a| a.name == value(e, :action_name) }
          action&.id == rule.action_id
        end.map { |e| rule_map(value(e, :step_rule_values), e, model)[rule.id.to_s] }.compact
        rule_rows[rule.name] = { 'applied' => vals.length, 'true' => vals.count(true), 'false' => vals.count(false) }
      end
      warnings = []
      label_rows.each do |name, row|
        warnings << "NO_EFFECT #{name}" if row[:changes].zero?
      end
      model.fields.each do |field|
        reached = states.map { |s| value(s, :values)[field.name] }.uniq
        (field.domain - reached).each { |item| warnings << "UNREACHED_VALUE #{field.name}=#{item}" }
      end
      { complete: true, labels: label_rows, invariants: inv_rows,
        step_rules: rule_rows, warnings: warnings }
    end

    def coverage_label_name(label)
      args = label.args.map { |a| a == true ? 'true' : (a == false ? 'false' : a.to_s) }.join(',')
      label.args.empty? ? label.action_name : "#{label.action_name}(#{args})"
    end

    def diagnostics_for(graphs)
      graphs.values.flat_map { |g| Array(value(g, :diagnostics)) }.map { |d| jsonable(d) }
    end

    def artifact_map(out_dir, model)
      names = %w[manifest.json trace.json diff.json Model.tla Model.cfg map.json ruby.json tlc.json ruby.stdout.log ruby.stderr.log tlc.stdout.log tlc.stderr.log]
      names.select { |n| File.file?(File.join(out_dir, n)) }.to_h { |n| [n, Digest::SHA256.file(File.join(out_dir, n)).hexdigest] }
    end

    def write_engine_logs(out_dir, graphs)
      graphs.each do |name, graph|
        payload = { engine: name, complete: value(graph, :complete), version: value(graph, :version),
                    counts: value(graph, :counts), diagnostics: value(graph, :diagnostics),
                    stdout: value(graph, :stdout), stderr: value(graph, :stderr), graph: graph_of(graph) }
        write_json(File.join(out_dir, "#{name}.json"), jsonable(payload))
        write_text(File.join(out_dir, "#{name}.stdout.log"), value(graph, :stdout).to_s)
        write_text(File.join(out_dir, "#{name}.stderr.log"), value(graph, :stderr).to_s)
      end
    end

    def write_text(path, text)
      File.write(path, text, mode: 'w:UTF-8')
    end

    def output_dir(path)
      path ||= Dir.mktmpdir('tla-rb-')
      abs = File.expand_path(path)
      if File.exist?(abs) && (!File.directory?(abs) || !Dir.empty?(abs))
        raise Invalid, "--out must be a new or empty directory: #{abs}"
      end
      FileUtils.mkdir_p(abs)
      abs
    end

    def write_json(path, object)
      File.write(path, JSON.pretty_generate(jsonable(object)) + "\n", mode: 'w:UTF-8')
    end

    def remaining(timeout, start)
      left = timeout - (@clock.call - start)
      [left, 0].max
    end

    def prism_version
      Prism::VERSION
    rescue NameError
      'unknown'
    end

    def java_version
      IO.popen(['java', '-version'], err: [:child, :out], &:read).lines.first&.strip
    rescue Errno::ENOENT
      nil
    end

    def render(result, format)
      if format == 'json'
        @stdout.puts(JSON.generate(result))
      else
        @stdout.puts("#{result[:status]} (#{result[:engine]}): #{result[:reason]}")
        @stdout.puts("states=#{result.dig(:counts, :states)} edges=#{result.dig(:counts, :edges)} assurance=#{result[:assurance] || 'none'}")
      end
      result[:exit_code]
    end

    def print_failure(command, status, error)
      result = { schema_version: 3, engine: @last_engine, assurance: nil,
                 comparison: @last_engine == 'dual' ? 'incomplete' : (@last_engine ? 'not_requested' : nil), command: command,
                 status: status.to_s, exit_code: EXIT.fetch(status), reason: error.message,
                 scope: nil, engines: { ruby: engine_record(false), tlc: engine_record(false) },
                 counts: { states: nil, edges: nil, tlc_raw: nil, violations: nil }, elapsed_ms: nil, artifacts: {},
                 diagnostics: error.respond_to?(:diagnostics) ? error.diagnostics : [],
                 witness: { kind: 'none', status: 'none', property_id: nil, property_kind: nil, property: nil,
                            shortest: nil, trace_path: nil, steps: nil, labels: nil, states: nil,
                            initial_state: nil, trace: nil },
                 coverage: { complete: false, labels: nil, invariants: nil, step_rules: nil, warnings: [] } }
      (@format == 'json' ? @stdout : @stderr).puts(JSON.generate(result))
      result[:exit_code]
    end

    def usage(code, message)
      @stderr.puts(message)
      code
    end
  end
end

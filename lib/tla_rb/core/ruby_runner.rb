# frozen_string_literal: true

require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

module TlaRb
  module Core
    class RubyRunner
      CHILD = <<~'RUBY'.freeze
        require 'json'
        STDOUT.sync = true
        source, class_name = ARGV
        load source
        klass = Object.const_get(class_name, false)
        STDIN.each_line do |line|
          begin
            request = JSON.parse(line)
            obj = klass.new
            request.fetch('state').each { |key, value| obj.instance_variable_set(key, value) }
            current = request.fetch('state').dup
            result = {}
            steps = request['steps'] || [{ 'action' => request['action'], 'args' => request.fetch('args'), 'rules' => request.fetch('rules') }]
            trace = steps.map do |step|
              parent = current.dup
              obj.public_send(step.fetch('action'), *step.fetch('args')) if step['action']
              rule_values = step.fetch('rules').to_h do |rule|
                args = rule.fetch('before').map { |name| parent.fetch(name) } + step.fetch('args')
                before_rule = request.fetch('fields').to_h { |name| [name, obj.instance_variable_get(name)] }
                value = !!obj.public_send(rule.fetch('method'), *args)
                after_rule = request.fetch('fields').to_h { |name| [name, obj.instance_variable_get(name)] }
                raise 'step rule mutated state' unless before_rule == after_rule
                [rule.fetch('id').to_s, value]
              end
              current = request.fetch('fields').to_h { |name| [name, obj.instance_variable_get(name)] }
              { 'state' => current, 'rules' => rule_values }
            end
            result['state'] = current
            result['extra_fields'] = obj.instance_variables.map(&:to_s) - request.fetch('fields')
            result['invariants'] = request.fetch('invariants').to_h { |name| [name, !!obj.public_send(name)] }
            result['rules'] = trace.last ? trace.last.fetch('rules') : {}
            result['trace'] = trace
            STDOUT.write(JSON.generate(result) + "\n")
          rescue Exception => e
            STDOUT.write(JSON.generate('child_error' => "#{e.class}: #{e.message}") + "\n")
          end
        end
      RUBY

      def initialize(model)
        @model = model
        @program = model.program
      end

      def explore(limits: {}, timeout: 60)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout.to_f
        max_states = limits.fetch(:max_states, limits.fetch('max_states', 10_000)).to_i
        max_edges = limits.fetch(:max_edges, limits.fetch('max_edges', 100_000)).to_i
        max_labels = limits.fetch(:max_labels, limits.fetch('max_labels', 1_000)).to_i
        return empty_graph('max_labels') if @model.labels.length > max_labels
        Dir.mktmpdir('tla-rb-ruby-') do |dir|
          source = File.join(dir, 'snapshot.rb')
          File.binwrite(source, @model.source_bytes)
          worker = Open3.popen3({ 'RUBYOPT' => nil, 'BUNDLE_GEMFILE' => nil, 'RUBYLIB' => nil }, RbConfig.ruby, '-e', CHILD, source, @program.class_name)
          @worker_stdin, @worker_stdout, @worker_stderr, @worker_wait = worker
          states = []; edges = []; violations = []
          keys = {}; parents = {}; parent_edges = {}
          initial = @model.initial_state
          key = state_key(initial)
          keys[key] = 0; parents[0] = nil
          states << StateRecord.new(id: 0, values: initial, invariants: {})
          queue = [0]; complete = true; reason = nil
          until queue.empty?
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
              complete = false; reason = 'timeout'; break
            end
            sid = queue.shift
            record = states[sid]
            begin
              @program.invariants.each { |inv| Interpreter.check_invariant(inv, record.values) }
              observation = invoke(source, state: record.values, action: nil, args: [], rules: [])
              validate_state!(observation.fetch('state'))
              raise 'extra instance variables' unless observation.fetch('extra_fields').empty?
              record.invariants = @program.invariants.map { |inv| [inv.name, observation.fetch('invariants').fetch(inv.name)] }.to_h
              @program.invariants.each do |inv|
                unless record.invariants.fetch(inv.name)
                  violations << Violation.new(kind: :invariant, property_id: inv.id, property_name: inv.name, state: record.values, path: path_to(sid, parent_edges, edges), value: false)
                  break
                end
              end
            rescue StandardError => e
              complete = false; reason = "ruby_error: #{e.class}: #{e.message}"; break
            end
            @model.labels.each do |label|
              if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
                complete = false; reason = 'timeout'; break
              end
              if edges.length >= max_edges
                complete = false; reason = 'max_edges'; break
              end
              action = @program.actions.fetch(label.action_id - 1)
              rules = @program.step_rules.select { |rule| rule.action_id == action.id }.map do |r|
                { 'id' => r.id, 'method' => r.name, 'before' => r.before_ids.map { |fid| @program.fields.fetch(fid - 1).name } }
              end
              begin
                # This pass is a boundary-only monitor. The graph remains grounded in
                # the original Ruby process response below.
                expected_monitor = Interpreter.transition(@program, record.values, action, label.args)
                observation = invoke(source, state: record.values, action: action.name, args: label.args, rules: rules)
                after = observation.fetch('state')
                  validate_state!(after)
                raise 'extra instance variables' unless observation.fetch('extra_fields').empty?
                rule_values = rules.to_h { |r| [r.fetch('id'), observation.fetch('rules').fetch(r.fetch('id').to_s)] }
                @program.step_rules.select { |r| r.action_id == action.id }.each do |rule|
                  Interpreter.check_rule(rule, record.values, label.args, after, fields: @program.fields)
                end
                edge = EdgeRecord.new(src: sid, label_id: label.id, action_name: label.action_name, args: label.args, dst: nil, step_rule_values: rule_values)
                child_key = state_key(after)
                if keys.key?(child_key)
                  edge.dst = keys.fetch(child_key)
                elsif states.length >= max_states
                  complete = false; reason = 'max_states'; break
                else
                  edge.dst = states.length
                  keys[child_key] = edge.dst
                  parents[edge.dst] = sid
                  parent_edges[edge.dst] = edges.length
                  states << StateRecord.new(id: edge.dst, values: after, invariants: {})
                  queue << edge.dst
                end
                edges << edge
                false_rule = @program.step_rules.find { |r| r.action_id == action.id && !rule_values.fetch(r.id) }
                if false_rule
                  violations << Violation.new(kind: :step_rule, property_id: false_rule.id, property_name: false_rule.name, edge: edge, state: after, path: path_to(sid, parent_edges, edges) + [edge], value: false)
                end
              rescue StandardError => e
                complete = false; reason = "ruby_error: #{e.class}: #{e.message}"; break
              end
            end
            break unless complete
          end
          graph = Graph.new(states: states, edges: edges, violations: violations, complete: complete,
                    counts: { states: states.length, edges: edges.length, tlc_raw: nil }, initial_state: initial, reason: reason)
          @last_graph = graph
          graph
        ensure
          if @worker_stdin
            @worker_stdin.close unless @worker_stdin.closed?
            @worker_wait.value
            @worker_stdin = @worker_stdout = @worker_stderr = @worker_wait = nil
          end
        end
      end

      def replay(violation, timeout: 60)
        return { confirmed: false, states: [], property_value: nil, reason: 'no graph available' } unless @last_graph
        monitor_state = @model.initial_state
        steps = violation.path.map do |edge|
          label = @model.labels.fetch(edge.label_id - 1)
          action = @program.actions.fetch(label.action_id - 1)
          monitor_parent = monitor_state
          monitor_after = Interpreter.transition(@program, monitor_parent, action, label.args)
          rules = @program.step_rules.select { |r| r.action_id == action.id }.map do |r|
            { 'id' => r.id, 'method' => r.name, 'before' => r.before_ids.map { |fid| @program.fields.fetch(fid - 1).name } }
          end
          @program.step_rules.select { |r| r.action_id == action.id }.each do |rule|
            Interpreter.check_rule(rule, monitor_parent, label.args, monitor_after, fields: @program.fields)
          end
          monitor_state = monitor_after
          { 'action' => label.action_name, 'args' => label.args, 'rules' => rules, 'expected_state' => @last_graph.states.fetch(edge.dst).values }
        end
        @program.invariants.each { |inv| Interpreter.check_invariant(inv, monitor_state) }
        Dir.mktmpdir('tla-rb-replay-') do |dir|
          source = File.join(dir, 'snapshot.rb'); File.binwrite(source, @model.source_bytes)
          request = { 'state' => @model.initial_state, 'fields' => @program.fields.map(&:name), 'invariants' => @program.invariants.map(&:name), 'steps' => steps }
          begin
            output = run_child(source, request)
            got = output.fetch('trace').map { |x| x.fetch('state') }
            expected = steps.map { |x| x.fetch('expected_state') }
            property = if violation.kind == :invariant
              output.fetch('invariants').fetch(violation.property_name)
            else
              output.fetch('trace').last.fetch('rules').fetch(violation.property_id.to_s)
            end
            confirmed = got == expected && output.fetch('state') == violation.state && property == false
            { confirmed: confirmed, states: got, property_value: property, reason: confirmed ? nil : 'replay mismatch' }
          rescue StandardError => e
            { confirmed: false, states: [], property_value: nil, reason: "#{e.class}: #{e.message}" }
          end
        end
      end

      private
      def invoke(source, state:, action:, args:, rules:)
        request = {
          'state' => state, 'fields' => @program.fields.map(&:name), 'action' => action, 'args' => args,
          'invariants' => @program.invariants.map(&:name), 'rules' => rules
        }
        run_child(source, request)
      end
      def run_child(source, request)
        if @worker_stdin
          @worker_stdin.write(JSON.generate(request) + "\n")
          @worker_stdin.flush
          line = @worker_stdout.gets or raise 'Ruby worker exited without a response'
          value = JSON.parse(line)
          raise value.fetch('child_error') if value.key?('child_error')
          return value
        end
        Open3.popen3({ 'RUBYOPT' => nil, 'BUNDLE_GEMFILE' => nil, 'RUBYLIB' => nil }, RbConfig.ruby, '-e', CHILD, source, @program.class_name) do |stdin, stdout, stderr, wait|
          stdin.write(JSON.generate(request) + "\n"); stdin.close
          line = stdout.gets
          error_output = stderr.read
          raise "child Ruby failed (#{wait.value.exitstatus}): #{error_output}" unless wait.value.success?
          value = JSON.parse(line || '')
          raise value.fetch('child_error') if value.key?('child_error')
          value
        end
      end
      def validate_state!(state)
        @program.fields.each do |field|
          value = state.fetch(field.name)
          raise "state type changed for #{field.name}" unless (field.type == :boolean && (value == true || value == false)) || (field.type == :integer && value.is_a?(Integer))
          raise "state value out of range for #{field.name}" if value.is_a?(Integer) && !value.between?(DOMAIN_MIN, DOMAIN_MAX)
          raise "state value outside declared domain for #{field.name}" unless field.domain.include?(value)
        end
      end
      def state_key(state)
        @program.fields.map { |f| state.fetch(f.name) }.freeze
      end
      def path_to(sid, parent_edges, edges)
        return [] if sid.zero?
        result = []; cursor = sid
        while cursor != 0
          ei = parent_edges.fetch(cursor)
          edge = edges.fetch(ei)
          result.unshift(edge)
          cursor = edge.src
        end
        result
      end
      def empty_graph(reason)
        Graph.new(states: [], edges: [], violations: [], complete: false, counts: { states: 0, edges: 0, tlc_raw: nil }, initial_state: nil, reason: reason)
      end
    end
  end
end

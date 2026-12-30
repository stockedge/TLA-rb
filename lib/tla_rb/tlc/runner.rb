# frozen_string_literal: true

require 'open3'
require 'fileutils'

module TlaRb
  module Tlc
    class Runner
      RunResult = Struct.new(:graph, :started, :complete, :version, :diagnostics, :stdout, :stderr, :counts, keyword_init: true)

      def initialize(jar_path: ENV['TLA_RB_TLC_JAR'], java: 'java', emitter: Emitter.new, dump_reader: DumpReader.new)
        @jar_path = jar_path
        @java = java
        @emitter = emitter
        @dump_reader = dump_reader
      end

      def emit(model:, out_dir:)
        @emitter.emit(model: model, out_dir: out_dir)
      end

      def run(model:, work_dir:, timeout:, limits: {})
        unless @jar_path && File.file?(@jar_path)
          return failure('tlc_jar_missing', 'TLC jar not found; set TLA_RB_TLC_JAR', started: false)
        end
        unless java_available?
          return failure('java_missing', 'Java runtime not found', started: false)
        end
        FileUtils.mkdir_p(work_dir)
        artifact = emit(model: model, out_dir: work_dir)
        dump_path = File.join(work_dir, 'reached.dump')
        argv = [@java, '-cp', @jar_path, 'tlc2.TLC', '-workers', '1', '-dump', dump_path, '-config', File.basename(artifact.cfg_path), File.basename(artifact.tla_path)]
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        stdout = +''
        stderr = +''
        status = nil
        Open3.popen3(*argv, chdir: work_dir) do |stdin, out, err, wait_thr|
          stdin.close
          out_reader = Thread.new { out.read rescue '' }
          err_reader = Thread.new { err.read rescue '' }
          remaining = timeout.to_f - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at)
          if remaining <= 0 || !wait_thr.join(remaining)
            terminate(wait_thr.pid)
            wait_thr.join
            stdout = out_reader.value rescue ''
            stderr = err_reader.value rescue ''
            return failure('tlc_timeout', 'TLC timed out', started: true, stdout: stdout, stderr: stderr)
          end
          status = wait_thr.value
          stdout = out_reader.value
          stderr = err_reader.value
        end
        version = stdout[/^TLC2 Version\s+([^\r\n]+)/, 1]
        complete = stdout.include?('Model checking completed. No error has been found.')
        unless status&.success? && complete
          return failure('tlc_incomplete', 'TLC did not complete successfully', started: true, stdout: stdout, stderr: stderr, version: version)
        end
        dump = @dump_reader.parse(path: dump_path, model: model)
        distinct = stdout[/([\d,]+) distinct states? found/, 1]&.delete(',')&.to_i
        unless distinct && distinct == dump.raw_count
          return failure('tlc_dump_incomplete', "dump record count #{dump.raw_count} does not match TLC distinct count #{distinct.inspect}", started: true, stdout: stdout, stderr: stderr, version: version)
        end
        if limits[:max_states] && dump.states.length > limits[:max_states]
          return failure('tlc_state_limit', "TLC reached #{dump.states.length} projected states (limit #{limits[:max_states]})", started: true, stdout: stdout, stderr: stderr, version: version)
        end
        if limits[:max_edges] && dump.edges.length > limits[:max_edges]
          return failure('tlc_edge_limit', "TLC reached #{dump.edges.length} labeled edges (limit #{limits[:max_edges]})", started: true, stdout: stdout, stderr: stderr, version: version)
        end
        graph = to_graph(dump, model)
        RunResult.new(graph: graph, started: true, complete: true, version: version, diagnostics: [], stdout: stdout,
                      stderr: stderr, counts: graph.counts)
      rescue DumpError => e
        code = e.is_a?(BoundaryError) ? 'tlc_boundary_unknown' : 'tlc_dump_invalid'
        failure(code, e.message, started: true, stdout: stdout, stderr: stderr, version: version)
      rescue Errno::ENOENT => e
        failure('tlc_start_failed', e.message, started: false)
      end

      private

      def to_graph(dump, model)
        states = dump.states.each_with_index.map do |state, i|
          TlaRb::Core::StateRecord.new(id: i, values: state.values, invariants: state.invariants)
        end
        state_id = states.to_h do |state|
          key = model.fields.map { |field| state.values.fetch(field.name) }
          [key, state.id]
        end
        state_values = states.to_h { |state| [state.id, state.values] }
        edges = dump.edges.map do |edge|
          src_key = model.fields.map { |field| edge.src.fetch(field.name) }
          dst_key = model.fields.map { |field| edge.dst.fetch(field.name) }
          TlaRb::Core::EdgeRecord.new(src: state_id.fetch(src_key), label_id: edge.label_id, action_name: edge.action_name,
                                      args: edge.args, dst: state_id.fetch(dst_key), step_rule_values: edge.step_rule_values)
        end
        initial = model.initial_state
        violations = []
        states.each do |state|
          state.invariants.each_with_index do |ok, index|
            next if ok
            violations << TlaRb::Core::Violation.new(kind: :invariant, property_id: model.invariants[index].id,
                                                     property_name: model.invariants[index].name, state: state.values,
                                                     edge: nil, path: [], value: false)
          end
        end
        edges.each do |edge|
          edge.step_rule_values.each_with_index do |ok, index|
            next if ok
            rule = model.step_rules.select { |r| r.action_id == model.labels.find { |l| l.id == edge.label_id }.action_id }[index]
            next unless rule
            violations << TlaRb::Core::Violation.new(kind: :step_rule, property_id: rule.id, property_name: rule.name,
                                                     state: state_values.fetch(edge.dst), edge: edge, path: [], value: false)
          end
        end
        TlaRb::Core::Graph.new(states: states, edges: edges, violations: violations, complete: true,
                               counts: { states: states.length, edges: edges.length, tlc_raw: dump.raw_count },
                               initial_state: initial, reason: nil)
      end

      def java_available?
        _out, _err, status = Open3.capture3(@java, '-version')
        status.success?
      rescue Errno::ENOENT
        false
      end

      def terminate(pid)
        begin
          Process.kill('TERM', pid)
          sleep 0.1
          Process.kill('KILL', pid)
        rescue Errno::EINVAL
          Process.kill('KILL', pid)
        end
      rescue Errno::ESRCH, Errno::ECHILD, Errno::EINVAL
        nil
      end

      def failure(code, message, started:, stdout: '', stderr: '', version: nil)
        RunResult.new(graph: nil, started: started, complete: false, version: version,
                      diagnostics: [{ code: code, message: message }], stdout: stdout, stderr: stderr, counts: {})
      end
    end
  end
end

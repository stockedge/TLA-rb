# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'stringio'
require 'tmpdir'
require 'fileutils'
require_relative '../lib/tla_rb'

class StepContractTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  FIX = File.join(ROOT, 'test', 'fixtures', 'regression', 'stock_fixed.json')

  Graph = TlaRb::Core::Graph
  State = TlaRb::Core::StateRecord
  Edge = TlaRb::Core::EdgeRecord
  Violation = TlaRb::Core::Violation

  def setup
    @tmp = Dir.mktmpdir('tla-rb-step-contract-')
  end

  def teardown
    FileUtils.remove_entry(@tmp) if @tmp && File.exist?(@tmp)
  end

  def model
    TlaRb::Core.load(FIX)
  end

  def candidate_graph(m, complete: false)
    states = [
      State.new(id: 0, values: m.initial_state, invariants: { 'nonnegative?' => true }),
      State.new(id: 1, values: { '@left' => 1 }, invariants: { 'nonnegative?' => false })
    ]
    edge = Edge.new(src: 0, label_id: 1, action_name: 'take', args: [1], dst: 1, step_rule_values: {})
    violation = Violation.new(kind: :invariant, property_id: 1, property_name: 'nonnegative?',
                              edge: nil, state: states.last.values, path: [edge], value: false)
    Graph.new(states: states, edges: [edge], violations: [violation], complete: complete,
              counts: { states: 2, edges: 1, tlc_raw: nil }, initial_state: m.initial_state, reason: 'max_states')
  end

  def test_s07_incomplete_exploration_can_retain_confirmed_candidate
    m = model
    graph = candidate_graph(m)
    runner = Object.new
    runner.define_singleton_method(:explore) { |limits:, timeout:| graph }
    runner.define_singleton_method(:replay) { |violation, timeout:| { confirmed: true, states: [m.initial_state, violation.state], property_value: false } }
    result = run_check(m, runner, clock: -> { 0 }, out: File.join(@tmp, 's07'))
    assert_equal 'unknown', result.fetch('status')
    assert_equal 'confirmed', result.dig('witness', 'kind')
    assert_nil result.dig('witness', 'shortest')
    assert_equal false, result.dig('engines', 'ruby', 'complete')
  end

  def test_s08_expired_deadline_does_not_start_replay
    m = model
    graph = candidate_graph(m)
    replay_calls = 0
    runner = Object.new
    runner.define_singleton_method(:explore) { |limits:, timeout:| graph }
    runner.define_singleton_method(:replay) { |violation, timeout:| replay_calls += 1; raise 'replay must not start' }
    ticks = [0, 61]
    result = run_check(m, runner, clock: -> { ticks.shift || 61 }, out: File.join(@tmp, 's08'))
    assert_equal 0, replay_calls
    assert_equal 'unknown', result.fetch('status')
    assert_equal 'candidate', result.dig('witness', 'kind')
    assert_nil result.dig('witness', 'shortest')
  end

  def test_s10_replay_ignores_display_path_and_rejects_unregistered_input_before_runner
    m = model
    graph = candidate_graph(m, complete: true)
    replay_calls = 0
    runner = Object.new
    runner.define_singleton_method(:explore) { |limits:, timeout:| graph }
    runner.define_singleton_method(:replay) { |violation, timeout:| replay_calls += 1; { confirmed: true, states: [m.initial_state, violation.state], property_value: false } }
    config_hash = Digest::SHA256.file(m.config_path).hexdigest
    trace = {
      'schema_version' => 3,
      'input' => { 'source_sha256' => m.source_sha256, 'config_sha256' => config_hash },
      'initial_state' => m.initial_state,
      'steps' => [{ 'action' => 'take', 'args' => [1], 'before' => m.initial_state, 'after' => { '@left' => 1 },
                   'span' => { 'path' => 'untrusted-display-path.rb' } }],
      'violation' => { 'kind' => 'invariant', 'property_id' => 1 }
    }
    trace_path = File.join(@tmp, 'trace.json')
    File.write(trace_path, JSON.generate(trace))
    stdout = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new, ruby_runner_factory: ->(_model) { runner })
    code = cli.run(['replay', trace_path, '--config', m.config_path, '--format', 'json'])
    assert_equal 0, code
    assert_equal 1, replay_calls
    assert_equal true, JSON.parse(stdout.string).fetch('confirmed')

    trace['steps'][0]['args'] = [99]
    File.write(trace_path, JSON.generate(trace))
    stdout = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new, ruby_runner_factory: ->(_model) { raise 'runner must not start' })
    code = cli.run(['replay', trace_path, '--config', m.config_path, '--format', 'json'])
    assert_equal 2, code
    assert_equal 'invalid', JSON.parse(stdout.string).fetch('status')
  end

  def test_s11_dump_record_order_is_ignored_and_missing_complete_record_is_error
    m = model
    blocks = [dump_record(2, 2, 0, 1)]
    record_index = 2
    [2, 1, 0].each do |src|
      [1, 2].each do |label|
        arg = m.labels.fetch(label - 1).args.first
        dst = src >= arg ? src - arg : src
        blocks << dump_record(dst, src, label, record_index)
        record_index += 1
      end
    end
    reader = TlaRb::Tlc::DumpReader.new
    normal = reader.parse_text(blocks.join("\n"), model: m)
    reordered = reader.parse_text(blocks.reverse.join("\n"), model: m)
    assert_equal 7, normal.raw_count
    assert_equal canonical_dump(normal), canonical_dump(reordered)

    jar = ENV['TLA_RB_TLC_JAR']
    skip 'TLA_RB_TLC_JAR not set; truncated completed dump requires the pinned TLC jar' unless jar && File.file?(jar)
    shortened_reader = Object.new
    shortened_reader.define_singleton_method(:parse) do |path:, model:|
      result = TlaRb::Tlc::DumpReader.new.parse(path: path, model: model)
      result.raw_count -= 1
      result
    end
    Dir.mktmpdir('tla-rb-s11-') do |dir|
      result = TlaRb::Tlc::Runner.new(jar_path: jar, dump_reader: shortened_reader)
                                    .run(model: m, work_dir: File.join(dir, 'run'), timeout: 90)
      refute result.complete
      assert_equal 'tlc_dump_incomplete', result.diagnostics.first[:code]
    end
  end

  private

  def run_check(m, runner, clock:, out:)
    stdout = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new, clock: clock,
                         ruby_runner_factory: ->(_model) { runner })
    code = cli.run(['check', m.config_path, '--engine', 'ruby', '--out', out, '--format', 'json'])
    assert_equal 4, code
    JSON.parse(stdout.string)
  end

  def dump_record(value, src, tag, record_index)
    <<~DUMP
      State #{record_index}:
      /\\ bad = FALSE
      /\\ v1 = #{value}
      /\\ src = <<#{src}>>
      /\\ inv = <<TRUE>>
      /\\ rules = <<>>
      /\\ tag = #{tag}
    DUMP
  end

  def canonical_dump(result)
    states = result.states.map(&:values).sort_by { |state| JSON.generate(state) }
    edges = result.edges.map { |e| [e.src, e.label_id, e.action_name, e.args, e.dst, e.step_rule_values] }
                       .sort_by { |edge| JSON.generate(edge) }
    [states, edges]
  end
end

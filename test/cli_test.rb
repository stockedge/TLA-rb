# frozen_string_literal: true

require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require 'fileutils'
require_relative '../lib/tla_rb'

class TlaRbCliTest < Minitest::Test
  Graph = Struct.new(:states, :edges, :violations, :complete, :counts, :version, :diagnostics, :backend, :started, :initial_state, keyword_init: true)

  def setup
    @tmp = Dir.mktmpdir('tla-rb-cli-test-')
    File.write(File.join(@tmp, 'stock.rb'), <<~RUBY)
      class Stock
        def initialize
          @left = 1
        end
        def take(n)
          @left = @left - n
        end
        def safe?
          @left >= 0
        end
      end
    RUBY
    File.write(File.join(@tmp, 'stock.tla.json'), JSON.generate(
      version: 1, source: 'stock.rb', class: 'Stock', state: { '@left' => [0, 1] },
      actions: { 'take' => { 'n' => [1] } }, invariants: ['safe?']
    ))
  end

  def teardown
    FileUtils.remove_entry(@tmp)
  end

  def test_plan_is_immutable_and_rejects_unknown_engines
    plan = TlaRb::ExecutionPlan.new('ruby')
    assert_equal 'ruby', plan.engine
    assert plan.frozen?
    assert_raises(TlaRb::Invalid) { TlaRb::ExecutionPlan.new('auto') }
  end

  def test_ruby_plan_never_constructs_tlc_runner
    graph = Graph.new(states: [{ id: 1, values: { '@left' => 1 }, invariants: { 'safe?' => true } }], edges: [], violations: [], complete: true,
                      counts: { states: 1, edges: 0, tlc_raw: nil }, version: 'test', diagnostics: [], initial_state: { '@left' => 1 })
    ruby_calls = 0
    tlc_calls = 0
    stdout = StringIO.new
    stderr = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: stderr,
      ruby_runner_factory: ->(_model) { ruby_calls += 1; Object.new.tap { |runner| runner.define_singleton_method(:explore) { |limits:, timeout:| graph } } },
      tlc_runner_factory: -> { tlc_calls += 1; raise 'TLC must stay lazy in ruby plan' })
    code = cli.run(['check', File.join(@tmp, 'stock.tla.json'), '--engine', 'ruby', '--out', File.join(@tmp, 'result'), '--format', 'json'])
    result = JSON.parse(stdout.string)
    assert_equal 0, code, stderr.string + stdout.string
    assert_equal 1, ruby_calls
    assert_equal 0, tlc_calls
    assert_equal 'ruby', result.fetch('engine')
    assert_equal 'not_requested', result.fetch('comparison')
    assert_equal 'ruby_verified', result.fetch('assurance')
    assert_equal 'pass', result.fetch('status')
    assert_empty stderr.string
  end

  def test_tlc_plan_does_not_construct_ruby_runner
    graph = Graph.new(states: [{ id: 1, values: { '@left' => 1 }, invariants: { 'safe?' => true } }], edges: [], violations: [], complete: true,
                      counts: { states: 1, edges: 0, tlc_raw: 1 }, version: 'TLC test', diagnostics: [], started: true,
                      backend: 'stla', initial_state: { '@left' => 1 })
    ruby_calls = 0
    tlc_calls = 0
    stdout = StringIO.new
    stderr = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: stderr,
      ruby_runner_factory: ->(_model) { ruby_calls += 1; raise 'Ruby must stay lazy in tlc plan' },
      tlc_runner_factory: -> { tlc_calls += 1; Object.new.tap do |runner|
        runner.define_singleton_method(:backend_info) { { backend: 'stla', executable: '/tmp/stla', version: 'sTLA+ test', java_required: false } }
        runner.define_singleton_method(:run) { |model:, work_dir:, timeout:, limits:| graph }
      end })
    code = cli.run(['check', File.join(@tmp, 'stock.tla.json'), '--engine', 'tlc', '--out', File.join(@tmp, 'tlc-result'), '--format', 'json'])
    assert_equal 0, code, stderr.string + stdout.string
    assert_equal 0, ruby_calls
    assert_equal 1, tlc_calls
    result = JSON.parse(stdout.string)
    assert_equal 'stla', result.dig('engines', 'tlc', 'backend')
    manifest = JSON.parse(File.read(File.join(@tmp, 'tlc-result', 'manifest.json')))
    assert_equal 'stla', manifest.fetch('backend')
    assert_nil manifest.fetch('java_version')
    assert_nil manifest.fetch('tlc_jar_sha256')
  end

  def test_doctor_reports_native_backend_without_java
    stdout = StringIO.new
    runner = Object.new
    runner.define_singleton_method(:backend_info) do
      { backend: 'stla', executable: '/tmp/stla', version: 'sTLA+ Release 1.30.0', java_required: false }
    end
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new, tlc_runner_factory: -> { runner })
    code = cli.run(['doctor', '--format', 'json'])
    info = JSON.parse(stdout.string).fetch('dependencies')
    assert_equal 0, code
    assert_equal 'stla', info.fetch('backend')
    assert_equal 'sTLA+ Release 1.30.0', info.fetch('backend_version')
    assert_equal false, info.fetch('java_required')
    assert_nil info.fetch('java')
    assert_equal true, info.dig('ready', 'tlc')
    assert_equal 'ready', JSON.parse(stdout.string).fetch('status')
  end

  def test_doctor_marks_invalid_backend_not_ready
    stdout = StringIO.new
    runner = Object.new
    runner.define_singleton_method(:backend_info) do
      { backend: 'stla', executable: 'relative/stla', version: nil, java_required: false, ready: false }
    end
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new, tlc_runner_factory: -> { runner })
    code = cli.run(['doctor', '--format', 'json'])
    result = JSON.parse(stdout.string)
    assert_equal 0, code
    assert_equal 'not_ready', result.fetch('status')
    assert_equal false, result.dig('dependencies', 'ready', 'tlc')
  end

  def test_complete_graph_without_observed_initial_state_is_rejected
    graph = Graph.new(states: [{ id: 1, values: { '@left' => 1 }, invariants: { 'safe?' => true } }], edges: [],
                      violations: [], complete: true, counts: { states: 1, edges: 0, tlc_raw: nil },
                      version: 'test', diagnostics: [], initial_state: nil)
    stdout = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new,
      ruby_runner_factory: ->(_model) { Object.new.tap { |runner| runner.define_singleton_method(:explore) { |limits:, timeout:| graph } } })
    code = cli.run(['check', File.join(@tmp, 'stock.tla.json'), '--engine', 'ruby', '--out', File.join(@tmp, 'missing-initial'), '--format', 'json'])
    result = JSON.parse(stdout.string)
    assert_equal 5, code, stdout.string
    assert_equal 'mismatch', result.fetch('status')
    assert_includes result.fetch('diagnostics').map { |item| item.fetch('code') }, 'initial_state_mismatch'
    assert_nil result.dig('witness', 'shortest')
  end

  def test_dual_graphs_with_different_initial_states_report_mismatch
    ruby_graph = Graph.new(states: [{ id: 0, values: { '@left' => 1 }, invariants: { 'safe?' => true } }],
      edges: [], violations: [], complete: true, counts: { states: 1, edges: 0 }, initial_state: { '@left' => 1 })
    tlc_graph = Graph.new(states: [{ id: 0, values: { '@left' => 0 }, invariants: { 'safe?' => true } }],
      edges: [], violations: [], complete: true, counts: { states: 1, edges: 0 }, initial_state: { '@left' => 0 },
      started: true, backend: 'tlc')
    stdout = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new,
      ruby_runner_factory: ->(_model) { Object.new.tap { |runner| runner.define_singleton_method(:explore) { |limits:, timeout:| ruby_graph } } },
      tlc_runner_factory: -> { Object.new.tap do |runner|
        runner.define_singleton_method(:backend_info) { { backend: 'tlc', executable: 'java', java_required: true } }
        runner.define_singleton_method(:run) { |model:, work_dir:, timeout:, limits:| tlc_graph }
      end })
    code = cli.run(['check', File.join(@tmp, 'stock.tla.json'), '--engine', 'dual', '--out', File.join(@tmp, 'different-initials'), '--format', 'json'])
    result = JSON.parse(stdout.string)
    assert_equal 5, code
    assert_equal 'mismatched', result.fetch('comparison')
    assert_equal 'mismatch', result.fetch('status')
    assert_includes result.fetch('diagnostics').map { |item| item.fetch('code') }, 'initial_state_mismatch'
  end

  def test_non_applicable_step_rule_value_is_rejected
    source_path = File.join(@tmp, 'multi.rb')
    config_path = File.join(@tmp, 'multi.json')
    File.write(source_path, <<~RUBY)
      class Multi
        def initialize; @left = 1; end
        def take(n); @left = @left - n; end
        def noop; @left = @left; end
        def safe?; @left >= 0; end
        def allowed_take?(n); true; end
        def allowed_noop?; true; end
      end
    RUBY
    File.write(config_path, JSON.generate(version: 1, source: 'multi.rb', class: 'Multi',
      state: { '@left' => [0, 1] }, actions: { take: { n: [1] }, noop: {} }, invariants: ['safe?'],
      step_rules: [{ method: 'allowed_take?', action: 'take', before: [] },
                   { method: 'allowed_noop?', action: 'noop', before: [] }]))
    graph = Graph.new(states: [
      { id: 0, values: { '@left' => 1 }, invariants: { 'safe?' => true } },
      { id: 1, values: { '@left' => 0 }, invariants: { 'safe?' => true } }
    ], edges: [{ src: 0, dst: 1, label_id: 1, action_name: 'take', args: [1], step_rule_values: [true, true] }],
      violations: [], complete: true, counts: { states: 2, edges: 1 }, initial_state: { '@left' => 1 })
    stdout = StringIO.new
    runner = Object.new
    runner.define_singleton_method(:backend_info) { { backend: 'tlc', executable: 'java', java_required: true } }
    runner.define_singleton_method(:run) { |model:, work_dir:, timeout:, limits:| graph }
    cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new, tlc_runner_factory: -> { runner })
    code = cli.run(['check', config_path, '--engine', 'tlc', '--out', File.join(@tmp, 'bad-rule-vector'), '--format', 'json'])
    result = JSON.parse(stdout.string)
    assert_equal 5, code, stdout.string
    assert_equal 'mismatch', result.fetch('status')
    assert_includes result.fetch('diagnostics').map { |item| item.fetch('code') }, 'step_rule_observation_mismatch'
  end
end

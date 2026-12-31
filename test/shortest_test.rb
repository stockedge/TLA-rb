# frozen_string_literal: true

require 'json'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'fileutils'
require 'rbconfig'

class ShortestTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  RUBY = ENV.fetch('RUBY34', RbConfig.ruby)
  JAR = ENV.fetch('TLA_RB_TLC_JAR', File.expand_path('../../work/tla2tools.jar', ROOT))
  STLA = ENV['TLA_RB_STLA_BIN']
  ENGINES = %w[ruby tlc dual].freeze

  def setup
    @tmp = Dir.mktmpdir('tla-rb-shortest-')
  end

  def teardown
    FileUtils.remove_entry(@tmp) if @tmp && File.exist?(@tmp)
  end

  def test_both_branch_input_orders_select_one_step_move_two
    source = <<~RUBY
      class Branch
        def initialize; @x = 0; end
        def move(n)
          if @x == 0
            @x = n
          else
            if @x == 1
              @x = 3
            end
          end
        end
        def safe?; @x < 2; end
        def allowed?(n); @x < 3; end
      end
    RUBY
    [ [1, 2], [2, 1] ].each do |values|
      config = model('Branch', source, state: { '@x' => [0, 1, 2, 3] },
                     actions: { move: { n: values } }, invariants: ['safe?'],
                     step_rules: [{ method: 'allowed?', action: 'move', before: [] }])
      ENGINES.each do |engine|
        result = check(config, engine)
        assert_violation(result, engine, 1)
        assert_equal ['move(2)'], trace_labels(result), "input order #{values.inspect}, engine #{engine}"
      end
    end
  end

  def test_same_depth_violations_follow_declared_label_order
    source = <<~RUBY
      class Tie
        def initialize; @x = 0; end
        def alpha; @x = 2; end
        def beta; @x = 3; end
        def safe?; @x < 2; end
      end
    RUBY
    config = model('Tie', source, state: { '@x' => [0, 2, 3] },
                   actions: { beta: {}, alpha: {} }, invariants: ['safe?'])
    ENGINES.each do |engine|
      result = check(config, engine)
      assert_violation(result, engine, 1)
      assert_equal ['alpha'], trace_labels(result), engine
    end
  end

  def test_invariant_violation_precedes_step_rule_on_same_edge
    source = <<~RUBY
      class Priority
        def initialize; @x = 0; end
        def break_it; @x = 1; end
        def safe?; @x == 0; end
        def allowed?; false; end
      end
    RUBY
    config = model('Priority', source, state: { '@x' => [0, 1] }, actions: { break_it: {} },
                   invariants: ['safe?'], step_rules: [{ method: 'allowed?', action: 'break_it', before: [] }])
    ENGINES.each do |engine|
      result = check(config, engine)
      assert_violation(result, engine, 1)
      assert_equal 'invariant', result.dig('witness', 'property_kind'), engine
      assert_equal ['break_it'], trace_labels(result), engine
    end
  end

  def test_initial_violation_has_zero_step_trace
    config_path = File.join(ROOT, 'test', 'fixtures', 'regression', 'initial_violation.json')
    ENGINES.each do |engine|
      result = check(config_path, engine)
      assert_violation(result, engine, 0)
      assert_equal [], trace_labels(result), engine
    end
  end

  def test_step_rule_violation_is_found_on_edge_to_previously_visited_state
    source = <<~RUBY
      class VisitedEdge
        def initialize; @x = 0; end
        def choose(n); @x = 1; end
        def safe?; true; end
        def allowed?(n); n == 1; end
      end
    RUBY
    config = model('VisitedEdge', source, state: { '@x' => [0, 1] },
                   actions: { choose: { n: [1, 2] } }, invariants: ['safe?'],
                   step_rules: [{ method: 'allowed?', action: 'choose', before: [] }])
    ENGINES.each do |engine|
      result = check(config, engine)
      assert_violation(result, engine, 1)
      assert_equal 'step_rule', result.dig('witness', 'property_kind'), engine
      assert_equal ['choose(2)'], trace_labels(result), engine
    end
  end

  def test_same_depth_parameter_label_step_rule_violation_precedes_later_invariant_violation
    source = <<~RUBY
      class MixedTie
        def initialize; @x = 0; end
        def choose(n); @x = n; end
        def safe?; @x < 2; end
        def allowed?(n); n == 2; end
      end
    RUBY
    config = model('MixedTie', source, state: { '@x' => [0, 1, 2] },
                   actions: { choose: { n: [1, 2] } }, invariants: ['safe?'],
                   step_rules: [{ method: 'allowed?', action: 'choose', before: [] }])
    ENGINES.each do |engine|
      result = check(config, engine)
      assert_violation(result, engine, 1)
      assert_equal 'step_rule', result.dig('witness', 'property_kind'), engine
      assert_equal ['choose(1)'], trace_labels(result), engine
    end
  end

  def test_same_depth_action_label_step_rule_violation_precedes_later_invariant_violation
    source = <<~RUBY
      class MixedActionTie
        def initialize; @x = 0; end
        def alpha; @x = 1; end
        def beta; @x = 2; end
        def safe?; @x < 2; end
        def alpha_allowed?; false; end
        def beta_allowed?; true; end
      end
    RUBY
    config = model('MixedActionTie', source, state: { '@x' => [0, 1, 2] },
                   actions: { beta: {}, alpha: {} }, invariants: ['safe?'],
                   step_rules: [{ method: 'alpha_allowed?', action: 'alpha', before: [] },
                                { method: 'beta_allowed?', action: 'beta', before: [] }])
    ENGINES.each do |engine|
      result = check(config, engine)
      assert_violation(result, engine, 1)
      assert_equal 'step_rule', result.dig('witness', 'property_kind'), engine
      assert_equal ['alpha'], trace_labels(result), engine
    end
  end

  def test_self_loop_step_rule_violation_from_initial_state_is_preserved
    source = <<~RUBY
      class LoopRule
        def initialize; @x = 0; end
        def stay; @x = 0; end
        def safe?; true; end
        def allowed?; false; end
      end
    RUBY
    config = model('LoopRule', source, state: { '@x' => [0] }, actions: { stay: {} },
                   invariants: ['safe?'], step_rules: [{ method: 'allowed?', action: 'stay', before: [] }])
    ENGINES.each do |engine|
      result = check(config, engine)
      assert_violation(result, engine, 1)
      assert_equal 'step_rule', result.dig('witness', 'property_kind'), engine
      assert_equal ['stay'], trace_labels(result), engine
    end
  end

  private

  def model(klass, source, state:, actions:, invariants:, step_rules: [])
    source_path = File.join(@tmp, "#{klass.downcase}.rb")
    config_path = File.join(@tmp, "#{klass.downcase}.json")
    File.write(source_path, source)
    File.write(config_path, JSON.generate(version: 1, source: File.basename(source_path), class: klass,
                                          state: state, actions: actions, invariants: invariants, step_rules: step_rules))
    config_path
  end

  def check(config_path, engine)
    out = File.join(@tmp, "out-#{engine}-#{rand(1_000_000)}")
    env = { 'TLA_RB_TLC_JAR' => File.file?(JAR) ? JAR : nil,
            'TLA_RB_STLA_BIN' => STLA && File.file?(STLA) ? STLA : nil,
            'RUBYOPT' => nil }
    stdout, stderr, process = Open3.capture3(env, RUBY, File.join(ROOT, 'exe', 'tla-rb'), 'check', config_path,
                                             '--engine', engine, '--out', out, '--format', 'json')
    assert_includes [0, 1], process.exitstatus, "#{engine}: #{stderr}\n#{stdout}"
    result = JSON.parse(stdout)
    result['_trace'] = JSON.parse(File.binread(File.join(out, 'trace.json'))) if File.file?(File.join(out, 'trace.json'))
    result
  end

  def assert_violation(result, engine, steps)
    assert_equal 'violation', result['status'], engine
    assert_equal steps, result.dig('witness', 'steps'), engine
    assert_equal true, result.dig('witness', 'shortest'), engine
    assert_equal 'matched', result['comparison'] if engine == 'dual'
  end

  def trace_labels(result)
    result.fetch('_trace').fetch('steps').map do |step|
      args = step.fetch('args')
      "#{step.fetch('action')}#{args.empty? ? '' : "(#{args.join(',')})"}"
    end
  end
end

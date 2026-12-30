# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../lib/tla_rb'

class CoreTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)

  def model
    TlaRb::Core.load(File.join(ROOT, 'examples/stock.tla.json'))
  end

  def test_loads_typed_stock_and_enumerates_labels
    m = model
    assert_equal({ '@left' => 2 }, m.initial_state)
    assert_equal [1, 2], m.labels.map(&:id)
    assert_equal [[1], [2]], m.labels.map(&:args)
    assert_equal :integer, m.fields.first.type
    assert_equal :boolean, m.invariants.first.expr.type
  end

  def test_interpreter_preserves_conditional_and_sequential_assignment
    m = model
    action = m.actions.first
    assert_equal({ '@left' => 0 }, TlaRb::Core::Interpreter.transition(m.program, { '@left' => 2 }, action, [2]))
    assert_equal({ '@left' => -1 }, TlaRb::Core::Interpreter.transition(m.program, { '@left' => 1 }, action, [2]))
    assert_equal({ '@left' => 0 }, TlaRb::Core::Interpreter.transition(m.program, { '@left' => 0 }, action, [2]))
  end

  def test_rejects_unsupported_method_call_before_execution
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'bad.rb'), "class Bad\n def initialize; @x = 0; end\n def go; @x = puts(1); end\n def ok?; true; end\nend\n")
      File.write(File.join(dir, 'bad.json'), JSON.generate(version: 1, source: 'bad.rb', class: 'Bad', state: { '@x' => [0] }, actions: { go: {} }, invariants: ['ok?']))
      error = assert_raises(TlaRb::Unsupported) { TlaRb::Core.load(File.join(dir, 'bad.json')) }
      assert_equal 'call', error.diagnostics.first[:code]
    end
  end

  def test_rejects_duplicate_json_keys
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'dup.json'), '{"version":1,"version":1}')
      error = assert_raises(TlaRb::Invalid) { TlaRb::Core.load(File.join(dir, 'dup.json')) }
      assert_equal 'duplicate_key', error.diagnostics.first[:code]
      assert_equal 1, error.diagnostics.first[:line]
      assert_operator error.diagnostics.first[:column], :>, 0
    end
  end

  def test_ruby_runner_returns_closed_graph_and_shortest_counterexample
    graph = TlaRb::Core::RubyRunner.new(model).explore(timeout: 60)
    assert graph.complete, graph.reason
    assert_equal 4, graph.counts[:states]
    assert_equal 8, graph.counts[:edges]
    assert_equal :invariant, graph.violations.first.kind
    assert_equal 2, graph.violations.first.path.length
    replay = TlaRb::Core::RubyRunner.new(model)
    graph = replay.explore(timeout: 20)
    assert replay.replay(graph.violations.first)[:confirmed]
  end

  def test_step_rule_receives_old_state_then_action_arguments_and_replays
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'growth.rb'), <<~RUBY)
        class Growth
          def initialize
            @count = 0
          end
          def grow(n)
            if @count < 2
              @count = @count + n
            end
          end
          def nonnegative?
            @count >= 0
          end
          def never_grows?(old_count, n)
            @count <= old_count
          end
        end
      RUBY
      config = { version: 1, source: 'growth.rb', class: 'Growth', state: { '@count' => [0, 1, 2] },
                 actions: { grow: { n: [1] } }, invariants: ['nonnegative?'],
                 step_rules: [{ method: 'never_grows?', action: 'grow', before: ['@count'] }] }
      File.write(File.join(dir, 'growth.json'), JSON.generate(config))
      runner = TlaRb::Core::RubyRunner.new(TlaRb::Core.load(File.join(dir, 'growth.json')))
      graph = runner.explore(timeout: 20)
      assert graph.complete, graph.reason
      assert_equal [3, 3], [graph.counts[:states], graph.counts[:edges]]
      violation = graph.violations.first
      assert_equal :step_rule, violation.kind
      assert_equal 1, violation.path.length
      assert runner.replay(violation)[:confirmed]
    end
  end
end

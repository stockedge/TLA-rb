# frozen_string_literal: true

# Independent black-box acceptance coverage for the documented regression matrix.
# Run with: ruby test/regression_test.rb
require 'json'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'fileutils'
require 'timeout'
require 'rbconfig'

class RegressionTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  FIXTURES = File.join(__dir__, 'fixtures', 'regression')
  RUBY = ENV.fetch('RUBY34', RbConfig.ruby)
  JAR = ENV.fetch('TLA_RB_TLC_JAR', File.expand_path('../../work/tla2tools.jar', ROOT))

  def setup
    @tmp = Dir.mktmpdir('tla-rb-regression-')
  end

  def teardown
    FileUtils.remove_entry(@tmp) if @tmp && File.exist?(@tmp)
  end

  def test_g01_stock_original_and_fixed_are_distinguished
    assert_check('G01 original', 'stock_original', 'ruby', 'violation', 4, 8, 1,
                 witness: ['invariant', 2, true])
    fixed = assert_check('G01 fixed', 'stock_fixed', 'ruby', 'pass', 3, 6, 0)
    assert_equal({ 'parents' => 3, 'changes' => 2 }, fixed.dig('coverage', 'labels', 'take(1)'))
    assert_equal({ 'parents' => 3, 'changes' => 1 }, fixed.dig('coverage', 'labels', 'take(2)'))
  end

  def test_g02_initial_invariant_violation_has_empty_trace
    result = assert_check('G02', 'initial_violation', 'ruby', 'violation', 1, 1, 1)
    trace = trace_of(result)
    assert_equal [], trace.fetch('steps')
    assert_equal({ '@x' => 0 }, trace.fetch('initial_state'))
  end

  def test_g03_three_step_violation_uses_declared_label_order
    result = assert_check('G03', 'delayed_violation', 'ruby', 'violation', 4, 12, 1)
    trace = trace_of(result)
    assert_equal 3, trace.fetch('steps').length
    assert_equal %w[advance(1) advance(1) advance(1)], trace.fetch('steps').map { |step| "#{step.fetch('action')}(#{step.fetch('args').join(',')})" }
    assert_equal true, result.dig('witness', 'shortest')
  end

  def test_g04_nested_branch_and_sequential_assignment_keep_old_values
    assert_check('G04', 'sequential_nested', 'ruby', 'pass', 3, 6, 0)
  end

  def test_g05_cartesian_labels_preserve_positional_argument_order
    result = assert_check('G05', 'argument_order', 'ruby', 'pass', 7, 42, 0)
    edges = result.fetch('coverage').fetch('labels')
    assert_equal 6, edges.length
    assert_equal %w[combine(10,1) combine(10,2) combine(10,3) combine(20,1) combine(20,2) combine(20,3)], edges.keys
  end

  def test_g06_restricted_input_records_its_scope
    result = assert_check('G06', 'stock_restricted', 'ruby', 'pass', 3, 3, 0)
    assert_equal [['take', [1]]], result.dig('scope', 'labels')
    refute_equal [['take', [1]], ['take', [2]]], result.dig('scope', 'labels')
  end

  def test_b01_out_of_domain_and_intermediate_overflow_are_unknown_but_short_circuit_is_safe
    assert_check('B01 domain', 'domain_escape', 'ruby', 'unknown', nil, nil, nil)
    assert_check('B01 intermediate', 'intermediate_overflow', 'ruby', 'unknown', nil, nil, nil)
    assert_check('B01 unselected branch', 'unselected_overflow', 'ruby', 'pass', 1, 1, 0)
  end

  def test_b02_state_and_edge_limits_are_inclusive_and_independent
    assert_check('B02 states at bound', 'stock_fixed', 'ruby', 'pass', 3, 6, 0,
                 limits: %w[--max-states 3 --max-edges 6])
    assert_check('B02 states below bound', 'stock_fixed', 'ruby', 'unknown', nil, nil, nil,
                 limits: %w[--max-states 2 --max-edges 6])
    assert_check('B02 edges at bound', 'stock_fixed', 'ruby', 'pass', 3, 6, 0,
                 limits: %w[--max-states 3 --max-edges 6])
    assert_check('B02 edges below bound', 'stock_fixed', 'ruby', 'unknown', nil, nil, nil,
                 limits: %w[--max-states 3 --max-edges 5])
  end

  def test_r01_rejects_unsupported_ruby_before_execution
    %w[integer_condition nil_value send_call external_call invariant_assignment].each do |name|
      result = assert_check("R01 #{name}", name, 'ruby', 'unsupported', nil, nil, nil)
      assert_equal 3, result.fetch('exit_code')
      assert_equal false, result.dig('engines', 'ruby', 'started')
    end
  end

  def test_r02_rejects_invalid_configuration_and_source_digest_change
    result = assert_check('R02 unregistered method', 'unknown_method', 'ruby', 'invalid', nil, nil, nil)
    assert_equal 2, result.fetch('exit_code')
    assert_equal false, result.dig('engines', 'ruby', 'started')
  end

  def test_r03_unicode_and_space_paths_keep_source_location
    config = fixture_config('stock_fixed')
    dir = File.join(@tmp, '空白 path')
    FileUtils.mkdir_p(dir)
    source = File.join(dir, '日本語 source.rb')
    FileUtils.cp(File.join(FIXTURES, 'stock_fixed.rb'), source)
    config['source'] = source
    config_path = File.join(dir, '設定 file.json')
    File.write(config_path, JSON.generate(config))
    result = invoke(config_path, 'ruby')
    assert_equal 0, result.fetch('process_status')
    assert_equal 'pass', result.dig('json', 'status')
    assert_equal 3, result.dig('json', 'counts', 'states')
    assert_equal 6, result.dig('json', 'counts', 'edges')
  end

  def test_s01_step_rule_counts_and_counterexample
    result = assert_check('S01', 'step_rule_increase', 'ruby', 'violation', 3, 3, 1)
    rule = result.dig('coverage', 'step_rules', 'never_grows?')
    assert_equal({ 'applied' => 3, 'true' => 1, 'false' => 2 }, rule)
    assert_equal ['take(1)'], result.dig('witness', 'labels')
    trace = trace_of(result)
    assert_equal({ '@left' => 0 }, trace.fetch('initial_state'))
    assert_equal({ '@left' => 1 }, trace.fetch('steps').first.fetch('after'))
  end

  def test_s02_rule_is_checked_on_return_edge_and_self_transition
    result = assert_check('S02', 'set_clear_rule', 'ruby', 'violation', 2, 4, 1)
    trace = trace_of(result)
    assert_equal %w[set clear], trace.fetch('steps').map { |step| step.fetch('action') }
    assert_equal 'clear_requires_on?', trace.dig('violation', 'property_name')
  end

  def test_s03_rule_violation_is_not_misattributed_to_initial_state
    result = assert_check('S03', 'self_rule_violation', 'ruby', 'violation', 1, 1, 1)
    assert_equal 'step_rule', result.dig('witness', 'property_kind')
    assert_equal 1, trace_of(result).fetch('steps').length
    assert_equal %w[stay], trace_of(result).fetch('steps').map { |step| step.fetch('action') }
  end

  def test_s06_invalid_step_rule_bindings_do_not_start_ruby
    %w[duplicate_before unregistered_action missing_parameter].each do |name|
      result = assert_check("S06 #{name}", name, 'ruby', 'invalid', nil, nil, nil)
      assert_equal 2, result.fetch('exit_code')
      assert_equal false, result.dig('engines', 'ruby', 'started')
    end
  end

  def test_s09_coverage_includes_unchanged_and_unreached_values
    result = assert_check('S09', 'stock_fixed', 'ruby', 'pass', 3, 6, 0)
    assert_equal 3, result.dig('coverage', 'labels', 'take(1)', 'parents')
    assert_equal 3, result.dig('coverage', 'labels', 'take(2)', 'parents')
    assert_equal 2, result.dig('coverage', 'labels', 'take(1)', 'changes')
    assert_equal 1, result.dig('coverage', 'labels', 'take(2)', 'changes')
    assert_includes result.dig('coverage', 'warnings'), 'UNREACHED_VALUE @left=-1'
  end

  def test_s12_equal_state_self_edges_remain_distinct_by_arguments
    result = assert_check('S12', 'argument_sensitive_rule', 'ruby', 'violation', 1, 2, 1)
    assert_equal ['stay(2)'], trace_of(result).fetch('steps').map { |step| "#{step.fetch('action')}(#{step.fetch('args').join(',')})" }
    assert_equal 2, result.dig('coverage', 'step_rules', 'reject_two?', 'applied')
  end

  def test_e01_e02_ruby_mode_never_starts_tlc
    result = assert_check('E01/E02', 'stock_fixed', 'ruby', 'pass', 3, 6, 0)
    assert_equal 'ruby_verified', result.fetch('assurance')
    assert_equal 'not_requested', result.fetch('comparison')
    assert_equal false, result.dig('engines', 'tlc', 'started')
    assert_nil result.dig('engines', 'tlc', 'counts', 'tlc_raw')
  end

  def test_e03_tlc_mode_never_starts_ruby_and_reports_raw_states
    result = assert_check('E03', 'stock_fixed', 'tlc', 'pass', 3, 6, 0)
    assert_equal 'model_verified', result.fetch('assurance')
    assert_equal 'not_requested', result.fetch('comparison')
    assert_equal false, result.dig('engines', 'ruby', 'started')
    assert_equal true, result.dig('engines', 'tlc', 'started')
    assert_equal 7, result.dig('counts', 'tlc_raw')
  end

  def test_e04_tlc_confirms_model_counterexample_without_ruby_replay
    result = assert_check('E04', 'stock_original', 'tlc', 'violation', 4, 8, 1)
    assert_equal 1, result.fetch('exit_code')
    assert_equal 'model_confirmed', result.dig('witness', 'kind')
    assert_equal 2, trace_of(result).fetch('steps').length
    assert_equal false, result.dig('engines', 'ruby', 'started')
  end

  def test_e05_dual_fixed_and_original_require_matched_engines
    fixed = assert_check('E05 fixed', 'stock_fixed', 'dual', 'pass', 3, 6, 0)
    assert_equal 'matched', fixed.fetch('comparison')
    assert_equal 'cross_verified', fixed.fetch('assurance')
    original = assert_check('E05 original', 'stock_original', 'dual', 'violation', 4, 8, 1)
    assert_equal 'matched', original.fetch('comparison')
    assert_nil original['assurance']
    assert_equal 'confirmed', original.dig('witness', 'status')
  end

  def test_e06_missing_jar_is_error_for_tlc_and_dual
    %w[tlc dual].each do |engine|
      result = assert_check("E06 #{engine}", 'stock_fixed', engine, 'error', nil, nil, nil, jar: File.join(@tmp, 'missing.jar'))
      assert_equal 6, result.fetch('exit_code')
      assert_equal 'incomplete', result.fetch('comparison') if engine == 'dual'
      assert_equal false, result.dig('engines', 'tlc', 'complete')
      assert_equal true, result.dig('engines', 'ruby', 'complete') if engine == 'dual'
    end
  end

  private

  def fixture_config(name)
    JSON.parse(File.read(File.join(FIXTURES, "#{name}.json")))
  end

  def trace_of(result)
    result.fetch('_trace')
  end

  def assert_check(label, fixture, engine, status, states, edges, violations, limits: [], jar: JAR, coverage: nil, witness: nil)
    config_path = File.join(FIXTURES, "#{fixture}.json")
    result = invoke(config_path, engine, limits: limits, jar: jar)
    expected_exit = { 'pass' => 0, 'violation' => 1, 'invalid' => 2, 'unsupported' => 3, 'unknown' => 4, 'mismatch' => 5, 'error' => 6 }.fetch(status)
    assert_equal expected_exit, result.fetch('process_status'), "#{label}: CLI return code\n#{result.fetch('stderr')}\n#{result.dig('json', 'diagnostics').inspect}"
    json = result.fetch('json')
    if File.file?(File.join(result.fetch('out'), 'trace.json'))
      json['_trace'] = JSON.parse(File.binread(File.join(result.fetch('out'), 'trace.json')))
    end
    assert_equal status, json.fetch('status'), label
    assert_equal expected_exit, json.fetch('exit_code'), label
    assert_equal engine, json['engine'], label if json['engine']
    if status == 'violation'
      expected_witness = engine == 'tlc' ? 'model_confirmed' : 'confirmed'
      assert_equal expected_witness, json.dig('witness', 'kind'), label
      assert_equal 'trace.json', json.dig('witness', 'trace_path'), label
    end
    assert_equal 'not_requested', json.fetch('comparison') if %w[ruby tlc].include?(engine)
    assert_equal 'matched', json.fetch('comparison') if engine == 'dual' && %w[pass violation].include?(status)
    assert_equal states, json.dig('counts', 'states'), label unless states.nil?
    assert_equal edges, json.dig('counts', 'edges'), label unless edges.nil?
    selected_engines = engine == 'dual' ? %w[ruby tlc] : [engine]
    selected_engines.each do |selected|
      assert_equal true, json.dig('engines', selected, 'complete') if %w[pass violation].include?(status)
    end
    assert_equal coverage, json['coverage'] if coverage
    if witness
      kind, steps, shortest = witness
      assert_equal kind, json.dig('witness', 'property_kind'), label
      assert_equal steps, trace_of(json).fetch('steps').length, label
      assert_equal shortest, json.dig('witness', 'shortest'), label
    end
    json
  end

  def invoke(config_path, engine, limits: [], jar: JAR)
    out = File.join(@tmp, "out-#{@tmp.hash.abs}-#{rand(1_000_000)}")
    env = { 'TLA_RB_TLC_JAR' => jar, 'RUBYOPT' => nil }
    stdout, stderr, process = Timeout.timeout(60) do
      Open3.capture3(env, RUBY, File.join(ROOT, 'exe', 'tla-rb'), 'check',
                     config_path, '--engine', engine, '--out', out, '--format', 'json', *limits)
    end
    parsed = begin
      JSON.parse(stdout)
    rescue JSON::ParserError
      { 'raw_stdout' => stdout }
    end
    { 'json' => parsed, 'stderr' => stderr, 'process_status' => process.exitstatus, 'out' => out }
  end
end

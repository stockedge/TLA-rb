# frozen_string_literal: true

require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require 'fileutils'
require 'digest'
require_relative '../lib/tla_rb'
require_relative 'support/fault_emitter'

class EngineContractTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  FIXTURES = File.join(__dir__, 'fixtures', 'regression')
  JAR = ENV['TLA_RB_TLC_JAR'] || File.expand_path('../../work/tla2tools.jar', ROOT)

  def setup
    @tmp = Dir.mktmpdir('tla-rb-engine-contract-')
    @previous_jar = ENV['TLA_RB_TLC_JAR']
    ENV['TLA_RB_TLC_JAR'] = JAR if File.file?(JAR)
  end

  def teardown
    @previous_jar ? ENV['TLA_RB_TLC_JAR'] = @previous_jar : ENV.delete('TLA_RB_TLC_JAR')
    FileUtils.remove_entry(@tmp) if @tmp && File.exist?(@tmp)
  end

  def test_e07_dual_deadline_keeps_completed_ruby_and_marks_comparison_incomplete
    now = [0.0]
    calls = { ruby: 0, tlc_factory: 0, tlc_run: 0 }
    initial_state = { '@left' => 2 }
    initial_record = TlaRb::Core::StateRecord.new(id: 0, values: initial_state, invariants: { 'nonnegative?' => true })
    ruby_graph = graph(complete: true, states: [initial_record], initial_state: initial_state)
    cli, stdout, = new_cli(
      clock: -> { now.first },
      ruby_runner_factory: ->(_model) {
        calls[:ruby] += 1
        Object.new.tap do |runner|
          runner.define_singleton_method(:explore) do |limits:, timeout:|
            now[0] = 61.0
            ruby_graph
          end
        end
      },
      tlc_runner_factory: -> {
        calls[:tlc_factory] += 1
        Object.new.tap do |runner|
          runner.define_singleton_method(:run) { |**_args| calls[:tlc_run] += 1; raise "deadline-expired TLC must not start (clock=#{now.first})" }
        end
      }
    )
    code = cli.run(check_args('dual', fixture('stock_fixed'), '--timeout', '60'))
    result = JSON.parse(stdout.string)
    assert_equal 4, code, stdout.string
    assert_equal 'unknown', result.fetch('status')
    assert_equal 'incomplete', result.fetch('comparison')
    assert_equal true, result.dig('engines', 'ruby', 'complete')
    assert_equal false, result.dig('engines', 'tlc', 'complete')
    assert_equal false, result.dig('engines', 'tlc', 'started')
    assert_equal({ ruby: 1, tlc_factory: 1, tlc_run: 0 }, calls)
  end

  def test_e08_old_state_rule_binding_fault_is_model_only_pass_but_dual_mismatch
    assert File.file?(JAR), "TLC jar required: #{JAR}"
    cfg = fixture('step_rule_increase')
    model = TlaRb::Core.load(cfg)
    mutant = old_rule_value_as_after_state
    tlc_factory = -> { TlaRb::Tlc::Runner.new(jar_path: JAR, emitter: TlaRbFaultEmitter.new(&mutant)) }

    tlc_cli, tlc_out, = new_cli(tlc_runner_factory: tlc_factory)
    tlc_code = tlc_cli.run(check_args('tlc', cfg))
    tlc_result = JSON.parse(tlc_out.string)
    assert_equal 0, tlc_code, tlc_out.string
    assert_equal 'pass', tlc_result.fetch('status')
    assert_equal 'model_verified', tlc_result.fetch('assurance')
    assert_equal 'not_requested', tlc_result.fetch('comparison')
    assert_equal 0, tlc_result.dig('counts', 'violations')

    ruby_cli, ruby_out, = new_cli
    ruby_code = ruby_cli.run(check_args('ruby', cfg))
    ruby_result = JSON.parse(ruby_out.string)
    assert_equal 1, ruby_code
    assert_equal 'violation', ruby_result.fetch('status')
    assert_equal 'confirmed', ruby_result.dig('witness', 'kind')

    dual_cli, dual_out, = new_cli(tlc_runner_factory: tlc_factory)
    dual_code = dual_cli.run(check_args('dual', cfg))
    dual_result = JSON.parse(dual_out.string)
    assert_equal 5, dual_code
    assert_equal 'mismatch', dual_result.fetch('status')
    assert_equal 'mismatched', dual_result.fetch('comparison')
    assert_nil dual_result['assurance']
    assert_equal 'confirmed', dual_result.dig('witness', 'kind')
  end

  def test_e09_engine_selection_errors_do_not_construct_an_engine
    constructions = 0
    factories = {
      ruby_runner_factory: ->(_model) { constructions += 1; raise 'must not create Ruby runner' },
      tlc_runner_factory: -> { constructions += 1; raise 'must not create TLC runner' }
    }
    cases = [
      ['check', fixture('stock_fixed'), '--engine', 'bogus'],
      ['check', fixture('stock_fixed'), '--engine', 'ruby', '--engine', 'tlc'],
      ['check', fixture('stock_fixed'), '--engine'],
      ['emit', fixture('stock_fixed'), '--engine', 'ruby'],
      ['replay', File.join(@tmp, 'unused-trace.json'), '--engine', 'ruby', '--config', fixture('stock_fixed')]
    ]
    cases.each do |argv|
      cli, stdout, = new_cli(**factories)
      code = cli.run(argv + ['--format', 'json'])
      result = JSON.parse(stdout.string)
      assert_equal 2, code, argv.inspect
      assert_equal 'invalid', result.fetch('status'), argv.inspect
      assert_nil result['engine'], argv.inspect
      assert_equal false, result.dig('engines', 'ruby', 'started')
      assert_equal false, result.dig('engines', 'tlc', 'started')
    end
    assert_equal 0, constructions
  end

  def test_e10_doctor_and_emit_succeed_without_tlc_jar_or_java
    previous = ENV.delete('TLA_RB_TLC_JAR')
    begin
      doctor, doctor_out, = new_cli
      doctor.define_singleton_method(:java_version) { nil }
      assert_equal 0, doctor.run(['doctor', '--format', 'json'])
      doctor_result = JSON.parse(doctor_out.string)
      assert_equal 'ready', doctor_result.fetch('status')
      assert_equal true, doctor_result.dig('dependencies', 'ready', 'ruby')
      assert_equal false, doctor_result.dig('dependencies', 'ready', 'tlc')
      refute doctor_result.key?('assurance')

      emit, emit_out, = new_cli
      emit_dir = File.join(@tmp, 'emitted')
      assert_equal 0, emit.run(['emit', fixture('stock_fixed'), '--out', emit_dir, '--format', 'json'])
      emit_result = JSON.parse(emit_out.string)
      assert_equal 'emitted', emit_result.fetch('status')
      refute emit_result.key?('assurance')
      assert File.file?(File.join(emit_dir, 'Stock.tla'))
      assert File.file?(File.join(emit_dir, 'Stock.cfg'))
    ensure
      ENV['TLA_RB_TLC_JAR'] = previous if previous
    end
  end

  def test_e11_dual_ci_contract_rejects_single_engine_old_schema_and_missing_match
    valid = {
      'schema_version' => 3, 'engine' => 'dual', 'assurance' => 'cross_verified',
      'comparison' => 'matched', 'status' => 'pass', 'exit_code' => 0,
      'engines' => { 'ruby' => { 'started' => true, 'complete' => true }, 'tlc' => { 'started' => true, 'complete' => true } }
    }
    assert dual_ci_result?(valid)
    refute dual_ci_result?(valid.merge('engine' => 'ruby', 'assurance' => 'ruby_verified', 'comparison' => 'not_requested'))
    refute dual_ci_result?(valid.merge('engine' => 'tlc', 'assurance' => 'model_verified', 'comparison' => 'not_requested'))
    refute dual_ci_result?(valid.merge('schema_version' => 2))
    refute dual_ci_result?(valid.merge('comparison' => nil))
    refute dual_ci_result?(valid.merge('engines' => { 'ruby' => { 'started' => true, 'complete' => true }, 'tlc' => { 'started' => true, 'complete' => false } }))
  end

  def test_e12_each_engine_observes_intermediate_overflow_and_skips_unselected_branch
    assert File.file?(JAR), "TLC jar required: #{JAR}"
    %w[ruby tlc dual].each do |engine|
      overflow_code, overflow = invoke(engine, fixture('intermediate_overflow'))
      assert_equal 4, overflow_code, "#{engine} overflow"
      assert_equal 'unknown', overflow.fetch('status'), "#{engine} overflow"

      safe_code, safe = invoke(engine, fixture('unselected_overflow'))
      assert_equal 0, safe_code, "#{engine} short circuit"
      assert_equal 'pass', safe.fetch('status'), "#{engine} short circuit"
    end
  end

  def test_e13_dual_limits_are_applied_per_engine_not_summed
    assert File.file?(JAR), "TLC jar required: #{JAR}"
    code, result = invoke('dual', fixture('stock_fixed'), '--max-states', '3', '--max-edges', '6')
    assert_equal 0, code
    assert_equal 'pass', result.fetch('status')
    assert_equal 'matched', result.fetch('comparison')
    assert_equal 3, result.dig('engines', 'ruby', 'counts', 'states')
    assert_equal 3, result.dig('engines', 'tlc', 'counts', 'states')
    assert_equal 6, result.dig('engines', 'ruby', 'counts', 'edges')
    assert_equal 6, result.dig('engines', 'tlc', 'counts', 'edges')
    assert_equal 3, result.dig('coverage', 'labels', 'take(1)', 'parents')
  end

  def test_e14_output_directories_keep_independent_engine_manifests
    assert File.file?(JAR), "TLC jar required: #{JAR}"
    ruby_out = File.join(@tmp, 'ruby')
    dual_out = File.join(@tmp, 'dual')
    ruby_code, ruby_result = invoke('ruby', fixture('stock_fixed'), '--out', ruby_out)
    dual_code, dual_result = invoke('dual', fixture('stock_fixed'), '--out', dual_out)
    assert_equal 0, ruby_code
    assert_equal 0, dual_code
    assert_equal 'ruby', JSON.parse(File.read(File.join(ruby_out, 'manifest.json'))).fetch('engine')
    assert_equal 'dual', JSON.parse(File.read(File.join(dual_out, 'manifest.json'))).fetch('engine')
    assert_equal false, ruby_result.dig('engines', 'tlc', 'started')
    assert_equal true, dual_result.dig('engines', 'tlc', 'started')
    assert_equal 'pass', ruby_result.fetch('status')
    assert_equal 'pass', dual_result.fetch('status')
    refute_equal Digest::SHA256.file(File.join(ruby_out, 'manifest.json')).hexdigest,
                  Digest::SHA256.file(File.join(dual_out, 'manifest.json')).hexdigest
  end

  private

  def fixture(name) = File.join(FIXTURES, "#{name}.json")

  def check_args(engine, config, *options)
    ['check', config, '--engine', engine, '--out', File.join(@tmp, "out-#{engine}-#{rand(1_000_000)}"), '--format', 'json', *options]
  end

  def graph(complete:, diagnostics: [], states: [], edges: [], violations: [], counts: { states: 3, edges: 6, tlc_raw: nil }, started: true, initial_state: nil)
    TlaRb::Tlc::Runner::RunResult.new(graph: TlaRb::Core::Graph.new(states: states, edges: edges, violations: violations, complete: complete, counts: counts, initial_state: initial_state),
                                      started: started, complete: complete, version: 'test', diagnostics: diagnostics,
                                      stdout: '', stderr: '', counts: counts)
  end

  def new_cli(clock: nil, ruby_runner_factory: nil, tlc_runner_factory: nil)
    stdout = StringIO.new
    stderr = StringIO.new
    [TlaRb::Cli.new(stdout: stdout, stderr: stderr, clock: clock,
                    ruby_runner_factory: ruby_runner_factory, tlc_runner_factory: tlc_runner_factory), stdout, stderr]
  end

  def invoke(engine, config, *options)
    stdout = StringIO.new
    stderr = StringIO.new
    out = options.include?('--out') ? options[options.index('--out') + 1] : File.join(@tmp, "invoke-#{engine}-#{rand(1_000_000)}")
    args = ['check', config, '--engine', engine, '--out', out, '--format', 'json', *options.reject.with_index { |value, i| value == '--out' || options[i - 1] == '--out' }]
    cli = TlaRb::Cli.new(stdout: stdout, stderr: stderr)
    code = cli.run(args)
    [code, JSON.parse(stdout.string)]
  end

  def dual_ci_result?(result)
    result.values_at('schema_version', 'engine', 'assurance', 'comparison', 'status', 'exit_code') ==
      [3, 'dual', 'cross_verified', 'matched', 'pass', 0] &&
      %w[ruby tlc].all? { |key| result.dig('engines', key, 'started') == true && result.dig('engines', key, 'complete') == true }
  end

  def old_rule_value_as_after_state
    lambda do |text, model|
      field = model.fields.fetch(0)
      lines = text.lines
      line_index = lines.index { |line| line.include?("rules' = <<") }
      assignment = lines.find { |line| line.match?(/\b#{Regexp.escape("v#{field.id}")}\'\s*=/) }
      raise 'could not find rule observation or state binding' unless line_index && assignment
      after = assignment.split('=', 2).last.strip
      old_ref = "(v#{field.id})"
      raise 'old-value binding not present' unless lines[line_index].include?(" <= #{old_ref})>>")
      lines[line_index] = lines[line_index].sub(" <= #{old_ref})>>", " <= #{after})>>")
      lines.join
    end
  end
end

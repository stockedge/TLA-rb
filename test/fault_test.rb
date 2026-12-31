# frozen_string_literal: true

require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require 'json'
require_relative '../lib/tla_rb'
require_relative 'support/fault_emitter'

class TlaRbFaultInjectionTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  FIX = File.join(ROOT, 'test', 'fixtures', 'regression')

  def setup
    @jar = ENV['TLA_RB_TLC_JAR']
  end

  def require_real_tlc
    skip 'TLA_RB_TLC_JAR not set; fault injection needs the pinned TLC jar' unless @jar && File.file?(@jar)
  end

  def run_dual(model_path, out_dir, dump_reader: TlaRb::Tlc::DumpReader.new, &mutation)
    emitter = TlaRbFaultEmitter.new(&mutation)
    stdout = StringIO.new
    stderr = StringIO.new
    cli = TlaRb::Cli.new(stdout: stdout, stderr: stderr,
      tlc_runner_factory: -> { TlaRb::Tlc::Runner.new(jar_path: @jar, emitter: emitter, dump_reader: dump_reader) })
    code = cli.run(['check', model_path, '--engine', 'dual', '--out', out_dir, '--format', 'json'])
    [code, JSON.parse(stdout.string), stderr.string]
  end

  def write_model(dir, class_name, source, config)
    File.write(File.join(dir, 'model.rb'), source)
    config = config.merge('source' => 'model.rb', 'class' => class_name, 'version' => 1)
    path = File.join(dir, 'model.json')
    File.write(path, JSON.generate(config))
    path
  end

  def replace_operator(text, operator, replacement)
    lines = text.lines
    index = lines.index { |line| line.start_with?("#{operator} ==") }
    raise "operator #{operator} not found" unless index
    lines[index] = "#{operator} == FALSE\n"
    lines.join
  end

  def two_action_model(dir)
    source = <<~RUBY
      class TwoActions
        def initialize; @x = 0; end
        def up(n); @x = n; end
        def reset; @x = 0; end
        def valid?; true; end
        def grew?(before, n); @x > before; end
      end
    RUBY
    path = write_model(dir, 'TwoActions', source, {
      'state' => { '@x' => [0, 1] },
      'actions' => { 'up' => { 'n' => [1] }, 'reset' => {} },
      'invariants' => ['valid?'],
      'step_rules' => [{ 'method' => 'grew?', 'action' => 'up', 'before' => ['@x'] }]
    })
    TlaRb::Core.load(path)
  end

  # F01: swap only the TLA tag IDs. State and edge counts stay the same, while
  # the input labels attached to transitions are wrong.
  def test_f01_swapped_tla_labels_mismatch_even_when_counts_match
    require_real_tlc
    model_path = File.join(FIX, 'stock_fixed.json')
    Dir.mktmpdir('tla-rb-f01-') do |dir|
      code, result, err = run_dual(model_path, File.join(dir, 'out')) do |text, _model|
        text.gsub("tag' = 1", "tag' = SWAPPED").gsub("tag' = 2", "tag' = 1").gsub("tag' = SWAPPED", "tag' = 2")
      end
      assert_equal 5, code, err + result.to_s
      assert_equal 'mismatch', result['status']
      assert_equal 'mismatched', result['comparison']
      assert_equal result.dig('engines', 'ruby', 'counts', 'states'), result.dig('engines', 'tlc', 'counts', 'states')
      assert_equal result.dig('engines', 'ruby', 'counts', 'edges'), result.dig('engines', 'tlc', 'counts', 'edges')
    end
  end

  # F02: change one reached declared value on the TLA side without changing
  # projected state or edge counts.
  def test_f02_changed_state_value_mismatch_even_when_counts_match
    require_real_tlc
    Dir.mktmpdir('tla-rb-f02-') do |dir|
      source = <<~RUBY
        class Selector
          def initialize; @x = 0; end
          def choose(n)
            if @x == 0
              @x = n
            end
          end
          def valid?; true; end
        end
      RUBY
      model = write_model(dir, 'Selector', source, {
        'state' => { '@x' => [0, 1, 2, 3] }, 'actions' => { 'choose' => { 'n' => [1, 2] } }, 'invariants' => ['valid?']
      })
      code, result, err = run_dual(model, File.join(dir, 'out')) do |text, _ir|
        text.lines.map do |line|
          if line.include?("v1' =") && line.include?('THEN (1)')
            line.sub('THEN (1)', 'THEN (3)')
          else
            line
          end
        end.join
      end
      assert_equal 5, code, err + result.to_s
      assert_equal 'mismatch', result['status']
      assert_equal 'mismatched', result['comparison']
      assert_equal 3, result.dig('engines', 'ruby', 'counts', 'states')
      assert_equal 3, result.dig('engines', 'tlc', 'counts', 'states')
      assert_equal 6, result.dig('engines', 'ruby', 'counts', 'edges')
      assert_equal 6, result.dig('engines', 'tlc', 'counts', 'edges')
    end
  end

  # F03: invert one invariant on the TLA side while a second invariant remains
  # false on both sides, so the aggregate verdict alone cannot reveal the bug.
  def test_f03_invariant_vector_mismatch_not_hidden_by_other_false_property
    require_real_tlc
    Dir.mktmpdir('tla-rb-f03-') do |dir|
      source = <<~RUBY
        class InvariantPair
          def initialize; @x = 0; end
          def hold; @x = @x; end
          def nonnegative?; @x >= 0; end
          def never?; false; end
        end
      RUBY
      model = write_model(dir, 'InvariantPair', source, {
        'state' => { '@x' => [0, 1] }, 'actions' => { 'hold' => {} }, 'invariants' => ['nonnegative?', 'never?']
      })
      code, result, err = run_dual(model, File.join(dir, 'out')) do |text, _ir|
        text.lines.map do |line|
          if line.include?('inv = <<') || line.include?("inv' = <<")
            line.sub(/<<.*>>/, '<<FALSE, FALSE>>')
          else
            line
          end
        end.join
      end
      assert_equal 5, code, err + result.to_s
      assert_equal 'mismatch', result['status']
      assert_equal 'mismatched', result['comparison']
      assert result.dig('engines', 'ruby', 'complete')
      assert result.dig('engines', 'tlc', 'complete')
    end
  end

  # Initial state is an observed value from the tag=0 record. This model is
  # based on work/audit-start/flip.json: changing only TLA's Init value leaves
  # the reached state and edge sets unchanged, but must still fail dual.
  # Reverse TLC dump records to prove the initial-state lookup is tag-based,
  # not dependent on the first row's position.
  def test_initial_state_mismatch_is_detected_when_dump_order_is_reversed
    require_real_tlc
    Dir.mktmpdir('tla-rb-initial-state-') do |dir|
      source = <<~RUBY
        class Flip
          def initialize; @x = 0; end
          def flip; @x = 1 - @x; end
          def safe?; @x == 0 || @x == 1; end
        end
      RUBY
      model = write_model(dir, 'Flip', source, {
        'state' => { '@x' => [0, 1] }, 'actions' => { 'flip' => {} }, 'invariants' => ['safe?']
      })
      reader = Class.new(TlaRb::Tlc::DumpReader) do
        def parse(path:, model:, map: nil)
          text = File.binread(path).force_encoding(Encoding::UTF_8)
          records = text.split(/(?=^State \d+:)/)
          parse_text(records.reverse.join, model: model, map: map)
        end
      end.new
      control_code, control, control_err = run_dual(model, File.join(dir, 'control'), dump_reader: reader) do |text, _ir|
        text
      end
      assert_equal 0, control_code, control_err + control.to_s
      assert_equal 'matched', control['comparison']

      code, result, err = run_dual(model, File.join(dir, 'mutated'), dump_reader: reader) do |text, _ir|
        changed = text.sub('v1 = 0', 'v1 = 1').sub('src = <<0>>', 'src = <<1>>')
        raise 'initial assignment or source tuple was not found' if changed == text || changed.include?('v1 = 0') || changed.include?('src = <<0>>')
        changed
      end
      assert_equal 5, code, err + result.to_s
      assert_equal 'mismatch', result['status']
      assert_equal 'mismatched', result['comparison']
      assert_equal 2, result.dig('engines', 'ruby', 'counts', 'states')
      assert_equal 2, result.dig('engines', 'tlc', 'counts', 'states')
      assert_equal 2, result.dig('engines', 'ruby', 'counts', 'edges')
      assert_equal 2, result.dig('engines', 'tlc', 'counts', 'edges')
      assert_nil result.dig('witness', 'shortest')
    end
  end

  # F04: remove an entire labeled operation from Next. TLC still completes, but
  # the closed Ruby graph and TLC graph differ even though the rest is valid.
  def test_f04_missing_label_edge_is_mismatch
    require_real_tlc
    Dir.mktmpdir('tla-rb-f04-') do |dir|
      code, result, err = run_dual(File.join(FIX, 'stock_fixed.json'), File.join(dir, 'out')) do |text, _model|
        replace_operator(text, 'Apply2', 'unused')
      end
      assert_equal 5, code, err + result.to_s
      assert_equal 'mismatch', result['status']
      assert_equal 'mismatched', result['comparison']
      assert_operator result.dig('engines', 'tlc', 'counts', 'edges'), :<, result.dig('engines', 'ruby', 'counts', 'edges')
    end
  end

  # S04: bind a before parameter to the transition result in TLA only.
  def test_s04_before_value_binding_corruption_is_mismatch
    require_real_tlc
    Dir.mktmpdir('tla-rb-s04-') do |dir|
      source = <<~RUBY
        class Changed
          def initialize; @x = 0; end
          def flip; @x = 1 - @x; end
          def valid?; true; end
          def changed?(before); @x != before; end
        end
      RUBY
      model = write_model(dir, 'Changed', source, {
        'state' => { '@x' => [0, 1] }, 'actions' => { 'flip' => {} }, 'invariants' => ['valid?'],
        'step_rules' => [{ 'method' => 'changed?', 'action' => 'flip', 'before' => ['@x'] }]
      })
      code, result, err = run_dual(model, File.join(dir, 'out')) do |text, _ir|
        text.lines.map do |line|
          if line.include?("rules' = <<")
            changed = line.sub('/= (v1)', '/= (1 - (v1))')
            raise 'step-rule old-value reference was not found' if changed == line
            changed
          else
            line
          end
        end.join
      end
      assert_equal 5, code, err + result.to_s
      assert_equal 'mismatch', result['status']
      assert_equal 'mismatched', result['comparison']
      assert_equal 2, result.dig('engines', 'ruby', 'counts', 'edges')
      assert_equal 2, result.dig('engines', 'tlc', 'counts', 'edges')
    end
  end

  # S05: remove a rule observation from an applicable label. This must not be
  # treated like a non-applicable rule on a different action.
  def test_s05_missing_applicable_rule_observation_is_mismatch
    require_real_tlc
    Dir.mktmpdir('tla-rb-s05-') do |dir|
      model = two_action_model(dir)
      model_path = model.config_path
      code, result, err = run_dual(model_path, File.join(dir, 'out')) do |text, _ir|
        active = false
        text.lines.map do |line|
          active = true if line.start_with?('Apply1 ==')
          active = false if line.start_with?('Apply2 ==')
          active && line.include?("rules' = <<") ? line.sub(/rules' = <<.*>>/, "rules' = <<>>") : line
        end.join
      end
      assert_equal 5, code, err + result.to_s
      assert_equal 'mismatch', result['status']
      assert_equal 'mismatched', result['comparison']
    end
  end

  def test_s05_both_engines_cannot_silently_omit_an_applicable_rule
    Dir.mktmpdir('tla-rb-s05-matrix-') do |dir|
      model = two_action_model(dir)
      label = model.labels.find { |item| item.action_name == 'up' }
      states = [
        TlaRb::Core::StateRecord.new(id: 0, values: { '@x' => 0 }, invariants: { 'valid?' => true }),
        TlaRb::Core::StateRecord.new(id: 1, values: { '@x' => 1 }, invariants: { 'valid?' => true })
      ]
      ruby_graph = TlaRb::Core::Graph.new(
        states: states,
        edges: [TlaRb::Core::EdgeRecord.new(src: 0, label_id: label.id, action_name: 'up', args: [1], dst: 1, step_rule_values: {})],
        violations: [], complete: true, counts: { states: 2, edges: 1 }, initial_state: model.initial_state
      )
      tlc_graph = TlaRb::Core::Graph.new(
        states: states,
        edges: [TlaRb::Core::EdgeRecord.new(src: 0, label_id: label.id, action_name: 'up', args: [1], dst: 1, step_rule_values: [])],
        violations: [], complete: true, counts: { states: 2, edges: 1 }, initial_state: model.initial_state
      )
      cli = TlaRb::Cli.new
      assert_equal 1, cli.send(:graph_contract_diagnostics, 'ruby', ruby_graph, model).length
      assert_equal 1, cli.send(:graph_contract_diagnostics, 'tlc', tlc_graph, model).length
    end
  end

  def test_b03_missing_jar_is_error_and_crlf_dump_parses
    model = TlaRb::Core.load(File.join(FIX, 'stock_fixed.json'))
    missing = TlaRb::Tlc::Runner.new(jar_path: File.join(Dir.tmpdir, 'missing-tla-rb.jar'))
                                  .run(model: model, work_dir: Dir.mktmpdir, timeout: 1)
    refute missing.started
    assert_equal 'tlc_jar_missing', missing.diagnostics.first[:code]
    dump = <<~DUMP
      State 1:
      /\\ bad = FALSE
      /\\ v1 = 2
      /\\ src = <<2>>
      /\\ inv = <<TRUE>>
      /\\ rules = <<>>
      /\\ tag = 0
    DUMP
    parsed = TlaRb::Tlc::DumpReader.new.parse_text(dump.gsub("\n", "\r\n"), model: model)
    assert_equal 1, parsed.raw_count
  end

  def test_b03_real_tlc_timeout_is_unknown
    require_real_tlc
    model = TlaRb::Core.load(File.join(FIX, 'stock_fixed.json'))
    Dir.mktmpdir('tla-rb-b03-timeout-') do |dir|
      result = TlaRb::Tlc::Runner.new(jar_path: @jar)
                                 .run(model: model, work_dir: dir, timeout: 0.01)
      refute result.complete
      assert_equal 'tlc_timeout', result.diagnostics.first[:code]
    end
  end

  def test_b03_truncated_dump_is_error
    require_real_tlc
    model = TlaRb::Core.load(File.join(FIX, 'stock_fixed.json'))
    reader = Object.new
    reader.define_singleton_method(:parse) do |path:, model:|
      File.write(path, "State 1:\n/\\ bad = FALSE\n")
      TlaRb::Tlc::DumpReader.new.parse(path: path, model: model)
    end
    Dir.mktmpdir('tla-rb-b03-dump-') do |dir|
      result = TlaRb::Tlc::Runner.new(jar_path: @jar, dump_reader: reader)
                                 .run(model: model, work_dir: dir, timeout: 90)
      refute result.complete
      assert_equal 'tlc_dump_invalid', result.diagnostics.first[:code]
    end
  end

  # F05 exercises replay's state-snapshot validation: changing an intermediate
  # state while leaving the later trace intact must be rejected.
  def test_f05_tampered_intermediate_trace_state_is_rejected
    Dir.mktmpdir('tla-rb-f05-') do |dir|
      model_path = File.join(FIX, 'stock_original.json')
      out = File.join(dir, 'check')
      stdout = StringIO.new
      cli = TlaRb::Cli.new(stdout: stdout, stderr: StringIO.new)
      check_code = cli.run(['check', model_path, '--engine', 'ruby', '--out', out, '--format', 'json'])
      assert_equal 1, check_code
      trace_path = File.join(out, 'trace.json')
      trace = JSON.parse(File.read(trace_path))
      refute_empty trace.fetch('steps')
      trace['steps'][0]['after'] = { '@left' => 0 }
      File.write(File.join(dir, 'tampered.json'), JSON.pretty_generate(trace))
      replay_out = StringIO.new
      replay = TlaRb::Cli.new(stdout: replay_out, stderr: StringIO.new)
      code = replay.run(['replay', File.join(dir, 'tampered.json'), '--config', model_path, '--format', 'json'])
      assert_equal 2, code
      assert_includes replay_out.string, 'trace state snapshots do not match current graph'
    end
  end
end

# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative '../lib/tla_rb/core'
require_relative '../lib/tla_rb/tlc'

class TlcTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  FIX = File.join(ROOT, 'test', 'fixtures', 'regression')

  def test_dump_reader_rejects_missing_value_instead_of_filling_it
    model = TlaRb::Core.load(File.join(FIX, 'stock_fixed.json'))
    text = <<~DUMP
      State 1:
      /\\ bad = FALSE
      /\\ v1 = 2
      /\\ src = <<2>>
      /\\ inv = <<TRUE>>
      /\\ rules = <<>>
      /\\ tag = 0
    DUMP
    result = TlaRb::Tlc::DumpReader.new.parse_text(text, model: model)
    assert_equal 1, result.raw_count
    assert_equal 1, result.states.length
    assert_empty result.edges
  end

  def test_dump_reader_rejects_incomplete_record
    model = TlaRb::Core.load(File.join(FIX, 'stock_fixed.json'))
    text = "State 1:\n/\\ v1 = 2\n"
    error = assert_raises(TlaRb::Tlc::DumpError) do
      TlaRb::Tlc::DumpReader.new.parse_text(text, model: model)
    end
    assert_match(/missing/, error.message)
  end

  def test_runner_checks_stock_graph_with_real_tlc_when_configured
    jar = ENV['TLA_RB_TLC_JAR']
    skip 'TLA_RB_TLC_JAR not set; real TLC integration requires the pinned jar' unless jar && File.file?(jar)
    model = TlaRb::Core.load(File.join(FIX, 'stock_original.json'))
    Dir.mktmpdir('tla-rb-tlc-') do |dir|
      result = TlaRb::Tlc::Runner.new(jar_path: jar).run(model: model, work_dir: dir, timeout: 90)
      assert result.complete, result.diagnostics.inspect
      assert_equal 4, result.graph.states.length
      assert_equal 8, result.graph.edges.length
      assert_equal 9, result.counts[:tlc_raw]
      assert result.graph.violations.any?
    end
  end

  def test_selected_but_missing_stla_does_not_fall_back_to_tlc
    model = TlaRb::Core.load(File.join(FIX, 'stock_original.json'))
    Dir.mktmpdir('tla-rb-stla-missing-') do |dir|
      runner = TlaRb::Tlc::Runner.new(jar_path: nil, stla_bin: File.join(dir, 'missing-stla'))
      result = runner.run(model: model, work_dir: dir, timeout: 5)
      refute result.complete
      assert_equal 'stla', result.backend
      assert_equal 'stla_binary_missing', result.diagnostics.first[:code]
    end
  end

  def test_relative_stla_path_is_rejected_without_fallback
    model = TlaRb::Core.load(File.join(FIX, 'stock_original.json'))
    runner = TlaRb::Tlc::Runner.new(jar_path: nil, stla_bin: 'stla.exe')
    Dir.mktmpdir('tla-rb-stla-relative-') do |dir|
      result = runner.run(model: model, work_dir: dir, timeout: 5)
      refute result.complete
      assert_equal 'stla', result.backend
      assert_equal 'stla_path_invalid', result.diagnostics.first[:code]
    end
  end

  def test_backend_info_does_not_accept_an_unrelated_file_as_stla
    Dir.mktmpdir('tla-rb-stla-not-binary-') do |dir|
      file = File.join(dir, 'not-stla.txt')
      File.write(file, 'not an sTLA+ executable')
      info = TlaRb::Tlc::Runner.new(stla_bin: file).backend_info
      assert_equal 'stla', info[:backend]
      refute info[:ready]
      assert_nil info[:version]
    end
  end

  def test_intermediate_arithmetic_overflow_is_unknown
    jar = ENV['TLA_RB_TLC_JAR']
    skip 'TLA_RB_TLC_JAR not set; real TLC integration requires the pinned jar' unless jar && File.file?(jar)
    Dir.mktmpdir('tla-rb-overflow-') do |dir|
      File.write(File.join(dir, 'model.rb'), <<~RUBY)
        class Overflow
          def initialize; @x = 1000000; end
          def add; @x = @x + 1; end
          def safe?; true; end
        end
      RUBY
      File.write(File.join(dir, 'model.json'), <<~JSON)
        {"version":1,"source":"model.rb","class":"Overflow","state":{"@x":[1000000]},"actions":{"add":{}},"invariants":["safe?"]}
      JSON
      model = TlaRb::Core.load(File.join(dir, 'model.json'))
      result = TlaRb::Tlc::Runner.new(jar_path: jar).run(model: model, work_dir: File.join(dir, 'run'), timeout: 90)
      refute result.complete
      assert_equal 'tlc_boundary_unknown', result.diagnostics.first[:code]
    end
  end

  def test_step_rule_records_true_and_false_edges
    jar = ENV['TLA_RB_TLC_JAR']
    skip 'TLA_RB_TLC_JAR not set; real TLC integration requires the pinned jar' unless jar && File.file?(jar)
    Dir.mktmpdir('tla-rb-step-rule-') do |dir|
      File.write(File.join(dir, 'model.rb'), <<~RUBY)
        class StepRuleModel
          def initialize; @left = 0; end
          def take(n)
            if @left < 2
              @left = @left + n
            end
          end
          def valid?; @left >= 0; end
          def grew?(before, n); @left > before; end
        end
      RUBY
      File.write(File.join(dir, 'model.json'), <<~JSON)
        {"version":1,"source":"model.rb","class":"StepRuleModel","state":{"@left":[0,1,2]},"actions":{"take":{"n":[1]}},"invariants":["valid?"],"step_rules":[{"method":"grew?","action":"take","before":["@left"]}]}
      JSON
      model = TlaRb::Core.load(File.join(dir, 'model.json'))
      result = TlaRb::Tlc::Runner.new(jar_path: jar).run(model: model, work_dir: File.join(dir, 'run'), timeout: 90)
      assert result.complete, result.diagnostics.inspect
      assert_equal 3, result.graph.edges.length
      assert_equal [true, true, false], result.graph.edges.map { |edge| edge.step_rule_values.fetch(0) }
    end
  end

  def test_label_target_swap_keeps_counts_but_changes_the_labeled_edge
    jar = ENV['TLA_RB_TLC_JAR']
    skip 'TLA_RB_TLC_JAR not set; real TLC fault injection requires the pinned jar' unless jar && File.file?(jar)
    model = TlaRb::Core.load(File.join(FIX, 'stock_original.json'))
    swapping_emitter = Class.new do
      def initialize
        @base = TlaRb::Tlc::Emitter.new
      end

      def emit(model:, out_dir:)
        artifact = @base.emit(model: model, out_dir: out_dir)
        text = File.binread(artifact.tla_path)
        text = text.gsub('((v1) - (1))', 'SWAP_VALUE').gsub('((v1) - (2))', '((v1) - (1))').gsub('SWAP_VALUE', '((v1) - (2))')
        File.binwrite(artifact.tla_path, text)
        artifact
      end
    end.new
    Dir.mktmpdir('tla-rb-label-swap-') do |dir|
      result = TlaRb::Tlc::Runner.new(jar_path: jar, emitter: swapping_emitter)
                               .run(model: model, work_dir: dir, timeout: 90)
      assert result.complete, result.diagnostics.inspect
      assert_equal 4, result.graph.states.length
      assert_equal 8, result.graph.edges.length
      state_by_id = result.graph.states.to_h { |state| [state.id, state.values] }
      initial_id = result.graph.states.find { |state| state.values == { '@left' => 2 } }.id
      edge = result.graph.edges.find { |e| e.src == initial_id && e.label_id == 1 }
      refute_nil edge
      assert_equal({ '@left' => 0 }, state_by_id.fetch(edge.dst))
      # The unmodified Stock operation take(1) from 2 must land on 1.
      refute_equal({ '@left' => 1 }, state_by_id.fetch(edge.dst))
    end
  end
end

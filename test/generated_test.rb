# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../script/generated'

class GeneratedGraphTest < Minitest::Test
  def test_fixed_seed_hundred_model_real_ruby_tlc_suite
    assert_equal 0, GeneratedSuite.run(seed: GeneratedSuite::DEFAULT_SEED, count: 100)
  end

  def test_generator_covers_required_shapes_and_step_rules
    models = 100.times.map { |index| GeneratedSuite.model(GeneratedSuite::DEFAULT_SEED + index) }
    assert models.all? { |_source, config| config.fetch('step_rules').length == 1 }
    assert models.all? { |_source, config| config.fetch('state').keys.length == 2 }
    assert models.any? { |source, _config| source.match?(/if @flag\s+if @count/) }
    assert models.any? { |source, _config| source.include?('@count = @count') }
  end
end

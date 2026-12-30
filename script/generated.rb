# frozen_string_literal: true

# Fixed-seed, real-engine graph comparison suite. Run from outputs/tla-rb:
#   ruby script/generated.rb [--seed N] [--count N] [--keep]
require 'fileutils'
require 'json'
require 'optparse'
require 'open3'
require 'tmpdir'
require 'rbconfig'

module GeneratedSuite
  ROOT = File.expand_path('..', __dir__)
  RUBY = ENV.fetch('TLA_RB_RUBY', RbConfig.ruby)
  DEFAULT_SEED = 20_261_230
  DEFAULT_COUNT = 100

  module_function

  def model(seed)
    random = Random.new(seed)
    init_flag = random.rand(2).zero? ? 'false' : 'true'
    limit = random.rand(1..3)
    branch = random.rand(3)
    body = case branch
           when 0
             "if @flag\n        @count = n\n      else\n        @count = 0\n      end"
           when 1
             "if @count < #{limit}\n        @count = n\n      end\n      @flag = !@flag"
           else
             "if @flag\n        if @count < #{limit}\n          @count = n\n        end\n      else\n        @flag = !@flag\n      end\n      @count = @count"
           end
    source = <<~RUBY
      class GeneratedModel
        def initialize
          @flag = #{init_flag}
          @count = 0
        end

        def advance(n)
          #{body.lines.map { |line| "  #{line}" }.join.rstrip}
        end

        def valid?
          @count >= 0
        end

        def stable?(n)
          @count <= 1
        end
      end
    RUBY
    config = {
      'version' => 1, 'source' => 'model.rb', 'class' => 'GeneratedModel',
      'state' => { '@flag' => [false, true], '@count' => [0, 1] },
      'actions' => { 'advance' => { 'n' => [0, 1] } },
      'invariants' => ['valid?'],
      'step_rules' => [{ 'method' => 'stable?', 'action' => 'advance', 'before' => [] }]
    }
    [source, config]
  end

  def run(seed: DEFAULT_SEED, count: DEFAULT_COUNT, keep: false)
    raise ArgumentError, 'count must be positive' unless count.positive?
    jar = ENV['TLA_RB_TLC_JAR'] || File.expand_path('../../work/tla2tools.jar', ROOT)
    raise "TLC jar missing: #{jar}" unless File.file?(jar)
    ENV['TLA_RB_TLC_JAR'] = jar
    failures = []
    Dir.mktmpdir('tla-rb-generated-') do |base|
      count.times do |index|
        if index.zero? || (index + 1).modulo(10).zero? || index == count - 1
          warn "generated suite: #{index + 1}/#{count}"
        end
        case_seed = seed + index
        dir = File.join(base, format('case-%03d', index + 1))
        FileUtils.mkdir_p(dir)
        source, config = model(case_seed)
        File.write(File.join(dir, 'model.rb'), source)
        File.write(File.join(dir, 'model.json'), JSON.pretty_generate(config))
        out = File.join(dir, 'out')
        command = [RUBY, File.join(ROOT, 'exe', 'tla-rb'), 'check', '--engine', 'dual',
                   '--format', 'json', '--out', out, File.join(dir, 'model.json')]
        stdout, stderr, status = Open3.capture3({ 'TLA_RB_TLC_JAR' => jar }, *command, chdir: ROOT)
        result = begin
          JSON.parse(stdout)
        rescue JSON::ParserError => e
          { 'raw_stdout' => stdout[0, 2_000], 'parse_error' => e.message }
        end
        next if status.success? && result['status'] == 'pass' && result['comparison'] == 'matched'

        failure = { seed: case_seed, exit_code: status.exitstatus, result: result, stderr: stderr,
                    source: source, config: config }
        failures << failure
        if failures.length == 1
          saved = File.expand_path(File.join('..', '..', 'work', 'generated-failures', "run-#{seed}-#{count}", "seed-#{case_seed}"), ROOT)
          FileUtils.mkdir_p(saved)
          File.write(File.join(saved, 'model.rb'), source)
          File.write(File.join(saved, 'model.json'), JSON.pretty_generate(config))
          File.write(File.join(saved, 'result.json'), JSON.pretty_generate(result))
          File.write(File.join(saved, 'stderr.log'), stderr)
          FileUtils.cp_r(out, File.join(saved, 'out')) if Dir.exist?(out)
        end
      end
    end
    earliest = failures.first
    # The first failure is the smallest failing seed in this consecutive run
    # because cases are checked in ascending order. Retain only that case.
    puts JSON.pretty_generate(seed: seed, cases: count, passed: count - failures.length,
                              failures: failures.map { |f| { seed: f[:seed], exit_code: f[:exit_code], result: f[:result] } },
                              earliest_failure_seed_in_range: earliest&.fetch(:seed),
                              retained: failures.empty? ? nil : "work/generated-failures/run-#{seed}-#{count}/")
    keep # reserved for callers that want the interface to stay stable
    failures.empty? ? 0 : 1
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: GeneratedSuite::DEFAULT_SEED, count: GeneratedSuite::DEFAULT_COUNT, keep: false }
  OptionParser.new do |parser|
    parser.on('--seed N', Integer) { |v| options[:seed] = v }
    parser.on('--count N', Integer) { |v| options[:count] = v }
    parser.on('--keep') { options[:keep] = true }
  end.parse!
  exit GeneratedSuite.run(**options)
end

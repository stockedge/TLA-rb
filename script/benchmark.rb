# frozen_string_literal: true

# Measures end-to-end dual checks without treating a model-only run as a pass.
# Run from outputs/tla-rb: ruby script/benchmark.rb [--output PATH]
require 'json'
require 'digest'
require 'open3'
require 'optparse'
require 'time'
require 'tmpdir'
require 'rbconfig'

ROOT = File.expand_path('..', __dir__)
RUBY_BIN = ENV.fetch('TLA_RB_RUBY', RbConfig.ruby)
JAR = ENV['TLA_RB_TLC_JAR'] || File.expand_path('../../work/tla2tools.jar', ROOT)

def write_case(dir, name, source, config)
  File.write(File.join(dir, "#{name}.rb"), source)
  config = config.merge('source' => "#{name}.rb")
  path = File.join(dir, "#{name}.json")
  File.write(path, JSON.pretty_generate(config))
  path
end

def benchmark_case(name, config_path, jar, engine:)
  out_dir = File.join(File.dirname(config_path), "out-#{name}-#{engine}")
  command = [RUBY_BIN, File.join(ROOT, 'exe', 'tla-rb'), 'check', '--engine', engine,
             '--format', 'json', '--out', out_dir, config_path]
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  peak_bytes = 0
  stdout = stderr = nil
  status = nil
  Open3.popen3({ 'TLA_RB_TLC_JAR' => jar }, *command, chdir: ROOT) do |stdin, out, err, waiter|
    stdin.close
    out_reader = Thread.new { out.read }
    err_reader = Thread.new { err.read }
    loop do
      begin
        if RUBY_PLATFORM.match?(/mswin|mingw/)
          line = `powershell -NoProfile -Command "(Get-Process -Id #{waiter.pid} -ErrorAction SilentlyContinue).WorkingSet64"`.strip
          peak_bytes = [peak_bytes, Integer(line)].max unless line.empty?
        else
          rss = `ps -o rss= -p #{waiter.pid}`.to_i * 1024
          peak_bytes = [peak_bytes, rss].max
        end
      rescue ArgumentError
        # The process may have exited between sampling and reading its metrics.
      end
      break unless waiter.alive?
      sleep 0.05
    end
    status = waiter.value
    stdout = out_reader.value
    stderr = err_reader.value
  end
  elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
  begin
    result = JSON.parse(stdout)
  rescue JSON::ParserError
    result = { 'status' => 'unparseable', 'stdout' => stdout[0, 2_000], 'stderr' => stderr[0, 2_000] }
  end
  { name: name, engine: engine, elapsed_ms: elapsed_ms, peak_working_set_bytes: peak_bytes.nonzero?,
    peak_working_set_scope: 'top-level CLI process only; child Java/TLC process is excluded',
    exit_code: status.exitstatus, status: result['status'], comparison: result['comparison'],
    counts: result['counts'], assurance: result['assurance'],
    command: ['tla-rb', 'check', '--engine', engine, '--format', 'json', File.basename(config_path)] }
end

def cases(dir)
  stock_source = File.read(File.join(ROOT, 'examples', 'stock.rb')).sub('if @left > 0', 'if @left >= n')
  stock_config = JSON.parse(File.read(File.join(ROOT, 'examples', 'stock.tla.json')))
  stock_config['state']['@left'] = [0, 1, 2]
  stock = write_case(dir, 'stock', stock_source, stock_config)

  count_source = <<~RUBY
    class Bench100
      def initialize; @count = 0; end
      def advance(n)
        if @count < 99
          @count = @count + n
        end
      end
      def valid?; @count <= 99; end
    end
  RUBY
  count_config = { 'version' => 1, 'class' => 'Bench100', 'state' => { '@count' => (0..99).to_a },
                   'actions' => { 'advance' => { 'n' => [1] } }, 'invariants' => ['valid?'] }
  large = write_case(dir, 'max-100', count_source, count_config)
  [ ['stock', stock], ['max-100', large] ].flat_map do |name, path|
    %w[ruby tlc dual].map { |engine| [name, path, engine] }
  end
end

options = { output: nil }
OptionParser.new { |p| p.on('--output PATH') { |v| options[:output] = v } }.parse!
abort "TLC jar missing: #{JAR}" unless File.file?(JAR)
ENV['TLA_RB_TLC_JAR'] = JAR
report = nil
Dir.mktmpdir('tla-rb-benchmark-') do |dir|
  report = cases(dir).map { |name, path, engine| benchmark_case(name, path, JAR, engine: engine) }
end
document = { generated_at: Time.now.utc.iso8601, ruby: RUBY_BIN, jar: JAR,
             jar_sha256: Digest::SHA256.file(JAR).hexdigest, java: `java -version 2>&1`.lines.first&.strip,
             measurements: report }
if options[:output]
  File.write(options[:output], JSON.pretty_generate(document) + "\n")
end
puts JSON.pretty_generate(document)
expected = {
  'ruby' => ['ruby_verified', 'not_requested'],
  'tlc' => ['model_verified', 'not_requested'],
  'dual' => ['cross_verified', 'matched']
}
exit(report.all? do |row|
  assurance, comparison = expected.fetch(row[:engine])
  row[:exit_code] == 0 && row[:status] == 'pass' && row[:assurance] == assurance && row[:comparison] == comparison
end ? 0 : 1)

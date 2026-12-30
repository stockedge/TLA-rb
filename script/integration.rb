# frozen_string_literal: true

require 'json'
require 'open3'
require 'tmpdir'
require 'fileutils'
require 'rbconfig'

abort 'TLA_RB_TLC_JAR must point to a local TLC jar' unless ENV['TLA_RB_TLC_JAR'] && File.file?(ENV['TLA_RB_TLC_JAR'])

root = File.expand_path('..', __dir__)
exe = File.join(root, 'exe', 'tla-rb')
fixture = File.join(root, 'test', 'fixtures', 'regression')
expectations = {
  'stock_fixed' => { status: 'pass', states: 3, edges: 6, raw: 7 },
  'stock_original' => { status: 'violation', states: 4, edges: 8, raw: 9 }
}

run_checks = lambda do |out_root|
  FileUtils.mkdir_p(out_root)
  expectations.each do |model, expected|
    %w[ruby tlc dual].each do |engine|
      config = File.join(fixture, "#{model}.json")
      out = File.join(out_root, "#{model}-#{engine}")
      stdout, stderr, process = Open3.capture3(ENV.to_h, RbConfig.ruby, exe, 'check', config,
                                               '--engine', engine, '--out', out, '--format', 'json')
      raise "#{model}/#{engine} failed to emit JSON: #{stderr}\n#{stdout}" unless process && [0, 1].include?(process.exitstatus) && JSON.parse(stdout)
      result = JSON.parse(stdout)
      File.write(File.join(out, 'command.stdout.json'), stdout)
      File.write(File.join(out, 'command.stderr.log'), stderr)
      expected_exit = expected[:status] == 'pass' ? 0 : 1
      raise "#{model}/#{engine}: exit #{process.exitstatus}, expected #{expected_exit}; #{result.inspect}" unless process.exitstatus == expected_exit
      raise "#{model}/#{engine}: unexpected verdict" unless result['status'] == expected[:status]
      raise "#{model}/#{engine}: graph counts differ" unless result.dig('counts', 'states') == expected[:states] && result.dig('counts', 'edges') == expected[:edges]
      raise "#{model}/#{engine}: wrong comparison" unless result['comparison'] == (engine == 'dual' ? 'matched' : 'not_requested')
      if engine == 'tlc'
        raise "#{model}: wrong raw TLC count" unless result.dig('counts', 'tlc_raw') == expected[:raw]
        raise "#{model}: Ruby started for TLC plan" unless result.dig('engines', 'ruby', 'started') == false
      elsif engine == 'ruby'
        raise "#{model}: TLC started for Ruby plan" unless result.dig('engines', 'tlc', 'started') == false
      end
      if expected[:status] == 'violation'
        want_witness = engine == 'tlc' ? 'model_confirmed' : 'confirmed'
        raise "#{model}/#{engine}: witness was not confirmed" unless result.dig('witness', 'kind') == want_witness
      end
      puts "#{model} #{engine}: #{result['status']} (#{expected[:states]} states, #{expected[:edges]} edges)"
    end
  end
end

if ENV['TLA_RB_INTEGRATION_OUTPUT']
  run_checks.call(File.expand_path(ENV.fetch('TLA_RB_INTEGRATION_OUTPUT')))
else
  Dir.mktmpdir('tla-rb-integration-') { |out_root| run_checks.call(out_root) }
end

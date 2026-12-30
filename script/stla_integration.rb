# frozen_string_literal: true

require 'json'
require 'open3'
require 'tmpdir'
require 'fileutils'
require 'rbconfig'
require 'pathname'
require 'digest'

stla_bin = ENV['TLA_RB_STLA_BIN']
abort 'TLA_RB_STLA_BIN must be an absolute path to the sTLA executable' unless stla_bin && Pathname.new(stla_bin).absolute?
abort "sTLA executable not found: #{stla_bin}" unless File.file?(stla_bin)

root = File.expand_path('..', __dir__)
exe = File.join(root, 'exe', 'tla-rb')
fixture_dir = File.join(root, 'test', 'fixtures', 'regression')
expectations = {
  'stock_fixed' => { status: 'pass', states: 3, edges: 6, raw: 7 },
  'stock_original' => { status: 'violation', states: 4, edges: 8, raw: 9 }
}

# An empty PATH makes accidental Java lookup impossible. Both Ruby and sTLA are
# launched by absolute path, and TLA_RB_TLC_JAR is deliberately absent.
child_env = ENV.to_h
child_env['TLA_RB_TLC_JAR'] = nil
child_env['TLA_RB_STLA_BIN'] = File.realpath(stla_bin)
child_env['PATH'] = ''

Dir.mktmpdir('tla-rb-stla-integration-') do |out_root|
  expectations.each do |model, expected|
    %w[tlc dual].each do |engine|
      config = File.join(fixture_dir, "#{model}.json")
      out = File.join(out_root, "#{model}-#{engine}")
      stdout, stderr, process = Open3.capture3(child_env, RbConfig.ruby, exe, 'check', config,
                                               '--engine', engine, '--out', out, '--format', 'json')
      raise "#{model}/#{engine} failed to emit JSON (#{process&.exitstatus}): #{stderr}\n#{stdout}" unless process && [0, 1].include?(process.exitstatus) && !stdout.empty?

      result = JSON.parse(stdout)
      expected_exit = expected[:status] == 'pass' ? 0 : 1
      raise "#{model}/#{engine}: exit #{process.exitstatus}, expected #{expected_exit}" unless process.exitstatus == expected_exit
      raise "#{model}/#{engine}: unexpected verdict #{result['status'].inspect}" unless result['status'] == expected[:status]
      raise "#{model}/#{engine}: graph counts differ" unless result.dig('counts', 'states') == expected[:states] && result.dig('counts', 'edges') == expected[:edges]
      raise "#{model}/#{engine}: unexpected comparison" unless result['comparison'] == (engine == 'dual' ? 'matched' : 'not_requested')
      expected_sha = Digest::SHA256.file(stla_bin).hexdigest
      manifest = JSON.parse(File.read(File.join(out, 'manifest.json')))
      raise "#{model}/#{engine}: manifest backend is not sTLA" unless manifest['backend'] == 'stla'
      raise "#{model}/#{engine}: sTLA executable digest differs" unless manifest['stla_binary_sha256'] == expected_sha
      raise "#{model}/#{engine}: sTLA backend was not selected" unless result.dig('engines', 'tlc', 'backend') == 'stla'
      raise "#{model}/#{engine}: TLC backend did not complete" unless result.dig('engines', 'tlc', 'started') == true && result.dig('engines', 'tlc', 'complete') == true
      raise "#{model}/#{engine}: raw sTLA state count differs" unless result.dig('counts', 'tlc_raw') == expected[:raw]

      if engine == 'tlc'
        raise "#{model}: Ruby unexpectedly started for TLC plan" unless result.dig('engines', 'ruby', 'started') == false
      else
        raise "#{model}: Ruby engine did not complete for dual plan" unless result.dig('engines', 'ruby', 'started') == true && result.dig('engines', 'ruby', 'complete') == true
      end
      if expected[:status] == 'violation'
        want_witness = engine == 'tlc' ? 'model_confirmed' : 'confirmed'
        raise "#{model}/#{engine}: witness was not confirmed" unless result.dig('witness', 'kind') == want_witness
      end

      puts "#{model} #{engine}: #{result['status']} via sTLA (#{expected[:states]} states, #{expected[:edges]} edges)"
    end
  end
end

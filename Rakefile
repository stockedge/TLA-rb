# frozen_string_literal: true

require 'rake/testtask'
require 'rbconfig'
require 'tmpdir'
require 'rubygems'

Rake::TestTask.new(:test) do |task|
  task.libs << 'lib'
  task.pattern = 'test/*_test.rb'
end

task default: :test

desc 'Run real Ruby, TLC, and dual Stock checks (requires TLA_RB_TLC_JAR)'
task :integration do
  sh RbConfig.ruby, 'script/integration.rb'
end

desc 'Build and install the gem in a temporary local gem home'
task :gem_check do
  Dir.mktmpdir('tla-rb-gem-check-') do |tmp|
    gem_file = File.join(tmp, 'tla-rb-0.3.0.gem')
    gem_home = File.join(tmp, 'gems')
    sh RbConfig.ruby, '-S', 'gem', 'build', 'tla-rb.gemspec', '--output', gem_file
    install_env = { 'GEM_HOME' => gem_home, 'GEM_PATH' => ([gem_home] + Gem.path).join(File::PATH_SEPARATOR) }
    sh install_env, RbConfig.ruby, '-S', 'gem', 'install', gem_file, '--local', '--no-document', '--ignore-dependencies', '--install-dir', gem_home
    gem_path = ([gem_home] + Gem.path).join(File::PATH_SEPARATOR)
    sh({ 'GEM_HOME' => gem_home, 'GEM_PATH' => gem_path }, RbConfig.ruby, '-e', "gem 'tla-rb', '0.3.0'; require 'tla_rb'; abort unless TlaRb::VERSION == '0.3.0'; puts [TlaRb::VERSION, Prism::VERSION].join(' / Prism ')")
  end
end

# frozen_string_literal: true

require 'rubygems'
gem 'prism', '>= 1.5', '< 3'

require_relative "tla_rb/version"

module TlaRb
  class Error < StandardError
    attr_reader :diagnostics

    def initialize(message, diagnostics: [])
      super(message)
      @diagnostics = diagnostics
    end
  end

  class Invalid < Error; end
  class Unsupported < Error; end
  class RuntimeFailure < Error; end
end

require_relative "tla_rb/core"
require_relative "tla_rb/tlc"
require_relative "tla_rb/cli"

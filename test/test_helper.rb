# frozen_string_literal: true

$VERBOSE = true

require "warning"

# Enable all opt-in warning categories. Warning.categories is available
# since Ruby 3.4; on older Rubies this is a no-op.
if Warning.respond_to?(:categories)
  (Warning.categories - %i[experimental]).each do |cat|
    Warning[cat] = true
  end
end

Warning.process do |warning|
  next unless warning.include?(Dir.pwd)

  raise "Warning in your code: #{warning}"
end

ENV["KARAFKA_ENV"] = "test"
$LOAD_PATH.unshift(File.dirname(__FILE__))
$LOAD_PATH.unshift(File.join(File.dirname(__FILE__), "..", "lib"))

%w[
  tempfile
  securerandom
].each do |lib|
  require lib
end

# Coverage runs only on Ruby 4.1. The Gemfile does not install SimpleCov on other versions
if RUBY_ENGINE == "ruby" && RUBY_VERSION.start_with?("4.1.")
  require "simplecov"

  # Don't include unnecessary stuff into rcov
  SimpleCov.start do
    skip "/vendor/"
    skip "/gems/"
    skip "/.bundle/"
    skip "/doc/"
    skip "/test/"
    skip "/config/"
    skip "/patches/"
    merge_timeout 600
    enable_coverage :branch
  end

  SimpleCov.minimum_coverage(98.8)
end

require "minitest/autorun"
require "minitest/spec"

Dir["#{File.dirname(__FILE__)}/support/**/*.rb"]
  .each { |f| require f }

require "karafka-core"

# Allow `context` as an alias for `describe` in minitest/spec
Minitest::Spec.class_eval do
  class << self
    alias_method :context, :describe
  end
end

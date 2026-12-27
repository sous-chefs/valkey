# frozen_string_literal: true

require 'chefspec'
require 'chefspec/policyfile'

RSpec.configure do |config|
  config.color = true
  config.formatter = :documentation
  config.log_level = :error
end

# Temporary hosted-runner timing probe. Report code locations only.
if ENV['GITHUB_ACTIONS']
  Thread.new do
    samples = Hash.new(0)
    150.times do
      sleep 0.2
      locations = Thread.main.backtrace_locations(0, 20) || []
      samples[locations.first(8).map { |frame| "#{File.basename(frame.path)}:#{frame.lineno}:#{frame.base_label}" }.join(' ')] += 1
    end
    samples.sort_by { |_, count| -count }.first(12).each { |stack, count| warn "VALKEY_PROFILE #{count} #{stack}" }
  end
end

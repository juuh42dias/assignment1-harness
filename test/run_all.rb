# frozen_string_literal: true

require "minitest/autorun"

Dir[File.join(__dir__, "test_*.rb")].sort.each do |file|
  next if File.basename(file) == "test_helper.rb"

  require file
end

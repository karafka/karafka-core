# frozen_string_literal: true

module Karafka
  module Core
    # Namespace that encapsulates all the internal errors of Karafka::Core
    module Errors
      # Base class for all the Karafka::Core internal errors
      BaseError = Class.new(StandardError)

      # Raised when a setting name is reserved for the node internal state or already taken
      InvalidSettingNameError = Class.new(BaseError)

      # Raised when a contract rule is defined where it is not allowed
      InvalidRuleError = Class.new(BaseError)

      # Raised when we want to use an event that was not registered
      EventNotRegisteredError = Class.new(BaseError)
    end
  end
end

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

      # Raised when more than one subscriber raised on the same event. The first error is also the
      # `#cause` of this one
      class InstrumentationSubscriberError < BaseError
        # @return [Array<Exception>] errors of all the subscribers, in the order they were raised
        attr_reader :exceptions

        # @param exceptions [Array<Exception>] errors raised by the subscribers
        def initialize(exceptions)
          @exceptions = exceptions
          names = exceptions.map { |exception| exception.class.name }

          super("Exception(s) occurred within instrumentation subscribers: #{names.join(", ")}")
        end
      end
    end
  end
end

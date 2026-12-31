# frozen_string_literal: true

module Karafka
  module Core
    module Monitoring
      # A simple notifications layer for Karafka ecosystem that aims to provide API compatible
      # with both `ActiveSupport::Notifications` and `dry-monitor`.
      #
      # We do not use any of them by default as our use-case is fairly simple and we do not want
      # to have too many external dependencies.
      class Notifications
        include Core::Helpers::Time

        attr_reader :name, :listeners

        # Alias of `Errors::EventNotRegisteredError`, kept for existing rescues
        EventNotRegistered = Errors::EventNotRegisteredError

        # Empty hash for internal referencing
        EMPTY_HASH = {}.freeze

        private_constant :EMPTY_HASH

        def initialize
          @listeners = {}
          @mutex = Mutex.new
          # This allows us to optimize the method calling lookups
          @events_methods_map = {}
        end

        # @return [Array<String>] list of available events
        def available_events
          @events_methods_map.keys
        end

        # Registers a new event on which we can publish
        #
        # Registering an already registered event is a no-op: it keeps the listeners already
        # subscribed to it.
        #
        # @param event_id [String] event id
        def register_event(event_id)
          @mutex.synchronize do
            return if @listeners.key?(event_id)

            # Copy-on-write: #instrument reads both Hashes without the lock, and on JRuby a Hash
            # that grows while another thread reads it can return nil for a registered key. The
            # methods map goes first, so an event visible in @listeners always has its method.
            @events_methods_map = @events_methods_map.merge(
              event_id => :"on_#{event_id.to_s.tr(".", "_")}"
            )
            @listeners = @listeners.merge(event_id => [])
          end
        end

        # Clears all the subscribed listeners. If given an event, only clear listeners for the given
        # event type.
        # @param event_id [String] the key of the event to clear listeners for.
        def clear(event_id = nil)
          @mutex.synchronize do
            # Copy-on-write: replace the Hash and the per-event arrays rather than mutating them in
            # place, so lock-free reads in #instrument and a dispatch iterating a previously
            # captured array are unaffected (see #register_event and #notify_listeners).
            unless event_id
              @listeners = @listeners.transform_values { [] }
              return
            end

            if @listeners.key?(event_id)
              @listeners = @listeners.merge(event_id => [])
              return
            end

            raise(Errors::EventNotRegisteredError, event_id)
          end
        end

        # Allows for subscription to an event
        # There are two ways you can subscribe: via block or via listener.
        #
        # @param event_id_or_listener [Object] event id when we want to subscribe to a particular
        #   event with a block or listener if we want to subscribe with general listener
        # @param block [Proc] block of code if we want to subscribe with it
        #
        # @example Subscribe using listener
        #   subscribe(MyListener.new)
        #
        # @example Subscribe via block
        #   subscribe do |event|
        #     puts event
        #   end
        def subscribe(event_id_or_listener, &block)
          @mutex.synchronize do
            if block
              event_id = event_id_or_listener

              raise Errors::EventNotRegisteredError, event_id unless @listeners.key?(event_id)

              # Copy-on-write: append by replacing the Hash and the array, never mutating the ones
              # a concurrent #instrument or dispatch may be reading (see #notify_listeners).
              @listeners = @listeners.merge(event_id => @listeners[event_id] + [block])
            else
              listener = event_id_or_listener

              listeners = @listeners.dup

              @listeners.each do |reg_event_id, event_listeners|
                next unless listener.respond_to?(@events_methods_map[reg_event_id])

                listeners[reg_event_id] = event_listeners + [listener]
              end

              @listeners = listeners
            end
          end
        end

        # Allows for unsubscription from events. This method will remove the listener/block from all
        # events where it's currently subscribed.
        #
        # @param listener_or_block [Object] listener object or block to remove from all events
        #
        # @example Unsubscribe using listener (removes from all events where it's subscribed)
        #   unsubscribe(my_listener)
        def unsubscribe(listener_or_block)
          @mutex.synchronize do
            # Copy-on-write: rebuild the Hash and each array without the listener instead of
            # deleting in place, so a dispatch iterating a previously captured array still sees
            # the full set.
            @listeners = @listeners.transform_values { |event_listeners| event_listeners - [listener_or_block] }
          end
        end

        # Allows for code instrumentation
        # Runs the provided code and sends the instrumentation details to all registered listeners
        #
        # @param event_id [String]
        # @param payload [Hash] payload for the instrumentation
        # @yield [Proc] instrumented code
        # @return [Object] whatever the provided block (if any) returns
        #
        # @raise [Exception] error of a subscriber that raised. All the other subscribers still
        #   get the event first, same as in `ActiveSupport::Notifications`
        # @raise [Errors::InstrumentationSubscriberError] when more than one subscriber raised
        #
        # @example Instrument some code
        #   instrument('sleeping') do
        #     sleep(1)
        #   end
        def instrument(event_id, payload = EMPTY_HASH)
          assigned_listeners = @listeners[event_id]

          # Allow for instrumentation of only events we registered. If listeners array does not
          # exist, it means the event was not registered.
          raise Errors::EventNotRegisteredError, event_id unless assigned_listeners

          if block_given?
            # No point in instrumentation when no one is listening
            # Since the outcome will be ignored, we may as well save on allocations
            # There are many events that happen often like (`message.acknowledged`) that most
            # users do not subscribe to. Such check prevents us from publishing events that would
            # not be used at all saving on time measurements and objects allocations
            return yield if assigned_listeners.empty?

            start = monotonic_now
            result = yield
            time = monotonic_now - start
          elsif assigned_listeners.empty?
            # Skip measuring or doing anything if no one listening
            return
          end

          event = Event.new(event_id, payload, time)

          notify_listeners(@events_methods_map[event_id], event, assigned_listeners)

          result
        end

        private

        # Notifies all assigned listeners about the event
        #
        # A listener that raises does not stop the others. Its error is raised once all of them
        # were notified, so one broken subscriber cannot hide events from the rest.
        #
        # @param method_name [Symbol] pre-resolved method name for object listeners
        # @param event [Event] event with payload to broadcast to listeners
        # @param assigned_listeners [Array] list of listeners to notify
        def notify_listeners(method_name, event, assigned_listeners)
          errors = nil

          assigned_listeners.each do |listener|
            if listener.is_a?(Proc)
              listener.call(event)
            else
              listener.send(method_name, event)
            end
          rescue Exception => e # rubocop:disable Lint/RescueException
            (errors ||= []) << e
          end

          raise_listeners_errors(errors) if errors
        end

        # @param errors [Array<Exception>] errors raised by the listeners, at least one
        def raise_listeners_errors(errors)
          # Wrapping an exit or an interrupt would let a regular `rescue` swallow it
          error = errors.find { |e| !e.is_a?(StandardError) }
          error ||= errors.first if errors.size == 1

          raise error if error

          raise Errors::InstrumentationSubscriberError.new(errors), cause: errors.first
        end
      end
    end
  end
end

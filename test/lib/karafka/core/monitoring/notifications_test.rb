# frozen_string_literal: true

describe_current do
  subject(:notifications) { described_class.new }

  let(:event_name) { "message.produced_async" }
  let(:event_not_registered_error) { Karafka::Core::Errors::EventNotRegisteredError }

  before { notifications.register_event(event_name) }

  describe "#register_event" do
    context "when the event is registered for the first time" do
      it "expect to make it available" do
        notifications.register_event("app.custom.event")

        assert_includes notifications.available_events, "app.custom.event"
      end
    end

    context "when re-registering an event that already has a block listener" do
      let(:received) { [] }

      before do
        notifications.subscribe(event_name) { |event| received << event[:n] }
        notifications.register_event(event_name)
      end

      it "expect to keep the block listener and still instrument it" do
        notifications.instrument(event_name, n: 1)
        notifications.instrument(event_name, n: 2)

        assert_equal [1, 2], received
      end
    end

    context "when re-registering an event that already has an object listener" do
      let(:listener_class) do
        Class.new do
          attr_reader :accu

          def initialize
            @accu = []
          end

          def on_message_produced_async(event)
            @accu << event[:n]
          end
        end
      end

      let(:listener) { listener_class.new }

      before do
        notifications.subscribe(listener)
        notifications.register_event(event_name)
      end

      it "expect to keep the object listener and still instrument it" do
        notifications.instrument(event_name, n: 1)
        notifications.instrument(event_name, n: 2)

        assert_equal [1, 2], listener.accu
      end
    end
  end

  describe "#instrument" do
    let(:result) { rand }
    let(:instrumentation) do
      notifications.instrument(
        event_name,
        call: self,
        error: StandardError
      ) { result }
    end

    it "expect to return blocks execution value" do
      assert_equal result, instrumentation
    end

    context "when we want to instrument event that was not registered" do
      it "expect to raise error" do
        expected_error = event_not_registered_error
        assert_raises(expected_error) { notifications.instrument("na") }
      end
    end
  end

  describe "#subscribe" do
    context "when we have a block based listener" do
      let(:subscription) { notifications.subscribe(event_name) { |_event| nil } }

      context "when we try to subscribe to an unsupported event" do
        it "expect to raise error" do
          expected_error = event_not_registered_error
          assert_raises(expected_error) { notifications.subscribe("na") { |_event| nil } }
        end
      end

      context "when we try to subscribe to a supported event" do
        let(:event_name) { "message.produced_async" }

        it { subscription }
      end
    end

    context "when we have an object listener" do
      let(:subscription) { notifications.subscribe(listener.new) }
      let(:listener) do
        Class.new do
          def on_message_produced_async(_event)
            true
          end
        end
      end

      it { subscription }
    end
  end

  describe "#unsubscribe" do
    context "when we have a block based listener" do
      let(:tracked) { [] }
      let(:block_listener) do
        proc do |event|
          tracked << event
        end
      end

      before do
        notifications.subscribe(event_name, &block_listener)
      end

      it "expect to remove the block from the event" do
        notifications.unsubscribe(block_listener)
        notifications.instrument(event_name)

        assert_empty tracked
      end

      context "when the same block is subscribed to multiple events" do
        let(:second_event) { "message.consumed" }

        before do
          notifications.register_event(second_event)
          notifications.subscribe(second_event, &block_listener)
        end

        it "expect to remove the block from all events" do
          notifications.unsubscribe(block_listener)
          notifications.instrument(event_name)
          notifications.instrument(second_event)

          assert_empty tracked
        end
      end
    end

    context "when we have an object listener" do
      let(:listener_class) do
        Class.new do
          attr_reader :accu

          def initialize
            @accu = []
          end

          def on_message_produced_async(event)
            @accu << event
          end

          def on_message_consumed(event)
            @accu << event
          end
        end
      end

      let(:listener) { listener_class.new }

      before do
        notifications.subscribe(listener)
      end

      it "expect to remove the listener from the event" do
        notifications.unsubscribe(listener)
        notifications.instrument(event_name)

        assert_empty listener.accu
      end

      context "when the listener is subscribed to multiple events" do
        let(:second_event) { "message.consumed" }

        before do
          notifications.register_event(second_event)
          notifications.subscribe(listener)
        end

        it "expect to remove the listener from all events" do
          notifications.unsubscribe(listener)
          notifications.instrument(event_name)
          notifications.instrument(second_event)

          assert_empty listener.accu
        end
      end
    end

    context "when trying to unsubscribe a listener that was never subscribed" do
      let(:unsubscribed_listener) do
        Class.new do
          def on_message_produced_async(_event)
            true
          end
        end.new
      end

      it "expect not to raise any errors" do
        notifications.unsubscribe(unsubscribed_listener)
      end
    end

    context "when multiple listeners are subscribed and we unsubscribe one" do
      let(:tracked_first) { [] }
      let(:tracked_second) { [] }

      let(:first_listener) do
        proc { |event| tracked_first << event }
      end

      let(:second_listener) do
        proc { |event| tracked_second << event }
      end

      before do
        notifications.subscribe(event_name, &first_listener)
        notifications.subscribe(event_name, &second_listener)
      end

      it "expect to only remove the specified listener" do
        notifications.unsubscribe(first_listener)
        notifications.instrument(event_name)

        assert_empty tracked_first
        refute_empty tracked_second
      end
    end
  end

  describe "#available_events" do
    it { assert_equal [event_name], notifications.available_events }
  end

  describe "#clear" do
    describe "without an argument" do
      before { notifications.subscribe(event_name) { raise } }

      it "expect not to raise any errors as after clearing subscription should no longer work" do
        notifications.clear
        notifications.instrument(event_name)
      end
    end

    describe "one event given" do
      let(:instrumented) { [] }

      before do
        notifications.register_event("some-other-event")
        notifications.subscribe(event_name) { instrumented.push(1) }
        notifications.subscribe("some-other-event") { instrumented.push(2) }
      end

      it "expect to only get one event" do
        notifications.clear("some-other-event")
        notifications.instrument(event_name)
        notifications.instrument("some-other-event")

        assert_equal [1], instrumented
      end
    end

    describe "clearing non-existing event" do
      it "expect to raise an error" do
        assert_raises(event_not_registered_error) {
          notifications.clear("some-nonexistent-event")
        }
      end

      it "expect to use the event id as the error message" do
        error = assert_raises(event_not_registered_error) {
          notifications.clear("some-nonexistent-event")
        }

        assert_equal "some-nonexistent-event", error.message
      end
    end
  end

  describe "subscription and instrumentation flow" do
    context "when we subscribe with a proc listener" do
      let(:tracked) { [] }

      before do
        notifications.subscribe(event_name) do |event|
          tracked << event
        end

        notifications.instrument(event_name)
      end

      it { assert_equal event_name, tracked[0].id }
    end

    context "when we subscribe with a class listener" do
      let(:listener_class) do
        Class.new do
          attr_reader :accu

          def initialize
            @accu = []
          end

          def on_message_produced_async(event)
            @accu << event
          end
        end
      end

      let(:listener) { listener_class.new }

      before do
        notifications.subscribe(listener)
        notifications.instrument(event_name)
      end

      it { assert_equal event_name, listener.accu[0].id }
    end
  end

  describe "when events are registered while other threads instrument" do
    let(:base_events) { Array.new(64) { |i| "base.#{i}" } }

    let(:listener) do
      events = base_events

      Class.new do
        events.each { |event| define_method(:"on_#{event.tr(".", "_")}") { |_event| nil } }
      end.new
    end

    it "expect instrumenting already registered events never to fail" do
      errors = Queue.new

      5.times do |round|
        bus = Karafka::Core::Monitoring::Notifications.new
        base_events.each { |event| bus.register_event(event) }
        bus.subscribe(listener)
        stop = false

        readers = Array.new(4) do |offset|
          Thread.new do
            i = offset

            until stop
              begin
                bus.instrument(base_events[i % base_events.size]) { i }
              rescue => e
                errors << e.class
              end

              i += 1
            end
          end
        end

        2_000.times { |i| bus.register_event("new.#{round}.#{i}") }
        stop = true
        readers.each(&:join)
      end

      assert_empty Array.new(errors.size) { errors.pop }.tally
    end
  end

  describe "when a listener unsubscribes during dispatch" do
    # Regression: a listener that unsubscribes itself (or an earlier listener) from within its
    # own handler must not cause the listener following it to be skipped. Notification iterates
    # over a snapshot of the listeners, so mutating the live array mid-dispatch is safe.
    let(:order) { [] }

    let(:detaching_listener) do
      accu = order
      notif = notifications

      Class.new do
        define_method(:on_message_produced_async) do |_event|
          accu << :detacher
          notif.unsubscribe(self)
        end
      end.new
    end

    let(:second_listener) do
      accu = order

      Class.new do
        define_method(:on_message_produced_async) do |_event|
          accu << :second
        end
      end.new
    end

    before do
      notifications.subscribe(detaching_listener)
      notifications.subscribe(second_listener)
      notifications.instrument(event_name)
    end

    it "still notifies the listener following the one that unsubscribed" do
      assert_equal %i[detacher second], order
    end
  end

  describe "when a listener raises during dispatch" do
    let(:order) { [] }
    let(:first_error) { StandardError.new("first") }
    let(:second_error) { ArgumentError.new("second") }

    let(:object_listener) do
      accu = order

      Class.new do
        define_method(:on_message_produced_async) { |_event| accu << :object }
      end.new
    end

    # Subscribes a block that notes it was called and raises
    def subscribe_raising(name, error)
      notifications.subscribe(event_name) do |_event|
        order << name
        raise error
      end
    end

    context "when it is the only listener" do
      before { subscribe_raising(:first, first_error) }

      it "expect to raise its error" do
        error = assert_raises(StandardError) { notifications.instrument(event_name) }

        assert_same first_error, error
      end
    end

    context "when there are listeners after it" do
      before do
        subscribe_raising(:first, first_error)
        notifications.subscribe(object_listener)
        notifications.subscribe(event_name) { order << :block }
      end

      it "expect to notify all of them and raise the original error after that" do
        error = assert_raises(StandardError) { notifications.instrument(event_name) }

        assert_same first_error, error
        assert_equal %i[first object block], order
      end

      it "expect to raise also when the event instruments a block" do
        error = assert_raises(StandardError) do
          notifications.instrument(event_name) { order << :code }
        end

        assert_same first_error, error
        assert_equal %i[code first object block], order
      end

      it "expect to notify them again on the next event" do
        2.times do
          assert_raises(StandardError) { notifications.instrument(event_name) }
        end

        assert_equal %i[first object block] * 2, order
      end
    end

    context "when more than one raises" do
      before do
        subscribe_raising(:first, first_error)
        subscribe_raising(:second, second_error)
        notifications.subscribe(object_listener)
      end

      it "expect to notify all of them and raise one error with all the others" do
        error = assert_raises(Karafka::Core::Errors::InstrumentationSubscriberError) do
          notifications.instrument(event_name)
        end

        assert_equal %i[first second object], order
        assert_equal [first_error, second_error], error.exceptions
        assert_same first_error, error.cause
        assert_includes error.message, "StandardError, ArgumentError"
      end
    end

    context "when one of the errors is not a StandardError" do
      let(:second_error) { SystemExit.new }

      before do
        subscribe_raising(:first, first_error)
        subscribe_raising(:second, second_error)
        notifications.subscribe(object_listener)
      end

      it "expect to notify all of them and raise it unwrapped" do
        error = assert_raises(SystemExit) { notifications.instrument(event_name) }

        assert_same second_error, error
        assert_equal %i[first second object], order
      end
    end
  end

  context "when rescuing with the legacy EventNotRegistered name" do
    it "expect it to be the same class as Errors::EventNotRegisteredError" do
      assert_same(
        Karafka::Core::Errors::EventNotRegisteredError,
        described_class::EventNotRegistered
      )
    end

    it "expect to catch an unregistered event with the event id as the message" do
      error = assert_raises(described_class::EventNotRegistered) do
        notifications.instrument("na")
      end

      assert_equal "na", error.message
    end
  end
end

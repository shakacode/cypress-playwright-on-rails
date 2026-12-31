# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'securerandom'
require 'cypress_on_rails/configuration'

module CypressOnRails
  # Times the work Rails does for the test runner. Does nothing unless
  # `config.profiler_enabled` is on; see docs/profiling.md.
  #
  # Timings nest: a scenario contains the factories it runs. Each one stores its
  # full duration (`ms`) and the part no nested timing covers (`own_ms`), so own
  # times can be added up without counting anything twice.
  module Profiler
    FACTORY_BOT_EVENT = 'factory_bot.run_factory'
    STATE_KEY = :cypress_on_rails_profiler
    FILE_PATTERN = 'timings-*.jsonl'

    # `source` is the notification payload a factory's timing came from.
    Timing = Struct.new(:category, :name, :source, :failed, :started_at, :nested_seconds)
    # `enclosing` is the timing of the command that made this request, if one did.
    State = Struct.new(:open_timings, :finished, :enclosing)

    @mutex = Mutex.new
    # Process ids repeat across CI containers, so they cannot name a file alone.
    @file_token = SecureRandom.hex(4)

    # Receives FactoryBot's own notifications, so factories a command or scenario
    # calls directly are timed too. Ignores factories run outside a timed request.
    module FactoryBotSubscriber
      def self.start(_event, _id, payload)
        return unless Profiler.measuring?
        # A request timeout while subscribing can leave this subscribed twice.
        return if Profiler.open_timing_from(payload)

        # FactoryBot has not checked the strategy yet, so it could be attributes sent by mistake.
        strategy = payload[:strategy].is_a?(Symbol) ? payload[:strategy] : 'custom'
        Profiler.start(Timing.new(:factory, "#{strategy} #{payload[:name]}", payload))
      end

      def self.finish(_event, _id, payload)
        timing = Profiler.open_timing_from(payload)
        Profiler.finish(timing, failed: payload.key?(:exception)) if timing
      end
    end

    class << self
      # Times a whole request when the profiler is on. The block may set `name` and
      # `failed` on the yielded timing. Returns the block's result.
      def measure_request(name, &block)
        timing = Timing.new(:response, name)
        return yield(timing) unless CypressOnRails.configuration.profiler_enabled?

        subscribe_to_factory_bot
        with_new_state { record(timing, &block) }
      end

      # Runs the block and returns its result, timing it as part of the current request.
      # Nothing is timed outside a timed request, such as in a thread a command started:
      # that time is already part of the command, so timing it would count it twice.
      def measure(category, name)
        return yield unless measuring?

        record(Timing.new(category, name)) { |_timing| yield }
      end

      def measuring?
        state.open_timings.any?
      end

      def open_timing_from(payload)
        state.open_timings.reverse_each.find { |timing| timing.source.equal?(payload) }
      end

      def start(timing)
        timing.nested_seconds = 0.0
        timing.started_at = monotonic_time # before the push, so an open timing always has it
        state.open_timings.push(timing)
      end

      # A request timeout arrives from another thread and could stop this half-way, with
      # totals that no longer add up, so it waits until this is done. It is then raised as
      # `handle_interrupt` ends, hence the `ensure`: a finished request is still saved.
      def finish(timing, failed:)
        events = nil
        Thread.handle_interrupt(Exception => :never) { events = close(timing, failed) }
      ensure
        write(events) if events
      end

      private

      # Returns what to save once the request's own timing has ended, so that does not include saving.
      def close(timing, failed)
        finished_at = monotonic_time
        index = state.open_timings.rindex { |open_timing| open_timing.equal?(timing) }
        return unless index

        # Also drops timings left open inside this one: a factory that another subscriber
        # broke as it started never finishes. What ran under them still ran inside this one.
        _timing, *abandoned = state.open_timings.slice!(index..)
        timing.nested_seconds += abandoned.sum(&:nested_seconds)
        seconds = finished_at - timing.started_at
        state.finished << event(timing, seconds, failed || timing.failed)

        parent = state.open_timings.last || state.enclosing
        parent.nested_seconds += seconds if parent
        return if state.open_timings.any?

        state.finished.tap { state.finished = [] }
      end

      def record(timing)
        start(timing)
        completed = false
        result = yield(timing)
        completed = true
        result
      ensure
        # Not a rescue: a request timeout may unwind with a throw, which no rescue sees.
        finish(timing, failed: !completed)
      end

      # Servers reuse threads, so a request must not see what an interrupted one left behind.
      def with_new_state
        previous = Thread.current[STATE_KEY]
        Thread.current[STATE_KEY] = State.new([], [], previous&.open_timings&.last)
        yield
      ensure
        Thread.current[STATE_KEY] = previous
      end

      # Thread.current[] is local to the fiber, so concurrent requests stay apart.
      def state
        Thread.current[STATE_KEY] ||= State.new([], [])
      end

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def event(timing, seconds, failed)
        { category: timing.category, name: timing.name.to_s, ms: milliseconds(seconds),
          own_ms: milliseconds(seconds - timing.nested_seconds), failed: failed ? true : false }
      end

      def milliseconds(seconds)
        (seconds * 1000).round(3)
      end

      # Loads ActiveSupport's notifications, because in a Rack app the first command may be
      # what loads FactoryBot. Without ActiveSupport there is no FactoryBot to time.
      def subscribe_to_factory_bot
        return if @subscribed # before the lock, which a request saving its timings may hold

        @mutex.synchronize do
          return if @subscribed

          require 'active_support'
          require 'active_support/notifications'
          ActiveSupport::Notifications.subscribe(FACTORY_BOT_EVENT, FactoryBotSubscriber)
          @subscribed = true # only now, so a request timeout during loading does not end the attempts
        rescue LoadError
          @subscribed = true
        end
      end

      # Profiling must never fail a test, so an unwritable folder only logs.
      def write(events)
        folder = File.expand_path(CypressOnRails.configuration.profiler_folder)
        path = File.join(folder, "timings-#{Process.pid}-#{@file_token}.jsonl")
        lines = events.map { |event| "#{JSON.generate(event)}\n" }.join
        @mutex.synchronize do
          FileUtils.mkdir_p(folder)
          Thread.handle_interrupt(Exception => :never) { File.write(path, lines, mode: 'a') }
        end
      rescue SystemCallError, IOError, JSON::GeneratorError => e
        CypressOnRails.configuration.logger.warn("could not save profiler timings: #{e.message}")
      end
    end
  end
end

module MB
  module Sound
    # Opens the MIDI inputs that a loaded set's controller bindings name
    # (`assign :"pad/filter/cutoff", cc: 22, input: "KRONOS"`, which `learn`
    # saves), so a fader taught yesterday turns its knob today.  Before
    # (2026-12-24), nothing did until the first `arm` or `learn` in the new
    # console: the binding was there, and nobody read the device.
    #
    # Only a live console's own session, on a device, opens any: a render, a
    # sandbox, a take's replay, and a script leave the devices alone.
    module BoundInputs
      # Seconds between looks for a device that isn't there yet, as for a
      # surface's.
      WATCH = SurfaceMethods::Console::WATCH

      # Waits on a thread of its own for inputs that aren't there yet, and opens
      # each as it appears, until all are open, unbound, or the session closed.
      class Waiting
        # The names waited for.
        attr_reader :names

        # +there+ says whether an input of a name is there, +open+ opens it
        # (true if it did).
        def initialize(session, names, there:, open:)
          @session = session
          @names = names.dup
          @there = there
          @open = open
        end

        # Looks once: true while something is left to wait for.
        def poll
          return false if @session.closed?

          @names &= BoundInputs.unread(@session)
          @names -= @names.select { |n| @there.(n) && @open.(n) }
          !@names.empty?
        end

        def start
          @thread = Thread.new do
            Thread.current.name = 'bound inputs'
            Thread.current.report_on_exception = false
            loop do
              sleep WATCH
              break unless poll
            end
          end
          self
        end

        def stop
          @thread&.kill
          @thread&.join(1)
          self
        end
      end

      # The inputs that bindings of +session+ name and nothing reads (nil: the
      # default input).
      def self.unread(session)
        controls = session.controls
        inputs = session.midi_inputs
        names = controls.bindings.map(&:device).uniq
        names << nil if session.knobs.each_value.any?(&:cc) # (`knob :cut, cc: 74` reads the default input)
        names.uniq.reject { |n| controls.devices[n]&.surface || !inputs[n]&.input.nil? }
      end

      private

      # Opens what +session+'s bindings need, says it in a line, and waits for
      # what isn't there.
      def open_bound_inputs(session)
        return unless bound_inputs_here?(session)

        names = BoundInputs.unread(session)
        there, missing = names.partition { |n| n.nil? || midi_source_there?(n) }
        opened = there.select { |n| open_bound_input(session, n) }
        # (no other set's are waited for)
        @bound_inputs_waiting&.stop
        @bound_inputs_waiting = missing.empty? ? nil : Waiting.new(session, missing, there: method(:midi_source_there?), open: ->(n) { open_late_input(session, n) }).start
        parts = []
        parts << "opened #{bound_input_names(opened)}" unless opened.empty?
        parts << "#{bound_input_names(missing)} #{missing.length == 1 ? "isn't" : "aren't"} here yet and will be opened when #{missing.length == 1 ? 'it is' : 'they are'}" unless missing.empty?
        Internal.console_puts("MIDI for the set's knobs: #{parts.join('; ')}") unless parts.empty?
      end

      # True for the live console's own session, playing on a device.
      def bound_inputs_here?(session)
        MB::Sound.live? && !session.closed? && !session.midi_replaying? && !Session.context&.replaying? &&
          session.equal?(Session.with_context_fields(session: nil) { Session.existing }) && Internal.detect_output == :device
      end

      def bound_input_names(names) = names.map { |n| n ? n.inspect : 'the default input' }.join(', ')

      # True if a MIDI source that input name +name+ matches is there.
      def midi_source_there?(name)
        !MIDI::Input.find_port(name, kind: :input)[1].nil?
      rescue StandardError
        false # (no MIDI here now)
      end

      # Opens input +name+; true if it is open.  While something plays, the
      # output stays as it is (a console's first live input asks for the :low
      # profile: PlaybackMethods#live_midi_latency).
      def open_bound_input(session, name)
        if session.idle?
          attach_live_midi(session, name)
        else
          Session.with_context(session: session) { attach_live_midi(session, name, quiet: true) }
        end
        true
      rescue StandardError => e
        warn "The set's knobs on #{bound_input_names([name])}: no live MIDI input (#{e.class}: #{e.message})"
        false
      end

      # One that came later, opened from its own thread: said, whatever plays.
      def open_late_input(session, name)
        Session.with_context(session: session) { attach_live_midi(session, name, quiet: true) }
        Internal.console_puts("MIDI for the set's knobs: opened #{name.inspect}, which is here now")
        true
      rescue StandardError
        false # (it looks again)
      end
    end
  end
end

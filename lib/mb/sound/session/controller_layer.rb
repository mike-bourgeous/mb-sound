module MB
  module Sound
    class Session
      # The Session's one controller layer (live knobs M2; Controls::Layer):
      # every MIDI input device's controller events, resolved to at most
      # one binding (the set's over the sound's over the device profile's)
      # and landing on their own frames before knobs advance.  Set bindings
      # are made by #learn (the next panel control moved, on any device)
      # and #assign (an address named); a knob's own `cc:` (its code's, a
      # rack document's, #bind_cc's) is the sound's binding; a device's
      # panel controls turn the panel its focus shows (Layer#device).
      module ControllerLayer
        # The Controls::Layer.
        attr_reader :controls

        # Binds controller +address+ (a Controls::Address, or the keywords
        # cc: 74, cc: [1, 33], nrpn: 129, rpn: 0, note: 36, bend: true,
        # pressure: true, with channel: 1-16) on MIDI input +input+ (a
        # device's name; nil for the default input) to knob +name+: a set
        # binding, saved with the set as this line.  It replaces what that
        # address had on that input.  +button+ :momentary (on while held)
        # or :toggle (each press flips) makes it a switch.  Returns the
        # Controls::Binding.
        #
        #     assign :"pad/filter/cutoff", cc: 22, input: 'KRONOS'
        def assign(name, address = nil, input: nil, channel: nil, button: nil, **addr)
          k = knob!(name)
          a = address ? Controls::Address.from(address, channel: channel) : Controls::Address.from(channel: channel, **addr)
          @controls.assign(k.name, a, device: input, button: button)
        end

        # Removes the set bindings on knob +name+ (on +input+ only, if
        # given).  Returns them.
        def unassign(name, input: nil)
          k = knob!(name)
          @controls.unassign(k.name, device: input)
        end

        # Lines for people (`controls`): devices, their focus, and the
        # set's bindings.
        def control_lines = @controls.lines

        # Points knob +k+ at the knob input for its own controller (cc:)
        # only where that input is a stream outside the Session's inputs
        # (#knob_midi set to one): the Session's own inputs reach knobs
        # through the controller layer.
        def listen_knob(k)
          k.listen(knob_midi) unless k.listening || knob_midi.is_a?(MidiInput)
          k
        end

        # Says +text+ on the console (a learn found its control).
        def controls_say(text)
          Internal.console_puts(text) if MB::Sound.live?
        end

        private

        def init_controller_layer
          @controls = Controls::Layer.new(self)
        end

        # The controller layer's share of a span (#render_span, after the
        # MIDI inputs are read and changes landed, before knobs advance).
        def dispatch_controls(frame, count)
          return if @midi_inputs.empty?
          @controls.dispatch(@midi_pump, frame, count)
        end
      end
    end
  end
end

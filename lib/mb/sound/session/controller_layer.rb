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
        # address had on that input.  +button+ :momentary (on while held),
        # :toggle (each press flips), or :unit_toggle (each message flips)
        # makes it a switch.  Returns the
        # Controls::Binding.
        #
        #     assign :"pad/filter/cutoff", cc: 22, input: 'KRONOS'
        #
        # A parameter path no knob has yet (a set document's line for a
        # sound that builds later) is bound as given: the binding moves it
        # once it exists.
        def assign(name, address = nil, input: nil, channel: nil, button: nil, bits: nil, **addr)
          a = address ? Controls::Address.from(address, channel: channel) : Controls::Address.from(channel: channel, **addr)
          b = @controls.assign(control_target(name), a, device: input, button: button, bits: bits)
          unless @controls.here?(b.device) || Thread.current[:mb_sound_loading_set]
            known = (@controls.devices.keys | midi_inputs.filter_map { |n, m| n if m.input && !m.wire_input? }).map { |k| k ? k.inspect : '(default input)' }
            controls_say("assign #{b.target.inspect}: #{b.device.inspect} isn't here yet#{" (devices: #{known.join(', ')})" unless known.empty?}; " \
                         "the binding waits for it (surface #{b.device.inspect}, profile: ... connects it)")
          end
          binding_changed(b.to_ruby)
          b
        end

        # Removes the set bindings on knob +name+ (on +input+ only, if
        # given).  Returns them.
        def unassign(name, input: nil)
          t = control_target(name)
          gone = @controls.unassign(t, device: input)
          raise ArgumentError, "unassign #{name.inspect}: nothing assigned or learned moves it#{" on #{input.inspect}" if input}" if gone.empty?
          binding_changed("unassign #{t.inspect}")
          gone
        end

        # Takes the set bindings moving knobs +names+ out (#untrack: the
        # track's knobs go with it), and a learn waiting for one, in the
        # running command, so undo puts the same bindings back and redo
        # takes them out again.  Returns the bindings taken.
        def drop_bindings(names)
          names = names.map(&:to_sym)
          names.each { |n| @controls.stop_learning(n) }
          gone = @controls.take_bindings(names)
          note_undo_extra(BindingDrop.new(@controls, names), gone, []) unless gone.empty?
          gone
        end

        # The undo participant of #drop_bindings: puts the bindings of a
        # state back (a list of Controls::Binding), or takes those moving
        # its knobs out (an empty list).
        class BindingDrop
          def initialize(controls, names)
            @controls = controls
            @names = names
          end

          def restore_undo_state(state)
            state.empty? ? @controls.take_bindings(@names) : @controls.put_bindings(state)
          end
        end

        # Notes that a binding changed (+label+, the line that did it): undo
        # doesn't step bindings back, so the next #undo says so instead of
        # reaching past them to an older change (#binding_changes_since_undo).
        def binding_changed(label)
          last = undo_steps.last
          @binding_changes = [] unless @binding_changes && @binding_changes.first[1].equal?(last)
          @binding_changes << [label, last]
        end

        # The binding changes made since the last undo step (labels), and
        # forgets them: undo reaching past them says so once.
        def binding_changes_since_undo
          list = @binding_changes or return []
          @binding_changes = nil
          last = undo_steps.last
          list.select { |_, step| step.equal?(last) }.map(&:first)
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

        # Says +text+ on the console (a learn found its control), from a
        # thread of its own: the layer runs on the render thread, which
        # never writes to the terminal.
        def controls_say(text)
          return unless MB::Sound.live?
          Thread.new { Internal.console_puts(text) }.name = 'controls say'
        end

        private

        # The knob name +name+ binds: a knob's, a parameter path's cell,
        # or a path as given while nothing holds it yet (said once).
        def control_target(name)
          k = knob_named(name) || (name.to_s.include?('/') && begin
            param_knob(name)
          rescue Knobs::AmbiguousPath
            raise
          rescue ArgumentError
            nil
          end)
          return k.name if k
          return knob!(name).name unless name.to_s.include?('/')
          controls_say("#{name.inspect}: no such parameter yet; its controller moves it once it exists")
          name.to_sym
        end

        def init_controller_layer
          @controls = Controls::Layer.new(self)
        end

        # The controller layer's share of a span (#render_span, after the
        # MIDI inputs are read and changes landed, before knobs advance).
        def dispatch_controls(frame, count)
          # (a hand's: the knobs of the sounds heard, Sounds)
          heard_view { @controls.dispatch(@midi_pump, frame, count) } unless @midi_inputs.empty?
          @controls.expire_learning(frame + count) # (a learn's wait ended in this span: Controls::Layer::LEARN_WAIT)
        end
      end
    end
  end
end

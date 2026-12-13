module MB
  module Sound
    module Surface
      # What a kind of control surface is (the device layer, under the
      # surface model): its controls, how its messages become model input,
      # how model output becomes its messages, its timing, and how it is set
      # up.  BControl::Profile is the first; a second device is a subclass
      # of this (in that device's own code, where its format names stay)
      # plus, at most, a mapping variant for what it lacks.  The model,
      # the mapping, and the session side do not change.  A profile
      # provides:
      #
      # - #name (for people), #ports (a Regexp matching its MIDI port
      #   names), #controls (Surface::Controls: id, role, index, kind,
      #   capabilities), #shift (the id of the key that is SHIFT, or nil);
      # - #decode(event): a MIDI::Event (decoded parameters included) as
      #   [control id, type, value, raw] for Model#input (types :value with
      #   0..1, :step, :press, :release, :hello), or nil for a message that
      #   is not its own (the model counts it as stray); #drop?(event) for
      #   messages it ignores on purpose (noise from an open pedal input);
      # - #transmit(feedback, control, what, value): writes a value (0..1) or
      #   an LED state (true/false) through a MIDI::Feedback;
      # - timing: #rates (MIDI::Feedback rates by kind), #quiet (seconds a
      #   control ignores host values after a touch), #guard(count) (seconds
      #   motors run after a host move of +count+ faders);
      # - setup: #setup(link) (bring the device into the state the profile
      #   expects; e.g. upload a generated preset), #sync(link) (ask for
      #   its current values), #reload(link) (`surface.reload`: the setup
      #   again, or the part of it that matters), and #status (lines for
      #   people);
      # - #decoder_options: the link's MIDI::ParamDecoder options (pair
      #   detection off unless the profile reads 14-bit controller pairs
      #   it does not know in advance; it may then take the decoder with
      #   #decoder= to ask what it detected).
      class Profile
        def name = self.class.name.split('::').last
        def ports = nil
        def controls = raise(NotImplementedError, "#{self.class} lists no controls")
        def shift = nil
        def decode(_event) = nil
        def drop?(_event) = false

        # Optional fast path: [id, type, value, raw] for one message's bytes
        # (a binary String) that is the profile's own, :part for a part of
        # one (an NRPN's first three), nil to let #decode read it as an
        # Event.  +state+ is a Hash the link keeps for it.  The Array may be
        # reused by the next call (the link reads it at once).
        def decode_raw(_bytes, _state) = nil
        def transmit(_feedback, _control, _what, _value) = nil
        def rates = MIDI::Feedback::RATES
        def quiet = 0.1
        def guard(_count = 1) = 0.25
        def setup(_link) = nil
        def reload(link) = setup(link)
        def decoder_options = { detect: :off }

        # Encoder ring styles (Surface::Restyler): #ring_style(kind) is the
        # device's style for a RingStyle kind (nil: rings it cannot set),
        # #unit_rings the styles the device shows by encoder number (as far
        # as the profile knows), #send_rings(link, { n => [style, value] })
        # sets them (each at +value+, 0..1) and returns a status line
        # starting with "sysex: sent" when it worked, #partial_uploads how
        # many times it was asked.
        # #base_rings the styles its setup gives by encoder number, and
        # #ring_style_name(style) the name the device shows for a style.
        def ring_style(_kind) = nil
        def base_rings = {}
        def ring_style_name(style) = style.to_s
        def unit_rings = {}
        def send_rings(_link, _changes) = nil
        def partial_uploads = 0
        def sync(_link) = nil
        def status = []

        # The control with +id+.
        def control(id) = controls_by_id.fetch(id) { raise ArgumentError, "#{name} has no control #{id.inspect}" }

        def controls_by_id
          @controls_by_id ||= controls.to_h { |c| [c.id, c] }.freeze
        end

        def initialize
          @controls_by_id = nil
        end

        def to_s = "#<#{self.class.name} #{controls.length} controls>"
        alias inspect to_s
      end
    end
  end
end

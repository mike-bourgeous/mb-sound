module MB
  module Sound
    module MIDI
      # The standard names of MIDI controllers (MIDI 1.0's control change
      # table with the General MIDI 2 sound controllers and effects
      # depths; midi-charts-2, 2026-12-12), for people reading what came
      # in: the terminal UI's controller history and CC chart footer
      # (UI::Panes::MidiCCHistory, MidiCCs), the MIDI pane's event log, and
      # bin/midi's plain lines.  Each named controller has a short name
      # ("Brightness") and its full standard one ("Sound Controller 5
      # (brightness)"); controllers 32 to 63 are the low bytes (LSB) of 0
      # to 31.  Unnamed (undefined) controllers have no name.
      #
      #     MB::Sound::MIDI::ControlNames.short(74)   # => "Brightness"
      #     MB::Sound::MIDI::ControlNames.full(74)    # => "Sound Controller 5 (brightness)"
      #     MB::Sound::MIDI::ControlNames.label(74)   # => "cc 74 Brightness"
      #     MB::Sound::MIDI::ControlNames.label(3)    # => "cc 3"
      #
      # Notes::GM_CONTROLS names the controllers its voice nodes read; a
      # spec checks that every one of those numbers is named here.
      module ControlNames
        # { number => [short name, full standard name] } for 0..31 and
        # 64..127 (32..63 come from 0..31 as their LSBs).
        BASE = {
          0 => ['Bank Select', 'Bank Select'],
          1 => ['Mod Wheel', 'Modulation Wheel'],
          2 => ['Breath', 'Breath Controller'],
          4 => ['Foot', 'Foot Controller'],
          5 => ['Portamento Time', 'Portamento Time'],
          6 => ['Data Entry', 'Data Entry'],
          7 => ['Volume', 'Channel Volume'],
          8 => ['Balance', 'Balance'],
          10 => ['Pan', 'Pan'],
          11 => ['Expression', 'Expression Controller'],
          12 => ['Effect 1', 'Effect Control 1'],
          13 => ['Effect 2', 'Effect Control 2'],
          16 => ['General 1', 'General Purpose Controller 1'],
          17 => ['General 2', 'General Purpose Controller 2'],
          18 => ['General 3', 'General Purpose Controller 3'],
          19 => ['General 4', 'General Purpose Controller 4'],
          64 => ['Sustain', 'Sustain Pedal (damper)'],
          65 => ['Portamento', 'Portamento On/Off'],
          66 => ['Sostenuto', 'Sostenuto Pedal'],
          67 => ['Soft Pedal', 'Soft Pedal'],
          68 => ['Legato', 'Legato Footswitch'],
          69 => ['Hold 2', 'Hold 2'],
          70 => ['Variation', 'Sound Controller 1 (sound variation)'],
          71 => ['Resonance', 'Sound Controller 2 (resonance / timbre)'],
          72 => ['Release Time', 'Sound Controller 3 (release time)'],
          73 => ['Attack Time', 'Sound Controller 4 (attack time)'],
          74 => ['Brightness', 'Sound Controller 5 (brightness / cutoff)'],
          75 => ['Decay Time', 'Sound Controller 6 (decay time)'],
          76 => ['Vibrato Rate', 'Sound Controller 7 (vibrato rate)'],
          77 => ['Vibrato Depth', 'Sound Controller 8 (vibrato depth)'],
          78 => ['Vibrato Delay', 'Sound Controller 9 (vibrato delay)'],
          79 => ['Sound Ctrl 10', 'Sound Controller 10'],
          80 => ['General 5', 'General Purpose Controller 5'],
          81 => ['General 6', 'General Purpose Controller 6'],
          82 => ['General 7', 'General Purpose Controller 7'],
          83 => ['General 8', 'General Purpose Controller 8'],
          84 => ['Portamento Ctrl', 'Portamento Control'],
          88 => ['Hi-Res Velocity', 'High Resolution Velocity Prefix'],
          91 => ['Reverb', 'Effects 1 Depth (reverb send)'],
          92 => ['Tremolo', 'Effects 2 Depth (tremolo)'],
          93 => ['Chorus', 'Effects 3 Depth (chorus send)'],
          94 => ['Detune', 'Effects 4 Depth (detune / celeste)'],
          95 => ['Phaser', 'Effects 5 Depth (phaser)'],
          96 => ['Data +1', 'Data Increment'],
          97 => ['Data -1', 'Data Decrement'],
          98 => ['NRPN LSB', 'Non-Registered Parameter Number LSB'],
          99 => ['NRPN MSB', 'Non-Registered Parameter Number MSB'],
          100 => ['RPN LSB', 'Registered Parameter Number LSB'],
          101 => ['RPN MSB', 'Registered Parameter Number MSB'],
          120 => ['All Sound Off', 'All Sound Off'],
          121 => ['Reset Controllers', 'Reset All Controllers'],
          122 => ['Local Control', 'Local Control On/Off'],
          123 => ['All Notes Off', 'All Notes Off'],
          124 => ['Omni Off', 'Omni Mode Off'],
          125 => ['Omni On', 'Omni Mode On'],
          126 => ['Mono On', 'Mono Mode On'],
          127 => ['Poly On', 'Poly Mode On'],
        }.freeze

        # Every named controller: BASE plus the LSBs (32..63) of 0..31.
        NAMES = BASE.merge(
          BASE.select { |n, _| n < 32 }.to_h { |n, (short, full)| [n + 32, ["#{short} LSB".freeze, "#{full} LSB".freeze].freeze] }
        ).transform_values { |pair| pair.map(&:freeze).freeze }.sort.to_h.freeze

        # "cc N" for each controller number, frozen (no Strings per draw).
        CC_TEXT = Array.new(128) { |n| "cc #{n}".freeze }.freeze

        # "cc N Name" (or "cc N" for unnamed ones), frozen.
        LABELS = Array.new(128) { |n| (NAMES[n] ? "cc #{n} #{NAMES[n][0]}" : CC_TEXT[n]).freeze }.freeze

        module_function

        # Controller +number+'s short name ("Brightness"), or nil.  (Not
        # #name: that is the Module's own.)
        def short(number)
          NAMES[number]&.first
        end

        # Controller +number+'s full standard name, or nil.
        def full(number)
          NAMES[number]&.last
        end

        # "cc 74 Brightness" (or "cc 3" for an unnamed controller), frozen.
        def label(number)
          LABELS.fetch(number)
        end

        # Registered parameters (RPN number as MSB * 128 + LSB => [short,
        # full]): MIDI 1.0's pitch bend sensitivity, fine and coarse tuning,
        # the MIDI Tuning Standard's tuning program and bank, CA-026's
        # modulation depth range, and the null function (127, 127).
        RPNS = {
          0 => ['Bend Range', 'Pitch Bend Sensitivity (semitones, cents)'],
          1 => ['Fine Tune', 'Channel Fine Tuning'],
          2 => ['Coarse Tune', 'Channel Coarse Tuning (semitones)'],
          3 => ['Tuning Program', 'Tuning Program Change'],
          4 => ['Tuning Bank', 'Tuning Bank Select'],
          5 => ['Mod Depth Range', 'Modulation Depth Range'],
          16_383 => ['Null', 'Null Function (no parameter)'],
        }.transform_values { |pair| pair.map(&:freeze).freeze }.freeze

        # A decoded parameter's short name: an RPN's standard name, a 14-bit
        # pair's controller name, the null NRPN's; nil for other NRPNs (the
        # manufacturer's).  +kind+ is :rpn, :nrpn, or :cc14 (MIDI::ParamNumber).
        def param_short(kind, number)
          case kind
          when :rpn then RPNS[number]&.first
          when :nrpn then number == 16_383 ? RPNS[number].first : nil
          when :cc14 then short(number)
          end
        end

        # A decoded parameter's full name (see #param_short), or nil.
        def param_full(kind, number)
          case kind
          when :rpn then RPNS[number]&.last
          when :nrpn then number == 16_383 ? RPNS[number].last : nil
          when :cc14 then full(number) && "#{full(number)} (14-bit, with #{number + 32})"
          end
        end

        # A decoded parameter's number as people read it: "nrpn 1:23" (the
        # number's MSB and LSB), "rpn 0:0", "cc 1+33" (a 14-bit pair).
        def param_number(kind, number)
          kind == :cc14 ? "cc #{number}+#{number + 32}" : "#{kind} #{number >> 7}:#{number & 127}"
        end

        # "rpn 0:0 Bend Range", "nrpn 1:23", "cc 1+33 Mod Wheel".
        def param_label(kind, number)
          name = param_short(kind, number)
          name ? "#{param_number(kind, number)} #{name}" : param_number(kind, number)
        end
      end
    end
  end
end

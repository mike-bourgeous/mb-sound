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
      #     MB::Sound::MIDI::ControlNames.full(74)    # => "Sound Controller 5 (brightness / cutoff)"
      #     MB::Sound::MIDI::ControlNames.label(74)   # => "cc 74 Brightness"
      #     MB::Sound::MIDI::ControlNames.label(3)    # => "cc 3"
      #
      # It is the one table of controller names (control-names-1; the
      # maintainer: "use a single shared control name table, with specific
      # users allowed to set a custom name that preserves export", and "I
      # like rubyisms on built-in types, like .merge").  SHORT and FULL are
      # plain frozen Hashes of number => String.  A user of the table whose
      # names reach a file format makes its own table where it lives, with
      # Hash#merge, and reads every name from it:
      #
      #     CONTROL_NAMES = MB::Sound::MIDI::ControlNames::SHORT.merge(1 => 'Modulation').freeze
      #     CONTROL_NAMES[1]    # => "Modulation" (ACID XML maps and control lists keep it)
      #     CONTROL_NAMES[74]   # => "Brightness" (the shared name)
      #
      # Notes::CONTROL_NAMES is such a table (Notes::GM_CONTROLS,
      # RESONANCE_AMOUNT, and Notes#cc read it); the sustain pedals and
      # ControlSpecs without a name read SHORT.  spec/lib/mb/sound/midi/
      # control_names_spec.rb lists every `SHORT.merge` table in lib/,
      # checks the built-in specs' exports against
      # spec/test_data/control_names_exports.txt, and finds no controller
      # name written into lib/ beside its number.
      module ControlNames
        # Number => short name ("Brightness") for 0..31 and 64..127.
        SHORT_BASE = {
          0 => 'Bank Select',
          1 => 'Mod Wheel',
          2 => 'Breath',
          4 => 'Foot',
          5 => 'Portamento Time',
          6 => 'Data Entry',
          7 => 'Volume',
          8 => 'Balance',
          10 => 'Pan',
          11 => 'Expression',
          12 => 'Effect 1',
          13 => 'Effect 2',
          16 => 'General 1',
          17 => 'General 2',
          18 => 'General 3',
          19 => 'General 4',
          64 => 'Sustain',
          65 => 'Portamento',
          66 => 'Sostenuto',
          67 => 'Soft Pedal',
          68 => 'Legato',
          69 => 'Hold 2',
          70 => 'Variation',
          71 => 'Resonance',
          72 => 'Release Time',
          73 => 'Attack Time',
          74 => 'Brightness',
          75 => 'Decay Time',
          76 => 'Vibrato Rate',
          77 => 'Vibrato Depth',
          78 => 'Vibrato Delay',
          79 => 'Sound Ctrl 10',
          80 => 'General 5',
          81 => 'General 6',
          82 => 'General 7',
          83 => 'General 8',
          84 => 'Portamento Ctrl',
          88 => 'Hi-Res Velocity',
          91 => 'Reverb Send',
          92 => 'Tremolo',
          93 => 'Chorus Send',
          94 => 'Detune',
          95 => 'Phaser',
          96 => 'Data +1',
          97 => 'Data -1',
          98 => 'NRPN LSB',
          99 => 'NRPN MSB',
          100 => 'RPN LSB',
          101 => 'RPN MSB',
          120 => 'All Sound Off',
          121 => 'Reset Controllers',
          122 => 'Local Control',
          123 => 'All Notes Off',
          124 => 'Omni Off',
          125 => 'Omni On',
          126 => 'Mono On',
          127 => 'Poly On',
        }.freeze
        private_constant :SHORT_BASE

        # Number => full standard name for 0..31 and 64..127.
        FULL_BASE = {
          0 => 'Bank Select',
          1 => 'Modulation Wheel',
          2 => 'Breath Controller',
          4 => 'Foot Controller',
          5 => 'Portamento Time',
          6 => 'Data Entry',
          7 => 'Channel Volume',
          8 => 'Balance',
          10 => 'Pan',
          11 => 'Expression Controller',
          12 => 'Effect Control 1',
          13 => 'Effect Control 2',
          16 => 'General Purpose Controller 1',
          17 => 'General Purpose Controller 2',
          18 => 'General Purpose Controller 3',
          19 => 'General Purpose Controller 4',
          64 => 'Sustain Pedal (damper)',
          65 => 'Portamento On/Off',
          66 => 'Sostenuto Pedal',
          67 => 'Soft Pedal',
          68 => 'Legato Footswitch',
          69 => 'Hold 2',
          70 => 'Sound Controller 1 (sound variation)',
          71 => 'Sound Controller 2 (resonance / timbre)',
          72 => 'Sound Controller 3 (release time)',
          73 => 'Sound Controller 4 (attack time)',
          74 => 'Sound Controller 5 (brightness / cutoff)',
          75 => 'Sound Controller 6 (decay time)',
          76 => 'Sound Controller 7 (vibrato rate)',
          77 => 'Sound Controller 8 (vibrato depth)',
          78 => 'Sound Controller 9 (vibrato delay)',
          79 => 'Sound Controller 10',
          80 => 'General Purpose Controller 5',
          81 => 'General Purpose Controller 6',
          82 => 'General Purpose Controller 7',
          83 => 'General Purpose Controller 8',
          84 => 'Portamento Control',
          88 => 'High Resolution Velocity Prefix',
          91 => 'Effects 1 Depth (reverb send)',
          92 => 'Effects 2 Depth (tremolo)',
          93 => 'Effects 3 Depth (chorus send)',
          94 => 'Effects 4 Depth (detune / celeste)',
          95 => 'Effects 5 Depth (phaser)',
          96 => 'Data Increment',
          97 => 'Data Decrement',
          98 => 'Non-Registered Parameter Number LSB',
          99 => 'Non-Registered Parameter Number MSB',
          100 => 'Registered Parameter Number LSB',
          101 => 'Registered Parameter Number MSB',
          120 => 'All Sound Off',
          121 => 'Reset All Controllers',
          122 => 'Local Control On/Off',
          123 => 'All Notes Off',
          124 => 'Omni Mode Off',
          125 => 'Omni Mode On',
          126 => 'Mono Mode On',
          127 => 'Poly Mode On',
        }.freeze
        private_constant :FULL_BASE

        # Number => short name of every named controller (Strings, frozen):
        # 0..31, their LSBs 32..63 ("Mod Wheel LSB"), and 64..127.  Users
        # with their own names merge them in (see the module comment).
        SHORT = SHORT_BASE.merge(SHORT_BASE.select { |n, _| n < 32 }.to_h { |n, s| [n + 32, "#{s} LSB"] })
          .sort.to_h.transform_values { |s| s.dup.freeze }.freeze

        # Number => full standard name ("Sound Controller 5 (brightness /
        # cutoff)") of every named controller, the LSBs included.
        FULL = FULL_BASE.merge(FULL_BASE.select { |n, _| n < 32 }.to_h { |n, s| [n + 32, "#{s} LSB"] })
          .sort.to_h.transform_values { |s| s.dup.freeze }.freeze

        # "cc N" for each controller number, frozen (no Strings per draw).
        CC_TEXT = Array.new(128) { |n| "cc #{n}".freeze }.freeze

        # "cc N Name" (or "cc N" for unnamed ones), frozen.
        LABELS = Array.new(128) { |n| (SHORT[n] ? "cc #{n} #{SHORT[n]}" : CC_TEXT[n]).freeze }.freeze

        module_function

        # Controller +number+'s short name ("Brightness"), or nil.  (Not
        # #name: that is the Module's own.)
        def short(number)
          SHORT[number]
        end

        # Controller +number+'s full standard name, or nil.
        def full(number)
          FULL[number]
        end

        # "cc 74 Brightness" (or "cc 3" for an unnamed controller), frozen.
        def label(number)
          LABELS.fetch(number)
        end
      end
    end
  end
end

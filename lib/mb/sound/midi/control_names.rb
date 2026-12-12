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
      # users allowed to set a custom name that preserves export").  A user
      # of the table whose names reach a file format declares its own names
      # for the controllers where they differ, as data where it lives, and
      # reads every name through that view; controllers it doesn't name
      # read the shared short names:
      #
      #     NAMES = MB::Sound::MIDI::ControlNames.with(:notes, 1 => 'Modulation')
      #     NAMES[1]    # => "Modulation" (ACID XML maps and control lists keep it)
      #     NAMES[74]   # => "Brightness" (the shared name)
      #     MB::Sound::MIDI::ControlNames.for(:notes)   # => the same view
      #
      # Notes::GM_CONTROLS, Notes::RESONANCE_AMOUNT, and the sustain pedals
      # (MIDI::Transform::Sustain::CONTROL_SPECS) take their names this way;
      # spec/lib/mb/sound/midi/control_names_spec.rb checks their exports
      # byte for byte against spec/test_data/control_names_exports.txt and
      # that no controller name is written into lib/ beside its number.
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
          91 => ['Reverb Send', 'Effects 1 Depth (reverb send)'],
          92 => ['Tremolo', 'Effects 2 Depth (tremolo)'],
          93 => ['Chorus Send', 'Effects 3 Depth (chorus send)'],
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

        # A table user's view of the names (see .with): +view[number]+ is
        # its own name for the controller, else the shared short name, else
        # nil.  Frozen.
        class View
          # The user's name (a Symbol: :notes).
          attr_reader :user

          # Its own names: { number => name } (frozen).
          attr_reader :overrides

          def initialize(user, overrides)
            @user = user
            @overrides = overrides
            @names = Array.new(128) { |n| overrides[n] || NAMES[n]&.first }.freeze
            freeze
          end

          # The name controller +number+ has for this user, or nil.
          def [](number)
            @names.fetch(number)
          end

          def inspect = "#<#{self.class.name} #{@user.inspect} #{@overrides.inspect}>"
        end

        @views = {}

        # Declares table user +user+'s own names (+overrides+: { number =>
        # name }, only where they differ from the shared short names) and
        # returns its View.  Declaring the same user again with other names
        # raises (one declaration, where the user lives).
        def self.with(user, overrides = {})
          raise ArgumentError, "Table users are Symbols (got #{user.inspect})" unless user.is_a?(Symbol)
          overrides = overrides.to_h { |n, name|
            raise ArgumentError, "Controller numbers are 0 to 127 (got #{n.inspect})" unless n.is_a?(Integer) && n.between?(0, 127)
            raise ArgumentError, "Controller names are Strings (got #{name.inspect})" unless name.is_a?(String)
            raise ArgumentError, "#{user.inspect} names cc #{n} #{name.inspect}, as the shared table does: leave it out" if name == NAMES[n]&.first
            [n, name.dup.freeze]
          }.freeze
          old = @views[user]
          return old if old && old.overrides == overrides
          raise ArgumentError, "#{user.inspect} already declared its controller names (#{old.overrides.inspect})" if old
          @views[user] = View.new(user, overrides)
        end

        # The View table user +user+ declared with .with (raises KeyError
        # naming the users for one that declared none).
        def self.for(user)
          @views.fetch(user) { raise KeyError, "No controller names declared for #{user.inspect} (users: #{@views.keys.map(&:inspect).join(', ')}; ControlNames.with declares them)" }
        end

        # Every declared View, by user.
        def self.views
          @views.dup.freeze
        end

        # The shared names as a View with no overrides (what a user that
        # declares nothing reads).
        SHARED = View.new(:shared, {}.freeze)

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
      end
    end
  end
end

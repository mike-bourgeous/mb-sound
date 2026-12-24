module MB
  module Sound
    module Library
      # What library sounds were before they were tuned again for the drive
      # after the filter (set format 46, library format 7; the maintainer's
      # picks of 2026-12-23): older sets, takes, and library files play
      # them as they did, new use gets the new tuning.
      #
      # Each of these sounds has one driven filter, and where its drive sits
      # says which tuning it has: one built where the drive sits before the
      # filter (Filter::FourPole.default_drive_mode: an older set or file
      # loading, an older take replaying) has the old numbers, and so has one
      # whose `with` says so, which is how a set saves it:
      #
      #     track :bass, riff, L.inst.square_bass.with(reso: 0.481, lp4: { drive_mode: :input })
      #
      # The numbers that a `with` can't reach (a level after the filter) come
      # with the mode: a document's by its text (#document), a patch method's
      # by asking #old? (Genre::Patches.acid).
      #
      # So the switch alone, turned on a track, never goes into the definition:
      # `update!` leaves it an edit, which a set keeps as its knob line
      # (#tuning_switch?).
      module Former
        # +given+: the panel's old values; +filter+: the driven filter's
        # path; +text+: what the shipped document's text had elsewhere.
        Sound = Data.define(:filter, :given, :text)

        SOUNDS = {
          acid: Sound.new(filter: :diode, given: {}, text: {}),
          square_bass: Sound.new(filter: :lp4, given: { reso: 0.481 }, text: {
            '(0.0..1.0).at(0.26)' => '(0.0..1.0).at(0.481)', 'drive: 1.25, drive_mode: :output' => 'drive: 2.5, drive_mode: :input', 'out * 2.85' => 'out * 3.08'
          }),
          organ_reso: Sound.new(filter: :lp4, given: { reso: 0.5 }, text: {
            '(0.0..1.0).at(0.43)' => '(0.0..1.0).at(0.5)', 'drive: 2.0, drive_mode: :output' => 'drive: 2.0, drive_mode: :input', 'out * 1.29' => 'out * 1.49'
          }),
          digibrass: Sound.new(filter: :lp4, given: {}, text: {
            'drive: 1.5, drive_mode: :output' => 'drive: 1.5, drive_mode: :input', 'out * 2.45' => 'out * 2.58'
          }),
        }.freeze

        module_function

        # True where a drive that doesn't say sits before the filter.
        def old? = Filter::FourPole.default_drive_mode == :input

        # +entry+'s Sound, or nil (one of the user's own of the name isn't it).
        def sound(entry) = entry.shelf.shipped? && entry.kind == :instrument ? SOUNDS[entry.name.to_sym] : nil

        # The drive mode +entry+'s `with` gives its filter, or nil.
        def given_mode(entry)
          f = sound(entry) or return nil
          h = entry.given[f.filter]
          h[:drive_mode] if h.is_a?(Hash)
        end

        # True if +path+ (a knob's, inside its track: "lp4/drive_mode") is the
        # switch that says +entry+'s tuning in its `with`.
        def tuning_switch?(entry, path)
          f = entry && sound(entry)
          !f.nil? && path.to_s == "#{f.filter}/drive_mode"
        end

        # Library instrument +entry+ as a track line gives it: where #old?,
        # one of SOUNDS says its old tuning (what its own `with` says goes
        # first).
        def entry(entry)
          return entry unless old? && (f = sound(entry)) && given_mode(entry).nil?
          entry.with(**f.given.except(*entry.given.keys), f.filter => { drive_mode: :input })
        end

        # Runs the block building +entry+ in the tuning its `with` says.
        def building(entry, &block)
          mode = given_mode(entry)
          mode.nil? ? yield : Filter::FourPole.with_drive_mode(mode == :input ? :input : Filter::FourPole::DEFAULT_DRIVE_MODE, &block)
        end

        # The text of the shipped document at +path+ with its old numbers, or
        # nil where it plays as it is.
        def document(path)
          return nil unless old? && File.dirname(File.expand_path(path)) == GraphIO.library_presets_dir
          f = SOUNDS[File.basename(path).delete_suffix('.rb').delete_suffix('.mbg').to_sym]
          return nil if f.nil? || f.text.empty?
          f.text.reduce(File.read(path)) { |text, (now, was)|
            raise "#{path} has no #{now.inspect}: Library::Former's old numbers are for another version of it" unless text.include?(now)
            text.sub(now) { was }
          }
        end
      end
    end
  end
end

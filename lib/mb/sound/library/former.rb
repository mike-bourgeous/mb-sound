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
      # A track's sound saved to the library is written in the tuning the track
      # plays (#track_document), and a plain copy of a shipped document
      # (`promote`, `collect`) plays either, as the shipped one does (#copy?).
      #
      # Acid was tuned once more when notes that touch began to strike (set
      # format 49, library format 9): with an envelope of its holding through
      # them (`with(env: { legato: :touching })`, which an older set's line
      # gets for each) it has the level it had then.
      #
      # So the switch alone, turned on a track, never goes into the definition:
      # `update!` leaves it an edit, which a set keeps as its knob line
      # (#tuning_switch?).
      module Former
        # +given+: the panel's old values; +filter+: the driven filter's
        # path; +text+: what the shipped document's text had elsewhere;
        # +held+: the paths of the envelopes that held through touching notes,
        # any of which says so (an older set may have turned one).
        Sound = Data.define(:filter, :given, :text, :held) do
          def initialize(filter:, given:, text:, held: []) = super
        end

        SOUNDS = {
          acid: Sound.new(filter: :diode, given: {}, text: {}, held: [%i[env legato], %i[diode cutoff acid_env legato]]),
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

        # True where touching notes don't strike, as before format 49: an older
        # set or file loading (#holding), an older take replaying
        # (Session#old_strikes).
        def holds? = !!Thread.current[:mb_sound_old_strikes] || MIDI::Touching.old?

        # Runs the block with #holds? true.
        def holding(&) = MB::Sound::Internal.with_local(:mb_sound_old_strikes, true, &)

        # True while a sound builds that holds through touching notes: its
        # `with` says so, or an older take replays.
        def held? = !!Thread.current[:mb_sound_held_build] || MIDI::Touching.old?

        # +entry+'s Sound, or nil (one of the user's own of the name isn't it,
        # a copy of the shipped one is).
        def sound(entry)
          f = entry.kind == :instrument ? SOUNDS[entry.name.to_sym] : nil
          f if f && (entry.shelf.shipped? || copy?(entry.location))
        end

        # True if the document at +path+ is a shipped one of SOUNDS as it was
        # copied to another shelf (but for the stamps a new save of the
        # shipped ones writes).
        def copy?(path)
          return false unless path && SOUNDS[document_name(path)] && File.file?(path)
          shipped = File.join(GraphIO.library_presets_dir, File.basename(path))
          File.file?(shipped) && unstamped(path) == unstamped(shipped)
        end

        def document_name(path) = File.basename(path).delete_suffix('.rb').delete_suffix('.mbg').to_sym

        def unstamped(path) = File.read(path).gsub(/^  (saved|mb_sound): .*\n/, '')

        # The drive mode +entry+'s `with` gives its filter, or nil.
        def given_mode(entry)
          f = sound(entry) or return nil
          h = entry.given[f.filter]
          h[:drive_mode] if h.is_a?(Hash)
        end

        # True if +path+ (a knob's, inside its track: "lp4/drive_mode") is a
        # switch that says +entry+'s tuning in its `with`.
        def tuning_switch?(entry, path)
          f = entry && sound(entry)
          !f.nil? && ["#{f.filter}/drive_mode", *f.held.map { |x| x.join('/') }].include?(path.to_s)
        end

        # Library instrument +entry+ as a track line gives it: where #old?,
        # one of SOUNDS says its old tuning (what its own `with` says goes
        # first).
        def entry(entry)
          f = sound(entry) or return entry
          entry = entry.with(**f.given.except(*entry.given.keys), f.filter => { drive_mode: :input }) if old? && given_mode(entry).nil?
          return entry unless holds?
          f.held.reject { |path| given?(entry, path) }.reduce(entry) { |e, path| e.with("#{path.join('/')}": :touching) }
        end

        # Whether +entry+'s `with` gives setting +path+ (Symbols).
        def given?(entry, path)
          *at, key = path
          inside = at.reduce(entry.given) { |h, k| h.is_a?(Hash) ? h[k] : nil }
          inside.is_a?(Hash) && inside.key?(key)
        end

        # Runs the block building +entry+ in the tuning its `with` says.
        def building(entry, &block)
          if !held? && sound(entry)&.held&.any? { |path| given?(entry, path) && entry.given.dig(*path) == :touching }
            return MB::Sound::Internal.with_local(:mb_sound_held_build, true) { building(entry, &block) }
          end
          mode = given_mode(entry)
          mode.nil? ? yield : Filter::FourPole.with_drive_mode(mode == :input ? :input : Filter::FourPole::DEFAULT_DRIVE_MODE, &block)
        end

        # The text of the shipped document at +path+ with its old numbers, or
        # nil where it plays as it is.
        def document(path)
          return nil unless old?
          f = SOUNDS[document_name(path)]
          return nil if f.nil? || f.text.empty?
          return nil unless File.dirname(File.expand_path(path)) == GraphIO.library_presets_dir || copy?(path)
          f.text.reduce(File.read(path)) { |text, (now, was)|
            raise "#{path} has no #{now.inspect}: Library::Former's old numbers are for another version of it" unless text.include?(now)
            text.sub(now) { was }
          }
        end

        # The document text of +entry+, a graph document, in the tuning its
        # `with` says: what a track playing it saves to the library.
        def track_document(entry) = building(entry) { document(entry.location) } || File.read(entry.location)
      end
    end
  end
end

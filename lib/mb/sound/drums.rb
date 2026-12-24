module MB
  module Sound
    # Drum machine voices and kits built from library nodes (resonator
    # pings, oscillators, noise, filters, envelopes, delays).  Each voice is
    # a Drums::Voice node played by triggers: a grid row or any clip, a
    # Notes, a MIDI stream, or a trigger signal (impulses valued at their
    # velocity, like Notes#trigger).  A Drums::Kit mixes the voices of a
    # drum machine, playing a whole grid (rows by name) or any MIDI source
    # (notes routed by the General MIDI drum map, see TR808::GM_MAP).
    #
    # Machines: TR808 (see MB::Sound::DrumMethods#tr808 for the console
    # API).  The goal is playability and inspiration, not exact emulation.
    module Drums
      # How much louder (dB) a grid accent (X, velocity 1) is than a plain
      # hit (x, velocity Sequence::Clip::DEFAULT_VELOCITY) by default, and a
      # MIDI velocity of 127 than 64; see .accented.
      DEFAULT_ACCENT = 6.db

      # The level (dB) of the default grid velocity (0.75) relative to 1.
      DEFAULT_VELOCITY_DB = 20 * Math.log10(Sequence::Clip::DEFAULT_VELOCITY)

      # The MIDI velocity that plays +accent+ dB below velocity 127 with the
      # :midi velocity curve (see .accented), normalized (64 / 127).
      MIDI_REFERENCE_VELOCITY = 64 / 127.0

      # The normalized velocity +accent+ dB below full level for each
      # velocity curve (see .accented).
      VELOCITY_REFERENCES = {
        grid: Sequence::Clip::DEFAULT_VELOCITY,
        midi: MIDI_REFERENCE_VELOCITY,
      }.freeze

      # Parts of a kit that several of its voices share (GraphNode#kit_part):
      # an 808's metal oscillators, for its hats and cymbal.
      KIT_PARTS = %i[metal].freeze

      module_function

      # Returns a Notes for a drum +source+ (a Notes as is; a Clip, Seq,
      # MIDI::Stream, or anything MIDI::Stream.for takes, without sustain
      # pedals), or nil if +source+ is a plain graph node (a trigger signal).
      def notes_for(source)
        return source if source.is_a?(MB::Sound::Notes)
        return nil if source.respond_to?(:sample) && !source.is_a?(Sequence::Clip)

        MB::Sound::Notes.new(source, sustain: false)
      end

      # Maps the impulse heights (normalized velocities) of +trigger+
      # through a power curve, velocity ** e, chosen so the +curve+'s
      # reference velocity plays +accent+ dB below full level (velocity 1):
      # - :grid (clips and grids): a plain hit (x, velocity 0.75) is
      #   +accent+ dB below an accent (X, velocity 1); e = accent / 2.5, so
      #   the default 6 dB is velocity ** 2.4 (grid digit 5, velocity 0.75
      #   since fixes-21, is about an x; digit 1, velocity 0.33, -11.5 dB);
      # - :midi (MIDI files, live MIDI, other streams): velocity 64 is
      #   +accent+ dB below 127; e = accent / 5.95, so the default 6 dB is
      #   about linear in amplitude (velocity ** 1.008: 96 is -2.5 dB, 32
      #   -12 dB, 16 -18 dB).
      # +accent+ is a gain (`6.db`; a bare number is a linear gain, so 2 is
      # about 6 dB; see Decibels.db_of).  An accent of 0.db makes every hit
      # full level.  See .velocity_curve.
      #
      # +shared+ (an AccentCurve, a kit's) gives the power instead where it
      # holds this accent and curve, so a turn of the kit's reaches the voice.
      def accented(trigger, accent = DEFAULT_ACCENT, curve: :grid, shared: nil)
        exponent = accent_exponent(accent, curve)
        name = "accent #{MB::M.sigfigs(Decibels.db_of(accent, 'accent'), 3)} dB"
        return (trigger.aabs ** shared).named(name) if shared&.holds?(accent, curve)
        return trigger if exponent == 1

        (trigger.aabs ** exponent).named(name)
      end

      # The power .accented raises velocities to (a Float of 0.001 or more).
      def accent_exponent(accent, curve)
        reference = VELOCITY_REFERENCES.fetch(curve) {
          raise ArgumentError, "Unknown velocity curve #{curve.inspect} (curves: #{VELOCITY_REFERENCES.keys.map(&:inspect).join(', ')})"
        }
        accent_db = Decibels.db_of(accent, 'accent')
        exponent = accent_db / -(20 * Math.log10(reference))
        raise ArgumentError, "Accent must be 0 dB or more (got #{accent.inspect})" if exponent < 0

        [exponent, 1e-3].max.to_f
      end

      # The velocity curve (see .accented) for drum +sources+ (one or an
      # Array): :grid if every source is sequenced (a Clip, a grid, a Notes
      # or MIDI::Stream reading a clip) or a plain trigger signal, :midi if
      # any plays MIDI from elsewhere (a file, live input, another Source)
      # or a performed clip (recorded from live input, see
      # Sequence::Clip#performed?), so a recorded loop plays at the level
      # it was played.
      def velocity_curve(sources)
        (sources.is_a?(Array) ? sources : [sources]).all? { |s| sequenced?(s) } ? :grid : :midi
      end

      # True if +source+ is a clip, grid, or trigger signal, or reads one
      # (through Notes, Streams, and transforms); see .velocity_curve.
      def sequenced?(source)
        case source
        when Sequence::Clip
          !source.performed?
        when MIDI::ClipSource
          sequenced?(source.clip)
        when Sequence::Kit
          true
        when MB::Sound::Notes
          sequenced?(source.stream)
        when MIDI::Stream
          sequenced?(source.source)
        when MIDI::Transform
          sequenced?(source.parent)
        when GraphNode
          true
        else
          false
        end
      end

      # A one-shot decay envelope on every rising edge of +trigger+: rises
      # over +attack+ and falls to silence over +time+ (seconds, a Length, or
      # a node) along a +curve+ dB exponential (see Envelope).  Its peak is
      # the trigger's height (the velocity) unless +velocity: false+.
      def decay_env(trigger, time, attack: 0.0005, curve: 60, velocity: true)
        MB::Sound.adsr(
          attack, time, 0.0, 0.001,
          trigger: trigger, velocity: velocity ? trigger : nil, sensitivity: velocity ? 0..1 : 0,
          curve: [0, curve, curve], hold: false
        )
      end

      # Sums +nodes+ (numbers are skipped) into one node that keeps going
      # until every input has ended (a Mixer without stop_early), so a ring
      # outlives a click.
      def mix(*nodes)
        nodes = nodes.flatten.reject { |n| n.is_a?(Numeric) && n == 0 }
        return nodes.first if nodes.length == 1

        GraphNode::Mixer.new(nodes, stop_early: false)
      end

      # The hits of +notes+ (a Notes): its trigger, or with a +flam+
      # spacing (seconds; nil for none) the trigger through Drums::Flams,
      # so flam-marked notes play as flams (see Seq::Step#flam).  With
      # +early+ (for a Notes the kit made for a clip or grid, whose notes
      # are known ahead), the clip plays flam-marked note-ons early by
      # their spacing (MIDI::ClipSource#play_flams_early), so the grace
      # stroke comes before the step and the main hit lands on it; other
      # sources (live MIDI, a shared Notes or Stream) play the grace on the
      # step and the main hit the spacing later.
      def hits(notes, flam = nil, early: false)
        return notes.trigger if flam.nil?
        if early && (src = notes.stream.source).is_a?(MIDI::ClipSource)
          src.play_flams_early(flam, sample_rate: notes.sample_rate)
        end
        Flams.new(notes.trigger, notes.flam_mark, spacing: flam, notes: notes)
      end

      # +notes+ (a Notes) read again through MIDI::Transform::Swell: its
      # reverse-marked hits as swells, for voices with nothing to play
      # backwards (chop-gen-2).
      def swelled(notes)
        MB::Sound::Notes.new(MIDI::Stream.new(MIDI::Transform::Swell.new(notes.stream)), sustain: false)
      end

      # The rows of grid Kit +kit+ grouped by the voice each plays, for the
      # drum machines' kits (Machine#voice_sources, TR808.voice_sources):
      # the block gives the voice a row name or GM note names, or nil.  A
      # row naming no voice raises with the +voices+ and a did-you-mean
      # over +names+; rows whose voice +only+ (voice names, or nil for all)
      # leaves out play nothing and warn once per call site (fixes-20: a
      # funk_kit grid's clap row was silently dropped).  +label+ names the
      # kit in messages.
      def row_groups(kit, only:, label:, voices:, names:, &voice_name)
        groups = Hash.new { |h, k| h[k] = [] }
        dropped = []
        kit.each do |row, clip|
          key = voice_name.call(row) || voice_name.call(clip.values.first)
          unless key
            hint = row.is_a?(Symbol) ? Form.suggest(row, names) : ''
            raise ArgumentError, "Grid row #{row.inspect} doesn't name a #{label} voice (voices: #{voices.join(', ')})#{hint}"
          end
          if only.nil? || only.include?(key)
            groups[key] << clip
          else
            dropped << (row == key ? row.inspect : "#{row.inspect} (#{key})")
          end
        end
        unless dropped.empty?
          one = dropped.length == 1
          Internal.warn_once_per_site(
            [:kit_rows, label, only],
            "grid #{one ? 'row' : 'rows'} #{dropped.join(', ')} #{one ? 'plays' : 'play'} nothing on this #{label} kit, " \
            "which plays only #{only.join(', ')} (rows name those voices, their aliases, or GM drum names such as hat for closed_hat)"
          )
        end
        # Without the default, so reading a voice the grid doesn't play
        # (e.g. the open hat's choke from the closed hat) gives nil
        groups.default_proc = nil
        groups
      end

      # What a kit built for +source+ plays +names+' voices from while a track
      # with keys is built (Session::Hands): the keys play every drum, so each
      # voice the grid has a row for hears its own drum's keys (+notes+: voice
      # name => note numbers) beside the row, and the others wait on silent
      # rows.  +groups+ is .row_groups'.
      def rows_for_keys(groups, names, notes, given_curve)
        b = Session::Hands.building or return groups
        level = keys_velocity(given_curve)
        names.each do |v|
          next if (keys = notes.(v)).empty?
          b.for_keys << v unless groups.key?(v)
          groups[v] ||= [Sequence::Clip.new([], length: 1, loop: true)]
          b.row(groups[v].first, keys, level)
        end
        groups
      end

      # Takes the voices of +voices+ (a Hash by name) that only the keys play out
      # of it, and returns them: those .rows_for_keys and a kit's
      # voice_sources added for the kit built now, unless keys play its track
      # already (then they are voices of the kit like the others).
      def take_for_keys!(voices)
        b = Session::Hands.building or return {}
        names = b.for_keys
        b.for_keys = []
        b.aimed ? {} : names.to_h { |v| [v, voices.delete(v)] }.compact
      end

      # Has the keys play +source+ (the clip a kit is built for) at the levels
      # of live MIDI while a track with keys is built (see .rows_for_keys).
      def clip_for_keys(source, given_curve)
        b = Session::Hands.building or return
        b.row(source, nil, keys_velocity(given_curve)) if source.is_a?(Sequence::Clip) && !source.performed?
      end

      # The note numbers of the drums that clip +source+ plays, of the voices
      # +names+ a kit has (a track's has more than its clip plays; +notes+:
      # voice name => note numbers), or nil for a source of another kind: the
      # clips the kit can take in a swap (Kit#plays_clip?).
      def clip_notes(source, names, notes)
        return nil unless source.is_a?(Sequence::Clip) && !source.performed?
        values = source.values
        names.map(&notes).select { |list| list.any? { |n| values.include?(n) } }.flatten
      end

      # A Proc giving the velocity at which a kit on the :grid curve plays a hit
      # as loud as the :midi curve plays it at the velocity it is called with
      # (see .accented: the curves differ by a power, whatever the accent); nil
      # for a kit told its curve (+given+).
      def keys_velocity(given)
        given.nil? || given == :source ? KEYS_VELOCITY : nil
      end

      # (see .keys_velocity)
      KEYS_VELOCITY = ->(v) { v**(Math.log10(VELOCITY_REFERENCES[:grid]) / Math.log10(VELOCITY_REFERENCES[:midi])) }

      # True if +source+ may play flam-marked notes: a clip or grid with a
      # flam mark, or a Notes or Stream reading one (see .sequenced?).
      # Live input and MIDI files have none (MIDI 1.0 has no flam).
      def flams?(source)
        MIDI.marked?(source, :flam)
      end

      # True if +source+ may play pitch-marked notes (MIDI.marked?): kits
      # then tune each hit's tonal layers by its mark (chop-gen-2; Hit#pitch_mark).
      def pitched?(source)
        MIDI.marked?(source, :pitch)
      end

      # True if +source+ may play reverse-marked notes (MIDI.marked?):
      # sample voices then play them backwards, other voices as a swell
      # into the next step (chop-gen-2; MIDI::Transform::Swell).
      def reversed?(source)
        MIDI.marked?(source, :reverse)
      end

      # +node+ times +gain+ (a number or node), or 0 for a gain of 0 (which
      # .mix leaves out), so a layer turned off costs nothing.
      def scale(node, gain)
        return node if gain.is_a?(Numeric) && gain == 1
        return 0 if gain.is_a?(Numeric) && gain == 0
        node * gain
      end

      # The node the block builds times +gain+ (a number or node), or 0 for a
      # gain of 0 without building it.  Unlike .scale, a layer turned off
      # leaves no unread reader on the hit's trigger, which an oversampled
      # kit takes for a reader outside it: it then resamples the trigger and
      # smears its single samples, losing most of the hits.
      def layer(gain)
        return 0 if gain.is_a?(Numeric) && gain == 0
        scale(yield, gain)
      end

      # A frequency in Hz from a number, Pitch/Note, or node.
      def hz(value)
        value.is_a?(MB::Sound::Pitch) ? value.oscillator_frequency : value
      end

      # A voice setting's value +v+ as a number or a node in +unit+: a Pitch
      # in Hz, a Length or Duration in seconds (Durations and nodes in note
      # lengths follow the tempo; samples count at 48 kHz), an Interval in
      # semitones, and a Decibels as its dB for a setting in 'dB' (else its
      # gain).  Raises ArgumentError, calling the setting +name+, for an
      # Interval for a setting in Hz (5.st would be 5 Hz), a length for a
      # multiple ('x'), and any other value that isn't the unit's.
      def plain(v, unit = nil, name: nil)
        what = name ? "The #{name}" : 'This setting'
        if unit == 'x' && (v.is_a?(Length) || v.is_a?(Sequence::Duration))
          raise ArgumentError, "#{what} is a multiple, not a length (got #{v.inspect}); 1 is as it is, 0.5 half as long"
        end
        case v
        when Interval
          raise ArgumentError, "#{what} is in Hz, not semitones (got #{v.inspect}); a kit's tune: takes semitones" if unit == 'Hz'
          v.semitones.to_f
        when Pitch then hz(v)
        when Decibels then unit == 'dB' ? v.db_value : v.to_f
        when Length::Seconds then v.fixed? ? v.to_seconds : v.node
        when Length::Samples then v.fixed? ? v.to_seconds : v.node * (1.0 / 48000)
        else
          v = Sequence::TempoNode.seconds_source(v) if unit == 's'
          return v if v.is_a?(Numeric) || v.respond_to?(:aclip)
          raise ArgumentError, "#{what} is #{unit ? "in #{unit}" : 'a plain amount'}: a number, or a value or a node in that unit (got #{v.inspect})"
        end
      end

      # 2 ** +x+ for numbers or nodes.
      def exp2(x)
        2.0 ** x
      end

      # A whole kit's tune (kit-tune-1; the +tune:+ of Machine#kit,
      # TR808.kit, and the kits by kind) as a Float of semitones: a number
      # (fractions are cents), an Interval (`-6.st`, `35.cents`), or a
      # param or knob, read now (GraphNode.build_value: a track's knob
      # :"drums/tune" rebuilds the kit when turned).
      def kit_tune(value)
        v = value.is_a?(MB::Sound::Interval) ? value.semitones : (GraphNode.build_value(value) rescue nil)
        unless v.is_a?(Numeric) && v.real? && v.finite?
          raise ArgumentError, "A kit's tune is in semitones: a number or an Interval (tune: -6, tune: 35.cents; got #{value.inspect})"
        end
        v.to_f
      end

      # The frequency ratio of +semitones+ (a number): 2 ** (semitones /
      # 12), exactly 1 at 0.
      def tune_ratio(semitones)
        semitones == 0 ? 1 : 2.0**(semitones / 12.0)
      end

      # Checks +knobs+ against a voice's +defaults+ and returns them merged.
      def knobs(voice, defaults, knobs)
        extra = knobs.keys - defaults.keys
        unless extra.empty?
          raise ArgumentError, "Unknown #{voice} knob#{'s' if extra.length > 1} #{extra.map(&:inspect).join(', ')} (knobs: #{defaults.keys.map(&:inspect).join(', ')})"
        end
        defaults.merge(knobs)
      end
    end
  end
end

require_relative 'drums/roles'
require_relative 'drums/voice'
require_relative 'drums/kit'
require_relative 'drums/tr808'
require_relative 'drums/nodes'
require_relative 'drums/hit'
require_relative 'drums/machine'
require_relative 'drums/tr909'
require_relative 'drums/fits'
require_relative 'drums/kit_settings'
require_relative 'drums/dnb_kick'
require_relative 'drums/modeled'
require_relative 'drums/installed_kits'

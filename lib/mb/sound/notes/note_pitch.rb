module MB
  module Sound
    class Notes
      # A Tone made from a Notes pitch (Notes#hz): its phase resets with the
      # notes of the Notes instance (key sync, Tone#reset(v.key_trigger);
      # Notes::KeyTrigger has the rules): in a mono voice at a note that comes
      # to silence, so that a wave whose volume goes on never steps, and in a
      # polyphonic Synth's voice at every note.  In a mono voice each tone
      # says itself what it does otherwise: #retrigger, #legato.  Calling #free, #lfo, #sync, or #softsync
      # drops the key sync quietly, since those mean the tone isn't reset by
      # notes (after a #retrigger, #free says so: of the two the last call
      # wins); #reset replaces it; #rnd keeps it (a random phase at each
      # note).
      class KeyedTone < MB::Sound::Tone
        include MeetSettings
        include Unsaid

        option :retrigger, [false, true], role: :shape, tier: :note, place: { nil => nil }, description: 'The wave starts over at a struck note while the last still sounds, at once (a click, where the volume is up); false: it runs on',
          read: -> { own_trigger&.retrigger }, write: ->(v) { @key_trigger.retrigger = v }
        option :legato, [false, true], role: :shape, tier: :note, place: { nil => nil }, description: 'The wave runs on through a legato note; false: as at a struck one',
          read: -> { (t = own_trigger) && unsaid(:legato, t.legato, t.goes_on?) }, write: ->(v) { @key_trigger.legato = said(:legato, v) }

        # Has the wave start over also at a note struck while the last still
        # sounds, on the note's own sample, whatever the volume does: every
        # note has the same start, with the click of the step.  With
        # `.legato(false)` too, at joined notes as well.  Without it the wave
        # runs on there, and starts over only from silence.  In a polyphonic
        # Synth every wave starts at every note.  After #free it is key synced
        # again, with a warning.  Returns self.
        #
        #     v.hz.sine.retrigger * v.amp_env(0.001, 0.2, 0.3, 0.05)   # a bass that knocks
        def retrigger(on = true)
          raise ArgumentError, "A wave's retrigger is true or false (got #{on.inspect}); an envelope's is an amount" unless on == true || on == false
          if on && free? && @key_notes && @reset.nil? && @sync_source.nil? # (a synced wave starts over with its master)
            override_warning('retrigger overrides free (it starts over at notes again)')
            configure { @free = false }
            key_sync(@key_notes.own_key_trigger)
          end
          @starts_over = on
          own_trigger&.retrigger = on
          self
        end

        # Has the wave run on through legato notes (true, the default), or
        # take them as struck ones (false).  Returns self.
        def legato(on = true)
          own_trigger&.legato = MIDI::Touching.legato(on, 'Wave')
          self
        end

        # Turns key sync on with +trigger+ (a Notes#key_trigger).  Returns
        # self.
        #
        # Sets the reset input directly instead of through Tone#reset (which
        # KeyedTone overrides to drop key sync, and which warns about
        # conflicting calls).  The frequency of a vibrato pitch may already
        # depend on the same trigger (its LFO resets at note-ons); the cycle
        # check accepts that second path.
        def key_sync(trigger)
          raise ArgumentError, 'Key sync must be set before sync or other resets' if @sync_source || @reset

          configure do
            @reset = fixup_source(trigger)
            @reset_to = nil
            @key_sync = @reset
            @key_trigger = trigger
            @key_notes = trigger.notes if trigger.respond_to?(:notes)
          end
        end

        # (a unison has many waves, and what one does at a legato note is
        # heard only where its volume strikes there: a knob, on no page)
        private def meet_settings = %i[retrigger]

        # The KeyTrigger that is this tone's own, or nil: one it shares with
        # the others of a polyphonic voice, or none.
        def own_trigger
          key_sync? && @key_trigger.is_a?(KeyTrigger) && @key_trigger.notes.mono_voice? ? @key_trigger : nil
        end

        # True if the tone still resets at each note (see the class
        # description).
        def key_sync?
          !@key_sync.nil? && @reset.equal?(@key_sync)
        end

        def reset(trigger, to: nil, keep_feedback: nil)
          drop_key_sync
          super
        end

        def free(free = true)
          override_warning('free overrides retrigger (it never starts over)') if free && @starts_over
          @starts_over = false if free
          drop_key_sync if free
          super
        end

        def lfo
          drop_key_sync
          super
        end

        def sync(master = nil, ratio: nil, enabled: true)
          drop_key_sync if GraphNode.build_flag?(enabled)
          # (only the keywords given, so the recorded call prints as written)
          super(master, **{ ratio: ratio, enabled: enabled }.reject { |k, v| k == :ratio ? v.nil? : v.equal?(true) })
        end

        def softsync(master = nil, ratio: nil, enabled: true)
          drop_key_sync if GraphNode.build_flag?(enabled)
          # (only the keywords given, so the recorded call prints as written)
          super(master, **{ ratio: ratio, enabled: enabled }.reject { |k, v| k == :ratio ? v.nil? : v.equal?(true) })
        end

        private

        # Removes the key sync reset input, if it's still there, without the
        # warnings Tone gives for conflicting calls, and destroys its Tee
        # branch.
        def drop_key_sync
          return unless @key_sync

          if @reset.equal?(@key_sync)
            configure do
              @reset = nil
              @reset_to = nil
            end
          end
          @key_sync.destroy if @key_sync.respond_to?(:destroy)
          @key_sync = nil
          @key_trigger = nil # (one that nobody reads never ends: Notes#ended?)
        end
      end

      # The oscillator of a per-voice LFO that notes restart (Notes#lfo): in a
      # mono voice at every struck note, and not at a legato one, unless its
      # +retrigger:+ and +legato:+ say otherwise.
      class KeyedLfo < MB::Sound::Tone
        include MeetSettings
        include Unsaid

        option :retrigger, [false, true], role: :shape, tier: :note, place: { nil => nil }, description: 'It restarts at a struck note while the last still sounds; false: only from silence',
          read: -> { own_trigger&.retrigger }, write: ->(v) { @key_trigger.retrigger = v }
        option :legato, [false, true], role: :shape, tier: :note, place: { nil => nil }, description: 'It runs on through a legato note; false: it restarts',
          read: -> { (t = own_trigger) && unsaid(:legato, t.legato, t.goes_on?) }, write: ->(v) { @key_trigger.legato = said(:legato, v) }

        def reset(trigger, **)
          @key_trigger = trigger
          super
        end

        # (as KeyedTone's)
        def own_trigger
          @key_trigger.is_a?(KeyTrigger) && @key_trigger.notes.mono_voice? ? @key_trigger : nil
        end
      end

      # A Pitch whose frequency follows a Notes instance (Notes#hz, alias
      # #tone and #pitch): the held note number plus its pitch mark, if any
      # (Notes#pitch_mark), plus pitch bend through the session Tuning.
      # Oscillators made from it (#tone, #saw, #square, ...) are KeyedTones that reset their phase at every note-on (except :add
      # re-strikes of a sounding voice; see Notes#key_trigger), unless they
      # are #free or #lfo.
      #
      # Settings return a new NotePitch (pitches are values):
      # - #bend_range(12.st): the bend range of this pitch (the stream's by
      #   default; see MIDI::Stream#bend_range).
      # - #transpose(7.st): an offset (or a graph node of semitones).
      #
      # Inside a unison block (Pitch#unison), the settings may be per-copy
      # values: a Range (random per copy), `spread(a..b)` (even by copy),
      # or `channels(...)` (see Unison::Copy).
      #
      # Examples:
      #     play v.hz.saw * v.amp_env
      #     play (v.hz.saw + v.hz.transpose(-1.oct).square.free) * v.amp_env
      class NotePitch < MB::Sound::Pitch
        node_traits memory: :none

        # The Notes instance this pitch follows.
        attr_reader :notes

        # The settings (see the class description) as a Hash.
        attr_reader :settings

        DEFAULTS = { bend_range: nil, transpose: 0.0 }.freeze

        def initialize(notes, sample_rate: notes.sample_rate, **settings)
          @notes = notes
          extra = settings.keys - self.class::SETTINGS
          raise ArgumentError, "Unknown pitch settings #{extra.inspect}" unless extra.empty?
          @settings = DEFAULTS.merge(settings).freeze
          super(nil, sample_rate: sample_rate)
        end

        # Setting names accepted by #initialize.
        SETTINGS = [:bend_range, :transpose, :glide, :vibrato, :shift].freeze

        # The node producing this pitch's frequency in Hz (a
        # Notes::Frequency, made on first use).
        def freq
          @freq ||= @notes.frequency_for(@settings, @sample_rate) { build_freq }
        end

        # The current frequency in Hz.
        def frequency
          freq.value
        end

        def constant?
          false
        end

        def oscillator_frequency
          freq
        end

        # A KeyedTone at this pitch (see the class description).
        def tone(wave_type = :sine)
          setup_tone(new_tone(freq, wave_type))
        end
        alias hz tone

        # Returns a NotePitch with a bend range of +range+ (an Interval or
        # semitones, e.g. `12.st`), or the stream's with nil.
        def bend_range(range)
          range = per_copy(range)
          with(bend_range: range.nil? ? nil : Interval.semitones(range).to_f)
        end

        # Returns a NotePitch with vibrato (see Notes#vibrato for the
        # arguments).  With no arguments, the GM controllers set it: depth =
        # mod wheel × 50 cents (× CC 77), rate = CC 76 (5.5 Hz at 64), and a
        # fade-in after each note-on of CC 78 (none at 64).  Explicit
        # +rate+ (Hz) and +depth:+ (an Interval or semitones, e.g.
        # `30.cents`) may be numbers or nodes; missing ones come from the
        # controllers, and +delay:+ (seconds) is 0 unless given or all are
        # left to the controllers.
        #
        #     play v.hz.vibrato.saw * v.amp_env
        #     play v.hz.vibrato(6, depth: 20.cents).saw * v.amp_env
        def vibrato(rate = nil, depth: nil, delay: nil)
          with(vibrato: [per_copy(rate), per_copy(depth), per_copy(delay)].freeze)
        end

        # Returns a NotePitch that glides between notes (portamento) over
        # +time+ (seconds or a length, e.g. `50.ms`; a node of seconds; or
        # :gm for CC 5 time with CC 65 on/off and CC 84), in the pitch
        # domain.  In a mono voice legato notes glide (those that touch or
        # overlap the last, or are slid to; MIDI::Touching), and struck ones,
        # after a gap, jump.  +retrigger:+ says how much of the way a struck
        # note jumps: 1 all of it (the default), 0 none, so it slides from the
        # last note however long ago that was.  With +legato: false+ legato
        # notes do as struck ones.  In a polyphonic Synth's voice every note
        # slides, unless +retrigger:+ is given.  Each glide
        # has its own, so one oscillator can glide where another jumps.
        # +from:+ (a Pitch or note number)
        # is where the pitch starts, so the first note glides from it too.
        # An Interval +from:+ is relative to the first note (e.g. `-1.oct`).
        # +overshoot:+ passes the target by that fraction of the glide's
        # distance before settling (0..1, default 0).  +shape:+ picks
        # another glide curve from the tweening library (MB::Sound::Curve:
        # :squiggle, :elastic, :back, :bounce, :steps, :s, a Curve, ...);
        # +overshoot:+ and +cycles:+ then set its size and wiggles (each
        # curve's default when not given).  A list of shapes gives one per
        # note in turn, cycling (`shape: [:fast, :hold]`: the first note's
        # glide along :fast, the next one's :hold, and so on; the first
        # note takes the first shape though it jumps; +overshoot:+ and
        # +cycles:+ go to every name in the list).  See Notes::Glide.
        #
        # In a unison, +time+, +overshoot:+, +shape:+, and +cycles:+ may be
        # per-copy values (a Range, `spread(a..b)`, `channels(...)`; see
        # Unison::Copy), e.g. `channels(:squiggle, :elastic)`.
        #
        # Pitches with the same glide settings on one Notes instance share
        # one Glide node (e.g. every copy of a unison with
        # `p.glide(50.ms)`).
        #
        #     play v.hz.glide(80.ms).saw * v.amp_env
        #     play v.hz.glide(:gm).saw * v.amp_env
        #     play v.hz.glide(80.ms, retrigger: 0).saw * v.amp_env              # every note slides
        #     play (v.hz.glide(80.ms).saw + v.hz.saw) * v.amp_env               # only one of them slides
        #     play v.hz.glide(100.ms, from: 440.hz).saw * v.amp_env
        #     play v.hz.glide(300.ms, overshoot: 0.1).saw * v.amp_env
        #     play v.hz.glide(400.ms, shape: :squiggle).saw * v.amp_env
        #     play v.hz.glide(500.ms, shape: :elastic, overshoot: 0.4, cycles: 4).saw * v.amp_env
        #     play v.hz.glide(150.ms, shape: [:fast, :hold, :sharp]).saw * v.amp_env  # a shape per note, in turn
        def glide(time, legato: nil, retrigger: nil, from: nil, overshoot: nil, shape: nil, cycles: nil)
          time = per_copy(time)
          # Per-copy starts of Intervals stay relative (see Unison::Copy)
          relative = Unison::Copy.per_copy?(from) && Unison::Copy.values_of(from).all?(Interval)
          from = per_copy(from)
          from = from.semitones if relative && from.is_a?(Numeric)
          overshoot = per_copy(overshoot)
          shape = per_copy(shape)
          cycles = per_copy(cycles)
          settings = [time, [Glide.legato(legato), Glide.retrigger(retrigger)].freeze]
          if shape.nil? && cycles.nil?
            overshoot ||= 0
            settings << from unless from.nil? && overshoot == 0
            settings << overshoot.to_f unless overshoot == 0
          else
            settings.push(from, overshoot&.to_f, shape, cycles&.to_f)
          end
          with(glide: settings.freeze)
        end

        # Returns a NotePitch +semitones+ higher (an Interval or semitones),
        # or following a graph node of semitones (e.g. an LFO for a slow
        # wander).
        def transpose(semitones)
          semitones = per_copy(semitones)
          return with(shift: [*@settings[:shift], semitones.get_sampler].freeze) if semitones.respond_to?(:sample)

          with(transpose: @settings[:transpose] + Interval.semitones(semitones).to_f)
        end

        def to_s
          "Notes pitch #{MB::M.sigfigs(frequency, 6)} Hz"
        end

        def inspect
          "#<#{self.class.name} #{@settings.reject { |k, v| DEFAULTS[k] == v }}>"
        end

        protected

        # A KeyedTone at +frequency+, key synced to the notes (see Pitch#new_tone).
        def new_tone(frequency, wave_type)
          KeyedTone.new(frequency: frequency, wave_type: wave_type, sample_rate: @sample_rate).key_sync(@notes.own_key_trigger)
        end

        private

        # A copy with changed settings.
        def with(**changes)
          derived(NotePitch.new(@notes, sample_rate: @sample_rate, **@settings, **changes))
        end

        # The note number node (see #build_freq): Notes#number, or a
        # Notes::Glide.
        def number_node
          return @notes.number(marks: true) unless @settings[:glide]

          time, (legato, retrigger), from, overshoot, shape, cycles = @settings[:glide]
          @notes.send(:memo, [:glide, @settings[:glide], @sample_rate]) {
            Glide.new(
              @notes.note_stream, time: time, legato: legato, retrigger: retrigger, from: from, overshoot: shape ? overshoot : overshoot || 0, shape: shape, cycles: cycles,
              notes: @notes, sample_rate: @sample_rate, marks: true
            )
          }
        end

        # Semitone offsets for #build_freq.
        def offsets
          o = [@notes.bend_semitones(@settings[:bend_range])]
          o << @settings[:transpose] if @settings[:transpose] != 0
          o << @notes.vibrato(*@settings[:vibrato][0..0], depth: @settings[:vibrato][1], delay: @settings[:vibrato][2]) if @settings[:vibrato]
          o.concat(@settings[:shift]) if @settings[:shift]
          o
        end

        def build_freq
          Frequency.new(number_node, offsets: offsets, sample_rate: @sample_rate)
        end
      end
    end
  end
end

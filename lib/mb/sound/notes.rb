require 'weakref'

module MB
  module Sound
    # Signal nodes for the notes and controllers of a MIDI stream, for MIDI
    # and clips alike: the per-voice (or mono) DSL of the new pull-based
    # MIDI layer (see MIDI::Stream).  Synth blocks and the console call an
    # instance +v+.  Construct it from a MIDI::Stream (or a transformed
    # view of one), a MIDI::Source, a Sequence::Clip, a MIDIFile, or a MIDI
    # filename (see MIDI::Stream.for).
    #
    # Every node is sample-exact: events land on their exact samples at the
    # node's own sample rate (see Notes::Node); for clips, the samples where
    # the clip's edges fall at the transport's tempo.  Nodes are made once per Notes instance and
    # reused (consumers branch them through Tees as usual); controller
    # nodes (#cc, #bend, #pressure and the named controls) are shared by
    # every Notes instance reading the same control stream, so every lane
    # of a synth shares one node per controller (see Notes.control_stream).
    #
    # Mono behavior: when the stream has overlapping notes (no allocator),
    # the newest note wins.  The gate stays high while any note is held, the
    # trigger fires at every note-on, and the note number follows the newest
    # held note, returning to the previous one when it is released.  Notes
    # are counted per (channel, note), so overlapping notes on one key (on,
    # on, off, off) stay held until the last note-off, except on real-time
    # input, where a re-pressed held key restrikes (+same_key: :restrike+;
    # see #initialize).  After content jumps
    # (seeks, timeline jumps, clip swaps), held values jump to the note at
    # the new position (see MIDI::Source#chase).
    #
    # Pedals: note nodes apply the sustain, sostenuto, and soft pedals
    # (MIDI::Stream#sustain; see #note_stream) unless +sustain: false+, as
    # MB::Sound::Synth does.
    #
    # Examples:
    #     v = MB::Sound::Notes.new(seq(C3, E3, G3).n8.loop)
    #     play v.hz.saw * v.gate
    #     v.number.smooth(0.05, reset: v.trigger)
    #
    # MB::Sound::Synth builds one Notes per MIDI::Allocator lane; the output
    # methods of Sequence::Clip (clip.env, clip.tone, ...) are the nodes of a
    # Notes on the clip (Clip#notes); the console's `midi` (MidiMethods#midi)
    # and synth scripts' block argument are Notes on live or file MIDI.
    class Notes
      include GraphNode::Inspect

      # The voices' controller names: the shared table's
      # (MIDI::ControlNames::SHORT), except where exports already carry
      # another (ACID XML parameter maps and control lists say "Modulation"
      # for the mod wheel; control-names-1).  GM_CONTROLS, RESONANCE_AMOUNT,
      # and #cc without a name read it.
      CONTROL_NAMES = MIDI::ControlNames::SHORT.merge(1 => 'Modulation').freeze

      # The note number held before the first note when the source can't
      # tell its first note (C4).
      DEFAULT_NUMBER = 60.0

      # GM and GM2 controllers with standard numbers, ranges, and defaults,
      # each available as a method returning its shared node (e.g. #mod,
      # #brightness).  The sound controllers (70-79) are relative around
      # their default of 64, as in GM2.  Ranges (judgment calls where GM2
      # only says "relative"):
      # - attack/decay/release_time: a time multiplier, x1/8 at 0, x1 at 64,
      #   x8 at 127 (exponential), used by envelope .gm scaling (see #env);
      # - brightness: a cutoff multiplier of +-2 octaves (see #cutoff);
      # - resonance: a quality multiplier x0.5..x1..x4 (see #quality);
      # - vibrato_rate: 5.5 Hz at 64, x1/4..x4; vibrato_depth: a depth
      #   multiplier 0..1..2 (linear); vibrato_delay: 0 s up to 64, then up
      #   to 2 s (see NotePitch#vibrato);
      # - portamento_time: 2 ms at 0 to 5 s at 127, exponential (100 ms at
      #   64; see NotePitch#glide);
      # - volume (7), balance (8), pan (10), and expression (11) are not
      #   used by default (synth output controls are opt-in).
      GM_CONTROLS = {
        mod: { number: 1, description: 'Mod wheel (vibrato depth for NotePitch#vibrato)' },
        breath: { number: 2 },
        foot: { number: 4 },
        portamento_time: {
          number: 5, range: 0.002..5.0, curve: :exp,
          description: 'Glide time in seconds (NotePitch#glide(:gm))',
        },
        volume: { number: 7, default: 100 },
        balance: { number: 8, range: -1.0..1.0, center: 0, default: 64 },
        pan: { number: 10, range: -1.0..1.0, center: 0, default: 64 },
        expression: { number: 11, default: 127 },
        portamento: { number: 65, curve: :switch, description: 'Glide on/off (NotePitch#glide(:gm))' },
        resonance: {
          number: 71, range: 0.5..4.0, center: 1, curve: :exp, default: 64,
          description: 'Filter quality multiplier (Notes#quality)',
        },
        release_time: {
          number: 72, range: 0.125..8.0, center: 1, curve: :exp, default: 64,
          description: 'Envelope release time multiplier (.gm)',
        },
        attack_time: {
          number: 73, range: 0.125..8.0, center: 1, curve: :exp, default: 64,
          description: 'Envelope attack time multiplier (.gm)',
        },
        brightness: {
          number: 74, range: 0.25..4.0, center: 1, curve: :exp, default: 64,
          description: 'Filter cutoff multiplier, +-2 octaves (Notes#cutoff)',
        },
        decay_time: {
          number: 75, range: 0.125..8.0, center: 1, curve: :exp, default: 64,
          description: 'Envelope decay time multiplier (.gm)',
        },
        vibrato_rate: {
          number: 76, range: 1.375..22.0, center: 5.5, curve: :exp, default: 64,
          description: 'Vibrato rate in Hz (NotePitch#vibrato)',
        },
        vibrato_depth: {
          number: 77, range: 0.0..2.0, center: 1, default: 64,
          description: 'Vibrato depth multiplier (NotePitch#vibrato)',
        },
        vibrato_delay: {
          number: 78, range: 0.0..2.0, center: 0, default: 64,
          description: 'Vibrato fade-in time in seconds (NotePitch#vibrato)',
        },
        reverb_send: { number: 91, default: 40 },
        chorus_send: { number: 93 },
      }.transform_values { |h| MIDI::ControlSpec.new(name: CONTROL_NAMES[h.fetch(:number)], **h).freeze }.freeze

      # CC 71 (GM2 "resonance", the same controller as #resonance) as a
      # position -1..1 around the knob's center, for #reso: 0 at raw 0, the
      # base amount at 64, 1 at 127.
      RESONANCE_AMOUNT = MIDI::ControlSpec.new(
        number: 71, name: CONTROL_NAMES[71], range: -1.0..1.0, center: 0, default: 64,
        description: '4-pole resonance: 0, the base at 64, 1 (Notes#reso)'
      ).freeze

      class << self
        # The default smoothing time of controller nodes (#cc, the GM-named
        # controls, #pressure, #poly_pressure, #aftertouch; seconds or a
        # Length, :adaptive or a Range of times for adaptive smoothing, or
        # false for exact steps), CONTROL_SMOOTHING unless changed.  Changes
        # apply live: every node made with the default (no +:smooth+, or
        # true) follows it from its next buffer, gliding on from its current
        # output; nodes given their own +:smooth+ keep it.  See
        # Notes::Smoother.
        attr_reader :control_smoothing

        # The default smoothing time of pitch bend (#bend,
        # #bend_semitones, and so every #hz and #freq), BEND_SMOOTHING
        # unless changed; live like .control_smoothing.
        attr_reader :bend_smoothing

        # Counts changes of the global defaults, so default-following nodes
        # notice them with one comparison per buffer.
        attr_reader :smoothing_generation

        def control_smoothing=(smooth)
          smoothing(smooth, false) # validates
          @control_smoothing = smooth
          @smoothing_generation = (@smoothing_generation || 0) + 1
        end

        def bend_smoothing=(smooth)
          smoothing(smooth, false) # validates
          @bend_smoothing = smooth
          @smoothing_generation = (@smoothing_generation || 0) + 1
        end

        # Resolves a node's +:smooth+ option: nil or true give +default+,
        # false or 0 give nil (no smoothing), :adaptive gives
        # ADAPTIVE_SMOOTHING, else a time (seconds or a Length) or a Range of
        # times (adaptive smoothing, see Notes::Smoother) as is.
        def smoothing(smooth, default)
          smooth = default if smooth.nil? || smooth == true
          return nil if smooth.nil? || smooth == false || smooth == 0
          return ADAPTIVE_SMOOTHING if smooth == :adaptive

          if smooth.is_a?(Range)
            lo, hi = smooth.begin, smooth.end
            if smoothing_time?(lo) && smoothing_time?(hi) && Length.seconds(lo) <= Length.seconds(hi)
              return smooth
            end
          elsif smoothing_time?(smooth)
            return smooth
          end

          raise ArgumentError, "Smoothing must be a time (seconds or a Length), :adaptive or a Range of times, true, or false (got #{smooth.inspect})"
        end

        private

        def smoothing_time?(t)
          t.is_a?(Length) || (t.is_a?(Numeric) && t > 0)
        end
      end
      # Notes nodes and envelopes take their fast paths for buffers without
      # events (constant frozen buffers, envelope times as numbers; see
      # Notes::Node#sample) unless the :notes_fast path is :ruby (the
      # reference path; MB::Sound::Kernels, MB_SOUND_KERNELS=notes_fast=ruby).
      # The output is the same either way; specs compare the two.
      Kernels.register :notes_fast, path: true,
        about: 'Notes nodes and envelopes: steady and constant buffers without events'

      # The default smoothing time of controllers and pressure (see
      # .control_smoothing): each MIDI value step becomes a 10 ms S-shaped
      # transition (Notes::Smoother), delayed by half that.
      CONTROL_SMOOTHING = 0.010

      # The default smoothing time of pitch bend (see .bend_smoothing):
      # shorter than CONTROL_SMOOTHING, since bend steps mostly come fast
      # (14-bit wheels) and pitch steps zipper less than level or cutoff
      # steps, while bends should feel immediate.
      BEND_SMOOTHING = 0.005

      # The bounds of `smooth: :adaptive` (see Notes::Smoother): ramps of
      # the time between value steps, at least 5 ms (a fast 7-bit knob
      # steps every few ms) and at most 200 ms (a slow 7-bit wheel steps
      # every 30-150 ms; longer gaps start new gestures).
      ADAPTIVE_SMOOTHING = (0.005..0.2)

      self.control_smoothing = CONTROL_SMOOTHING
      self.bend_smoothing = BEND_SMOOTHING

      # Shared channel-wide nodes per control stream (see .control_stream):
      # stream => { key => WeakRef(node) }.
      SHARED = ObjectSpace::WeakKeyMap.new

      # Returns the stream whose channel-wide nodes (controllers, bend,
      # pressure) +stream+ shares: +stream+ itself, or for a voice stream
      # split from another by an allocator, the stream it was split from.
      #
      # A lane of an allocator (anything with #allocator whose allocator has
      # a #stream, like MIDI::Allocator::Lane on the allocator branch) and a
      # stream or Source with a #control_parent Stream are lanes of that
      # stream, so every lane's Notes shares one node per controller, read
      # from the parent.  Transforms (channel, transpose, ...) don't count,
      # since they change what the stream carries.
      def self.control_stream(stream)
        s = stream
        while (parent = control_parent(s))
          s = parent
        end
        s
      end

      # The stream +stream+ was split from as a lane, or nil (see
      # .control_stream).
      def self.control_parent(stream)
        if stream.respond_to?(:control_parent)
          stream.control_parent
        elsif stream.respond_to?(:allocator) && stream.allocator.respond_to?(:stream)
          stream.allocator.stream
        elsif stream.source.respond_to?(:control_parent)
          stream.source.control_parent
        end
      end

      # The MIDI::Stream this instance was given (before the sustain pedal
      # transform; see #note_stream).  Controllers read it (or the stream
      # it was split from; see .control_stream), synths built from this
      # instance read it (see #to_midi_stream), and its #source is the
      # MIDI source (e.g. a LiveSource or FileSource).
      attr_reader :stream

      # The sample rate of nodes made from now on (graphs change it as
      # usual; see GraphNode::SampleRateHelper).
      attr_reader :sample_rate

      # Creates a Notes instance reading +source+ (see the class
      # description).  Note nodes read it through the sustain, sostenuto,
      # and soft pedals (MIDI::Stream#sustain) unless +sustain: false+, as
      # MB::Sound::Synth does; Synth lanes (already pedaled) and clip
      # outputs (clips have no pedals) pass false.  +:same_key+ is :count
      # (overlapping notes on one key stay held until their last note-off)
      # or :restrike (note nodes read MIDI::Stream#restrike first: a
      # re-pressed held key ends the held note, so a dropped note-off is
      # fixed by pressing the key again); nil (the default) picks :restrike
      # for real-time input (MIDI::Source#realtime_input?), else :count.
      def initialize(source, sustain: true, same_key: nil, sample_rate: 48000)
        @stream = MIDI::Stream.for(source)
        @sustain = !!sustain
        same_key ||= @stream.realtime_input? ? :restrike : :count
        unless MIDI::Allocator::SAME_KEY_MODES.include?(same_key)
          raise ArgumentError, "Unknown same_key mode #{same_key.inspect} (use #{MIDI::Allocator::SAME_KEY_MODES})"
        end
        @restrike = same_key == :restrike
        @note_stream = nil
        @control_stream = Notes.control_stream(@stream)
        @sample_rate = sample_rate.to_f
        @nodes = {}
        @control_nodes = nil # (see #own_controls)
        @envelopes = []
        @volume_envelopes = @volume_count = nil # (see #volume_envelopes)
        @part_retrigger = @part_legato = nil
        @voice_ends = nil # [[envelope, nodes], ...] (see #end_voice_with)
        @ending = nil # the nodes of @voice_ends by identity
        @quiet_check = nil
        @level_check = nil
        @rests = false
      end

      # A Proc (or anything with #call) returning true once the output of
      # the graph built on this instance has gone quiet, or nil (the
      # default) to ignore the output.  Synth sets one per lane, so voices
      # without envelopes (e.g. resonant filter pings) stay busy, and their
      # gate and trigger keep going after a MIDI file ends, until they have
      # rung out (see #idle?).
      attr_accessor :quiet_check

      # A Proc (or anything with #call) returning the measured peak level
      # of the output of the graph built on this instance, or nil (the
      # default) to use the envelope levels (see #level).  Synth sets one
      # per lane, so the :quietest steal policy also works for voices
      # without envelopes.
      attr_accessor :level_check

      # The stream read by channel-wide nodes (see .control_stream).
      attr_reader :control_stream

      # Has this instance make its own channel-wide nodes instead of sharing
      # them with every Notes on the control stream.  For internal use (a
      # live member cable's sources, which join a playing voice:
      # GraphNode::Knob::MemberCable).  Returns self.
      def own_controls
        @control_nodes = {}
        self
      end

      # True if note nodes apply the sustain pedals (see #initialize).
      def sustain?
        @sustain
      end

      # The stream note nodes read: #stream through the sustain pedal
      # transform (MIDI::Stream#sustain) with +sustain: true+, else #stream.
      #
      # The pedaled stream is made when a note node first needs it, and
      # held only by the nodes reading it (this instance keeps a weak
      # reference), so a Notes used only for controllers or as a synth's
      # source (e.g. the console's `midi`) never leaves an unread transform
      # holding the input's events back (late readers of a stream start at
      # its slowest reader).
      def note_stream
        return @stream unless @sustain || @restrike

        s = live(@note_stream)
        return s if s

        s = @stream
        s = s.restrike if @restrike
        s = s.sustain if @sustain
        @note_stream = WeakRef.new(s)
        s
      end

      # 1 while any note is held, else 0 (a Notes::Gate).
      def gate
        memo(:gate) { Gate.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end

      # A single-sample impulse at every note-on, valued at its velocity
      # (0..1; a Notes::Trigger).  Inputs that take triggers (Tone#reset,
      # Envelope +:trigger+, #smooth +reset:+) react to its rising edges.
      #
      # +legato: true+ leaves out legato note-ons (a Notes::LegatoTrigger):
      # notes that overlap or touch the last (MIDI::Touching), so they glide
      # on without a new strike (the notes `v.hz.glide(t)` glides; e.g. a
      # pinged resonator voice, as the melodic 808 is).
      #
      # With nil the voice says it, as it plays (Synth's +legato:+, a knob:
      # :"bass/synth/legato"), else it is true, as an envelope's is.
      #
      #     v.trigger(legato: true).ping(v.hz.glide(0.08).freq, decay: 2)
      def trigger(legato: false)
        raise ArgumentError, "Trigger legato: is true (legato notes give none), false, or nil (as the voice says) (got #{legato.inspect})" unless [true, false, nil].include?(legato)
        return memo([:legato_trigger, legato]) { LegatoTrigger.new(note_stream, notes: self, legato: legato, sample_rate: @sample_rate) } if legato != false

        memo(:trigger) { Trigger.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end

      # The key sync trigger (a Notes::KeyTrigger, which has the rules):
      # where a wave starts over.  In a mono voice that is at a note that
      # comes to silence; a wave whose volume goes on runs on.  With
      # +retrigger: true+ also at a note struck while the last still sounds,
      # at once, click and all.  In a voice of a
      # polyphonic Synth it is at every note, but those that add energy to a
      # voice that still rings (Envelope +retrigger: :add+; e.g. Synth's
      # +retrigger: :add+, :ring, :string).
      #
      # Oscillators from #hz key-sync to this (see NotePitch), and so should
      # tones that sync to notes by hand; #trigger keeps every note-on, for
      # envelopes and for tones that must restart at each note:
      #
      #     (v.freq * ratio).tone.reset(v.key_trigger)    # key sync, like v.hz
      #     110.hz.square.reset(v.trigger)                # restarts at every note-on
      def key_trigger(retrigger: false, legato: true)
        memo([:key_trigger, !!retrigger, !!legato]) { KeyTrigger.new(note_stream, notes: self, retrigger: retrigger, legato: legato, sample_rate: @sample_rate) }
      end

      # A KeyTrigger for one tone of a mono voice, whose settings are its own;
      # in a polyphonic Synth's voice, where every wave starts at every note,
      # the one they share.
      def own_key_trigger(**settings)
        return key_trigger unless mono_voice?
        KeyTrigger.new(note_stream, notes: self, sample_rate: @sample_rate, **settings)
      end

      # True unless this is a voice of a polyphonic Synth: one voice plays all
      # notes, so they meet.
      def mono_voice?
        s = note_stream
        !(s.respond_to?(:allocator) && !s.allocator.mono?)
      end

      # What the parts of this voice do that don't say themselves (Synth's
      # +retrigger:+ as a number, and +legato:+; nil: each by its kind).
      attr_accessor :part_retrigger, :part_legato

      # The envelopes that say when the voice is silent: those #amp_env made,
      # else every one but those that only bend a pitch or a cutoff
      # (#filter_env, #hold_last).
      def volume_envelopes
        return @volume_envelopes if @volume_envelopes && @volume_count == @envelopes.length
        amps = @envelopes.select { |e| e.respond_to?(:amp?) && e.amp? }
        @volume_count = @envelopes.length
        @volume_envelopes = (amps.empty? ? @envelopes.reject { |e| e.is_a?(NoteEnvelope) && e.bends? } : amps).grep(NoteEnvelope).select(&:strikes?)
      end
      alias key_sync_trigger key_trigger

      # The note number of the newest held note, held after release (a
      # Notes::Number), starting at the source's first note (or C4).
      #
      # +marks: true+ adds each note's pitch mark (see #pitch_mark) to its
      # number, as #freq and `v.hz` do.
      #
      # +chase: false+ keeps the number of the latest note-on through
      # content jumps (a clip swap or scene launch chases the note at the
      # new position otherwise): a sampler voice following tracker lanes
      # (Sampler::Instrument#play's +lanes:+) keeps its sample's pitch until
      # its next note-on, as a tracker channel does (tracker-2).
      # +chase: :resume+ is the same except at jumps that resume a note on
      # this voice (#resumes?), which take that note's number: sampler voices
      # resuming one-shots (regions-1).
      def number(marks: false, chase: true)
        if chase == :resume
          return memo(marks ? :marked_number_resume : :number_resume) {
            Number.new(note_stream, notes: self, sample_rate: @sample_rate, marks: marks, chase: :resume)
          }
        end
        unless chase
          return memo(marks ? :marked_number_held : :number_held) {
            Number.new(note_stream, notes: self, sample_rate: @sample_rate, marks: marks, chase: false)
          }
        end
        return memo(:marked_number) { Number.new(note_stream, notes: self, sample_rate: @sample_rate, marks: true) } if marks
        memo(:number) { Number.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end
      alias note_number number

      # The velocity (0..1) of the latest note-on (a Notes::Velocity).
      def velocity
        memo(:velocity) { Velocity.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end

      # The pitch mark (semitones) of the latest note-on, 0 without one (a
      # Notes::PitchMark; see Seq::Step#pitch): the per-note pitch of
      # sampler chop hits, which SamplerVoice reads at each note-on.  #freq
      # and `v.hz` already include it.
      def pitch_mark
        memo(:pitch_mark) { PitchMark.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end

      # 1 while the latest note-on plays its sample backwards, else 0 (a
      # Notes::ReverseMark): its reverse mark (Sequence::Event#reverse, a
      # drummer chop's `[k, 0, rev: true]`), or MIDI::Event::REVERSE_CC
      # held at 64 or more on live MIDI.  Sampler voices read it at each
      # note-on (Sampler::Instrument#play's +reverse+).
      def reverse_mark
        memo(:reverse_mark) { ReverseMark.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end

      # The flam mark of the latest note-on (a Notes::FlamMark; see
      # Seq::Step#flam): 0 without one, the spacing in seconds, or
      # FlamMark::DEFAULT for the kit's own spacing.  Drum kits read it at
      # each hit (Drums::Flams).
      def flam_mark
        memo(:flam_mark) { FlamMark.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end

      # The release velocity (0..1) of the latest note-off (a Notes::Lift),
      # 64/127 until the first one.
      def lift
        memo(:lift) { Lift.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end
      alias release_velocity lift

      # A single-sample impulse of 1 at every :choke event (see
      # MIDI::Event.choke) and all sound off (CC 120) (a Notes::Choke).
      # Envelopes from this instance release over Envelope::CHOKE_TIME at
      # each one.
      def choke
        memo(:choke) { Choke.new(note_stream, notes: self, sample_rate: @sample_rate) }
      end

      # True if content jump +chase+ (a MIDI::Source::Chase) resumes its
      # note on this voice: the jump landed inside a note that sounded in
      # the content playing now (Chase#resume, the seconds since it
      # started), and this Notes' stream isn't a Synth lane that its
      # allocator didn't give the note to (MIDI::Allocator#resume_lane).
      # One-shot sampler voices start the note's sample that far in, so a
      # jump plays what an uninterrupted run plays there
      # (Sampler::Instrument#play's +resume+, GraphNode::SamplerVoice;
      # regions-1); #number(chase: :resume) takes its number.
      def resumes?(chase)
        t = chase.resume
        return false unless t && t > 0
        !@stream.respond_to?(:resume_lane?) || @stream.resume_lane?(chase)
      end

      # The frequency in Hz of #number plus pitch bend (MIDI::Event#bend_semitones,
      # with the stream's bend range) through the session Tuning (a
      # Notes::Frequency).
      #
      # Each note's pitch mark (#pitch_mark: cents-scale notes locked with
      # `micro: :mark`, chop hits) is part of its frequency (maintainer
      # decision 2026-10-18; notes without marks are unchanged), so marked
      # notes sound the same in voices and samplers and still export as
      # bends.  +marks: false+ leaves the marks out (samplers add them
      # themselves at each note-on; a voice can read #pitch_mark itself).
      #
      # +chase: false+ follows the number of the latest note-on through
      # content jumps (see #number): samplers play with it, since a sample
      # voice still sounding at a clip swap or scene launch was started by
      # the old content and keeps its pitch (its ratio to the note-on's
      # frequency), where a chased number would retune it by the key
      # difference (tracker-2).  +chase: :resume+ also takes a resumed
      # note's number (see #number and #resumes?).
      def freq(marks: true, chase: true)
        if chase == :resume
          return memo(marks ? :freq_resume : :freq_unmarked_resume) {
            Frequency.new(number(marks: marks, chase: :resume), offsets: [bend_semitones], sample_rate: @sample_rate)
          }
        end
        unless chase
          return memo(marks ? :freq_held : :freq_unmarked_held) {
            Frequency.new(number(marks: marks, chase: false), offsets: [bend_semitones], sample_rate: @sample_rate)
          }
        end
        return memo(:freq_unmarked) { Frequency.new(number, offsets: [bend_semitones], sample_rate: @sample_rate) } unless marks
        memo(:freq) { Frequency.new(number(marks: true), offsets: [bend_semitones], sample_rate: @sample_rate) }
      end
      alias frequency freq

      # The period of #freq in seconds (a node: 1 / freq), e.g. the delay
      # of a Karplus-Strong string (`y.delay(v.period, smooth: false)`;
      # see GraphNode#feedback and bin/synths/pluck.rb).
      def period
        memo(:period) { 1 / freq }
      end

      # The Notes::Frequency for NotePitch +settings+ at +sample_rate+,
      # made by the block once and shared by every pitch with the same
      # settings (e.g. each `v.hz.transpose(7)`), so tones on equal pitches
      # read one Frequency node through a Tee.  Default settings at this
      # instance's rate give #freq.  Used by NotePitch#freq.
      def frequency_for(settings, sample_rate)
        return freq if settings == NotePitch::DEFAULTS && sample_rate.to_f == @sample_rate
        memo([:frequency, settings, sample_rate.to_f]) { yield }
      end

      # Pitch bend, -1..1 (a Notes::Bend shared by every Notes instance on
      # the control stream), smoothed over +:smooth+ (default
      # Notes.bend_smoothing; false for exact steps; see Notes::Smoother).
      def bend(smooth: nil)
        shared(smooth_key(:bend, smooth)) { Bend.new(@control_stream, sample_rate: @sample_rate, smooth: smooth) }
      end

      # Pitch bend in semitones (a shared Notes::Bend): with +range+ nil,
      # the stream's bend range (2 semitones unless RPN 0 or
      # MIDI::Stream#bend_range changes it; see MIDI::Event#bend_semitones),
      # or +range+ (an Interval or semitones, e.g. `12.st`) for full bend.
      # Smoothed like #bend.
      def bend_semitones(range = nil, smooth: nil)
        range = range.nil? ? :stream : Interval.semitones(range).to_f
        shared(smooth_key([:bend, range], smooth)) { Bend.new(@control_stream, range: range, sample_rate: @sample_rate, smooth: smooth) }
      end

      # A MIDI controller as a shared Notes::Control node (one per control
      # stream and spec), mapped linearly from raw 0..127 to +range+ (see
      # MIDI::ControlSpec for other mappings; pass a spec to #control),
      # starting at the raw +default+ (0..127).  Each value step glides over
      # +:smooth+ (default Notes.control_smoothing, 10 ms; a time in seconds
      # or a Length, or false for exact steps on the event samples; switch
      # controllers step unless given a time; see Notes::Smoother).
      #
      #     v.cc(1)                        # mod wheel, 0..1
      #     v.cc(16, range: 200..2000)     # general purpose 1 as a cutoff
      #     v.cc(74, smooth: 30.ms)        # a slower glide
      #     v.cc(20, smooth: false)        # exact steps
      #
      # A 14-bit controller pair (`v.cc([1, 33])`) or a parameter as a
      # knob's +cc:+ names it (`v.cc({ nrpn: 129 })`) reads like #nrpn,
      # with +default+ in +range+'s units.
      def cc(number, range: 0.0..1.0, default: nil, name: nil, description: nil, smooth: nil)
        unless number.is_a?(Integer)
          return param_control(MIDI::ParamNumber.of(number), range: range, default: default, smooth: smooth)
        end
        default ||= 0

        # (without a name, the voices' name for the controller: "Brightness"
        # for 74; control-names-1)
        control(MIDI::ControlSpec.new(number: number, range: range, default: default, name: name || CONTROL_NAMES[number], description: description), smooth: smooth)
      end

      # A shared Notes::Control node for a MIDI::ControlSpec (see #cc).
      def control(spec, smooth: nil)
        shared(smooth_key([:cc, spec], smooth)) { Control.new(@control_stream, spec, sample_rate: @sample_rate, smooth: smooth) }
      end

      # An NRPN at full 14-bit resolution as a shared Notes::ParamControl,
      # mapped onto +range+ along +curve+ (MB::Sound::Param::CURVES:
      # :linear, :exp, ...), starting at +default+ (in +range+'s units; its
      # begin if nil) and smoothed like #cc.  +number+ is the 14-bit number
      # (0..16383, MSB times 128 plus LSB, as a BCF2000 shows it) or
      # [msb, lsb].  The same parameter a knob follows with `cc: { nrpn:
      # 129 }`, read straight into a graph.
      #
      #     play midi.hz.saw.lp4(midi.nrpn(129, range: 100..8000, curve: :exp))
      #     midi.nrpn([1, 1])                         # the same NRPN by halves
      def nrpn(number, range: 0.0..1.0, default: nil, curve: :linear, smooth: nil)
        param_control(MIDI::ParamNumber.of(nrpn: number), range: range, default: default, curve: curve, smooth: smooth)
      end

      # An RPN, like #nrpn (`midi.rpn(0)` is pitch bend sensitivity).
      def rpn(number, range: 0.0..1.0, default: nil, curve: :linear, smooth: nil)
        param_control(MIDI::ParamNumber.of(rpn: number), range: range, default: default, curve: curve, smooth: smooth)
      end

      # A controller learned from the first one moved after this node
      # starts playing: a plain controller as itself, an NRPN or RPN at
      # full resolution (a Notes::ParamControl; #param says which it took).
      # Each call is its own node, learning on its own.  Options as #nrpn.
      #
      #     cut = midi.learn(range: 100..8000, curve: :exp)
      #     play midi.hz.saw.lp4(cut)                 # then move a fader
      #     cut.param                                 # => { nrpn: 129 }
      def learn(range: 0.0..1.0, default: nil, curve: :linear, smooth: nil)
        ParamControl.new(@control_stream, nil, range: range, default: default, curve: curve, sample_rate: @sample_rate, smooth: smooth)
      end

      # A shared Notes::ParamControl on +param+ (a MIDI::ParamNumber).
      private def param_control(param, range:, default:, curve: :linear, smooth: nil)
        shared(smooth_key([:param, param, range, default, curve], smooth)) do
          ParamControl.new(@control_stream, param, range: range, default: default, curve: curve, sample_rate: @sample_rate, smooth: smooth)
        end
      end

      GM_CONTROLS.each do |name, spec|
        define_method(name) { |smooth: nil| control(spec, smooth: smooth) }
      end
      alias modulation mod
      alias mod_wheel mod
      alias breath_controller breath
      alias foot_controller foot
      alias sound_brightness brightness
      alias timbre resonance

      # A MIDI::ControlMap of the controller nodes in use on this instance's
      # control stream (shared by every Notes instance there, so every lane
      # of a synth), for control lists and ACID XML (`midi.controls` in the
      # console; see MIDI::ControlMap#to_acid_xml).
      def controls
        MIDI::ControlMap.new(self)
      end

      # The MIDI::ControlSpecs of the controller nodes in use on this
      # instance's control stream (CCs, pitch bend, including the bend
      # inside #hz and #freq, and channel pressure), plus the sustain pedals
      # (MIDI::Transform::Sustain::CONTROL_SPECS) while note nodes read
      # through them (see #note_stream), sorted by controller number (see
      # #controls).
      def control_specs
        cache = SHARED[@control_stream] || {}
        specs = cache.values.filter_map { |ref| live(ref) }.grep(ChannelNode).flat_map(&:control_specs)
        specs += MIDI::Transform::Sustain::CONTROL_SPECS if @sustain && live(@note_stream)
        specs << MIDI::ControlSpec.poly_pressure if @nodes.any? { |k, ref| (k == :poly_pressure || (k.is_a?(Array) && k[0] == :poly_pressure)) && live(ref) }
        specs += @stream.param_control_specs if @stream.respond_to?(:param_control_specs)
        specs.uniq.sort_by { |s| [*s.key, s.name, s.range.begin] }
      end

      # Channel pressure (aftertouch), 0..1 (a shared Notes::Pressure),
      # smoothed like #cc.  See #aftertouch for either kind of pressure.
      def pressure(smooth: nil)
        shared(smooth_key(:pressure, smooth)) { Pressure.new(@control_stream, sample_rate: @sample_rate, smooth: smooth) }
      end
      alias channel_pressure pressure

      # Polyphonic key pressure (poly aftertouch, MIDI 0xA0), 0..1, of this
      # voice's note: the newest held note's pressure (a
      # Notes::PolyPressure).  In a Synth, each lane gets the pressure of
      # the key it plays (MIDI::Allocator routes it), so every note of a
      # chord follows its own finger.  Smoothed like #cc, except that each
      # note starts at its own pressure at once.
      #
      #     play midi.synth { |v| v.hz.saw.lp4(v.cutoff(400) * (2 ** (v.poly_pressure * 3))) * v.amp_env }
      def poly_pressure(smooth: nil)
        memo(smooth_key(:poly_pressure, smooth)) { PolyPressure.new(note_stream, notes: self, sample_rate: @sample_rate, smooth: smooth) }
      end
      alias key_pressure poly_pressure
      alias poly_aftertouch poly_pressure

      # Aftertouch of either kind, 0..1: the larger of #poly_pressure and
      # channel #pressure (a Notes::Aftertouch), so a patch works with
      # keyboards that send either (the SQ-80 sends one or the other) and
      # doesn't double when one sends both.  (Before poly pressure, this
      # was an alias of #pressure.)  +:smooth+ applies to both (see #cc).
      def aftertouch(smooth: nil)
        memo(smooth_key(:aftertouch, smooth)) { Aftertouch.new(poly_pressure(smooth: smooth), pressure(smooth: smooth), sample_rate: @sample_rate) }
      end

      # What the newest note says, smoothed, for what all the notes of a track
      # share (a Notes::Newest of +word+: :velocity, :key, :pressure, or :gate).
      # For internal use (the sources of live cables:
      # GraphNode::Knob::SharedPlace).
      def newest(word, mono: true)
        memo([:newest, word, mono]) { Newest.new(note_stream, word: word, mono: mono, notes: self, sample_rate: @sample_rate) }
      end

      # Envelope helpers: the MB::Sound::EnvelopeMethods presets (positional
      # attack, decay, sustain, release, plus any Envelope options) as
      # Notes::NoteEnvelopes wired to this instance's #gate, #trigger,
      # #velocity, and #choke, registered for #idle?.  +lift: true+ also
      # wires #lift (release velocity scales the release time; off by
      # default), or pass a node.  GM2 time scaling (NoteEnvelope#gm) is on
      # unless +gm: false+ or `.gm(false)`.  +mask:+ (a node) multiplies the
      # gate and trigger: 0 where the envelope should ignore notes (a
      # SoundFont layer's envelope for notes its zones don't cover).
      #
      #     play v.hz.saw * v.amp_env(0.01, 0.3, 0.6, 0.5)
      #     v.filt_env(0, 0.4, 0.3, 0.3, depth: 3).gm(false)
      def env(attack = nil, decay = nil, sustain = nil, release = nil, **options)
        note_envelope(:env, attack, decay, sustain, release, **options)
      end

      # Says that it's #env (see EnvelopeMethods#envelope).
      def envelope(*, **) = EnvelopeMethods.not_env('v.')

      # An amplitude envelope (see #env and EnvelopeMethods#amp_env).
      def amp_env(attack = nil, decay = nil, sustain = nil, release = nil, **options)
        note_envelope(:amp_env, attack, decay, sustain, release, **options)
      end
      alias amp_envelope amp_env

      # An FM index envelope (see #env and EnvelopeMethods#fm_env).
      def fm_env(attack = nil, decay = nil, sustain = nil, release = nil, **options)
        note_envelope(:fm_env, attack, decay, sustain, release, **options)
      end
      alias fm_envelope fm_env

      # A filter cutoff multiplier envelope (see #env and
      # EnvelopeMethods#filter_env).
      def filter_env(attack = nil, decay = nil, sustain = nil, release = nil, **options)
        note_envelope(:filter_env, attack, decay, sustain, release, **options)
      end
      alias filt_env filter_env
      alias filter_envelope filter_env

      # An SQ-80-style envelope (a NoteEnvelope) from panel values: levels
      # +:l1+, +:l2+, +:l3+ (-63..+63, L3 = sustain), times +:t1+..+:t4+
      # (0..63, the manual's time chart), +:lv+ (velocity to levels, 0..63)
      # with +:lv_curve+ (:linear or :exp), +:t1v+ (velocity shortens T1),
      # +:tk+ (higher keys shorten T2 and T3), +:second_release+ (the T4 "R"
      # pseudo-reverb tail), +:cycle+ (CYC: run every stage, ignoring the
      # key-up), +:loop+ (an extension: repeat from a segment while held),
      # +:restart+ (true: every note starts from 0, the SQ-80's ENV
      # restart mode; Envelope retrigger: 1),
      # and +:curve+.  See MB::Sound::SQ80.env_options.  Other options are
      # Envelope's (e.g. +:retrigger+, +:octaves+).  Multiply by a depth or
      # move a value with #around for bipolar modulation.
      #
      #     amp = v.sq80_env(l1: 63, l2: 50, l3: 40, t1: 0, t2: 30, t3: 40, t4: 30, lv: 40)
      #     wah = v.sq80_env(l1: 63, l2: -20, l3: 10, t1: 10, t2: 20, t3: 20, t4: 25, loop: :t2)
      def sq80_env(lift: false, gm: true, **panel)
        known = SQ80.method(:env_options).parameters.map(&:last) - [:velocity, :key]
        env_opts = panel.slice(*known)
        options = panel.except(*known)
        opts = SQ80.env_options(velocity: velocity, key: number, **env_opts)
        segments = opts.delete(:segments)
        note_envelope(:adsr, segments, nil, nil, nil, lift: lift, gm: gm, gate: !panel[:cycle], **opts, **options)
      end

      # A Pitch following the held note and pitch bend (a
      # Notes::NotePitch), whose oscillators reset their phase at each
      # note-on (key sync, #key_trigger: not at re-strikes that add energy
      # to a sounding voice) unless they are #free or #lfo.
      #
      #     play v.hz.saw * v.amp_env
      #     play v.hz.bend_range(12.st).square.free * v.amp_env
      def hz
        @pitch ||= NotePitch.new(self)
      end
      alias tone hz
      alias pitch hz

      # Key tracking as a source: the held note's distance from C4 in
      # octaves, (note - 60) / 12, so a cable of 1 octave follows the keys
      # fully and 0.5 octave half as much (live knobs M1a; the maintainer's
      # name, 2026-12-19).  The same node every call.
      #
      #     v.hz.saw.lp4(v.keytrack.around(800.hz, 0.5.oct))   # half an octave per octave
      #     v.hz.saw.lp4(v.keytrack.around(800.hz, 1.oct, curve: Curve[C2 => -1, C4 => 0, C6 => 0.5]))   # and a curve over the keys
      def keytrack
        memo(:key_octaves) { MB::Sound::Curve::Reading.mark(((number - 60.0) * (1.0 / 12)).named('key octaves'), :key) }
      end

      # A filter cutoff in Hz following the notes (a Notes::Cutoff), for
      # GraphNode#filter's +cutoff:+: +base+ (Hz, a Pitch, or a node) ×
      # brightness (CC 74, ±2 octaves around 64; GM, on unless +gm: false+
      # or `.gm(false)`) × +env+ (a cutoff multiplier such as #filt_env; by
      # default filt_env(0, 0.4, 0.3, 0.3) with a depth of 2 octaves; false
      # for none) × key tracking 2 ** ((note − 60) / 12 × +keytrack+) (0.5
      # by default: half an octave per octave).
      #
      #     play v.hz.saw.filter(:lowpass, cutoff: v.cutoff(800), quality: v.quality(4)) * v.amp_env
      #     v.cutoff(300, env: v.filt_env(0.01, 1, 0.2, 0.5, depth: 4), keytrack: 1)
      def cutoff(base, env: nil, keytrack: 0.5, gm: true)
        base = base.constant? ? base.frequency : base.freq if base.is_a?(MB::Sound::Pitch)
        own = env.nil?
        env = filt_env(0, 0.4, 0.3, 0.3, gm: gm) if own
        env = nil if env == false

        c = Cutoff.new(base, number: number, keytrack: keytrack, env: env, brightness: -> { brightness }, sample_rate: @sample_rate)
        c.own_env! if own
        c.gm(gm)
      end

      # A filter quality following resonance (a Notes::Quality), for
      # GraphNode#filter's +quality:+: +q+ (a number or node) × CC 71
      # (x0.5 at 0, x1 at 64, x4 at 127, exponential; GM, on unless +gm:
      # false+ or `.gm(false)`).
      def quality(q = 1.0, gm: true)
        Quality.new(q, resonance: -> { resonance }, sample_rate: @sample_rate).gm(gm)
      end

      # A 0..1 resonance amount following resonance (CC 71; a
      # Notes::Resonance), for GraphNode#lp4's +resonance:+: +amount+ (a
      # number or node) at 64, falling linearly to 0 at 0 and rising
      # linearly to 1 at 127, so the knob always reaches both ends (GM, on
      # unless +gm: false+ or `.gm(false)`).  #quality is the same control
      # for 2-pole filters (a Q multiplier).  Alias #resonance_amount
      # (#resonance is the raw CC 71 node).
      #
      #     v.hz.saw.lp4(v.cutoff(300), resonance: v.reso(0.6)) * v.amp_env
      def reso(amount = 0.5, gm: true)
        Resonance.new(amount, control: -> { control(RESONANCE_AMOUNT) }, sample_rate: @sample_rate).gm(gm)
      end
      alias resonance_amount reso

      # Velocity at or above which #accent counts a note as accented: 0.8
      # (MIDI 102) sits between the plain accent velocity (1.0) and both
      # the default (0.75) and Seq#acid's normal velocity (0.6).
      ACCENT_THRESHOLD = 0.8

      # The accent sweep's gain (see #accent_sweep).
      ACCENT_SWEEP_GAIN = 1.6

      # 1 while the latest note is accented (velocity at least +threshold+),
      # else 0, held per note (a Notes::Accent).  Accents come from note
      # marks (`!A1`, Seq#acid) or played velocity.
      #
      # With +struck: true+ it is the accent of the note struck last, which a
      # joined note (see #trigger) leaves as it is: for what belongs to a
      # strike, as how fast its envelope falls.
      #
      #     amp = v.amp_env * (0.6 + 0.4 * v.accent)
      def accent(threshold = ACCENT_THRESHOLD, struck: false)
        return memo([:struck_accent, threshold.to_f]) { StruckAccent.new(accent(threshold), trigger(legato: true), sample_rate: @sample_rate) } if struck
        memo([:accent, threshold.to_f]) { Accent.new(note_stream, threshold: threshold, notes: self, sample_rate: @sample_rate) }
      end

      # The TB-303's accent sweep: +env+ (usually #acid_env) on accented
      # notes (#accent with +threshold+) through a capacitor that doesn't
      # fully discharge between notes (a first-order lowpass at
      # 2 - 0.8 × +resonance+ Hz, or +hz+), times ACCENT_SWEEP_GAIN, so
      # runs of accents build up: peaks of about 0.57, 0.78, 0.86 on three
      # accented sixteenths in a row at 128 BPM (a 0.2 s decay, resonance
      # 0.75).  On the 303 the resonance pot sits in this path, so more
      # resonance gives a slower, longer sweep; +resonance+ is a number.
      # Add it to a filter's octaves and to the level (see
      # bin/synths/acid.rb).
      #
      #     meg = v.acid_env(decay: 1.56)
      #     sweep = v.accent_sweep(meg, resonance: 0.8)
      #     cutoff = 2 ** (meg * 3 + sweep * 2) * 300
      def accent_sweep(env, resonance: 0.5, hz: nil, threshold: ACCENT_THRESHOLD)
        resonance = Float(resonance)
        hz = Float(hz || (2.0 - 0.8 * resonance.clamp(0.0, 1.0)))
        raise ArgumentError, "Accent sweep frequency must be positive (got #{hz})" unless hz > 0

        lowpass = MB::Sound::Filter::FirstOrder.new(:lowpass, @sample_rate, hz)
        ((env * accent(threshold)).filter(lowpass) * ACCENT_SWEEP_GAIN).named('Accent sweep')
      end

      # #acid_env's default curve: an exponential fall like the 303's RC
      # discharge (user's pick, 2026-10-10, listening bench omnibus2 round
      # 2: "curve 30, times x2.6 (equal half-way)").
      ACID_ENV_CURVE = 30

      # How much longer #acid_env's curve-30 decay times are than linear
      # ones that pass half-way at the same time (a curve-30 fall is
      # half-way at 0.192 of its time, a linear one at 0.5).
      ACID_ENV_TIME_SCALE = 2.6

      # #acid_env's default decay (0.6 s linear, x ACID_ENV_TIME_SCALE).
      ACID_ENV_DECAY = 0.6 * ACID_ENV_TIME_SCALE

      # #acid_env's default accent decay (0.2 s linear, x
      # ACID_ENV_TIME_SCALE).
      ACID_ENV_ACCENT_DECAY = 0.2 * ACID_ENV_TIME_SCALE

      # The TB-303's filter envelope (MEG): an instant attack and a decay
      # to 0 over +decay+ seconds (a number, Length, or node), or
      # +accent_decay+ (the shortest) where an accented note (#accent with
      # +threshold+) strikes it.  Velocity doesn't scale it (use #accent or
      # #accent_sweep).  Slid and joined notes don't restart it
      # (Envelope#legato), nor do they change how fast it falls.  The fall is
      # exponential (+curve:+ ACID_ENV_CURVE, 30; takes Envelope
      # curves), with times ACID_ENV_TIME_SCALE (2.6) times a linear
      # fall's that passes half-way at the same moment: defaults 1.56 s
      # and 0.52 s (0.6 and 0.2 linear; the 303's DECAY knob spans 0.2 to
      # 2 s half-way-equivalent linear, so about 0.5 to 5.2 s here).
      # `curve: :linear, decay: 0.6, accent_decay: 0.2` is the earlier
      # linear MEG.  Multiply by the envelope amount in octaves for a
      # cutoff.
      #
      #     cutoff = 2 ** (v.acid_env(decay: 1.3) * 3) * 250
      def acid_env(decay: ACID_ENV_DECAY, accent_decay: ACID_ENV_ACCENT_DECAY, attack: 0.003, release: 0.02, threshold: ACCENT_THRESHOLD, curve: ACID_ENV_CURVE, gm: false)
        decay = Length.seconds(decay) unless decay.respond_to?(:sample)
        accent_decay = Length.seconds(accent_decay)
        # (a joined accent doesn't cut the fall under way to a third)
        struck = accent(threshold, struck: true)
        time = if decay.respond_to?(:sample)
                 decay + struck * (decay * -1 + accent_decay)
               else
                 struck * (accent_decay - decay) + decay
               end
        env(attack, time, 0.0, release, sensitivity: 1.0..1.0, curve: curve, gm: gm)
      end

      # Vibrato in semitones (a node, for pitch offsets; see
      # NotePitch#vibrato): a sine LFO at +rate+ Hz reset at each note-on, ×
      # +depth+ semitones, × a fade-in over +delay+ seconds after each
      # note-on (Notes::FadeIn).  Defaults: rate = #vibrato_rate (CC 76,
      # 5.5 Hz at 64); depth = #mod × 0.5 semitones × #vibrato_depth (CC 77,
      # x1 at 64); delay = #vibrato_delay (CC 78, 0 at 64) when rate and
      # depth are both defaults, else 0.  Numbers, Intervals (depth), and
      # nodes are all accepted.
      def vibrato(rate = nil, depth: nil, delay: nil)
        defaults = rate.nil? && depth.nil?
        rate ||= vibrato_rate
        depth = depth.nil? ? mod * vibrato_depth * 0.5 : (depth.respond_to?(:sample) ? depth : Interval.semitones(depth).to_f)
        delay ||= defaults ? vibrato_delay : 0

        lfo(rate, shape: :sine, depth: depth, delay: delay).named('vibrato')
      end

      # LFO shapes for #lfo, with aliases.
      LFO_SHAPES = {
        sine: :sine, sin: :sine,
        triangle: :triangle, tri: :triangle,
        saw: :ramp, ramp: :ramp, sawtooth: :ramp,
        square: :square, sqr: :square,
        noise: :noise, random: :noise, sh: :noise, sample_hold: :noise,
      }.freeze

      # LFO phase modes for #lfo (+:sync+).
      LFO_SYNC = [:key, :free, :random].freeze

      # A per-voice LFO for modulation (SQ-80 style; a Multiplier of a Tone
      # made with Tone#lfo, its depth, and a fade-in):
      #
      # +rate+ - Hz (a number or a node, e.g. following poly pressure), or a
      #          musical length (a Duration such as `1.n8` or `2.bars`: one
      #          cycle per length, following the tempo and locked to the
      #          timeline), or a node counted in bars (`lfo_bars.bars`,
      #          GraphNode#bars: a tempo LFO whose cycle follows a param or
      #          knob while playing, with no phase jump).
      # +:shape+ - :triangle (default; alias :tri), :saw (rising; :ramp),
      #            :square (:sqr), :sine, or :noise (alias :random, :sh):
      #            a random value held for each cycle (sample and hold; see
      #            GraphNode::SampleHold).  LFO shapes keep exact edges below
      #            15 Hz (Tone#lfo).
      # +:depth+ - Output scale (a number, Interval as semitones, or node;
      #            default 1).
      # +:delay+ - Seconds (or a node) over which the depth fades in after
      #            each note-on (Notes::FadeIn), from +:from+ (a fraction
      #            of the depth, default 0) to the full depth; the SQ-80's
      #            L1 -> L2 depth ramp.
      # +:retrigger+, +:legato+ - whether it restarts at a struck note that
      #                           comes while the last still sounds (true), and
      #                           runs on through a legato one (true), in a mono
      #                           voice (as KeyedTone's).
      # +:sync+ - :key (default for Hz rates: restart at phase 0 at each
      #           struck note, the SQ-80's RESET), :free (never restart; tempo
      #           LFOs stay locked to the timeline, the default for
      #           Durations), or :random (a random phase at each note-on).
      # +:wheel+ - Mod wheel depth added to the depth (wheel × this; e.g.
      #            0.5 or `1.st`), the SQ-80's LFO MOD source.
      # +:pressure+ - Aftertouch depth added the same way (#aftertouch:
      #               poly or channel pressure).
      # +:unipolar+ - true for 0..1 instead of -1..1 (the SQ-80's square is
      #               unipolar).
      # +:human+ - Random rate variation, a fraction of the rate (e.g. 0.2),
      #            changing once per cycle (the SQ-80's HUMAN; numeric
      #            rates only).
      # +:seed+ - Seed for the :noise shape, random phases, and :human.
      # +:skew+ - For the triangle: the fraction of each cycle spent rising
      #           (0.5, the default, is the plain triangle; toward 1 a
      #           rising ramp with a quick fall, toward 0 a falling one), a
      #           number between 0 and 1.  Like every shape it crosses its
      #           middle rising at phase 0, so it peaks at skew / 2 and falls
      #           to its low point at 1 - skew / 2 (`phase: 1 - skew / 2`
      #           starts it from its low point).  Exact edges (a phasor through a clip, not Tone#pwm,
      #           which warps a triangle's two lobes instead of its slopes).
      # +:phase+ - Starting phase in cycles (Tone#with_phase; key-synced
      #            LFOs restart there; tempo LFOs keep that offset from the
      #            timeline).
      #
      #     v.hz.transpose(v.lfo(5.5, depth: 0.3, delay: 0.4, wheel: 0.5))   # delayed vibrato
      #     cutoff = v.cutoff(400) * (2 ** v.lfo(1.n8, shape: :square, depth: 1))
      #     v.lfo(v.poly_pressure.around(1, 3.oct), shape: :noise)   # pressure speeds it up
      #     v.lfo(1.n4, skew: 0.9, phase: 0.55, unipolar: true)   # low on each beat, rising, falling just before the next
      def lfo(rate = 5.0, shape: :triangle, depth: 1.0, delay: 0, from: 0, sync: nil, wheel: nil, pressure: nil, unipolar: false, human: nil, seed: nil, skew: nil, phase: nil, retrigger: nil, legato: nil)
        wave = LFO_SHAPES.fetch(shape) { raise ArgumentError, "Unknown LFO shape #{shape.inspect} (#{LFO_SHAPES.keys.join(', ')})" }
        skew = nil if skew == 0.5
        if skew
          raise ArgumentError, "skew: shapes the triangle LFO (got shape: #{shape.inspect})" unless wave == :triangle
          raise ArgumentError, "skew: must be a number between 0 and 1, exclusive (got #{skew.inspect})" unless skew.is_a?(Numeric) && skew.real? && skew > 0 && skew < 1
        end
        phase = Phase.cycles(phase) if phase
        raise ArgumentError, "phase: must be a number of cycles or a Phase (got #{phase.inspect})" unless phase.nil? || phase.is_a?(Numeric)
        tempo = rate.is_a?(MB::Sound::Sequence::Duration) || rate.is_a?(MB::Sound::Sequence::NodeDuration)
        sync ||= tempo ? :free : :key
        raise ArgumentError, "LFO sync must be one of #{LFO_SYNC} (got #{sync.inspect})" unless LFO_SYNC.include?(sync)
        raise ArgumentError, 'human: needs a numeric or node rate' if human && tempo

        depth = Interval.semitones(depth).to_f if depth.is_a?(Interval)
        rate = lfo_human(rate, human, seed) if human && human != 0

        tone = tempo ? rate.lfo : KeyedLfo.new(frequency: rate, sample_rate: @sample_rate).lfo
        # (a voice of its own for each note: it starts at every one, also where
        # the wave runs on, #key_trigger)
        restart = -> { !mono_voice? ? trigger : own_key_trigger(retrigger: retrigger.nil? ? true : retrigger, legato: legato, wave: false) }
        tone = case wave
               when :sine then tone
               when :noise then tone.asquare
               when :triangle then skew ? tone.phasor : tone.triangle
               else tone.public_send(wave)
               end
        tone.with_phase(phase) if phase
        case sync
        when :key then phase ? tone.reset(restart.call, to: phase) : tone.reset(restart.call)
        when :random then tone.reset(restart.call, to: :random).tap { |t| t.seed = seed if seed }
        end

        src = if wave == :noise
                tone.sample_hold(range: unipolar ? 0.0..1.0 : -1.0..1.0, seed: seed)
              elsif skew
                lfo_skewed(tone, skew, unipolar)
              else
                unipolar ? tone.at(0..1) : tone
              end

        depth = lfo_depth(depth, wheel, pressure)
        parts = [src, depth]
        unless delay == 0
          fade = FadeIn.new(note_stream, delay: delay, notes: self, sample_rate: @sample_rate, legato: legato)
          fade = fade * (1.0 - from) + from unless from == 0
          parts << fade
        end
        GraphNode::Multiplier.new(parts, sample_rate: @sample_rate).named('lfo')
      end

      # The envelopes made through this instance (see #env).
      def envelopes
        @envelopes.dup
      end

      # Records +envelope+ as one of this instance's envelopes, so #idle?
      # waits for it.  Envelope helpers call this.  Returns +envelope+.
      def register(envelope)
        @envelopes << envelope unless @envelopes.any? { |e| e.equal?(envelope) }
        envelope
      end

      # Records one voice's sound: sampler +voices+ multiplied by a volume
      # +envelope+ (registered here too), with +modulators+ (modulation
      # envelopes) heard only through them.  Their product is silent once
      # either factor has finished: the envelope idle at 0 (a looped
      # sample would play on at zero gain) or every voice idle (a one-shot
      # sample has ended while its envelope still releases: SoundFont kits
      # release over 100 s).  Then, with no note held, these nodes no
      # longer keep the voice awake (#voice_ended?), and a Synth lane or
      # sub-lane that falls asleep there, after a cell of exact silence,
      # ends the notes of all of them (#end_voice!: Envelope#end_note!,
      # GraphNode::SamplerVoice#end_note!), instead of rendering silence
      # for good (piano-cost-1).  Instrument#play calls this unless given
      # (or made with) `ends: :sample`.  Returns +envelope+.
      def end_voice_with(envelope, voices, modulators = [])
        register(envelope)
        group = [envelope, voices.dup.freeze, modulators.dup.freeze].freeze
        (@voice_ends ||= []) << group
        @ending ||= {}.compare_by_identity
        [envelope, *voices, *modulators].each { |n| @ending[n] = true }
        envelope
      end

      # The [envelope, voices, modulators] groups #end_voice_with recorded
      # (empty if none).
      def voice_ends
        @voice_ends || []
      end

      # True if +node+ was given to #end_voice_with.
      def ending?(node)
        !@ending.nil? && @ending.key?(node)
      end

      # True if the sound of +group+ (one of #voice_ends) has finished: its
      # envelope idle at 0, or every one of its voices idle.
      def self.voice_finished?(group)
        group[0].idle? || group[1].all?(&:idle?)
      end

      # True if #end_voice_with recorded voices and they can end now: no
      # note held, every recorded voice finished (Notes.voice_finished?),
      # and every other registered envelope idle.
      def voice_ended?
        return false if @voice_ends.nil? || held?

        ending = @ending
        @voice_ends.all? { |g| Notes.voice_finished?(g) } && @envelopes.all? { |e| ending.key?(e) || e.idle? }
      end

      # Ends the notes of every node of the finished groups in +groups+
      # (#voice_ends by default; see #end_voice_with).  Synth lanes and
      # sub-lanes call it where they fall asleep with the voice ended.
      def end_voice!(groups = @voice_ends)
        return if groups.nil?

        groups.each do |g|
          next unless Notes.voice_finished?(g)

          env, voices, mods = g
          env.end_note! unless env.idle?
          voices.each(&:end_note!)
          mods.each(&:end_note!)
        end
        nil
      end

      # True if this instance's gate, trigger, and choke nodes end on their
      # grid (no envelopes made through it and no #quiet_check; see
      # Notes::Node).
      def grid_end?
        @envelopes.empty? && @quiet_check.nil?
      end

      # True if envelopes made through this instance (NoteEnvelopes that
      # have rendered) end its graph on their grid (see NoteEnvelope#sample
      # and #grid_idle; fixes-13).
      def envelope_end?
        envelope_grid? && @envelopes.any? { |e| e.respond_to?(:grid_frames) && e.grid_frames > 0 }
      end

      # True if this instance's envelopes may end its graph on their grid
      # (see #envelope_end?): not for a Synth lane's Notes (with a
      # #quiet_check).
      def envelope_grid?
        @quiet_check.nil?
      end

      # Set by Synth for a lane's Notes: true if the nodes and envelopes of
      # the lane don't end when the stream is over, since the Synth ends, on
      # its grid (see Synth#check_end, Node#finished?).
      attr_writer :rests

      # See #rests=.
      def rests?
        @rests
      end

      # The frame (of the note nodes' and envelopes' own output, counted
      # from their first sample) where this instance's envelopes ended its
      # graph (see #grid_idle), or nil while it goes on.  A seek or restart
      # of the note stream (a new generation) cancels it.
      def grid_end_frame
        return nil if @grid_end.nil?
        return @grid_end if note_stream.generation == @grid_generation

        @grid_end = nil
        @grid_idle = nil
      end

      # Records that NoteEnvelope +envelope+ was idle at +frame+, a point of
      # Notes::Node::END_GRID after the note stream's last event (see
      # NoteEnvelope#sample), and returns true if the graph ends there: every
      # envelope that has rendered was idle there (those that haven't
      # rendered that far yet decide when they do: the last one to reach it
      # in a buffer decides), other registered nodes (sampler voices) are
      # idle, and the #quiet_check (a Synth lane's) says quiet.  So graphs
      # with envelopes end on the same sample at any buffer size, where
      # 800-sample buffers from their first sample ended them before
      # (fixes-13; before, they ended at the first buffer start where every
      # envelope was idle, so a filter after them was cut 0..799 samples
      # earlier at other buffer sizes).
      def grid_idle(envelope, frame)
        gen = note_stream.generation
        if gen != @grid_generation || @grid_idle.nil?
          @grid_generation = gen
          @grid_idle = {}
          @grid_end = nil
        end
        return true if @grid_end && @grid_end <= frame

        rec = (@grid_idle[frame] ||= {}.compare_by_identity)
        rec[envelope] = true
        slowest = nil
        done = @envelopes.all? { |e|
          next rec.key?(e) if e.equal?(envelope)
          next e.idle? unless e.respond_to?(:grid_frames)

          f = e.grid_frames
          slowest = f if slowest.nil? || f < slowest
          f == 0 || rec.key?(e)
        }
        if done && quiet?
          @grid_end = frame
          @grid_idle.clear
          return true
        end

        # Points every rendering envelope has passed are decided (not ends)
        @grid_idle.delete_if { |g, _| g < slowest } if slowest && @grid_idle.size > 2
        false
      end

      # True when no note is held, every envelope made through this
      # instance (see #env, #register) is idle, and the #quiet_check (if
      # any) says the output is quiet, so a voice allocator can reuse the
      # voice.  Held notes are known from the note nodes in use (#gate,
      # #number, ...; see #held?), so a voice with only a gate is busy
      # while its note is held.  True with no envelopes, no note nodes, and
      # no quiet check.
      def idle?
        voice_idle? && quiet?
      end

      # True if the #quiet_check says the output is quiet, or if there is no
      # quiet check.
      def quiet?
        @quiet_check.nil? || !!@quiet_check.call
      end

      # Like #idle?, without the #quiet_check: no note held and every
      # envelope idle.
      def voice_idle?
        !held? && envelopes_idle?
      end

      # True if an envelope made through this instance (see #env,
      # #register) can't become idle within the next +frames+ samples
      # without an input event (Envelope#busy_through?), so #voice_idle?
      # can't turn true in that time (Synth#sleep_candidate).
      def busy_through?(frames)
        @envelopes.any? { |e| !ending?(e) && e.respond_to?(:busy_through?) && e.busy_through?(frames) }
      end

      # True if every envelope made through this instance (see #env,
      # #register) is idle.
      def envelopes_idle?
        @envelopes.all?(&:idle?)
      end

      # True if any envelope made through this instance has +retrigger:
      # :add+ (see Envelope#retrigger).
      def add_envelopes?
        @envelopes.any? { |e| add_envelope?(e) }
      end

      # True if an envelope made through this instance with +retrigger:
      # :add+ was sounding (not idle) at stream time +time+, the start of
      # a buffer (NoteEnvelope#sounding_at?, so the answer doesn't depend
      # on whether the envelopes have rendered that buffer yet), so a
      # note-on there adds energy to a sounding voice instead of starting
      # one (see #key_trigger).
      def adding_at?(time)
        @envelopes.any? { |e|
          add_envelope?(e) && (e.respond_to?(:sounding_at?) ? e.sounding_at?(time) : !e.idle?)
        }
      end

      # True if any note node made by this instance (#gate, #number,
      # #velocity, #lift, ...) has read a note-on whose note-off it hasn't
      # read yet.  False when there are no note nodes.
      def held?
        @nodes.any? { |_, ref|
          node = live(ref)
          node.is_a?(NoteNode) && node.held?
        }
      end

      # The measured peak of the output (see #level_check) if there is a
      # level check, else the highest current level of the envelopes made
      # through this instance (see #env), or 0 with none; e.g. for the
      # :quietest steal policy (MIDI::Allocator::Lane#level_check).
      def level
        return @level_check.call.to_f if @level_check
        @envelopes.map { |e| e.respond_to?(:level) ? e.level.to_f.abs : 0.0 }.max || 0.0
      end

      # True once the stream's source has ended and every reader has read
      # every event.
      def ended?
        (live(@note_stream) || @stream).ended?
      end

      def to_s
        "Notes (#{@stream})"
      end

      # The MIDI::Stream this instance reads, for MIDI::Stream.for, so a
      # Notes can be given wherever a MIDI source is taken (e.g.
      # `Synth.new(midi) { |v| ... }`).
      def to_midi_stream
        @stream
      end

      # MIDI transforms (MIDI::Stream::TRANSFORMS: #echo, #arp, #transpose,
      # #channel, ...): each returns a Notes on #stream through the
      # transform, with the same pedal setting, so the pedals hold
      # transformed notes (echoes, arpeggios) like played ones.
      #
      #     bg :keys, midi.echo(3.n16, 3, pitch: 7.st, velocity: 0.7).synth(voices: 16) { |v| ... }
      MIDI::Stream::TRANSFORMS.each do |name|
        define_method(name) do |*args, **kwargs, &block|
          Notes.new(@stream.public_send(name, *args, **kwargs, &block), sustain: sustain?, sample_rate: @sample_rate)
        end
      end

      # Two Notes splitting the keys at +point+ (see MIDI::Stream#split).
      #
      #     lo, hi = midi.split(C4)
      def split(point)
        @stream.split(point).map { |s| Notes.new(s, sustain: sustain?, sample_rate: @sample_rate) }
      end

      # A Notes on this instance's stream merged with +others+ (Notes,
      # Streams, Clips; see MIDI::Stream#merge).
      def merge(*others)
        Notes.new(@stream.merge(*others), sustain: sustain?, sample_rate: @sample_rate)
      end

      # This instance's notes merged with +other+ (see #merge and
      # MIDI::Stream#+).
      #
      #     midi + riff.stream
      def +(other)
        merge(other)
      end

      # An instrument slot (racks R3): a named, swappable hole whose block
      # makes audio from these notes (`midi.slot(:keys) { |n| n.synth { |v|
      # ... } }`).  A swap hands over with patch persist: the old content
      # keeps the notes it started and rings out, new notes go to the new
      # one (see GraphNode::Slot, MIDI::Transform::SlotGate).
      def slot(name, &block)
        GraphNode::SlotMethods.make(self, name, block)
      end

      # A polyphonic MB::Sound::Synth playing this instance's stream (see
      # Synth.new for the options and the block), for console and script
      # code that has a mono Notes (`midi`) and wants voices.
      #
      #     play midi.synth(voices: 6) { |v| v.hz.saw * v.amp_env }
      def synth(**options, &block)
        Synth.new(@stream, same_key: @restrike ? :restrike : :count, **options, &block)
      end

      private

      # The depth for #lfo: +depth+ plus wheel and aftertouch amounts.
      def lfo_depth(depth, wheel, pressure)
        extra = {}
        extra[mod] = wheel_amount(wheel) if wheel && wheel != 0
        extra[aftertouch] = wheel_amount(pressure) if pressure && pressure != 0
        return depth if extra.empty?

        GraphNode::Mixer.new([[depth, 1.0], *extra.map { |n, a| a.respond_to?(:sample) ? [n * a, 1.0] : [n, a] }], sample_rate: @sample_rate).named('lfo depth')
      end

      # A depth amount: a number, an Interval (semitones), or a node.
      def wheel_amount(amount)
        amount.is_a?(Interval) ? Interval.semitones(amount).to_f : amount
      end

      # +rate+ × (1 + +human+ × a random value held for each cycle of a
      # half-rate square), for #lfo's +:human+.
      # A skewed triangle from +phasor+ (0...1 cycles): 0.5 at phase 0,
      # rising with slope 1 / +skew+ to 1 at skew / 2, falling to 0 at
      # 1 - skew / 2, rising again to 0.5 at 1 (see #lfo's +:skew+); -1..1
      # unless +unipolar+.  One exact clip: 0.5 + u / s - (u - s / 2)
      # clipped to 0..(1 - s), times 1 / (s (1 - s)).
      def lfo_skewed(phasor, skew, unipolar)
        k = 1.0 / (skew * (1 - skew))
        fall = (phasor - skew * 0.5).aclip(0, 1 - skew)
        if unipolar
          phasor * (1.0 / skew) - fall * k + 0.5
        else
          phasor * (2.0 / skew) - fall * (2 * k)
        end
      end

      def lfo_human(rate, human, seed)
        steps = MB::Sound::Tone.new(frequency: rate.respond_to?(:sample) ? rate * 0.5 : rate * 0.5, sample_rate: @sample_rate).lfo.asquare
        jitter = steps.sample_hold(seed: seed && seed + 1)
        (jitter * human.to_f + 1.0) * rate
      end

      # True if +envelope+ adds re-strikes' energy (see #adding_at?).
      def add_envelope?(envelope)
        envelope.respond_to?(:retrigger_mode) && envelope.retrigger_mode == :add
      end

      # Returns the node cached under +key+, or makes one with the block and
      # caches it.  The cache holds weak references, so nodes nobody uses
      # don't keep stream events (each node has its own reader).
      def memo(key)
        node = live(@nodes[key])
        return node if node

        node = yield
        @nodes[key] = WeakRef.new(node)
        node
      end

      # Makes and registers a NoteEnvelope from an Envelope preset (see
      # #env).
      def note_envelope(preset, attack, decay, sustain, release, lift: false, gm: true, gate: true, mask: nil, **options)
        lift = case lift
               when true then self.lift
               when false, nil then nil
               else lift
               end

        # (masked envelopes, the layers of Sampler::Instrument, read the
        # shared nodes: a sleeping Synth sub-lane then only reads their
        # branches instead of advancing inputs of its own)
        inputs = !gate ? { trigger: trigger, velocity: velocity, choke: choke } : mask ? { gate: self.gate, trigger: trigger, velocity: velocity, choke: choke } : envelope_inputs
        # (the inputs of its own, which work out how each note meets the last,
        # Strikes; an envelope on shared or given ones strikes at every note)
        strikes = inputs.delete(:strikes)
        strikes = nil if options.key?(:trigger) || options.key?(:gate)
        inputs = inputs.merge(lift: lift).compact
        if mask
          inputs[:gate] = inputs[:gate] * mask if inputs[:gate]
          inputs[:trigger] = inputs[:trigger] * mask
        end
        register(NoteEnvelope.from_preset(
          preset, attack, decay, sustain, release,
          notes: self, gm: gm, strikes: strikes, sample_rate: @sample_rate, **inputs, **options
        ).tap { |e| e.amp! if preset == :amp_env })
      end

      # The gate, trigger, velocity, and choke inputs for a new envelope: one
      # EnvelopeInputs node of its own (one reader instead of four shared
      # nodes and their Tees), which is its +:strikes+ too (see NoteEnvelope).
      def envelope_inputs
        node = memo([:envelope_inputs, @envelopes.length]) { EnvelopeInputs.new(note_stream, notes: self, sample_rate: @sample_rate) }
        { gate: node, trigger: node.trigger, velocity: node.velocity, choke: node.choke, strikes: node }
      end

      # The cache key for a node made with smoothing option +smooth+: +key+
      # for the default (nil or true), else [+key+, :smooth, +smooth+].
      def smooth_key(key, smooth)
        smooth.nil? || smooth == true ? key : [key, :smooth, smooth]
      end

      # Like #memo, but shared by every Notes instance on the same control
      # stream (see .control_stream; not with #own_controls).
      def shared(key)
        cache = @control_nodes || (SHARED[@control_stream] ||= {})
        node = live(cache[key])
        return node if node

        node = yield
        cache[key] = WeakRef.new(node)
        node
      end

      # The object behind +ref+ (a WeakRef), or nil if it's gone.
      def live(ref)
        ref&.weakref_alive? ? ref.__getobj__ : nil
      rescue WeakRef::RefError
        nil
      end
    end
  end
end

require_relative 'notes/smoother'
require_relative 'notes/node'
require_relative 'notes/note_stack'
require_relative 'notes/note_nodes'
require_relative 'notes/strikes'
require_relative 'notes/key_trigger'
require_relative 'notes/channel_nodes'
require_relative 'notes/frequency'
require_relative 'notes/fade_in'
require_relative 'notes/glide'
require_relative 'notes/envelope_inputs'
require_relative 'notes/note_envelope'
require_relative 'notes/arrivals'
require_relative 'notes/note_pitch'
require_relative 'notes/filter_nodes'
require_relative 'notes/poly_pressure'
require_relative 'notes/newest'
require_relative 'notes/plan_support'

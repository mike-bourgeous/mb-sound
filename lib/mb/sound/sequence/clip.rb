module MB
  module Sound
    module Sequence
      # A finite list of Events with a length, optionally looping forever.
      # Clips are immutable; every transformation returns a new Clip.
      #
      # Times and lengths are Rational numbers of whole notes (see Duration).
      # Clips are usually built with MB::Sound#seq or MB::Sound#grid rather
      # than created directly.
      #
      # A clip is a MIDI source (#stream, a MIDI::ClipSource that follows a
      # Transport's timeline).  Playback into a node graph uses the output
      # methods (#trigger, #gate, #velocity, #number, #hz/#tone, #freq,
      # #env, ...), which are nodes of a mono MB::Sound::Notes on the clip's
      # stream (#notes); #synth plays it polyphonically.
      #
      # Example (bin/sound.rb):
      #     riff = seq(C3, Ds3, G3, As3).n8 | seq(G3.n4, rest.n4)
      #     play riff.loop.tone.saw.at(1) * riff.loop.env(0.005, 0.1, 0.5, 0.1)
      class Clip
        include Enumerable
        include Named
        include PlayedBy
        include Clocked
        include Keyed
        prepend Keyed::Operands

        # Velocity for events that don't specify one (roughly MIDI velocity 96).
        DEFAULT_VELOCITY = 0.75

        # Velocity for accented events (e.g. 'X' in a Grid).
        ACCENT_VELOCITY = 1.0

        # The Events in this clip, sorted by start time.
        attr_reader :events

        # The length of the clip in whole notes.  This is the loop length for
        # a looping clip.
        attr_reader :length

        # The random seed used to decide whether events with a +probability+
        # play in each loop cycle.
        attr_reader :seed

        # The clip this clip was made from by a transform like #transpose,
        # #legato, or #loop, or nil.  Session#swap uses
        # this to rebuild derived clips (e.g. a transposed layer) from a
        # replacement clip (see #rederive).
        attr_reader :source

        # Transforms whose results remember their #source (see
        # .track_derivations).
        DERIVATIONS = [
          :loop, :|, :&, :repeat, :*, :fill, :truncate, :roll, :ratchet, :stretch,
          :d, :dotted, :dd, :double_dotted, :t, :triplet,
          :legato, :staccato, :note_length, :transpose, :within, :vel,
          :reverse, :retrograde, :permute, :shuffle, :rotate, :shift,
        ].freeze

        # Wraps the named transform methods of this class so the clips they
        # return remember the clip and transform they came from (see #source
        # and #rederive).
        def self.track_derivations(*names)
          prepend(Module.new {
            names.each do |name|
              define_method(name) do |*args, **kwargs, &block|
                super(*args, **kwargs, &block).tap { |c|
                  c.derive_from(self, name, args, kwargs, block) if c.is_a?(Clip) && !c.equal?(self)
                }
              end
            end
          })
        end

        # A shared looping one-bar clip with no notes (what a ringing-out
        # player's clip sources play; see Session::Tails).
        def self.silent
          @silent ||= new([], length: 1, loop: true)
        end

        # Converts +obj+ to a Clip: Clips are returned as-is, Notes, Numerics,
        # and nil (a rest) become one-step Seqs.
        def self.from(obj)
          obj.is_a?(Clip) ? obj : Seq.new([obj])
        end

        # Where a looping clip's cycles are counted from (see #loop).
        ALIGNMENTS = [:timeline, :launch].freeze

        # How a looping clip lines up with the timeline: :timeline (cycles
        # counted from the start of the timeline) or :launch (cycles counted
        # from where it was launched).  See #loop.
        attr_reader :align

        # Per-cycle changes of a looping clip (see #variations): a +name+
        # for display and a +block+ called with (events, cycle, clip) that
        # returns the events for that cycle.  Starts are relative to the
        # cycle and may lie up to one clip length outside it: a negative
        # start plays at the end of the previous cycle (e.g. a downbeat
        # humanized early), a start past the length in the next one.
        #
        # +early+ (whole notes, 0 by default) is how far before their
        # cycle's notes the block may move them (#humanize's amount), which a
        # steered generator's decision point counts (see #steer_lead).
        Variation = Data.define(:name, :block, :early) do
          def initialize(name:, block:, early: 0r)
            super
          end
        end

        # Creates a clip from a list of Events.  The +:length+ defaults to the
        # end of the last event.  +:align+ only matters for looping clips
        # (see #loop).  +:variations+ are Variations applied per loop cycle
        # (see #variations).  +:performed+ marks velocities as played on a
        # MIDI controller (see #performed?).
        #
        # +:values+ lists the values (notes) the clip may play when its
        # variations play notes its base events don't (a generator clip,
        # see .generate); drum kits choose their voices from #values.
        def initialize(events, length: nil, loop: false, seed: 0, align: :timeline, variations: [], performed: false, values: nil, controls: nil)
          @instrument = nil # (see PlayedBy)
          @clock = nil # (see Clocked)
          @key = nil # (see Keyed: the key it is written in)
          @carried_meta = nil # (Meta::Carrier, through Named)
          @provenance = nil # (Provenance::Readers, through Named: an importer's)
          # (set later, all nil until used, so every clip keeps one object
          # shape: #named, #derive_from, a recipe's record (Recipe), a loaded
          # document (GraphIO::Loader); otherwise a `:performance` warning,
          # "Clip reached 8 shape variations")
          @name = nil
          @repeated_loop = nil
          @source = nil
          @derivation = nil
          @other_stroke = nil # (see #bake_alternating)
          @graph_recipe = nil
          @graph_io_document = nil
          # (stable: notes starting together keep their order, the same on
          # every platform; Ruby's sort leaves ties in an order that differs
          # between Linux and macOS)
          @events = events.sort_by.with_index { |e, i| [e.start, i] }.freeze
          @values = values&.uniq&.freeze
          @performed = !!performed
          max_end = @events.map(&:end_time).max || 0
          @length = (length || max_end).to_r
          @controls = Clip.check_controls(controls, @length)
          @loop = !!loop
          @seed = Integer(seed)
          @align = align
          @variations = variations.freeze
          @cycle_cache = {}
          @edge_tables = {}
          @cycle_hint = nil

          raise ArgumentError, 'A looping clip must have a positive length' if @loop && @length <= 0
          raise ArgumentError, "Clip alignment must be one of #{ALIGNMENTS.map(&:inspect).join(', ')} (got #{align.inspect})" unless ALIGNMENTS.include?(align)

          # How many loop cycles an event can span, for finding note-off events
          # that belong to earlier cycles (one more with variations, which
          # may move events within their cycle).
          @lookback = @length > 0 ? (max_end / @length).ceil + (@variations.empty? ? 0 : 1) : 0
          # Generators say how far their events reach (Generative::Generator#reach)
          @variations.each { |v| @lookback = MB::M.max(@lookback, v.block.reach_cycles + 1) if v.block.is_a?(Generative::Producer) }
          # And how many later cycles can start early (variations may move
          # events up to a cycle before their own, see Variation).
          # (also notes written before the clip's start: a grid's nudged
          # downbeat, `'<x...'`, plays at the end of the previous cycle)
          @lookahead = @variations.empty? && (@events.empty? || @events.first.start >= 0) ? 0 : 1
          # Steered generators (Generative::Steer) decide each unit (a cycle,
          # or a piece of it: +decide:+) at a decision point +lead+ before
          # it, plus how early variations may move notes (#humanize): their
          # units aren't read earlier (#edges), and caches are per Session
          # epoch
          steered = @variations.select { |v| v.block.is_a?(Generative::Producer) && v.block.steered? }
          @steer_lead = steered.map { |v| v.block.lead }.max
          @steer_lead += @variations.sum(0r) { |v| v.early.to_r } if @steer_lead
          unit = steered.map { |v| v.block.unit }.min
          # Units per cycle (1 unless a steered generator decides per beat
          # or other piece), and where each starts in the cycle
          @units = unit && @length > 0 && unit < @length ? (@length / unit).ceil : 1
          @unit_starts = @units > 1 ? Array.new(@units) { |k| k * unit }.freeze : nil
          # The Steers deciding this clip's units (one per steered
          # generator), whose decisions a pregenerated result is checked
          # against (#pregenerate), or nil
          steers = steered.filter_map { |v|
            b = v.block
            b = b.generator while b.is_a?(Generative::Mapped)
            b.steer if b.is_a?(Generative::Generator)
          }.uniq
          @steers = steers.empty? ? nil : steers.freeze
          @pregen = nil # (see #pregenerate)
        end

        # True if a generator of this clip reads moving options at decision
        # points (Generative::Steer): its cycles are decided when playback
        # reaches each cycle's decision point.
        def steered?
          !@steer_lead.nil?
        end

        # The graph nodes (knobs, tempo LFOs) the steered generators of this
        # clip read (Generative::Steer#nodes), for documents and Sessions.
        def param_nodes
          return [] unless @steer_lead
          @variations.flat_map { |v|
            b = v.block
            b = b.generator while b.is_a?(Generative::Mapped)
            b.is_a?(Generative::Generator) && b.steer ? b.steer.nodes : []
          }.uniq
        end

        # The decision lead of a steered clip in whole notes (the longest of
        # its generators', plus how early its variations may move notes),
        # or nil.
        def steer_lead
          @steer_lead
        end

        # The steered units per loop cycle (1 unless a steered generator
        # decides per beat or other piece of the cycle; Generative::Steer).
        def steer_units
          @units
        end

        # Changes applied anew in every loop cycle (Variations), e.g. from
        # `permute(vary: true)` or `humanize(..., vary: true)`, so a loop
        # plays a different version each cycle, repeatably from the clip's
        # seed and the cycle number.  Transforms that map events (#transpose,
        # #legato, ...) keep them, applied after their own change; clips made
        # from several clips (#|, #&) play cycle 0's version.
        attr_reader :variations

        # The events of loop +cycle+ (0 for the first): #events with every
        # Variation applied (just #events without variations).
        def events_for(cycle)
          return @events if @variations.empty?
          # (a steered cycle decided per unit: each unit's events, in order)
          return Array.new(@units) { |k| unit_events(cycle, k).events }.flatten(1).freeze if @units > 1

          key = @steer_lead ? Generative::Steer.key(cycle) : cycle
          cached = @cycle_cache[key]
          return cached if cached

          @cycle_cache.shift if @cycle_cache.length >= 8
          if @pregen && (made = pregenerated(@pregen.cycles, key, cycle, 0r))
            return @cycle_cache[key] = made
          end
          list = @variations.reduce(@events) { |evs, v| v.block.call(evs, cycle, self) }
          @cycle_cache[key] = list.sort_by.with_index { |e, i| [e.start, i] }.freeze
        end

        # The events of unit +k+ of loop +cycle+ for a clip whose steered
        # generator decides per unit (#steer_units > 1): the cycle's events
        # (as #events_for makes them) computed with the unit's decided
        # values, those starting in the unit (the first unit takes early
        # notes, the last late ones), with +base+, the index of the first in
        # that whole list (for #plays?).  Cached per Session epoch.
        def unit_events(cycle, k)
          key = Generative::Steer.key(cycle * @units + k)
          cached = @cycle_cache[key]
          return cached if cached

          @cycle_cache.shift if @cycle_cache.length >= 8 * @units
          offset = @unit_starts[k]
          if @pregen && (made = pregenerated(@pregen.cycles, key, cycle, offset))
            return @cycle_cache[key] = made
          end
          list = @variations.reduce(@events) { |evs, v|
            v.block.is_a?(Generative::Producer) ? v.block.call(evs, cycle, self, offset) : v.block.call(evs, cycle, self)
          }.sort_by.with_index { |e, i| [e.start, i] }
          lo = k == 0 ? 0 : (list.bsearch_index { |e| e.start >= offset } || list.length)
          hi = k == @units - 1 ? list.length : (list.bsearch_index { |e| e.start >= @unit_starts[k + 1] } || list.length)
          @cycle_cache[key] = UnitEvents.new(events: list[lo...hi].freeze, base: lo)
        end

        private :unit_events

        # A unit's events and the index of the first in its cycle's list
        # (see #unit_events).
        UnitEvents = Data.define(:events, :base)

        # The values (note numbers) this clip may play: the +:values+ it was
        # made with (a generator clip's, see .generate), else the values of
        # its events.  Drum kits build the voices these play.
        def values
          @values || @events.map(&:value).uniq
        end

        # True if #values lists every value the clip can play: no
        # variations, or only generators (Generative::Producer) with the
        # values they make given (a variation such as a transpose knob, or
        # a generator without +values:+, can play others).
        # Sampler::Reach builds a drum kit's tables for these keys only.
        def values_known?
          return true if @variations.empty?
          !@values.nil? && @variations.all? { |v| v.block.is_a?(Generative::Producer) }
        end

        # Yields each Event.
        def each(&block)
          @events.each(&block)
        end

        # Returns true if this clip repeats forever.
        def looping?
          @loop
        end

        # True if this clip's velocities were played on a MIDI controller
        # (recorded with Arrangement#record or #capture, see MIDI::Capture),
        # rather than written as steps: drum kits play them with the same
        # velocity curve as live MIDI (see Drums.velocity_curve), so a
        # recorded loop plays back at the level it was played.  Transforms
        # of a performed clip are performed too.
        def performed?
          @performed
        end

        # Returns true if this clip loops from where it was launched rather
        # than in phase with the timeline (see #loop).
        def launch_aligned?
          @loop && @align == :launch
        end

        # True for a clip that plays once with its times on the timeline, not
        # from where its graph launched (TweenKeys::PlacedClip).
        def placed? = false

        # Returns a copy of this clip that repeats forever.  Pass a +:seed+ to
        # change which probabilistic events play in each cycle.
        #
        # +:align+ says where the loop's cycles are counted from when it
        # plays in a node graph (MIDI::ClipSource):
        #
        # :timeline (default) - in phase with the transport's timeline, so
        #   loops launched at different times stay in sync, and a 3-beat
        #   loop launched on bar 2 starts a beat into its cycle.
        # :launch - from the moment the graph launches (or the swap that
        #   brings the clip in), so the loop always starts at its beginning.
        #   The anchor stays put when the timeline jumps: a seek or rewind
        #   keeps the loop in the same phase relative to its launch point
        #   (before the launch point it plays the cycles that would lead up
        #   to it), and only a new launch (#bg, #resume) or swap moves it.
        #   Same as rotating a :timeline loop by its launch position (see
        #   #rotate).
        #
        #     bg :ball, bounce_hits(3.beats).loop(align: :launch).synth { |v| ... }
        #
        # With a count, `clip.loop(4)` plays it that many times, then ends:
        # #repeat (take-friction-2; the maintainer, 2026-12-14: "Mean
        # repeat(n)"), with no note about the loop ending, since the count
        # says so.
        #
        # An odd number of chords strummed `:alternate` makes a loop twice as
        # long, which plays them down, then up.
        def loop(count = nil, seed: @seed, align: @align)
          return repeated(count) unless count.nil?
          if @other_stroke
            both = strokes_in_turn(2)
            return Clip.new(both.events, length: both.length, loop: true, seed: seed, align: align, performed: @performed)
          end
          Clip.new(@events, length: @length, loop: true, seed: seed, align: align, variations: @variations, performed: @performed, values: @values, controls: @controls)
        end

        # The number of times #repeat played a looping clip in this one (a
        # finite clip that #bg and #swap say will stop), or nil.
        attr_reader :repeated_loop

        # Marks this clip as +count+ repeats of a loop (see #repeated_loop).
        # Returns self.
        def mark_repeated_loop(count)
          @repeated_loop = count
          self
        end
        protected :mark_repeated_loop

        # The note #bg and #swap print when given a clip #repeat made from a
        # loop (it stops after its repeats), or nil.  Not at #repeat itself:
        # inside seq(...) the repeats are parts of a longer clip, usually
        # looped (`seq(a.repeat(4), b.repeat(2)).loop`), where it was noise
        # (take-friction-2).
        def self.finite_note(clip)
          n = clip.is_a?(Clip) && clip.repeated_loop or return nil
          "#{clip} plays #{n} time#{'s' unless n == 1} and stops: repeat made a finite clip of a loop; call .loop on it to keep looping"
        end

        # Returns a non-looping clip that plays this clip followed by +other+
        # (a Clip, Note, Numeric, or nil for a quarter rest).
        def |(other)
          other = Clip.from(other)
          shifted = other.first_cycle_events.map { |e| e.with(start: e.start + @length) }
          lanes = Clip.merge_lanes(@controls, Clip.shift_lanes(other.controls, @length))
          Clip.new(first_cycle_events + shifted, length: @length + other.length, seed: @seed, performed: @performed && other.performed?, controls: lanes)
        end

        # Returns a non-looping clip that plays this clip and +other+ at the
        # same time.  The length is the longer of the two.
        def &(other)
          other = Clip.from(other)
          Clip.new(first_cycle_events + other.first_cycle_events, length: MB::M.max(@length, other.length), seed: @seed, performed: @performed && other.performed?,
                   controls: Clip.merge_lanes(@controls, other.controls))
        end

        # The events of cycle 0 (see #events_for) with early starts (see
        # Variation) at 0, as cycle 0 plays them.  Used where a clip's
        # first cycle becomes a non-looping clip (#|, #&).  A clip without
        # variations keeps notes written before its start (a grid's nudged
        # downbeat, `'<x...'`, drum-grid-1): after another clip (#|) they
        # play at its end, in a stack (#&) they play at 0 once and at the
        # end of the previous cycle when the stack loops.
        def first_cycle_events
          list = events_for(0)
          return list unless list.any? { |e| e.start < 0 }
          return list if @variations.empty?
          list.map { |e| e.start < 0 ? e.with(start: 0r) : e }
        end
        protected :first_cycle_events

        # Returns a non-looping clip that plays this clip +count+ times in a
        # row.  A repeated looping clip is marked (#repeated_loop), so #bg
        # and #swap say it will stop (Clip.finite_note); call #loop on the
        # result to keep it looping.
        def repeat(count)
          out = repeated(count)
          @loop ? out.mark_repeated_loop(count) : out
        end
        alias * repeat

        # Returns a clip that repeats this clip until it fills +span+ (an
        # Integer note division or Rational whole notes), cutting the last
        # repetition short if needed.
        #
        # Example:
        #     C4.n32.fill(4)   # eight 32nd notes filling a quarter note
        #
        # With no argument or a Symbol, marks every event to play only
        # during fills instead (only fill +name+ if given; Elektron's FILL
        # condition): a playing song form (see Form) sets fills at the ends
        # of sections and every few bars, e.g. `roll.fill` or
        # `crash.fill(:big)`.  See also #nofill and Seq::Step#fill.
        def fill(span = nil)
          return map_clip { |e| e.with(fill_mark: Clip.check_fill(:fill, span)) } if span.nil? || span.is_a?(Symbol)

          span = Duration.whole_notes(span)
          raise ArgumentError, 'Cannot fill with an empty clip' if @length <= 0

          repeat((span / @length).ceil).truncate(span)
        end

        # Returns a clip with events after +span+ removed and events that
        # cross +span+ shortened to end there.
        def truncate(span)
          span = Duration.whole_notes(span)
          lanes = @controls.filter_map { |l| l.map_points { |p, v| [p, v] if p < span } }
          map_cycles(length: span, controls: lanes) { |events, _cycle|
            events.select { |e| e.start < span }.map { |e|
              e.end_time > span ? e.with(length: span - e.start) : e
            }
          }
        end

        # Splits every event into repeated hits of length +sub+ (an Integer
        # note division or Rational whole notes), keeping the original event
        # lengths.  The last hit of each event is shortened if needed.  Like
        # #ratchet, this applies to every note in the clip, and ordering
        # with #legato matters in the same way.
        #
        # +:velocity+ may be a Range to ramp velocity from the first hit to
        # the last (e.g. 0.3..1.0 for a crescendo).
        #
        # Examples:
        #     C4.n4.roll(32)   # eight 32nd notes filling a quarter note
        #     bass.roll(16)    # re-strike every note of bass on each 16th
        def roll(sub, velocity: nil)
          sub = Duration.whole_notes(sub)
          subdivide(velocity) { |e|
            starts = []
            t = 0r
            while t < e.length
              starts << [t, MB::M.min(sub, e.length - t)]
              t += sub
            end
            starts
          }
        end

        # Splits every event into +count+ equal hits, so each note is struck
        # +count+ times within its original length while the rhythm of the
        # clip stays the same.  See #roll for +:velocity+, and for splitting
        # by hit length instead of count.
        #
        # This applies to every note in the clip, so it can double up a whole
        # sequence.  Set step lengths first: on a Seq, ratchet resolves unset
        # lengths to quarter notes and returns a plain Clip.
        #
        # Ordering with #legato matters: legato before ratchet squeezes all
        # the hits into the shortened note, while legato after ratchet
        # shortens each hit, leaving a gap after every hit.
        #
        # Examples:
        # With +:rate+ (a Duration, a Length, or whole notes), the hits are
        # +rate+ apart instead, at most +count+ of them, the last one
        # lasting to the note's end, like MIDI::Stream#ratchet (which
        # needs a rate, since a live note's length isn't known when it
        # starts).
        #
        #     C4.n4.ratchet(3)           # a quarter note triplet
        #     bass.stretch(4).ratchet(4) # half notes, each struck four times
        #     bass.ratchet(2).legato(0.5)  # every note doubled, each hit staccato
        #     pad.ratchet(4, rate: 1.n32)  # four 32nd stabs, then the rest of the note
        def ratchet(count, rate: nil, velocity: nil)
          Clip.check_ratchet_count(count)
          if rate
            rate = Duration.whole_notes(rate)
            raise ArgumentError, "Ratchet rate must be a positive length (got #{rate.inspect})" unless rate > 0
            return subdivide(velocity, count) { |e|
              n = MB::M.clamp((e.length / rate).ceil, 1, count)
              Array.new(n) { |i| [rate * i, i == n - 1 ? e.length - rate * i : rate] }
            }
          end

          subdivide(velocity) { |e|
            hit = e.length / count
            Array.new(count) { |i| [hit * i, hit] }
          }
        end

        # Validates a #ratchet count (a positive Integer), returning it.
        def self.check_ratchet_count(count)
          raise ArgumentError, "Ratchet count must be a positive Integer (got #{count.inspect})" unless count.is_a?(Integer) && count > 0
          count
        end

        # The velocity of hit +index+ of +count+ (#ratchet, #roll,
        # MIDI::Stream#ratchet): +base+ (the note's) when +velocity+ is nil,
        # a number, or a Range ramped from the first hit to the last.
        def self.ratchet_velocity(base, velocity, index, count)
          if velocity.is_a?(Range)
            frac = count > 1 ? index.to_f / (count - 1) : 1.0
            velocity.begin + (velocity.end - velocity.begin) * frac
          elsif velocity
            velocity.to_f
          else
            base
          end
        end

        # Returns a clip with all times and lengths multiplied by +factor+.
        def stretch(factor)
          factor = factor.to_r
          raise ArgumentError, 'Stretch factor must be positive' unless factor > 0
          lanes = @controls.map { |l| l.map_points { |p, v| [p * factor, v] } }
          map_clip(length: @length * factor, controls: lanes) { |e| e.with(start: e.start * factor, length: e.length * factor) }
        end

        # Half time: every time and length (and the loop) +factor+ times as
        # long (2 by default), so a groove plays at half the speed over the
        # same tempo, the drum-and-bass halftime feel; exact Rationals
        # (#stretch).  Also called #half_time.
        #
        #     beat.halftime              # a one-bar beat over two bars
        #     riff.halftime(3/2r)        # two thirds as fast
        def halftime(factor = 2)
          factor = factor.to_r
          raise ArgumentError, "Half time factor must be positive (got #{factor})" unless factor > 0
          stretch(factor)
        end
        alias half_time halftime

        # Double time: every time and length (and the loop) 1/+factor+ as
        # long (half by default), the groove twice as fast over the same
        # tempo (#stretch).  Also called #double_time.
        #
        #     hats.doubletime            # sixteenths become thirty-seconds
        def doubletime(factor = 2)
          factor = factor.to_r
          raise ArgumentError, "Double time factor must be positive (got #{factor})" unless factor > 0
          stretch(1 / factor)
        end
        alias double_time doubletime

        # Dotted rhythm: stretches the clip by 3/2.
        def d
          stretch(Duration::DOTTED)
        end
        alias dotted d

        # Double-dotted rhythm: stretches the clip by 7/4.
        def dd
          stretch(Duration::DOUBLE_DOTTED)
        end
        alias double_dotted dd

        # Triplet rhythm: stretches the clip by 2/3.
        def t
          stretch(Duration::TRIPLET)
        end
        alias triplet t

        # Returns a clip where every note sounds for +fraction+ of its length,
        # leaving the rest of each step silent (or overlapping the next note
        # if +fraction+ is more than 1): the gate time of a sequencer, from
        # staccato (0.5, #staccato) to notes that touch (1).  Note start times
        # don't change.  Slid notes (Seq::Step#slide, `~C4`) keep their overlap.
        #
        # Example:
        # Given a length (a Duration like 1.n16, or a Length) instead of a
        # fraction, every note lasts that long (see #note_length), as with
        # MIDI::Stream#legato, whose fractions only lengthen (a stream
        # can't end a note before its note-off arrives).
        #
        #     seq(C4, E4, G4).n8.legato(0.85)   # a little breathing room
        #     riff.legato(1.n32)                # every note a 32nd
        def legato(fraction)
          return note_length(fraction) if fraction.is_a?(Duration) || fraction.is_a?(MB::Sound::Length)
          fraction = Clip.check_legato(fraction)
          map_clip { |e| e.slid ? e : e.with(length: e.length * fraction) }
        end

        # Returns a clip where every note lasts +length+ (a Duration like
        # 1.n16, a Length like 50.ms read at the current tempo, an Integer
        # note division, or Rational whole notes), whatever its step, like
        # MIDI::Stream#note_length (whose alias #len is a Seq's step length
        # setter here, Seq#len).  Start times don't change; slid notes keep
        # their overlap.
        #
        #     seq(C4, E4, G4).n4.note_length(1.n16)   # short plucks on quarter notes
        def note_length(length)
          length = Duration.whole_notes(length)
          map_clip { |e| e.slid ? e : e.with(length: length) }
        end

        # Short notes: legato(0.5).
        def staccato
          legato(1/2r)
        end

        # Validates a #legato fraction and returns it as a Rational.
        def self.check_legato(fraction)
          raise ArgumentError, "Legato must be a positive number (got #{fraction.inspect})" unless fraction.is_a?(Numeric) && fraction.finite? && fraction > 0
          Duration.rational(fraction)
        end

        # Returns +order+ if it is a permutation of 0...+count+ (raising an
        # error if not), or a random permutation from +seed+ if +order+ is
        # nil.  Used by #permute.
        def self.check_permutation(order, count, seed)
          return (0...count).to_a.shuffle(random: Random.new(seed)) if order.nil?

          unless order.is_a?(Array) && order.sort == (0...count).to_a
            raise ArgumentError, "Order must be an Array of the indices 0 to #{count - 1}, each once (got #{order.inspect})"
          end
          order
        end

        # Returns a clip with every note moved by +step+: scale degrees of
        # +:scale+ (a Scale, a name like :minor, or an Array of offsets, with
        # +:root+), an Interval (`7.st`, `-1.oct`: semitones in any scale),
        # or an Array of them added together, like MIDI::Stream#transpose
        # (maintainer decision 2, 2026-10-16).  The default scale is
        # chromatic, so plain numbers are semitones.  Notes between scale
        # notes keep their distance from the scale note below.
        #
        # Pitch-marked hits (sampler chops, see Seq::Step#pitch) keep their
        # key and move their pitch mark, by semitones only.
        #
        #     riff.transpose(12)
        #     riff.transpose(2, scale: :minor, root: :a)   # up a diatonic third
        #     riff.transpose(-1.oct)
        def transpose(step, scale: nil, root: nil)
          steps = MIDI::Transform::Steps.new(step, scale: scale, root: root)
          semitones = steps.scale.chromatic? ? Clip.chromatic_semitones(step, steps) : nil

          map_clip { |e|
            if e.pitch
              # A pitch-marked note (a sampler chop hit) keeps its key
              raise ArgumentError, "Pitch-marked hits (sampler chops) move by semitones; #{self} can't move by degrees of #{steps.scale}" unless semitones
              e.with(pitch: e.pitch + Interval.semitones(semitones).to_f)
            elsif semitones
              e.with(value: Sequence.transpose_value(e.value, semitones))
            else
              e.with(value: steps.apply_value(e.value))
            end
          }
        end

        # Returns a clip with every note moved into +range+ by whole
        # octaves, keeping its pitch class, so its degree in the key
        # (MB::Sound::OctaveFold, the rules MIDI::Stream#within and
        # GraphNode#within share): +range+ is notes (`E1..E2`, plain numbers
        # are MIDI note numbers) or frequencies (`40.hz..80.hz`, through the
        # session Tuning); notes in the range stay, notes below move up by
        # the fewest octaves, notes above down (`E1...E2` leaves out E2).
        # Notes stay Notes, fixed frequencies Pitches.  On a generator
        # clip every generated cycle moves (it keeps generating).
        #
        #     bass = lead.within(E1..E2)            # the lead's degrees, bass register
        #     motifs(8).within(C4..C5)
        def within(range, *extra)
          MB::Sound::OctaveFold.check_arguments(range, extra)
          fold = MB::Sound::OctaveFold[range]
          map_clip { |e|
            raise ArgumentError, "Pitch-marked hits (sampler chops) keep their keys; #{self} can't move into #{fold}" if e.pitch
            e.with(value: fold.value(e.value))
          }
        end

        # The semitones of a chromatic transpose +step+ (the step itself
        # for a number or Interval, so results don't change; the sum for an
        # Array), given its +steps+ (MIDI::Transform::Steps).
        def self.chromatic_semitones(step, steps)
          step.is_a?(Array) ? steps.degrees + steps.semitones : step
        end

        # Returns a clip that plays this clip backward: each event ends where
        # it used to start, measured from the end of the clip, so the rhythm
        # is mirrored too (a rest at the end moves to the start).  Also
        # available as #retrograde.
        #
        #     seq(C4, E4, G4.n4).n8.reverse   # G4 (quarter), E4, C4
        def reverse
          map_clip(controls: @controls.filter_map { |l| Clip.reverse_lane(l, @length) }) { |e| e.with(start: MB::M.max(@length - e.end_time, 0r)) }
        end
        alias retrograde reverse

        # Returns a clip with the same rhythm but its notes (values,
        # velocities, and probabilities) moved to other events.  Also
        # available as #shuffle.
        #
        # Pass an Array with the index of the note to play at each event
        # (in start order), e.g. [2, 0, 1], or nothing to shuffle randomly.
        # Random orders are repeatable: they come from +:seed+, which
        # defaults to the clip's seed, so pass different seeds to try other
        # orders.
        #
        #     seq(C4, E4, G4, B4).n8.permute([3, 2, 0, 1])   # B4, G4, C4, E4
        #     seq(C4, E4, G4, B4).n8.permute(seed: 3)
        #
        # With +vary: true+, a looping clip plays a new random order in
        # every cycle, repeatable from +:seed+ and the cycle number (see
        # #variations): `riff.loop.permute(vary: true)`.
        def permute(order = nil, seed: @seed, vary: false)
          if vary
            raise ArgumentError, 'permute(vary: true) picks its own orders; leave out the order' if order
            seed = Integer(seed)
            return with_events(@events, variations: @variations + [Variation.new(name: "permute(seed: #{seed})", block: ->(events, cycle, _clip) {
              Clip.permuted(events, Clip.check_permutation(nil, events.length, Clip.cycle_seed(seed, cycle)))
            })])
          end

          if generated?
            # A generator's cycles hold different notes: the same seed's
            # order for each cycle's count (decision 5, 2026-10-16)
            raise ArgumentError, "A generator clip's cycles vary in length; permute it with seed: instead of an order" if order
            seed = Integer(seed)
            return map_cycles { |events, _cycle| Clip.permuted(events, Clip.check_permutation(nil, events.length, seed)) }
          end

          order = Clip.check_permutation(order, @events.length, seed)
          with_events(Clip.permuted(@events, order))
        end

        # Returns +events+ with their notes (values, velocities,
        # probabilities, conditions) moved by +order+ (see #permute).
        def self.permuted(events, order)
          events.each_with_index.map { |slot, idx|
            note = events[order[idx]]
            slot.with(value: note.value, velocity: note.velocity, probability: note.probability, condition: note.condition)
          }
        end

        # A seed for loop +cycle+ of something seeded with +seed+ (used by
        # per-cycle Variations).
        def self.cycle_seed(seed, cycle)
          ((seed * 1_000_003 + cycle) * 999_983) & ((1 << 62) - 1)
        end
        alias shuffle permute

        # Returns a clip with its events moved +amount+ later (a Duration, or
        # a Numeric number of whole notes, which may be negative to move
        # earlier), wrapping around the clip's length, which stays the same:
        # events pushed past the end start again from the beginning, so a
        # looping clip plays the same cycle starting at a different point
        # (like a rotate instruction; #shift drops what leaves instead).
        # Grid Kits rotate every row (Kit#rotate).  Live streams can't wrap
        # (MIDI::Stream#rotate raises; Stream#shift delays).
        #
        #     seq(C4, E4, G4, B4).n4.rotate(1.beat)        # B4, C4, E4, G4
        #     seq(C4, E4, G4, B4).n4.rotate(-1.beat)       # E4, G4, B4, C4
        #     ball.loop.rotate(2.bars)                     # a loop that starts on bar 3 (from 1)
        def rotate(amount)
          raise ArgumentError, 'Cannot rotate a clip without a length' if @length <= 0

          shift = Clip.offset_of(amount) % @length
          return with_events(@events) if shift == 0

          map_clip(controls: @controls.map { |l| Clip.rotate_lane(l, shift, @length) }) { |e| e.with(start: (e.start + shift) % @length) }
        end

        # Returns a clip with its events moved +amount+ later (a Duration, or
        # a Numeric number of whole notes; negative moves them earlier)
        # without wrapping, like a shift instruction: events whose start
        # moves past the end of the clip or before its start drop out, and
        # the space they leave is empty.  The clip's length stays the same
        # (notes keep their lengths, so one starting just before the end
        # may ring past it, as in any clip).  Controller lanes move the
        # same way (a lane moved earlier holds the value it had at the new
        # start).  See #rotate to wrap; grid Kits shift every row
        # (Kit#shift); MIDI::Stream#shift only delays.
        #
        #     seq(C4, E4, G4, B4).n4.shift(1.beat)         # rest, C4, E4, G4
        #     seq(C4, E4, G4, B4).n4.shift(-1.beat)        # E4, G4, B4, rest
        def shift(amount)
          raise ArgumentError, 'Cannot shift a clip without a length' if @length <= 0

          offset = Clip.offset_of(amount)
          return with_events(@events) if offset == 0

          length = @length
          map_cycles(controls: @controls.filter_map { |l| Clip.shift_lane(l, offset, length) }) { |events, _cycle|
            events.filter_map { |e|
              start = e.start + offset
              e.with(start: start) if start >= 0 && start < length
            }
          }
        end

        # A #rotate or #shift amount in whole notes: a Duration (negative
        # ones move earlier: `-1.n8`), another Length (seconds or samples,
        # at the current tempo, as Duration.whole_notes reads them), or a
        # Numeric number of whole notes (Floats rationalized).
        def self.offset_of(amount)
          case amount
          when Duration then amount.whole_notes
          when MB::Sound::Length
            raise ArgumentError, "A shift or rotate amount is a fixed length (got #{amount})" unless amount.fixed?

            amount.to_whole_notes(transport: Sequence.current_transport)
          when Numeric
            raise ArgumentError, "A shift or rotate amount is a real number of whole notes or a length like -1.n8 (got #{amount.inspect})" unless amount.real?

            Duration.rational(amount)
          else
            raise ArgumentError, "A shift or rotate amount is a length like 1.n8 or -1.beat, or whole notes (got #{amount.inspect})"
          end
        end

        # Returns a clip with every event's velocity set to +velocity+
        # (clamped to 0..1, like MIDI::Stream#vel; Feel.fixed_velocity).
        def vel(velocity)
          v = Feel.fixed_velocity(velocity)
          map_clip { |e| e.with(velocity: v) }
        end

        # Returns note-on and note-off edges between +from+ (inclusive) and +to+
        # (exclusive) whole notes from the start of playback, as an Array of
        # [time, :on/:off, event, cycle] sorted by time.  Note-offs sort before
        # note-ons at the same time so repeated notes retrigger.  A note of no
        # length starts and ends between the two, so it neither sounds on nor
        # ends a real note of its key.
        #
        # Events of a loop's variations may start before their cycle (see
        # Variation, e.g. a downbeat humanized early): they play at the end
        # of the previous cycle, so each plays exactly once in continuous
        # playback.  Cycle 0 has no previous cycle, so its early notes play
        # at 0.  When +:early+ is true (the first read after a launch, seek,
        # or swap, from MIDI::ClipSource), notes of cycles starting at or
        # after +from+ whose early start is before +from+ play at +from+
        # instead of being lost (a downbeat humanized early still sounds
        # when a loop is launched on it).
        #
        # Used by MIDI::ClipSource.
        #
        # +:fills+, if given, is called with a clip position (whole notes)
        # and returns the names of the fills playing there (see FillMap);
        # events with fill marks (see #fill) are kept or dropped by it.
        # Without it, no fills play.
        def edges(from, to, early: false, fills: nil)
          return NO_EDGES if @length <= 0 && @events.empty?

          if @loop
            here = cycle_of(from)
            first = MB::M.max(here - @lookback, 0)
            last = cycle_of(to) + @lookahead
          else
            here = first = last = 0
          end

          # Allocation-free unless an edge lands in [from, to): each cycle's
          # on and off times come from a cached table (EdgeTable), and
          # cycles whose notes all end before +from+ or start at or after
          # +to+ are skipped (an on time only ever moves later below).
          out = nil
          cycle = first
          while cycle <= last
            if @units > 1 && cycle >= here
              # Steered per unit (a beat, ...): each unit is decided once
              # the read reaches its decision point, cycle start + unit
              # start - lead (compared as unit starts against the read's
              # ends relative to cycle start - lead: no arithmetic per
              # unit).  (Cycles before +from+'s were decided before it,
              # and aren't being decided now: the plain path below.)
              base = cycle * @length - @steer_lead
              rel_to = to - base
              rel_from = from - base
              k = 0
              while k < @units
                st = @unit_starts[k]
                break unless st < rel_to

                table = edge_table(cycle, k)
                out = table_edges(out, table, cycle, from, to, early, fills, st >= rel_from) if table.hi >= from && table.lo < to
                k += 1
              end
              cycle += 1
              next
            end
            if @units > 1
              # (a cycle before +from+'s: every unit decided before it)
              k = 0
              while k < @units
                table = edge_table(cycle, k)
                out = table_edges(out, table, cycle, from, to, early, fills, false) if table.hi >= from && table.lo < to
                k += 1
              end
              cycle += 1
              next
            end
            # A steered cycle is decided only once the read reaches its
            # decision point (nothing of it starts before that; cycles
            # before +from+'s were decided before it)
            deciding = false
            if @steer_lead && cycle >= here
              d = cycle * @length - @steer_lead
              if to <= d
                cycle += 1
                next
              end
              deciding = from <= d
            end
            table = edge_table(cycle)
            out = table_edges(out, table, cycle, from, to, early, fills, deciding) if table.hi >= from && table.lo < to
            cycle += 1
          end

          return NO_EDGES unless out
          return out if out.length == 1
          out = out.sort_by.with_index { |(time, type, _e, _c, whole), i| [time, whole ? 1 : (type == :off ? 0 : 2), i] }
          out.each { |x| x.pop if x.length > 4 }
        end

        # What #edges returns when nothing lands in a span (frozen).
        NO_EDGES = [].freeze

        # Adds the edges of +table+ (loop +cycle+, or a unit of it) in
        # [+from+, +to+) to +out+ (created when the first lands), returning
        # it (see #edges).  +deciding+ is true on the read holding a steered
        # unit's decision point: notes of it starting before the read (only
        # a variation moving notes earlier than its lead allows) play at
        # +from+ instead of being lost.
        def table_edges(out, table, cycle, from, to, early, fills, deciding)
          offset = table.offset
          events = table.events
          ons = table.ons
          offs = table.offs
          base = table.base
          idx = 0
          n = events.length
          while idx < n
            e = events[idx]
            i = idx
            idx += 1
            next unless plays?(e, cycle, base + i)

            on = ons[i]
            off = offs[i]
            if on < offset
              # An early note of this cycle
              if cycle == 0
                next if off <= 0
                on = 0r
              elsif early && offset >= from && on < from && off > from
                on = from
              end
            end
            on = from if deciding && on < from && off > from && on >= offset - @length
            on_in = on >= from && on < to
            off_in = off >= from && off < to
            next unless on_in || off_in
            # Fill marks are decided at the note-on, so both edges agree
            next if e.fill_mark && !e.plays_in_fill?(fills ? fills.call(on) : FillMap::NONE)
            out ||= []
            if on == off
              # (a note of no length, whole: between the notes that end there
              # and those that start, for #edges to sort)
              out << [on, :on, e, cycle, true] << [off, :off, e, cycle, true]
              next
            end
            out << [on, :on, e, cycle] if on_in
            out << [off, :off, e, cycle] if off_in
          end
          out
        end
        private :table_edges

        # The notes in progress at clip position +pos+ (whole notes): those that
        # started before it and end after it, as [event, the position it ends
        # at, the one it started at], as #edges plays them (+fills+ as there; a steered clip decides here
        # what a read from +pos+ would decide first).  +early+ leaves out those that
        # a read from +pos+ with its own +early+ plays there (#edges).
        def sounding_at(pos, fills: nil, early: false)
          return [] if pos <= 0 || (@length <= 0 && @events.empty?)

          here = @loop ? cycle_of(pos) : 0
          range = @loop ? (MB::M.max(here - @lookback, 0)..here + @lookahead) : (0..0)
          range.flat_map { |cycle|
            base = cycle * @length - (@steer_lead || 0)
            tables = if @units > 1 then (0...@units).filter_map { |k| edge_table(cycle, k) if base + @unit_starts[k] < pos }
                     elsif @steer_lead && base >= pos then []
                     else [edge_table(cycle)]
                     end
            tables.flat_map { |table|
              next [] unless table.hi >= pos && table.lo < pos

              table.events.each_index.filter_map { |i|
                on = table.ons[i]
                on = 0r if cycle == 0 && on < table.offset
                next unless on < pos && table.offs[i] > pos
                next if early && cycle > 0 && on < table.offset && table.offset >= pos
                e = table.events[i]
                next unless plays?(e, cycle, table.base + i)
                next if e.fill_mark && !e.plays_in_fill?(fills ? fills.call(on) : FillMap::NONE)
                [e, table.offs[i], on]
              }
            }
          }
        end

        # How far #edges can be sure nothing lands after clip position
        # +pos+ (whole notes), for MIDI::ClipSource's quiet reads: returns
        # [edge, cycle_start], where +edge+ is the earliest clip position at
        # or after +pos+ where #edges could return an edge (a lower bound:
        # chance, conditions, and fills may drop it; a one-shot clip's
        # length counts as one, where it ends), or nil if none can come
        # before +cycle_start+, the start of the loop cycle after +pos+'s
        # (nil for a one-shot clip), where #edges first reads the next
        # cycles' notes.  So #edges(pos, to) is empty for every +to+ up to
        # +edge+ that is before +cycle_start+, and reads no cycle that
        # #edges(..., pos) didn't.
        #
        # Returns nil if that can't be told without reading a cycle #edges
        # hasn't read (call it right after #edges(..., pos)), or once a
        # one-shot clip has played past its end.
        def edge_horizon(pos)
          if @loop
            cycle = cycle_of(pos)
            first = MB::M.max(cycle - @lookback, 0)
            last = cycle + @lookahead
            cap = (cycle + 1) * @length
            best = nil
          else
            return nil if pos > @length
            cycle = first = last = 0
            cap = nil
            best = @length
          end

          while first <= last
            # (cycles before +pos+'s are decided)
            base = @steer_lead && first >= cycle && first * @length - @steer_lead
            k = 0
            while k < @units
              if base && pos < (d = @units > 1 ? base + @unit_starts[k] : base)
                # Undecided: its decision point is where #edges reads it
                # next (later units' points are later still)
                best = d if best.nil? || d < best
                break
              end
              key = @units > 1 ? Generative::Steer.key(first * @units + k) : (@steer_lead ? Generative::Steer.key(first) : first)
              table = @edge_tables[key] or return nil
              if table.hi >= pos
                ons = table.ons
                offs = table.offs
                i = 0
                n = ons.length
                while i < n
                  on = ons[i]
                  # (cycle 0's early notes play at 0; negative?, as comparing
                  # a Rational with an Integer makes a Rational: jit-gc-1)
                  on = 0r if first == 0 && on.negative?
                  best = on if on >= pos && (best.nil? || on < best)
                  off = offs[i]
                  best = off if off >= pos && (best.nil? || off < best)
                  i += 1
                end
              end
              k += 1
            end
            first += 1
          end

          best = nil if best && cap && best >= cap
          [best, cap].freeze
        end

        # A loop cycle's note times for #edges: +offset+ (the cycle's start),
        # its +events+ (#events_for), each one's absolute +ons+ and +offs+
        # (Rational whole notes), and the earliest on (+lo+) and latest off
        # (+hi+) for skipping cycles that can't hold an edge.
        # +base+ is the index of the first event in its cycle's list (0
        # unless the table holds a steered unit, #unit_events).
        EdgeTable = Data.define(:cycle, :offset, :events, :ons, :offs, :lo, :hi, :base)

                # Returns the event that most recently started at or before +position+
        # whole notes (wrapping around for looping clips), or nil if none has.
        # Used to set held values when playback jumps.  Probability is
        # ignored.
        def event_at(position)
          return nil if @events.empty? || position < 0

          phase = @loop ? position % @length : position
          cycle = @loop ? (position / @length).floor : 0
          events = @loop ? events_through(cycle, phase) : @events
          # Before a cycle's first note: the last note of the cycle before
          # (which differs for clips with variations)
          events.reverse_each.find { |e| e.start <= phase } || (@loop ? events_for(cycle - 1).last : nil)
        end

        # A clip as a MIDI::Param (midi-consol-2): the value of the note that
        # most recently started at or before timeline position +position+
        # (#event_at; a looping clip follows the timeline from 0), or nil
        # before the first one.  `midi.transpose(seq(0, -4, 3, -2).n1.loop)`
        # moves played notes by a step per bar.
        def value_at(position, frame: nil, transport: nil, stream: nil)
          event_at(position.to_r)&.value
        end

        # Returns the Event before the one #event_at returns for +position+
        # (whole notes): the previous event of the same cycle, the last one
        # of the cycle before for a loop's first event, or nil (no event, or
        # the first event of a non-looping clip).
        def event_before(position)
          events, idx, cycle = event_place(position)
          return nil if idx.nil?
          return events[idx - 1] if idx > 0
          return nil unless @loop

          events_for(cycle - 1).last
        end

        # The index of the event #event_at returns for +position+ (whole
        # notes) among its cycle's events (sorted by start), or nil: e.g. a
        # tween's step, one event per step (tween-curves-1; see
        # MIDI::Source::Chase#index).
        def event_index(position)
          event_place(position)[1]
        end

        # [events holding it, index, the position's cycle] for
        # #event_at(+position+)'s event (index nil if there is none).
        def event_place(position)
          cycle = @loop ? (position / @length).floor : 0
          e = event_at(position) or return [nil, nil, cycle]
          events = @loop ? events_through(cycle, position % @length) : @events
          idx = events.index { |x| x.equal?(e) }
          if idx.nil?
            # A loop's last event sounding before its first one starts
            # belongs to the cycle before
            events = events_for(cycle - 1)
            idx = events.index { |x| x.equal?(e) }
          end
          [events, idx, cycle]
        end
        private :event_place

        # The events of loop +cycle+ up to the unit holding +phase+ (whole
        # notes into the cycle) for a clip steered per unit (#steer_units),
        # so a chase at a launch decides only the units it has reached;
        # else #events_for(cycle).
        def events_through(cycle, phase)
          return events_for(cycle) if @units == 1
          k = MB::M.min((phase / @unit_starts[1]).floor, @units - 1)
          return unit_events(cycle, 0).events if k <= 0
          Array.new(k + 1) { |i| unit_events(cycle, i).events }.flatten(1).freeze
        end
        private :events_through

        # Returns true if the event at +index+ plays in the given loop
        # +cycle+.  Events with a probability are decided by a random number
        # generator seeded from the clip's seed, the cycle, and the index, so
        # the same cycle always plays the same events.
        def plays?(event, cycle, index)
          return false unless Feel.condition_plays?(event.condition, cycle)
          return true if event.probability.nil? || event.probability >= 1
          Random.new((@seed * 1_000_003 + cycle) * 1_000_003 + index).rand < event.probability
        end

        # Returns a clip whose events play only outside fills (outside fill
        # +name+ if given; see #fill).  Events that already carry a fill
        # mark keep it, so a fill layered onto a row (Kit#fill) stays a fill
        # when the row is marked afterwards (maintainer, 2026-10-11; the
        # Night Bus clap roll played in every bar because nofill re-marked
        # it).
        def nofill(name = nil)
          mark = Clip.check_fill(:nofill, name)
          map_clip { |e| e.fill_mark ? e : e.with(fill_mark: mark) }
        end

        # Validates a fill mark for #fill and #nofill, returning [mode,
        # name].
        def self.check_fill(mode, name)
          raise ArgumentError, "Fill names must be Symbols (got #{name.inspect})" unless name.nil? || name.is_a?(Symbol)
          [mode, name].freeze
        end

        # Validates a flam spacing for Seq::Step#flam: true (the kit's
        # spacing) or a positive time (seconds or a Length), returned as
        # true or Float seconds (up to MAX_FLAM).
        def self.check_flam(spacing)
          return true if spacing == true
          s = MB::Sound::Length.seconds(spacing) rescue nil
          unless s.is_a?(Numeric) && s > 0 && s <= MAX_FLAM
            raise ArgumentError, "A flam's spacing is true or a time over 0 up to #{MAX_FLAM} s (got #{spacing.inspect})"
          end
          s.to_f
        end

        # The longest flam spacing (seconds).
        MAX_FLAM = 0.25

        # Validates a probability (0..1) for #chance and Seq::Step#chance.
        def self.check_probability(p)
          raise ArgumentError, "A probability is a number from 0 to 1 (got #{p.inspect})" unless p.is_a?(Numeric) && p >= 0 && p <= 1
          p
        end

        # Validates a cycle condition for #every and Seq::Step#every,
        # returning [n, from].
        def self.check_condition(n, from)
          raise ArgumentError, "every needs a positive Integer (got #{n.inspect})" unless n.is_a?(Integer) && n > 0
          raise ArgumentError, "every's from: is a cycle from 1 (got #{from.inspect})" unless from.is_a?(Integer) && from > 0
          [n, from].freeze
        end

        # Returns a MIDI::Stream playing this clip: a new MIDI::ClipSource
        # (each clip event becomes a note-on and a note-off on +:channel+,
        # 1 to 16 as on synths, 1 by default; MIDI::Channel)
        # at the tempo of +:transport+ (the session's by default).  A clip is
        # just a MIDI source, so anything that reads streams plays clips:
        # Notes (#notes and the output methods below), MB::Sound::Synth
        # (#synth), and MIDI transforms (`clip.stream.transpose(12)`).
        #
        # Each call makes a new source, since a source follows the timeline
        # of the graph that plays it (see Sequence::TimelineNode): a clip can
        # play in several players at once, each in its own place.
        def stream(channel: nil, transport: nil)
          MIDI::Stream.new(MIDI::ClipSource.new(self, channel: MIDI::Channel.of(channel, default: 0), transport: transport))
        end

        # Returns a MB::Sound::Notes on a new #stream of this clip: the mono
        # (last-note priority) signal DSL also used for MIDI and synth voices
        # (v.gate, v.trigger, v.number, v.hz, v.env, ...).  The output
        # methods below each make their own Notes; call this once to share
        # one between several nodes (clips have no pedals, so it skips the
        # sustain pedal transform; see Notes.new):
        #
        #     n = bass.notes
        #     play n.hz.saw * n.amp_env(0.003, 0.15, 0.6, 0.08)
        def notes(transport: nil)
          MB::Sound::Notes.new(stream(transport: transport), sustain: false)
        end

        # A single-sample impulse at the start of each event, valued at its
        # velocity (0..1; a Notes::Trigger).  Useful for pinging filters or
        # resetting other trigger-based nodes.
        def trigger(transport: nil)
          notes(transport: transport).trigger
        end

        # 1.0 while any event is playing and 0.0 otherwise (a Notes::Gate).
        def gate(transport: nil)
          notes(transport: transport).gate
        end

        # The velocity of the most recent event (0..1 scaled to +:range+).
        def velocity(range: 0.0..1.0, transport: nil)
          v = notes(transport: transport).velocity
          range == (0.0..1.0) ? v : v * (range.end - range.begin).to_f + range.begin.to_f
        end

        # The value (e.g. MIDI note number) of the most recent event,
        # starting with the first event's value (a Notes::Number).
        def number(transport: nil)
          notes(transport: transport).number
        end
        alias value number

        # A control signal that tweens between the clip's values along a
        # +curve+ from the tweening library (MB::Sound::Curve; a name like
        # :elastic, :bounce, :squiggle, :steps, a Curve, or a Proc), e.g.
        # automation for a cutoff, a detune, or a mix.  Each event is a
        # keyframe: the output is the event's value at its start and tweens
        # to the next event's value, arriving as the next event starts (or
        # after +time+, then holding; a Duration follows the tempo; also
        # seconds, Lengths, or a node of seconds).  The last value holds,
        # or with a looping clip tweens back to the first over the last
        # step.  Repeat a value to hold it for a step.  Events starting
        # together count once (the last one).  +overshoot:+ and +cycles:+
        # go to a named curve.  A Notes::Glide underneath; see also
        # MB::Sound.tween.
        #
        # +curve+ may also be a list, one curve per step (tween-curves-1,
        # 2026-11-04; ACID's envelope segments): step i, from keyframe i
        # to the next, takes entry i, cycling like a tween's step lengths
        # when the list is shorter (each loop starts again at the first);
        # entries are anything a single curve may be (a bezier as its own
        # Array of four numbers; an Array of numbers alone is one bezier),
        # +overshoot:+ and +cycles:+ go to every name in it (a name taking
        # none raises: give such curves as `Curve[:elastic, overshoot:
        # 0.4]` entries), and +log:+ is the whole tween's.  Launches and
        # seeks pick the step's own curve.
        #
        # Values (see .tween_values): plain numbers tween linearly.
        # Pitches (`300.hz`, Notes like A4) tween in octaves and the output
        # is in Hz, so frequencies and cutoffs move evenly in pitch and
        # overshoots stay above 0 Hz.  +log:+ overrides: true tweens plain
        # (positive) numbers in octaves, false tweens Pitches linearly in
        # Hz.  Mixing Pitches and plain numbers raises (say which you mean
        # with `.hz` or plain numbers).  Seqs store Notes as note numbers,
        # so `seq(A3, A4).tween` tweens note numbers (in semitones).
        #
        #     cutoff = seq(300.hz, 3000.hz, 900.hz, 1800.hz).n2.loop.tween(curve: :elastic)
        #     bg :pad, 110.hz.saw.filter(:lowpass, cutoff: cutoff, quality: 3) * 0.3
        #     seq(0, 12, 12, 0).n2.tween(1.n8, curve: :bounce)    # bounce to each value in an eighth
        #     seq(0, 1, 0.5, 0.8).n4.loop.tween(curve: [:fast, :slow, :hold, :sharp])  # a curve per step
        def tween(time = nil, curve: :smoothstep, overshoot: nil, cycles: nil, log: nil, transport: nil)
          keys = @events.group_by(&:start).sort_by(&:first).map { |start, es| [start, es.last.value] }
          raise ArgumentError, 'A tween needs at least one value' if keys.empty?

          values, log = Clip.tween_values(keys.map(&:last), log)
          values = values.map { |v| Math.log2(v) } if log

          # Keyframes as a glide clip: at each start, glide to the next value
          # (around the loop if looping), from the first value
          starts = keys.map(&:first)
          n = starts.length
          gaps = starts.each_with_index.map { |st, i| i + 1 < n ? starts[i + 1] - st : (@loop ? @length - st + starts[0] : nil) }
          events = (@loop ? n : [n - 1, 1].max).times.map { |i|
            target = n == 1 ? values[0] : values[(i + 1) % n]
            gap = gaps[i] || [@length - starts[i], 1/64r].max
            Event.new(start: starts[i], length: gap, value: target, velocity: DEFAULT_VELOCITY)
          }
          glide_clip = (placed? ? self.class : Clip).new(events, length: @length, loop: @loop, seed: @seed, align: @align)

          notes = glide_clip.notes(transport: transport)
          if Curve.list?(curve)
            # One curve per glide event (step i takes entry i, cycling), so
            # the glide's list turns over with the clip
            list = Curve.list(curve, overshoot: overshoot, cycles: cycles)
            shape = events.each_index.map { |i| list[i % list.length] }
            name = "tween #{list.join(', ')}"
            overshoot = cycles = nil
          else
            shape = curve
            name = "tween #{Curve.from(curve, **{ overshoot: overshoot, cycles: cycles }.compact)}"
          end
          g = Notes::Glide.new(
            notes.note_stream, time: glide_clip.send(:tween_time, time, transport), from: values[0],
            shape: shape, overshoot: overshoot, cycles: cycles, resume: true, notes: notes
          ).named(name)
          log ? (2 ** g).named("#{name} (octaves)") : g
        end

        # Checks tween +values+ and resolves +log+ (nil: automatic) for
        # Clip#tween: returns [Floats, log].  Pitches become frequencies in
        # Hz and tween in octaves unless +log+ is false; plain numbers tween
        # linearly unless +log+ is true.  Mixed Pitches and numbers raise.
        def self.tween_values(values, log)
          pitches = values.count { |v| v.is_a?(MB::Sound::Pitch) }
          if pitches > 0 && pitches < values.length
            raise ArgumentError, "Tween values mix Pitches and plain numbers (#{values.map(&:to_s).join(', ')}); use Pitches (e.g. 300.hz) or numbers throughout"
          end
          unless pitches > 0 || values.all?(Numeric)
            raise ArgumentError, "Tween values must be numbers or Pitches (got #{values.inspect})"
          end

          log = pitches > 0 if log.nil?
          floats = values.map { |v| v.is_a?(MB::Sound::Pitch) ? v.frequency.to_f : v.to_f }
          raise ArgumentError, "Tweens in octaves need positive values (got #{floats.inspect})" if log && !floats.all?(&:positive?)
          [floats, !!log]
        end

        # A Pitch following this clip's notes (a Notes::NotePitch, like
        # `v.hz` in a synth voice): chain a wave type (`clip.hz.saw`,
        # `clip.tone.square.at(0.5)`) or `.transpose(7)`.  Its oscillators
        # reset their phase at each note (key sync) unless they are #free.
        # Used directly as a signal, it plays a sine, like any Pitch.
        def hz(transport: nil)
          notes(transport: transport).hz
        end
        alias tone hz
        alias pitch hz

        # A node giving the frequency in Hz of the most recent event's note
        # (a Notes::Frequency), for arithmetic.  See also #period.
        def freq(transport: nil)
          notes(transport: transport).freq
        end
        alias frequency freq

        # Creates a graph node that outputs the period in seconds (one cycle,
        # 1 / #freq) of the most recent event's note, e.g. for a delay that
        # resonates at each note's pitch.  Use `smoothing: false` so the
        # delay jumps to each new note instead of gliding.
        #
        # Example (bin/sound.rb), a comb resonator plucked by noise bursts:
        #     notes = seq(A2, E3, C3).n4.loop
        #     excite = noise.at(1) * notes.env(0, 0.004, 0, 0.001)
        #     bg :string, excite.delay(notes.period, feedback: 0.98, dry: 1, wet: 1, smooth: false) * 0.3
        #
        # The delay's feedback is a plain gain, so this rings brightly like
        # a comb filter rather than a damped Karplus-Strong string.
        def period(transport: nil)
          1 / freq(transport: transport)
        end

        # An envelope (a Notes::NoteEnvelope, an MB::Sound::Envelope) that
        # starts at each event and releases at its end, with the
        # EnvelopeMethods#env preset: positional attack, decay, sustain, and
        # release (5 ms, 0.2 s, 0.7, 0.3 s by default), :analog curves,
        # velocity sensitivity 0.5..1, and any Envelope option (+:curve+,
        # +:sensitivity+, +:velocity_scale+, +:legato+, +:hold+, ...).
        #
        # Overlapping events play mono, like a synth voice: each event
        # retriggers the envelope from its current level, and it releases
        # when no event is playing.  GM2 time scaling (CC 72/73/75) is off,
        # since clips carry no controllers (+gm: true+ turns it on).
        #
        #     bass.env(0.003, 0.15, 0.6, 0.08, curve: :snappy)
        #     hats.env(0, 0.03, 0, 0.02, sensitivity: 0.2..1)
        def env(attack = nil, decay = nil, sustain = nil, release = nil, gm: false, transport: nil, **options)
          notes(transport: transport).env(attack, decay, sustain, release, gm: gm, **options)
        end
        alias envelope env

        # An amplitude envelope (see #env and EnvelopeMethods#amp_env).
        def amp_env(attack = nil, decay = nil, sustain = nil, release = nil, gm: false, transport: nil, **options)
          notes(transport: transport).amp_env(attack, decay, sustain, release, gm: gm, **options)
        end
        alias amp_envelope amp_env

        # An FM index envelope (see #env and EnvelopeMethods#fm_env).
        def fm_env(attack = nil, decay = nil, sustain = nil, release = nil, gm: false, transport: nil, **options)
          notes(transport: transport).fm_env(attack, decay, sustain, release, gm: gm, **options)
        end
        alias fm_envelope fm_env

        # A filter cutoff multiplier envelope (see #env and
        # EnvelopeMethods#filter_env).
        def filter_env(attack = nil, decay = nil, sustain = nil, release = nil, gm: false, transport: nil, **options)
          notes(transport: transport).filter_env(attack, decay, sustain, release, gm: gm, **options)
        end
        alias filt_env filter_env
        alias filter_envelope filter_env

        # A polyphonic MB::Sound::Synth playing this clip: the block builds
        # one voice from a Notes (+v+, as in synth scripts) and its lane
        # index, and a MIDI::Allocator gives each note to a free voice at
        # runtime (stealing the oldest released voice when all +:voices+
        # are busy), so a note's release can ring on one voice while the
        # next note starts on another.  +:voices+ defaults to the clip's
        # polyphony (the most notes it plays at once, a baked transform's
        # echoes and chords counted, across a loop's wrap too), at least 2
        # so a line's releases ring under its next note, and at most
        # DEFAULT_VOICES (8; clip-baked-2, the maintainer, 2026-12-06); a
        # clip whose notes change from cycle to cycle (a generator, a
        # variation) gets DEFAULT_VOICES.  +options+ go to Synth.new
        # (+:spares+, +:steal+, +:mono+, +:seed+, ...); +:tail+ is 0, so a
        # non-looping clip's synth ends when its last voice goes quiet.
        #
        # Returns the Synth, or a Channels bundle of its outputs if voices
        # return several channels (e.g. stereo pairs).
        #
        # Example (bin/sound.rb):
        #     chords = seq(A2, F2, C3, G2).n1.legato(0.95).loop
        #     bg :pad, chords.synth { |v|
        #       (v.hz.saw.at(1) + v.hz.transpose(7).saw.at(0.7)) * v.env(0.6, 1.0, 0.8, 2.5) * 0.3
        #     }
        def synth(voices: nil, **options, &block)
          raise ArgumentError, 'Pass a block that builds a graph for one voice' unless block

          # (a track's keys get the voices live input has always had, there
          # from its first key on: Session::Hands)
          reserve = {}
          if voices.nil?
            voices = default_voices
            reserve = { reserve: DEFAULT_VOICES - voices } if voices < DEFAULT_VOICES && Session::Hands.building
          end
          s = MB::Sound::Synth.new(self, voices: voices, **{ tail: 0 }.merge(options), **reserve, &block)
          s.outputs.length > 1 ? GraphNode::Channels.new(s.outputs) : s
        end

        # The most voices #synth gives a clip by default (as many as
        # MIDI::Stream#synth gives a stream).
        DEFAULT_VOICES = 8

        # The fewest voices #synth gives a clip by default, so a line's
        # releases ring under its next note (as before clip-baked-2, when
        # every clip got 2: one voice cut them, -10.7 dB RMS of difference
        # on a saw riff with a 0.3 s release).
        MIN_DEFAULT_VOICES = 2

        # The voices #synth gives this clip without +:voices+ (see #synth).
        def default_voices
          return DEFAULT_VOICES unless @variations.empty?
          MB::M.clamp(polyphony, MIN_DEFAULT_VOICES, DEFAULT_VOICES)
        end
        private :default_voices

        # The most notes this clip plays at once (a loop's notes that ring
        # past its end overlapping the next cycle's), counting every note
        # whatever its probability or condition; zero-length notes count
        # at their start.
        def polyphony
          tiny = Rational(1, 2**40)
          spans = @events.map { |e| [e.start, e.start + MB::M.max(e.length, tiny)] }
          if @loop && @length > 0
            spans = spans.flat_map { |s, e|
              (((-e) / @length).floor..((@length - s) / @length).ceil).filter_map { |k|
                a = s + k * @length
                b = e + k * @length
                [a, b] if b > 0 && a < @length
              }
            }
          end
          edges = spans.flat_map { |s, e| [[s, 1], [e, -1]] }.sort_by { |t, d| [t, d] }
          count = 0
          edges.map { |_, d| count += d }.max || 0
        end
        private :polyphony

        # Returns this clip, the clip it was made from (see #source), that
        # clip's source, and so on.
        def lineage
          list = [self]
          list << list.last.source while list.last.source
          list
        end

        # The transform that made this clip from its #source ([name, args,
        # kwargs, block]; see DERIVATIONS), or nil.
        attr_reader :derivation

        # Applies the transform that made this clip from its #source to
        # +clip+ instead, e.g. returning clip.transpose(12) for a clip made
        # with transpose(12).  Raises an error for clips without a source.
        def rederive(clip)
          raise ArgumentError, "#{self} wasn't made from another clip" unless @derivation
          name, args, kwargs, block = @derivation
          clip.public_send(name, *args, **kwargs, &block)
        end

        def to_s
          vary = @variations.empty? ? '' : " varying #{@variations.map(&:name).join(', ')}"
          ctl = @controls.empty? ? '' : "; controls #{@controls.join(', ')}"
          "#{self.class.name.rpartition('::').last}(#{Duration.format(@length)}#{' loop' if @loop}#{' from launch' if launch_aligned?}#{vary}: #{events_text}#{ctl})"
        end

        def inspect
          "#<#{to_s}>"
        end

        # The events as #to_s prints them: note names for note numbers
        # unless some Integer value isn't one (Event.note_value?), so a
        # clip prints all its values one way.
        def events_text
          names = @events.all? { |e| !e.value.is_a?(Integer) || Event.note_value?(e.value) }
          @events.map { |e| e.to_s(names: names) }.join(', ')
        end
        private :events_text

        protected

        # Records that this clip was made by calling +name+ on +source+ with
        # +args+ and +kwargs+ (see #source).  Returns self.
        def derive_from(source, name, args, kwargs, block = nil)
          @source = source
          @derivation = [name, args.freeze, kwargs.freeze, block].freeze
          self
        end

        # Returns a Clip with the given +events+ that keeps this clip's
        # looping and seed.
        def with_events(events, length: @length, variations: @variations, values: @values, controls: @controls)
          Clip.new(events, length: length, loop: @loop, seed: @seed, align: @align, variations: variations, performed: @performed, values: values, controls: controls)
        end

        # Returns a Clip with each event transformed by the block.  The
        # events a generator makes (variations whose block is a
        # Generative::Producer, which replace the events rather than change
        # them) go through the block too, and so do the clip's +values+.
        def map_clip(length: @length, controls: @controls, &map)
          variations = @variations.map { |v|
            v.block.is_a?(Generative::Producer) ? Variation.new(name: v.name, block: v.block.mapped(map)) : v
          }
          values = @values&.map { |x| map.call(Event.new(start: 0r, length: 0r, value: x, velocity: DEFAULT_VELOCITY)).value }
          with_events(@events.map(&map), length: length, variations: variations, values: values, controls: controls)
        end

        # True if this clip's events come from a generator (a Variation
        # whose block is a Generative::Producer), so transforms must work on
        # each cycle's events rather than the base events.
        def generated?
          @variations.any? { |v| v.block.is_a?(Generative::Producer) }
        end

        # Returns a Clip with +map+ (called with a list of Events and a
        # cycle number, returning Events) applied to the base events (as
        # cycle 0) and to every cycle a generator makes, like #map_clip for
        # transforms that work on whole lists (ratchet, truncate, permute,
        # ghost chords): every clip transform works per cycle on generator
        # clips (maintainer decision 5, 2026-10-16).  +extra_cycles+: how
        # many cycles past a generator's reach the map may move events (see
        # Generative::Producer#cycle_mapped).  +producer_map+, if given, is
        # called with each producer and returns the map for its cycles
        # (#bake_cycles counts per producer), +map+ then being the base
        # events' map.
        def map_cycles(length: @length, values: @values, controls: @controls, extra_cycles: 0, producer_map: nil, &map)
          variations = @variations.map { |v|
            next v unless v.block.is_a?(Generative::Producer)
            Variation.new(name: v.name, block: v.block.cycle_mapped(producer_map ? producer_map.call(v.block) : map, extra_cycles: extra_cycles))
          }
          with_events(map.call(@events, 0), length: length, variations: variations, values: values, controls: controls)
        end

        # Pregenerated (bg-latency-2): what a generator clip's first reads
        # need when it starts or is swapped in at clip position +pos+
        # (whole notes), made before the change is queued, on the thread
        # queueing it, so the buffer where it lands only reads: the events
        # and edge tables of the cycles #edges looks back over (the
        # generator's reach), of every unit to the end of the landing
        # cycle, and those the chase reads (#event_at, #event_before).
        # +origin+ is where clip position 0 will be on the timeline
        # (Steer.origin; :clocked is not pregenerated), +epoch+ the epoch
        # of the Session it will play in.
        #
        # Steered units are made with the values their params have now
        # for them (Generative::Steer.pregenerating: nothing decided or
        # logged).  Each result keeps those values, and the playing clip
        # takes it only when its own decision for that unit brings the
        # same values (a cached decision and a Hash comparison); a unit
        # whose values differ (a knob moved between the command and the
        # landing) is made where it is read, as without pregenerating.  So
        # a clip plays exactly what it plays without this, at any buffer
        # size.  The results are made on a copy of the clip and handed over
        # in one assignment, so a clip playing elsewhere meanwhile never
        # sees half of them.  Returns the number of results made.
        def pregenerate(pos, origin:, epoch:)
          return 0 unless @loop && @length > 0 && origin != :clocked && !@variations.empty?
          # (only clips whose every variation is a generator, maybe mapped
          # by transforms: other variations, such as a param's
          # (`.swing(knob(:x))`, ClipParams), read their params when a cycle
          # is made, outside the decisions checked at the landing)
          return 0 unless @variations.all? { |v| v.block.is_a?(Generative::Producer) }

          copy = dup
          copy.send(:clear_caches)
          made = nil
          Generative::Steer.pregenerating(origin, epoch) do
            copy.edges(pos, (copy.send(:cycle_of, pos) + 1) * @length, early: true)
            copy.event_at(pos)
            copy.event_before(pos)
            made = copy.send(:pregen_results)
          end
          @pregen = made
          made.cycles.length + made.edges.length
        rescue StandardError
          # (a generator raising for a cycle raises where the cycle is read,
          # as without pregenerating: the change is queued as before)
          0
        end
        public :pregenerate

        # What #pregenerate made, still to be taken, keyed like the caches
        # they go to: [values, result] (values: the decided values each
        # needs, nil for an unsteered clip).
        Pregen = Data.define(:cycles, :edges)

        private

        # Empties the caches (a copy for #pregenerate).
        def clear_caches
          @cycle_cache = {}
          @edge_tables = {}
          @cycle_hint = nil
          @pregen = nil
        end

        # The results of a #pregenerate pass on this copy (inside
        # Steer.pregenerating), with the values each was made with.
        def pregen_results
          cycles = @cycle_cache.to_h { |key, list| [key, [pregen_values(key), list].freeze] }.freeze
          edges = @edge_tables.to_h { |key, table| [key, [pregen_values(key), table].freeze] }.freeze
          Pregen.new(cycles: cycles, edges: edges)
        end

        # The values the unit or cycle of cache key +key+ was made with in
        # this #pregenerate pass (one Steer's Hash, an Array of them for
        # several, nil when unsteered).
        def pregen_values(key)
          return nil unless @steers
          cycle, offset = cache_place(key)
          return @steers[0].decide(cycle, @length, offset) if @steers.length == 1
          @steers.map { |s| s.decide(cycle, @length, offset) }.freeze
        end

        # [cycle, offset into it] of a steered clip's cache key +key+ (see
        # Steer.key) in the current epoch.
        def cache_place(key)
          index = key - (Generative::Steer.epoch << 48)
          return [index, 0r] if @units == 1
          cycle, k = index.divmod(@units)
          [cycle, @unit_starts[k]]
        end

        # The result #pregenerate made for cache key +key+ (loop +cycle+,
        # the unit at +offset+) in +results+, if its values are the ones
        # decided now, else nil.  Called on a cache miss.
        def pregenerated(results, key, cycle, offset)
          hit = results[key] or return nil
          made = hit[1]
          steers = @steers
          return made if steers.nil?

          values = hit[0]
          if steers.length == 1
            return nil unless steers[0].decide(cycle, @length, offset) == values
          else
            i = 0
            while i < steers.length
              return nil unless steers[i].decide(cycle, @length, offset) == values[i]
              i += 1
            end
          end
          made
        end

        # The loop cycle holding clip position +position+ (whole notes):
        # (position / length).floor, with the last answer's bounds kept so
        # reads within one cycle allocate nothing.
        def cycle_of(position)
          hint = @cycle_hint
          return hint[0] if hint && position >= hint[1] && position < hint[2]

          cycle = (position / @length).floor
          lo = cycle * @length
          @cycle_hint = [cycle, lo, lo + @length].freeze
          cycle
        end

        # The EdgeTable of loop +cycle+ (see #edges), or of its unit +unit+
        # for a clip steered per unit, cached for the last few cycles.
        def edge_table(cycle, unit = nil)
          key = if unit
                  Generative::Steer.key(cycle * @units + unit)
                else
                  @steer_lead ? Generative::Steer.key(cycle) : cycle
                end
          table = @edge_tables[key]
          return table if table

          if @pregen && (made = pregenerated(@pregen.edges, key, cycle, unit ? @unit_starts[unit] : 0r))
            @edge_tables.shift if @edge_tables.length >= 16 * @units
            return @edge_tables[key] = made
          end
          offset = cycle * @length
          if unit
            u = unit_events(cycle, unit)
            events = u.events
            base = u.base
          else
            events = events_for(cycle)
            base = 0
          end
          ons = events.map { |e| offset + e.start }.freeze
          offs = events.each_with_index.map { |e, i| ons[i] + e.length }.freeze
          lo = ons.min || offset
          hi = offs.max || offset - 1
          @edge_tables.shift if @edge_tables.length >= 16 * @units
          @edge_tables[key] = EdgeTable.new(cycle: cycle, offset: offset, events: events, ons: ons, offs: offs, lo: lo, hi: hi, base: base)
        end

        # The glide time for #tween: +time+ as given (a Duration becomes a
        # tempo-following TempoNode), or by default each event's distance to
        # the next start, in seconds at the current tempo.
        def tween_time(time, transport)
          case time
          when Duration then TempoNode.new(time, mode: :seconds, transport: transport)
          when nil
            gaps = step_gaps
            raise ArgumentError, 'A tween needs events, or an explicit time' if gaps.empty?
            if gaps.values.uniq.length == 1
              TempoNode.new(Duration.new(gaps.values.first), mode: :seconds, transport: transport)
            else
              # Each glide event's own length (its gap; MIDI::Event#length_hint),
              # read with its note-on.  (A clip of gaps read as a second
              # stream, as before omnibus13, switched to the next gap on
              # the sample a launch chased the step before it from when the
              # next step started between that sample and the next: an
              # uneven tween launched there resumed a 1-beat step as if it
              # were 3 beats long; SessionFuzz seed 116)
              :length
            end
          else time
          end
        end

        # The distance (whole notes) from each distinct event start to the
        # next one (around the loop for looping clips; the last event's
        # length otherwise), as a Hash of start => gap.
        def step_gaps
          starts = @events.map(&:start).uniq.sort
          return {} if starts.empty?

          starts.each_with_index.to_h { |st, i|
            nxt = starts[i + 1]
            gap = if nxt
                    nxt - st
                  elsif @loop
                    @length - st + starts.first
                  else
                    @events.select { |e| e.start == st }.map(&:length).max
                  end
            [st, gap]
          }.select { |_, g| g > 0 }
        end

        # Returns a non-looping clip that plays this clip +count+ times in a
        # row, unmarked (see #repeat).
        def repeated(count)
          raise ArgumentError, "Repeat count must be a positive Integer (got #{count.inspect})" unless count.is_a?(Integer) && count > 0
          return strokes_in_turn(count) if @other_stroke && count > 1
          # Variations and cycle conditions unroll: copy c plays cycle c's
          # version (probabilities stay, decided per copy as before)
          Clip.new(
            Array.new(count) { |c|
              events_for(c).select { |e| e.condition.nil? || plays?(e.with(probability: nil), c, 0) }
                .map { |e| e.with(start: MB::M.max(e.start + c * @length, 0r), condition: nil) }
            }.flatten,
            length: @length * count,
            seed: @seed,
            performed: @performed,
            controls: (1...count).reduce(@controls) { |lanes, c| Clip.merge_lanes(lanes, Clip.shift_lanes(@controls, c * @length)) }
          )
        end

        # Used by #roll and #ratchet.  The block returns [offset, length]
        # pairs for the hits of each event.  A +velocity+ Range ramps over
        # +count+ hits (each event's hit count by default).
        def subdivide(velocity, count = nil, &hits_of)
          map_cycles { |events, _cycle|
            events.flat_map { |e|
              hits = hits_of.call(e)
              hits.map.with_index { |(offset, length), idx|
                v = Clip.ratchet_velocity(e.velocity, velocity, idx, count || hits.length)
                e.with(start: e.start + offset, length: length, velocity: v)
              }
            }
          }
        end

        track_derivations(*DERIVATIONS)
      end
    end
  end
end

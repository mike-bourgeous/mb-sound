module MB
  module Sound
    module Sequence
      # Feel and chance for clips (the MIDI transforms project, 2026-10-10):
      # humanize, quantize, swing, probability and cycle conditions, and
      # #bake, which runs MIDI stream transforms (echo, arp, strum, ...)
      # offline into a new Clip.  Clips move notes both ways in time (they
      # know their future), unlike live stream transforms, which only delay
      # (user decision 7: humanize and quantize are mainly for clips).
      class Clip
        # The default largest timing offset of #humanize (+/-4 ms; the
        # same default as MIDI::Stream#humanize, which only delays).
        HUMANIZE_TIME = Feel::HUMANIZE_TIME

        # Returns a clip with each note moved by a random amount up to
        # +time+ earlier or later (a Length like 4.ms, a Duration like
        # 1.n64, Rational whole notes, or an Integer note division; Lengths
        # are converted at the current tempo) and its velocity changed by
        # up to +:velocity+ (a fraction: 0.1 = 10% softer or louder).  The
        # default, +/-4 ms (HUMANIZE_TIME), stays within a few ms of the
        # grid (user, 2026-10-10: 1/64 was too much; 1/128 is 15.6 ms at
        # 120 BPM).  Random values come from +:seed+ (the clip's seed by
        # default, like #permute), so the same call gives the same feel.
        # Notes of a non-looping clip don't move before 0.  A note that was
        # written up to the next one's start still ends there, wherever that
        # went, and one with a gap after it keeps one, so a line's notes meet
        # as they did (Clip.rejoined, Feel.keep_gaps).
        #
        # A looping clip is humanized per cycle (a Variation, see
        # #variations and #events_for): a note moved across the loop
        # boundary belongs to its own cycle, so a downbeat moved earlier
        # plays just before its bar line, at the end of the previous cycle,
        # and a last note moved later plays just after it, each exactly
        # once.  The first cycle's early notes (and those of a cycle a
        # launch, seek, or swap lands on) play at its start, since nothing
        # played before it (see #edges; 2026-10-10: wrapping offsets within
        # the cycle lost or doubled downbeats of varying loops).
        #
        # +:vary+ (default: true for looping clips; user, 2026-10-10) gives
        # a looping clip new offsets in every cycle.  A clip that isn't
        # looping yet is humanized once, so humanize after #loop for a loop
        # that varies (`riff.loop.humanize`); pass +vary: false+ for the
        # same offsets every cycle.
        #
        #     riff.loop.humanize                    # +/-4 ms, new every cycle
        #     riff.humanize(1.n64, velocity: 0.15)
        #     riff.loop.humanize(8.ms, vary: false)
        def humanize(time = HUMANIZE_TIME, velocity: 0, seed: @seed, vary: nil)
          vary = @loop if vary.nil?
          amount = Duration.whole_notes(time)
          Feel.check_fraction('Humanize velocity', velocity)
          seed = Integer(seed)
          if @loop
            name = "humanize(#{Duration.format(amount)}, seed: #{seed}#{vary ? '' : ', vary: false'})"
            with_events(@events, variations: @variations + [Variation.new(name: name, early: amount.abs, block: ->(events, cycle, clip) {
              Clip.humanized(events, amount, velocity.to_f, vary ? Clip.cycle_seed(seed, cycle) : seed, clip.length, vary ? Clip.cycle_seed(seed, cycle + 1) : seed)
            })])
          else
            with_events(Clip.humanized(@events, amount, velocity.to_f, seed, nil))
          end
        end

        # Returns +events+ moved by up to +amount+ whole notes and with
        # velocities changed by up to +velocity+ (see #humanize).  +cycle+
        # is the loop length, or nil: loop notes may move up to (not
        # including) a whole cycle outside it (see Clip::Variation), others
        # don't move before 0.  +next_seed+ is the next cycle's.
        def self.humanized(events, amount, velocity, seed, cycle, next_seed = seed)
          moved = moved_by(events, amount, velocity, seed, cycle)
          after = cycle && (next_seed == seed ? moved : moved_by(events, amount, velocity, next_seed, cycle))
          Feel.keep_gaps(events, rejoined(events, moved, cycle) { after }, cycle, after)
        end

        # (.humanized's draws)
        def self.moved_by(events, amount, velocity, seed, cycle)
          rng = Random.new(seed)
          events.map { |e|
            offset, vel = Feel.humanize_draw(rng, e.velocity, velocity, both_ways: true)
            start = e.start + Duration.rational(offset * amount.to_f)
            start = cycle ? MB::M.clamp(start, -cycle + Rational(1, 2**40), 2 * cycle - Rational(1, 2**40)) : MB::M.max(start, 0r)
            changes = { start: start }
            changes[:velocity] = vel if velocity > 0 && e.velocity
            e.with(**changes)
          }
        end
        private_class_method :moved_by

        # +moved+ (+events+ with other starts, one for one) with every note
        # that ended where the next began ending there still: at the first
        # start of those that began there, moved, and a slid note as far past
        # it as it was.  Else a note moved a few ms early overlaps the last
        # one, and a line that strikes every note strikes half of them.
        # +length+ is the loop's (nil: no loop), whose last notes meet the
        # first ones of the next cycle, +events+ moved by the block.
        def self.rejoined(events, moved, length)
          starts = {}
          add = ->(list, offset) {
            events.each_with_index { |e, i|
              at = e.start + offset
              to = list[i].start + offset
              starts[at] = to if starts[at].nil? || to < starts[at]
            }
          }
          add.(moved, 0r)
          if length && events.any? { |e| e.end_time >= length + events.first.start }
            add.(yield, length)
          end
          order = nil
          events.each_with_index.map { |e, i|
            stop = e.end_time
            if e.slid
              order ||= starts.keys.sort
              stop = order.reverse_each.find { |s| s <= e.end_time && s > e.start } || stop
            end
            to = stop > e.start && starts[stop] or next moved[i]
            to += e.end_time - stop
            # (one that the next now starts before keeps its length)
            to > moved[i].start ? moved[i].sized(to - moved[i].start) : moved[i]
          }
        end

        # Returns a clip with notes moved to the nearest step of +grid+ (an
        # Integer note division like 16, a Duration, or Rational whole
        # notes), or +:amount+ (0..1) of the way there.  Notes more than
        # +:window+ (a length; nil for any distance) from their step stay
        # where they are.  Lengths stay, unless +:ends+ is true (note ends
        # move to the grid too, at least one step after the start).  Either way
        # notes meet as they did (Feel.keep_gaps): one that ended where the
        # next began still does, and one with a gap after it keeps one.  Notes
        # of a looping clip wrap around its length.  MIDI::Stream#quantize
        # takes the same options, moving live notes to the next step.
        #
        #     played.quantize(16)
        #     played.quantize(1.n8.t, amount: 0.6)
        #     played.quantize(16, window: 1.n64)   # only notes already close
        def quantize(grid = Feel::GRID, amount: 1, ends: false, window: nil)
          grid = Duration.whole_notes(grid)
          Feel.check_fraction('Quantize amount', amount)
          amount = Duration.rational(amount)
          window = window && Duration.whole_notes(window)

          map_moved { |e|
            target = Feel.quantize_step(e.start, grid, window: window)
            next e if target.nil?

            start = e.start + (target - e.start) * amount
            length = e.length
            if ends
              stop = e.end_time + (Feel.quantize_step(e.end_time, grid) - e.end_time) * amount
              length = MB::M.max(stop - start, amount == 1 ? grid : 0r)
              length = e.length if length <= 0
            end
            e.sized(length, at: start)
          }
        end

        # #map_clip for a block that moves notes in time, a few ms or steps:
        # they meet as they did (Feel.keep_gaps), and those of a loop wrap.
        def map_moved(&map)
          map_cycles { |events, _cycle| Feel.moved_notes(events, events.map(&map), @loop ? @length : nil) }
        end
        private :map_moved

        # Returns a clip with swing: within each pair of +grid+ steps (an
        # Integer note division like 16, or a Duration), the second step
        # starts at +amount+ of the pair instead of halfway (0.5 is
        # straight, 0.58 a light shuffle, 2/3r a triplet feel).  Times in
        # between are stretched to match, so note starts and ends move
        # smoothly, and lengths follow.
        #
        # MIDI::Stream#swing delays live offbeats the same way (amounts
        # from 0.5).
        #
        #     beat.swing(0.6)          # 16th swing
        #     bass.swing(2/3r, 8)      # triplet 8th feel
        def swing(amount = Feel::SWING, grid = Feel::GRID)
          amount = Feel.check_swing(amount)
          grid = Duration.whole_notes(grid)
          warp = ->(t) { Feel.swing_warp(t, amount, grid) }

          map_clip { |e|
            start = warp.(e.start)
            Feel.swung(e, start, &warp)
          }
        end

        # Returns a clip whose notes play with probability +p+ (0..1) in
        # each loop cycle (multiplied with any probability they had),
        # decided from the clip's seed, the cycle, and the note (#plays?).
        # Alias #maybe.
        #
        #     hats.chance(0.8)
        def chance(p)
          Clip.check_probability(p)
          map_clip { |e| e.with(probability: (e.probability || 1) * p) }
        end
        alias maybe chance

        # Returns a clip whose notes play only every +n+th loop cycle,
        # starting with cycle +from+ (counting from 1), like Elektron's
        # trig conditions (`every(4, from: 4)` is 4:4, a fill on every
        # fourth bar).  See Seq::Step#every for single steps (`C4.every(2)`).
        def every(n, from: 1)
          cond = Clip.check_condition(n, from)
          map_clip { |e| e.with(condition: cond) }
        end

        # Runs a MIDI stream transform offline and returns the result as a
        # Clip (user decision 8): visible (#to_s, #events), swappable, and
        # usable wherever clips are.  +fx+ is an unattached transform
        # (MB::Sound#echo, #arp, #strum, #chord, or a chain like
        # `echo(1.n8, 3).strum(20.ms)`) or a Proc (or block) taking a
        # MIDI::Stream and returning one.
        #
        # A looping clip bakes into a looping clip of the same length whose
        # cycle is the steady state of the loop played through the
        # transform: echoes from the end of the loop wrap to its start, and
        # notes that ring past the loop point overlap the next cycle, as
        # with any clip.  A non-looping clip keeps everything the transform
        # makes (its length grows to fit the tail).  Lengths in seconds are
        # read at the current tempo (Durations stay exact).  Probabilities,
        # conditions, and variations are played out: a loop bakes +:cycles+
        # cycles (1 by default) into one loop that many cycles long, so
        # pass e.g. `cycles: 4` to keep four different cycles of a loop
        # that varies (#variations) or plays notes by chance.
        #
        # Note: this may change with the library and live-performance work
        # (user, 2026-10-09).
        #
        #     riff.loop.bake(echo(3.n16, 3, pitch: 7.st, velocity: 0.6))
        #     chords.bake { |s| s.strum(1.n32).humanize(5.ms) }
        #     line.loop.permute(vary: true).bake(echo(1.n8, 2), cycles: 4)
        def bake(fx = nil, cycles: 1, &block)
          raise ArgumentError, "Bake cycles must be a positive Integer (got #{cycles.inspect})" unless cycles.is_a?(Integer) && cycles > 0
          fx ||= block
          raise ArgumentError, 'Pass a transform (e.g. echo(1.n8, 3)) or a block taking a MIDI::Stream' unless fx
          apply = fx.respond_to?(:apply) ? fx.method(:apply) : fx

          current = Sequence.current_transport
          transport = Transport.new(bpm: current.bpm, bar_length: current.bar_length)

          unless @loop
            return baked_once(fx, apply, transport)[0]
          end

          # Find how many cycles the transform's tail spans, then play enough
          # cycles before and after the baked one for a steady state
          # (the transforms' timeline starts so that the baked copies sit at
          # the clip positions of cycles 0...cycles, where params such as a
          # tempo LFO strum spread are read, as for live clips; see
          # ClipParams)
          play, share = Clip.bare_clip(unrolled(cycles, 0), fx)
          _, tail = Clip.bake_notes(play, apply, transport)
          warm = (tail / @length).ceil + 1
          play, = Clip.bare_clip(unrolled(cycles, warm, warm + cycles + 1), fx)
          notes, = Clip.bake_notes(play, apply, transport, start: -warm * @length)

          # Copies warm...warm + cycles hold cycles 0...cycles, after warm-up
          # copies that play the same cycles in loop order
          from = @length * warm
          to = from + @length * cycles
          events = notes.select { |start, *| start >= from && start < to }.map { |start, length, value, velocity, slid|
            Event.new(start: start - from, length: length, value: value, velocity: velocity, slid: slid, legato: slid ? nil : share)
          }
          Clip.new(events, length: @length * cycles, loop: true, seed: @seed, align: @align, performed: @performed)
        end

        # Transforms that give each note of theirs the length of one they got,
        # so what they make sounds for the same share of it.  (An
        # arpeggiator decides by which notes overlap, and an echo ends a note
        # of its key that still sounds.)
        KEEPS_LEGATO = %i[strum chord].freeze

        # +events+ as transform +fx+ (as for #bake) plays them, and the
        # #legato of what it makes: whole notes, whose share goes on to the
        # result, so a legato said after says it for all; else (an arp, an echo, a
        # block, slid notes, notes of several shares) the notes as they
        # sound, and false: what comes out has its own lengths.
        def self.bare(events, fx)
          keeps = fx.is_a?(MIDI::Transform::Spec) && fx.steps.all? { |name, *| KEEPS_LEGATO.include?(name) }
          share = events[0]&.legato
          return [events, false] unless keeps && share != false && events.all? { |e| e.legato == share && e.last.nil? && !e.slid }

          [share.nil? ? events : events.map { |e| e.with(legato: nil) }, share]
        end

        # .bare for a whole +clip+ without variations.
        def self.bare_clip(clip, fx)
          events, share = bare(clip.events, fx)
          [events.equal?(clip.events) ? clip : clip.send(:with_events, events), share]
        end

        # A generator clip (#generated?) played through +fx+ (as for #bake)
        # one generated cycle at a time, so it keeps generating: each
        # cycle's events (probabilities and conditions decided for that
        # cycle) are baked through the transform as a one-shot clip, and
        # whatever the transform adds past the cycle's end (echo tails)
        # plays over the next cycles, as a generator's long notes do.  The
        # baked transforms (MIDI::Stream::CLIP_BAKED: `motifs(...).echo(3.n32,
        # 3)`) use this on generator clips (gen-ux-1, the maintainer,
        # 2026-11-17: "Can .echo ... work on a generator without baking").
        # Lengths in seconds are read at the tempo when the clip is made.
        # What the transform counts from note to note over the run (an
        # :alternate strum's strokes, the draws of a :random strum or arp,
        # Transform#counters) carries from cycle to cycle, so the Nth chord
        # of the whole run is strummed as the live stream strums it, at
        # any cycle a launch or seek lands on (CycleCounters; clip-baked-2,
        # the maintainer, 2026-12-06: ":alternate wouldn't alternate" on a
        # generator playing one chord per cycle).  A steered generator's
        # cycles (Generative::Steer) start their counts fresh, from one
        # seed.  What else the transform carries from note to note (an echo
        # retriggering a note of the cycle before, an arp's latched keys)
        # starts fresh each cycle.  (Private: the transforms call it.)
        #
        #     track :bell, motifs(scale(:phrygian), 4, evolve: 1).echo(3.n32, 3, pitch: 7.st)
        def bake_cycles(fx = nil, &block)
          fx ||= block
          raise ArgumentError, 'Pass a transform (e.g. echo(1.n8, 3)) or a block taking a MIDI::Stream' unless fx
          raise ArgumentError, "#{self} doesn't generate its events (bake it instead)" unless generated?
          apply = fx.respond_to?(:apply) ? fx.method(:apply) : fx
          current = Sequence.current_transport
          bpm = current.bpm
          bar_length = current.bar_length

          # How far past a cycle the transform may play (its declared tail),
          # and what it counts (drawing its seed once, as a live stream
          # does when it's made)
          probe = Transport.new(bpm: bpm, bar_length: bar_length)
          out = Clip.bake_probe(apply, @length, probe)
          tail = out.music_end ? TempoMap.whole_notes_for(out.music_end, probe.whole_notes_per_second) - @length : @length
          extra = MB::M.max((tail.to_r / @length).ceil, 0)
          first = Clip.counters_of(out)
          count = first && CycleCount.for(out, probe)

          src = self
          length = @length
          bake = ->(events, cycle, counters) {
            played = events.each_with_index.select { |e, i| src.plays?(e, cycle, i) }.map(&:first)
            played, share = Clip.bare(played, fx)
            Clip.bake_cycle(played, length, apply, bpm, bar_length, start: cycle * length, counters: counters, legato: share)
          }
          advance = Clip.cycle_advance(src, fx, count, length, apply, bpm, bar_length)
          # (clips of the same Ruby share their counts; a clip with more
          # than one generator would need a table per generator)
          single = @variations.count { |v| v.block.is_a?(Generative::Producer) } == 1
          share = count && single ? CycleCounters.share_key(src, :cycles, count.key, bar_length, length) : nil
          producer_map = ->(producer) {
            counts = first && !producer.steered? && CycleCounters.new(first, share: share) { |j, c| advance.(producer.events(j, length, 0r), j, c) }
            ->(events, cycle) {
              baked, after = bake.(events, cycle, counts ? counts.at(cycle) : first)
              counts&.record(cycle + 1, after)
              baked
            }
          }
          map_cycles(extra_cycles: extra, producer_map: producer_map) { |events, cycle| bake.(events, cycle, first)[0] }
        end
        private :bake_cycles

        # A looping clip (not a generator) played through +fx+ (as for
        # #bake) one cycle at a time as each cycle is made (a Variation),
        # for transforms with moving parameters (MIDI::Param: knobs, tempo
        # LFOs, cc, clips) that the baked clip transforms read per cycle:
        # `chords.loop.strum(3.bars.lfo.at(0.01..1))` strums each chord with
        # the LFO's value at its clip position (the timeline position for
        # timeline-aligned loops; see ClipParams), cycle after cycle, where
        # #bake would keep one cycle's reads, and for transforms that count
        # over the run (Transform#counters: `chords.loop.strum(30.ms,
        # :alternate)`), whose counts carry from cycle to cycle as for
        # #bake_cycles.  What a cycle's notes ring past its end plays over
        # the next cycle (up to one clip length).  As for #bake_cycles,
        # lengths in seconds are read at the tempo when the clip is made,
        # and what else the transform carries from note to note (an arp's
        # latch) starts fresh each cycle.  (Private: the transforms call
        # it.)
        def bake_varying(fx, name)
          apply = fx.respond_to?(:apply) ? fx.method(:apply) : fx
          raise ArgumentError, "#{self} doesn't loop (bake it instead)" unless @loop
          current = Sequence.current_transport
          bpm = current.bpm
          bar_length = current.bar_length
          length = @length
          probe = Transport.new(bpm: bpm, bar_length: bar_length)
          out = Clip.bake_probe(apply, length, probe)
          first = Clip.counters_of(out)
          count = first && CycleCount.for(out, probe)

          src = self
          bake = ->(events, cycle, counters) {
            played = events.each_with_index.select { |e, i| src.plays?(e, cycle, i) }.map(&:first)
            played, share = Clip.bare(played, fx)
            Clip.bake_cycle(played, length, apply, bpm, bar_length, start: cycle * length, counters: counters, legato: share)
          }
          advance = Clip.cycle_advance(src, fx, count, length, apply, bpm, bar_length)
          share = count ? CycleCounters.share_key(src, :varying, count.key, bar_length, length) : nil
          # (the events this variation gets in a cycle: the earlier
          # variations' result, unsorted, as #events_for passes it on)
          counts = first && CycleCounters.new(first, share: share) { |j, c|
            advance.(@variations.reduce(@events) { |evs, v| v.block.call(evs, j, src) }, j, c)
          }
          with_events(@events, variations: @variations + [Variation.new(name: name, block: ->(events, cycle, _clip) {
            baked, after = bake.(events, cycle, counts ? counts.at(cycle) : first)
            counts&.record(cycle + 1, after)
            baked.map { |e|
              # (a variation's notes may start up to one clip length past
              # its cycle)
              e.start < 2 * length ? e : nil
            }.compact
          })])
        end
        private :bake_varying

        # This clip (which doesn't loop) played through +fx+ (as for #bake) once,
        # its transforms continuing from +counters+: [the clip, the counters
        # after it] (see .bake_notes).
        def baked_once(fx, apply, transport, counters: nil)
          whole, share = Clip.bare(@events, fx)
          src = @variations.empty? && share != false ? with_events(whole) : self
          share = false if src.equal?(self)
          notes, _, after = Clip.bake_notes(src, apply, transport, counters: counters)
          events = notes.map { |start, length, value, velocity, slid| Event.new(start: start, length: length, value: value, velocity: velocity, slid: slid, legato: slid ? nil : share) }
          # (it ends where its last note's written length does)
          part = share == false && (l = @events.map(&:legato).uniq).length == 1 && l[0].is_a?(Rational) && l[0] < 1 ? l[0] : 1
          [Clip.new(events, length: [@length, *events.map { |e| e.start + e.length / part }].max, seed: @seed, performed: @performed), after]
        end
        private :baked_once

        # This clip (which doesn't loop) baked through +spec+, an `:alternate`
        # strum, as #bake does.  With an odd number of chords the result
        # keeps the other stroke too, the same chords starting up, so that
        # #loop and #repeat go down, up, down instead of repeating the first
        # (the maintainer, 2026-12-26, of a loop of one chord: "alternate
        # strum is only going :down").
        def bake_alternating(spec)
          current = Sequence.current_transport
          transport = Transport.new(bpm: current.bpm, bar_length: current.bar_length)
          # (the other stroke takes no seed from the session: it draws nothing)
          other, after = MB::Sound.with_seed(0) {
            first = Clip.counters_of(Clip.bake_probe(spec.method(:apply), @length, transport))
            baked_once(spec, spec.method(:apply), transport, counters: first.map { |c| c && [*c[0..1], 1] })
          }
          bake(spec).tap { |c|
            next unless after.compact.first.last.even? # (from 1: an odd number of strokes)

            c.other_stroke = other
          }
        end
        private :bake_alternating

        # The clip #repeat and #loop play every second time (see
        # #bake_alternating), or nil.
        attr_accessor :other_stroke
        protected :other_stroke, :other_stroke=

        # This clip and its #other_stroke in turn, +count+ in all.
        def strokes_in_turn(count)
          (1...count).reduce(self) { |clip, i| clip | (i.odd? ? @other_stroke : self) }
        end
        private :strokes_in_turn

        # How a cycle cut from +src+ (#bake_cycles, #bake_varying) moves
        # its transforms' counters on (for CycleCounters): a Proc taking a
        # cycle's events (before +src+'s probabilities and conditions are
        # decided), the cycle, and its counters, and returning the counters
        # at its end, counted by +count+ (a CycleCount, or nil) where it
        # can, else baked (see CycleCounters.advance).
        def self.cycle_advance(src, fx, count, length, apply, bpm, bar_length)
          ->(events, cycle, counters) {
            played = events.each_with_index.select { |e, i| src.plays?(e, cycle, i) }.map(&:first)
            played, = bare(played, fx)
            start = cycle * length
            CycleCounters.advance(count, played, length, start, counters) {
              bake_cycle(played, length, apply, bpm, bar_length, start: start, counters: counters)[1]
            }
          }
        end

        # The transforms of +fx+ (as for #bake) applied to an empty clip
        # +length+ whole notes long at +transport+ (a MIDI::Stream), for
        # what they declare: their tail, their counters.
        def self.bake_probe(apply, length, transport)
          MIDI::Stream.for(apply.call(MIDI::Stream.new(MIDI::ClipSource.new(Clip.new([], length: length), transport: transport))))
        end

        # True if +fx+ (a transform or Spec, as for #bake) counts over a run
        # (Transform#counters), so a loop played through it bakes cycle by
        # cycle (#bake_varying) to carry the counts.
        def self.counting?(fx)
          apply = fx.respond_to?(:apply) ? fx.method(:apply) : fx
          !counters_of(bake_probe(apply, 1r, Transport.new(bpm: Sequence.current_transport.bpm))).nil?
        end

        # The transforms of +stream+ (a MIDI::Stream), in graph order.
        def self.bake_transforms(stream)
          [stream, *stream.graph].grep(MIDI::Transform).uniq
        end
        private_class_method :bake_transforms

        # The counters (Transform#counters) of +stream+'s transforms, in
        # graph order (a frozen Array, nil entries for those counting
        # nothing), or nil when none counts anything.
        def self.counters_of(stream)
          list = bake_transforms(stream).map(&:counters)
          list.any? ? list.freeze : nil
        end

        # True if any of +args+ or +kwargs+' values is a moving parameter
        # (MIDI::Param.param?; see #bake_varying).
        def self.param_arguments?(args, kwargs)
          args.any? { |a| MIDI::Param.param?(a) } || kwargs.each_value.any? { |v| MIDI::Param.param?(v) }
        end

        # The Events of one generated cycle (+events+, starts relative to
        # the cycle, +length+ whole notes long) played through +apply+ at
        # +bpm+, the transforms' timeline at +start+ (the cycle's clip
        # position) where the cycle starts (see #bake_cycles), the
        # transforms continuing from +counters+ (see .bake_notes), the notes
        # with the share +legato+ (.bare).  Returns
        # [events, counters at the cycle's end].
        def self.bake_cycle(events, length, apply, bpm, bar_length, start: 0r, counters: nil, legato: false)
          return [events, counters] if events.empty?
          lo = events.map(&:start).min
          shift = lo < 0 ? -lo : 0r
          clip = Clip.new(events.map { |e| e.with(start: e.start + shift, probability: nil, condition: nil) }, length: length + shift)
          notes, _, after = bake_notes(clip, apply, Transport.new(bpm: bpm, bar_length: bar_length), start: start - shift, counters: counters)
          [notes.map { |start, len, value, velocity, slid| Event.new(start: start - shift, length: len, value: value, velocity: velocity, slid: slid, legato: slid ? nil : legato) }, after]
        end

        # A non-looping clip of +total+ copies of this loop's cycles
        # 0...+cycles+ in loop order, copy +first+ holding cycle 0 (copies
        # before it hold the cycles leading up to it), with probabilities
        # and conditions decided for those cycles.  Used by #bake.
        def unrolled(cycles, first, total = cycles)
          events = (0...total).flat_map { |j|
            cycle = (j - first) % cycles
            events_for(cycle).each_with_index.select { |e, idx| plays?(e, cycle, idx) }.map { |e, _|
              e.with(start: MB::M.max(e.start + j * @length, 0r), probability: nil, condition: nil)
            }
          }
          Clip.new(events, length: @length * total, seed: @seed, performed: @performed)
        end
        protected :unrolled

        # Seconds per read of .bake_notes (CycleCount reads its cycles'
        # ends the same way).
        BAKE_READ = 1/4r

        # Plays +clip+ (not looping) through +apply+ at +transport+'s tempo
        # and returns [notes, tail]: notes as [start, length, value,
        # velocity, slid] in whole notes, and how far (whole notes) the output
        # ran past the clip's end.  The transforms' timeline is at +start+
        # (whole notes) where the clip starts, so params and grids read the
        # positions the notes have in the clip being baked (the clip source
        # itself plays from its start).  +counters+ (from .counters_of)
        # continues the transforms' counts from a cycle before; the third
        # result is their counters at the end (nil when none counts).
        # Used by #bake.
        def self.bake_notes(clip, apply, transport, start: 0r, counters: nil)
          wnps = transport.whole_notes_per_second
          stream = MIDI::Stream.new(MIDI::ClipSource.new(clip, transport: transport, follow_key: false)) # (the bake keeps the clip's key)
          out = apply.call(stream)
          out = MIDI::Stream.for(out)
          [out, *out.graph].grep(TimelineNode).uniq.each { |n|
            n.start_at(n.is_a?(MIDI::ClipSource) ? 0r : start, transport: transport)
          }
          transforms = bake_transforms(out)
          transforms.zip(counters) { |t, c| t.counters = c if c } if counters
          reader = out.reader

          step = BAKE_READ
          limit = TempoMap.seconds_for(clip.length, wnps) + 600
          t = 0r
          open = Hash.new { |h, k| h[k] = [] }
          notes = []
          last = 0r
          until reader.ended? || t > limit
            reader.next(step).each do |e|
              last = e.time if e.note?
              case e.type
              when :note_on then open[[e.channel, e.note]] << e
              when :note_off
                on = open[[e.channel, e.note]].shift
                notes << [TempoMap.whole_notes_for(on.time, wnps), TempoMap.whole_notes_for(e.time - on.time, wnps), on.note, on.velocity, on.slid] if on
              end
            end
            t += step
          end
          open.each_value { |list| list.each { |on| notes << [TempoMap.whole_notes_for(on.time, wnps), TempoMap.whole_notes_for(last - on.time, wnps), on.note, on.velocity, on.slid] } }

          after = transforms.map(&:counters)
          [slides_back(notes.sort_by.with_index { |n, i| [n[0], i] }), MB::M.max(TempoMap.whole_notes_for(last, wnps) - clip.length, 0r), (after.freeze if after.any?)]
        end

        # +notes+ of .bake_notes with the mark of a slide where a clip has it,
        # on the note it leads from: the last that sounds as one that a slide
        # led to (MIDI::Event#slid?) starts.
        def self.slides_back(notes)
          to = notes.each_index.select { |i| notes[i][4] }
          return notes if to.empty?

          from = to.filter_map { |i| (0...i).reverse_each.find { |j| notes[j][0] < notes[i][0] && notes[j][0] + notes[j][1] >= notes[i][0] } }
          notes.each_with_index.map { |n, i| [*n[0, 4], from.include?(i) ? true : nil] }
        end
        private_class_method :slides_back

        DERIVATIONS_FEEL = [:humanize, :quantize, :swing, :chance, :maybe, :every, :bake].freeze
        track_derivations(*DERIVATIONS_FEEL)
      end
    end
  end
end

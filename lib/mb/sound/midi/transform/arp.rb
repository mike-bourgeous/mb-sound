module MB
  module Sound
    module MIDI
      class Transform
        # An arpeggiator: plays the held keys one at a time on a musical
        # grid (see Stream#arp).
        #
        # Clock (user decision 6, 2026-10-09): by default (+start: :grid+)
        # steps fall on the timeline grid (multiples of +rate+ from the
        # session timeline's start), so arpeggios stay in phase with clips
        # and bars and follow tempo changes and seeks; a key pressed between
        # steps waits for the next step (a quantized start, decision 7).
        # +start: :key+ starts the clock at the first key pressed while
        # nothing was held, Juno-style, then steps every +rate+ from there.
        # +start: :hybrid+ (user, 2026-10-10) plays the first step at once
        # when a key is pressed with nothing held, then locks the following
        # steps to the grid: the next one is the first grid step at least
        # half a step after the key (so the first note lasts 0.5 to 1.5
        # steps, never a flam against the grid).  A key pressed exactly on
        # a grid step plays the same as +start: :grid+.
        #
        # Pattern: the held notes (sorted by pitch, or in the order played
        # for :played), copied +octaves+ times, each copy moved by +step+
        # (an octave by default; scale degrees or an Interval), read in the
        # order of +mode+.  The position in the pattern keeps counting as
        # keys are added or released, and starts over when a key is pressed
        # with nothing held.  +steps:+ adds a pitch offset per step (an
        # Array cycled, in degrees of +scale:+ or Intervals), e.g. [0, 0, 12, 7].
        #
        # Rhythm: +rate+ is one step length, or an Array of them cycled per
        # step (ux-friction-10, the maintainer's comment on
        # `.arp(:updown, [1.n4, 1.n8])`: "Would be nice to have duration
        # sequences for the arpeggiator"), as an echo's Array of gaps.  The
        # list repeats on the grid from bar 1 (or from the first key with
        # +start: :key+): `[1.n4, 1.n8]` plays steps on 0, 1/4, 3/8, 5/8,
        # 3/4, ... of a whole note, each lasting its own duration (its
        # +gate+ a fraction of it).  A list sets its own rhythm, so it
        # takes no +swing:+.
        #
        # Notes last +gate+ of a step (1 is legato, more overlaps).
        # Velocity is the key's (+velocity: nil+), a number, or an Array of
        # factors cycled per step (accents).  +swing:+ (0.5 straight, 0.66
        # triplet feel) delays every other step.  +latch: true+ keeps
        # playing the last keys after they are released, until a key is
        # pressed with nothing held.  When the input ends, the arp stops
        # (latched notes included), so renders end.
        #
        # Input notes are consumed (only arpeggiated notes go out); other
        # events pass through.  Output notes go through the Scheduled ledger
        # (+:overlap+, +:jump+).
        class Arp < Scheduled
          include Seeded
          # (random steps are drawn per note, upstream of the voices)
          node_traits random: :events

          # Arpeggio modes (see Stream#arp).
          MODES = [
            :up, :down, :updown, :downup, :up_down, :down_up, :played, :random,
            :converge, :diverge, :pinky, :thumb, :chord,
          ].freeze

          # Clock starts (see the class description).
          STARTS = [:grid, :key, :hybrid].freeze

          # The step length in whole notes (the longest of a list of them;
          # see #rates).
          attr_reader :rate

          # The step lengths in whole notes cycled per step (a frozen Array),
          # or nil for one rate.
          attr_reader :rates

          # The mode (see MODES).
          attr_reader :mode

          def initialize(parent, mode = :up, rate = 16, octaves: 1, step: 12, gate: 0.5, velocity: nil,
            swing: 0.5, latch: false, start: :grid, steps: nil, scale: nil, root: nil, seed: nil, **options)
            super(parent, **options)

            raise ArgumentError, "Arp mode must be one of #{MODES.map(&:inspect).join(', ')} (got #{mode.inspect})" unless MODES.include?(mode)
            raise ArgumentError, "Arp start must be one of #{STARTS.map(&:inspect).join(', ')} (got #{start.inspect})" unless STARTS.include?(start)
            raise ArgumentError, "Arp octaves must be a positive Integer (got #{octaves.inspect})" unless octaves.is_a?(Integer) && octaves > 0
            raise ArgumentError, "Arp gate must be positive (got #{gate.inspect})" unless gate.is_a?(Numeric) && gate > 0
            raise ArgumentError, "Arp swing must be from 0 to 1 (exclusive; got #{swing.inspect})" unless swing.is_a?(Numeric) && swing > 0 && swing < 1

            @mode = mode
            @rates = rate.is_a?(Array) ? Arp.rate_list(rate) : nil
            raise ArgumentError, "Arp swing goes with one rate; a list of durations (#{Arp.list_label(rate)}) sets its own rhythm" if @rates && swing != 0.5
            @rate_param = !@rates && Param.param?(rate) ? Param.wrap(rate, 'Arp rate') : nil
            @rate = if @rates then @rates.max
                    elsif @rate_param then 1/16r # (a param: read at each step)
                    else Sequence::Duration.whole_notes(rate)
                    end
            if @rates
              # (where each step of the list starts within one cycle of it)
              @cycle = @rates.sum
              @starts = @rates.each_with_object([0r]) { |r, list| list << list.last + r }[0...-1].freeze
            end
            @rate_label = if @rates then Arp.list_label(rate)
                          elsif rate.is_a?(Integer) then "n#{rate}"
                          else Param.label(rate)
                          end
            @scale = Scale[scale, root]
            @octave_step = Steps.new(step, scale: @scale)
            @octaves = octaves
            @gate = Sequence::Duration.rational(gate)
            @velocity = velocity
            @swing = Sequence::Duration.rational(swing)
            @latch = latch
            @start = start
            @offsets = steps && Array(steps).map { |s| Steps.new(s, scale: @scale) }
            raise ArgumentError, 'Arp steps: needs at least one offset' if @offsets && @offsets.empty?
            setup_seed(seed)
            source = parent.source if parent.is_a?(Stream)
            while source.is_a?(Transform)
              source.exact_times! if source.is_a?(NoteMap)
              source = source.parent.is_a?(Stream) ? source.parent.source : nil
            end

            @held = []      # [event] for keys down, in the order pressed
            @latched = []   # [event] still playing after release (latch)
            @index = 0      # steps played since the pattern started
            @origin = nil   # timeline position of step 0 (start: :key)
            @next_step = nil # the next step's timeline position, or nil when idle
            @catching_up = false # (#catch_up)
            @immediate = nil # an off-grid first step's position (start: :hybrid)

            parts = [mode.inspect, @rate_label]
            parts << "octaves: #{octaves}" if octaves != 1
            parts << "gate: #{gate}" if gate != 0.5
            parts << "swing: #{swing}" if swing != 0.5
            parts << 'latch: true' if latch
            parts << "start: #{start.inspect}" if start != :grid
            parts << "steps: #{Array(steps).map(&:to_s).join(', ')}" if steps
            parts << "scale: #{@scale}" unless @scale.chromatic?
            @node_type_name = "arp(#{parts.join(', ')})"
          end

          # The notes the arpeggiator is playing from (held or latched), in
          # pattern order before octaves (see the class description).
          def notes
            base_notes.map(&:note)
          end

          def ended?
            super && @held.empty?
          end

          # The seed and draws of a :random arp (see Transform#counters), so
          # one baked cycle by cycle draws new steps over the whole run
          # instead of the same steps every cycle; nil for the other modes
          # (their step count starts over with each new chord anyway).
          def counters
            super if @mode == :random
          end

          # What a cycle's count (#count_cycle) depends on besides its notes,
          # for sharing counts between clips (Sequence::Clip::CycleCounters;
          # the seed isn't part of it: how many steps draw doesn't depend on
          # what they draw), or nil when this arp's counts aren't shared.
          def count_key
            return nil unless @mode == :random && countable?
            octave = @octaves > 1 ? [@octave_step.degrees, @octave_step.semitones, @scale.to_s] : nil
            [:arp, @rate, @rates, @swing, @octaves, octave].freeze
          end

          # The counters at the end of one cycle of a bake cut into cycles
          # (Sequence::Clip::CycleCounters), counted without playing the
          # cycle: one draw per step of a :random arp that has notes to
          # play, as #process and #play_step draw them.  +edges+ are the
          # cycle's note edges in time order, [stream time, :on or :off,
          # note, channel], an :off before an :on at the same time (but for
          # a note of no length), as the clip source reads them; the input ends at the end of the read
          # (+read+ seconds each) at stream time +ends+, where held keys
          # are let go, and later edges come only in reads made while notes
          # played before are still to end (a bake reads until its output
          # is over); +start+ is the timeline position at stream time 0, at
          # +wnps+ whole notes per second.  Returns nil for the settings
          # this doesn't count (a latch, a key or hybrid start, a moving
          # rate, steps: offsets with notes after the input's end): the
          # cycle is played instead.
          def count_cycle(counters, edges, ends:, read:, start:, wnps:)
            return nil unless @mode == :random && countable?
            late = edges.any? { |time, type| type == :on && time >= ends }
            # (whether a late step keeps the reads going depends on the note
            # it draws when an offset can move that note out of range)
            return nil if late && @offsets

            seed, draws = counters
            shifts = Array.new(@octaves) { |o| @octave_step * o }
            idx, draws, last_off = count_span(edges, 0, ends, draws, nil, shifts, start, wnps)
            # After the input's end: one read at a time while a note played
            # still has its note-off queued at or after the read's start
            from = ends
            while late && last_off && last_off >= from && idx < edges.length
              to = from + read
              idx += 1 while idx < edges.length && edges[idx][0] < from
              idx, draws, last_off = count_span(edges, idx, to, draws, last_off, shifts, start, wnps)
              from = to
            end

            [seed, draws].freeze
          end

          # Counts the steps of the next read, all but the last (Transform#catch_up).
          def catch_up
            @catching_up = true
            super
          end

          private

          # True if #count_cycle can count this arp's cycles (a grid start,
          # no latch, a fixed rate or rate list).
          def countable?
            @start == :grid && !@latch && !@rate_param
          end

          # The edges of +edges+ from +idx+ before stream time +bound+ (one
          # span of reads: the input until its end, or a read after it),
          # taken with the steps before +bound+ as #process takes them, held
          # keys starting empty: returns [the next edge's index, +draws+
          # plus the steps' draws, the latest note-off queued (+last_off+
          # or later)] (see #count_cycle).
          def count_span(edges, idx, bound, draws, last_off, shifts, start, wnps)
            held = [] # [note, channel]
            step = nil # the next step's timeline position, nil while nothing is held
            n = edges.length
            loop do
              time = idx < n && edges[idx][0] < bound ? edges[idx][0] : nil
              if step
                at = Sequence::TempoMap.seconds_for(swung(step) - start, wnps)
                # Input events up to (and at) the step come first
                if time.nil? || time > at
                  if at < bound
                    following = @rates ? list_step_after(step) : step + @rate
                    # (#play_step draws only when its pattern has notes; its
                    # note ends a gate of the way to the next step)
                    if held.any? { |note, _| shifts.any? { |s| pattern_note?(Transpose.whole(s.apply(note))) } }
                      draws += 1
                      length = Sequence::TempoMap.seconds_for(swung(following) - start, wnps) - at
                      length = Sequence::TempoMap.seconds_for(@rate, wnps) if length <= 0
                      off = at + length * @gate
                      last_off = off if last_off.nil? || off > last_off
                    end
                    step = following
                    next
                  end
                  break if time.nil?
                end
              elsif time.nil?
                break
              end
              step = count_input(edges[idx], held, step, start, wnps)
              idx += 1
            end
            [idx, draws, last_off]
          end

          # One input edge for #count_cycle, taken as #input takes a note:
          # returns the next step's position.
          def count_input(edge, held, step, start, wnps)
            time, type, note, channel = edge
            if type == :on
              if held.empty?
                now = start + Sequence::TempoMap.whole_notes_for(time, wnps)
                step = @rates ? list_step_from(now) : (now / @rate).ceil * @rate
              end
              held.reject! { |k, c| c == channel && k == note }
              held << [note, channel]
            else
              i = held.index { |k, c| c == channel && k == note }
              held.delete_at(i) if i
              step = nil if held.empty?
            end
            step
          end

          def tail_seconds
            transport.seconds_of(@rate * (@gate + 1))
          end

          # The step length (whole notes) at timeline position +wn+: the
          # rate given, or a rate param's value read there (each step reads
          # it once, at its own position; see MIDI::Param).
          def rate_at(wn)
            return @rate unless @rate_param
            @rate = Arp.rate_of(ValueSource.value_at(@rate_param, wn, transport: transport, stream: @reading))
          end

          # A list of step lengths (Arp's +rate+ as an Array) as frozen
          # whole notes: Integer note divisions, Durations, or Rationals.
          def self.rate_list(list)
            raise ArgumentError, 'An arp rate list needs at least one duration' if list.empty?
            list.map { |r|
              if r.is_a?(Array) || Param.param?(r)
                raise ArgumentError, "An arp rate list holds durations (1.n8, 16, 1/8r), not #{r.is_a?(Array) ? 'lists' : 'moving values'} (got #{list_label(list)})"
              end
              w = Sequence::Duration.whole_notes(r)
              raise ArgumentError, "Arp durations must be positive (got #{list_label(list)})" unless w > 0
              w
            }.freeze
          end

          # +list+ as written, for labels and messages: `[n4, n8]`.
          def self.list_label(list)
            "[#{list.map { |r| r.is_a?(Integer) ? "n#{r}" : Param.label(r) }.join(', ')}]"
          rescue StandardError
            list.inspect
          end

          # A rate param's value as whole notes: Integers and Floats of 1 or
          # more are note divisions (16 = a 16th; Floats rounded), Durations
          # and smaller numbers whole notes.
          def self.rate_of(v)
            case v
            when Sequence::Duration then v.check_length('An arp rate').whole_notes
            when Integer then Rational(1, MB::M.max(v, 1))
            when Float then v >= 1 ? Rational(1, v.round) : Sequence::Duration.rational(MB::M.max(v, 1 / 128.0))
            when Rational then v >= 1 ? Rational(1, v.round) : v
            else Sequence::Duration.whole_notes(v)
            end
          end

          def process(events, from, to)
            if @catching_up && counts?
              @catching_up = false
              window = stream_time_at(timeline_at(to) - @rate * PAST_STEPS)
              return process(count_steps(events, window), window, to) if window > from
            end

            idx = 0
            loop do
              step = next_step(from)
              if step && step[1] < to
                # Input events up to (and at) the step come first
                while idx < events.length && events[idx].time <= step[1]
                  input(events[idx])
                  idx += 1
                end

                # They may have stopped or restarted the clock
                if next_step(from) == step
                  play_step(*step)
                  @next_step = step[0] == @immediate ? hybrid_next(step[0]) : (@rates ? list_step_after(step[0]) : step[0] + rate_at(step[0]))
                  @immediate = nil if step[0] == @immediate
                end
              else
                break if idx >= events.length
                input(events[idx])
                idx += 1
              end
            end

            if @input.ended?
              @held.clear
              @latched.clear
              @next_step = nil
            end
          end

          # [timeline position, stream time] of the next step, or nil if
          # nothing is playing.
          def next_step(from)
            wn = next_step_at(from)
            wn && [wn, stream_time_at(swung(wn))]
          end

          # The timeline position of the next step at or after stream time
          # +from+, or nil if nothing is playing.
          def next_step_at(from)
            return nil if base_notes.empty?
            return @next_step if @next_step

            now = timeline_at(from)
            return @next_step = list_step_from(now) if @rates

            rate = rate_at(now)
            @next_step = if @start == :key && @origin
                           @origin + ((now - @origin) / rate).ceil * rate
                         else
                           (now / rate).ceil * rate
                         end
          end

          # The first step of a rate list (see #rates) at or after timeline
          # position +wn+: the list repeats from the clock's origin (bar 1,
          # or the first key with start: :key).
          def list_step_from(wn)
            origin = @start == :key && @origin ? @origin : 0r
            base = origin + ((wn - origin) / @cycle).floor * @cycle
            @starts.each do |s|
              return base + s if base + s >= wn
            end
            base + @cycle
          end

          # The step of a rate list after the step at +wn+ (on the list's
          # grid).
          def list_step_after(wn)
            origin = @start == :key && @origin ? @origin : 0r
            base = origin + ((wn - origin) / @cycle).floor * @cycle
            i = @starts.rindex { |s| base + s <= wn } || 0
            base + (i + 1 < @starts.length ? @starts[i + 1] : @cycle)
          end

          # The step after the step at +step_wn+: the next grid step (a rate
          # list's next step, or one rate later), or for an off-grid first
          # step (start: :hybrid) the grid step at least half a step later.
          def following_step(step_wn)
            return hybrid_next(step_wn) if step_wn == @immediate
            return list_step_after(step_wn) if @rates
            step_wn + (@rate_param ? rate_at(step_wn) : @rate)
          end

          # Every other step is late by the swing (0.5 = straight).
          def swung(step_wn)
            return step_wn if @swing == 1/2r || step_wn == @immediate
            phase = @start == :key && @origin ? step_wn - @origin : step_wn
            ((phase / @rate).round.odd?) ? step_wn + (@swing - 1/2r) * 2 * @rate : step_wn
          end

          def input(e)
            case e.type
            when :note_on
              if @held.empty?
                # A new phrase: forget latched keys, start the pattern over
                @latched.clear
                @index = 0
                now = timeline_at(e.time)
                rate_at(now) if @rate_param
                if @start == :key
                  @origin = now
                  @next_step = now
                elsif @start == :hybrid
                  @next_step = now
                  on_grid = @rates ? list_step_from(now) == now : now % @rate == 0
                  @immediate = on_grid ? nil : now
                else
                  @next_step = @rates ? list_step_from(now) : (now / @rate).ceil * @rate
                end
              end
              @held.reject! { |h| h.channel == e.channel && h.note == e.note }
              @held << e

            when :note_off
              idx = @held.index { |h| h.channel == e.channel && h.note == e.note }
              if idx
                released = @held.delete_at(idx)
                if @latch
                  @latched.reject! { |h| h.channel == released.channel && h.note == released.note }
                  @latched << released
                end
              end
              @latched = [] if !@latch
              @next_step = nil if base_notes.empty?

            when :poly_pressure
              # consumed with the notes

            else
              @reading.observe(e) if e.type == :cc
              schedule(e)
            end
          end

          # Held keys, or latched keys once all are released.
          def base_notes
            return @held unless @held.empty?
            @latched
          end

          # The pattern for this step: an Array of [note, velocity, channel].
          def pattern
            keys = base_notes
            keys = keys.sort_by.with_index { |e, i| [e.note.to_f, i] } unless @mode == :played

            list = []
            @octaves.times do |o|
              shift = @octave_step * o
              keys.each do |k|
                n = Transpose.whole(shift.apply(k.note))
                list << [n, k.velocity, k.channel] if pattern_note?(n)
              end
            end
            list
          end

          # True if +n+ (a note of the pattern, moved by its octave) stays
          # in the pattern: numbers out of the MIDI range drop out.
          def pattern_note?(n)
            !(n.is_a?(Numeric) && !n.between?(0, 127))
          end

          def order(list)
            n = list.length
            case @mode
            when :up, :played, :random, :chord then list
            when :down then list.reverse
            when :updown then n > 2 ? list + list[1...-1].reverse : list
            when :downup then n > 2 ? list.reverse + list[1...-1] : list.reverse
            when :up_down then list + list.reverse
            when :down_up then list.reverse + list
            when :converge then Array.new(n) { |i| i.even? ? list[i / 2] : list[n - 1 - i / 2] }
            when :diverge then Array.new(n) { |i| i.even? ? list[i / 2] : list[n - 1 - i / 2] }.reverse
            when :pinky then n > 1 ? list[0...-1].flat_map { |x| [x, list[-1]] } : list
            when :thumb then n > 1 ? list[1..].flat_map { |x| [list[0], x] } : list
            end
          end

          # Steps before a landing that #past plays: the ones that may still sound.
          PAST_STEPS = 4

          # (#past; a pad held for long has thousands of steps behind it, so all
          # but the last are counted, not played)
          def past_output(events, time)
            return super unless counts?

            window = stream_time_at(timeline_at(time) - @rate * PAST_STEPS)
            process(count_steps(events, window), window, time)
            out = []
            flush(time, out)
            out
          end

          # True if the steps of a stretch can be counted without playing them.
          def counts? = !(@rates || @rate_param || @immediate || @start == :hybrid)

          # Takes the input's +events+ up to stream time +window+, counting the
          # steps until there; returns the later events.
          def count_steps(events, window)
            early, late = events.partition { |e| e.time <= window }
            early.each { |e| input(e) }
            wn = timeline_at(window)
            if @next_step && @next_step < wn
              n = ((wn - @next_step) / @rate).ceil
              @index += n
              @next_step += n * @rate
            end
            late
          end

          def play_step(step_wn, step_time)
            list = order(pattern)
            return if list.empty?

            chosen = case @mode
                     when :chord then list
                     when :random then [list[next_random.rand(list.length)]]
                     else [list[@index % list.length]]
                     end

            offset = @offsets && @offsets[@index % @offsets.length]
            following = following_step(step_wn)
            length = (stream_time_at(swung(following)) - step_time)
            length = transport.seconds_of(@rate) if length <= 0
            off_time = step_time + length * @gate

            chosen.each do |note, velocity, channel|
              note = Transpose.whole(offset.apply(note)) if offset
              next if note.is_a?(Numeric) && !note.between?(0, 127)

              v = step_velocity(velocity)
              id = schedule_on(Event.note_on(note, v, channel: channel, time: step_time, length_hint: off_time - step_time))
              schedule_off(Event.note_off(note, channel: channel, time: off_time), id)
            end

            @index += 1
          end

          # The first grid step at least half a step after an immediate
          # first step at +wn+ (start: :hybrid; for a rate list, half the
          # step the key fell in).
          def hybrid_next(wn)
            return list_step_from(wn + (list_step_after(wn) - list_step_before(wn)) / 2) if @rates
            ((wn + @rate / 2) / @rate).ceil * @rate
          end

          # The step of a rate list at or before +wn+.
          def list_step_before(wn)
            origin = @start == :key && @origin ? @origin : 0r
            base = origin + ((wn - origin) / @cycle).floor * @cycle
            base + @starts[@starts.rindex { |s| base + s <= wn } || 0]
          end

          def step_velocity(played)
            v = case @velocity
                when nil then played
                when Array then played * @velocity[@index % @velocity.length]
                else @velocity
                end
            MB::M.clamp(v.to_f, 1 / 127.0, 1.0)
          end

          # A content jump: the source's note-offs release the keys (as
          # usual); a timeline jump re-phases the grid (computed from the
          # timeline at each step), and moves a key-started clock with the
          # jump.
          def timeline_jumped(time, old)
            @origin += time - old if @origin && old
            @next_step = nil
            @immediate = nil
          end

          def cut_state
            @held.clear
            @latched.clear
            @next_step = nil
            @immediate = nil
          end
        end
      end
    end
  end
end

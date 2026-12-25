module MB
  module Sound
    class Notes
      # The note number of the newest held note (like Notes::Number), gliding
      # from one note to the next in the pitch domain (note numbers, i.e.
      # log frequency) along a smoothstep curve of +time+ seconds (the same
      # shape as GraphNode#smooth), instead of stepping.  Made by
      # NotePitch#glide.
      #
      # When it glides:
      # - Notes that start while another is held (legato), and the return to
      #   an older held note when the newest is released, always glide.
      # - With +legato: false+ (default, "always" portamento), every note
      #   after the first glides from the previous pitch, even after a gap.
      #   With +legato: true+ (or +:overlap+) only legato notes glide: one
      #   that overlaps the last, or is marked MIDI::Event#legato?, as an
      #   allocator's mono lane sends it.
      #   With +legato: :touching+ so does a note that starts on the sample
      #   the last one ended, whichever event comes first, as notes written
      #   end to end do (the maintainer, 2026-12-24: "I'd make it an option
      #   per patch, or maybe even per oscillator").  Its envelopes start
      #   again as before.  On a polyphonic Synth's lane touching notes don't
      #   count: the last note there was another voice of the chord.
      # - A :glide event (MIDI::Event.glide, sent by an allocator to idle
      #   lanes for polyphonic glide) or CC 84 (portamento control) makes
      #   the next note-on glide from its note, legato or not.  It never
      #   changes a sounding note.
      # - The first note, and notes after content jumps (chased), jump,
      #   unless +from:+ gives a start pitch (a Pitch such as `440.hz` or
      #   A4, or a MIDI note number): the output holds it until the first
      #   note, which glides from there (e.g. the old portamento filters
      #   that started at the MIDI default of 440 Hz).  With +time+ 0 the
      #   first note jumps, so a filter after the glide does the gliding.
      #   An Interval (e.g. `-7.st`, `2.oct`) is relative instead: the first
      #   note glides from that far away from itself (unison swarms start
      #   their copies scattered this way; see Pitch#swarm).
      #
      # +overshoot+ (default 0) makes glides pass their target by that
      # fraction of the glide's distance (0.1 = 10%) late in the glide and
      # settle back onto it by the end, with zero slope at both ends (the
      # smoothstep plus a bump k × t³ × (1 - t)², with k found for the
      # overshoot; see .overshoot_k).
      #
      # +shape+ (default nil: the smoothstep above, unchanged) gives the
      # glide another curve from the tweening library (anything
      # MB::Sound::Curve.from takes: :squiggle, :elastic, :back, :bounce,
      # :steps, :s, a Curve, a Proc, ...).  With a named shape,
      # +overshoot+ and +cycles+ (when given) set that curve's options
      # (e.g. the squiggle's size and wiggles; see Curve); otherwise the
      # curve's defaults apply.
      #
      # A list of shapes (an Array that isn't a bezier's four numbers; see
      # MB::Sound::Curve.list) gives one curve per glide in turn, cycling:
      # the first note-on glides along the first, the next along the
      # second, and so on (tween-curves-1, 2026-11-04: tweens with a curve
      # per step, as ACID's envelope segments).  +overshoot+ and +cycles+
      # go to every name in the list.  A content jump from a clip
      # (MIDI::Source::Chase#index) picks the chased event's curve, so the
      # list follows a clip of one note per step wherever it is launched
      # or seeked; the note-ons after it take the curves after that one.
      #
      # +resume+ (false by default; true for tweens, see
      # Sequence::Clip#tween) makes the glide pick up where it would be
      # after a content jump (a Session launch or seek partway through a
      # clip): a chased note that the source knows the previous note of
      # (MIDI::Source::Chase#previous, from clips) glides from that note,
      # already Chase#elapsed into the glide, as if the clip had played up
      # to the jump.  Otherwise chased notes jump (see above).
      #
      # +time+ is seconds (a number or length), a graph node of seconds
      # (read on the note-on's sample), :length (each note's own length:
      # its MIDI::Event#length_hint, as clips give them; tweens with
      # uneven steps), or :gm: CC 5 (Notes#portamento_time,
      # 2 ms..5 s) with CC 65 (portamento on/off, off by default as in GM2)
      # deciding whether notes glide; CC 84 glides regardless of CC 65.
      class Glide < Number
        # How close (in samples) a resumed glide's note start may be to a
        # sample to count as on it (see #resume_position).
        RESUME_SNAP = 1e-6

        # The glide time as given (seconds, a node, or :gm).
        attr_reader :time

        # Which notes glide: false every one, :touching those that overlap or
        # touch the last, true those that overlap it (see the class
        # description).
        attr_reader :legato

        # +value+ of +legato:+ as #legato has it (:overlap is true).  Raises
        # ArgumentError for another.
        def self.legato(value)
          case value
          when nil, false then false
          when true, :overlap then true
          when :touching then :touching
          else raise ArgumentError, "Glide legato: is false (every note glides), :touching, or true (only overlapping notes); got #{value.inspect}"
          end
        end

        # The start pitch as given (see the class description), or nil.
        attr_reader :from

        # The overshoot fraction (see the class description).
        attr_reader :overshoot

        # The glide's MB::Sound::Curve, or nil for the default smoothstep
        # (see the class description); with a list of shapes, the current
        # glide's.
        attr_reader :curve

        # The list of curves glides take in turn (see the class
        # description), or nil.
        attr_reader :curves

        # Returns the bump scale k for which the glide curve
        # t²(3 - 2t) + k t³(1 - t)² peaks at 1 + +overshoot+ (found by
        # bisection; 0 for no overshoot).  The bump only passes the target
        # once k > 3, so tiny overshoots still need k near 3.
        def self.overshoot_k(overshoot)
          MB::Sound::Curve.back_k(overshoot)
        end

        # Declared parameters (live knobs M1a; GraphNode::Declared): the
        # glide time in seconds (nil for :gm and :length glides: no cell).
        include GraphNode::Declared
        param :time, -> { (0.0.seconds..2.0.seconds).at(0.05.seconds) }, role: :time, place: { glide: 0, nil => nil }, clamp: false,
          description: 'Glide time between notes',
          read: -> { @time_node || @seconds },
          write: ->(n) {
            @time = n
            @seconds = nil
            @time_held = nil
            @time_node = n.get_sampler
          }
        param :overshoot, -> { (0.0..1.0).at(0.0) }, role: :shape, off: 0.0, deliver: true, description: 'How far past the note a glide goes before it settles',
          read: -> { @curve.nil? ? @overshoot : nil }, write: ->(v) { @overshoot = v.to_f; @overshoot_k = Glide.overshoot_k(@overshoot) }
        option :legato, [false, true, :touching], role: :time, tier: :note, description: 'Which notes glide: false every one, :touching those that touch or overlap the last, true only those that overlap it', write: ->(v) { @legato = v }
        # (a curve's tables are built for its size and wiggles)
        option :shape, -> { MB::Sound::Curve::NAMES.keys }, role: :shape, tier: :swap, description: 'The curve a glide follows', read: -> { nil }
        exempt :cycles, "goes with the shape's tables: a swap once shape is"
        exempt :from, 'where the first note comes from: used up by it'
        exempt :resume, :marks, 'how the library wires it, not a setting'
        settings :@time, :@seconds, :@gm, :@lengths, :@overshoot, :@overshoot_k, :@resume, :@from, :@from_number

        def initialize(stream, time:, legato: false, from: nil, overshoot: nil, shape: nil, cycles: nil, resume: false, notes: nil, sample_rate: 48000, marks: false)
          super(stream, notes: notes, sample_rate: sample_rate, marks: marks)

          @resume = !!resume
          @glide_bufs = nil # (reused by #fill; dropouts-2)

          @curve = nil
          @curves = nil
          @next_curve = 0
          if MB::Sound::Curve.list?(shape)
            @curves = MB::Sound::Curve.list(shape, overshoot: overshoot, cycles: cycles)
            @curve = @curves[0]
            @overshoot = 0.0
            @overshoot_k = 0.0
          elsif shape.nil?
            raise ArgumentError, 'Glide cycles need a shape (e.g. shape: :squiggle)' unless cycles.nil?
            overshoot ||= 0
            raise ArgumentError, "Glide overshoot must be a number from 0 to 1 (got #{overshoot.inspect})" unless overshoot.is_a?(Numeric) && (0..1).cover?(overshoot)
            @overshoot = overshoot.to_f
            @overshoot_k = Glide.overshoot_k(@overshoot)
          else
            options = { overshoot: overshoot, cycles: cycles }.compact
            @curve = shape.is_a?(Symbol) || shape.is_a?(String) ? MB::Sound::Curve.named(shape, **options) : MB::Sound::Curve.from(shape)
            if !options.empty? && !(shape.is_a?(Symbol) || shape.is_a?(String))
              raise ArgumentError, "Glide overshoot and cycles go with a shape name, not a #{shape.class} (give them to the curve)"
            end
            @overshoot = @curve.options[:overshoot].to_f
            @overshoot_k = 0.0
          end

          @time = time
          @legato = Glide.legato(legato)
          @ended_at = nil # (when the last note ended with none held)
          @gm = time == :gm
          @lengths = time == :length
          @hint_seconds = nil
          @time_node = nil
          @gm_time = nil
          @gm_raw = nil
          @gm_on = nil
          @seconds = nil

          case time
          when :gm
            @gm_time = GM_CONTROLS[:portamento_time]
            @gm_raw = @gm_time.default
            @gm_on = false
          when :length
            # (each note's MIDI::Event#length_hint: see glide_samples)
          when Numeric, Length
            @seconds = Length.seconds(time, sample_rate: @sample_rate).to_f
          else
            raise ArgumentError, "Glide time must be seconds, a length, a node, :length, or :gm (got #{time.inspect})" unless time.respond_to?(:sample)
            @time_node = time.get_sampler
          end

          @from = from
          @from_note = nil
          @from_offset = nil
          @from_number = nil # (+from+ as a note number, for #resume_start)
          if from.is_a?(Interval)
            @from_offset = from.to_semitones.to_f
          elsif !from.nil?
            raise ArgumentError, "Glide start must be a Pitch, a note number, or an Interval (got #{from.inspect})" unless from.is_a?(Numeric) || from.is_a?(MB::Sound::Pitch)
            @number = @from_note = @from_number = number_of(from)
          end

          @value = @number
          @gliding = false
          @had_note = false
          @time_buf = nil
          @time_held = nil
          @segment_start = nil
          @position = nil
          @start = nil
          @length = nil
          @node_type_name = "Notes Glide#{' (legato)' if @legato}#{" #{@curves ? @curves.join(', ') : @curve}" if @curve}"
        end

        # True for one that finds its place in a glide from its clip's place
        # (a tween's).
        def resumes? = @resume

        # True if this glide starts where glide +other+ does, and takes as long.
        def starts_as?(other)
          %i[@from_number @seconds].all? { |iv| instance_variable_get(iv) == other.instance_variable_get(iv) }
        end

        # The current output note number.
        def value
          @value
        end

        def sample(count)
          if @time_node
            n = count.round
            @time_buf = @time_node.sample(n)
            return nil if @time_buf.nil?

            # (a knob or Constant holding for the buffer: its number, as the
            # number written in its place; planned, Region#gather's)
            @time_held = @time_buf.length >= n ? GraphNode::Held.exact_value(@time_node) : nil
          end
          super
        end

        def sources
          @time_node ? { stream: @stream, time: @time_node } : super
        end

        # Keeps the place in a glide in progress.
        def sample_rate=(rate)
          old = @sample_rate
          super
          if @gliding && old != @sample_rate
            @position = (@position * @sample_rate / old).round
            @length = (@length * @sample_rate / old).round
          end
          self
        end

        private

        def render(buf, items)
          @segment_start = 0
          super
        end

        def fill(buf, from, to)
          @segment_start = to
          unless @gliding
            buf[from...to] = @number
            @value = @number
            return
          end

          # The same operations as t * t * (3 - 2 * t) * (number - start) +
          # start, in place to save allocations (glides are often long, and
          # unison swarms run one per copy)
          # (in reused DFloats: the same products and sums; dropouts-2)
          n = to - from
          t, shaped, sq, bump = glide_bufs(n)
          t.seq(@position + 1)
          t.inplace / @length
          t.inplace.clip(0.0, 1.0)
          return fill_curve(buf, from, to, t) if @curve

          shaped[0..] = t unless MB::Sound::Kernels.copy(shaped, t)
          shaped.inplace * -2
          shaped.inplace + 3
          sq[0..] = t unless MB::Sound::Kernels.copy(sq, t)
          sq.inplace * t
          shaped.inplace * sq
          if @overshoot_k != 0
            # + k t³ (1 - t)²
            bump[0..] = t unless MB::Sound::Kernels.copy(bump, t)
            bump.inplace * -1
            bump.inplace + 1
            bump.inplace * bump
            sq.inplace * t
            bump.inplace * sq
            bump.inplace * @overshoot_k
            shaped.inplace + bump
          end
          shaped.inplace * (@number - @start)
          shaped.inplace + @start
          buf[from...to] = shaped
          @position += n
          @value = buf[to - 1]
          @gliding = false if @position >= @length
        end

        # Four reused DFloats of +n+ samples for #fill: t, the shape, t
        # squared, and the overshoot bump.
        def glide_bufs(n)
          b = @glide_bufs
          b = @glide_bufs = Array.new(4) { Numo::DFloat.zeros(n) } if b.nil? || b[0].length != n
          b
        end

        # #fill for a glide with a curve (see the class description) at
        # positions +t+ (0..1).
        # The curve comes from its value table in C (Curve#lookup), as cheap
        # as the plain smoothstep for any curve.
        def fill_curve(buf, from, to, t)
          shaped = @curve.lookup(t)
          shaped.inplace * (@number - @start)
          shaped.inplace + @start
          buf[from...to] = shaped
          @position += to - from
          @value = buf[to - 1]
          @gliding = false if @position >= @length
        end

        # The output at the current position (see #fill).
        # Constant only while not gliding (see Node::Held#steady_level).
        def steady_level
          return nil if @gliding
          @value = @number
        end

        def current
          return @number unless @gliding

          t = MB::M.clamp(@position.to_f / @length, 0.0, 1.0)
          return @start + (@number - @start) * @curve.call(t) if @curve

          @start + (@number - @start) * (t * t * (3 - 2 * t) + @overshoot_k * t**3 * (1 - t)**2)
        end

        def note_on(event)
          target = marked_number(event)
          legato = @stack.length > 1 || event.legato? || (@legato == :touching && touches?(event) && !chord_lane?)
          from = @from_note
          @from_note = nil
          if @from_offset
            from ||= target + @from_offset
            @from_offset = nil
          end

          glide = from || (@had_note && enabled? && (legato || !@legato))
          @had_note = true
          @hint_seconds = hint_seconds(event) if @lengths
          return glide_to(target, from || current, glide) unless @curves

          # (where the glide in progress is, along its own curve, before
          # the next curve takes over: SessionFuzz seed 293, a note-on
          # between samples at 174 BPM came a sample before a :fast glide
          # ended, and read it along the next step's :hold, its start)
          start = from || current
          next_curve
          glide_to(target, start, glide)
        end

        def note_off(event)
          @ended_at = @stack.held? ? nil : event.time
        end

        # True if note-on +event+ is on the sample where the last note ended.
        # (An end after it on the same sample is an overlap already.)
        def touches?(event) = !@ended_at.nil? && ((event.time - @ended_at) * @sample_rate).abs < 1

        # True on a lane of a polyphonic Synth.
        def chord_lane? = @stream.respond_to?(:allocator) && !@stream.allocator.mono?

        def uncovered(entry)
          glide_to(marked_number(entry), current, enabled?)
        end

        def chase(event)
          @had_note = true
          @from_note = nil
          @from_offset = nil
          glide_to(marked_number(event), nil, false)
        end

        # A note starting right at a content jump (e.g. a tween's first
        # keyframe when its graph launches in a Session): its note-on comes
        # next and plays as the first note after the jump, so it jumps,
        # unless +from:+ still gives a start pitch (then it glides from
        # there, as when the clip plays without a jump).
        def chase_start(event)
          return chase(event) unless @from_note || @from_offset
          @had_note = false
        end

        # Applies a Source::Chase (see Node#chase_item): with a list of
        # curves, the chased event's index (Chase#index, from clips) picks
        # the curve first: the chased note's, or for a note starting right
        # at the jump, its note-on's (it follows).
        def chase_item(c)
          if @curves && c.index
            i = c.index % @curves.length
            if c.starts
              @next_curve = i
            else
              @curve = @curves[i]
              @next_curve = (i + 1) % @curves.length
            end
          end
          resume_item(c)
        end

        # Resumes the glide in progress at a content jump (see +resume:+ in
        # the class description), or chases as usual (Node#chase_item).
        def resume_item(c)
          start = resume_start(c)
          return c.starts ? chase_start(c.event) : chase(c.event) unless @resume && start && enabled?

          @from_offset = nil
          if c.starts
            # The note-on follows at the same time and glides from +start+
            @from_note = start
          else
            @from_note = nil
            @had_note = true
            # (:length: the whole note's, from its start: the time it has
            # played plus the length left)
            @hint_seconds = hint_seconds(c.event, c.elapsed)
            glide_to(marked_number(c.event), start, true)
            if @gliding
              @position = resume_position(c)
              @gliding = false if @position >= @length
            end
          end
        end

        # Where a resumed glide (Chase +c+) glides from: the previous note,
        # or +from:+ for the first note of a clip that doesn't loop (a
        # non-looping tween's first step, which glides from its first
        # keyframe; Chase#index 0 with no previous note).  Before
        # fix-bus-tween-1 that chase had no start, so it jumped to the
        # step's target: `tween([0, 1], 4.bars, loop: false)` seeked, or
        # woken in a bus chain, at bar 2 held 1 instead of 0.25.  Nil if
        # neither is known.
        def resume_start(c)
          if c.previous
            marked_number(c.previous)
          elsif c.index == 0
            @from_number
          end
        end

        def other(event)
          case event.type
          when :glide
            @from_note = number_of(event.note) if event.note
          when :cc
            case event.note
            when 84 then @from_note = event.raw.to_f
            when 5 then @gm_raw = event.raw if @gm
            when 65 then @gm_on = event.raw >= 64 if @gm
            when 121 then @gm_on = false if @gm # RP-15 resets portamento
            end
          end
        end

        # The samples a resumed glide (Chase +c+) has played on the chase's
        # sample: from the sample its note-on would have landed on (the
        # floor of its stream time, as #items places events) to the
        # chase's, so it ends on the same sample as a glide that played
        # from its note-on (tween-curves-1: SessionFuzz seed 293, 174 BPM,
        # a :hold step launched mid-step jumped a sample apart from the
        # uninterrupted run; the rounded elapsed time was off by one where
        # steps start between samples).
        # (Chase#elapsed comes from the tempo in Float seconds: the note's
        # start snaps to a sample within RESUME_SNAP of one, so 26400 plus
        # 4e-12 samples counts as 26400)
        def resume_position(c)
          chase = c.time.to_r * @sample_rate
          start = chase - c.elapsed.to_r * @sample_rate
          chase.floor - (start + RESUME_SNAP).floor
        end

        # With a list of curves: the curve of the glide starting now (a
        # note-on, or a chased note), counting on to the next.
        def next_curve
          @curve = @curves[@next_curve]
          @next_curve = (@next_curve + 1) % @curves.length
        end

        # True if notes glide at all (always, except :gm with CC 65 off).
        def enabled?
          !@gm || @gm_on
        end

        # The glide time in samples for a note starting now.
        def glide_samples
          seconds = if @gm
                      @gm_time.value(@gm_raw)
                    elsif @lengths
                      @hint_seconds || 0

                    elsif @time_node
                      @time_held || @time_buf[MB::M.min(@segment_start, @time_buf.length - 1)]
                    else
                      @seconds
                    end
          (seconds.to_f * @sample_rate).round
        end

        # For time: :length, the seconds of +event+'s length hint (a
        # Duration at the stream's tempo, or seconds; 0 without one) plus
        # +elapsed+ seconds.
        def hint_seconds(event, elapsed = 0)
          return nil unless @lengths
          hint = event.length_hint
          secs = case hint
                 when Sequence::Duration
                   src = @stream.source
                   tr = src.respond_to?(:transport) ? src.transport : Sequence.current_transport
                   tr.seconds_of(hint.whole_notes)
                 when Numeric then hint
                 else 0
                 end
          secs + elapsed.to_r
        end

        # Moves to note +target+, gliding from +start+ if +glide+ and the
        # glide time is at least two samples.
        def glide_to(target, start, glide)
          @number = target
          length = glide ? glide_samples : 0

          if length > 1 && start != target
            @start = start
            @length = length
            @position = 0
            @gliding = true
          else
            @gliding = false
          end
        end
      end
    end
  end
end

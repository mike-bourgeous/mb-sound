module MB
  module Sound
    module Sequence
      # How a clip without a recipe (a note edit's literal, a capture, a
      # Clip.new) can be written as `seq(...)` (clip-editor-2; the
      # maintainer's pick, 2026-12-12: "seq when possible"): its notes one
      # after another, each a note name with its marks and a length, rests
      # between them, so the printed clip reads like the seq it may have
      # started as.  Clips that don't fit print as events(...) with note
      # names (GraphNode::Recipe::RubyWriter).
      #
      # A clip fits when it is monophonic (each note ends by the next
      # one's start, or slides into it), its values are note numbers
      # (Integers 12..127, printed as names), its notes start at or after
      # 0 and end by its length, every step's length is one the seq DSL
      # writes (`.n8`, `.n8.d`, `.n8.dd`, `.n8.t`, another division, or
      # `.len(x)` on a 128th or 96th grid), its notes sound for one share of
      # their lengths (Event's +legato+), and it has no controller
      # lanes, performed velocities, or per-cycle variations.  The plan is
      # checked by building it: its events, length, looping, seed, and
      # alignment must equal the clip's.
      #
      #     SeqLiteral.plan(riff.edit(velocity: 0.9, notes: 2))
      #     # prints as seq(C3, E3, G3.n8.vel(0.9), B3, ...).n8.loop
      module SeqLiteral
        # A step of a plan: +step+ (a Seq::Step without a length, with its
        # marks; Rest for a rest) and +calls+ (the calls after it, e.g.
        # [[:n8], [:d], [:vel, 0.9]]; empty for a step of the default
        # length).
        Item = Data.define(:step, :calls)

        # A clip as seq(...): +items+, +default+ (the length call for
        # unset steps, [:n8], or nil), +vel+ (one velocity every note has,
        # `.vel(0.6)` after the default length, or nil), +legato+ (the
        # share of their lengths they sound for, `.legato(1)`, or nil for
        # Clip::LEGATO), +seed+, +loop+,
        # and +align+ (the loop's alignment when it isn't :timeline).
        Plan = Data.define(:items, :default, :vel, :legato, :seed, :loop, :align)

        # Note divisions tried first for a step's length (with .d, .t,
        # and .dd), before the other divisions.
        BASES = [1, 2, 4, 8, 16, 32, 64, 128].freeze

        # Lengths that aren't a division (or one dotted or triplet) print
        # as `.len(x)` when on one of these grids, else the clip prints as
        # events(...).
        LEN_GRIDS = [1/128r, 1/96r].freeze

        class << self
          # The Plan that writes +clip+ as seq(...), or nil if it doesn't
          # fit (see SeqLiteral).
          def plan(clip)
            return nil unless clip.is_a?(Clip)
            return nil unless clip.variations.empty? && !clip.controls? && !clip.performed?
            return nil if clip.events.empty? || clip.length <= 0
            return nil unless clip.looping? || clip.align == :timeline

            # (a tied note's last step: `T`, which the steps below don't write)
            return nil if clip.events.any? { |e| e.last || e.legato == false }
            shares = clip.events.reject(&:slid).map { |e| e.legato || 1 }.uniq
            return nil if shares.length > 1
            legato = shares[0] unless shares[0] == Clip::LEGATO
            steps = steps_of(clip) or return nil
            default = default_length(steps)
            # (one velocity for every note, not every note's own: `.vel(v)`
            # on the whole seq)
            vels = steps.reject { |st, _, _| st.equal?(MB::Sound::Rest) }.map { |st, _, v| v || st.velocity }.uniq
            all = vels.length == 1 && steps.any? { |_, _, v| v } ? vels[0] : nil
            steps = steps.map { |st, len, v| [st, len, all ? nil : v] } if all
            items = steps.map { |step, len, vel|
              calls = len == default && vel.nil? ? [] : length_calls(len).dup
              calls << [:vel, vel] if vel
              Item.new(step, calls.freeze)
            }
            p = Plan.new(items.freeze, default && length_calls(default)[0], all, legato, clip.seed, clip.looping?, clip.align == :timeline ? nil : clip.align)
            same?(build(p), clip) ? p : nil
          rescue ArgumentError
            nil
          end

          # The Seq +plan+ makes (the calls its text names, in order).
          def build(plan)
            GraphNode::Recipe.quietly {
              items = plan.items.map { |it| it.calls.reduce(it.step) { |o, (name, *args)| o.public_send(name, *args) } }
              s = Seq.new(items, seed: plan.seed)
              s = s.public_send(*plan.default) if plan.default
              s = s.vel(plan.vel) if plan.vel
              s = s.legato(plan.legato) if plan.legato
              s = plan.align ? s.loop(align: plan.align) : s.loop if plan.loop
              s
            }
          end

          # The length calls for +len+ whole notes ([[:n8], [:d]], or
          # [[:len, 5/16r]]), or nil.
          def length_calls(len)
            return nil unless len.is_a?(Rational) || len.is_a?(Integer)
            len = len.to_r
            return nil unless len > 0
            BASES.each do |k|
              return [[:"n#{k}"]] if len == Rational(1, k)
            end
            [[Duration::DOTTED, :d], [Duration::TRIPLET, :t], [Duration::DOUBLE_DOTTED, :dd]].each do |f, m|
              BASES.each { |k| return [[:"n#{k}"], [m]] if len == Rational(1, k) * f }
            end
            Duration::DIVISIONS.each { |k| return [[:"n#{k}"]] if len == Rational(1, k) }
            return [[:len, len]] if LEN_GRIDS.any? { |g| (len / g).denominator == 1 }
            nil
          end

          private

          # [[step, length, velocity or nil], ...] for +clip+'s events, with
          # rests between notes, or nil if they aren't one note at a time.
          def steps_of(clip)
            evs = clip.events
            out = []
            t = 0r
            evs.each_with_index do |e, i|
              return nil unless Event.note_value?(e.value) && e.reverse.nil?
              return nil if e.start < t
              rest(out, e.start - t) or return nil if e.start > t
              nxt = i + 1 < evs.length ? evs[i + 1].start : clip.length
              gap = nxt - e.start
              return nil unless gap > 0
              if e.slid
                # (`~C4`, a rest after it when it slides into one, else
                # the slide's overlap of the gap: C4.slide(3/2r))
                plain = e.length / Seq::SLIDE_LEGATO
                if plain <= gap && length_calls(plain)
                  slid = true
                  len = plain
                else
                  slid = e.length / gap
                  len = gap
                end
              else
                return nil if e.length > gap || e.length <= 0
                slid = nil
                len = e.length
              end
              length_calls(len) or return nil
              base = e.accented ? Clip::ACCENT_VELOCITY : Clip::DEFAULT_VELOCITY
              step = Seq::Step.new(value: e.value, velocity: base, probability: e.probability, accented: e.accented ? true : nil, slid: slid,
                                   condition: e.condition, fill_mark: e.fill_mark, pitch: e.pitch, flam: e.flam)
              out << [step, len, e.velocity == base ? nil : e.velocity]
              t = e.start + len
            end
            rest(out, clip.length - t) or return nil if clip.length > t
            out
          end

          # Adds a rest +len+ long to +out+ (nil if no length call writes it).
          def rest(out, len)
            return nil unless length_calls(len)
            out << [MB::Sound::Rest, len, nil]
          end

          # The length most steps have, if it is a plain division (n8), or
          # nil.  Ties go to the shorter.
          def default_length(steps)
            counts = steps.map { |_, len, _| len }.tally
            best = counts.select { |len, _| (c = length_calls(len)) && c.length == 1 && c[0][0] != :len }
                         .max_by { |len, n| [n, -len] }
            best&.first
          end

          # True if +built+ plays as +clip+ does.
          def same?(built, clip)
            built.events == clip.events && built.length == clip.length && built.looping? == clip.looping? &&
              built.seed == clip.seed && built.align == clip.align && built.variations.empty?
          end
        end
      end
    end
  end
end

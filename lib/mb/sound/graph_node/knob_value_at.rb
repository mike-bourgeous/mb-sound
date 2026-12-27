module MB
  module Sound
    module GraphNode
      class Knob
        # Knob#value_at (midi-consol-2): a knob as a MIDI::Param, read at
        # decision points (a transform's note-on, an arp step, a
        # generator's cycle start) instead of sampled per buffer.
        #
        # Rules (the Mac's G3 requirements, 2026-10-17):
        # - A position already rendered (in the span the Session is
        #   rendering, which it advances knobs for before players read) gives
        #   exactly the value rendered there.
        # - A future position gives the value as known at the call: the
        #   current value, or where a ramp in progress or a turn already
        #   queued (with a launch point) puts it at that position.  A follow
        #   (a knob following a node or another knob) is never extrapolated:
        #   while following, the answer is the latest value; a follow queued
        #   before the position answers the value before it starts.
        # - Except a follow of something the timeline position alone decides
        #   (a tempo LFO, constants, sums and products of them; Follow's
        #   +pure+): at any position from its start, rendered or ahead, the
        #   answer is the LFO's value at that position, exactly (not the
        #   sample on the frame before it, which for a square LFO flipping
        #   on a bar line that falls between samples is still the old value;
        #   beats-timing-1), but while it goes over to it for an `over:`.  Such answers aren't decisions: nothing to
        #   remember or log, since they never change.
        # - Answers for future positions are decisions: the knob remembers
        #   each one (asking again for the same position gives the same
        #   value, even after a later turn), and the Session logs them so a
        #   take replays the same decisions (see Session::Decisions).
        # - Side-effect free for the sound and callable from any thread: it
        #   takes the knob's own short lock and reads the Session's change
        #   queue without the render lock.
        #
        # Decision lead: a reader deciding +lead+ ahead of a position (a
        # generator computing cycle N + 1 while cycle N plays) sees turns
        # issued before it decides; a turn must be issued at least that far
        # before the position it should reach (design/notes/midi.md,
        # "Parameters that move").
        module ValueAt
          # How many decisions a knob remembers (oldest dropped first).
          DECISIONS = 4096

          # The knob's value at timeline position +pos+ (Rational whole
          # notes; now if nil) or at session frame +frame+ (see ValueAt).
          # +transport+ and +stream+ are the MIDI::Param protocol's (unused
          # here: a knob counts its Session's frames).
          def value_at(pos = nil, frame: nil, transport: nil, stream: nil)
            return @joined.value_at(pos, frame: frame) if @joined
            return now.value_at(pos, frame: frame) unless now.equal?(self)

            pos = pos&.to_r
            if @session && pos && (d = @session.replayed_decision(name, pos))
              return d
            end

            frame ||= frame_of_position(pos)
            snap = @lock.synchronize {
              if pos && frame && (seg = @segment).is_a?(Follow) && seg.pure && gone_over?(seg, frame) && @pending.none? { |p| p.start <= frame }
                # (a timeline-pure follow: its value at the position, unless
                # a turn queued in the Session lands before it)
                return pure_value(seg, pos) if frame < @next_frame || queued_segments(pos, frame).empty?
              end
              if frame && @span_frame && frame >= @span_frame && frame < @span_frame + @span_count
                out = @span_out
                return out.is_a?(Numo::NArray) ? out[frame - @span_frame].to_f : out.to_f
              end
              return @value if frame.nil? || frame < @next_frame

              memo = pos && @decisions&.[](pos)
              return memo if memo

              [@segment.dup, @pending.map(&:dup), @value, @next_frame]
            }

            value = known_value(frame, *snap, queued_segments(pos, frame))
            decide(pos, value) if pos && !MIDI::Param.peeking? # (peeks decide nothing)
            value
          end

          # A param picking one of +choices+ by where this knob is in its
          # range (MIDI::Param::Choice: equal zones with hysteresis), read at
          # decision points like any param.  Choices are anything:
          # lock styles, modes, numbers, note lengths.
          #
          #     knob :style, 0
          #     lock knob(:style).choose(:mash, :play, :along, :chord)
          #     riff.loop.stream.arp(:up, knob(:rate).choose(8, 16, 32))
          def choose(*choices)
            choices = choices[0] if choices.length == 1 && choices[0].is_a?(Array)
            @stepped = true # (gestures keep their steps; see Gesture.fit)
            MIDI::Param::Choice.new(self, choices)
          end

          # True once something reads this knob through #choose (its value
          # picks between steps): gesture lines keep the raw steps
          # (`curve: :step`) rather than fitting curves (Session#gesture_line).
          def stepped?
            @joined ? @joined.stepped? : !!@stepped
          end

          private

          # True if on +frame+ a follow says what its source is alone: from its
          # start (a note there reads where a plain turn goes, not the 5 ms on
          # the way), or from the end of an `over:`.
          def gone_over?(seg, frame)
            return frame >= seg.start && seg.glide.at(frame) >= 1 if seg.glide.is_a?(Sequence::BarMove)
            frame >= (seg.glide && seg.glide > (@spec.smooth.to_f * @sample_rate).round ? seg.start + seg.glide : seg.start)
          end

          # The value of timeline-pure follow +seg+ (see Follow) at timeline
          # position +pos+: the followed tree counted from the follow's
          # landing, limited to the range like rendered follows.
          def pure_value(seg, pos)
            v = MIDI::Param::Graph.eval(seg.pure, pos - seg.time).to_f
            @spec.clamp? ? v.clamp(@spec.range.begin.to_f, @spec.range.end.to_f) : v
          end

          # Remembers a decision for +pos+ (see ValueAt) and logs it in the
          # Session for takes.  Returns +value+.
          def decide(pos, value)
            @lock.synchronize {
              d = (@decisions ||= {})
              return d[pos] if d.key?(pos)
              d.shift while d.length >= DECISIONS
              d[pos] = value
            }
            @session&.log_decision(name, pos, value)
            value
          end

          # The session frame of timeline position +pos+ (nil outside a
          # Session or for nil): counted from the span being rendered, or
          # from the Session's next frame and the transport's position.
          def frame_of_position(pos)
            return nil if pos.nil? || @session.nil?

            span = Session.span
            if span && span.session.equal?(@session) && span.moving
              base_frame = span.frame
              base_pos = span.pos
              per_sample = span.per_sample.to_r
            else
              base_frame = @session.frame
              base_pos = @session.transport.position
              per_sample = @session.transport.whole_notes_per_frame(@sample_rate)
            end
            return base_frame if per_sample <= 0

            base_frame + Sequence::Transport.frame_at(pos, base_pos, per_sample)
          end

          # Segments for the turns of this knob queued in the Session up to
          # +pos+ (see Session::Knobs#queued_knob_segments), or none.
          def queued_segments(pos, frame)
            return [] unless @session && pos
            @session.queued_knob_segments(self, pos) { |time| frame_of_position(time) }
          end

          # The value at +frame+ from the segment playing now (+segment+,
          # with the value on the last rendered frame +value+), the knob's
          # pending segments, and +queued+ ones, without rendering anything.
          def known_value(frame, segment, pending, value, next_frame, queued)
            list = (pending + queued).reject { |s| s.start > frame }.sort_by.with_index { |s, i| [s.start, i] }
            # A later segment landing on the same frame replaces an earlier one
            list = list.reverse.uniq(&:start).reverse

            current = segment
            v = segment_value(segment, MB::M.max(next_frame - 1, segment.start), value, value)
            list.each do |seg|
              v = segment_value(current, seg.start - 1, v, value) if seg.start > next_frame
              current = seg
            end
            segment_value(current, frame, v, value)
          end

          # The value of segment +seg+ on frame +f+, given +before+ (the
          # value on the frame before it starts, or where it was) and
          # +latest+ (the last rendered value, for follows).
          def segment_value(seg, f, before, latest)
            case seg
            when Hold then seg.value
            when Ramp
              from = seg.from || before
              j = f - seg.start
              return from if j < 0
              t = seg.length.is_a?(Sequence::BarMove) ? seg.length.at(f + 1) : (j + 1).to_f / seg.length
              return seg.to if t >= 1
              return from if @spec.choices?

              c = seg.curve ? seg.curve.map([t])[0] : t
              @spec.scale.between(from, seg.to, c) # (the ramp's formula: Param::Scale#ramp_terms)
            when Follow
              # Never extrapolated: the latest value while following, or the
              # value before a follow that hasn't started
              seg.start < @next_frame ? latest : before
            when Move
              @spec.clamp(@spec.value(seg.position.clamp(0.0, 1.0)))
            else
              before
            end
          end
        end

        include ValueAt
      end
    end
  end
end

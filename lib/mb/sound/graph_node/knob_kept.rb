module MB
  module Sound
    module GraphNode
      class Knob
        # How a reader of what a container keeps knows its place
        # (Session::Container::Run).
        module ByFrame
          private

          # The first frame to read in a block that starts at frame +c+: on
          # from the last one where the reader has read up to there or past it
          # (inside `.oversample` it is some 3 ms ahead, inside `.with_buffer`
          # up to a buffer), and as far ahead as it was then where it rested.
          def frame_after(c)
            f = @clock.nil? || @frame.nil? ? c : (@frame >= c ? @frame : c + @ahead)
            @ahead = f - c
            f
          end
        end

        # A value finished once a block and kept for it, read by frame: what a
        # knob is to its readers, and a voice's own copy of one
        # (Session::Container::VoiceKnob).  Classes including it have #render,
        # which computes the next frames; the cables here (@broadcast) move
        # what it gave.
        module Kept
          # Sets every instance variable used here, so all of a class share one
          # shape (called from #initialize).
          private def init_kept
            @span_frame = @span_out = nil
            @span_count = 0
            @past = nil
            @broadcast = nil
            @cable_bufs = @cable_views = nil
            @cable_flip = 0
          end

          # The values for frames [+frame+, +frame+ + +count+), computed the
          # first time they are asked for: see Knob#read.
          def read_locked(frame, count)
            if @span_frame == frame && count <= @span_count
              out = @span_out
              return out if count == @span_count || !out.is_a?(Numo::NArray)
              return out[0...count].dup.freeze
            end

            # Part of the span from a later frame (a player starting or
            # waking partway through the buffer, or a graph read in pieces)
            if @span_frame && frame > @span_frame && frame + count <= @span_frame + @span_count
              out = @span_out
              return out unless out.is_a?(Numo::NArray)
              o = frame - @span_frame
              return out[o...(o + count)].dup.freeze
            end

            if frame >= @next_frame
              Session::Container::Run.enabled ? go_to(frame) : skip_to(frame) if frame > @next_frame
              return compute(frame, count)
            end

            Session::Container::Run.enabled ? read_past(frame, count) : @value
          end

          private

          # True if what its cables give stops at the ends of the knob's range.
          def cables_clamped? = spec.clamp?

          # Moves on to +frame+: over the frames up to the container's own, for
          # a rest, and through those to come, which others will read (a
          # reader that is ahead and rested begins past the last frame here).
          def go_to(frame)
            here = clock_frame || frame
            skip_to(MB::M.min(here, frame)) if @next_frame < here
            compute(@next_frame, frame - @next_frame) if @next_frame < frame
          end

          # The next +count+ frames, from +frame+ (@next_frame), as the span.
          def compute(frame, count)
            out = render(frame, count)
            out = with_cables(out, frame, count) if @broadcast # (live cables: knob_cables.rb)
            @span_frame = frame
            @span_count = count
            @span_out = out
            @past&.add(frame, count, out)
            out
          end

          # Frames from before those computed last, up to frames to come: a
          # reader inside `.oversample` reads some 3 ms ahead, and what is
          # computed for it is kept for the others (containers trial; without
          # it such readers get the last value).
          def read_past(frame, count)
            unless @past
              @past = Past.new
              @past.add(@span_frame, @span_count, @span_out) if @span_frame
            end
            compute(@next_frame, frame + count - @next_frame) if @next_frame < frame + count
            @past.read(frame, count) || @value
          end

          # The last KEEP frames of something Kept.
          class Past
            KEEP = 16_384

            def initialize
              @buf = Numo::SFloat.zeros(KEEP * 2)
              @start = @stop = nil
              @held = [] # ([from, to, number] where it held one)
            end

            def add(frame, count, out)
              return add(frame + count - KEEP, KEEP, out.is_a?(Numo::NArray) ? out[-KEEP..] : out) if count > KEEP

              @start = @stop = frame if @stop != frame
              if @stop - @start + count > @buf.length
                cut = @stop - @start - KEEP + count
                @buf[0...(KEEP - count)] = @buf[cut...(cut + KEEP - count)].dup if count < KEEP
                @start += cut
                @held.reject! { |_, to, _| to <= @start }
              end
              i = @stop - @start
              @buf[i...(i + count)] = out
              unless out.is_a?(Numo::NArray)
                last = @held.last
                last && last[1] == frame && last[2].eql?(out) ? last[1] += count : @held << [frame, frame + count, out]
              end
              @stop += count
            end

            # A number where it held one, else a buffer; nil for frames gone.
            def read(frame, count)
              return nil if @start.nil? || frame < @start || frame + count > @stop
              held = @held.reverse_each.find { |from, to, _| from <= frame && frame + count <= to }
              return held[2] if held
              i = frame - @start
              @buf[i...(i + count)].dup.freeze
            end
          end
          private_constant :Past

          # +out+ (a span's value: a Float or a frozen buffer) moved by the
          # active cables here, limited to the knob's range (as Knob#mod
          # limits), or +out+ as it is without any.
          def with_cables(out, frame, count)
            list = @broadcast
            return out if list.nil? || list.none?(&:active?)

            buf = (@cable_bufs ||= [nil, nil])
            @cable_flip = @cable_flip ^ 1
            b = buf[@cable_flip]
            b = buf[@cable_flip] = Numo::SFloat.zeros(count) if b.nil? || b.length != count
            v = out
            list.each do |c|
              next unless c.active?
              v = c.apply(b, v, frame, count)
            end
            v = v.clip(range.begin, range.end) if cables_clamped?
            (@cable_views ||= FrozenView.new).of(v)
          end
        end
      end
    end
  end
end

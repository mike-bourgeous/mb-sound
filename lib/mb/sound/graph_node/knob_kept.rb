module MB
  module Sound
    module GraphNode
      class Knob
        # A value finished once a block and kept for it, read by frame: what a
        # knob is to its readers, and a voice's own copy of one
        # (Session::Container::VoiceKnob).  Classes including it have #render,
        # which computes the next frames; the cables here (@broadcast) move
        # what it gave.
        module Kept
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
              skip_to(frame) if frame > @next_frame
              out = render(frame, count)
              out = with_cables(out, frame, count) if @broadcast # (live cables: knob_cables.rb)
              @span_frame = frame
              @span_count = count
              @span_out = out
              return out
            end

            @value
          end

          private

          # +out+ (a span's value: a Float or a frozen buffer) moved by the
          # active cables here, limited to the knob's range (as Knob#mod
          # limits), or +out+ as it is without any.
          def with_cables(out, frame, count)
            list = @broadcast
            return out if list.nil? || list.none?(&:active?)

            buf = (@cable_bufs ||= [nil, nil])
            @cable_flip = (@cable_flip || 0) ^ 1
            b = buf[@cable_flip]
            b = buf[@cable_flip] = Numo::SFloat.zeros(count) if b.nil? || b.length != count
            v = out
            list.each do |c|
              next unless c.active?
              v = c.apply(b, v, frame, count)
            end
            v = v.clip(range.begin, range.end) if spec.clamp?
            (@cable_views ||= FrozenView.new).of(v)
          end
        end
      end
    end
  end
end

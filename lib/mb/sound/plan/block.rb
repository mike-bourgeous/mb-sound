module MB
  module Sound
    module Plan
      # The block its owner is rendering (a Synth's piece), with a number.
      # Without an owner that tells it (a Session player's channels, regions
      # inside an oversampler), the number goes up when a member that was
      # read in the block is read again (#lead?).  Only a member that has
      # never ended says so: one that gave nothing, or a short piece, is
      # asked again in the same block, by each of its readers or for the
      # rest of it, and goes on being asked if it then sounds.
      class Block
        attr_reader :number, :count

        # +told+: an owner calls #begin and #end.
        def initialize(told:)
          @told = told
          @number = 0
          @count = nil
          @open = false
        end

        def told? = @told
        def open? = @open

        def begin(count)
          @number += 1
          @count = count
          @open = true
        end

        def end
          @open = false
        end

        # A read of +count+ samples through +kept+: true if a lane group may
        # run this block for it.
        def lead?(kept, count)
          return false if kept.ended
          return @open && count == @count && kept.number != @number if @told

          if kept.number == @number || @count.nil?
            @number += 1
            @count = count
          end
          # (another size in this block: a piece of it, not the next one)
          count == @count
        end

        # The number a read made now belongs to, or :outside (a reader
        # elsewhere, between the owner's blocks).
        def current
          @told && !@open ? :outside : @number
        end
      end

      # What a region has computed and its readers haven't taken yet, kept on
      # the region's root node, so any region a rebuild puts there goes on
      # from it.  A lane group computes a member's block before it is read;
      # each sample is then given once, in order, in pieces of any size.
      class Kept
        # The number of the block this root was last read in, :outside if
        # that was between its owner's blocks or in no group, or nil (never
        # read).
        attr_accessor :number

        # The [group, index] that gathered this root's block and hasn't
        # computed it yet, or nil.
        attr_accessor :pending

        # True if the root ended (a read got less than it asked for) and its
        # group can't tell yet which block its reads are for: until it sounds
        # again in a block its owner numbers, or for good where nobody does
        # (Region#read).
        attr_accessor :ended

        def initialize
          @number = nil
          @pending = nil
          @ended = false
          @frame = nil
          @length = 0
          @pos = 0
          @left = false
          @short = false
        end

        def left? = @left

        # Keeps +frame+ (each output's buffer, or nil: ended), computed for
        # +count+ samples (shorter: the root ended in it, or gave a piece).
        def put(frame, count)
          @short = frame.nil? || frame[0].length < count
          @frame = frame
          @length = frame ? frame[0].length : 0
          @pos = 0
          @left = true
        end

        # True if a read of +count+ needs nothing more computed.
        def covers?(count)
          @left && (@short || @length - @pos >= count)
        end

        # The samples left.
        def length
          @length - @pos
        end

        # The next +count+ samples (fewer if fewer are left) of each output,
        # or nil (the end).
        def take(count)
          frame = @frame
          if frame.nil?
            @left = false
            return nil
          end
          if @pos == 0 && @length <= count
            @left = false
            @frame = nil
            return frame
          end
          stop = MB::M.min(@pos + count, @length)
          out = frame.map { |b| b[@pos...stop] }
          @pos = stop
          if stop >= @length
            @left = false
            @frame = nil
          end
          out
        end
      end

      # For internal use by nodes running their own code: every output's next
      # +count+ samples of +node+, first what a lane group computed while it
      # was a region's root, then what the block computes.
      def self.take_kept(node, count)
        kept = node.instance_variable_get(:@plan_kept)
        return kept.take(count) if kept.covers?(count)

        first = kept.take(count).map(&:dup)
        rest = yield(count - first[0].length)
        rest ? first.each_with_index.map { |b, c| b.concatenate(rest[c]) } : first
      end

      # The Kept of root +node+ (made when first needed).
      def self.kept(node)
        node.instance_variable_get(:@plan_kept) || node.instance_variable_set(:@plan_kept, Kept.new)
      end
    end
  end
end

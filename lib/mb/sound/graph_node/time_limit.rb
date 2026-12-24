require_relative '../sequence/timeline_node'

module MB
  module Sound
    module GraphNode
      # Passes its source through for a length of time, then ends the stream
      # (a short last buffer, then nil), cutting the source off.  Ends sooner
      # if the source does.  Oscillators and constants play forever, so this
      # is how to cut a sound off at a fixed time; for a musical ending, use
      # an envelope (e.g. GraphNode#adsr).
      #
      # The length is in seconds, or a musical Sequence::Duration (e.g.
      # `2.bars`) that follows the tempo: it counts the timeline played from
      # this node's first sample, at the tempo of each buffer, so tempo
      # changes are followed and the end lands on the exact sample.  Like
      # tempo-synced LFOs, it doesn't count while the timeline is paused.
      #
      # Created with GraphNode#until.
      #
      # Example (bin/sound.rb):
      #     play 220.hz.saw.at(-6.db).until(2)
      #     bg 220.hz.saw.at(-6.db).until(2.bars)   # starts and ends on a bar
      #     # A triangle cut off mid-cycle, then 0.2 s for the filter to ring
      #     play 50.hz.triangle.until(3).and_then(silence(0.2)).filter(:lowpass, cutoff: 400, quality: 25)
      class TimeLimit
        include GraphNode
        include SampleRateHelper
        include Sequence::TimelineNode
        # (its count of time played: #carry_adopt)
        node_traits memory: :short, timeline: true, carry: :adopt

        include Declared
        exempt :length, 'when it ends: once it has, nothing is left to turn'

        # The source node.
        attr_reader :source

        # The length: seconds (Numeric), a Length (e.g. 480.samples, 250.ms),
        # or a Sequence::Duration.
        attr_reader :length

        def initialize(source, length)
          # (a param or knob is its number of seconds while building)
          length = GraphNode.build_setting(length)
          fixed = length.is_a?(Numeric) || (length.is_a?(MB::Sound::Length) && length.fixed?)
          unless fixed && length.to_r >= 0
            raise ArgumentError, "Give #until a length >= 0: seconds, a Length (e.g. 480.samples), or a Duration (e.g. 2.bars) (got #{length.inspect})"
          end

          @source = source.get_sampler
          @length = length
          @sample_rate = @source.sample_rate.to_f
          @elapsed = 0 # samples, for seconds and samples
          @remaining = length.to_r # whole notes, for Durations
          @time = MB::Sound::Length::Source.new(length) unless musical?
          @node_type_name = 'Until'
          @hold_on = false # (see #timeline_hold)
        end

        # A musical length stops counting while the transport is paused
        # (see TimelineNode#timeline_hold_mode); seconds and samples count
        # on, as the sound passes in wall time.
        def timeline_hold_mode
          :native
        end

        def timeline_hold(on, fade_frames: 0)
          @hold_on = !!on
          self
        end

        def timeline_held?
          @hold_on
        end

        # True if the length is musical (a Duration that follows the tempo).
        def musical?
          @length.is_a?(Sequence::Duration)
        end

        # Returns up to +count+ samples of the source, fewer at the end of
        # the time limit, then nil.
        def sample(count)
          remaining = musical? ? musical_samples_left : @time.constant_samples(@sample_rate).round - @elapsed
          return nil if remaining <= 0

          cut = count > remaining
          count = remaining if cut
          data = @source.sample(count)
          return nil if data.nil?

          # (another reader of the source goes on in this block: the source
          # samples the rest into the buffer given here)
          data = data.dup if cut

          if musical?
            @remaining -= data.length * whole_notes_per_sample unless timeline_paused? || @hold_on
          else
            @elapsed += data.length
          end

          data
        end

        # Counts +count+ samples that nobody read (a Synth's voice that rested:
        # Synth#wake_lanes).
        def pass_over(count, _now = nil)
          if musical?
            @remaining -= count * whole_notes_per_sample unless timeline_paused? || @hold_on
          else
            @elapsed += count
          end
          self
        end

        # Changes the sample rate, keeping the elapsed time in seconds (a
        # length in samples keeps counting samples).
        def sample_rate=(rate)
          old_rate = @sample_rate
          super
          @elapsed = (@elapsed * @sample_rate / old_rate).round if !musical? && @time.unit == :seconds
          self
        end
        alias at_rate sample_rate=

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # +old+'s state fits this one.
        def carry_fits?(old)
          old.class == self.class && old.length == @length
        end

        # Takes over +old+'s time played so far (Session::Carry's adoption; the old
        # one gets this one's fresh state).
        def carry_adopt(old)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
        end

        ADOPT_IVARS = %i[@elapsed @remaining].freeze

        def sources
          { input: @source }
        end

        def to_s
          "#{super} -- #{length_label}"
        end

        # For descriptions of what plays (MB::Sound.playback_info, Session
        # player lists): the node it limits and how, e.g. an lp4 "until 2
        # bars".
        def wrapped_description
          [@source, "until #{length_label}"]
        end

        private

        def length_label
          @length.is_a?(Numeric) ? "#{MB::M.sigfigs(@length, 4)}s" : @length.to_s
        end

        # Samples left at the current tempo (unlimited while paused).
        def musical_samples_left
          return Float::INFINITY if (timeline_paused? || @hold_on) && @remaining > 0

          (@remaining / whole_notes_per_sample).round
        end

        # Whole notes per sample at the current tempo, as a Rational.
        def whole_notes_per_sample
          transport.whole_notes_per_frame(@sample_rate)
        end

        # The length counts from this node's first sample, not the graph's
        # launch (so `a.until(1.bar).and_then(b.until(1.bar))` plays two
        # bars), so the timeline position isn't needed.
        def timeline_start(_time, _origin)
        end
      end
    end
  end
end

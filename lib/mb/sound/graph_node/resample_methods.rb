module MB
  module Sound
    module GraphNode
      # Methods for changing the sample rate of part of a graph.  Included in
      # GraphNode.
      module ResampleMethods
        # Adds a resampling filter to the graph with the given new sample rate.
        # All nodes added after the resampling node must use the new sample rate.
        #
        # The resampling +:mode+ must be one of the supported modes listed in
        # MB::Sound::GraphNode::Resample::MODES (e.g. :libsamplerate_best).
        # Without one it is Resample::DEFAULT_MODE, except in a Session's
        # bus, master, and stem chains (and graphs reading a bus tap), live
        # and in renders, where it is :min_phase, which reads nothing ahead,
        # so the chain isn't late (see Resample::MinPhase,
        # GraphNode::ReadAhead.prepare; fix-bus-resample-1).
        def resample(sample_rate = self.sample_rate, mode: nil)
          MB::Sound::GraphNode::Resample.new(upstream: self, sample_rate: sample_rate, mode: mode)
        end

        # Runs this node and its inputs at +multiplier+ times the rate, then
        # resamples.  Upstream nodes run at +multiplier+ times the current
        # sample rate, and an appended Resample node restores the current sample
        # rate.  The +multiplier+ may also be less than one to undersample, and
        # may be fractional (for most node types).
        #
        # What only this reads runs faster, from when the graph first plays, once
        # everything that reads it exists.  The sound does, not its LFOs, and
        # what something else reads too keeps its rate, and is read as it is
        # (GraphNode::Oversampling, GraphNode::Port): a shared node gives every
        # reader the same signal.  Oversample a sound nothing else reads to run it
        # faster.  The filters pass all but the last 2 kHz (-1 dB at 18 kHz);
        # +mode+ picks another for the way out (Resample::MODES).
        #
        # For example, compare the sound of the following (turn volume down):
        #
        #     # No oversampling; has prominent lower frequency aliasing
        #     play 355.hz.pm(630.hz.at(16) * 0.5.hz.drumramp.at(0.9..1).filter(10.hz.lowpass))
        #     # With oversampling; does not have the same aliasing
        #     play 355.hz.pm(630.hz.at(16) * 0.5.hz.drumramp.at(0.9..1).filter(10.hz.lowpass)).oversample(16)
        def oversample(multiplier, mode: nil)
          raise ArgumentError, "Oversampling multiplier must be a positive number (got #{multiplier.inspect})" unless multiplier.is_a?(Numeric) && multiplier.positive? && multiplier.finite?

          MB::Sound::GraphNode::Resample.new(upstream: self, sample_rate: self.sample_rate, mode: mode).oversampling(multiplier)
        end
      end
    end
  end
end

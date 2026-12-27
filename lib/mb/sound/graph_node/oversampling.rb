module MB
  module Sound
    module GraphNode
      # The container that `.oversample` makes: what runs faster, for all the
      # channels of the call.  It takes the sound that only it reads, once, as it
      # first plays (or is planned), when every reader is there; everything else
      # it reads through a Port.  LFOs stay outside, whoever reads them: it speeds up
      # the sound.
      class Oversampling
        # The rate outside it.
        attr_reader :outer_rate

        # +resamples+ are its ways out, a Resample for each channel.
        def initialize(resamples)
          @resamples = resamples
          @outer_rate = resamples[0].sample_rate.to_f
          @multiplier = resamples[0].oversample_multiplier
          @together = {}.compare_by_identity
          @leaving = {}.compare_by_identity
        end

        # The rate in it.
        def rate = @outer_rate * @multiplier

        # The seconds that what is in it is ahead of what is heard.
        def ahead = @resamples.map(&:ahead).max

        def take
          # (as the ways out: a chain that can't be late reads nothing ahead)
          mode = @resamples.all? { |r| r.mode == :min_phase } ? :min_phase : Resample::EDGE_MODE
          @resamples.each { |r| r.taken_by(self) }
          Port.bring(@resamples.map(&:upstream_branch), rate, container: self, mode: mode)
          @resamples.each { |r| r.sample_rate = @outer_rate }
        end

        # +resample+ gives another rate now: an `.oversample` around this one took
        # it.  Once all its channels do, what is in this one goes on at its multiple
        # of that; while one is heard elsewhere it stays as it is.
        def rate_changed(resample)
          rate = resample.sample_rate
          return if rate == @outer_rate || @resamples.any? { |r| r.sample_rate != rate }

          @outer_rate = rate
          Internal.with_local(:mb_sound_port_bring, true) { @resamples.each { |r| r.upstream_branch.sample_rate = self.rate } }
          @resamples.each(&:ratio_changed)
        end

        # What reads the channels of the sound whose one output Tee +tee+ is on,
        # for +port+.
        # +out+: for a port that leads out.
        def together(tee, port, out: false)
          outputs = Tee.channels(tee.sources[:input])
          (out ? @leaving : @together)[outputs[0]] ||= Port::Together.new(outputs, port)
        end
      end
    end
  end
end

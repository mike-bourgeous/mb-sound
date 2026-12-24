module MB
  module Sound
    # Cuts audio at its silences (record-split-1, 2026-12-23; the
    # maintainer: "a tool to split on silence, or optional automatic file
    # splitting in record.rb with level-operated recording"): bin/split.rb
    # gives it a file, bin/record.rb what the inputs play now, and both get
    # the same cuts, since the level is taken over HOP seconds counted from
    # the start whatever the size of the blocks given.
    #
    # A sound starts when any channel reaches +threshold+ and lasts until
    # all stay under +release+ for +gap+ seconds.  Each piece keeps +before+
    # seconds ahead of its start, so a soft attack isn't cut, and +after+
    # seconds past its end.  What stays over +release+ for less than
    # +shortest+ seconds (a click) is no sound.
    #
    #     splitter = MB::Sound::SoundSplitter.new(sample_rate: 48000)
    #     splitter.push(channels) { |event, value| ... }
    #     splitter.finish { |event, value| ... }
    #
    # Events, in order for each piece: :start with the frame its first
    # sample had, :data with an Array of channels (any number of times), and
    # :stop with the frame after its last sample.
    class SoundSplitter
      # Seconds the level is taken over.
      HOP = 0.005

      # How far the default +release+ is under +threshold+.
      HYSTERESIS = 10.0

      # Decibels, and seconds.
      DEFAULTS = { threshold: -50.0, gap: 0.5, before: 0.05, after: 0.1, shortest: 0.02 }.freeze

      # The threshold and release in dB.
      attr_reader :threshold, :release

      # :quiet, :maybe (loud, but not for +shortest+ yet), :sound, or
      # :fading (under +release+ for less than +gap+).
      attr_reader :state

      # Levels are dB or Decibels (`-50` or `-50.db`); times are seconds.
      def initialize(sample_rate:, threshold: DEFAULTS[:threshold], release: nil, gap: DEFAULTS[:gap], before: DEFAULTS[:before],
                     after: DEFAULTS[:after], shortest: DEFAULTS[:shortest])
        @threshold = SoundSplitter.db(threshold)
        @release = release ? SoundSplitter.db(release) : @threshold - HYSTERESIS
        raise ArgumentError, "The release (#{@release} dB) is not under the threshold (#{@threshold} dB)" if @release > @threshold
        { gap: gap, before: before, after: after, shortest: shortest }.each do |name, v|
          raise ArgumentError, "#{name}: is a number of seconds, 0 or more (got #{v.inspect})" unless v.is_a?(Numeric) && v >= 0
        end

        @hop = [(sample_rate * HOP).round, 1].max
        hops = ->(seconds) { (seconds * sample_rate / @hop).ceil }
        @before = hops.(before)
        @after = hops.(after)
        # (what follows one piece and leads into the next is in one of them)
        @gap = [hops.(gap), @before + @after, 1].max
        @shortest = [hops.(shortest), 1].max
        levels

        @state = :quiet
        @rest = nil # (frames short of a hop)
        @lead = [] # (quiet hops that may lead into a sound)
        @held = [] # (hops that belong to a piece only if it goes on)
        @loud = 0
        @frame = 0 # (of the hop being looked at)
        @data = []
      end

      # Moves the threshold (dB) from here on, the release with it; what was
      # heard so far stays.
      def threshold=(level)
        by = SoundSplitter.db(level) - @threshold
        @threshold += by
        @release += by
        levels
      end

      # The dB of +level+: a Decibels, or a number at or under 0.
      def self.db(level)
        v = level.is_a?(Decibels) ? level.db_value : level
        raise ArgumentError, "Levels are dB, 0 or under (got #{level.inspect})" unless v.is_a?(Numeric) && v <= 0
        v.to_f
      end

      # Looks at +channels+ (an Array of Numo::SFloat of one length),
      # yielding what is known by now.  Returns self.
      def push(channels, &block)
        channels = @rest.zip(channels).map { |a, b| a.concatenate(b) } if @rest
        n = channels[0].length
        whole = n / @hop
        whole.times { |i| look(channels.map { |c| c[(i * @hop)...((i + 1) * @hop)].dup }, &block) }
        @rest = whole * @hop == n ? nil : channels.map { |c| c[(whole * @hop)..].dup }
        give(&block)
        self
      end

      # Ends the audio: a piece still sounding stops here.  Ready for more
      # afterward.
      def finish(&block)
        if @state == :sound && @rest
          @data << @rest
          @frame += @rest[0].length
        end
        stop(&block) if %i[sound fading].include?(@state)
        @rest = nil
        @lead = []
        @held = []
        @state = :quiet
        self
      end

      private

      def levels
        @on = 10.0**(@threshold / 20.0)
        @off = 10.0**(@release / 20.0)
      end

      def look(hop, &block)
        level = hop.map { |c| c.abs.max }.max
        case @state
        when :quiet
          if level >= @on
            @held = @lead + [hop]
            @loud = 1
            @state = :maybe
          else
            @lead << hop
            @lead.shift while @lead.length > @before
          end
        when :maybe
          @held << hop
          if level >= @off
            @loud += 1
          else
            @lead = @held.last(@before)
            @state = :quiet
          end
        when :sound
          if level >= @off
            @data << hop
          else
            @held = [hop]
            @state = :fading
          end
        when :fading
          @held << hop
          if level >= @off
            @data.concat(@held)
            @state = :sound
          end
        end
        @frame += @hop

        if @state == :maybe && @loud >= @shortest
          block.call(:start, @frame - @held.length * @hop)
          @data.concat(@held)
          @state = :sound
        elsif @state == :fading && @held.length >= @gap
          stop(&block)
        end
      end

      # Ends the piece, with what follows its last sound for +after+.
      def stop(&block)
        tail = @state == :fading ? @held : []
        kept = tail.first(@after)
        @data.concat(kept)
        give(&block)
        block.call(:stop, @frame - (tail.length - kept.length) * @hop)
        @lead = @before > 0 ? tail.drop(kept.length).last(@before) : []
        @state = :quiet
      end

      def give
        return if @data.empty?
        data = Array.new(@data[0].length) { |c| joined(@data.map { |hop| hop[c] }) }
        @data = []
        yield :data, data
      end

      # +parts+ as one array.
      def joined(parts)
        out = Numo::SFloat.zeros(parts.sum(&:length))
        at = 0
        parts.each do |p|
          out[at...(at + p.length)] = p
          at += p.length
        end
        out
      end
    end
  end
end

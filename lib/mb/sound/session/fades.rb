module MB
  module Sound
    class Session
      # Fade handling for Session players: default fade lengths in bars, and
      # per-frame gain ramps for fading in, out, and across replacements.
      # A fade given in bars or beats arrives on its bar whatever the tempo
      # does on the way (Sequence::BarMove); one in seconds takes its seconds.
      #
      # Ramps are counted from their first sample (see Ramp), so a fade starts on the exact sample of its time and has the
      # same values whatever the buffer size (a take replays bit for bit at
      # any buffer size; see MB::Sound::Take).
      module Fades
        # A linear gain ramp from +from+ to +to+ over +length+ (a number of
        # frames, or a Sequence::BarMove that says how far it is), starting at session frame +start+ (where the level is still
        # +from+; it reaches +to+ at +start+ + +length+).  +prev+ is the
        # ramp it replaced (see Ramp.after), whose levels it keeps for the
        # frames before +start+; +from+ is nil until the ramp is first read
        # then (what else lands in the buffer may move that level).  +paced+:
        # +length+ is that of a whole fade, so one from half way takes half.
        Ramp = Struct.new(:from, :to, :start, :length, :prev, :paced) do
          # A ramp to +to+ over +length+ frames from session frame +frame+,
          # replacing +old+ (a Ramp or nil; +level+ is the level without
          # one): it starts from +old+'s level at +frame+, and frames
          # before +frame+ keep +old+'s levels, so a ramp that lands inside
          # a buffer leaves the frames before it as they were.  (Before
          # fuzz-fixes-1 the new ramp's start level covered the whole
          # buffer: a track fading in from a scene's fade: and stopped with
          # a fade where the fade-in ended differed by buffer size, up to
          # 0.003; the Session fuzzer's find.)
          def self.after(old, level, to, frame, length, paced: false)
            new(old ? nil : level, to, frame, length, old, paced)
          end

          def initialize(*)
            super
            self.length = length.from(start) if bars?
          end

          # True if it counts bars (and waits while the timeline is paused).
          def bars? = length.is_a?(Sequence::BarMove)

          # The level at session frame +frame+.
          def at(frame)
            k = frame - start
            return prev.at(frame) if k < 0 && prev
            begin!
            return from if k <= 0
            return length.at(frame) * (to - from) + from if bars?
            return to if k >= length
            k * slope + from
          end

          # The level change per frame.
          def slope
            (to - from) / length.to_f
          end

          # The frame it reaches +to+ on if that is before +limit+ (+frame+ if
          # it had by then), else nil.
          def arrival(frame, limit)
            begin!
            at = bars? ? length.arrival_in(frame, limit - frame) || limit : MB::M.max(start + length, frame)
            at if at < limit
          end

          # True if the ramp has reached +to+ by session frame +frame+.
          def done?(frame)
            begin!
            bars? ? !length.arrival_in(frame - 1, 1).nil? : frame - start >= length
          end

          # A Numo::SFloat of the levels for +count+ frames from session
          # frame +frame+ (the same values as #at: each depends only on its
          # frame, so any buffer size gives the same levels).
          def levels(frame, count)
            begin!
            k0 = frame - start
            if bars?
              k = length.progress(frame, count, 0)
              by = to - from
            else
              k = Numo::DFloat.new(count).seq(k0)
              k = k.clip(0, length) if k0 < 0 || k0 + count > length
              by = slope
            end
            # SFloat, since multiplying SFloat audio by a DFloat is ~20x
            # slower in Numo than casting first
            out = Numo::SFloat.cast(k.inplace * by + from)
            if k0 < 0 && prev
              n = MB::M.min(count, -k0)
              out[0...n] = prev.levels(frame, n)
            elsif prev
              # (frames are read in order: the replaced ramp's levels are
              # needed no more, and chains of replaced ramps don't grow)
              self.prev = nil
            end
            out
          end

          private

          # Reads where it starts from, once.
          def begin!
            return unless from.nil? || paced
            self.from ||= prev.at(start)
            return unless paced
            part = (to - from).abs
            self.length = if part == 0 then 1
                          elsif bars? then length.scaled(part)
                          else MB::M.max((part * length).round, 1)
                          end
            self.paced = false
          end
        end

        # Seconds for a declick ramp: mutes, solos, and undo switch over
        # this quickly unless given a fade.
        DECLICK_SECONDS = 0.005

        # Bars to fade in new graphs when Session#add isn't given a +:fade+
        # (nil for no fade).  Graphs replacing a named graph crossfade over
        # DECLICK_SECONDS unless Session#add is given a fade (see
        # #replace_declick).
        attr_reader :fade_in

        # True (the default) if a graph replacing a playing one under the
        # same name crossfades over DECLICK_SECONDS when Session#add isn't
        # given a fade; false cuts on the exact sample, as every Session
        # did before 2026-10-17 (take replays of older takes set it).
        def replace_declick
          @replace_declick.nil? ? true : @replace_declick
        end

        # Sets #replace_declick.
        def replace_declick=(on)
          @replace_declick = !!on
        end

        # Bars to fade out graphs when Session#remove isn't given a +:fade+
        # (nil to stop right away).
        attr_reader :fade_out

        # Sets the default fade-in length in bars (nil, 0, or false for none).
        def fade_in=(bars)
          @fade_in = fade_or_nil(bars)
        end

        # Sets the default fade-out length in bars (nil, 0, or false for none).
        def fade_out=(bars)
          @fade_out = fade_or_nil(bars)
        end

        # DECLICK_SECONDS as a length, for fades that should be as short as
        # possible without clicking.
        DECLICK = Length::Seconds.new(DECLICK_SECONDS)

        private

        # A fade's length as it is kept: a positive Rational number of bars, a
        # Duration (2.beats), a length in seconds or samples, or nil for no
        # fade (nil, false, or 0).
        def fade_or_nil(fade)
          return nil if !fade || (fade.respond_to?(:zero?) && fade.zero?)
          fade = fade.in_bars || fade if fade.is_a?(Sequence::Duration)
          size = fade.is_a?(Length) && fade.fixed? ? fade.to_r : fade
          raise ArgumentError, "Fade must be a positive number of bars (got #{fade.inspect})" unless size.is_a?(Numeric) && size.finite? && size > 0
          fade.is_a?(Length) ? fade : Sequence::Duration.rational(fade)
        end

        # True if +fade+ (#fade_or_nil) is in bars or beats.
        def fade_in_bars?(fade) = fade.is_a?(Numeric) || fade.is_a?(Sequence::Duration)

        # The gain change per frame for a fade lasting +fade+ at the current
        # tempo (used by master chain crossfades).
        def fade_step(fade, rate)
          1.0 / (fade.is_a?(Length) ? fade.to_samples(sample_rate: rate, transport: @transport) : @transport.seconds(fade * @transport.bar_length) * rate)
        end

        # What a move or fade lasting +length+ takes: a Sequence::BarMove for
        # bars (a number) and beats, a number of frames for seconds and samples.
        # The one place that says so.
        def move_length(length, rate)
          case length
          when Sequence::Duration then Sequence::BarMove.new(@transport, length.in_bars || length.whole_notes, unit: length.in_bars ? :bars_run : :notes_run)
          when Length then length.to_samples(sample_rate: rate, transport: @transport).round
          else Sequence::BarMove.new(@transport, Sequence::Duration.rational(length))
          end
        end

        # #move_length for a fade (the declick for nil): at least a frame.
        def fade_length(fade, rate)
          l = move_length(fade || DECLICK, rate)
          l.is_a?(Integer) ? MB::M.max(l, 1) : l
        end

        # A player's fade level at session frame +frame+.
        def fade_level(p, frame)
          p.ramp ? p.ramp.at(frame) : p.gain
        end

        # Starts a player's fade out at session frame +frame+, from its
        # level there, at the speed of a full fade over +bars+ (so a player
        # still fading in fades out sooner; but one that a rebuild took over
        # from takes as long as the crossfade in, or there'd be a dip).
        def start_fade_out(p, frame, bars, rate)
          p.ramp = Ramp.after(p.ramp, p.gain, 0.0, frame, fade_length(bars, rate), paced: !p.handed)
          p.fading_out = true
        end

        # Returns a Numo::SFloat of per-frame gains for +frames+ frames from
        # session frame +frame+ through a ramp (or nil at full level), and
        # settles the ramp into the constant level once it is done.  +level+
        # and +ramp+ are read and written through the given accessors.
        def ramp_levels(p, level_field, ramp_field, frame, frames)
          ramp = p[ramp_field]
          if ramp.nil?
            level = p[level_field]
            return nil if level >= 1
            return Numo::SFloat.new(frames).fill(level)
          end

          levels = ramp.levels(frame, frames)
          if ramp.done?(frame + frames)
            p[level_field] = ramp.to
            p[ramp_field] = nil
          end
          levels
        end

        # Returns per-frame gains for a player's fade (see #ramp_levels).
        def fade_ramp(p, frame, frames)
          ramp_levels(p, :gain, :ramp, frame, frames)
        end

        # Returns per-frame gains for a player's crossfade in (its +swap+).
        def swap_ramp(p, frame, frames)
          levels = p.swap.levels(frame, frames)
          p.swap = nil if p.swap.done?(frame + frames)
          levels
        end
      end
    end
  end
end

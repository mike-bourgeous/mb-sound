module MB
  module Sound
    class Session
      # What `play x` plays beside the mix (the maintainer, 2026-12-26:
      # "play with no background name should go directly to output (cue if it
      # exists), with maybe just the monitor gain").  Such a player's strip
      # ends in the route a cue player's does (Cue::Levels: MAIN 0, CUE 1),
      # so its fade, level, mute, and pause work as ever, and nothing of it
      # reaches the master gain, the master chain, a bus, a reader, a
      # recording, a stem, or a render.  From there it goes
      # - to the phones mix while CUE is heard (Cue#cue_heard?), at the
      #   :phones level whatever :cue_mix is, else
      # - straight to the output: added to MAIN after the master chain, its
      #   gain, and MAIN's safety limiter, before the monitor trim.
      #
      # A limiter of its own (SafetyLimiter::SAFETY_CEILING) follows that
      # sum, under a master chain too: the mix and a file at full scale
      # together would pass full scale.  It runs only from the first such
      # player's first frame until LET_GO after its last, and is
      # bit-transparent below the ceiling, so the output is untouched
      # otherwise.
      #
      # How loud it is there, and the way back into the mix, is one switch:
      # .play_output (PLAY_OUTPUT=main).
      module Aside
        # Where `play` goes (see .play_output=).
        PLAY_OUTPUTS = %i[level output main].freeze

        # How loud a player beside the mix is (Player#aside; see
        # #aside_gain).
        ASIDES = %i[level recording direct].freeze

        # After the last such player the sum's limiter glides out over this
        # (seconds; several of its releases), so MAIN over the ceiling (under
        # a master chain) is let go too, without a step.
        LET_GO = 0.5

        def self.included(base)
          base.extend(ClassMethods)
        end

        module ClassMethods
          # Where a foreground `play` goes: :level (beside the mix, turned
          # down by the master gain, so it is as loud as on a track without
          # a master chain, and a recording as it is, or lower with a master
          # gain under its starting level: #aside_gain; the default), :output (beside the mix,
          # everything by the monitor trim alone: 10 dB louder at the
          # default master gain), or :main (into the mix, as before
          # 2026-12-26).  Starts from the environment's PLAY_OUTPUT.
          def play_output
            @play_output ||= checked_play_output(ENV['PLAY_OUTPUT'].to_s.empty? ? :level : ENV['PLAY_OUTPUT'])
          end

          def play_output=(where)
            @play_output = checked_play_output(where)
          end

          private

          def checked_play_output(where)
            w = where.to_s.delete_prefix(':').to_sym
            return w if PLAY_OUTPUTS.include?(w)
            raise ArgumentError, "play_output takes #{PLAY_OUTPUTS.map(&:inspect).join(', ')} (got #{where.inspect})"
          end
        end

        # Whether #add_tap(heard: true) and the UI feed get what plays on
        # CUE beside the mix too (while `play` draws its own plot).
        attr_accessor :plot_aside

        # True if the player named +name+ (not one it is replacing) plays
        # beside the mix.
        def aside?(name)
          @mutex.synchronize { aside_unlocked?(name) }
        end

        private

        def init_aside
          @aside_out = nil  # (this buffer's sound for the output, or nil)
          @aside_cue = nil  # (this buffer's sound for the phones, or nil)
          @aside_count = 0
          @aside_phones = nil # (whether this buffer's goes to the phones)
          @aside_left = 0 # (frames the limiter still glides out over)
          @plot_aside = false
        end

        def aside_unlocked?(name)
          @players.each_value.any? { |p| p.name == name && p.aside && p.current? }
        end

        # What `play` asked of the player #add is making (nil for a player
        # of the mix): the context's +audition+ field, one of ASIDES.
        def aside_asked
          a = Session.context&.audition
          return nil unless ASIDES.include?(a)
          warm_aside_limiter # (on this thread, not the render thread)
          a
        end

        # Adds +data+ times +gains+ (nil for 1), from frame +offset+ of the
        # span, to what this buffer plays beside the mix.  +kind+ is the
        # player's +aside+.
        def add_aside(data, gains, offset, frames, kind)
          k = aside_gain(kind)
          gains = gains ? gains * k : Numo::SFloat.new(frames).fill(k) if k != 1
          return if @aside_count == 0
          # (:auto's split engaging inside this buffer takes it from the next)
          @aside_phones = cue_heard? && !(@cue_output == :auto && @cue_split_from && @cue_split_from > @write_frame) if @aside_phones.nil?
          sum = @aside_phones ? (@aside_cue ||= aside_buffers) : (@aside_out ||= aside_buffers)
          from = @frame - @write_frame + offset
          sum.each_with_index do |s, c|
            d = data[c % data.length]
            next if d.nil? || d.empty?
            d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
            d = Numo::SFloat.cast(d) unless d.is_a?(Numo::SFloat)
            len = MB::M.min(d.length, frames)
            d = d[0...len]
            d = d * gains[0...len] if gains
            s[from...(from + len)].inplace + d
          end
        end

        # What the master gain does to a player beside the mix: all of it
        # (:level), only what is under its starting level (:recording, as it
        # is from there up, and silent at 0), or nothing (:direct).
        def aside_gain(kind)
          case kind
          when :level then @master_gain
          when :recording then @master_gain < DEFAULT_MASTER_GAIN ? @master_gain / DEFAULT_MASTER_GAIN : 1
          else 1
          end
        end

        def aside_buffers
          Array.new(@channels) { Numo::SFloat.zeros(@aside_count) }
        end

        # Before a buffer of +count+ frames renders.
        def begin_aside(count)
          @aside_out = @aside_cue = @aside_phones = nil
          @aside_count = count
        end

        # The buffer for the output: +out+ (MAIN, limited, and CUE's
        # channels) with what plays beside the mix on MAIN's channels, under
        # the ceiling.
        def with_aside(out)
          sum = @aside_out
          return out if sum.nil? && @aside_left <= 0

          main = out.first(@channels)
          main = main.each_with_index.map { |m, c| m + sum[c][0...m.length] } if sum
          limited = aside_limited(main)
          if sum
            @aside_left = (LET_GO * sample_rate).round
            main = limited
          else
            main = limiter_glide(main, limited)
          end
          out.length > main.length ? main + out.drop(main.length) : main
        end

        # +limited+ gliding back to +main+ over LET_GO (from the end of the
        # buffer where what played beside the mix ended).
        def limiter_glide(main, limited)
          n = main[0].length
          total = (LET_GO * sample_rate).round
          k = MB::M.min(n, @aside_left)
          share = Numo::SFloat.zeros(n)
          share[0...k] = (Numo::SFloat.new(k).seq * -1 + (@aside_left - 1)) / total if k > 0
          @aside_left -= k
          main.each_with_index.map { |m, c| m + (limited[c] - m) * share }
        end

        # The mix as the ears near the output hear it, before the trim, for
        # what draws it: +mix+ plus what plays beside it (on CUE only with
        # #plot_aside).
        def drawn_with_aside(mix)
          phones = @aside_cue if @plot_aside
          return mix if @aside_out.nil? && phones.nil? # (every buffer: nothing made)

          list = [@aside_out, phones].compact
          mix.each_with_index.map { |m, c| list.reduce(m) { |a, b| a + b[c][0...m.length] } }
        end

        Strip.rule :aside_strip_rule, order: 15

        # Strip rule: a solo is about the mix, so what plays beside it is
        # heard unless its own name is muted.  Called with @mutex free or
        # held.
        def aside_strip_rule(name)
          return nil if @soloed.empty?
          on = @mutex.owned? ? aside_unlocked?(name) : aside?(name)
          on && !@muted.include?(name) ? true : nil
        end
      end
    end
  end
end

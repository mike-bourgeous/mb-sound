module MB
  module Sound
    module Stage
      # Effects on a picture, written as effects on a sound are:
      #
      #     fx :title, ->(pic) { pic.fuzz(0.1).tear }
      #
      # Every effect has one amount, 0 (nothing) to 1 (all of it), and it is a
      # knob of the element's, named after the effect: :"title/fuzz",
      # :"title/tear".  So it turns, takes cables, undoes, and saves like any
      # knob; what is typed in the block is where it starts (0 when left out).
      # The other options are fixed until the line is run again.
      #
      # What an effect draws comes from its seed and the time of the picture
      # (a Moment), never from how many pictures came before (Echo keeps the
      # last ones, by their times): a take shows the same dots again at any
      # frame rate.
      module Effects
        # Options that print only when they are others.
        USUAL = { fuzz: { reach: 4..18, color: [255, 140, 70].freeze }.freeze, echo: { time: 1.n8 }.freeze }.freeze

        # One effect as written: its +name+ (the method), the +amount+ its
        # knob starts at, and its +options+ as given.
        Step = Data.define(:name, :amount, :options) do
          def to_ruby
            args = [(Stage.number(amount) unless amount == 0), *options.filter_map { |k, v| "#{k}: #{RubyValue.text(v)}" unless USUAL.dig(name, k) == v }].compact
            args.empty? ? name.to_s : "#{name}(#{args.join(', ')})"
          end
        end

        # A list of Steps.  Its methods are the effects: each returns a longer
        # one.  Prints as the Proc that makes it.
        class Chain
          include Enumerable

          attr_reader :steps

          def initialize(steps = [])
            @steps = steps.freeze
            freeze
          end

          # Runs +effects+ (a Proc of the picture; a Chain, or nil) and returns
          # its Chain.
          def self.of(effects)
            chain = case effects
                    when nil then new
                    when Chain then effects
                    when Proc then effects.arity.abs == 1 ? effects.call(new) : raise(ArgumentError, 'an effect on a picture takes the picture: ->(pic) { pic.fuzz(0.2) }')
                    else raise ArgumentError, "a picture's effects are a Proc (->(pic) { pic.fuzz(0.2) }) or :off (got #{effects.inspect})"
                    end
            raise ArgumentError, "the Proc gives the picture back, with its effects (->(pic) { pic.fuzz(0.2).tear }); this one gave #{chain.inspect}" unless chain.is_a?(Chain)

            chain
          end

          # Loose dots and a glow around what is lit, a tenth of them in new
          # places ten times a beat.  +reach+: how far out they go, in dots (8
          # is a cell and a half; a Range grows with the amount).
          def fuzz(amount = 0, reach: USUAL[:fuzz][:reach], color: USUAL[:fuzz][:color], seed: nil)
            low, high = reach.is_a?(Range) ? [reach.begin, reach.end] : [reach, reach]
            raise ArgumentError, "fuzz reach: is a number of dots or a Range of them (got #{reach.inspect})" unless [low, high].all? { |v| v.is_a?(Numeric) && v.real? && v > 0 && v < 1e6 }

            step(:fuzz, amount, reach: reach, color: Stage.check_color(color), seed: check_seed(seed))
          end

          # Bands of rows slip sideways, some with their colors apart, in new
          # places twice a beat (once above 150 bpm).
          def tear(amount = 0, seed: nil) = step(:tear, amount, seed: check_seed(seed))

          # Falls to dust: dots go out one by one and those left drift.
          def crumble(amount = 0, seed: nil) = step(:crumble, amount, seed: check_seed(seed))

          # Comes back +time+ later (an eighth; at most 2 seconds), a little
          # fainter and warmer each time.  Shows on what moves: the echo of a
          # still picture is itself.
          def echo(amount = 0, time: 1.n8)
            s = Length.seconds(time)
            raise ArgumentError, "echo time: is more than 0 and at most 2 seconds (got #{time.inspect})" unless s > 0 && s <= 2

            step(:echo, amount, time: time)
          end

          # The picture read out row by row as a sound and played through the
          # library's own #lp4, its cutoff falling and its resonance rising:
          # letters ring sideways, like a bad television.
          def ring(amount = 0) = step(:ring, amount)

          def each(&) = @steps.each(&)

          def empty? = @steps.empty?

          # The knob's word for each step: fuzz, and fuzz[1] for a second one.
          def words
            seen = Hash.new(0)
            @steps.map { |s| n = seen[s.name]; seen[s.name] += 1; n == 0 ? s.name : :"#{s.name}[#{n}]" }
          end

          def to_ruby = "->(pic) { #{['pic', *@steps.map(&:to_ruby)].join('.')} }"
          alias inspect to_ruby
          alias to_s to_ruby

          def pretty_print(q) = q.text(to_ruby)

          def ==(other) = other.is_a?(Chain) && other.steps == @steps

          def respond_to_missing?(*) = false

          def method_missing(name, *)
            list = NAMES
            near = DidYouMean::SpellChecker.new(dictionary: list.map(&:to_s)).correct(name.to_s).first
            raise NoMethodError.new("no effect on a picture is called #{name}#{" (did you mean #{near}?)" if near}; there are #{list.join(', ')}", name)
          end

          private

          def check_seed(seed)
            return Effects.new_seed if seed.nil?
            raise ArgumentError, "seed: is a whole number (got #{seed.inspect})" unless seed.is_a?(Integer)

            seed
          end

          def step(name, amount, **options)
            if amount.is_a?(GraphNode)
              raise ArgumentError, "#{name} takes the number it starts at; a node moves it from outside: wire :\"title/#{name}\", #{amount.respond_to?(:to_ruby) ? '...' : amount}, 1"
            end
            raise ArgumentError, "#{name}'s amount is 0 to 1 (got #{amount.inspect})" unless amount.is_a?(Numeric) && amount.real? && amount.between?(0, 1)

            Chain.new(@steps + [Step.new(name: name, amount: amount, options: options.freeze)])
          end
        end

        # The effects there are.
        NAMES = %i[fuzz tear crumble echo ring].freeze

        module_function

        # A seed for an effect typed without one, drawn from MB::Sound.seed:
        # short enough to type again.
        def new_seed = MB::Sound.next_seed % 10_000

        # +pic+ with +step+ at +amount+ (0..1) at +moment+.  +memory+ is a
        # Hash kept for this step of this element on this screen (pictures to
        # draw into).  May return +pic+ itself.
        def apply(step, pic, amount, moment, memory)
          amount = amount.to_f.clamp(0.0, 1.0)
          return pic if amount <= 0.001 && step.name != :echo

          public_send(step.name, pic, amount, moment, memory, step.options)
        end

        def seed_of(o) = o[:seed] & 0xffffffff

        def fuzz(pic, amount, moment, memory, o)
          out = room(memory, pic)
          low, high = o[:reach].is_a?(Range) ? [o[:reach].begin, o[:reach].end] : [o[:reach], o[:reach]]
          Kernels.light_fuzz(out.light, pic.light, amount, (low + (high - low) * amount).to_f, seed_of(o), (moment.beat * 10).floor, Stage.rgb(o[:color]))
          out
        end

        # How far a band slips at most, as a part of the width.
        SLIP = 0.09

        def tear(pic, amount, moment, memory, o)
          out = room(memory, pic)
          out.light[true, true, true] = pic.light
          turn = (moment.beat * (moment.bpm > 150 ? 1 : 2)).floor
          far = pic.width * SLIP * amount
          y = 0
          band = 0
          while y < pic.height
            a, b, c, d = Array.new(4) { |k| LightRuby.draw01(seed_of(o), band * 4 + k, turn) }
            h = 3 + (a * 12).floor
            slip = b * 2 - 1
            if slip.abs > 0.35 && y < pic.height
              rows = y...[y + h, pic.height].min
              3.times { |ch| roll(out.light, pic.light, rows, ch, (slip * far * (c < 0.33 ? 1 + (ch - 1) * 0.35 * (d < 0.5 ? 1 : -1) : 1)).round) }
            end
            y += h
            band += 1
          end
          out
        end

        def crumble(pic, amount, _moment, memory, o)
          out = room(memory, pic)
          Kernels.light_crumble(out.light, pic.light, amount, seed_of(o))
          out
        end

        # The most pictures an echo keeps: at 200x56 each is a megabyte.
        LINE = 24

        # What an echo's color becomes each time around: a little warmer.
        WARMER = [0.9, 0.0, 0.1, 0.2, 0.6, 0.0, 0.35, 0.0, 0.85].freeze

        # At 1 an echo comes back at this.
        FEEDBACK = 0.9

        def echo(pic, amount, moment, memory, o)
          line = (memory[:line] ||= [])
          line.clear if line.any? && (moment.seconds < line.last[0] || !line.last[1].fits?(pic))
          back = Length.seconds(o[:time]).to_f
          want = moment.seconds - back
          old = line.reverse_each.find { |t, _| t <= want + 1e-6 }
          # (the newest that is far enough back, if it isn't from long before)
          old = nil if old && want - old[0] > back
          # (kept no closer than fills the time with LINE of them)
          keep = line.empty? || moment.seconds - line.last[0] >= back / (LINE - 2) - 1e-6
          out = if !keep then room(memory, pic)
                elsif line.length >= LINE then line.shift[1]
                else pic.blank
                end
          if old && amount > 0.001
            gain = amount * FEEDBACK
            Kernels.light_over(out.light, pic.light, old[1].light, WARMER.map { |v| v * gain })
          else
            out.light[true, true, true] = pic.light
          end
          line << [moment.seconds, out] if keep
          out
        end

        # How far under the ground a ringing row shows, and in what color.
        UNDER = [170, 110, 255].map { |v| v / 255.0 * 1.4 }.freeze

        def ring(pic, amount, _moment, memory, _o)
          out = room(memory, pic)
          out.clear
          bright = pic.light.max(axis: 2)
          lit = bright.max(axis: 1)
          on = (lit > 0.03).where
          return out if on.empty?

          rows = [on[0] - 2, 0].max..[on[-1] + 2, pic.height - 1].min
          # (its own color: what its light adds up to)
          sum = pic.light.sum(axis: [0, 1])
          rgb = sum / sum.max
          x = bright[rows, true].flatten
          resonance = 0.85 * amount
          y = ArrayInput.new(data: [x]).lp4(20000.0 * 2**(-3 * amount), resonance: resonance).sample(x.length)
          y = Numo::SFloat.cast(y).reshape(rows.size, pic.width) * (1 + resonance) # (its passband drops as it resonates)
          up = y.clip(0.0, 1.0)
          down = (-y).clip(0.0, 1.0)
          3.times { |c| out.light[rows, true, c] = up * rgb[c] + down * UNDER[c] }
          out
        end

        # A picture of +pic+'s size to draw into, kept in +memory+.
        def room(memory, pic)
          p = memory[:out]
          p && p.fits?(pic) ? p : (memory[:out] = pic.blank)
        end

        # Rows +rows+ of channel +c+ of +from+ moved +by+ dots into +to+, dark
        # where nothing came.
        def roll(to, from, rows, c, by)
          return if by == 0

          n = from.shape[1]
          by = by.clamp(1 - n, n - 1)
          if by > 0
            to[rows, by.., c] = from[rows, 0...(n - by), c]
            to[rows, 0...by, c] = 0
          else
            to[rows, 0...(n + by), c] = from[rows, (-by).., c]
            to[rows, (n + by).., c] = 0
          end
        end
      end

      # +v+ as Ruby: a whole number without its ".0".
      def self.number(v) = v.is_a?(Float) && v == v.round ? v.round.to_s : RubyValue.text(v)
    end
  end
end

module MB
  module Sound
    module GraphNode
      # Mixing an effect in (ux-1 round 2; maintainer: "help :wet and help
      # :dry didn't tell me how to mix .resonate in"): `sig.blend(0.3) { |s|
      # s.reverb(:hall, mix: 1) }`.  Included in GraphNode and Channels
      # (bundles hand the whole bundle to the block, so stereo effects stay
      # stereo).
      module BlendMethods
        # Crossfade laws #blend takes.
        CURVES = %i[linear power balance].freeze

        # `blend`'s settings (live knobs M5; BuilderSection).
        extend MB::Sound::Presettable
        param :mix, 0.5, range: 0.0..1.0, role: :mix, place: 0, description: 'Effect share (0 dry, 1 wet)'
        param :curve, :linear, range: CURVES, role: :mix, description: 'How the two levels cross'
        param :compensate, true, role: :time, description: "Delays the dry signal by the effect's own latency"

        # Mixes the effect the block builds from this node with the node itself.
        # +mix+ 0 is all dry, 1 all wet.  +mix+ is a number, a knob's name (a
        # Symbol: `knob(:wet)` read per sample), or any node.
        #
        # +curve:+ :linear (default, the same law as the effects' own `mix:`
        # options: dry * (1 - mix) + wet * mix, which keeps the level of
        # correlated signals) or :power (equal power: dry * sqrt(1 - mix) +
        # wet * sqrt(mix), which keeps the loudness of uncorrelated ones,
        # like reverb tails), or :balance (both at full level at 0.5, the
        # other side falling in a straight line toward each end: dry *
        # min(1, 2 * (1 - mix)) + wet * min(1, 2 * mix), a one-knob dry/wet
        # balance like the dB-T delay's mix knob; delay-dual-1).
        # +compensate:+ true (default) delays the dry
        # path by the effect's reported latency (lookahead dynamics and
        # limiters: GraphNode#latency on the effect's own nodes, summed as
        # for a chain), so the two line up; other effects report none.
        #
        #     drums.blend(0.4) { |s| s.resonate(:plate, 0.25.hz.lfo.at(110..440), decay: 1.5).at(-22.db) }
        #     keys.blend(:wet) { |s| s.chorus(:juno2, mix: 1) }
        #     stereo(l, r).blend(0.25, curve: :power) { |s| s.reverb(:hall, mix: 1) }
        def blend(mix = 0.5, curve: :linear, compensate: true, &block)
          raise ArgumentError, 'blend needs a block making the effect: sig.blend(0.3) { |s| s.reverb(:hall, mix: 1) }' unless block
          raise ArgumentError, "blend curve: is #{CURVES.map(&:inspect).join(', ')} (got #{curve.inspect})" unless CURVES.include?(curve)

          amount = BlendMethods.amount(mix)
          cells = BuilderSection.new(BlendMethods, :blend, self)
          amount = cells.live(:mix, amount)
          wet = block.call(self)
          BuilderSection.channels(wet).each { |w| cells.block(w) }
          raise ArgumentError, "blend's block must return the effect (a graph node; got #{wet.class})" unless wet.respond_to?(:sample) || wet.is_a?(Channels)

          lag = compensate ? BlendMethods.latency_of(wet, self) : 0
          dry = lag > 0 ? DelayMethods.latency(self, lag) : self
          dry_gain, wet_gain = [0, 1].map { |i| cells.derive(amount) { |m| BlendMethods.gains(m, curve)[i] } }
          cells.built(dry * dry_gain + wet * wet_gain)
        end

        # +mix+ as a number in 0..1 or a node.
        def self.amount(mix)
          case mix
          when Numeric
            raise ArgumentError, "blend's mix is 0..1 (0 dry, 1 wet; got #{mix})" unless mix.real? && (0..1).cover?(mix)
            mix.to_f
          when Symbol then MB::Sound.knob(mix)
          else
            raise ArgumentError, "blend's mix is a number, a knob name, or a node (got #{mix.inspect})" unless mix.respond_to?(:sample)
            mix
          end
        end

        # [dry gain, wet gain] for +amount+ (a number, a node, or a block of
        # samples).
        def self.gains(amount, curve)
          if amount.is_a?(Numeric)
            return [1 - amount, amount] if curve == :linear
            return [MB::M.min(1.0, 2.0 * (1 - amount)), MB::M.min(1.0, 2.0 * amount)] if curve == :balance
            return [Math.sqrt(1 - amount), Math.sqrt(amount)]
          end
          dry = 1 - amount
          return [dry, amount] if curve == :linear
          if amount.is_a?(Numo::NArray) # (a block of samples: BuilderSection::Derived)
            return [(dry * 2).clip(0, 1), (amount * 2).clip(0, 1)] if curve == :balance
            return [dry.clip(0, 1)**0.5, amount.clip(0, 1)**0.5]
          end
          return [(dry * 2).aclip(0, 1), (amount * 2).aclip(0, 1)] if curve == :balance
          [dry.aclip(0, 1) ** 0.5, amount.aclip(0, 1) ** 0.5]
        end

        # The mix law's inverse (reverb-mix-1; the maintainer, 2026-12-14:
        # "Derive initial mix from wet/dry and vice versa depending on which
        # was specified, so knobs bound to either don't jump"): [mix, scale]
        # with .gains(mix, +curve+) times scale = [+dry+, +wet+] (linear
        # gains, 0 or more), so a mix knob starting at mix and a fixed scale
        # play a wet/dry preset exactly, and turning the knob moves the
        # balance along the law from there.  Every wet/dry pair has one: the
        # scale is the level the law can't hold by itself (linear: dry +
        # wet; :power: the root of the squares' sum; :balance: the larger).
        # Both 0 gives [0.5, 0.0].
        def self.mix_of(dry, wet, curve)
          dry = dry.to_f
          wet = wet.to_f
          raise ArgumentError, "mix_of needs levels of 0 or more (got dry #{dry}, wet #{wet})" unless dry >= 0 && wet >= 0

          case curve
          when :linear
            s = dry + wet
            s == 0 ? [0.5, 0.0] : [wet / s, s]
          when :balance
            s = [dry, wet].max
            return [0.5, 0.0] if s == 0
            [wet >= dry ? 1.0 - dry / (2.0 * s) : wet / (2.0 * s), s]
          else
            s = Math.sqrt(dry * dry + wet * wet)
            s == 0 ? [0.5, 0.0] : [(wet / s)**2, s]
          end
        end

        # [dry, wet] that +mix+ gives on the law +curve+ times +scale+ (the
        # inverse of .mix_of: .levels(*.mix_of(d, w, c), c) == [d, w]).
        def self.levels(mix, scale, curve)
          dg, wg = gains(mix.to_f.clamp(0.0, 1.0), curve)
          [dg * scale, wg * scale]
        end

        # Samples of latency the effect +wet+ reports between +dry+ and its
        # output: the latencies of its nodes (outside +dry+'s own graph)
        # that report one, summed (the right total for a chain of them).
        def self.latency_of(wet, dry)
          inside = dry.respond_to?(:graph) ? dry.graph.map(&:__id__).to_set : Set.new
          nodes = wet.respond_to?(:graph) ? wet.graph : []
          # (outputs of multi-output nodes, like Dynamics::Output, stand for their owner)
          owners = nodes.map { |n| o = n.instance_variable_get(:@owner); o.respond_to?(:latency) ? o : n }
          owners.uniq(&:__id__).sum do |n|
            next 0 if inside.include?(n.__id__) || !n.respond_to?(:latency)
            l = n.latency
            l.is_a?(Integer) && l > 0 ? l : 0
          end
        end
      end
    end
  end
end

module MB
  module Sound
    module Surface
      # What kind of value a parameter is, for an encoder's LED ring: a
      # device-independent kind from a Param (its type, range, and name),
      # which a Profile turns into its own ring style (BControl::Profile's
      # RING_STYLES).  Kept as data so it is there however rings end up
      # being set: today's base preset gives every encoder one fixed style
      # (a ring style is part of the preset: changing one means sending the
      # encoder's section again, a partial upload; Surface::Restyler
      # decides when, SETTINGS).
      #
      # The kinds follow the maintainer's look at a B-Control's rings
      # (2026-12-13, the eight styles side by side on the unit): "1-dot and
      # 2-dot are both OK for generic parameters.  Bar would be good for
      # volume levels, low-pass filter cutoffs.  Spread would be good for
      # bandwidth in octaves (higher is wider) or unison spread, etc.  Pan
      # is self-descriptive.  Quality is the reverse of spread (higher is
      # narrower).  Cutoff would be good for high-pass filter cutoffs (I
      # think the manual describes this backward).  Damping is reverse bar;
      # I can't think of a good interactive use, but it would be useful to
      # show anything that naturally moves counterclockwise or
      # right-to-left, like a visualization of compressor gain reduction."
      #
      #     Surface::RingStyle.kind(Param.declare(:cutoff, 2400.hz))               # => :generic (which filter?)
      #     Surface::RingStyle.kind(Param.declare(:cutoff, 2400.hz), filter: :highpass)  # => :highpass
      #     Surface::RingStyle.kind(Param.declare(:pan, 0.0, range: -1.0..1.0))   # => :pan
      module RingStyle
        # The kinds for controls, in the order they are tried, with what
        # they show.
        KINDS = {
          steps: 'a choice or stepped value: one dot',
          pan: 'centered (pan, balance, a curve\'s joint, a range around zero): from the center out to either side',
          width: 'wider as it rises (bandwidth in octaves, unison spread, stereo width, detune): out from the center',
          quality: 'narrower as it rises (Q, quality, resonance): in toward the center',
          level: 'a level or gain: a bar from the left',
          lowpass: "a low-pass filter's cutoff: a bar from the left",
          highpass: "a high-pass filter's cutoff: a bar from the right end",
          generic: 'anything else, a cutoff whose filter is not known among them: a fine position',
        }.freeze

        # Kinds for showing values, never offered for a control by #kind.
        DISPLAY_KINDS = {
          reduction: 'a value that moves right to left (a compressor\'s gain reduction): a reverse bar',
        }.freeze

        # When encoders change their ring styles (`surface.ring_styles =`;
        # the maintainer, 2026-12-13: "B+C as a setting, D opt-in").  Each
        # change is a partial upload: the ring blanks for ~55 ms and the
        # unit's fader motors engage audibly (measured on a B-Control).
        SETTINGS = {
          design: 'on DESIGN page changes (the faders move then anyway) and on focus changes',
          pages: 'on every page change, PERFORM and MIX encoder pages too',
          static: "never: the base preset's styles",
        }.freeze

        # Name parts that say a kind (checked after the Param's type).
        NAMES = {
          # (a joint: held at 0, a straight line at 0.5, smooth at 1)
          pan: /(\A|_)(pan|balance|bal|joint)(\z|_)/,
          width: /(\A|_)(width|spread|stereo|detune|bandwidth|bw|octaves)(\z|_)/,
          quality: /(\A|_)(resonance|reso|res|q|quality)(\z|_)/,
          level: /(\A|_)(level|gain|volume|vol|amp|mix|wet|dry|send)(\z|_)/,
          highpass: /(\A|_)(hp|hpf|highpass|high_pass|lowcut|low_cut)(\z|_)/,
          lowpass: /(\A|_)(lp|lpf|lowpass|low_pass|highcut|high_cut)(\z|_)/,
        }.freeze

        # Filter types (a filter's own words) that say which cutoff a
        # frequency param is.
        FILTERS = {
          lowpass: %i[lowpass low_pass lp lp4 lp1 lpf diode ladder],
          highpass: %i[highpass high_pass hp hp1 hpf],
        }.freeze

        module_function

        # The kind (a KINDS key) for +param+ (a MB::Sound::Param, or a
        # Symbol name), +filter+ the type of the filter the param belongs
        # to when the patch says (:lowpass, :highpass, ...).  A cutoff whose
        # filter can't be told is :generic.
        # +name+ is the name to read instead of the Param's own (a knob's
        # leaf: :"bass/cutoff" reads as cutoff).
        #
        # A Param::Ranged (`(30.0..110.0).at(51.3)`: an unbound literal's
        # would-be knob, Inspect::Bind#default) reads as the Param that knob
        # would have (surface-hands-on-2: the kit voice's unbound params
        # raised NoMethodError for #choices? after every first touch).
        def kind(param, filter: nil, name: nil)
          if param.is_a?(Param::Ranged)
            param = GraphNode::Knob::Spec.new(name: (name || :param).to_sym, default: param).param
          end
          return name_kind((name || param).to_s.downcase) || :generic unless param.respond_to?(:range)
          return :steps if param.choices? || param.stepped? || param.type == :boolean

          name = (name || param.name).to_s.downcase
          by_name = name_kind(name)
          return by_name if %i[pan width quality highpass lowpass].include?(by_name)
          return :pan if centered?(param)
          return :level if param.type == :decibels
          return filter_kind(filter) || :generic if param.type == :frequency || name.match?(/(\A|_)(cutoff|freq|frequency)(\z|_)/)

          by_name || :generic
        end

        # +kind+ (a Symbol of KINDS or DISPLAY_KINDS), or raises naming
        # them (with the nearest when it reads like a device's style name:
        # 'Bar', '2d', :spread).
        def check(kind)
          k = kind.is_a?(String) ? kind.downcase.to_sym : kind
          return k if KINDS.key?(k) || DISPLAY_KINDS.key?(k)

          near = ALIASES[k] || ALIASES[k.to_s.downcase.delete('-').to_sym]
          raise ArgumentError, "ring kinds are #{(KINDS.keys + DISPLAY_KINDS.keys).map(&:inspect).join(', ')} " \
                               "(got #{kind.inspect}#{"; did you mean #{near.inspect}?" if near})"
        end

        # Words people try for a kind (a device's style names among them).
        ALIASES = {
          bar: :level, volume: :level, gain: :level, spread: :width, sprd: :width, qual: :quality, q: :quality,
          resonance: :quality, cut: :highpass, damp: :reduction, '1d': :steps, '1dot': :steps, '2d': :generic,
          '12dot': :generic, dot: :generic, center: :pan, balance: :pan, cutoff: :lowpass,
        }.freeze

        # The kind a name alone says, or nil.
        def name_kind(name)
          NAMES.find { |_, re| name.match?(re) }&.first
        end

        # :lowpass or :highpass for a filter type, else nil.
        def filter_kind(filter)
          return nil if filter.nil?

          f = filter.to_s.downcase.to_sym
          FILTERS.find { |_, types| types.include?(f) }&.first
        end

        # True for a range around zero (-1..1, -12.db..12.db as numbers).
        def centered?(param)
          r = param.magnitude_range or return false
          lo, hi = r.begin.to_f, r.end.to_f
          lo < 0 && hi > 0 && (lo.abs - hi.abs).abs <= 0.05 * hi.abs
        rescue StandardError
          false
        end
      end
    end
  end
end

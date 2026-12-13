module MB
  module Sound
    module Surface
      # What kind of value a parameter is, for an encoder's LED ring: a
      # device-independent kind from a Param (its type, range, and name),
      # which a Profile turns into its own ring style (BControl::Profile's
      # RING_STYLES).  Kept as data so it is there however rings end up
      # being set: today's base preset gives every encoder one fixed style
      # (a ring style is part of the preset; changing it per page means
      # sending encoder sections again, which waits for the maintainer's
      # decision).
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
          pan: 'centered (pan, balance, a range around zero): from the center out to either side',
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

        # Name parts that say a kind (checked after the Param's type).
        NAMES = {
          pan: /(\A|_)(pan|balance|bal)(\z|_)/,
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
        def kind(param, filter: nil)
          return name_kind(param.to_s) || :generic unless param.respond_to?(:range)
          return :steps if param.choices? || param.stepped? || param.type == :boolean

          name = param.name.to_s.downcase
          by_name = name_kind(name)
          return by_name if %i[pan width quality highpass lowpass].include?(by_name)
          return :pan if centered?(param)
          return :level if param.type == :decibels
          return filter_kind(filter) || :generic if param.type == :frequency || name.match?(/(\A|_)(cutoff|freq|frequency)(\z|_)/)

          by_name || :generic
        end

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

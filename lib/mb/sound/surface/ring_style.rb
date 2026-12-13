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
      #     Surface::RingStyle.kind(Param.declare(:cutoff, 2400.hz))   # => :cutoff
      #     Surface::RingStyle.kind(Param.declare(:pan, 0.0, range: -1.0..1.0))  # => :pan
      module RingStyle
        # The kinds, in the order they are tried, with what they show.
        KINDS = {
          steps: 'a choice or stepped value: one dot',
          pan: 'centered (pan, balance, a range around zero): from the center out to either side',
          width: 'stereo width, spread, detune: from the center out to both sides',
          level: 'a level or gain: a bar from the left',
          cutoff: 'a filter cutoff or frequency',
          resonance: 'resonance or Q',
          damping: 'damping (a reverb\'s or a filter\'s)',
          generic: 'anything else: a fine two-dot position',
        }.freeze

        # Name parts that say a kind (checked after the Param's type).
        NAMES = {
          pan: /(\A|_)(pan|balance|bal)(\z|_)/,
          width: /(\A|_)(width|spread|stereo|detune)(\z|_)/,
          level: /(\A|_)(level|gain|volume|vol|amp|mix|wet|dry|send)(\z|_)/,
          resonance: /(\A|_)(resonance|reso|res|q|quality)(\z|_)/,
          damping: /(\A|_)(damping|damp)(\z|_)/,
          cutoff: /(\A|_)(cutoff|freq|frequency|tone)(\z|_)/,
        }.freeze

        module_function

        # The kind (a KINDS key) for +param+ (a MB::Sound::Param, or a
        # Symbol name).
        def kind(param)
          return name_kind(param.to_s) || :generic unless param.respond_to?(:range)
          return :steps if param.choices? || param.stepped? || param.type == :boolean

          name = param.name.to_s.downcase
          by_name = name_kind(name)
          return by_name if %i[pan width resonance damping].include?(by_name)
          return :pan if centered?(param)
          return :level if param.type == :decibels
          return :cutoff if param.type == :frequency

          by_name || :generic
        end

        # The kind a name alone says, or nil.
        def name_kind(name)
          NAMES.find { |_, re| name.match?(re) }&.first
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

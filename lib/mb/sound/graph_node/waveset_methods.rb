module MB
  module Sound
    module GraphNode
      # Waveset distortion's DSL method (GraphNode#wavesets), run per
      # channel.
      module WavesetMethods
        # Settings #wavesets takes (GraphNode::Wavesets).
        WAVESET_KEYS = %i[
          repeat omit_every omit_chance reverse_every reverse_chance shuffle shuffle_span shuffle_max average
          substitute multiply divide harmonics replace quirk band envelope envelope_units interpolate
          group min max hysteresis detect stretch seed
        ].freeze

        # Guesses with their working forms (fractions are keywords: the
        # maintainer, 2026-12-04).
        WAVESET_HINTS = {
          omit: 'omit_every: 3 (one unit of every 3), omit_every: [2, 5], or omit_chance: 0.3',
          reverse: 'reverse_every: 2, reverse_every: [1, 3], or reverse_chance: 0.5',
          average_of: 'average: 4',
          filter: 'band: 80..400 (units outside the band go silent)',
          envel: 'envelope: :rise (or :fall, :trough, :peak) with envelope_units: 4',
          harmonic: 'harmonics: [1, 0.5, 0.25]',
        }.freeze

        # Waveset distortion: cycles between zero crossings reshaped or moved
        # (Wavesets, after Wishart).
        #
        # Operations (GraphNode::Wavesets has the details): +repeat+ N,
        # +shuffle+ K (local: +shuffle_span+, +shuffle_max+), +average+ N,
        # +substitute+ (:sine, :triangle, :square, :saw, or a one-cycle
        # Numo array), +multiply+ k, +divide+ k.
        #
        # Fractions are keywords: +omit_every+ / +reverse_every+ n (one
        # unit of every n) or [a, b] (a of every b), +omit_chance+ /
        # +reverse_chance+ a probability.
        #
        # After the Composers Desktop Project's descriptions: +replace+ N
        # (the loudest of N fills them all), +harmonics+ [a1, a2, ...],
        # +band+ (a Range of Hz: units outside go silent), +quirk+ p (a
        # power curve per unit), +envelope+ (:rise, :fall, :trough, :peak
        # over +envelope_units+), +interpolate+ (repeats morph toward the
        # next unit).
        #
        # Segmenting: +hysteresis+, +detect+ (a sidechain), +min+, +max+,
        # +group+.  +stretch+ true plays every unit and lets the output run
        # long; otherwise the input's timeline is kept, #latency samples
        # late.
        #
        #     play voice.wavesets(repeat: 3)
        #     play bass.wavesets(substitute: :square, group: 2)       # an octave-down square
        #     play brk.wavesets(shuffle: 4, reverse_chance: 0.3, seed: 2)
        #     play bass.wavesets(omit_every: 3)                        # every third unit silent
        #     play line.wavesets(replace: 4, harmonics: [1, 0, 0.5])
        def wavesets(**settings)
          bad = settings.keys - WAVESET_KEYS
          unless bad.empty?
            k = bad[0]
            hint = WAVESET_HINTS[k]
            hint ||= DidYouMean::SpellChecker.new(dictionary: WAVESET_KEYS).correct(k).first&.then { |g| "#{g}:" }
            raise ArgumentError, "wavesets: unknown setting #{k.inspect}#{hint ? " (did you mean #{hint}?)" : ''}; settings: #{WAVESET_KEYS.map { |s| "#{s}:" }.join(' ')}"
          end
          Wavesets.new(self, **settings)
        end
      end
    end
  end
end

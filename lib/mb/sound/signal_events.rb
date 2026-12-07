module MB
  module Sound
    # Signal events: moments of a signal's shape (zero crossings, the peak
    # of each half-cycle, turning points, the fastest point of each swing,
    # level crossings, excursions past a limit, drum-like onsets) found
    # sample by sample at sub-sample times, and played as signals or notes.
    #
    #     ev = bass.detect(hysteresis: -40.db)       # a GraphNode::SignalDetector: outputs on one clock
    #     play ev.dry + ev.peak.ping(1200, decay: 0.05)
    #     play ev.flip.lp4(700) * 0.5                  # an octave divider (a Boss OC-2)
    #     kit(:acoustic).(ev.notes(:peak))             # a kick on every peak of the bass
    #     brk.on(:onset, level: 0.2) { |e| kick.play(e) * e.velocity }   # a sample on every hit
    #
    # The pieces: Detector (the per-channel core: hysteresis, holdoff,
    # sub-sample times, onsets), Hit (one detection and its attributes, for
    # notes and SignalEvents.find), GraphNode::SignalDetector (the bundle
    # of outputs behind GraphNode#detect), NoteSource and EventStream (the
    # detections as a MIDI::Stream: SignalDetector#notes), PitchFollower (a
    # pitch measured over several crossings), and the DSL in
    # GraphNode::SignalEventMethods (#detect, #on, the thin shortcuts).
    # Design note: design/notes/signal_events.md.
    module SignalEvents
      # Kinds by the names #notes and #on take: each a list of Detector
      # kinds (level kinds take their level from the +level:+ option).
      KINDS = {
        up: [:up], down: [:down], both: [:up, :down], crossings: [:up, :down], cross: [:up, :down],
        peak: [:peak], trough: [:trough], peaks: [:peak], troughs: [:trough], extremes: [:peak, :trough], extreme: [:peak, :trough],
        local_peak: [:local_peak], local_trough: [:local_trough], turns: [:local_peak, :local_trough], turn: [:local_peak, :local_trough],
        mid: [:mid_up, :mid_down], mid_up: [:mid_up], mid_down: [:mid_down], rise: [:mid_up], fall: [:mid_down],
        level: [:level_up], level_up: [:level_up], level_down: [:level_down],
        above: [:above], below: [:below], limit: [:above, :below],
        onset: [:onset], onsets: [:onset], hit: [:onset],
      }.freeze

      # A ratio from +value+ (Decibels, or a bare number read as the ratio
      # itself, e.g. 2 for +6 dB), checked to be above 1 (+what+ names it
      # in errors).
      def self.ratio(value, what)
        value = GraphNode.build_setting(value)
        r = value.is_a?(Decibels) ? value.to_f : value
        raise ArgumentError, "#{what} must be above 1 (or above 0.db; got #{value.inspect})" unless r.is_a?(Numeric) && r.real? && r > 1
        r.to_f
      end

      # Base kinds that need the turning point tracker.
      TURN_KINDS = %i[local_peak local_trough mid_up mid_down].freeze

      # Base kinds that read the +level:+ option.
      LEVEL_KINDS = %i[level_up level_down above below onset].freeze

      # The note each base kind plays unless told otherwise: General MIDI
      # drums, so a kit plays detections as they come (kicks on peaks and
      # onsets, snares on troughs, hats on crossings).
      NOTES = {
        onset: 36, peak: 36, trough: 38, up: 42, down: 44, mid_up: 37, mid_down: 39,
        local_peak: 41, local_trough: 43, level_up: 51, level_down: 53, above: 46, below: 49,
      }.freeze

      # Attributes a velocity, a poly pressure, or an impulse height can
      # come from, with the value that maps to 1 (a full-scale sine at
      # 100 Hz for slopes and turns; :hz maps 20 Hz..20 kHz onto 0..1 on a
      # log scale, and :pitch too).
      ATTRIBUTES = {
        amplitude: 1.0,
        value: 1.0,
        swing: 2.0,
        slope: 2 * Math::PI * 100,
        accel: (2 * Math::PI * 100)**2,
        hz: nil,
        pitch: nil,
      }.freeze

      # The default lookahead (the maintainer, 2026-12-04: "50ms for 20Hz?
      # Probably won't use live unless on a recorded/coded track"): long
      # enough for the peak of a 20 Hz half-cycle to land on its sample.
      LOOKAHEAD = 0.05

      # The note length unless told otherwise (limit kinds last as long as
      # their excursion).
      LENGTH = 0.03

      # The default onset re-arm hold and jump (see Detector#add_onset).
      ONSET_HOLD = 0.05
      ONSET_JUMP = Decibels.new(6)

      # Returns the base Detector kinds for the names in +names+ (see
      # KINDS), raising a did-you-mean error for unknown names.
      def self.kinds_of(names)
        names = names.flatten
        raise ArgumentError, "Name what to detect: #{KINDS.keys.map(&:inspect).join(', ')}" if names.empty?

        names.flat_map { |name|
          KINDS.fetch(name.to_sym) {
            guess = DidYouMean::SpellChecker.new(dictionary: KINDS.keys).correct(name.to_sym).first
            raise ArgumentError, "Unknown signal event #{name.inspect}#{guess ? " (did you mean #{guess.inspect}?)" : ''}; use #{KINDS.keys.map(&:inspect).join(', ')}"
          }
        }.uniq
      end

      # The base kind of a Detector kind key (:peak, or :onset for
      # [:onset, 0.2]).
      def self.base_kind(kind)
        kind.is_a?(Array) ? kind[0] : kind
      end

      # [attribute, scale] for a velocity, pressure, or heights option
      # (+what+ names it in errors): a Symbol from ATTRIBUTES (with
      # +scale+, the value mapping to 1, or its default), or a fixed
      # number.
      def self.attribute(attr, scale, what)
        return [attr.to_f, 1.0] if attr.is_a?(Numeric)

        unless ATTRIBUTES.key?(attr)
          guess = attr.is_a?(Symbol) && DidYouMean::SpellChecker.new(dictionary: ATTRIBUTES.keys).correct(attr).first
          raise ArgumentError, "#{what}: is one of #{ATTRIBUTES.keys.map(&:inspect).join(', ')} or a number (got #{attr.inspect})#{"; did you mean #{guess.inspect}?" if guess}"
        end
        [attr, (scale || ATTRIBUTES[attr] || 1.0).to_f]
      end

      # Finds the Hits in +data+ (a Sample, a Numo array, or an Array; the
      # first channel) offline, for slicing, analysis, and tests, sorted by
      # frame.  +kinds+ as for #notes (KINDS); +lookahead+ a length (0 by
      # default here: every Hit at its exact time, the frames late where
      # the detector knew them late); other options as for Detector, with
      # +level+, +jump+, and +hold+ for level kinds.
      #
      #     SignalEvents.find(sample, :up).map(&:time)   # rising zero crossings (fractional frames)
      def self.find(data, *kinds, lookahead: 0, sample_rate: nil, hysteresis: Detector::HYSTERESIS, holdoff: 0,
                    level: 0.5, jump: ONSET_JUMP, hold: ONSET_HOLD)
        if data.respond_to?(:data) && data.respond_to?(:sample_rate)
          sample_rate ||= data.sample_rate
          data = data.data(0)
        end
        sample_rate ||= 48000
        collector = Collector.new(kinds_of(kinds), sample_rate: sample_rate, lookahead: lookahead, hysteresis: hysteresis,
                                  holdoff: holdoff, level: level, jump: jump, hold: hold)
        collector.run(data)
        collector.finish
        collector.hits.sort_by { |h| [h.frame, h.time] }
      end
    end
  end
end

require_relative 'signal_events/detector'
require_relative 'signal_events/impulse_ring'
require_relative 'signal_events/hit'
require_relative 'signal_events/pitch_follower'
require_relative 'signal_events/collector'
require_relative 'signal_events/note_source'
require_relative 'signal_events/event_stream'

module MB
  module Sound
    module UI
      module Design
        # What `design` plays on a track that has no clip while nothing else
        # sounds (device model, slice 1; the maintainer, 2026-12-21: "Should
        # play something more interesting until the first note from somewhere
        # else or unless the track already has a clip"): a few bars in the
        # session's key, made by the library's generators for the kind of
        # sound: chords held under a pad, a line for a bass, a figure for a
        # pluck, a tune for a lead, a beat for drums.  The kind comes from
        # the track's and the instrument's names (PatchRender.role_of), else
        # from how the sound's envelope opens and holds (.style_of).
        #
        # The clip is written out (Clip#bake), so it saves as notes, and
        # plays from its first note at once, wherever the timeline is.  Its
        # seeds are fixed: it draws nothing from the session's.  It stops at
        # the first note from anywhere else (Session#watch_phrase).
        module Phrase
          # A phrase: its +clip+, its +style+ (a key of STYLES), and what
          # `design` says it plays.
          Made = Data.define(:style, :clip, :text)

          # What each style is, for the line `design` prints.
          STYLES = {
            chords: 'held chords', line: 'a bass line', figure: 'a plucked figure', tune: 'a tune', kick: 'a kick pattern', hits: 'a drum pattern', beat: 'a beat',
          }.freeze

          # A role's style.
          ROLE_STYLES = { kick: :kick, drums: :hits, bass: :line, pad: :chords, pluck: :figure, lead: :tune }.freeze

          # An attack this slow (seconds) needs held notes to be heard.
          SLOW_ATTACK = 0.15

          # A sound that falls to this share of its peak is a pluck.
          PLUCK_SUSTAIN = 0.2

          # The chords, as degrees of the key (from 1), two bars each under
          # a pad and a bar each elsewhere.
          CHORDS = [1, 6, 4, 5].freeze

          class << self
            # The style for track +name+ playing +instrument+ (as `design`
            # got it, or nil): by its names, else by the first amplitude
            # envelope in +graph+ (called for one only then), else a tune.
            def style_of(name, instrument, words: nil, graph: nil)
              return :beat if instrument.is_a?(Library::Entry) && instrument.kind == :kit
              role = PatchRender.role_of("#{name} #{words}")[:role]
              ROLE_STYLES[role] || envelope_style(graph&.call) || :tune
            end

            # The style an envelope asks for, or nil when it says nothing.
            def envelope_style(graph)
              env = first_envelope(graph) or return nil
              return :chords if settled(env.attack_time || env.attack) >= SLOW_ATTACK
              settled(env.sustain).abs <= PLUCK_SUSTAIN ? :figure : nil
            end

            # The phrase of +style+ in the session's key now.
            def make(style)
              clip = MB::Sound.keeping_random_state { send(:"make_#{style}") }
              key = MB::Sound.key
              text = "#{STYLES.fetch(style)}#{" in #{key}" unless %i[kick hits beat].include?(style)}"
              Made.new(style: style, clip: clip.named(:"design_#{style}"), text: text)
            end

            private

            # What setting +v+ (a number, or the nodes a note scales it with)
            # holds: a product's held factors, one that moves counting as 1.
            def settled(v)
              v = GraphNode.climb_tee_tree(v) if v.is_a?(GraphNode)
              return v.to_f if v.is_a?(Numeric)
              held = PatchRender.held_value(v)
              return held if held
              v.is_a?(GraphNode::Multiplier) ? v.sources.values.map { |x| settled(x) }.reduce(1.0, :*) : 1.0
            end

            def first_envelope(graph)
              return nil if graph.nil?
              nodes = graph.respond_to?(:outputs) ? graph.outputs : Array(graph)
              seen = nodes.flat_map { |n| n.is_a?(GraphNode) ? GraphNode.graph(n) : [] }
              synth = seen.find { |n| n.is_a?(Synth) }
              seen = Array(synth.lane_graphs.first).flat_map { |n| GraphNode.graph(n) } if synth
              seen.find { |n| n.is_a?(Envelope) && n.respond_to?(:attack_time) }
            end

            # Held sevenths, the root an octave under close upper voices.
            def make_chords
              sc = MB::Sound.scale
              rows = CHORDS.each_with_index.flat_map { |d, i|
                root, *upper = sc.chord(d - 1, 4)
                notes = [near(root, 48), *upper.map { |n| near(n, 62) }].uniq
                notes.each_with_index.map { |n, k| [i * 2r, 2 - 1/32r, n, k == 0 ? 0.6 : 0.5] }
              }
              MB::Sound.events(*rows, length: 8, loop: true, align: :launch)
            end

            # A line in eighths around the key's root, down where a bass is.
            def make_line
              s = MB::Sound
              root = near(s.scale.note(0), 35)
              c = s.motifs(s.scale.weights + s.chord(third?(s.scale) ? :min7 : :maj7, root: s.key.root).weights * 3, 8, step: Rational(1, 8), form: %i[a a b a], answer: { b: :a },
                           density: 0.6, vary: 0.1, mutate: 0, leap: 2, range: (root - 5)..(root + 12), around: root, legato: 0.75, velocity: 0.65..0.9, seed: 11)
              downbeats(written(c, 4), root)
            end

            # A figure in sixteenths over four chords.
            def make_figure
              s = MB::Sound
              c = s.motifs(s.progression(*CHORDS), 16, step: Rational(1, 16), form: %i[a a b a], answer: { b: :a }, density: 0.55, vary: 0.15, mutate: 0,
                           leap: 3, range: 57..81, around: 67, legato: 0.6, velocity: 0.45..0.85, seed: 5)
              written(c, 4)
            end

            # A tune in eighths over four chords, singing.
            def make_tune
              s = MB::Sound
              c = s.motifs(s.progression(*CHORDS), 8, step: Rational(1, 8), form: %i[a a b a], answer: { b: :a }, density: 0.45, vary: 0.15, mutate: 0,
                           leap: 2, range: 60..79, around: 67, legato: 0.95, velocity: 0.6..0.85, seed: 9)
              written(c, 4)
            end

            def make_kick = steps(36, [1, 0, 0, 0, 0, 0, 0.45, 0, 1, 0, 0, 0.35, 0, 0, 0.6, 0])

            def make_hits = steps(38, [0.5, 0, 0.3, 0, 1, 0, 0, 0.35, 0, 0.3, 0, 0, 1, 0, 0.4, 0.25])

            def make_beat
              c = MB::Sound.beats(16, seed: 4, swing: 0.54) {
                kick [1, 0, 0, 0, 0, 0, 0.6, 0, 1, 0, 0.5, 0, 0, 0, 0, 0], keep: [0, 8]
                snare [0, 0, 0, 0, 1, 0, 0, 0.2, 0, 0.2, 0, 0, 1, 0, 0, 0], keep: [4, 12]
                hat [0.9, 0.3, 0.8, 0.3] * 4, level: 0.6
              }
              written(c, 2)
            end

            def steps(note, levels)
              rows = levels.each_with_index.filter_map { |v, i| [Rational(i, 16), 1/16r, note, v * 0.9] if v > 0 }
              MB::Sound.events(*rows, length: 1, loop: true, align: :launch)
            end

            # Generator clip +c+ as plain notes, +cycles+ of its cycles long.
            def written(c, cycles) = c.bake(cycles: cycles) { |s| s }.loop(align: :launch)

            # +clip+ with its first note on +root+: a line that says where
            # home is.
            def downbeats(clip, root)
              first = clip.events.map(&:start).min
              rows = clip.events.map { |e| [e.start, e.length, e.start == first ? root : e.value, e.velocity] }
              rows << [0r, 1/8r * 0.75r, root, 0.9] if first > 0
              MB::Sound.events(*rows, length: clip.length, loop: true, align: :launch)
            end

            # Note number +n+ moved by octaves to the 12 semitones around
            # +center+.
            def near(n, center)
              n = Scale.root_number(n).round
              n + 12 * ((center - n) / 12.0).round
            end

            # True if the scale's third is minor.
            def third?(scale) = scale.include?(Scale.root_number(scale.note(0)).round + 3)
          end
        end
      end
    end
  end
end

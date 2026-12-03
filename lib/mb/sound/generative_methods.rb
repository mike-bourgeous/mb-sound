module MB
  module Sound
    # Console and script methods for the generative layer (MB::Sound::Generative,
    # design/notes/generative.md): probability scales and generator clips.
    # Included in MB::Sound.  See also SequenceMethods#melody, which draws
    # from probability scales too.
    module GenerativeMethods
      # A chord layer: the pitch classes of +notes+ (Notes, note numbers,
      # or names) as Generative::Weights at +weight+ each.  Named chords
      # make the same layers: `chord(:min7, root: :d).weights` (see
      # SequenceMethods#chord and Generative::Chord).
      #
      #     scale(:dorian, :d).weights.blur(0.1) + tones(D3, F3, A3, C4) * 1.2
      #     tones(*scale(:minor, :a).chord(0))   # the A minor triad
      def tones(*notes, weight: 1.0)
        Generative::Weights.tones(*notes, weight: weight)
      end

      # A probability scale from twelve weights, C first (see
      # Generative::Weights):
      #
      #     weights(4, 0, 1, 0, 2, 1, 0, 3, 0, 1, 0, 1)
      def weights(*pc)
        Generative::Weights[*pc]
      end

      # Probability scales that change over time (Generative::Harmony):
      # keyframes at clip positions (lengths such as 12.bars or 3.beats; 0
      # for the start; other plain numbers raise) of Weights, Scales,
      # Chords, or Arrays of notes, blended between (+curve:+ :linear,
      # :step, or a Curve name), optionally looping (+loop:+ a length).
      #
      #     harmony(0 => scale(:dorian, :d), 12.bars => scale(:dorian, :d), 20.bars => scale(:major, :f))
      #     harmony(0 => [D3, F3, A3], 1.bar => [As2, D3, F3], loop: 2.bars, curve: :step)
      #     harmony(0 => chord(:min7, root: :d), 1.bar => chord(:dom7, root: :g), loop: 2.bars, curve: :step)
      def harmony(keyframes = nil, curve: :linear, loop: nil, **positions)
        # harmony(0 => a, 12.bars => b) passes the keyframes as keywords
        # (non-Symbol keys); harmony({ ... }) as a Hash
        keyframes = keyframes ? keyframes.merge(positions) : positions
        bad = keyframes.keys.grep(Symbol)
        raise ArgumentError, "harmony's keys are positions (0, 12.bars), not names (got #{bad.map(&:inspect).join(', ')})" unless bad.empty?
        Generative::Harmony.new(keyframes, curve: curve, loop: loop).with_recipe(nil, :harmony, [keyframes], { curve: curve == :linear ? nil : curve, loop: loop }.compact)
      end

      # A chord progression on degrees of the session key's scale (gen-ux-1;
      # Generative::KeyFollow::Progression): +chords+ are degrees counted
      # from 1 like Roman numerals (`1, 6, 3, 7`), Roman numeral Symbols
      # (`:i, :VI, :III, :VII`; case is ignored: each chord is the scale's
      # own triad on that degree), or [chord, length] pairs; each lasts
      # +every+ (a bar by default) unless its pair says, and the
      # progression loops.  Generators (motifs, melody, strikes) take it as
      # their source: the scale's notes with the chord's tones weighted
      # +weight+ over them, held until the next chord (+curve:+ :step, or
      # :linear and other curves to blend into the next), re-voicing each
      # phrase into the chord where its notes start.  It follows the session
      # key live (`key :a, at: bar(9)` moves it), or +scale+ (a Scale; one
      # without a root follows the key's root in its own mode).
      #
      #     chords = progression(:i, :VI, :III, :VII)        # a bar each, in the session key
      #     bg :lead, ambient_koto_voice(motifs(chords, 8, range: A3..A5))
      #     progression([1, 2.bars], 4, 5, scale: scale(:dorian))
      def progression(*chords, every: 1.bar, scale: nil, weight: 1.5, curve: :step)
        scale = MB::Sound.scale if scale.nil?
        Generative::KeyFollow::Progression.new(chords, every: every, scale: scale, weight: weight, curve: curve)
          .with_recipe(nil, :progression, chords, {
            every: every == 1.bar ? nil : every, scale: scale.following == :key ? nil : scale,
            weight: weight == 1.5 ? nil : weight, curve: curve == :step ? nil : curve,
          }.compact)
      end

      # Counter-based dice for +seed+ and optional keys (Generative::Dice):
      # every draw is a pure function of the seed and its keys.
      #
      #     d = dice(3)
      #     d.rand(:kick, 5)        # the same Float every time
      def dice(seed = nil, *keys)
        Generative::Dice.new(seed.nil? ? MB::Sound.next_seed : seed, *keys)
      end

      # A generator clip (Sequence::Clip.generate): a loop of +length+ (a
      # Duration such as 2.bars, or Rational whole notes) whose events for
      # each cycle come from the block, called with the cycle number and
      # Dice for that cycle.  See Sequence::Clip.generate.
      #
      #     arp = generate(1.bar, values: scale(:minor, :a).notes(A3..A5)) { |cycle, dice|
      #       Array.new(8) { |i| [i * 1/8r, 1/16r, dice.pick(scale(:minor, :a).notes(A3..A5), :n, i), 0.7] }
      #     }
      #
      # Other keywords are options the block reads as keywords, decided
      # once per cycle at the cycle's decision point, +lead:+ (one beat by
      # default) before it starts: knobs steer the generator live, and
      # takes and renders replay the same decisions (G3; Generative::Steer).
      #
      #     knob :busy, 0.3
      #     hats = generate(1.bar, busy: knob(:busy), values: [F2s]) { |cycle, dice, busy:|
      #       16.times.filter_map { |i| [i * 1/16r, 1/32r, F2s, 0.6] if dice.rand(:hat, i) < busy }
      #     }
      #     turn :busy, 0.9, over: 8     # the hats fill in over 8 bars, a cycle at a time
      #
      # A scale without a root (or bare `scale`, a `progression`, or a value
      # built from them) given as an option follows the session key: the
      # block gets it resolved for each cycle (gen-ux-1).
      #
      #     arp = generate(1.bar, sc: scale(:minor)) { |cycle, dice, sc:|
      #       sc.notes(A3..A5).then { |n| Array.new(8) { |i| [i * 1/8r, 1/16r, dice.pick(n, :n, i), 0.7] } }
      #     }
      def generate(length, values: nil, seed: nil, name: nil, align: :timeline, reach: nil, lead: nil, **params, &block)
        raise ArgumentError, 'generate needs a block: { |cycle, dice| rows }' unless block
        Generative.check_block_keywords(block, params, %i[values seed name align reach lead], 'generate')
        # (scales without a root and values made from them follow the
        # session key: the block gets them resolved for each cycle; gen-ux-1)
        params = params.transform_values { |v| Generative::KeyFollow.follows?(v) ? Generative::KeyFollow::Param.new(v) : v }
        Sequence::Clip.generate(length, values: values, seed: seed, name: name, align: align, reach: reach, lead: lead, params: params, &block)
      end

      # A melody with phrase memory (Generative::Motifs): one motif per
      # letter of +form+ (Symbols; nil for a silent phrase), each a rhythm
      # on +steps+ steps of +step+ (+density+ of them start notes, strong
      # steps more often) and a contour along the scale notes of +source+
      # (Weights, a Harmony, a Scale, a Chord, a Field, or Harmony#over),
      # realized where each note starts, so motifs come back through chord
      # and key changes.  One phrase per cycle: the clip loops every phrase
      # and plays the form's letters in turn.
      #
      # +answer:+ letters answering others (call and response: the call's
      # rhythm, its contour mirrored in the second half, landing home);
      # +vary:+ how much repeats within a pass change (0..1); +mutate:+ the
      # chance per step and generation that a motif changes there, every
      # +evolve:+ passes of the form (changes stay within one step of the
      # first motif, so the tune grows but keeps its face); +leap:+ the
      # largest contour move in scale steps.  +range:+ (C3..C5 by default)
      # bounds the notes, +around:+ (the middle by default) is where the
      # motifs sit, +width:+ an optional bell (semitones) favoring notes
      # near +around:+ for blurred wrong notes and the field's register.
      #
      #     h = scale(:dorian, :d).weights + chord(:min7, root: :d).weights * 1.5
      #     lead = motifs(h, 8, step: 1.n8, form: %i[a a b a], answer: { b: :a }, range: A3..A5, around: D4, seed: 3)
      #     bg :lead, ambient_koto_voice(lead)
      #     motifs(key.blur(0.1) + chords * 1.5, 16, step: 1.n16, form: [:a, :b, :a, nil], evolve: 1)
      #
      # Steering (G3): +density:+, +vary:+, and +mutate:+ may be knobs or
      # other params, and +range:+ a choice of ranges
      # (`knob(:reg).choose(A2..A4, A3..A5)`), read once per phrase at its
      # decision point, +lead:+ (one beat) before it (Generative::Steer).
      # A steered density thins or fills the motifs around 0.5 (the same
      # notes come back at the same density; raising it only adds notes;
      # in a library generator, around the generator's default density, so
      # `L.gen.ambient_motif(density: knob(:busy))` at 0.1 plays the plain
      # 0.1 motifs);
      # a steered mutate is how far the motifs have wandered from their
      # first form.
      #
      #     knob :busy, 0.5
      #     knob :wander, 0.1
      #     lead = motifs(h, 8, density: knob(:busy), mutate: knob(:wander), evolve: 1)
      #     turn :busy, 0.9, over: 8
      #
      # Following the key (gen-ux-1, Generative::KeyFollow): a +source+ made
      # from a scale without a root (`scale(:phrygian)`), bare `scale`, a
      # `progression(...)`, or no source at all (`motifs(8)`: the session
      # key's scale) is read again for every phrase on the session key, so
      # the motifs keep their rhythm and contour and move with `key`, from
      # the phrase that starts where the change lands.
      #
      #     motifs(scale(:phrygian), 4, evolve: 1, range: C3..C6)
      #     motifs(progression(:i, :VI, :III, :VII), 8, range: A3..A5)
      def motifs(source = nil, steps = nil, step: 1.n8, form: %i[a a b a], answer: { b: :a }, density: 0.5, vary: 0.2, mutate: 0.15,
                 evolve: 2, leap: 3, range: nil, around: nil, width: nil, velocity: 0.55..0.85, legato: 0.9, seed: nil, align: :timeline, lead: nil)
        # `motifs(8)`: no source, so the session key (gen-ux-1)
        source, steps = nil, source if source.is_a?(Integer) && steps.nil?
        steps ||= 8
        source = Generative::KeyFollow.implicit if source.nil?
        follow = Generative::KeyFollow.follows?(source)
        snapshot = Generative::KeyFollow.resolve(source, Generative::KeyFollow.key_at(Session.existing&.now || Sequence.current_transport.position))
        raise ArgumentError, "motifs' steps is an Integer from 1 to 256 (got #{steps.inspect})" unless steps.is_a?(Integer) && steps.between?(1, 256)
        step = Generative.length_of(step, :step)
        unless form.is_a?(Array) && !form.empty? && form.length <= 64 && form.all? { |l| l.nil? || l.is_a?(Symbol) } && form.any?
          raise ArgumentError, "motifs' form is an Array of 1 to 64 letters (Symbols, nil for a silent phrase), like %i[a a b a] (got #{form.inspect})"
        end
        letters = form.compact.uniq
        # (ux-friction-1 round 2: his `answer: true`; the default answers b with a)
        raise ArgumentError, "motifs' answer: is a Hash of letter => the letter it answers, like { b: :a } (the default; {} for none) (got #{answer.inspect})" unless answer.is_a?(Hash)
        answer = answer.select { |k, _| letters.include?(k) }
        answer.each do |k, v|
          raise ArgumentError, "motifs' answer: letters are Symbols (got #{k.inspect} => #{v.inspect})" unless k.is_a?(Symbol) && v.is_a?(Symbol)
          raise ArgumentError, "#{k.inspect} can't answer itself" if k == v
          raise ArgumentError, "#{k.inspect} answers #{v.inspect}, which answers #{answer[v].inspect}: answers answer motifs (an answer to an answer is not supported)" if answer.key?(v)
        end
        { density: density, vary: vary, mutate: mutate }.each do |name, x|
          next if MIDI::Param.param?(x)
          next if x.is_a?(Numeric) && x.real? && x.between?(0, 1)
          # (ux-friction-1 round 2: the maintainer's `density: 0.2..1`)
          moving = x.is_a?(Range) ? "; to move it between #{x.begin} and #{x.end}: #{name}: knob(:#{name}), then turn :#{name}, 4.bars.lfo.at(#{x.begin}..#{x.end})" : ''
          raise ArgumentError, "motifs' #{name}: is from 0 to 1, or a knob or other param (got #{x.inspect})#{moving}"
        end
        ranges = Generative.steered_ranges(range, 'motifs')
        raise ArgumentError, "motifs' evolve: is a whole number of passes from 1 (got #{evolve.inspect})" unless evolve.is_a?(Integer) && evolve >= 1
        raise ArgumentError, "motifs' leap: is 1, 2, or 3 scale steps (got #{leap.inspect})" unless leap.is_a?(Integer) && leap.between?(1, 3)
        raise ArgumentError, "motifs' legato: is from 0.05 to 1 (got #{legato.inspect})" unless legato.is_a?(Numeric) && legato.real? && legato.between?(0.05, 1)
        raise ArgumentError, "motifs' velocity: is from 0 to 1, or a Range (got #{velocity.inspect})" unless velocity.is_a?(Range) || (velocity.is_a?(Numeric) && velocity.between?(0, 1))

        fields = ->(r, src = snapshot) {
          f = Generative.motif_field(src, range: r, around: ranges ? nil : around, width: width)
          n = Generative.notes_of(f)
          raise ArgumentError, "motifs' field has no notes#{r ? " in #{r}" : ''}#{Generative.empty_range_hint(src, r)}" if n.empty?
          [f, ranges || around.nil? ? (n.first + n.last) / 2r : Scale.root_number(around), n, f]
        }
        field, center, notes, f0 = fields.(ranges ? ranges.first : range)
        notes = ranges.flat_map { |r| fields.(r)[2] }.uniq.sort if ranges
        # (a source following the key may play any note in its range)
        notes = (ranges ? ranges.flat_map { |r| fields.(r)[3].notes } : f0.notes).uniq.sort if follow
        seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
        # (a steered density thins and fills around its home: a library
        # generator's default for it, else 0.5; Library::Generators.home)
        home = MIDI::Param.param?(density) ? Library::Generators.home(density) : nil
        m = Generative::Motifs.new(field, steps: steps, step: step, form: form.dup.freeze, answer: answer.freeze, density: density, vary: vary,
          mutate: mutate, evolve: evolve, leap: leap, around: center, velocity: velocity, legato: legato.rationalize(1r / 1024), seed: seed,
          fields: (ranges || follow) && ->(r, src) { fields.(ranges ? r : range, src || snapshot).first(2) }, home: home)
        params = { density: density, vary: vary, mutate: mutate, range: (range if ranges) }.select { |_, v| MIDI::Param.param?(v) }
        params[:key] = Generative::KeyFollow::Param.new(source) if follow
        unless params.empty?
          return Sequence::Clip.generate(m.length, values: notes, seed: seed, name: "motifs(seed: #{seed})", align: align, lead: lead, params: params) { |cycle, dice, **v|
            m.events(cycle, dice, **v)
          }
        end
        Sequence::Clip.generate(m.length, values: notes, seed: seed, name: "motifs(seed: #{seed})", align: align) { |cycle, dice| m.events(cycle, dice) }
      end

      # An evolving rhythm (Generative::Beats; G3): a generator clip of
      # rows of per-step hit probabilities, played by any drum kit
      # (`tr909(groove)`, `tr808`, kit-builder kits; Clip#values lists the
      # rows' notes) or, for rows with +notes:+, any synth.  In the block,
      # each row is a method named after a drum (`kick`, `snare`, `clap`,
      # `hat`, `open_hat`, `ride`, `cowbell`, `rim`, `low_tom`, ...; typos
      # raise with did-you-mean) taking a pattern (an Array of
      # probabilities, or `euclid(hits, steps)`) and options: +keep:+ steps
      # that never drift (anchors), +drift:+ how far the other steps'
      # probabilities wander (smoothly, over +over:+ hold blocks),
      # +mutate:+ how much a Euclidean row's hit count and rotation change,
      # +level:+, +energy: false+ (ignore the energy), +length:+ (steps).
      # `row :name, pattern, note: C2` or `notes: field` names other rows
      # (melodic rows walk the field's scale notes).  `fill every: 8,
      # snare: 0.7, low_tom: 0.3` raises those rows in the last beat of
      # every 8th cycle (`last:` a length; `energy: true` makes it longer
      # and denser as the energy rises).
      #
      # +energy+ (0..1; a number, a lambda of the cycle, or a knob) thins
      # below 0.5 and fills above it; draws are fixed per +hold+ block, so
      # raising the energy only adds hits and `hold: 2` plays each random
      # bar twice.  +groove+ is the velocity per step (an Array, cycled, or
      # a lambda of the step's 0...1 position), +swing+ (0.5 straight to
      # 0.75) delays odd steps, +humanize+ varies velocities.  A knob or
      # other param for +energy+ or +swing+ is read once per beat, for the
      # beat's start (a square LFO on the energy plays its own bars or
      # beats; Generative::Steer): +decide:+ sets how often (:beat by
      # default, :step, :bar, :cycle, or a length like 1.n8), +lead:+ how
      # long before each read the values must be known (0 by default: a
      # turn lands on the next beat; values known ahead, like LFOs and
      # ramps, are read for the beat's start whatever the lead).
      #
      #     knob :energy, 0.4
      #     groove = beats(16, hold: 2, swing: 0.54, energy: knob(:energy), seed: 5) do
      #       kick [1, 0, 0, 0] * 4, keep: [0, 4, 8, 12]
      #       clap [0, 0, 0, 0, 1, 0, 0, 0] * 2, keep: [4, 12], level: 0.9
      #       hat euclid(10, 16), mutate: 0.5, drift: 0.15, level: 0.75
      #       snare [0, 0, 0, 0.1] * 4, drift: 0.2, level: 0.55
      #       fill every: 8, snare: 0.7, low_tom: 0.3
      #     end
      #     bg :drums, tr909(groove)
      #     turn :energy, 0.9, over: 8     # a build, a beat at a time
      #     turn :energy, 2.bars.lfo.square.at(0.1..1)   # busy bar, sparse bar
      def beats(steps = 16, step: 1.n16, hold: 1, over: 8, energy: 0.5, swing: 0.5, groove: Generative::Beats::GROOVE, humanize: 0.08,
                seed: nil, align: :timeline, lead: 0, decide: :beat, &block)
        raise ArgumentError, 'beats needs a block of rows: beats(16) { kick [1, 0, 0, 0] * 4 }' unless block
        raise ArgumentError, "beats' steps is an Integer from 1 to 256 (got #{steps.inspect})" unless steps.is_a?(Integer) && steps.between?(1, 256)
        step = Generative.length_of(step, :step)
        raise ArgumentError, "beats' hold: is a whole number of cycles from 1 (got #{hold.inspect})" unless hold.is_a?(Integer) && hold >= 1
        raise ArgumentError, "beats' over: is a whole number of hold blocks from 1 (got #{over.inspect})" unless over.is_a?(Integer) && over >= 1
        unless energy.respond_to?(:call) || MIDI::Param.param?(energy) || (energy.is_a?(Numeric) && energy.between?(0, 1))
          raise ArgumentError, "beats' energy: is from 0 to 1, a knob or other param, or a lambda of the cycle (got #{energy.inspect})"
        end
        unless swing.respond_to?(:call) || MIDI::Param.param?(swing) || (swing.is_a?(Numeric) && swing.between?(0.5, 0.75))
          raise ArgumentError, "beats' swing: is from 0.5 (straight) to 0.75, or a knob or other param (got #{swing.inspect})"
        end
        raise ArgumentError, "beats' groove: is an Array of velocities or a lambda of the step's position (got #{groove.inspect})" unless groove.respond_to?(:call) || (groove.is_a?(Array) && !groove.empty?)
        raise ArgumentError, "beats' humanize: is from 0 to 1 (got #{humanize.inspect})" unless humanize.is_a?(Numeric) && humanize.between?(0, 1)
        # (how often steered values are read: a beat by default, capped at
        # the cycle so short cycles read once; :step is the step length)
        decide = step if decide == :step
        decide = :cycle if decide == :beat && step * steps <= 1r / 4
        Generative::Steer.unit_of(decide, step * steps, 'beats')

        builder = Generative::Beats::Builder.new(steps, step * steps)
        builder.instance_exec(&block)
        rows, fill = builder.__result
        raise ArgumentError, 'beats needs at least one row' if rows.empty? && fill.nil?
        if fill
          fill.rows.each_key do |name|
            next if rows.any? { |r| r.name == name }
            # A drum only in fills
            builder.row(name, [0], energy: false)
            rows = builder.__result[0]
          end
        end
        seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
        b = Generative::Beats.new(rows, steps: steps, step: step, hold: hold, over: over, energy: energy, swing: swing, groove: groove,
          humanize: humanize, fill: fill, seed: seed)
        reach = MB::M.max(b.length * 2, step * (steps + rows.map(&:length).max.ceil))
        params = { energy: energy, swing: swing }.select { |_, v| !v.respond_to?(:call) && MIDI::Param.param?(v) }
        # (how a morph cuts the beat: by drum and step; Generative::Morph)
        slots = Generative::Slots.of_beats(rows, step, hold)
        unless params.empty?
          return Sequence::Clip.generate(b.length, values: b.values, seed: seed, name: "beats(seed: #{seed})", align: align, reach: reach,
            lead: lead, decide: decide, params: params, slots: slots) { |cycle, dice, **v| b.events(cycle, dice, **v) }
        end
        Sequence::Clip.generate(b.length, values: b.values, seed: seed, name: "beats(seed: #{seed})", align: align, reach: reach, slots: slots) { |cycle, dice|
          b.events(cycle, dice)
        }
      end

      # An evolving rhythm for a melodic line (#beats with one row of
      # +notes+): +pattern+ is the per-step hit probability (an Array; for
      # Euclidean lines write `beats { row :line, euclid(5, 16), notes: h }`),
      # the notes a walk of the scale notes of
      # +source+ (Weights, a Harmony, a Scale, a Field, or Harmony#over)
      # where each hit starts; the other options as #beats.
      #
      #     bass = rhythm(h.over(D2..D3), [1, 0, 0.3, 0.6] * 4, energy: knob(:energy), hold: 2, length: 2)
      #     bg :bass, bass.synth { |v| v.hz.saw.lp4(600) * v.env(0.005, 0.2, 0.3, 0.1) }
      def rhythm(source, pattern = [1, 0, 0.4, 0] * 4, steps: nil, length: 1, drift: 0.15, keep: [0], level: 0.9, **options)
        steps ||= pattern.length
        beats(steps, **options) { row :line, pattern, notes: source, keep: keep, drift: drift, level: level, length: length }
      end

      # Break-chop phrases (Generative::Chops): a generator clip that
      # re-sequences +source+ a bar at a time, the way a jungle producer
      # chops a break.  +source+ is a drummer (a grid, a drum clip; a
      # `beats` clip's first cycle) played on any kit or over MIDI, or the
      # slices of a break (`breakbeat(:jungle).slices(32)`) played on a
      # sampler.  Bars walk the source's bars in turn, each a plain chop of
      # its bar (ties after the big hits, a ghost moved; the same each time
      # that bar comes back), with edits placed by +energy+ (0..1, or a
      # knob read for each bar's start) and a fill on the last bar of each
      # +phrase+ (8 bars by default).  Every bar is a list of chop steps in
      # the `chop` syntax, so a generated bar can be written down and played
      # with `chop` (Generative::Chops#bar).
      #
      # +edits+: :all (the default), an Array of the ones to use, or a Hash
      # of weights, from :reverse (a snare reversed into the next big hit),
      # :displace (a snare a sixteenth early), :double_kick, :stutter (a
      # hit repeated, a snare's echoed a third up), :climb (snares climbing
      # in pitch), :ghosts (ghost notes moved around); [] for none.  +fill+:
      # true (a pitched snare roll, or at higher energy the rising roll),
      # :roll, :rise, or false.  Pitched steps climb by degrees of the
      # session key's scale (following key changes), or of +scale+.
      # +roles+ says where the kicks, snares, and ghosts are: found from a
      # drummer's notes (GM kicks and snares; quiet snares are ghosts);
      # for slices a Hash (`roles: { kick: [0, 16], snare: [4, 12, 20, 28],
      # ghost: [7, 23] }`) or the drummer grid the break was played from,
      # known for the shipped breaks, else a backbeat guess.  +steps+ and
      # +step+ are a bar's steps (16 sixteenths).  +reverse+ and +pitch+ say
      # how reversed and pitched steps play on a drummer (Sequence::Chop:
      # by default as marks, which kits play pitched and, where the hit is
      # a sample, backwards, and synthesized drums swell); slices play
      # both for real.
      #
      #     drummer = grid(16, kick: 'X.....x...X..x..|X.....x..xX.....', snare: '....X..3.2..X..3|.2..X..3.2..X.32',
      #                        hat: 'x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.')
      #     bg :drums, kit(:acoustic).(chops(drummer, energy: knob(:energy), seed: 4))
      #     bg :breaks, chops(breakbeat(:jungle).slices(32), seed: 4)
      #     turn :energy, 0.9, over: 8     # more edits, the rising roll
      def chops(source, phrase: 8, energy: 0.5, edits: :all, fill: true, scale: nil, roles: nil, reverse: :mark, pitch: :mark, steps: 16, step: 1.n16,
                seed: nil, align: :timeline, lead: 0)
        raise ArgumentError, "chops' steps is an Integer from 2 to 256 (got #{steps.inspect})" unless steps.is_a?(Integer) && steps.between?(2, 256)
        step = Generative.length_of(step, :step)
        cycle = step * steps
        phrase = phrase.is_a?(Integer) ? phrase : Generative.length_of(phrase, :phrase, divisions: false) / cycle
        unless (phrase.is_a?(Integer) || phrase.denominator == 1) && phrase >= 1
          raise ArgumentError, "chops' phrase: is a whole number of bars from 1, like 8 or 8.bars (got #{phrase.inspect})"
        end
        phrase = phrase.to_i
        unless energy.respond_to?(:call) || MIDI::Param.param?(energy) || (energy.is_a?(Numeric) && energy.between?(0, 1))
          raise ArgumentError, "chops' energy: is from 0 to 1, a knob or other param, or a lambda of the bar (got #{energy.inspect})"
        end
        edits = Generative::Chops.edits_of(edits)
        unless fill == true || fill == false || Generative::Chops::FILLS.include?(fill)
          raise ArgumentError, "chops' fill: is true, false, or one of #{Generative::Chops::FILLS.map(&:inspect).join(', ')} (got #{fill.inspect})"
        end
        Sequence::Chop.check_options(reverse, pitch)
        raise ArgumentError, "chops' scale: is a Scale, like scale(:minor) (got #{scale.inspect})" unless scale.nil? || scale.is_a?(Scale)
        scale = Generative::KeyFollow.implicit if scale.nil?
        follow = Generative::KeyFollow.follows?(scale)
        seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)

        c = Generative::Chops.new(source, steps: steps, step: step, phrase: phrase, energy: energy, fill: fill, edits: edits,
          reverse: reverse, pitch: pitch, roles: roles, seed: seed)
        params = { energy: energy }.select { |_, v| !v.respond_to?(:call) && MIDI::Param.param?(v) }
        params[:key] = Generative::KeyFollow::Param.new(scale) if follow
        name = "chops(seed: #{seed})"
        # (the marks later bars may carry, for kits built for the clip)
        marks = source.is_a?(Sample::Slices) ? [:pitch] : [(:pitch if pitch == :mark), (:reverse if reverse == :mark)].compact
        marks = nil if marks.empty?
        clip =
          if params.empty?
            Sequence::Clip.generate(cycle, values: c.values, seed: seed, name: name, align: align, marks: marks) { |n, dice| c.events(n, dice, key: scale) }
          else
            Sequence::Clip.generate(cycle, values: c.values, seed: seed, name: name, align: align, lead: lead, params: params, marks: marks) { |n, dice, **v|
              c.events(n, dice, **{ key: scale }.merge(v))
            }
          end
        player = source.is_a?(Sample::Slices) ? source : source.instrument
        player ? clip.played_by(player) : clip
      end
      alias chop_phrases chops

      # Sparse generated hits (Generative::Strikes): on each step of
      # +every+, a strike with probability +chance+ (a number, or a lambda
      # of the cycle), none within +gap+ steps after another candidate, its
      # note drawn from +field+ (a Field, Harmony#over, Weights, Harmony,
      # or Scale) and sharpened by +sharpen+.  A looping clip of +length+
      # per cycle; notes last +note+ (one step by default).
      #
      #     bowls = strikes(harmony.over(A2..A4, around: D3), every: 1.n4, chance: 0.2, gap: 3, seed: 2)
      #     bg :bowls, bowls.synth(voices: 4) { |v| v.hz.sine * v.env(0.005, 4, 0, 4) }
      #
      # A moving +chance+ (`knob(:rain)`, `cc(1)`, a tempo LFO) is read once
      # per cycle at its decision point, +lead:+ (one beat, or the cycle if
      # shorter) before the cycle (G3; Generative::Steer).
      #
      # Without a +field+, the strikes draw from the session key's scale;
      # a field made from a scale without a root (`scale(:dorian).weights.
      # over(A2..A4)`) or a progression follows the session key, cycle by
      # cycle (gen-ux-1, Generative::KeyFollow).
      def strikes(field = nil, every: 1.n4, length: 1.bar, chance: 0.25, gap: 2, sharpen: 2, velocity: 0.5..0.9, note: nil, seed: nil, align: :timeline, lead: nil)
        # (no field: the session key; a field following the key is read
        # for every cycle; gen-ux-1)
        field = Generative::KeyFollow.implicit if field.nil?
        follow = Generative::KeyFollow.follows?(field)
        given = field
        field = Generative::KeyFollow.resolve(field, Generative::KeyFollow.key_at(Session.existing&.now || Sequence.current_transport.position))
        every = Generative.length_of(every, :every)
        length = Generative.length_of(length, :length)
        note = note ? Generative.length_of(note, :note) : every
        moving = !chance.respond_to?(:call) && MIDI::Param.param?(chance)
        raise ArgumentError, "strikes' chance is from 0 to 1, a knob or other param, or a lambda of the cycle (got #{chance.inspect})" unless moving || chance.respond_to?(:call) || (chance.is_a?(Numeric) && chance.between?(0, 1))
        raise ArgumentError, "strikes' gap is an Integer number of steps from 1 to 64 (got #{gap.inspect})" unless gap.is_a?(Integer) && gap.between?(1, 64)
        raise ArgumentError, "strikes' sharpen is a positive number (got #{sharpen.inspect})" unless sharpen.is_a?(Numeric) && sharpen > 0

        seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
        source = Generative.field(field)
        s = Generative::Strikes.new(source, every: every, length: length, chance: chance, gap: gap, sharpen: sharpen,
          velocity: velocity, note_length: note, seed: seed)
        if moving || follow
          params = moving ? { chance: chance } : {}
          params[:key] = Generative::KeyFollow::Param.new(given) if follow
          values = follow ? source.notes : Generative.notes_of(source)
          return Sequence::Clip.generate(length, values: values, seed: seed, name: "strikes(seed: #{seed})", align: align,
            reach: MB::M.max(length * 2, length + note), lead: lead, params: params) { |cycle, dice, **v| s.events(cycle, dice, **v) }
        end
        Sequence::Clip.generate(length, values: Generative.notes_of(source), seed: seed, name: "strikes(seed: #{seed})", align: align,
          reach: MB::M.max(length * 2, length + note)) { |cycle, dice| s.events(cycle, dice) }
      end

      # A Markov chain over section names for long forms (G4;
      # Generative::Markov): each state with the states that may follow it
      # and their weights (`outro: {}` ends the chain; pair keys
      # `[before, state] => { ... }` make it second order; weights may be
      # knobs, read where the form decides).  +start+ is the first state
      # (the first rule's by default).  Counter-based draws: a pure
      # function of +seed+.
      #
      #     moods = markov(still: { drift: 3, hush: 1 }, drift: { bloom: 3, still: 1 },
      #                    bloom: { hush: 2, drift: 1 }, hush: { still: 1 }, seed: 7)
      #     moods.take(8)                                       # the first 8 states
      #     play_form moods.flow(still: 6, drift: 4..8, bloom: 8, hush: 4)   # forever
      #     flow { intro 8; generate moods, sections: 6, still: 6, drift: 8, bloom: 8, hush: 4; outro 8 }
      def markov(rules = nil, start: nil, seed: nil, **more_rules)
        rules = (rules || {}).merge(more_rules)
        Generative::Markov.new(rules, start: start, seed: seed.nil? ? MB::Sound.next_seed : seed)
      end

      # A stochastic L-system over section names (G4; Generative::LSystem):
      # +axiom+ (a word: an Array of Symbols) rewritten +generations+
      # times by +rules+ (symbol => a word, or a Hash of words => weights),
      # self-similar like a plant.  Symbols left with a rule (nonterminals)
      # and no length are skipped in flows.  +vary: true+ grows a new word
      # for each visit of a flow's generate step.
      #
      #     song = lsystem(%i[intro body outro],
      #                    body: { %i[build drop body] => 2, %i[build drop breakdown drop2] => 1 },
      #                    generations: 3, seed: 5)
      #     song.word
      #     play_form song.flow(intro: 16, build: 8, drop: [16, 32], breakdown: 16, drop2: 32, outro: 16)
      def lsystem(axiom, rules = nil, generations: 2, seed: nil, vary: false, **more_rules)
        rules = (rules || {}).merge(more_rules)
        Generative::LSystem.new(axiom, rules, generations: generations, seed: seed.nil? ? MB::Sound.next_seed : seed, vary: vary)
      end
    end
  end
end

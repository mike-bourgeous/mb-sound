module MB
  module Sound
    module Library
      # What `play entry` and `audition entry` play (Entry#to_playable;
      # library-instruments-1, audition-1, ui-scaffold-1): the maintainer's
      # guesses `play L.fx.bar`, `play L.inst.x`.  Instruments play a demo
      # phrase (struck ones moved toward their resonator's typical pitch;
      # booms one hit; melodic 808s an 808 line; basses a bass line), kits a beat, resonator
      # effects one strike of their struck instrument (Struck), clips on
      # their instrument, other effects their
      # first Listening Bench material, the audition mix (Library::Bench,
      # audition-1, library-2), mastering chains the same mix through
      # them, envelope presets a triangle and some noise shaped by them,
      # generators their clip on their instrument for 8 bars, section
      # chains a sketch (a bar and a chord a section; lib-gen-1); the rest
      # say what to do with them.
      module Audition
        # A beat for kit entries.
        KIT_DEMO = { kick: 'x...x...x...x...', snare: '....x.......x...', closed_hat: 'x.x.x.x.x.x.x.xx' }.freeze

        # The level of an audition on MAIN (`audition` when the output has
        # no CUE): under the set, so a loud preset doesn't jump out.
        MAIN_GAIN = -6.db

        # Envelope times (attack, decay, sustain, release) envelope presets
        # play with.
        ENVELOPE_DEMO = [0.01, 0.3, 0.6, 0.5].freeze

        # Instruments whose demo phrase and Bench phrases are played with a
        # keyboard player's feel (#feel), where the instrument once
        # humanized its own input (humanize-feel-1, 2026-12-05).
        # Instruments never move notes in time on their input, since live
        # input can't look ahead (the maintainer, 2026-12-03;
        # live_clip_spec), so the feel goes on the clips that feed them,
        # and live playing stays as played.  The maintainer: "build
        # humanize into the right places where it would have existed on the
        # instrument before", then "a very light strum+reduced humanize
        # might be good enough for now".
        FELT = %i[fm_ep].freeze

        # The feel's strum: each chord rolled from its first note to its
        # last over this length, in this direction (MIDI::Stream#strum).
        FEEL_STRUM = [MB::Sound::Length::Seconds.new(0.006), :down].freeze

        # The feel's humanize: every note moved up to this much either way
        # after the strum (Sequence::Clip#humanize; half the library's
        # default), so a looping clip draws new offsets each cycle while
        # its strum stays.
        FEEL_HUMANIZE = MB::Sound::Length::Seconds.new(0.002)

        # What `audition` started (see LibraryMethods#audition): +path+ the
        # entry's head path, +what+ it plays, +where+ (:cue or :main), the
        # journal +change+.  Prints as one line.
        Started = Data.define(:path, :what, :where, :change) do
          def to_s
            where_text = where == :cue ? 'on CUE' : "on MAIN at #{Audition::MAIN_GAIN.decibels.round} dB (no CUE on this output)"
            note = change.data[:shown_note] if change.respond_to?(:data) && change.data.is_a?(Hash)
            "audition #{path}: #{what}, #{where_text}#{"; #{note}" if note}; audition off stops it"
          end

          include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
          def inspect = "#<#{self}>"
        end

        module_function

        # True if instrument +entry+ plays its phrases with the feel (FELT).
        def felt?(entry) = entry.kind == :instrument && FELT.include?(entry.name)

        # +clip+ with the feel for an instrument in FELT (see there): its
        # chords strummed (FEEL_STRUM, baked into the clip), then every note
        # humanized (FEEL_HUMANIZE, seeded from MB::Sound's seed, so
        # `with_seed` rebuilds it); else +clip+ itself.  Kits, grids, and
        # other sources pass unchanged.
        def feel(entry, clip)
          return clip unless felt?(entry) && clip.is_a?(Sequence::Clip)
          clip.bake(MB::Sound.strum(*FEEL_STRUM)).humanize(FEEL_HUMANIZE, seed: MB::Sound.next_seed)
        end

        # The feel in words, for Bench notes: "strummed 6 ms down,
        # humanized +/-2 ms".
        def feel_words
          ms = ->(length) { (length.to_f * 1000).round(1).to_s.delete_suffix('.0') }
          "strummed #{ms.(FEEL_STRUM[0])} ms #{FEEL_STRUM[1]}, humanized +/-#{ms.(FEEL_HUMANIZE)} ms"
        end

        # True if instrument +entry+ is a bass (the Bench's role for it): it
        # plays Audition.bass_phrase, in its register, not the demo phrase
        # from C4 (the maintainer, 2026-12-24: "The wobble bass audition
        # doesn't audition at bass range").  Its tags and name say so
        # first: the genre templates that play it take a second to load.
        def bass?(entry)
          return false unless entry.kind == :instrument && !%i[struck boom].include?(entry.family)
          (Bench.role_in([*entry.tags, *entry.name_words]) || Bench.role_of(entry)) == :bass
        end

        # Two bars for a bass: a line in eighths around A1 (55 Hz), then A1
        # held for a bar, where a slow filter or a wobble shows.
        def bass_phrase
          a1, a2, c2, g1, e1 = %i[A1 A2 C2 G1 E1].map { |n| MB::Sound.const_get(n) }
          MB::Sound.seq(a1, a1, a2, a1, c2, a1, g1, e1, key: nil).n8 | MB::Sound.seq(a1.n1, key: nil)
        end

        # The rows of +rows+ (a grid's { row => pattern }) that kit entry
        # +entry+ plays: all of them, or for an entry listing its voices
        # (settings[:voices]: a one-voice design such as
        # L.kit.fit909_kick) only those, else the first row on its first
        # voice.
        def kit_rows(entry, rows)
          voices = entry.settings.is_a?(Hash) && entry.settings[:voices]
          return rows unless voices
          kept = rows.slice(*voices)
          kept.empty? ? { voices.first => rows.values.first } : kept
        end

        # A Playable::Graph (or something Playable.graph takes) for +entry+;
        # raises Playable::Unplayable with a working spelling otherwise.
        def playable(entry)
          path = entry.head_path
          if (st = Struck.entry_for(entry))
            if entry.kind == :effect
              return Playable.wrap(entry.ping, "#{path} struck once (#{st.head_path} at #{Struck.home_note(st.name).name})", true,
                "a resonator rings when struck: #{path}.ping(C5) strikes it at a note, #{st.head_path}.(clip) plays it from notes")
            end
            return Playable.wrap(st.(Struck.phrase(st.name)), "#{path} playing a demo phrase", true,
              "a struck instrument plays notes: #{path}.(clip), track :x, #{path}")
          end

          if entry.family == :boom
            return Playable.wrap(entry.ping, "#{path} hit once (at #{Boom.home_note(entry.name).name})", true,
              "a boom hits once per note: #{path}.ping(E1) hits at a note, #{path}.(clip) plays it from notes, track :fx, #{path}")
          end

          if entry.family == :bass808
            # (a bass line in its register, slides included, not the demo
            # phrase two octaves up)
            return Playable.wrap(entry.(Bass808.phrase), "#{path} playing an 808 line in E (slides into A1 and from D2 down to E1)", true,
              "an 808 plays notes, gliding into slides: #{path}.(seq(E1.n4, (~G1).n4, A1.n2)), or track :bass, #{path}")
          end

          case entry.kind
          when :instrument
            if bass?(entry)
              return Playable.wrap(entry.(bass_phrase), "#{path} playing a bass line in A", true,
                "a bass plays notes: #{path}.(seq(A1.n4, C2.n4, E1.n2)), or track :bass, #{path}")
            end
            begin
              Playable.wrap(entry.(feel(entry, Playable.demo_phrase)), "#{path} playing a demo phrase", true,
                "an instrument plays notes: #{path}.(clip), or track :x, #{path}")
            rescue SourceMismatch, GraphIO::LoadError => e
              # (a drum instrument plays none of the phrase's notes: the
              # kit beat; ux-friction-4, `bg :drums, L.inst.funk_kit` raised
              # "Nothing in Clip(...) plays a TR-808 voice")
              raise unless e.is_a?(SourceMismatch) || e.cause.is_a?(SourceMismatch)
              Playable.wrap(entry.(MB::Sound.grid(16, **KIT_DEMO).to_clip), "#{path} playing a beat", true,
                "a drum instrument plays drum notes: #{path}.(clip), or track :drums, #{path}")
            end
          when :kit
            # (SoundFont kits play clips, not grids: `play L.kit.jazz` and
            # `bg :x, L.kit.jazz` raised "Cannot make a MIDI stream from
            # #<Kit ...>"; ux-friction-4)
            beat = MB::Sound.grid(16, **kit_rows(entry, KIT_DEMO))
            beat = beat.to_clip if entry.family == :installed
            Playable.wrap(entry.(beat), "#{path} playing a beat", true,
              "a kit plays a grid: #{path}.(grid(16, kick: 'x...'))")
          when :clip
            entry.call
          when :generator
            Generators.demo(entry)
          when :flow
            Generators.sketch(entry)
          when :effect
            Playable.wrap(entry.audition(:mix), "#{path} on the audition mix (beat and bass, pluck, pad, then its tail)", true,
              "an effect processes a sound: #{path}.audition(:arp), (:break), or (:pad) for the other Bench materials, sig.then(&#{path}) on any sound")
          when :master
            # (the Bench has no mastering sets: the effects' audition mix through the chain)
            Playable.wrap(entry.(Bench.effect_material(:mix).build), "#{path} on the audition mix", true,
              "a mastering chain ends the master: master #{entry.name.inspect}, or mix.then(&#{path})")
          when :envelope
            env = entry.family == :env_curve ? MB::Sound.adsr(*ENVELOPE_DEMO, curve: entry.name) : MB::Sound.public_send(entry.name, *ENVELOPE_DEMO)
            g = Playable.graph(env)
            Playable::Graph.new(nodes: g.nodes, description: "#{path} shaping a triangle and some noise", ends: true,
                                note: "an envelope shapes a sound: 220.hz.saw * #{entry.family == :env_curve ? "adsr(0.01, 0.3, 0.6, 0.5, curve: #{entry.name.inspect})" : entry.to_ruby}")
          else
            raise Playable::Unplayable, "#{path} is a #{entry.kind} (#{entry.label}): nothing to play by itself"
          end
        end

        # The Entry +what+ names for `audition`: an Entry, or a Symbol
        # naming one entry (any family; L.all's words).  Raises
        # ArgumentError with the choices when a name is ambiguous or
        # unknown.
        def entry_for(what)
          return what if what.is_a?(Entry)
          raise ArgumentError, "audition takes a library entry (L.inst.dnb.dnb_reese, L.fx.reverb.hall) or its name (got #{what.inspect})" unless what.is_a?(Symbol)
          found = Heads::Query.new(nil, path: 'L.all').word(what)
          return found if found.is_a?(Entry)
          raise ArgumentError, "audition #{what.inspect}: #{found.size} entries are named or tagged #{what} (#{found.first(6).map(&:head_path).join(', ')}#{found.size > 6 ? ', ...' : ''}): give one"
        rescue KeyError => e
          raise ArgumentError, "audition #{what.inspect}: #{e.message}"
        end

        # The loudness a sound's audition plays at (`audition 'kick.wav'`;
        # hand-tune-3, the tuner's references): the library instruments'
        # level on their demo phrases (Struck::LEVELS, the init voice).
        SOUND_LUFS = -20.0

        # Quarter notes `audition entry, note: C2` plays (one bar at 4/4).
        NOTE_REPEATS = 4

        # [a Playable::Graph playing sound +source+ (a file path or a
        # Sample) once, its gain in dB]: the gain brings its integrated
        # loudness over its first seconds (Reference::MATCH_SECONDS at
        # most) to +lufs+ (SOUND_LUFS by default; a silent sound plays at
        # unity).
        def sound(source, lufs: nil)
          sample = source.is_a?(Sample) ? source : Sample[source.to_s]
          secs = sample.seconds.to_f.clamp(Reference::MIN_SECONDS, Reference::MATCH_SECONDS)
          l = Reference.lufs(sample.to_a.map { |c| c[0...(secs * sample.sample_rate).round] }, sample.sample_rate)
          db = l.finite? ? ((lufs || SOUND_LUFS) - l).clamp(-60.0, 24.0) : 0.0
          name = source.is_a?(Sample) ? (sample.name || 'a Sample').to_s : File.basename(source.to_s)
          g = Playable.graph(sample.node)
          gain = Decibels.new(db).to_f
          what = l.finite? ? "#{name} once at #{format('%.1f', lufs || SOUND_LUFS)} LUFS (#{format('%+.1f', db)} dB)" : "#{name} once (silent over its first #{secs.round(2)} s)"
          [Playable::Graph.new(nodes: g.nodes.map { |n| n * gain }, description: what, ends: true, note: "a sound: audition 'file.wav', lufs: -18"), db]
        end

        # A Playable::Graph of instrument or kit +entry+ playing +note+ (a
        # Note or MIDI number) NOTE_REPEATS times as quarter notes, ending
        # after them (the tuner auditions a synth on its reference's note).
        def on_note(entry, note, label: nil)
          n = note.is_a?(Note) ? note : Note.new(note.to_i)
          clip = MB::Sound.seq(*Array.new(NOTE_REPEATS, n.number), key: nil).n4
          path = label || (entry.head_path rescue entry.name.to_s)
          Playable.wrap(entry.(clip), "#{path} playing #{n.name} #{NOTE_REPEATS} times", true, "an instrument on one note: audition #{path}, note: #{n.name}")
        end
      end
    end
  end
end

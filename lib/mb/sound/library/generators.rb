require 'weakref'

module MB
  module Sound
    module Library
      # Generators in the library (lib-gen-1, 2026-10-31; the maintainer:
      # "I'd like our existing generators from demos and songs to be in the
      # library as generators", heads "L.gen + L.flow (rename form to flow)
      # for now"): clip generators (kind and family :generator, under
      # L.gen: motifs, beats, strikes, melodies, generate blocks, the note
      # material for a track) and section chains (kind and family :flow,
      # under L.flow: markov and lsystem sources that drive a flow).
      #
      #     L.gen.beat.techno                                  # the Entry
      #     L.gen.beat.techno(seed: 3, energy: knob(:energy))  # its Clip
      #     L.gen.beat.techno.()                               # the Clip at the entry's defaults (prints L.gen.beat.techno(seed: 5))
      #     track :drums, L.gen.beat.techno                    # on its kit (the TR-909), energy the knob :"drums/energy"
      #     track :lead, L.gen.phrygian_motif, :tine_piano     # on another instrument
      #     flow L.flow.techno_chain                           # the chain over this session's scenes
      #     L.flow.techno_chain(seed: 4)                       # the chain, reseeded
      #
      # Each entry's builder runs its block with the entry's params (Params
      # with defaults; given keywords replace them, unknown ones raise with
      # did-you-mean), and records the call on what it built, so recipes,
      # graph documents, set documents, and template code print it back
      # as `L.gen.beat.techno(seed: 3, energy: energy)` (the defaults with
      # their seed: `L.gen.beat.techno(seed: 5)`) and load it again (the
      # loader walks `L.gen`/`L.flow` chains, GraphIO::Registry).  On a
      # track, the steering params a call leaves out are the track's knobs
      # (.track_clip).
      #
      # Shipped generators are defined in code beside what plays them (the
      # genre templates' chains and clips in lib/mb/sound/genre/*.rb, the
      # demo songs' in lib/mb/sound/library/generators/*.rb), so the
      # templates and scripts read them from the library: one source.
      # Library files hold the user's (`generator :x do |seed: 1| ... end`,
      # `flow :x, bars: { ... } do |seed: 1| markov(...) end`; FileLoader).
      module Generators
        # The receiver of a recorded entry call, printed as its text
        # ("L.gen.beat" in `L.gen.beat.techno(seed: 3)`; RubyWriter and
        # RubyValue print it; the graph document loader reads the chain
        # back through the heads).
        Path = Data.define(:text) do
          def to_s = text
          include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
          def inspect = text
          def to_ruby = text
        end

        # What an entry call built (see .origin): the +entry+ and the
        # keywords it was given.
        Built = Data.define(:entry, :kwargs)

        # Descriptions of params by name (an entry's own +describe:+ wins).
        DESCRIPTIONS = {
          seed: 'The seed of the draws (another seed, another line)',
          harmony: 'The probability scale the notes are drawn from (Weights, a Harmony, a Field)',
          scale: 'The scale the notes walk',
          energy: 'How busy: 0 nearly nothing, 0.5 as written, 1 everything (read each beat)',
          density: 'How many steps start a note (read once a cycle)',
          mutate: 'How far the motifs drift from their first form (read once a cycle)',
          vary: 'How much repeats within a pass vary',
          range: 'The register',
          around: 'The note the line centers on',
          chance: 'The chance of a strike on each step',
          blur: 'How far the scale blurs into wrong notes',
          leap: 'The largest move, in scale steps',
        }.freeze

        # Clips built by entries => Built (keys weak: an entry call never
        # keeps what it built alive; values strong: an ObjectSpace::WeakMap
        # would let the Built go at the next GC; clips compare by identity).
        # Sources keep theirs in @origin (they compare by their chains).
        ORIGINS = ObjectSpace::WeakKeyMap.new

        # The repository root, for entry locations.
        ROOT = File.expand_path('../../../..', __dir__)

        # Note names (A3, Fs2) in code inside a module of its own, as
        # MB::Sound itself resolves them: `extend NoteNames` (Ruby asks the
        # innermost module of the code for a missing constant).
        module NoteNames
          def const_missing(name)
            return super unless name != :Note && MB::Sound::Note.name?(name)
            MB::Sound.const_get(name)
          end
        end
        extend NoteNames

        module_function

        # Registers a clip generator +name+ (an L.gen entry): +block+ takes
        # the params as keywords and returns a Clip.  +params+ is a Proc
        # (run in MB::Sound once, when the params are first read) giving
        # { name => default } (`(0.0..1.0).at(0.5)` for a ranged one);
        # +describe+ overrides DESCRIPTIONS; +instrument+ (an instrument or
        # kit name, e.g. :tr909) is what plays it on a track given no other
        # and in `play`/`audition`.
        # +family+ puts it in a sub-namespace of L.gen (:beat for
        # L.gen.beat.rock; see .beat).
        def generator(name, tags: [], about: nil, instrument: nil, family: :generator, params: -> { {} }, describe: {}, &block)
          define(:generator, name, tags: tags, about: about, params: params, describe: describe, settings: { instrument: instrument },
                 family: family, block: block)
        end

        # Registers a drum beat generator +name+ in the L.gen.beat family
        # (drum-gen-1, the maintainer's "families: L.gen.beat.rock"):
        # `L.gen.beat.rock`, printed and saved so; `L.gen.rock` reaches it
        # too (a sub-namespace's name narrows like a tag under the head).
        # +kit+ (a kit name: :acoustic, :tr909) is what plays it on a
        # track given no other; the rest as .generator.
        def beat(name, kit:, **opts, &block)
          generator(name, instrument: kit, family: :beat, **opts, &block)
        end

        # Registers a section chain +name+ (an L.flow entry): +block+ takes
        # the params as keywords and returns a markov or lsystem over
        # section names; +bars+ gives each section's length per occurrence
        # (bars, Ranges, Arrays), +sections+ how many a finite play draws
        # when the chain doesn't end, +genre+ the template whose scenes it
        # plays.
        def flow(name, bars:, sections: nil, genre: nil, tags: [], about: nil, params: -> { {} }, describe: {}, &block)
          define(:flow, name, tags: tags, about: about, params: params, describe: describe,
                 settings: { bars: bars, sections: sections, genre: genre }, block: block)
        end

        # Registers an entry of +kind+ (see .generator and .flow).
        def define(kind, name, tags:, about:, params:, describe:, settings:, block:, family: kind)
          raise ArgumentError, "#{kind} #{name.inspect} needs a block" unless block
          file, line = block.source_location
          Library.index.register(entry(
            kind, name, tags: tags, about: about, location: "#{file.delete_prefix("#{ROOT}/")}:#{line}",
            params: -> { declare(MB::Sound.instance_exec(&params), describe) }, settings: settings, family: family, block: block
          ))
        end

        # An Entry of +kind+ (:generator or :flow; +family+ the kind, or a
        # sub-namespace such as :beat) building with +block+ (see .run);
        # +params+ is { name => Param } or a Proc making it; the rest as
        # Entry.new takes it.
        def entry(kind, name, params:, settings:, block:, family: kind, **rest)
          built = nil
          builder = ->(*args, **kw, &b) { run(built, block, args, kw, b) }
          built = Entry.new(name: name, kind: kind, family: family, params: params, settings: settings.compact, builder: builder, **rest)
          BLOCKS[built] = block
          built
        end

        # Each entry's block (Entry => block, keys weak), for builds with
        # track knobs (.track_clip).
        BLOCKS = ObjectSpace::WeakKeyMap.new

        # +kwargs+ with +entry+'s seed written out (its default, first)
        # when it has a seed param and +kwargs+ gives none.
        def with_seed(entry, kwargs)
          seed = entry.params[:seed]
          return kwargs if seed.nil? || kwargs.key?(:seed)
          { seed: seed.default }.merge(kwargs)
        end

        # The params of generator Entry +entry+ that a track playing it
        # gets as knobs (the maintainer, 2026-11-02: "Yes", generator
        # params become track knobs like preset params): numeric params
        # with a bounded range and a number default (`energy:
        # (0.0..1.0).at(0.5)`) that the generator steers by, the options
        # read for each unit they steer (energy, density, mutate, chance,
        # ...: each beat in beats and rhythms, each cycle in melodic lines).
        # Values (harmonies, scales, chords), structure (grids,
        # divisions), seeds, and plain-number params stay as they are.
        # Library file generators' ranged params too (`param :energy,
        # (0.0..1.0).at(0.5)`), when the block steers by them: each
        # candidate is probed once per entry (a build with stand-in knobs,
        # keeping the params whose knob the clip reads, Clip#param_nodes),
        # so a param the block reads as a number while building (`legato(x)`)
        # never becomes a knob that turns nothing.
        def knob_params(entry)
          return [] unless entry.kind == :generator
          steering[entry] ||= probe_steering(entry).freeze
        end

        # The candidates of .knob_params: ranged numeric params.
        def ranged_params(entry)
          entry.params.filter_map { |k, p|
            k if k != :seed && p.numeric? && p.bounded? && p.default.is_a?(Numeric) && p.range.begin.is_a?(Numeric)
          }
        end

        # .knob_params by entry (keys weak).
        def steering
          @steering ||= ObjectSpace::WeakKeyMap.new
        end

        # The .ranged_params of +entry+ that a build with stand-in knobs
        # (GraphNode::Knob outside any Session, at the defaults) reads as
        # moving params; none if that build raises (a block reading them as
        # numbers).
        def probe_steering(entry)
          ranged = ranged_params(entry)
          block = BLOCKS[entry]
          return [] if ranged.empty? || block.nil?
          probes = ranged.to_h { |k| p = entry.params[k]; [k, GraphNode::Knob.new(:"probe_#{k}", p.default.to_f, range: p.range)] }
          clip = MB::Sound.keeping_random_state { run(entry, block, [], {}, knobs: probes) }
          read = clip.param_nodes
          ranged.select { |k| read.any? { |n| n.equal?(probes[k]) } }
        rescue StandardError
          []
        end

        # +value+ (a generator Entry, a clip one built, or anything else)
        # as track +track+ of +session+ plays it: the entry's clip (at its
        # defaults, or with the keywords the call gave) with the session
        # knobs :"track/param" steering the .knob_params the call didn't
        # give (Arrangement::TrackKnobs.knob_for: made at the param's value
        # with its range, or reused), so `track :drums, L.gen.beat.techno`
        # turns with :"drums/energy" and renders like the plain values
        # until it is turned.  +reuse+ (scenes, bg, swap) keeps an existing
        # knob as it is instead of TrackKnobs' rules for a track's new
        # build (a scene defined while another generator plays on the
        # track doesn't move its knobs).  Other values, entries without
        # such params, and calls that gave all of them come back as they
        # are (entries built at their defaults).  The same call on the
        # same track gives the same clip (remembered per Session), so a
        # scene and the track's own clip are one slot.
        def track_clip(value, track, session, reuse: false)
          entry, given =
            case value
            when Entry
              return value unless value.kind == :generator && value.builder
              [value, {}]
            when Sequence::Clip
              # (a morph of generators: its sides with the track's knobs,
              # and the knob :"track/morph"; generator_morph.rb)
              m = MORPHS[value] and return morph_track_clip(value, m, track, session, reuse)
              b = ORIGINS[value] or return value
              [b.entry, b.kwargs]
            else
              return value
            end
          free = knob_params(entry) - given.keys
          ok = session && track.is_a?(Symbol) && !Session::Name.path?(track) && BLOCKS[entry]
          return value.is_a?(Entry) ? value.call : value if free.empty? || !ok

          knobs = free.to_h { |k|
            param = entry.params[k]
            kname = Session::Name.param(track, k)
            [k, (reuse && session.knobs[kname]) || Arrangement::TrackKnobs.knob_for(session, track, param)]
          }
          return value.is_a?(Entry) ? value.call : value if knobs.value?(nil) # (a knob name taken by something else)

          cache = (track_clips[session] ||= {})
          key = [track, entry.name, entry.location]
          hit = cache[key]
          return hit[2] if hit && hit[0] == given && hit[1].all? { |k, kn| knobs[k].equal?(kn) } && hit[1].length == knobs.length

          clip = run(entry, BLOCKS[entry], [], given, knobs: knobs)
          KNOBS[clip] = weak_knobs(knobs)
          GIVEN[clip] = value if value.is_a?(Sequence::Clip)
          cache[key] = [given, knobs, clip]
          clip
        end

        # Clips .track_clip built => { param => [knob name, WeakRef to the
        # knob] } (keys weak).  The knobs only by WeakRef: a knob holds its
        # Session, whose arrangement holds the clip, and a WeakKeyMap's
        # values are strong, so knobs in the values kept every such clip
        # and its Session alive for good (fixes-18).
        KNOBS = ObjectSpace::WeakKeyMap.new

        # A copy of track clip +clip+ (.track_clip; or of a clip made from
        # one by transforms, made again from the copy) whose generator
        # reads +session+'s knobs of the same names: what a warm-up
        # sandbox's copy of a track's patch plays (Session::Warming plays
        # a copy only if it shares no node with the live graph, and the
        # live track knobs made every warm-up of a generator track only
        # build, so YJIT compiled the new patch where it landed, 24-45 ms
        # at 128 and 256 frames; bg-latency-2).  +clip+ itself when it
        # isn't one, or +session+ lacks one of the knobs.
        def copy_reading(clip, session)
          return clip unless clip.is_a?(Sequence::Clip) # (a track's Kit of rows, a Hash)
          lineage = clip.lineage
          idx = lineage.index { |c| KNOBS.key?(c) } or return clip
          root = lineage[idx]
          built = ORIGINS[root] or return clip
          knobs = KNOBS[root].transform_values { |name, _| session.knobs[name] }
          return clip if knobs.value?(nil)
          copy = run(built.entry, BLOCKS[built.entry], [], built.kwargs, knobs: knobs)
          lineage[0...idx].reverse.reduce(copy) { |c, step| step.rederive(c) }
        end

        # Clips .track_clip built from a clip => that clip (keys weak; set
        # documents print a track's clip in the place of the clip it was
        # given, so a loaded set saves the same text: fix-batch-1102b).
        GIVEN = ObjectSpace::WeakKeyMap.new

        # The clip .track_clip built +clip+ from (`track :drums, drums`
        # with `drums = L.gen.beat.techno(seed: 5)`), or nil.
        def given_clip(clip)
          GIVEN[clip]
        end

        # +knobs+ ({ param => Knob }) as KNOBS keeps them.
        def weak_knobs(knobs)
          knobs.transform_values { |k| [k.name, WeakRef.new(k)].freeze }.freeze
        end

        # The track knobs steering +clip+ ({ param => GraphNode::Knob },
        # from .track_clip; the inspector's row for the clip; nil for a
        # knob since collected), or nil.
        def knobs_of(clip)
          KNOBS[clip]&.transform_values { |_, ref| ref.weakref_alive? ? ref.__getobj__ : nil }
        end

        # The clips .track_clip built per Session ({ [track, entry name,
        # location] => [given, knobs, clip] } for each Session; kept on the
        # Session: the knobs hold their Session, which a WeakKeyMap keyed by
        # the Session then kept alive for good, fixes-18).
        def track_clips
          @track_clips ||= Session::PerSession.new(:generator_track_clips)
        end

        # Runs the block with +values+' moving params (knobs, ccs) for
        # +params+ remembered as having the params' defaults for their
        # home (see .home).
        def with_homes(params, values, &block)
          homes = nil
          values.each do |k, v|
            next unless MIDI::Param.param?(v)
            d = params[k]&.default
            next unless d.is_a?(Numeric)
            (homes ||= {}.compare_by_identity)[v] = d
          end
          return yield unless homes
          Internal.with_local(:mb_sound_generator_homes, homes) { yield }
        end

        # The default of the generator param that moving param +param+
        # steers in the entry building now (a knob given for density: in
        # `L.gen.ambient_motif(density: knob(:busy))`, or a track's
        # :"lead/density"), or nil.  Generators whose steered path works
        # around a home value read it (motifs' density thins and fills
        # around it), so a knob at the entry's default plays what the
        # plain default plays.
        def home(param)
          Thread.current[:mb_sound_generator_homes]&.[](param)
        end

        # { name => Param } for +defaults+ ({ name => default }).
        def declare(defaults, describe = {})
          defaults.to_h { |k, v|
            [k, MB::Sound::Param.declare(k, v, description: describe[k] || DESCRIPTIONS[k])]
          }
        end

        # Builds +entry+ with +kwargs+ (keywords only): runs +block+ (a
        # Ruby block taking every param as a keyword, or a library file's
        # walked block) with the params' defaults and the given values,
        # recording the call on the result (see the module comment).  The
        # call records its seed written out (the maintainer, 2026-11-02:
        # "Write the seed"): `L.gen.beat.techno.()` prints back as
        # `L.gen.beat.techno(seed: 5)`.  +knobs+ ({ param => knob }, from
        # .track_clip) steer the params a track gives knobs to: the block
        # gets them, the call records only +kwargs+ (a track gives the
        # knobs again when it plays the call).
        def run(entry, block, args, kwargs, given_block = nil, knobs: nil)
          path = head_path(entry)
          params = entry.params
          unless args.empty?
            # (ux-friction-12: `probability_melody(:pentatonic)`, a mode for
            # its harmony:)
            key = (SCALE_PARAMS & params.keys).first
            example = key && args.length == 1 && (args[0].is_a?(Symbol) || args[0].is_a?(Scale)) ? "; e.g. #{path}(#{key}: #{args[0].inspect})" : ''
            raise ArgumentError, "#{path} takes its params as keywords (#{keys_text(entry)}); got #{args.length} positional#{example}"
          end
          raise ArgumentError, "#{path} takes no block" if given_block
          unknown = kwargs.keys - params.keys
          unless unknown.empty?
            # (ux-friction-12: `dorian_melody(harmony: ...)`, which takes
            # scale:; spelling suggestions can't find a synonym)
            synonym = SCALE_PARAMS.include?(unknown[0]) && (SCALE_PARAMS & params.keys).first
            hint = synonym ? " (did you mean #{synonym}:?)" : Library.suggest(unknown[0], params.keys).gsub(/:(\w+)/, '\1:')
            raise ArgumentError, "#{path}: unknown keyword#{'s' if unknown.length > 1} #{unknown.map { |k| "#{k}:" }.join(', ')} " \
              "(it takes #{keys_text(entry)})#{hint}"
          end
          kwargs = with_seed(entry, kwargs)
          values = params.transform_values(&:default).merge(kwargs)
          values[:harmony] = harmony_value(path, values[:harmony]) if values.key?(:harmony)
          values.merge!(knobs) if knobs
          receiver, word = split_path(path)
          result = GraphNode::Recipe.call(receiver, word, [], kwargs, nil) {
            with_homes(params, values) { MB::Sound.instance_exec(**values, &block) }
          }
          check_result(entry, result)
          built = Built.new(entry, kwargs.dup.freeze)
          if entry.kind == :flow
            result.instance_variable_set(:@origin, built)
          else
            ORIGINS[result] = built
          end
          result
        end

        # Raises unless +result+ is what +entry+'s kind builds.
        def check_result(entry, result)
          if entry.kind == :generator
            return if result.is_a?(Sequence::Clip)
            raise ArgumentError, "generator #{entry.name.inspect} (#{entry.location}) built #{result.class}, not a clip"
          end
          return if result.respond_to?(:form_next) && result.respond_to?(:reseed)
          raise ArgumentError, "flow #{entry.name.inspect} (#{entry.location}) built #{result.class}, not a markov(...) or lsystem(...)"
        end

        # [Path of the head, word] of +path+ ("L.gen.beat.techno").
        def split_path(path)
          head, _, word = path.rpartition('.')
          [Path.new(head), word.to_sym]
        end

        # The entry's head path (remembered per entry: a head path reads
        # the index).
        def head_path(entry)
          (@paths ||= ObjectSpace::WeakKeyMap.new)[entry] ||= entry.head_path.freeze
        end

        # The params that name a generator's notes, which people guess for
        # one another.
        SCALE_PARAMS = %i[harmony scale key mode].freeze

        # A generator's +harmony:+ as its block reads it: a probability
        # scale.  A mode name (`harmony: :pentatonic`) and a Scale
        # (`harmony: scale`, `scale(:dorian, :d)`) become the scale's
        # Weights, so a mode or a bare scale follows the session key as
        # melody's scales do; anything else passes unchanged.  The call
        # records the value as given (ux-friction-12: the maintainer's
        # `L.gen.probability_melody(harmony: :pentatonic)` raised a TypeError
        # inside melody; `.over` and motifs refused Scales and Symbols).
        def harmony_value(path, value)
          case value
          when Symbol
            unless Scale.names.include?(value)
              guess = DidYouMean::SpellChecker.new(dictionary: Scale.names.map(&:to_s)).correct(value.to_s).first
              raise ArgumentError, "#{path}: harmony: #{value.inspect} is not a mode#{" (did you mean :#{guess}?)" if guess}; " \
                'harmony: takes a mode such as :dorian, a scale such as scale(:dorian, :d), or a harmony'
            end
            MB::Sound.scale(value).weights
          when Scale then value.weights
          else value
          end
        end

        # "seed:, energy:" for +entry+'s params.
        def keys_text(entry)
          entry.params.keys.map { |k| "#{k}:" }.join(', ').then { |t| t.empty? ? 'no params' : t }
        end

        # What built +obj+ (a Built), or nil.
        def origin(obj)
          return obj.instance_variable_get(:@origin) if obj.respond_to?(:form_next)
          obj.is_a?(Sequence::Clip) ? ORIGINS[obj] : nil
        end

        # The instrument name a generator clip's entry plays on (see
        # .generator), also for a clip made from one by transforms that
        # keep their source (`L.gen.beat.house.call.loop`; Clip#source), or
        # nil (also when the clip has an instrument of its own, played_by).
        def instrument(clip)
          return nil if !clip.is_a?(Sequence::Clip) || clip.instrument
          made = clip.lineage.find { |c| generator_clip?(c) } or return nil
          # (a morph plays on its first side's, else the second's)
          m = morph_of(made) and return m.sides.lazy.filter_map { |s| instrument(s) }.first
          origin(made)&.entry&.settings&.[](:instrument)
        end

        # The section lengths a flow source's entry gives (see .flow), or nil.
        def bars(source)
          b = source.is_a?(Entry) ? source : origin(source)&.entry
          b&.kind == :flow ? b.settings[:bars] : nil
        end

        # The source +x+ stands for: a flow Entry built at its defaults, or
        # +x+.
        def source(x)
          x.is_a?(Entry) && x.kind == :flow ? x.call : x
        end

        # Ruby for what +built+ built: `L.flow.techno_chain(seed: 4)` (the
        # seed written out at its default too: .with_seed), or
        # `L.flow.x.()` for an entry without params given or a seed;
        # +value_text+ prints the keyword values (knobs by their label).
        def call_text(built, &value_text)
          value_text ||= ->(v) { MIDI::Param.param?(v) ? MIDI::Param.label(v) : RubyValue.to_ruby(v, gains: true) }
          path = head_path(built.entry)
          kwargs = with_seed(built.entry, built.kwargs)
          return "#{path}.()" if kwargs.empty?
          "#{path}(#{kwargs.map { |k, v| "#{k}: #{value_text.call(v)}" }.join(', ')})"
        end

        # Ruby for +entry+ built at its defaults: `L.gen.beat.techno(seed:
        # 5)` (the family's code form; `L.gen.x.()` without a seed param).
        def default_call_text(entry)
          call_text(Built.new(entry, {}.freeze))
        end

        # A copy of +source+ (a flow entry's build) reseeded with +seed+,
        # remembering the entry with the new seed (so it prints as
        # `L.flow.techno_chain(seed: 4)`); other sources as #reseed makes
        # them.
        def reseeded(source, copy, seed)
          built = source.instance_variable_get(:@origin)
          return copy unless built && built.entry.params.key?(:seed)
          kw = built.kwargs.merge(seed: seed)
          copy.instance_variable_set(:@origin, Built.new(built.entry, kw.freeze))
          copy
        end

        ### play and audition

        # Bars a generator plays for `play`/`audition`.
        DEMO_BARS = 8

        # Sections of a chain's sketch (`play L.flow.x`).
        SKETCH_SECTIONS = 12

        # Chords a sketch gives sections in order of first appearance (A
        # minor: i, VI, III, VII, iv, v), so a section that comes back is
        # heard coming back.
        SKETCH_CHORDS = [%w[A3 C4 E4], %w[F3 A3 C4], %w[C4 E4 G4], %w[G3 B3 D4], %w[D4 F4 A4], %w[E4 G4 B4]].freeze

        # What `play` plays for a generator entry: its clip (at the entry's
        # defaults) on its instrument (else the soft saw, or a drum machine
        # for drum notes), DEMO_BARS bars.  Returns a Playable::Graph.
        def demo(entry)
          path = head_path(entry)
          inst = entry.settings[:instrument]
          limited = played_nodes(entry, :audition).map { |n| n.until(DEMO_BARS.bars) }
          Playable::Graph.new(nodes: limited, description: "#{path} on #{inst || 'a soft saw'}, #{DEMO_BARS} bars", ends: true,
            note: "a generator makes note material: track :x, #{path}#{inst ? '' : ', :instrument'}; #{path}(seed: 2) for another line")
        end

        # What `bg` plays for a generator entry with no track of its name
        # (`bg :drums, L.gen.beat.halftime` before `track :drums`, or after
        # a new output started a new session; beat-halftime-1, 2026-11-22:
        # the maintainer's beat stopped after 8 bars, since bg played the
        # audition): its clip at the entry's defaults on its instrument, as
        # #demo, without an end (a generator has no natural end; `play`
        # keeps the 8-bar audition).  +name+ is the player's name, if any.
        # Returns a Playable::Graph.
        def endless(entry, name = nil)
          path = head_path(entry)
          inst = entry.settings[:instrument]
          Playable::Graph.new(nodes: played_nodes(entry, name || :x), description: "#{path} on #{inst || 'a soft saw'}", ends: false,
            note: "track #{(name || :x).inspect}, #{path} gives it a track and knobs")
        end

        # The output nodes generator entry +entry+'s clip (at its
        # defaults) plays on its instrument (else as Playable plays a
        # clip); +track+ names the track in messages.
        def played_nodes(entry, track)
          clip = entry.call
          inst = entry.settings[:instrument]
          node = if inst
                   Arrangement::InstrumentPatch.entry_for(inst, track: track).call(clip)
                 else
                   Playable.graph(clip).nodes
                 end
          node.is_a?(Array) ? node : node.outputs
        end

        # What `play` plays for a flow entry: a sketch of the chain, one bar
        # per section for its first SKETCH_SECTIONS sections, each section
        # a chord of its own (a section that returns returns with its
        # chord) on the soft saw.  The description lists the sections with
        # their lengths.
        def sketch(entry)
          src = entry.call
          bars = entry.settings[:bars] || {}
          names = sketch_sections(src)
          chords = {}
          steps = names.map { |n|
            notes = chords[n] ||= SKETCH_CHORDS[chords.length % SKETCH_CHORDS.length].map { |x| MB::Sound::Note.new(x) }
            notes.map(&:n1).reduce(:&)
          }
          clip = MB::Sound.seq(*steps, key: nil)
          lengths = names.map { |n| b = bars[n]; b ? "#{n} #{MB::Sound::RubyValue.to_ruby(b)}" : n.to_s }
          g = Playable.graph(clip)
          genre = entry.settings[:genre]
          path = head_path(entry)
          Playable::Graph.new(nodes: g.nodes, description: "#{path} sketched, a bar a section: #{lengths.join(', ')}", ends: true,
            note: genre ? "the template plays it: genre(#{genre.inspect}).generative.play (or .endless); flow #{path} after genre(#{genre.inspect}).setup" :
                          "a chain plays a flow over a set's scenes: flow #{path} (each section a scene of that name)")
        end

        # The first SKETCH_SECTIONS sections +src+ draws (a chain stops at
        # its end).
        def sketch_sections(src)
          lengths = src.form_states.reject { |s| src.nonterminal?(s) }.to_h { |s| [s, 1] }
          f = Form.build { generate src, bars: lengths }
          f.plan(seed: 0).first(SKETCH_SECTIONS).map(&:section)
        rescue StandardError
          src.respond_to?(:take) ? src.take(SKETCH_SECTIONS) : src.word.first(SKETCH_SECTIONS)
        end
      end

      index.define_family(:generator, kind: :generator, owner: Generators,
                                      about: 'Clip generators: note material for a track (L.gen.beat.techno(seed: 3))',
                                      code: ->(e) { Generators.default_call_text(e) })
      index.define_family(:beat, kind: :generator, owner: Generators, namespace: true,
                                 about: 'Drum beat generators: rows of drum roles steered by energy and swing (L.gen.beat.rock(seed: 3))',
                                 code: ->(e) { Generators.default_call_text(e) })
      index.define_family(:flow, kind: :flow, owner: Generators,
                                 about: 'Section chains a flow plays (flow L.flow.techno_chain; generate L.flow.techno_chain.(), bars: ...)',
                                 code: ->(e) { Generators.default_call_text(e) })
    end
  end
end

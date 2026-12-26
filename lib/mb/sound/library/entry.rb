module MB
  module Sound
    module Library
      # A shelf the library reads entries from: +name+ (:session, :lesson,
      # :env, :project, :user, :gem, :builtin), +dir+ (its directory, or nil for
      # the class presets and the Session's racks), and +label+ (for
      # listings: "project /x/presets", "gem my-sounds").  Shelves are
      # searched in SHELF_ORDER; the first match wins.
      Shelf = Data.define(:name, :dir, :label) do
        def initialize(name:, dir: nil, label: nil)
          raise ArgumentError, "Unknown shelf #{name.inspect} (#{SHELF_ORDER.join(', ')})" unless SHELF_ORDER.include?(name)
          super(name: name, dir: dir&.then { File.expand_path(_1).freeze }, label: (label || [name, dir].compact.join(' ')).to_s.freeze)
        end

        # The shelf's place in the search order (0 first).
        def rank = SHELF_ORDER.index(name)

        # True for the shelves that ship with mb-sound (the class presets
        # and mb-sound's own presets/): collisions there are errors (a
        # guard spec checks every shipped entry).
        def shipped? = name == :builtin

        def to_s = label
        include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
        def inspect = "#<Library::Shelf #{label}>"
      end

      # Search order of the shelves: the Session's named racks (live
      # definitions), the folder of the lesson running in this console
      # (only while it runs: a lesson's saves go there, never to your
      # shelves; GraphIO.lesson_presets_dir), $MB_SOUND_PRESETS, the
      # project's presets/ (the song or album around the working
      # directory), the user shelf (a git repository that every save
      # commits to), gems that name a shelf in their metadata, then
      # mb-sound's built-ins (class presets and its presets/ folder).
      SHELF_ORDER = %i[session lesson env project user gem builtin].freeze

      # What an entry is, musically: its scale.  Each kind has a head
      # under MB::Sound::L (see HEADS).  +generator+ is a clip generator
      # (note material for a track: motifs, beats, strikes, melodies,
      # generate blocks; L.gen), +flow+ a section chain that drives a flow
      # (markov and lsystem sources; L.flow) (lib-gen-1, maintainer
      # 2026-10-31: "L.gen + L.flow (rename form to flow) for now").
      KINDS = %i[instrument effect note_fx listener modulator kit clip generator flow master set envelope sample_edit].freeze

      # One library entry: a frozen value describing something you can
      # find and use by name (maintainer's library design, 2026-10-24:
      # "presets at every scale").
      #
      # - +name+ (a Symbol) is unique within its +family+ on one shelf
      # - +kind+ is the scale (KINDS): what the head L.inst, L.fx, ...
      #   lists
      # - +family+ is the namespace the name lives in and the verb that
      #   builds it: :reverb (`sig.reverb(:hall)`), :chorus, :resonator,
      #   :envelope, :env_curve, :lofi, :squeeze, :mastering, :sq80,
      #   :machine (tr808, tr909), :genre_patch, :clip, and :preset for
      #   everything `preset :x` loads (graph documents, rack documents,
      #   library-file instruments and chains, the Session's named racks)
      # - +tags+ (frozen Symbols) are free-form adjectives and roles
      #   ("tags as adjectives or roles, names as nouns")
      # - +facets+ (a frozen Hash) is reserved for facet values once their
      #   vocabularies are decided (empty for now)
      # - +about+ is a one-line description
      # - +params+ ({ name => MB::Sound::Param }) the entry's settings
      #   that can be changed when it is used
      # - +shelf+ (a Shelf) and +location+ ("file:line", or a path) say
      #   where it came from
      # - +settings+ is a family preset's frozen settings Hash (nil for
      #   other entries)
      # - +builder+ makes the thing: `entry.(sig)`, `entry.(midi)`, with
      #   the family's arguments (nil for entries that only hold data)
      # - +source+ is the entry's own Ruby (a library file's statement, or
      #   nil): what collect and promote copy
      # - +meta+ (a Meta::Value) describes it: notes, author, license,
      #   links, pack, and the descriptive metadata of the document or
      #   library line it came from (Meta::Carrier: #with_meta and #note
      #   return a copy).  The library never searches or builds from it:
      #   +tags+ and +about+ are what searches read.
      # - +given+ (a frozen Hash) holds settings given ahead, which #call
      #   passes first (kit entries: `L.kit.tr909.tune(-6)`, `.transpose(2)`,
      #   `.(kick: { decay: 0.8 })`; Library::KitEntry); empty for the
      #   entries the library lists.
      # Params of entries made when first read (see Entry#params).
      LAZY_PARAMS = ObjectSpace::WeakKeyMap.new

      Entry = Data.define(:name, :kind, :family, :tags, :facets, :about, :params, :shelf, :location, :settings, :builder, :source, :meta, :given) do
        include MB::Sound::Meta::Carrier

        def initialize(name:, kind:, family:, tags: [], facets: {}, about: nil, params: {}, shelf: nil, location: nil, settings: nil, builder: nil, source: nil, meta: nil,
                       given: {})
          raise ArgumentError, "Entry names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
          raise ArgumentError, "Unknown entry kind #{kind.inspect} (#{KINDS.join(', ')})" unless KINDS.include?(kind)
          raise ArgumentError, "Entry families are Symbols (got #{family.inspect})" unless family.is_a?(Symbol)
          tags = Array(tags).map { |t|
            raise ArgumentError, "#{name}: tags are words (Symbols or Strings; got #{t.inspect})" unless t.is_a?(Symbol) || t.is_a?(String)
            t.to_s.downcase.tr(' -', '__').to_sym
          }.uniq.freeze
          raise ArgumentError, "#{name}: facets: is a Hash (got #{facets.inspect})" unless facets.is_a?(Hash)
          raise ArgumentError, "#{name}: about: is a String (got #{about.inspect})" unless about.nil? || about.is_a?(String)
          raise ArgumentError, "#{name}: given: is a Hash (got #{given.inspect})" unless given.is_a?(Hash)
          unless params.respond_to?(:call) || (params.is_a?(Hash) && params.all? { |k, v| k.is_a?(Symbol) && v.is_a?(MB::Sound::Param) })
            raise ArgumentError, "#{name}: params: is { name => MB::Sound::Param } (or a Proc making one when first read)"
          end
          super(
            name: name, kind: kind, family: family, tags: tags, facets: facets.dup.freeze, about: about&.dup&.freeze,
            params: params.respond_to?(:call) ? params : params.dup.freeze, shelf: shelf || Library.builtin_shelf, location: location&.to_s&.freeze,
            settings: settings && Library.deep_freeze(settings), builder: builder, source: source&.dup&.freeze,
            meta: MB::Sound::Meta::Value.of(meta), given: given.frozen? ? given : Library.deep_freeze(given)
          )
        end

        # Data's own #with (a copy with members changed) is #copy: `with`
        # is the library's word for a variant (live knobs M1b; the
        # maintainer's names, 2026-12-18/19: `L.inst.house_bass.with(cutoff:
        # 600.hz)`).
        alias_method :copy, :with

        # The entry with +settings+ given (Library::Variants): an
        # instrument's panel by its params (`L.inst.house_bass.with(cutoff:
        # 300.hz)`), a node its code names as a Hash (`L.inst.init.with(filter:
        # { drive: 6.db })`), a kit's tune and voices (`L.kit.tr909.with(kick:
        # { decay: 0.4 })`), a reverb's options (`L.fx.hall.with(decay: 3)`).
        # A new frozen entry; on a track, where its knobs start (its
        # definition).
        def with(**settings)
          Variants.with(self, settings)
        end

        private

        # (Meta::Carrier: an Entry is a value, so a copy with +value+)
        def carry_meta(value)
          copy(meta: value || MB::Sound::Meta::EMPTY)
        end

        public

        # The params ({ name => MB::Sound::Param }; made when first read for
        # class presets, whose declarations may name units that load after
        # them).  An entry with settings #given has them as the params'
        # defaults (Library::KitEntry.params: where a track's knobs start).
        alias_method :raw_params, :params
        def params
          p = raw_params
          return p if !p.respond_to?(:call) && given.empty?
          LAZY_PARAMS[self] ||= begin
            p = p.call.freeze if p.respond_to?(:call)
            if given.empty? || kind == :effect then p
            else (kind == :kit ? KitEntry.params(self, p) : Variants.params(self, p)).freeze
            end
          end
        end

        # Makes the thing the entry names: a family preset applied to its
        # input (`entry.(sig)`, `entry.(midi)`), a graph document or rack
        # loaded with inputs and params as keywords, a clip.  Raises for
        # entries without a builder.
        def call(*args, **kwargs, &block)
          raise ArgumentError, "#{label} holds data only (nothing to build)" unless builder
          if kind == :kit
            # (settings given ahead, a clipless call, a transpose: KitEntry)
            built = KitEntry.call(self, args, kwargs, &block)
            return built if built.is_a?(Entry)
            *args, kwargs = built
          end
          if (args.first.is_a?(Entry) || args.first.is_a?(Composed)) && kind == :effect
            # (ux-friction-1: the maintainer's L.fx.cabinet.call(L.fx.asymmetric))
            raise ArgumentError, "#{head_path}.call takes a signal, not #{args.first.head_path}: #{Entry.chain_hint(head_path, args.first.head_path)}"
          end
          if args.empty? && kind == :effect
            # (followups-1: the maintainer's `fx :drums, L.fx.circle(mix: 0.5)`
            # and `(dry: -3.db, wet: -6.db)` said only "wrong number of
            # arguments (given 1, expected 2)")
            opts = kwargs.empty? ? 'mix: 0.5' : RubyValue.kwargs(kwargs)
            raise ArgumentError, "#{head_path} takes the signal first: sig.then { #{head_path}.(it, #{opts}) }, " \
                                 "or on a track fx :track, ->(s) { #{head_path}.(s, #{opts}) } " \
                                 "(which settings an effect takes: help #{head_path}; any effect mixed in: sig.blend(0.5) { it.then(&#{head_path}) })"
          end
          Library.index.note_use(self)
          # (an instrument given settings by `with`: Library::Variants)
          kwargs = Variants.prepare(self, kwargs)
          # (called inside a track's patch block: the track's knobs for
          # its params, as the entry given to the track alone)
          kwargs = MB::Sound::Arrangement::TrackKnobs.call_kwargs(self, kwargs)
          begin
            build = -> { Former.building(self) { builder.call(*args, **kwargs, &block) } }
            kind == :instrument ? MB::Sound::Arrangement::TrackKnobs.declaring(kwargs, &build) : build.call
          rescue ArgumentError => e
            # (a transpose that moved every note off the kit's drums: say so,
            # and that .tune pitches them)
            raise unless kind == :kit && given[:transpose]
            raise e.class, KitEntry.transposed_away(self, e), e.backtrace
          end
        end
        alias_method :[], :call

        # The words that narrow a search to this entry under its kind's
        # head: its family (when it isn't :preset or the kind's own word,
        # as :generator under L.gen) and its tags.
        def words
          (family == :preset || family == kind ? tags : [family, *tags]).uniq
        end

        # Name words ("dnb_reese" => [:dnb, :reese]).
        def name_words
          name.to_s.split('_').reject(&:empty?).map(&:to_sym)
        end

        # The head path that reaches it: "L.fx.hall" when the name is
        # unique under its head, else with the family ("L.fx.reverb.plate").
        # An entry of a family that is a sub-namespace of its head (see
        # Family) always prints with its family: "L.gen.beat.rock".
        def head_path(index = Library.index)
          head = HEADS.key(kind)
          return [*(head ? ['L', head] : ['L.all']), family, name].join('.') if namespaced?
          same = index.entries(kind: kind).count { |e| e.name == name }
          [*(head ? ['L', head] : ['L.all']), (family if same > 1 && family != :preset), name].compact.join('.')
        end

        # True when the entry's family is a sub-namespace of its head
        # (L.gen.beat: see Family's +namespace+): its name lives inside
        # the family, so under the head alone the name narrows like a tag
        # (`L.gen.rock` is the one entry left, `L.gen.techno` the beat and
        # the entries tagged techno).
        def namespaced?
          Library.families[family]&.namespace || false
        end

        # How to chain effects +a+ then +b+ (head paths), for the errors of
        # guessed spellings (ErrorFormat::ENTRY_CHAIN, #call, #then).
        def self.chain_hint(a, b)
          "fx :track, [#{a}, #{b}] (a list chains effects in order), or in a graph: sig.then(&#{a}).then(&#{b})"
        end

        # Kernel#then, and an error naming the chain spelling when given an
        # argument (ux-friction-1: the maintainer's
        # `L.fx.cabinet.then(L.fx.asymmetric)`; Kernel#then takes a block).
        def then(*args, &block)
          return super(&block) if args.empty?

          b = args.first.is_a?(Entry) || args.first.is_a?(Composed) ? args.first.head_path : 'L.fx.hall'
          raise ArgumentError, "#{head_path}.then takes a block, not an argument: #{Entry.chain_hint(head_path, b)}"
        end

        # Kernel#loop with a block; without one, a generator entry itself,
        # since its clip loops already (beat-halftime-1: the maintainer's
        # `L.gen.beat.pop.call.loop` guess, after bg of an entry with no
        # track stopped at 8 bars; `L.gen.beat.pop.loop` raised Kernel's
        # "private method"), saying so in the console; other entries raise
        # with what loops.
        def loop(&block)
          return super if block
          if kind == :generator
            $stdout.puts "\e[2m#{head_path} loops already (a generator has no end)\e[0m" if MB::Sound.live?
            return self
          end
          hint = kind == :clip ? "#{head_path}.call.loop loops its clip" : "#{head_path} is #{label}; clips loop (seq(C3, E3).loop)"
          raise NoMethodError, "#{head_path}.loop: #{hint}"
        end

        # Clip transforms a generator or clip entry takes as its clip does,
        # called with its defaults first (ux-friction-10: the maintainer's
        # `L.gen.pentatonic_bass.echo`, after `L.gen.beat.techno.transpose(4)`
        # in ux-friction-4; both needed `.call` first): methods that return
        # a clip.  Clips print the call (`L.gen.pentatonic_bass(seed:
        # 7).echo(...)`), so saved and printed Ruby keeps one form.  Verbs
        # that play or show (synth, sampler, show) and operators stay on the
        # clip, since other code asks entries whether they answer to them.
        CLIP_FORWARDS = %i[
          transpose echo arp strum chord legato staccato humanize swing quantize chance maybe every ratchet roll
          ghost_chords shift rotate groove vel velocity note_length reverse retrograde stretch permute shuffle truncate
          dotted double_dotted triplet doubletime double_time halftime half_time within degrees lock snap fill nofill
          repeat rhythm tween
        ].freeze

        # Methods kit entries take (kit-tune-1; Library::KitEntry): .tune
        # pitches every drum, .transpose moves the notes onto other drums.
        KIT_METHODS = %i[tune transpose].freeze

        # Methods an entry takes beyond its own, by kind (one path):
        # - kit entries take KIT_METHODS, each giving the entry with that
        #   setting given (Library::KitEntry);
        # - generator and clip entries take CLIP_FORWARDS as their clip does
        #   (see there), respond_to? staying false for them on purpose: code
        #   that asks an object whether it is a clip must not take an entry
        #   for one;
        # - effect and master entries take GraphNode DSL methods, each giving
        #   a new effect, the entry followed by the method (fx-entries-1:
        #   L.fx.room_smash.limit, a Library::Composed; see Composing), and
        #   respond_to? answers for those.
        # Anything else is Ruby's NoMethodError (a misspelled node method on
        # an effect with a did-you-mean), whose console guesses
        # (ErrorFormat#entry_guess) name the working form.
        def method_missing(name, *args, **kwargs, &block)
          if kind == :kit && KIT_METHODS.include?(name) && kwargs.empty? && block.nil?
            return KitEntry.public_send(name, self, *args)
          elsif %i[generator clip].include?(kind)
            return call.public_send(name, *args, **kwargs, &block) if CLIP_FORWARDS.include?(name) && Sequence::Clip.method_defined?(name)
          elsif Composing.effect?(self)
            return Composing.missing(self, name, args, kwargs, block) { super }
          end
          super
        end

        def respond_to_missing?(name, include_private = false)
          (kind == :kit && KIT_METHODS.include?(name)) || Composing.composable?(self, name) || super
        end

        # A Proc calling the entry (`sig.then(&L.fx.hall)`).  An
        # instrument given as a synth's voice block (`it.synth(&L.inst.house_bass)`,
        # the maintainer's take of 2026-12-13: Ruby's "wrong number of
        # arguments (given 2, expected 0..1)" from the voice and its lane
        # number) raises naming the forms that play it (take-friction-2).
        def to_proc
          return method(:call).to_proc unless kind == :instrument
          entry = self
          lambda do |*args, **kwargs, &block|
            if args.length == 2 && args[0].is_a?(MB::Sound::Notes) && args[1].is_a?(Integer) && kwargs.empty?
              raise ArgumentError, "#{entry.head_path} plays its own voices, so it isn't a synth's voice block: " \
                                   "give it the track's clip, track :bass do #{entry.head_path}(it) end, or track :bass, #{entry.head_path}"
            end
            entry.call(*args, **kwargs, &block)
          end
        end

        # Strikes a resonator once (a resonator effect or a struck
        # instrument; see MB::Sound::Struck): `L.fx.bar.ping(C5)`,
        # `L.fx.bell.ping(C4, E4, G4)` (a chord), `L.inst.bowl.ping` (its
        # typical pitch).  Returns the graph (it ends when the ring does).
        # A clip (or other note source) plays as written, looping if it
        # loops: `L.fx.bar.ping(seq(C2, A2, C3, G1).loop.n16)`, the same as
        # `seq(...).loop.n16.then(&L.inst.bar)`.  A boom preset hits once
        # the same way (`L.inst.boom.trailer.ping`, `.ping(E1)`; see
        # MB::Sound::Boom).
        def ping(*pitches)
          return MB::Sound::Boom.ping(self, pitches) if family == :boom
          MB::Sound::Struck.ping(self, pitches)
        end

        # What `play entry` plays (see MB::Sound::Playable): an instrument
        # on a demo phrase (struck ones near their typical pitch), a kit's
        # voices once each, a resonator effect's strike; other effects
        # raise with how to use them.
        def to_playable
          Library::Audition.playable(self)
        end

        # The graph the entry plays on its Listening Bench +material+ (see
        # Library::Bench): an effect on :mix (default: the 4-bar audition
        # mix), :arp, :break, or :pad; an
        # instrument on its role's phrases (`L.inst.dnb_reese.audition`,
        # `.audition(:template)`, its genre template's phrase); a kit on
        # :drums_beat or :drums_busy.  Finite, so `play` ends by itself:
        # `play L.fx.reverb.hall.audition(:break)`.
        def audition(material = nil)
          Library::Bench.graph(self, material)
        end

        # The materials #audition takes for this entry.
        def auditions = Library::Bench.materials_for(self).map(&:key)

        # Renders a Listening Bench set of this entry (see Library::Bench.run
        # for the options): `L.fx.reverb.hall.bench`.
        def bench(**options)
          Library::Bench.run(self, **options)
        end

        # The Ruby that names it with the settings given (an effect's
        # `L.fx.hall.with(decay: 3)`), its #head_path without any.
        def given_path
          given = family == :reverb ? GraphNode::Reverb::OldLevels.printed(name, self.given) : self.given
          given.empty? ? head_path : "#{head_path}.with(#{RubyValue.kwargs(given) { |x| RubyValue.text(x) || x.inspect }})"
        end

        # A label for messages: "reverb :hall" or "preset :dnb_reese".
        def label
          "#{family} #{name.inspect}"
        end

        # The Ruby that uses it (the family's code form), e.g.
        # "sig.reverb(:hall)" or "preset(:dnb_reese, midi: midi)".
        def to_ruby
          f = Library.families[family]
          f&.code ? f.code.call(self) : "#{family}(#{name.inspect})"
        end

        # True if +other+ describes the same thing (name, family, kind,
        # tags, about, settings, source): a pinned copy in a song's shelf
        # equals the entry it was collected from.
        def same_as?(other)
          other.is_a?(Entry) && [name, family, kind, tags, about] == [other.name, other.family, other.kind, other.tags, other.about] &&
            MB::Sound::Param.value_key(settings) == MB::Sound::Param.value_key(other.settings) &&
            (source.nil? || other.source.nil? || source == other.source)
        end

        def to_s
          extra = tags.empty? ? '' : " [#{tags.join(', ')}]"
          set = given.empty? ? '' : ": #{kind == :kit ? KitEntry.text(self) : given_path}"
          "#{name} (#{kind}, #{family})#{extra} #{shelf.name}#{set}"
        end

        include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
        def inspect
          "#<Library::Entry #{self}>"
        end
      end

      # A family of entries (see Entry): +name+ (the verb in library files,
      # e.g. :reverb), +kind+, +about+, +owner+ (the class or module whose
      # presets they are, or nil), +apply+ (how a family preset is used:
      # called with the entry name and the arguments of Entry#call), and
      # +code+ (prints an entry's code form from the entry).
      #
      # +document+ (a Proc of a preset name, or nil) names the shipped graph
      # document that stands for each of the family's shipped presets in
      # listings (heads, find, a track's Symbol): SQ-80 patches are listed
      # as their documents (L.inst.sq80_glass, with params that become
      # track knobs), so `glass` under L.inst is the struck wine glass
      # (maintainer, 2026-10-31: "Struck glass wins"); `sq80(:glass)` and
      # the family's own lookups still read the class presets.
      #
      # +namespace+ (true or false) makes the family a sub-namespace of its
      # head (drum-gen-1, the maintainer's "families: L.gen.beat.rock"):
      # its entries print as `L.gen.beat.rock`, `L.gen.beat.` lists them,
      # and their names don't clash with tags under the head (see
      # Entry#namespaced?).
      Family = Data.define(:name, :kind, :about, :owner, :apply, :code, :document, :namespace) do
        def initialize(name:, kind:, about: nil, owner: nil, apply: nil, code: nil, document: nil, namespace: false)
          raise ArgumentError, "Unknown entry kind #{kind.inspect} (#{KINDS.join(', ')})" unless KINDS.include?(kind)
          super
        end
      end
    end
  end
end

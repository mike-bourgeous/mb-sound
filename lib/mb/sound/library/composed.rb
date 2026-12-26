module MB
  module Sound
    module Library
      # DSL node methods called on a library effect (fx-entries-1; the
      # maintainer's pick of 2026-12-09, "Chain on entries"): an effect or
      # master Entry, or a Composed, given a GraphNode DSL method returns a
      # new Composed effect, the entry's effect followed by that method.
      # Entries stay frozen values; nothing is changed in place.
      #
      #     fx :drums, L.fx.room_smash.limit
      #     master L.fx.room_smash.limit(ceiling: -1.db)
      #     sig.then(&L.fx.hall.lp4(3000)).limit
      #     L.fx.room_smash.limit.limit.(sig)
      #
      # Arguments are plain values that print as Ruby (numbers, dB, Hz,
      # Lengths, Symbols, Ranges, and Arrays and Hashes of them), so a
      # composed effect prints and saves as written; a node or a block goes
      # in the list form (`fx :track, [L.fx.hall, ->{ it.lp4(lfo) }]`) or a
      # graph (`sig.then(&L.fx.hall).lp4(lfo)`).
      module Composing
        # DSL names that don't compose: operators (`L.fx.a + L.fx.b` reads
        # as a chain: ErrorFormat::ENTRY_CHAIN's hint; `.at(0.5)` scales),
        # Entry's own methods, plumbing that isn't an effect, unit markers,
        # and methods that need a block.
        EXCLUDED = %i[
          + - * / ** coerce then named note with_meta with_buffer bounce proc on on_event outputs tee get_sampler
          spy clear_spies debug bars cycles cyc rad radians samples seconds slot blend feedback fb synth unison swarm
          map_notes bands multiband fill sampler
        ].to_set.freeze

        # True if +obj+ composes DSL method +name+: +obj+ is an effect or
        # master Entry, or a Composed (#effect?), and +name+ a recorded
        # GraphNode DSL method (see EXCLUDED).
        def self.composable?(obj, name)
          return false if EXCLUDED.include?(name)
          return false unless effect?(obj)

          names.include?(name)
        end

        # True for what DSL methods compose on: an effect or master Entry,
        # or a Composed.
        def self.effect?(obj)
          obj.is_a?(Composed) || (obj.is_a?(Entry) && %i[effect master].include?(obj.kind))
        end

        # The recorded GraphNode DSL names (GraphNode::Recipe.wrapped).
        def self.names
          MB::Sound::GraphNode::Recipe.wrapped.fetch(MB::Sound::GraphNode, Set.new)
        end

        # The names that compose, as words for Tab (no operators).
        def self.completions
          (names - EXCLUDED).select { |n| n.to_s.match?(/\A[a-z_][a-z0-9_]*\z/) }
        end

        # A did-you-mean for +name+ among the names that compose, or nil.
        def self.suggest(name)
          return nil if name.to_s.start_with?('to_')

          DidYouMean::SpellChecker.new(dictionary: completions.map(&:to_s)).correct(name.to_s).first(3).then { |s| s.empty? ? nil : s.join(', ') }
        end

        # The Composed of +base+ (an Entry or a Composed) followed by
        # +name+ with +args+ and +kwargs+ (see Step.of).
        def self.compose(base, name, args, kwargs, block)
          step = Step.of(base, name, args, kwargs, block)
          base.is_a?(Composed) ? base.with(steps: [*base.steps, step].freeze) : Composed.new(entry: base, steps: [step].freeze)
        end

        # The method_missing of an effect +obj+ (Entry#method_missing for
        # effect and master entries; Composed's own): the Composed of +obj+
        # followed by +name+ when it composes; a NoMethodError with a
        # did-you-mean for a misspelled DSL method; else the block (the
        # caller's super: Ruby's NoMethodError).
        def self.missing(obj, name, args, kwargs, block)
          return compose(obj, name, args, kwargs, block) if composable?(obj, name)

          if !names.include?(name) && (s = suggest(name))
            # (Ruby's own did-you-mean doesn't see method_missing's names)
            args += [kwargs] unless kwargs.empty?
            raise NoMethodError.new("undefined method '#{name}' for #{obj.head_path} (did you mean #{s}?)", name, args, receiver: obj)
          end
          yield
        end
      end

      # One DSL method of a Composed effect: +name+ (the official name, so
      # aliases print one way: `limiter` saves as `limit`), +args+ and
      # +kwargs+ (frozen; plain values).  #call applies it to a signal.
      Step = Data.define(:name, :args, :kwargs) do
        # The Step for +base+ (for messages) followed by +name+, checking
        # that the arguments print as Ruby and that no block was given.
        def self.of(base, name, args, kwargs, block)
          official = MB::Sound::GraphNode::Recipe.official_name(MB::Sound::GraphNode, name)
          path = base.head_path
          step = new(name: official, args: args.dup.freeze, kwargs: kwargs.dup.freeze)
          text = begin
            step.arguments_text
          rescue MB::Sound::RubyValue::Unprintable
            nil
          end
          if block
            call = "#{name}#{text || '(...)'} { ... }"
            raise ArgumentError, "#{path}.#{name} takes no block on a library effect: fx :track, [#{path}, ->{ it.#{call} }] " \
                                 "(a list chains effects in order), or in a graph: sig.then(&#{path}).#{call}"
          end
          unless text
            raise ArgumentError, "#{path}.#{name}: a library effect's settings are plain values that print as Ruby " \
                                 "(numbers, -6.db, 800.hz, 1.n8, Symbols); a node (an LFO, a knob) goes in a list: " \
                                 "fx :track, [#{path}, ->{ it.#{name}(...) }], or in a graph: sig.then(&#{path}).#{name}(...)"
          end
          step
        end

        # Applies the method to +sig+ (Arrangement::Fx.apply calls it as a
        # chain link).
        def call(sig)
          sig.public_send(name, *args, **kwargs)
        end

        # "(800, quality: 2)", or "" without arguments.
        def arguments_text
          parts = args.map { |v| MB::Sound::RubyValue.to_ruby(v, gains: true) }
          parts << MB::Sound::RubyValue.kwargs(kwargs) { |v| MB::Sound::RubyValue.to_ruby(v, gains: true) } unless kwargs.empty?
          parts.empty? ? '' : "(#{parts.join(', ')})"
        end

        # ".limit(ceiling: -1.db)"
        def to_ruby
          ".#{name}#{arguments_text}"
        end
      end

      # A library effect followed by DSL node methods (see Composing):
      # +entry+ (an effect or master Entry) and +steps+ (frozen Steps).  An
      # effect wherever one goes: `fx :track, x`, `master x`, `x.(sig)`,
      # `sig.then(&x)`, lists.  Prints and saves as written
      # (`L.fx.room_smash.limit`; set documents since format 23).
      Composed = Data.define(:entry, :steps) do
        # DSL methods compose on it too (chains of chains; see Composing).
        def method_missing(name, *args, **kwargs, &block)
          Composing.missing(self, name, args, kwargs, block) { super }
        end

        def respond_to_missing?(name, include_private = false)
          Composing.composable?(self, name) || super
        end

        # Always :effect (a mastering entry followed by methods is an
        # effect too).
        def kind = :effect

        # The chain Arrangement::Fx applies: the entry, then each Step.
        def chain = [entry, *steps]

        # Applies the effect to +sig+: the entry (with +settings+, as
        # Entry#call takes them), then each method in order (one mechanism
        # with a track's list, Arrangement::Fx.apply).
        def call(sig = nil, *more, **settings, &block)
          raise ArgumentError, "#{to_ruby} takes the signal first: sig.then(&#{to_ruby}), or #{to_ruby}.(sig)" if sig.nil?
          raise ArgumentError, "#{to_ruby} takes one signal (got #{1 + more.length})" unless more.empty?
          raise ArgumentError, "#{to_ruby} takes no block" if block

          first = settings.empty? ? entry : ->(s) { entry.call(s, **settings) }
          Arrangement::Fx.apply([first, *steps], sig)
        end
        alias_method :[], :call

        # A Proc calling the effect (`sig.then(&L.fx.hall.limit)`).
        def to_proc
          method(:call).to_proc
        end

        # The Ruby that makes it: "L.fx.room_smash.limit(ceiling: -1.db)".
        def to_ruby
          "#{entry.given_path}#{steps.map(&:to_ruby).join}"
        end
        alias_method :head_path, :to_ruby
        alias_method :label, :to_ruby
        alias_method :to_s, :to_ruby

        # What `play` plays (MB::Sound::Playable): the effect on the
        # effects' audition mix, as `play L.fx.hall` does.
        def to_playable
          MB::Sound::Playable.wrap(call(Bench.effect_material(:mix).build), "#{to_ruby} on the audition mix (beat and bass, pluck, pad, then its tail)", true,
            "an effect processes a sound: sig.then(&#{to_ruby}) on any sound, or fx :track, #{to_ruby}")
        end

        # Kernel#then with a block; given an argument, the chain spelling
        # (as Entry#then).
        def then(*args, &block)
          return super(&block) if args.empty?

          b = args.first.respond_to?(:head_path) ? args.first.head_path : 'L.fx.hall'
          raise ArgumentError, "#{to_ruby}.then takes a block, not an argument: #{Entry.chain_hint(to_ruby, b)}"
        end

        include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
        def inspect
          "#<Library::Composed #{to_ruby}>"
        end
      end

    end
  end
end

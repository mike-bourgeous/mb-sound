module MB
  module Sound
    class Arrangement
      # A track's effect insert (library-2; the maintainer, 2026-10-30:
      # "Build fx: slot"): effects that process what the track's patch
      # builds, after it and before the track's fader and routing.
      #
      #     track :keys, L.inst.tine_piano, fx: L.fx.reverb.hall
      #     track :keys, riff, :tine_piano, fx: [:juno1, :hall]   # a chain, in order
      #     fx :keys, L.fx.dub                                     # swaps it at the track's launch point
      #     fx :keys, :off                                         # takes it out
      #
      # Values: a library effect Entry (`L.fx.hall`, a graph document or
      # library-file chain), a library effect followed by DSL methods
      # (`L.fx.room_smash.limit`, a Library::Composed; fx-entries-1), a Symbol naming one effect (`:hall`; a name two
      # families share raises with their head paths), `{ reverb: :plate }`
      # (a family and a name: what set documents print for those), an
      # effect rack (`rack(:glue)`, `arack { |sig| ... }`; a named one's
      # name finds it too, as `:glue`, and set documents save it so; see
      # Session::MasterRack for racks saved from the master chain), a Proc
      # or Method taking the signal (`->(sig) { sig.lp4(900) }`; not saved
      # in set documents), or an Array of those.  `fx :x, ...` on a playing
      # track rebuilds it at its launch point (one command, one undo step),
      # carrying the instrument's running state (Session::Carry) and letting
      # the old effect ring out under the new one (spill-over), so an echo
      # or a reverb's tail isn't cut.  Effects go on patch tracks (an
      # instrument or a patch block); a graph track's effects belong in its
      # graph.
      module Fx
        # Raised for a value that can't be an effect insert.
        class Error < ArgumentError; end

        # The values that take a track's insert out.
        OFF = [nil, false, :off, :none].freeze

        # The outputs of a track's build (Track#build) by the place they
        # come out of: 0 for the patch's own output, n for the insert's nth
        # effect.  Weak both ways (a node is the key, its place the value):
        # the inspector's gatherer tells the track's insert from the
        # patch's own nodes by them, and which effect a node belongs to
        # (#insert_nodes; surface-design-params-1).
        LINKS = ObjectSpace::WeakMap.new

        # { an output of a track's patch => its channel }.
        PATCH_ORDER = ObjectSpace::WeakMap.new

        module_function

        # +graph+ (a patch's output) through +chain+ as #apply does, with
        # +graph+ and each effect's output marked by place in LINKS, so the
        # inspector shows the insert apart (#insert_nodes).  Track#build
        # plays a track through it.
        def apply_marked(chain, graph, track: nil, session: nil)
          return graph if chain.nil? || chain.empty?

          mark_link(graph, 0)
          for_track(track, session, chain) {
            chain.each_with_index.reduce(graph) { |g, (f, i)| mark_link(call_link(f, g, i), i + 1) } # (blocks keyed apart: #call_link)
          }
        end

        # Marks +out+ (a node or a channel bundle's nodes) as coming out of
        # place +place+ of a track's build (LINKS).  Returns +out+.
        #
        # The first mark stays: an effect that hands on its input, or one side
        # of it, made none of it.
        def mark_link(out, place)
          nodes = (out.is_a?(GraphNode::Channels) ? out.to_a : [out]).grep(GraphNode)
          # (a reverb's two outputs stand for the reverb, where a walk of the
          # graph starts: without its mark a reverb as the insert was taken for
          # the patch's own; page-hold-1)
          [*nodes, *nodes.map { |n| UI::Inspect.root_of(n) }].uniq(&:__id__).each_with_index do |n, i|
            next if place != 0 && LINKS.key?(n)

            LINKS[n] = place
            PATCH_ORDER[n] = i if place == 0
          end
          out
        end

        # The nodes among +all+ that are the output of a track's patch, before
        # its effect insert (marked by #apply_marked), in its channels' order,
        # whichever the insert reads first; empty without one.
        def patch_roots(all) = all.select { |n| LINKS[n] == 0 }.sort_by { |n| PATCH_ORDER[n] || 0 }

        # { node => effect number (1 for the insert's first effect) } for
        # the nodes of graph +roots+ (Arrays of nodes, as UI::Inspect.roots
        # gives) that a track's effect insert made: reached from the roots
        # but not from the patch's own output (marked by #apply_marked).
        # Empty (by node identity) for a graph without a marked patch
        # output: no insert.  +all+ is their nodes, if the caller has them.
        def insert_nodes(roots, all: LiteralBinding.nodes(roots))
          outs = all.select { |n| LINKS.key?(n) }.group_by { |n| LINKS[n] }
          found = {}.compare_by_identity
          return found unless outs.key?(0)

          seen = LiteralBinding.nodes(outs[0]).to_h { |n| [n, true] }.compare_by_identity
          outs.keys.sort.each do |place|
            next if place == 0

            LiteralBinding.nodes(outs[place]).each do |n|
              next if seen.key?(n)

              seen[n] = true
              found[n] = place
            end
          end
          found
        end

        # +value+ as an insert chain: a frozen Array of library Entries,
        # composed effects, effect Racks, and Procs (empty for OFF values).  Raises Error for anything else,
        # +track+ naming the track in messages.
        def chain(value, track: :x)
          return [].freeze if OFF.include?(value)
          # (a group of library effects is Enumerable: as a list it would run
          # all of them in a row)
          value = [value] if value.is_a?(Hash) || value.is_a?(Library::Heads::Query)
          Array(value).flat_map { |v| one(v, track) }.map { |v| GraphNode::Reverb.entry_as_of(v) }.freeze
        end

        # The effect entry (or Proc) for one insert value.
        def one(value, track)
          case value
          when Library::Entry
            return [value] if value.kind == :effect
            raise Error, "fx #{track.inspect}: #{value.head_path} is #{a_kind(value)}, not an effect (L.fx lists effects)"
          when Proc, Method, Library::Composed
            [value]
          when Library::Heads::Query
            raise Error, Library::Heads.several(value, "fx #{track.inspect}")
          when Rack
            return [value] if value.kind == :effect
            raise Error, "fx #{track.inspect}: #{value.label} is #{a_kind(value)} rack (#{value.signature}), not an effect rack (audio in, audio out)"
          when Symbol
            [lookup(value, track)]
          when Hash
            value.map { |family, name|
              raise Error, "fx #{track.inspect}: give { family: :name } (e.g. { reverb: :plate }; got #{value.inspect})" unless family.is_a?(Symbol) && name.is_a?(Symbol)
              e = Library.index.lookup(family, name)
              e ||= Library.index.entries(family: family).find { |x| x.name == name }
              raise Error, "fx #{track.inspect}: no #{family} #{name.inspect}#{Library.suggest(name, Library.index.entries(family: family).map(&:name))}" unless e
              one(e, track).first
            }
          else
            raise Error, "fx #{track.inspect}: an effect is a library effect (L.fx.hall, :hall, L.fx.hall.lp4(3000)), a { family: :name } pair, an effect rack " \
                         "(rack(:glue), arack { |sig| ... }), a Proc taking the signal, or a list of those (got #{value.class})"
          end
        end

        # The effect entry named +name+ (a Symbol) among the library's
        # effects: the one of that name, else Error naming the choices.
        def lookup(name, track)
          hits = Library.index.entries(kind: :effect).select { |e| e.name == name }
          return hits.first if hits.length == 1
          if hits.empty?
            names = Library.index.entries(kind: :effect).map(&:name).uniq
            raise Error, "fx #{track.inspect}: no effect #{name.inspect}#{Library.suggest(name, names)} (L.fx lists effects)"
          end
          raise Error, "fx #{track.inspect}: #{hits.length} effects are named #{name} (#{hits.map(&:head_path).join(', ')}): give one, " \
                       "e.g. fx #{track.inspect}, #{hits.first.head_path}"
        end

        # +graph+ through +chain+ (see #chain), in order: each link is
        # called with the graph so far (Entries, Racks, Procs, and a
        # Library::Composed's own Steps, whose #call is this too), blocks
        # through #call_link.
        def apply(chain, graph)
          return graph if chain.nil? || chain.empty?
          chain.each_with_index.reduce(graph) { |g, (f, i)| call_link(f, g, i) }
        end

        # The name of the recorded scope a track's effect block builds in
        # (#call_link): its calls are keyed [:top, :track_fx, index, ...].
        LINK_CALL = :track_fx

        # +graph+ through +f+, link +index+ of a track's chain (0 for the
        # first).  A block (#block?) builds in a recorded scope of its own
        # (GraphNode::Recipe.in_scope, LINK_CALL with ordinal +index+), so
        # its calls are keyed apart from the patch's and from other
        # links' (fx-recipes-1): a literal in it can be bound
        # (LiteralBinding; `bind :pad, lp4: :cutoff` rewrites the block),
        # while it prints and plays as before.
        #
        # Inside #for_track, a library effect with params (an Entry or a
        # composed effect) builds as an insert link of that track
        # (TrackKnobs.inserting): its params become the track's knobs
        # (:"pad/fx/mix"; fx-knobs-2), as an instrument preset's do.
        def call_link(f, graph, index)
          if (on = Thread.current[:mb_sound_fx_track])
            # (the links of a composed effect, inside its own link, are its)
            return Internal.with_local(:mb_sound_fx_track, nil) {
              link = on[2][index]
              link ? TrackKnobs.inserting(on[0], on[1], link) { call_link(f, graph, index) } : call_link(f, graph, index)
            }
          end
          return apply_entry(f, graph) if f.is_a?(Library::Entry)
          return f.call(graph) unless block?(f)
          GraphNode::Recipe.in_scope(LINK_CALL, index, [graph]) { f.call(graph) }
        end

        # +graph+ through library effect +entry+: a family preset building
        # as an insert link (TrackKnobs.inserting) is given its params'
        # knobs and turned values (TrackKnobs.insert_values; documents make
        # theirs as they load, TrackKnobs.params_for and .rack_knob).
        def apply_entry(entry, graph)
          link = TrackKnobs.insert_link
          return entry.call(graph) unless link && link.entry == entry && entry.family != :preset
          given = TrackKnobs.insert_values(link)
          given.empty? ? entry.call(graph) : entry.call(graph, **given)
        end

        # Runs the block with the links of +chain+ that Fx.call_link builds
        # being track +track+'s effect insert in +session+ (see #call_link;
        # TrackKnobs.insert_names): Track#build, a patch check's build, a
        # bind's test build.  Without a track or session, plain.
        #
        # Knobs the chain's blocks read once while they build (`mix:
        # knob(:cross)`) are noted for the chain (TrackKnobs.note_build_read),
        # so turning one rebuilds the track.
        def for_track(track, session, chain, &block)
          return yield if track.nil? || session.nil? || chain.nil? || chain.empty?
          Internal.with_local(:mb_sound_insert_build, [track, session, chain]) {
            Internal.with_local(:mb_sound_fx_track, [track, session, TrackKnobs.insert_names(track, chain)], &block)
          }
        end

        # The chain index of the effect block a recorded call key
        # (GraphNode::Recipe.key_of) was made in (see #call_link), or nil
        # for a key of the patch's own.
        def link_of_key(key)
          key.is_a?(Array) && key[1] == LINK_CALL && key[2].is_a?(Integer) ? key[2] : nil
        end

        # A short label for +chain+ ("L.fx.hall", "L.fx.juno1 + L.fx.hall",
        # "off"), for journal entries and messages.  With +where+, a block
        # says where it was written ("L.fx.hall + a block at (pry):12"; the
        # track listing, fx-recipes-1: the maintainer couldn't see his
        # effects).
        def label(chain, where: false)
          return 'off' if chain.nil? || chain.empty?
          chain.map { |f|
            case f
            when Library::Entry then f.given_path
            when Library::Composed then f.head_path
            when Rack then f.name ? "rack(#{f.name.inspect})" : "an #{f.constructor}"
            else where && (at = block_location(f)) ? "a block #{at}" : 'a block'
            end
          }.join(' + ')
        end

        # Where effect block +f+ was written ("at (pry):12", "at
        # bin/x.rb:4"), "from a document" for one a set document loaded,
        # or nil.
        def block_location(f)
          return 'from a document' if f.respond_to?(:graph_io_source)
          file, line = f.source_location
          file && "at #{Internal.relative_to_pwd(file)}:#{line}"
        rescue StandardError
          nil
        end

        # True for a link that is code (a Proc or Method taking the
        # signal), which set documents print by building it (see
        # GraphIO::SetWriter#fx_value).
        def block?(f)
          f.is_a?(Proc) || f.is_a?(Method)
        end

        # +chain+ as the value a set document's track line prints (Symbols,
        # or { family: :name } where a Symbol names another effect too; a
        # named rack by its name; a composed effect as itself, which prints
        # as written: L.fx.room_smash.limit), or nil if a Proc or an
        # anonymous rack is in it (GraphIO::SetWriter#fx_value prints
        # blocks by building them).
        def set_value(chain)
          return nil if chain.nil? || chain.empty?
          vals = chain.map { |e| link_value(e) }
          return nil if vals.any?(&:nil?)
          vals.length == 1 ? vals.first : vals
        end

        # One link of a chain as set_value prints it, or nil for a block or
        # an anonymous rack.
        def link_value(e)
          return e if e.is_a?(Library::Composed) || (e.is_a?(Library::Entry) && !e.given.empty?)
          return nil unless e.is_a?(Library::Entry) || e.is_a?(Rack) && e.name
          family = e.is_a?(Rack) ? :preset : e.family
          hits = Library.index.entries(kind: :effect).select { |x| x.name == e.name }
          hits.length <= 1 ? e.name : { family => e.name }
        end

        # A track's effect insert as `fx :x` returns it (fx-recipes-1): the
        # chain's Array (its links, in order; == a plain Array of them)
        # that prints as Ruby: `[:juno1, ->(sig) { sig.lp4(900) }]` (its
        # blocks built on a stand-in input, as set documents save them:
        # GraphIO::SetWriter#fx_text), or its labels with where each block
        # was written if a block can't be printed.  #source and #to_ruby
        # give the same text (the maintainer tried `fx(:pad).source`).
        class Chain < Array
          def initialize(list, arrangement:, track:)
            super(list)
            @arrangement = arrangement
            @track = track
          end

          # The chain as Ruby (see the class description); raises
          # GraphIO::DumpError naming what can't print.
          def to_ruby
            return '[]' if empty?
            GraphIO::SetWriter.new(@arrangement).fx_text(@track)
          end
          alias to_rb to_ruby

          # #to_ruby, else the labels (Fx.label with where: true).
          def inspect
            to_ruby
          rescue StandardError => e
            "#<fx #{@track.inspect}: #{Fx.label(self, where: true)} (#{e.message.lines.first.to_s.chomp})>"
          end
          alias source inspect
          alias to_s inspect

          # A plain Array of the links (for Array methods returning copies).
          def to_a = Array.new(self)

          def pretty_print(q) = q.text(inspect)
        end

        def a_kind(entry)
          k = entry.kind.to_s
          "#{k.match?(/\A[aeiou]/) ? 'an' : 'a'} #{k}"
        end

        # Why +command+ (e.g. "fx :drums") can't put effects on track
        # +name+, which plays a graph (no patch), and what works.  (Sampler
        # instruments and SoundFonts given to `track` are patch tracks, so
        # they take inserts: InstrumentPatch.voice?; the maintainer's take,
        # 2026-11-21: "Why can I not put effects on a soundfont track?")
        def midi_track_message(command, name)
          "#{command}: #{name.inspect} plays a MIDI destination: its sound is the synth's, so there is no audio to put effects on.  " \
            "MIDI transforms go on the clip or stream instead (bg #{name.inspect}, riff.echo(1.n8, 3)); effects on the synth's audio need it recorded in"
        end

        def graph_track_message(command, name, _graph)
          "#{command}: effect inserts go on tracks with an instrument or a patch block, and #{name.inspect} plays a graph: " \
            "its effects go in its graph (track #{name.inspect}, graph.reverb(...)), or give it a patch block that builds the graph from its clip"
        end
      end

      # Gives track +name+ the effect insert +value+ (see Fx; :off takes it
      # out).  On a playing track the change rebuilds it at +point+ (its
      # launch point by default), carrying the instrument's state and
      # spilling the old effect's tail: one command, one undo step; a
      # stopped track plays it from its next launch (also one undo step,
      # as a stopped track's redefinition is).  An armed track's monitor
      # and a cued track's copy take the new effects at once
      # (BuildCopies#sync_copies, at the end of the command).  Returns the journal entry, or the track's name
      # when nothing was playing.
      def fx(name, value, point = LaunchPoint::NONE)
        tr = tracks[name] or raise ArgumentError, "fx #{name.inspect}: no track #{name.inspect}#{GraphIO.suggest(name, tracks.keys)}"
        raise Fx::Error, Fx.graph_track_message("fx #{name.inspect}", name, tr.graph) unless tr.patch?
        if InstrumentPatch.voice_of(tr.patch).is_a?(MIDI::Destination) && !(value.nil? || value == :off)
          raise Fx::Error, Fx.midi_track_message("fx #{name.inspect}", name)
        end
        chain = Fx.chain(value, track: name)
        return name if (tr.fx || []) == chain # (the same effects: nothing changes)

        # (an effect new in its place starts its knobs at its params'
        # values; one that stays keeps them, turned or not: TrackKnobs.
        # On a playing track, reused knobs take their new values at its
        # launch point, as a new instrument's do)
        playing = (tr.clip || resting?(name)) && @session.playing_after_queue?(name)
        landings = {}
        specs = @session.start_ahead(@session.knobs.keys) if playing
        resets = TrackKnobs.insert_resets(name, tr.fx, chain)
        defer = ->(&b) { TrackKnobs.insert_resetting(resets) { playing ? TrackKnobs.deferring(landings) { b.call } : b.call } }
        # (built on the track's patch first, so an insert that fails on
        # what it plays changes nothing: PatchCheck#check_fx)
        defer.() { check_fx(tr, chain, what: "fx #{name.inspect}", rebuild: playing) } or return nil
        chain = nil if chain.empty?

        entry = nil
        @session.command("fx #{name.inspect} -> #{Fx.label(chain)}") {
          before = undo_state
          @mutex.synchronize { tr.fx = chain }
          if playing
            entry = defer.() { rebuild_track(tr, point, nil, carry: true, spill: true) }
            time = entry&.time || resolve(tr.q || @quant, tr, point)
            TrackKnobs.land(@session, landings, time, after: entry)
            @session.land_specs(time, after: entry)
          end
          @session.note_undo_extra(self, before, undo_state)
        }
        playing ? entry && @session.journal[entry.seq] : name
      ensure
        drop_checked_build
        @session.stop_ahead(specs) if specs
      end
    end
  end
end

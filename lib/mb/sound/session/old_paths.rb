module MB
  module Sound
    class Session
      # What the names of an older set, take, or `with` are called now.  The one
      # place that translates; everything else has today's names.
      #
      # Three rules wrote names:
      #
      # - before format 38, by the calls or by the first route
      #   (Container::OldNames, a frozen copy): a build finds its parts by the
      #   old rule and notes what each is called now (#legacy_paths!);
      # - before format 44, today's rule with some words that came from classes
      #   (Container::PlayerWords): #current;
      # - today's (Container::Routes).
      #
      # An old name says "the number called so in that version's sound", so only
      # the built sound can say which that is: a set's text is translated against
      # the build its track line makes (GraphIO::Loader::OldLines), its knob lines
      # and `with` as that build adopts its numbers.
      class Container
        # The paths that +path+ (a Symbol), written in the set this sound was
        # loaded from, has now: one, more where an old line moved the numbers of
        # two synths (#twins), and +path+ itself where nothing was renamed.  By
        # the rule of the set's format: before 38 the names of the time
        # (#legacy!, #translate), before 44 the old words (#current).
        #
        # For the set's text alone.  What somebody types, and a take's lines, are
        # read by today's names and #current (Session::Lookup#knob_called).
        def now_called(path)
          unless legacy?
            now = current(relative(path))
            return [now ? Name.join(@name, now) : path]
          end
          t = translate(path)
          # (a number only the track's second synth has)
          rel = relative(t).to_s
          t = twins(t).first || t unless path?(rel) || ending_paths(rel).any?
          [t, *twins(t)]
        end

        # Marks this container's paths as a set saved before format 37
        # names them (the rule before K40: names, else call ordinals, else
        # build order; #legacy_keys_for): each build maps those keys to
        # the routes that name the same nodes now, gives the set's knob
        # lines (#saved!) and a library entry's `with` paths their new
        # paths, and #translate does the same for the set's other lines.
        # Another instrument is another sound, without it.  This is exactly as right as
        # the old load was: the old lines were written from the live build.
        #
        # +rule+ :routes is for a set of format 37 (OldNames.routes), :calls
        # for one before it (OldNames.calls).
        def legacy!(rule = :calls)
          @lock.synchronize { @legacy = rule; @legacy_map ||= {}; @legacy_build ||= {} }
          self
        end

        # Marks this container's sound as the one a set of format 38 or later
        # plays.  A set from before 38, loaded and saved until 2026-12-24, could
        # keep in its `with` a name of its own format that nothing has now
        # (`L.inst.clean_808.with(env: { sustain: 0.0 })`), and was refused.
        # Such a name is told from a mistyped one by the old rules: one they
        # gave a number of this very sound that has no name now
        # (#note_old_withs) is said and left out, as in the old set, and any
        # other is an error.
        def old_withs!
          @lock.synchronize { @old_withs = true }
          self
        end

        # The rule a #legacy? container's old keys followed (see #legacy!).
        def legacy_rule = @lock.synchronize { @legacy }

        # True while this container reads paths by the rule before format
        # 37 (see #legacy!).
        def legacy? = @lock.synchronize { !!@legacy }

        # +path+ (:"a/env[1]/attack", or relative) as the path the node it
        # named before format 37 has now (:"a/filter/cutoff/env/attack"),
        # the same Symbol form as given; +path+ itself when this container
        # isn't #legacy? or its builds so far have no node of that old key.
        def translate(path)
          s = path.to_s
          full = Name.under?(s, @name)
          rel = full ? Name.below(s, @name) : s
          map = @lock.synchronize { @legacy ? @legacy_map.dup : nil } or return path
          t = Container.translated(rel, map) or return path
          t = Name.join(@name, t).to_s if full
          path.is_a?(Symbol) ? t.to_sym : t
        end

        # The other paths +path+ (as #translate gave it) named in an old set,
        # those of the second synth in a track (#legacy_paths!).
        def twins(path)
          s = path.to_s
          rel = Container.normal(Name.below(s, @name))
          heads = @lock.synchronize { @twins ? @twins.dup : EMPTY_TWINS }
          return [] if heads.empty?
          known = route_paths
          rel = ending_paths(rel).then { |e| e.length == 1 ? e[0] : rel } unless known.include?(rel)
          heads.filter_map { |n, first|
            next unless rel == first || Name.under?(rel, first)
            t = "#{n}#{rel[first.length..]}"
            next unless known.include?(t) && @lock.synchronize { twin_of(t) } == rel
            Name.join(@name, t)
          }.uniq
        end

        EMPTY_TWINS = {}.freeze
        private_constant :EMPTY_TWINS

        # +rel+ (a relative path by the rule before format 37) with its
        # node key (its first segment) given its route from +map+ ({ old
        # key => new key }), or nil when +map+ has no such key or it maps
        # to itself.
        def self.translated(rel, map)
          rel = normal(rel)
          return map[rel] == rel ? nil : map[rel] if map.key?(rel)
          # (the longest beginning the map knows: a key may be a route,
          # :"lp4/cutoff/env")
          head, rest = Name.beginning(rel) { |h| map.key?(h) }
          head.nil? || map[head] == head ? nil : "#{map[head]}#{rest}"
        end

        # True if +path+ (relative or full) is one a set before format 38 gave
        # a node that has none now.
        def gone?(path)
          rel = Container.normal(Name.below(path, @name))
          @lock.synchronize { (@gone_keys || []).any? { |g| Name.under?(rel, g) } } && translate(rel) == rel
        end

        # +path+ (relative, as it is named now) as sets before format 44 named
        # it; itself where that is the same.
        def old_path(path)
          olds = @lock.synchronize { @olds } or return path
          at = +''
          Name[path.to_sym].parts.map { |seg|
            word, leaf = Name.cable_leaf(seg)
            was = leaf.nil? ? olds[at + seg] || olds["#{at}#{seg}."] : olds["#{at}#{word}."]
            at << seg << '/'
            was ? [was, leaf].compact.join('.') : seg
          }.join('/')
        end

        # Relative path +rest+ of a set before format 44, a node, a number, or
        # a cable's, or the ending of one, as it is named now; nil where it has
        # none of the old words or names nothing here.
        def current(rest)
          rest = Container.normal(rest)
          return nil unless @lock.synchronize { @olds } && rest.match?(PlayerWords::ANY)

          want = Name.segments(rest)
          list = route_paths.map { |p| [Name.segments(p), Name.segments(old_path(p))] }
          want.length.downto(1) do |n|
            now, = list.find { |_, was| was.first(n) == want.first(n) }
            return (now.first(n) + want.drop(n)).join('/') if now && was_word?(want.first(n))
          end
          ends = list.select { |_, was| was.length > want.length && was.last(want.length) == want }.map(&:first).uniq
          ends.length == 1 ? ends[0].join('/') : nil
        end

        # Has this container know the names of +words+ (a PlayerWords).
        def renamed!(words)
          return if words.olds.empty?

          @lock.synchronize { @olds = (@olds || {}).merge(words.olds) }
        end

        # Notes that the wire named +now+ into +path+ was +was+.
        def wire_renamed!(path, now, was)
          return if now == was

          @lock.synchronize { @olds = (@olds || {}).merge("#{Container.normal(path)}/#{now}." => was) }
        end

        private

        # [[node, key], ...] for the nodes of +order+ by the rule this
        # container's set was saved under (#legacy!; OldNames).
        def legacy_keys_for(order)
          keys = legacy_rule == :routes ? OldNames.routes(order, @name) : OldNames.calls(order, @name)
          order.filter_map { |n| [n, keys[n]] if keys.key?(n) }
        end

        # For a #legacy? container: maps the old keys of +order+'s nodes
        # (#legacy_keys_for) to their routes (+keys+), and renames the set's
        # knob lines (#saved!) and the build's `with` paths by it.
        #
        # +after+: +order+ is the chain after a synth, whose keys count on
        # from its voices' (#past_lanes), then as now.
        # +whole+ is the graph the old rule counted in where it is more than
        # +order+ (a voice with a synth in it).
        #
        # Synths added in one track shared their names then, a line of one
        # moving both: the second one's names here are noted as twins of the
        # first's (#twin_of), and take its lines too.
        def legacy_paths!(keys, order, after: false, whole: order)
          return unless legacy?

          list = legacy_keys_for(whole)
          unless whole.equal?(order)
            here = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
            list = list.select { |n, _| here.key?(n) }
          end
          after ? list = past_lanes(list, @old_lanes, apart: true) : @old_lanes.concat(list.map(&:last))
          old = list.to_h { |n, k| [n, k] }.compare_by_identity
          map = {}
          keys.each { |n, k|
            o = old[n] && Container.normal(old[n]) or next
            # (a sum's levels number by number, #slot_moves: another sum, in
            # the chain after the voices, may have had the same key)
            # (both of a chain's channels, whose shared level has one slot,
            # by their keys, which no voice has)
            if n.is_a?(GraphNode::Strip) && !(after && !@old_lanes.include?(o)) then map["#{o}/offset"] ||= "#{k}/offset"
            else map[o] ||= k
            end
          }
          slot_moves(order, old, keys).each { |o, n| map[o] ||= n }
          # (before the renames: a sum of the code's may take a gone node's name)
          inside_builders!(order, keys, old)
          renames = []
          @lock.synchronize {
            # (one map per build, the first node of an old key winning: a
            # synth's voice and the chain after it shared one key under the
            # old rule, and the voice adopts first; a later build's map
            # stands for #translate; review 2, finding 6)
            map.each { |o, n| (@twins ||= {})[n] = @legacy_build[o] if @legacy_build.fetch(o, n) != n } unless after
            @legacy_build.merge!(map) { |_, a, _| a }
            @legacy_map = @legacy_map.merge(@legacy_build)
            done = (@legacy_overrides_done ||= Set.new)
            prior = done.dup
            @overrides = @overrides.each_with_object({}) { |(p, o), out|
              # (one no node here has waits for the rest of the build: the
              # chain after a synth)
              t = Container.translated(p, @legacy_build) unless prior.include?(p)
              done << t if t
              o = o.merge(given: out[t][:given] | o[:given]) if t && out.key?(t) # (two old names of one number)
              out[t || p] = o
            }
            # (each line's name once, all at once: a line already given its
            # route keeps it, and the renames form a permutation; review 2,
            # finding 2: renamed one after another, a pair of old keys that
            # swapped landed both lines on one node)
            translated = (@legacy_translated ||= Set.new)
            before = translated.dup
            @saved = @saved.to_set.map { |name|
              next name if before.include?(name)
              rel = Name.below(name, @name)
              t = Container.translated(rel, @legacy_build) or next name
              to = Name.join(@name, t).to_s
              translated << to
              renames << [name, to]
              to
            }.to_set
            renames.each { |from, to| @saved_written[to] = @saved_written.delete(from) if @saved_written&.key?(from) }
          }
          rename_permutation(one_line_each(renames))
        end

        # Notes the names that format 37 and those before it gave the numbers of
        # this build that have none now, being inside a builder, where a set's
        # `with` may hold one (#old_withs!).  +wholes+ are the graphs of its
        # synths' voices, +chain+ what comes after them, and +kept+ the nodes
        # with a name now: an old name of one of those stays an error, since
        # what else the `with` names may have moved too.
        def note_old_withs(wholes, chain, kept)
          return unless @lock.synchronize { @old_withs && !@overrides.empty? }

          here = kept.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
          gone = {}
          named = Set.new
          %i[routes calls].each do |rule|
            lists = wholes.map { |order| OldNames.public_send(rule, order, @name).to_a }
            lists << past_lanes(OldNames.public_send(rule, chain, @name).to_a, lists.flatten(1).map(&:last), apart: true)
            lists.flatten(1).each do |n, key|
              OldNames.settings(n).each do |port|
                path = Container.normal("#{key}/#{port}")
                here.key?(n) ? named << path : gone[path] ||= n.public_send(port)
              end
            end
          end
          gone = gone.except(*named)
          @lock.synchronize {
            (@old_names ||= Set.new).merge(gone.keys)
            (@gone_numbers ||= {}).merge!(gone.select { |_, v| v.is_a?(Numeric) })
          }
        end

        # The path (relative) whose line in an old set moved the number at
        # +path+ too, or nil (#legacy_paths!).  (+@lock+ held)
        def twin_of(path)
          twins = @twins or return nil
          head, rest = Name.beginning(path) { |h| twins.key?(h) }
          head && "#{twins[head]}#{rest}"
        end

        # The knob of an old set's line for the twin of +path+ that nothing
        # there took (the first synth has no such number), renamed +kname+;
        # or nil.
        def twin_line(path, kname)
          from = @lock.synchronize {
            t = twin_of(path) or return nil
            next if @entries.key?(t.to_sym)
            from = Name.join(@name, t).to_s
            next unless @saved.delete?(from)
            @saved << kname.to_s
            (@lined ||= {})[t] = path
            @saved_written[kname.to_s] = @saved_written.delete(from) if @saved_written&.key?(from)
            from
          } or return
          @session.knob_named(from.to_sym)&.tap { |k| @session.rename_knob(k, kname.to_sym, quiet: true) }
        end

        # Starts new cell +k+ at +path+ where its twin is, with its range: in
        # the old set the two were one, whatever the second synth's code said
        # (a default it left out, :amp_env's attack, was the first's).
        def start_as_twin(k, path, param)
          twin = @lock.synchronize { (t = twin_of(path)) && (@lined&.[](t) || t) } or return
          t = @session.knob_named(Name.join(@name, twin)) or return
          v = t.latest_value
          old = t.spec.param
          @session.respec_sound(k, range: old.range, curve: old.curve) if !param.choices? && old.type == param.type
          if param.choices?
            v = (t.spec.choices? && param.range.index(t.spec.choice(v))&.to_f) or return
          else
            fit!(k, v)
          end
          k.start_at(v)
        end

        # { old path => path } of the numbers inside written sums
        # (`mix/saw.level`) that are named by what the sum feeds, where that
        # is another place now: an input that wasn't a parameter then
        # (`env/t2_level/punch.level` is `env/segment[1]/level/punch.amount`),
        # a node that had no key (a sum into a formant), or a sum inside one
        # of those.  Those named alike now are there too: another synth's number
        # of the same old name isn't the first to claim it (#legacy_paths!).
        def slot_moves(order, old, keys)
          was = slot_paths(order, old, OldNames) { |n, port| (OldNames.settings(n) || []).include?(port) ? port : nil }
          now = slot_paths(order, keys.each_with_object({}.compare_by_identity) { |(n, k), h| h[n] = k }, Container) { |n, port| n.port_parameter(port) }
          was.filter_map { |slot, path| [Container.normal(path), now[slot]] if now[slot] }.to_h
        end

        # { [a sum's or map node's id, its number] => path } for nodes keyed
        # by +keys+, in the order #adopt_keyed takes them (the first to reach
        # a number names it); +words+ names its sources (.source_word), and
        # the block gives the parameter an input feeds, or nil.
        def slot_paths(order, keys, words)
          roots = []
          order.each do |n|
            key = keys[n] or next
            next if n.is_a?(GraphNode::MapNode) || n.is_a?(GraphNode::Strip) || !n.respond_to?(:sources)
            n.sources.each do |port, x|
              a = affine_root(x) or next
              param = yield(n, port)
              next if param.nil? && words.equal?(Container) && !Routes.input_levels?(n, port)
              roots << [a, "#{key}/#{param || port}", param || (words.equal?(Container) && !Routes.audio?(port)) ? 'amount' : 'level']
            end
          end
          order.each { |n| roots << [n, keys[n], 'level'] if n.is_a?(GraphNode::Strip) && keys[n] }
          out = {}
          done = {}.compare_by_identity
          roots.each do |sum, place, leaf|
            next if done.key?(sum)
            terms = []
            affine_walk(sum, 1.0, [], terms, done)
            seen = Hash.new(0)
            wires = PlayerWords::Wires.new.expect(terms.map(&:first)) if words.equal?(Container)
            terms.each do |src, n, name, _|
              if wires then w, i = wires.name(src)[0], 0
              else
                w = words.source_word(src)
                i = seen[w]
                seen[w] += 1
              end
              # (a level two sums share, one folded into the other, is one
              # cell: the first one's)
              twin = n.respond_to?(:twin_of) && n.twin_of(name)
              out[[n.__id__, name]] ||= (twin && out[[twin[0].__id__, twin[1]]]) || "#{place}/#{Name.numbered(w, i)}.#{leaf}"
            end
          end
          out
        end

        # Lists the set's lines for nodes a builder now holds inside (+old+:
        # { node => its key then }; format 38): the builder's own settings
        # are its cells, so such a line lands nowhere, and the code's
        # number plays (#mismatches).
        def inside_builders!(order, keys, old)
          kept = keys.each_with_object({}.compare_by_identity) { |(n, _), h| h[n] = true }
          gone = order.filter_map { |n| Container.normal(old[n]) if old[n] && !kept.key?(n) }.uniq
          gone -= keys.map { |n, _| old[n] && Container.normal(old[n]) }
          return if gone.empty?

          numbers = order.each_with_object({}) { |n, h|
            next unless old[n] && gone.include?(key = Container.normal(old[n]))
            (OldNames.settings(n) || []).each { |port| (v = n.public_send(port)).is_a?(Numeric) && h["#{key}/#{port}"] = v }
          }
          @lock.synchronize { (@gone_keys ||= Set.new).merge(gone); (@gone_numbers ||= {}).merge!(numbers) }
          lost = @lock.synchronize {
            @saved.to_a.select { |name| !@legacy_translated&.include?(name) && gone.any? { |g| Name.under?(name, Name.join(@name, g)) } }.each { |name| @saved.delete(name); @saved_written&.delete(name) }
          }
          lost.each do |name|
            k = @session.knob_named(name.to_sym) or next
            not_placed!(name.to_sym, number(k.latest_value, k), k.latest_value)
            @session.forget_knobs([name.to_sym])
          end
        end

        # +renames+ without the lines after the first that go to one name (the
        # two channels of a sum, which format 37 named apart): one that held
        # another value is listed.
        def one_line_each(renames)
          leaving = renames.map(&:first)
          renames.group_by(&:last).flat_map { |to, list|
            held = @session.knob_named(to.to_sym) unless leaving.include?(to)
            first = held || @session.knob_named(list[0][0].to_sym)
            extra = held ? list : list.drop(1)
            extra.each do |from, _|
              k = @session.knob_named(from.to_sym) or next
              not_placed!(from.to_sym, k.typed_text, k.latest_value, why: "was for one channel of #{to}, which both share now") unless first && same?(k.latest_value, first.latest_value)
              @session.forget_knobs([from.to_sym])
            end
            list - extra
          }
        end

        # Renames Session knobs by +renames+ ([[from, to], ...]) all at
        # once, through names of their own first, so a swap or a chain of
        # names (a -> b, b -> c) moves each knob to its own new name.  A
        # name a knob outside the renames holds already keeps that knob, and
        # the renamed one stays where it was.
        def rename_permutation(renames)
          moving = renames.filter_map { |from, to| (k = @session.knob_named(from.to_sym)) && [k, from.to_sym, to.to_sym] }
          return if moving.empty?
          leaving = moving.map { |_, from, _| from }.to_set
          moving.each_with_index { |(k, from, _), i| @session.rename_knob(k, :"#{from}~legacy#{i}", quiet: true) }
          moving.each do |k, from, to|
            held = @session.knob_named(to)
            target = held && !leaving.include?(to) ? from : to
            @session.rename_knob(k, target, quiet: true)
          end
        end

        # True if the last of the old words in +segs+ or one before it is there
        # (a beginning without one says nothing: `filter` of
        # `filter/sample_wrapper/cutoff`).
        def was_word?(segs) = segs.join('/').match?(PlayerWords::ANY)

        # The knob of an old set's line for the number now at +path+, renamed
        # +kname+; or nil.
        #
        # Renaming a knob renames the amounts of the cables on it, so those of
        # a parameter renamed before are looked for with its new beginning too.
        def old_word_line(path, kname)
          was = old_path(path)
          return nil if was == path

          now = Name.segments(path)
          old = Name.segments(was)
          from = @lock.synchronize {
            name = (0...now.length).lazy.map { |i| Name.join(@name, (now.first(i) + old.drop(i)).join('/')).to_s }.find { |n| @saved.include?(n) } or return nil
            @saved = @saved.to_set { |n| Name.moved(n, name, kname) }
            @saved_written&.transform_keys! { |n| Name.moved(n, name, kname) }
            name
          }
          @session.knob_named(from.to_sym)&.tap { |k| @session.rename_knob(k, kname.to_sym, quiet: true) }
        end
      end
    end
  end
end

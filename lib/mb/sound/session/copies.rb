module MB
  module Sound
    class Session
      # One name for the copies of a unison (live knobs M5; the maintainer's
      # K90 a and K91 a, 2026-12-21).  Every copy keeps a knob of its own
      # (:"lead/lp4/cutoff", :"lead/lp4[1]/cutoff", ...); the unison's name
      # with what its block built after it turns all of them, as a rack's
      # name turns all its instances:
      #
      #     turn :"lead/unison/lp4/cutoff", 1200   # copies at 600, 900, 1200: 1200, 1800, 2400
      #
      # The number is the first copy's; the others keep their distance from
      # it: as a ratio on an exponential knob (cutoffs, times), else as a
      # difference.  Nothing else is new: no knob of the group's own, so a
      # save, undo, takes, and one copy turned alone need nothing.
      class Container
        # Notes which nodes the unisons of +order+ (one voice's graph, or the
        # chain after it) built alike in every copy: { :"unison/lp4" =>
        # ["lp4", "lp4[1]", ...] }, from each node's key (+keys+).  +routes+ are
        # its Routes, when it has them.
        def note_copies(keys, order, routes = nil)
          mixers = order.grep(GraphNode::ChannelMixer::Unison)
          return if mixers.empty?

          key = keys.each_with_object({}.compare_by_identity) { |(n, k), h| h[n] = k }
          places = (routes || routes_of(order)).places
          found = Container.copies_in(order, places, key)
          return if found.empty?
          @lock.synchronize {
            into = @new_copies || (@copies ||= {})
            # (a unison in the chain after one in the voices has its name: the
            # second counts on, `unison[1]`; the same one built again doesn't)
            found.group_by { |k, _| Name[k].parts.first }.each do |head, groups|
              word = head.to_s.sub(/\[\d+\]\z/, '')
              i = head.to_s[/\[(\d+)\]\z/, 1].to_i
              named = ->(n) { groups.to_h { |k, list| [Name.join(n == 0 ? word : "#{word}[#{n}]", *Name[k].parts.drop(1)), list] } }
              i += 1 while named.(i).any? { |k, list| into.key?(k) && into[k] != list }
              into.merge!(named.(i))
            end
          }
        end

        # True if +values+, one for each copy, are what a setting of the copies
        # holds: they are saved and printed as each copy's own, so the code's
        # one print of the block loses nothing.
        def copies_hold?(values)
          return false unless values.all? { |v| v.is_a?(Numeric) }
          same = ->(list) { list.zip(values).all? { |a, b| a.is_a?(Numeric) && same?(a, b) } }
          groups = @lock.synchronize { (@copies || {}).values.select { |l| l.length == values.length } }
          groups.any? { |list|
            entries.each_key.any? { |p|
              rest = p.to_s.start_with?("#{list[0]}/") ? p.to_s[list[0].length..] : next
              cells = list.map { |k| entry("#{k}#{rest}")&.knob&.cell }
              next if cells.any?(&:nil?)
              same.(cells.map(&:written)) || same.(cells.map(&:defined)) || same.(list.map { |k| entry("#{k}#{rest}").knob.latest_value })
            }
          }
        end

        # The knob of the first copy that knob +k+ is another copy of, or nil.
        def first_copy(k)
          return nil unless k.cell&.container.equal?(self)
          rel = relative(k.name).to_s
          @lock.synchronize { (@copies || {}).values }.each do |list|
            at = list.drop(1).find { |key| rel.start_with?("#{key}/") } or next
            return entry("#{list.first}#{rel[at.length..]}")&.knob
          end
          nil
        end

        # { group key => [keys] } for the unisons of +order+, each at its
        # place in +places+ ({ node => route key }), a unison inside another's
        # copies under the outer one's name.
        def self.copies_in(order, places, key)
          inside = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
          mixers = order.grep(GraphNode::ChannelMixer::Unison)
          reach = mixers.to_h { |m| [m, m.inputs.map { |x| reached(GraphNode.climb_tee_tree(x), inside) }] }.compare_by_identity
          outer = mixers.reject { |m| mixers.any? { |o| !o.equal?(m) && reach[o].any? { |set| set.key?(m) } } }
          outer.each_with_object({}) { |m, out|
            place = places[m] or next
            times = Hash.new(0).compare_by_identity
            reach[m].each { |set| set.each_key { |n| times[n] += 1 } }
            # (what every copy reads, one envelope for all, is no copy's)
            copies = reach[m].map { |set| order.select { |n| set.key?(n) && times[n] == 1 } }
            groups = copies.map { |own| local_keys(own, key) }
            groups.flat_map(&:keys).uniq.each do |k|
              list = groups.flat_map { |g| g[k] || [] }.uniq
              out[Name.join(place, k)] = list if list.length > 1
            end
          }
        end

        # { key as if copy +own+ (its nodes) were alone => [its nodes' keys] }.
        def self.local_keys(own, key)
          places = Routes.new(own) { true }.places
          inner = copies_in(own, places, key)
          grouped = inner.values.flatten.to_h { |k| [k, true] }
          plain = own.each_with_object({}) { |n, h| (h[places[n].to_sym] ||= []) << key[n] if key[n] && places[n] && !grouped[key[n]] }
          plain.merge(inner)
        end
        private_class_method :local_keys

        # The nodes +n+'s graph holds of those in +inside+, itself included.
        def self.reached(n, inside)
          set = {}.compare_by_identity
          stack = [n]
          until stack.empty?
            x = stack.pop
            next if set.key?(x) || !inside.key?(x)
            set[x] = true
            x.sources.each_value { |y| stack << y unless y.is_a?(Numeric) } if x.respond_to?(:sources)
          end
          set
        end
        private_class_method :reached

        # The knobs of the copies that +path+ names (:"unison/lp4/cutoff",
        # relative or full), first copy first, or nil if it names no unison's.
        def copies(path)
          rel = relative(path).to_s
          map = @lock.synchronize { @copies } or return nil
          head = rel
          until map.key?(head.to_sym)
            at = head.rindex('/') or return nil
            head = head[0...at]
          end
          rest = rel[head.length..]
          return nil if rest.empty?
          knobs = map[head.to_sym].filter_map { |k| entry("#{k}#{rest}")&.knob }.uniq
          knobs.empty? ? nil : knobs
        end

        # The paths of the unisons' groups, without the setting
        # (:"unison/lp4").
        def copy_groups = @lock.synchronize { (@copies || {}).keys }
      end

      module Knobs
        # The knobs of the copies +name+ stands for (Container#copies), or nil.
        def unison_copies(name)
          nm = Name[name.to_sym]
          return nil if nm.parts.length < 3
          container?(nm.owner)&.copies(name)
        end

        # Turns +knobs+, a unison's copies, together: the first to +value+,
        # the others keeping their distance from it (see session/copies.rb).
        # One that would pass its range stops all of them there, so the
        # distances stay.  +options+ are #turn's.
        def turn_copies(name, knobs, value, **options)
          given = value
          first = knobs.first
          value = knob_value(first, value)
          return nil if value.nil? && !given.nil?
          unless value.is_a?(Numeric)
            raise ArgumentError, "turn #{name.inspect} takes a number: it turns #{knobs.length} copies, each its own knob (to move them, wire #{name.inspect}, 0.3.hz.lfo, 1.oct)"
          end
          now = knobs.map { |k| queued_turn_value(k) || k.latest_value }
          to = Copies.moved(knobs.map(&:spec), now, value)
          unless first.spec.choices? || (to[0] - value).abs <= 1e-9 * [value.abs, 1].max
            stop = knobs.zip(to).find { |k, v| v <= k.range.begin * (1 + 1e-9) || v >= k.range.end * (1 - 1e-9) }&.first
            warn "turn #{name.inspect}: stopped at #{first.typed_text(to[0])}, where #{(stop || first).name.inspect} meets the end of its range"
          end
          command("turn #{name.inspect}") {
            knobs.zip(to).map { |k, v| turn(k.name, k.spec.param&.type == :duration ? Sequence::Duration.new(v.to_f.rationalize(Rational(1, 1_000_000))) : v, **options) }
          }
        end
      end

      module SoundEdits
        # A live cable from +source+ to each of the copies +path+ stands for
        # (#wire_param): one source, moving them alike by +amount+, so they
        # keep their distance.  One undo step.  Returns the cables' paths.
        def wire_copies(path, copies, source, amount, curve: nil, start_time: nil)
          if amount.nil?
            raise ArgumentError, "wire #{path.inspect} moves #{copies.length} copies, each around its own number: give an amount (wire #{path.inspect}, 0.3.hz.lfo, 1.oct)"
          end
          command("wire #{path.inspect}") { copies.map { |k| wire_param(k.name, source, amount, curve: curve, start_time: start_time) } }
        end

        # The cables :"lead/unison/lp4/cutoff/lfo" stands for: each copy's of
        # that name, or nil.
        def copies_cables(path)
          base, _, leaf = path.to_s.rpartition('/')
          knobs = unison_copies(base) or return nil
          # (the ones wired together: one source, under whatever name a copy
          # that had a cable of its own gave it)
          source = ->(cb) { GraphNode.climb_tee_tree(cb.source) }
          together = knobs.flat_map { |k| k.cables.map { |cb| [k, cb] } }.group_by { |_, cb| source.(cb).__id__ }.values
            .select { |l| l.length > 1 && l.any? { |_, cb| cb.name.to_s == leaf } }.max_by(&:length)
          together&.map { |k, cb| Name.join(k.name, cb.name) }
        end
      end

      # How a unison's copies move together (Knobs#turn_copies).
      module Copies
        # The new values of copies with +specs+ at +now+ when the first goes
        # to +value+.
        def self.moved(specs, now, value)
          return now.map { value } if specs[0].choices?
          now = now.map(&:to_f)
          value = value.to_f
          exp = specs.all? { |s| s.curve == :exp } && now.all? { |v| v > 0 }
          # (a cutoff at 0 or less: the end of its range, so the ratios last)
          value = specs[0].range.begin.to_f if exp && value < specs[0].range.begin && specs[0].range.begin > 0
          if exp && value > 0
            low = now.zip(specs).map { |v, s| s.range.begin / v }.max
            high = now.zip(specs).map { |v, s| s.range.end / v }.min
            r = (value / now[0]).clamp(*[low, high].minmax)
            now.each_with_index.map { |v, i| i == 0 && r == value / now[0] ? value : v * r }
          else
            low = now.zip(specs).map { |v, s| s.range.begin - v }.max
            high = now.zip(specs).map { |v, s| s.range.end - v }.min
            d = (value - now[0]).clamp(*[low, high].minmax)
            now.each_with_index.map { |v, i| i == 0 && d == value - now[0] ? value : v + d }
          end
        end
      end
    end
  end
end

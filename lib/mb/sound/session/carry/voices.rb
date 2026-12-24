module MB
  module Sound
    class Session
      module Carry
        # The voices of a synth that takes the place of one with another
        # number of them, or of a mono one (or the other way around): a line
        # typed again with `voices: 12` over 8 (m7-handover-1; before, the
        # lanes' nodes were copied but not which notes they held, so nothing
        # ever ended those notes).
        #
        # Which lane goes on as which depends on the notes that sound as the
        # swap lands (#lanes), so only that is worked out there.  What pairs
        # with what inside a lane is found on the building thread, once for
        # each two shapes of lane: a synth's lanes come from one block, so
        # there is mostly one shape, and the k-th node of one lane is the
        # k-th of the next.
        class Voices
          # What a lane of one shape gives a lane of another: +pairs+ and
          # +adopts+ (see Plan) and +synths+, as places in the lanes' lists,
          # and the counts of Plan for the lane; +moved+ of the pairs go over
          # moved by a changed setting (Carry.shift).  +crosses+ is true if the
          # two can crossfade (VoiceChanges).
          Match = Data.define(:pairs, :adopts, :synths, :stateful, :uncarried, :left, :changed, :moved, :crosses) do
            # True if a lane goes on whole as the other.
            def whole? = stateful == pairs.length + adopts.length && moved == 0 && uncarried == 0 && left == 0 && changed == 0
          end

          # The new Synth.
          attr_reader :new

          # True if +new+'s lanes don't take over +old+'s by their numbers.
          def self.for?(old, new)
            return false unless Carry.counts

            a = old.allocator
            b = new.allocator
            a.lanes.length != b.lanes.length || a.mono? != b.mono?
          end

          # True for a synth inside a voice of another.
          attr_accessor :inside

          # Prepares +new+ to go on for +old+; +matcher+ pairs the rest of
          # their graphs, and what the lanes of either share.
          def initialize(old, new, matcher)
            @old = old
            @new = new
            @from = lane_nodes(old)
            @to = lane_nodes(new)
            from_own = own(@from, matcher.taken)
            to_own = own(@to, matcher.seen)
            @from_shapes, froms = shapes(@from)
            @to_shapes, tos = shapes(@to)

            found = froms.map { |i|
              tos.map { |j|
                m = Matcher.new(nested: true)
                m.places(old.lane_output_nodes[i].zip(new.lane_output_nodes[j]).reject { |o, n| o.nil? || n.nil? })
                m.inside(@to[j]) { @from[i] }
                m.notes(@from[i], @to[j])
                (m.pairs + m.synths).each { |o, n|
                  next if from_own[o.__id__] && to_own[n.__id__]
                  # (an LFO all voices read, in one lane of a mono synth)
                  from_own.delete(o.__id__)
                  to_own.delete(n.__id__)
                  next if matcher.seen[n.__id__] || matcher.taken[o.__id__]
                  matcher.pair(o, n)
                  matcher.synths << [o, n] if o.is_a?(Synth)
                }
                m
              }
            }
            @matches = froms.each_with_index.map { |i, x| tos.each_with_index.map { |j, y| match(found[x][y], @from[i], @to[j], from_own, to_own) } }
            # (found here, as Carry.plan does: a sampler's compares its regions)
            @fits = @from_shapes.each_with_index.map { |x, i|
              @to_shapes.each_with_index.map { |y, j| @matches[x][y].adopts.map { |p, q| Carry.fits_voice?(@from[i][p], @to[j][q]) } }
            }
            [from_own, to_own].each { |ids| matcher.own.update(ids) }
          end

          # The new lanes' own nodes that may take a snapshot.
          def copied = @to.each_with_index.flat_map { |l, j| @matches.flat_map { |m| m[@to_shapes[j]].pairs.map(&:last) }.uniq.map { |k| l[k] } }

          # True if every lane can go on whole in some new one.
          def full? = @matches.all? { |l| l.any?(&:whole?) }

          # On the swap frame: the pairs of the lanes that go on, added to
          # the Arrays and counts of +out+ (a Hash of Plan's fields).
          def land(out)
            map = lanes
            hands = false
            out[:lanes][@new] = map
            a = @old.allocator
            # (what the voices hold goes with them: the sources of `wire` lines)
            held = Matcher.new(nested: true)
            held.places(Container::Voice.held_pairs(@old, @new, map))
            held.pairs.each { |o, n| out[Carry.adopt?(n) ? (Carry.fits?(o, n) ? :adopts : :unfit) : :pairs] << [o, n] }
            map.each { |i, j|
              m = @matches[@from_shapes[i]][@to_shapes[j]]
              from = @from[i]
              to = @to[j]
              m.synths.each { |x, y| out[:synths] << [from[x], to[y]] }
              m.pairs.each { |x, y| out[:pairs] << [from[x], to[y]] }
              unfit = 0
              m.adopts.each_with_index { |(x, y), k|
                fits = @fits[i][j][k]
                unfit += 1 unless fits
                out[fits ? :adopts : :unfit] << [from[x], to[y]]
              }
              next if a.lane_state(i).state == :free # (silent: nothing of it to fade)

              out[:stateful] += m.stateful
              out[:uncarried] += m.uncarried + unfit
              out[:left] += m.left
              found = m.pairs.length + m.adopts.length - m.moved
              if m.crosses && !@inside
                out[:matched] += found
                out[:changed] += m.changed
                hands ||= !m.whole?
              else
                out[:matched] += m.stateful # (cut: see VoiceChanges)
              end
            }
            # (voices there is no room for: spilled, as stolen ones are, unless
            # all the old ones fade)
            return out[:handing] << [@old, @new] if hands
            out[:left] += a.lanes.length.times.count { |i| !map.key?(i) && sounds?(a, i) }
          end

          # { old lane => new lane } for the lanes that go on.  Fewer voices
          # keep the held notes before the released ones, the newest first; a
          # mono synth keeps the note its priority picks.  A lane keeps its
          # number where it can, else it goes on in one like it.
          def lanes
            a = @old.allocator
            b = @new.allocator
            states = Array.new(a.lanes.length) { |i| a.lane_state(i) }
            return { mono_pick(states, b.priority).index => 0 } if b.mono?

            held, rest = states.partition { |s| s.state == :sounding }
            released, rest = rest.partition { |s| s.state == :released }
            # (+reserve+: they are there for the keys that may be held)
            keep = (held.sort_by { |s| -s.on_seq } + released.sort_by { |s| -s.on_seq }).first(b.voices + b.reserve)
            choking, free = rest.partition { |s| s.state == :choking }

            map = {}
            left = Array.new(b.lanes.length) { |j| j }
            [keep, choking].each { |list|
              list.each { |s| map[s.index] = s.index if left.delete(s.index) }
              list.each { |s|
                next if map.key?(s.index) || left.empty?
                map[s.index] = left.delete(left.find { |j| whole?(s.index, j) } || left[0])
              }
            }
            free.each { |s| map[s.index] = s.index if left.delete(s.index) }
            map
          end

          private

          def whole?(i, j) = @matches[@from_shapes[i]][@to_shapes[j]].whole?

          # The old lane a mono synth goes on from.
          def mono_pick(states, priority)
            list = states.select { |s| s.state == :sounding }
            return states.max_by { |s| [s.active? ? 1 : 0, s.on_seq || -1, -s.index] } if list.empty?

            pitch = ->(s) { MIDI::Allocator.pitch_value(s.note) }
            case priority
            when :low then list.min_by { |s| [pitch.(s), -s.on_seq] }
            when :high then list.max_by { |s| [pitch.(s), s.on_seq] }
            else list.max_by(&:on_seq)
            end
          end

          def sounds?(a, i)
            s = a.lane_state(i)
            s.state == :sounding || (s.state != :free && !a.lane_idle?(i))
          end

          def lane_nodes(synth) = synth.lane_output_nodes.map { |outs| Carry.graph_nodes(outs) }

          # Ids of the nodes that one lane alone holds, and nothing outside
          # (+paired+ already).
          def own(lanes, paired)
            count = Hash.new(0)
            lanes.each { |l| l.each { |n| count[n.__id__] += 1 } }
            count.select { |id, c| c == 1 && !paired[id] }
          end

          # [each lane's shape as a number, a lane of each shape]
          def shapes(lanes)
            ids = {}
            first = []
            list = lanes.each_with_index.map { |l, i|
              ids[l.map { |n| [n.class, n.respond_to?(:sources) ? n.sources.keys : nil, form(n)] }] ||= (first << i).length - 1
            }
            [list, first]
          end

          # What else tells a lane's node from the same one of a lane built with
          # other settings (`|v, i|`), where what goes over depends on it.
          def form(n)
            case n
            when Tone then n.free_start? ? n.phase : nil
            when Filter::SampleWrapper then Filter::SampleWrapper.state_kind(n.base_filter)
            end
          end

          def match(found, from, to, from_own, to_own)
            x = from.each_with_index.to_h { |n, k| [n.__id__, k] }
            y = to.each_with_index.to_h { |n, k| [n.__id__, k] }
            mine = found.pairs.select { |o, n| from_own[o.__id__] && to_own[n.__id__] }
            mine, apart = mine.partition { |o, n| Carry.goes_over?(o, n) }
            apart.each { |o, _| found.taken.delete(o.__id__) if Carry.rings_on?(o) }
            at = ->(list) { list.map { |o, n| [x[o.__id__], y[n.__id__]].freeze }.freeze }
            adopts, pairs = mine.partition { |_, n| Carry.adopt?(n) }
            own = to.select { |n| to_own[n.__id__] }
            left, changed = from.select { |o| from_own[o.__id__] && !found.taken[o.__id__] && Carry.leaves?(o) }.partition { |o| Carry.rings_on?(o) }
            Match.new(
              pairs: at.(pairs), adopts: at.(adopts), synths: at.(found.synths.select { |o, n| from_own[o.__id__] && to_own[n.__id__] }),
              stateful: own.count { |n| Carry.stateful?(n) }, uncarried: own.count { |n| Carry.uncarried?(n) },
              left: left.length, changed: changed.length, moved: mine.count { |o, n| Carry.shift(o, n) },
              crosses: adopts.all? { |_, n| n.is_a?(MIDI::ClipSource) } && own.none? { |n| Carry.uncarried?(n) }
            )
          end
        end
      end
    end
  end
end

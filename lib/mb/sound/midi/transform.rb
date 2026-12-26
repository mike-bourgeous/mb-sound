module MB
  module Sound
    module MIDI
      # Base class for stream transforms: the Source of a Stream returned by
      # Stream#channel, #transpose, #sustain, #velocity_curve, or
      # #bend_range.  A transform reads its parent stream through its own
      # Reader and processes each event once, in order, for every reader of
      # the stream it feeds, so transforms may keep state (like held
      # sustain notes) without being run twice.
      #
      # Seeking or restarting a transformed stream seeks or restarts the
      # root source.  When the parent's content jumps (its #generation
      # changes), #jump is called so stateful transforms can let go of
      # notes.
      #
      # Subclasses implement #process(events, from, to), returning the
      # output events for one read.
      class Transform
        include Source

        # The Stream this transform reads.
        attr_reader :parent

        def initialize(parent)
          @parent = parent
          @input = parent.reader
          @position = @input.cursor
          @seen_generation = parent.generation
          # Set when asked for (here so every transform has one instance variable
          # layout; see GraphNode::IvarPreset)
          @chased = @mapped_chase = @feedback_sources = @graph_node_name = @past = @late = nil
          @read_step = @presents = @behind = nil
        end

        # The parent's generation (content jumps happen at the root source).
        def generation
          @parent.generation
        end

        def seek(time)
          @parent.seek(time)
          self
        end

        def restart
          @parent.restart
          self
        end

        # True once the parent has ended and this transform has nothing
        # left to send.
        def ended?
          @input.ended?
        end

        def music_end
          @parent.music_end
        end

        # The parent's Source#chase, with its note passed through this
        # transform (nil if the transform drops it).
        def chase
          c = @parent.chase
          return nil unless c
          return @mapped_chase[1] if @mapped_chase&.first.equal?(c)

          prev = c.previous && map_note(c.previous)
          note = map_note(c.event)
          @mapped_chase = [c, note && c.with(event: note, previous: prev)]
          @mapped_chase[1]
        end

        # The parent's Source#first_note, passed through this transform.
        def first_note
          note = @parent.first_note
          note && map_note(note)
        end

        def sources
          nodes = param_nodes
          return { input: @parent } if nodes.empty?
          { input: @parent, **nodes.each_with_index.to_h { |n, i| [:"param_#{i + 1}", n] } }
        end

        # The graph nodes read by this transform's moving parameters (see
        # MIDI::Param::Base#nodes).
        def param_nodes
          list = nil
          instance_variables.each { |iv|
            v = instance_variable_get(iv)
            if v.is_a?(Param::Base) then (list ||= []).concat(v.nodes)
            elsif v.is_a?(Lock::Style) || v.is_a?(Lock::Map) then (list ||= []).concat(Lock.param_nodes(v))
            end
          }
          list ? list.uniq : []
        end

        # True if the parent stream is fed from a real-time input.
        def realtime_input?
          @parent.realtime_input?
        end

        # MIDI controllers this transform's own moving parameters read (see
        # MIDI::Param and Stream#param_control_specs).  A parameter reading
        # one controller given no name is named after where it is used, the
        # transform and the parameter ("Swing amount", "Humanize velocity";
        # control-names-1, the maintainer: "If a name can be derived from
        # context, use the derived name.  Otherwise use the shared name");
        # one reading several unnamed controllers leaves them their shared
        # names (one context can't tell them apart).
        def param_control_specs
          instance_variables.flat_map { |iv|
            v = instance_variable_get(iv)
            next [] unless v.is_a?(Param::Base)
            specs = v.control_specs
            ccs = v.cc_params
            if ccs.length == 1 && !ccs[0].named?
              own = ccs[0].spec
              named = own.named(Transform.context_name(self.class, iv))
              specs = specs.map { |s| s.equal?(own) ? named : s }
            end
            specs
          }
        end

        # "Swing amount" for transform class +klass+'s parameter in
        # instance variable +iv+ (:@amount).
        def self.context_name(klass, iv)
          words = iv.to_s.delete_prefix('@').tr('_', ' ')
          "#{klass.name.split('::').last.gsub(/(?<=[a-z])(?=[A-Z])/, ' ')} #{words}"
        end

        def to_s
          node_type_name
        end

        # What this transform counts from note to note over a whole run
        # that a bake cut into cycles carries from one cycle to the next
        # (Sequence::Clip#bake_cycles and #bake_varying; clip-baked-2), as
        # a frozen Array, or nil when it counts nothing that matters (the
        # default): an :alternate strum's strokes, a seeded transform's
        # seed and draws.
        def counters
          nil
        end

        # Continues from +counters+ (an Array from #counters of the same
        # transform at the end of the cycle before).
        def counters=(counters)
        end

        # The count-only pass of a bake cut into cycles
        # (Sequence::Clip::CycleCounters, cycle-counters-1): the counters
        # (#counters) at the end of a cycle whose note edges are +edges+,
        # starting from +counters+, worked out without playing the cycle,
        # or nil (the default) when this transform can't count without
        # playing (the cycle is then baked).  See Arp#count_cycle for the
        # arguments.  Transforms that count implement it with the same
        # decisions their playing makes; `CycleCounters.mode = :check`
        # compares the two.
        def count_cycle(counters, edges, ends:, read:, start:, wnps:)
          nil
        end

        # What #count_cycle's result depends on besides the notes and the
        # counters, without the seed (a frozen Array that compares with
        # ==), so clips playing the same notes through transforms with
        # the same key share their counts whatever their seeds; nil (the
        # default) shares nothing.  A transform giving a key promises its
        # counts don't depend on what its draws drew, and keeps its seed
        # first in #counters.
        def count_key
          nil
        end

        # Plays this transform, silently, through what its input sent before
        # stream time +time+ (Source#past: +seconds+ of it), for a graph that
        # goes on for one whose notes this transform never saw
        # (Stream#take_over): it knows the notes in progress then, and has what
        # comes of them still to send.  Returns what it sent, to be heard by
        # none.  Once: later calls give the same.
        def past(time, seconds)
          @past ||= begin
            seen = past_input(time, seconds)
            out = seen.empty? ? [] : past_output(seen, time)
            @seen_generation = generation
            out
          end
        end

        # (transforms keep their parent's times, less what they were late: a
        # graph's own transform stands still while the graph rests, and its
        # present is that of the stream others read, further up)
        def midi_roots = @parent.source.midi_roots
        def present(session, frame, rate) = @parent.source.present(session, frame, rate) - input_late
        def time_at(session, frame, rate) = (t = @parent.source.time_at(session, frame, rate)) && t - input_late

        # Says that the next read is of what a graph missed as it rested, which
        # nobody hears: a transform that makes notes by itself needn't make all
        # of them (Arp: minutes of steps took a dropout).
        def catch_up
          @parent.source.catch_up if @parent.source.is_a?(Transform)
        end

        # How much later (seconds) this reads its input than its own time.
        def input_late = @late || 0

        def standing_epoch = @parent.standing_epoch

        # The parent's, as this transform sends them.  Asked once, before the
        # first read (Stream#standing_controls): a pedal that is down holds.
        def standing_controls
          events = @parent.standing_controls
          events.empty? ? events : process(events, @position, @position)
        end

        # Reads on where +old+, which read the same stream, has got to: a graph
        # built while live keys play starts where the stream's slowest reader is,
        # and heard them that much late.
        def read_with(old)
          late = old.input_cursor - input_cursor
          @late = late if late > 0
        end

        # The stream time of the input this has read up to.
        def input_cursor = @input.cursor + (@late && @input.cursor == @position ? @late : 0)

        # How long after a note this transform may still send something of it
        # (seconds).
        def past_seconds
          0
        end

        private

        # What the input sent before +time+ (see #past).
        def past_input(time, seconds)
          return @parent.past(time, seconds) unless @late
          @parent.past(time + @late, seconds).map { |e| e.at(e.time - @late) }
        end

        def past_output(events, time)
          process(events, events.first.time, time).select { |e| e.time < time }
        end

        # The input's events in [from, to), but for those that take over notes
        # for others who read it (#past had them).
        def input_events(from, to)
          events = @late ? late_events(from, to) : @input.events(from, to)
          handed = @parent.handed or return events
          events.reject { |e| handed.any? { |h| h.equal?(e) } }
        end

        # The input's events in [from, to), #input_late.
        def late_events(from, to)
          # (a read as long as the last one makes no numbers where another
          # reader of the input is at the same place: Stream.shared_advance)
          step = @read_step
          step = @read_step = to - from unless step && Stream.shared_advance(from, step) == to
          start = @input.cursor
          start = from + @late if start == @position # (the first since it was set)
          events = @input.events(start, Stream.shared_advance(start, step))
          events.empty? ? events : events.map { |e| e.at(e.time - @late) }
        end

        def balance_notes?
          false
        end

        def read_events(from, to)
          events = input_events(from, to)

          # Nothing to transform (every #process is a function of its
          # events): a shared frozen empty Array instead of new ones
          return Stream::NO_EVENTS if events.empty? && @parent.generation == @seen_generation

          out = []

          if @parent.generation != @seen_generation
            @seen_generation = @parent.generation
            out.concat(jump(from))
          end

          out.concat(process(events, from, to))
        end

        # Called when the parent's content jumped, before the events of the
        # read at +from+ seconds; returns events to send at +from+ (e.g.
        # note-offs for held notes).
        def jump(from)
          []
        end

        # Returns the transformed events for a read of [from, to).
        def process(events, from, to)
          raise NotImplementedError, "#{self.class} must implement #process"
        end

        # Returns a chased or first note (see #chase and #first_note) as this
        # transform would send it, or nil to drop it.  Unchanged by default
        # (e.g. for stateful transforms like Sustain); stateless transforms
        # run it through #process.
        def map_note(event)
          event
        end

        # A #map_note for stateless transforms.
        def process_note(event)
          process([event], event.time, event.time).first
        end

        # Keeps events on some channels (see Stream#channel): +channels+
        # count from 1 (MIDI::Channel.set_of).
        class Channel < Transform
          def initialize(parent, channels)
            super(parent)
            list = Array(MIDI::Channel.set_of(channels)).to_a
            raise ArgumentError, "MIDI channel filters need at least one channel (got #{channels.inspect})" if list.empty?

            @channels = list.uniq.sort.freeze
            @node_type_name = "channel(#{channels.inspect})"
          end

          private

          def process(events, _from, _to)
            events.select { |e| e.channel.nil? || @channels.include?(e.channel) }
          end

          alias map_note process_note
        end

        # Shifts note numbers (see Stream#transpose).
        class Transpose < Transform
          def initialize(parent, step, scale: nil, root: nil)
            super(parent)
            @steps = Steps.new(step, scale: scale, root: root)
            @semitones = @steps.scale.chromatic? ? @steps.degrees + @steps.semitones : nil
            @node_type_name = @steps.scale.chromatic? ? "transpose(#{step})" : "transpose(#{step}, scale: #{@steps.scale})"
          end

          private

          # Glide events name a note too (see Event.glide).
          def process(events, _from, _to)
            events.map { |e|
              next e unless e.note? || e.type == :poly_pressure || (e.type == :glide && e.note)
              note = @semitones ? Sequence.transpose_value(e.note, @semitones) : @steps.apply(e.note)
              e.with_note(Transpose.whole(note))
            }
          end

          alias map_note process_note

          # Returns +value+ as an Integer if it's a whole Rational or Float,
          # so transposed notes keep their MIDI bytes.
          def self.whole(value)
            (value.is_a?(Rational) || value.is_a?(Float)) && value.finite? && value == value.round ? value.round : value
          end
        end

        # Applies sustain, sostenuto, and soft pedals (see Stream#sustain).
        class Sustain < Transform
          # The note-on velocity multiplier while the soft pedal is down.
          SOFT_VELOCITY = 0.7

          # The pedals this transform responds to (switches at 64 and up),
          # for MIDI::ControlMap (see Synth#control_specs).
          CONTROL_SPECS = [
            # (names from the shared table: MIDI::ControlNames)
            ControlSpec.new(number: 64, curve: :switch, description: 'Sustain pedal'),
            ControlSpec.new(number: 66, curve: :switch, description: 'Holds the notes down when pressed'),
            ControlSpec.new(number: 67, curve: :switch, description: 'Softer note-on velocities'),
          ].each(&:freeze).freeze

          def initialize(parent, soft: SOFT_VELOCITY)
            super(parent)
            @soft = soft.to_f
            @channels = Array.new(16) { new_channel }
            @node_type_name = 'sustain'
          end

          # True if any note-offs are held by a pedal.
          def holding?
            @channels.any? { |c| !c[:held].empty? }
          end

          # Once the input has ended, held notes are let go (see #process),
          # so this ends with it.
          def ended?
            super && !holding?
          end

          private

          def new_channel
            {
              sustain: false,
              sostenuto: false,
              soft: false,
              keys: {},        # note => true for keys that are down
              held: {},        # note => held note-off Event
              sostenuto_notes: {}, # note => true for notes caught by sostenuto
            }
          end

          def process(events, from, to)
            out = []

            events.each do |e|
              ch = e.channel
              state = ch && ch < 16 ? @channels[ch] : nil

              unless state
                out << e
                next
              end

              case e.type
              when :note_on
                if (held = state[:held].delete(e.note))
                  out << held.at(e.time)
                end
                state[:keys][e.note] = true
                e = e.with_velocity(e.velocity * @soft) if state[:soft]
                out << e

              when :note_off
                state[:keys].delete(e.note)
                if state[:sustain] || (state[:sostenuto] && state[:sostenuto_notes][e.note])
                  state[:held][e.note] = e
                else
                  out << e
                end

              when :cc
                out << e
                case e.note
                when 64
                  down = e.raw >= 64
                  if state[:sustain] && !down
                    state[:sustain] = false
                    release(state, e.time, out) { |note| !state[:sostenuto_notes][note] }
                  end
                  state[:sustain] = down

                when 66
                  down = e.raw >= 64
                  if down && !state[:sostenuto]
                    state[:sostenuto_notes] = (state[:keys].keys | state[:held].keys).to_h { |n| [n, true] }
                  elsif !down && state[:sostenuto]
                    state[:sostenuto] = false
                    notes = state[:sostenuto_notes]
                    state[:sostenuto_notes] = {}
                    release(state, e.time, out) { |note| notes[note] } unless state[:sustain]
                  end
                  state[:sostenuto] = down

                when 67
                  state[:soft] = e.raw >= 64

                when 120
                  release(state, e.time, out)

                when 121
                  state[:sustain] = state[:sostenuto] = state[:soft] = false
                  state[:sostenuto_notes] = {}
                  release(state, e.time, out)
                end

              else
                out << e
              end
            end

            # Let go of held notes when the music is over, so they don't hang
            release_all(MB::M.max(from, events.last&.time || from), out) if @input.ended?

            out
          end

          # Lets go of held notes at a jump (seek, restart, or clip swap).
          def jump(from)
            out = []
            release_all(from, out)
            @channels.each do |c|
              c[:keys].clear
              c[:sostenuto_notes] = {}
              c[:sustain] = c[:sostenuto] = c[:soft] = false
            end
            out
          end

          def release_all(time, out)
            @channels.each do |c| release(c, time, out) end
          end

          # Sends the held note-offs (those for which the block returns true,
          # or all of them) at +time+.
          def release(state, time, out)
            state[:held].delete_if do |note, off|
              next false if block_given? && !yield(note)
              out << off.at(time)
              true
            end
          end
        end

        # Ends a held note before a note-on for the same key (see
        # Stream#restrike): at most one note per (channel, key) is held in
        # the output, and the note-off that would have ended an older
        # duplicate is dropped.
        class Restrike < Transform
          def initialize(parent)
            super(parent)
            @held = {}
            @node_type_name = 'restrike'
          end

          private

          def process(events, from, to)
            return events if events.none? { |e| e.type == :note_on || e.type == :note_off }

            out = []
            events.each do |e|
              case e.type
              when :note_on
                key = [e.channel, e.note]
                out << Event.note_off(e.note, channel: e.channel, time: e.time) if @held[key]
                @held[key] = true
                out << e

              when :note_off
                out << e if @held.delete([e.channel, e.note])

              when :cc
                @held.delete_if { |(ch, _), _| ch == e.channel } if e.all_notes_off?
                out << e

              else
                out << e
              end
            end
            out
          end
        end

        # Keeps the note events of some note numbers (see Stream#keys).
        class Keys < Transform
          def initialize(parent, notes)
            super(parent)
            number = ->(n) {
              n = n.number if n.respond_to?(:number) && !n.is_a?(Numeric)
              raise ArgumentError, "Keys are note numbers, Ranges, or Notes (got #{n.inspect})" unless n.is_a?(Numeric)
              n
            }
            list = Array(notes).flatten.flat_map { |n|
              n.is_a?(Range) ? (number.(n.begin).to_i..number.(n.end).to_i).to_a : [number.(n)]
            }
            raise ArgumentError, 'Give at least one key' if list.empty?

            @keys = list.uniq.sort.freeze
            @key_set = @keys.to_h { |k| [k, true] }.freeze
            @node_type_name = "keys(#{@keys.join(', ')})"
          end

          # The note numbers kept.
          attr_reader :keys

          private

          # Note-ons, note-offs, poly pressure, and glides naming a note keep
          # only the listed notes; channel-wide events pass through.
          def process(events, _from, _to)
            events.select { |e|
              note_specific = e.note? || e.type == :poly_pressure || (e.type == :glide && e.note)
              !note_specific || @key_set.key?(e.note)
            }
          end

          alias map_note process_note
        end

        # Shapes note-on velocities (see Stream#velocity_curve).
        class VelocityCurve < Transform
          def initialize(parent, curve, name: nil)
            super(parent)
            if name && curve.respond_to?(:call)
              @curve = curve
              @node_type_name = name
            elsif curve.is_a?(Range)
              lo = curve.begin.to_f
              hi = curve.end.to_f
              @curve = ->(v) { lo + (hi - lo) * v }
              @node_type_name = "velocity_curve(#{curve})"
            elsif curve.is_a?(Numeric)
              raise ArgumentError, "A velocity curve exponent must be positive (got #{curve})" unless curve > 0
              exponent = curve
              @curve = ->(v) { v ** exponent }
              @node_type_name = "velocity_curve(#{curve})"
            elsif curve.respond_to?(:call)
              @curve = curve
              @node_type_name = 'velocity_curve(proc)'
            else
              raise ArgumentError, "Expected an exponent or a block for the velocity curve (got #{curve.inspect})"
            end
          end

          private

          def process(events, _from, _to)
            events.map { |e|
              next e unless e.note_on?
              e.with_velocity(MB::M.clamp(@curve.call(e.velocity).to_f, 0.0, 1.0))
            }
          end

          alias map_note process_note
        end

        # Sets the default bend range (see Stream#bend_range).
        class BendRange < Transform
          def initialize(parent, interval)
            super(parent)
            @tracker = Stream::BendTracker.new(Interval.semitones(interval))
            @node_type_name = "bend_range(#{interval})"
          end

          private

          def process(events, _from, _to)
            events.map { |e| @tracker.process(e) }
          end
        end
      end
    end
  end
end

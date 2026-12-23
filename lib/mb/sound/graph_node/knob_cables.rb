module MB
  module Sound
    module GraphNode
      class Knob
        # A live cable on a knob (live knobs M1a; plan.md §1, the second
        # kind of connection): a source moves the knob's value around its
        # position by an amount along a curve (GraphNode::MapNode's, the
        # units picking it), so turning the knob moves the center and the
        # cable rides on it.  `wire :"lead/cutoff", 0.3.hz.lfo, 1.oct` makes
        # one; it lives on the knob, not in the graph, so patching never
        # re-plans: the knob computes its span's values with its cables
        # (once per span, every lane reading them), and plans read that
        # buffer as they read a moving knob.
        #
        # +name+ is the cable's word under the knob (:lfo, its path
        # :"lead/cutoff/lfo"), +source+ the node read (a sampler branch),
        # +amount+ a Knob (:"lead/cutoff/lfo.amount", so an amount turns,
        # takes its own cables later, and compares) or a number, +curve+
        # :linear, :pitch, or :db.  +on+ is false while it is switched off
        # (COMPARE, or `mute` on its path): it fades to the knob's value
        # over one span and keeps its amount.  +muted+ is true while `mute`
        # holds it off (live knobs M4): COMPARE leaves a muted cable off
        # and doesn't count it, and `ruby :x` prints its `mute` line.
        # +defined+ is true once it is part of the sound's definition
        # (`update!`; a cable written in code is a map node instead).
        class Cable
          attr_reader :name, :source, :amount, :curve
          attr_accessor :defined

          def initialize(name:, source:, amount:, curve:, defined: false, origin: source)
            @name = name.to_sym
            @origin = origin
            @source = source.get_sampler
            @amount = amount
            @curve = curve
            @defined = defined
            @muted = false
            @on = true
            @level = 1.0 # (the fade: 1 on, 0 off)
            @target = 1.0
            @buf = nil
          end

          # The node it was wired from, as the `wire` line gave it (+source+
          # may be resampled): another cable from it reads a branch of its own, in step with this one's (@source; a sampler of that would
          # take this one's samples).
          attr_reader :origin

          # True while it moves the knob (or fades out).
          def on? = @on

          # Switches it on or off, fading over the next span.
          def on=(v)
            catch_up if v && !active?
            @on = !!v
            @target = @on ? 1.0 : 0.0
            @level = 0.0 if !@on && @buf.nil? # (not heard yet, as a set's muted cable: nothing to fade out)
          end

          # True while `mute` holds it off (see Session#cable_on).
          def muted? = @muted

          # Mutes it (true: off, fading over the next span) or unmutes it
          # (on again), its amount kept either way.
          def muted=(v)
            @muted = !!v
            self.on = !@muted
          end

          # True while it has anything to add (on, or fading out).
          def active? = @on || @level > 0

          # The amount's value now (a number).
          def amount_value
            @amount.is_a?(Knob) ? @amount.latest_value : @amount
          end

          # Moves +base+ (a Float or an SFloat of +count+ samples, the
          # knob's span) by this cable over +count+ samples starting at
          # +frame+, returning an SFloat (written into +out+).
          def apply(out, base, frame, count)
            s = source_values(frame, count)
            n = count
            s = s.real if s.is_a?(Numo::SComplex) || s.is_a?(Numo::DComplex)
            amt = @amount.is_a?(Numeric) ? @amount : @amount.read(frame, count)
            t = (@buf = (@buf&.length == n ? @buf : Numo::SFloat.zeros(n)))
            # (a source that ended moves the knob no further: its part is 0)
            t.fill(0)
            t[0...[s.length, n].min] = s[0...[s.length, n].min] unless s.nil? || s.empty?
            t.inplace!
            t = (t * amt).not_inplace!
            # (the fade on and off: a linear ramp over the span)
            if @level != @target || @level != 1.0
              ramp = Numo::SFloat.linspace(@level, @target, n)
              t.inplace!
              t = (t * ramp).not_inplace!
              @level = @target
            end
            out[true] = base
            case @curve
            when :linear
              out.inplace!
              (out + t).not_inplace!
            else
              t.inplace!
              t = (t * MapNode::DB_OCTAVES).not_inplace! if @curve == :db
              e = Numo::SFloat.new(n).fill(2.0)
              MB::Sound::Kernels.power_fast(e, t) || (e[true] = Plan::VecExp2.pow(e, t))
              out.inplace!
              (out * e).not_inplace!
            end
          end

          # Reads its source from where that is now, after spans in which it moved
          # nothing: it waited for its bar, was muted, or was out with an unwire
          # or its sound.  Where another cable or a track reads the same LFO
          # (`$l`, or a `$l * 0.5` made earlier), it would play it late, and
          # after a second stop the player (Tee::BranchBufferOverflow).  Called
          # between spans.  Only what this cable alone reads moves on: a graph
          # that plays has branches that wait for others on purpose (beside
          # `.oversample`, `.with_buffer`).
          def catch_up
            catch_up_from(@source, {}.compare_by_identity)
          end

          # #catch_up for +node+ and what it is made from.
          def catch_up_from(node, seen)
            return if seen[node] || !node.respond_to?(:sources)
            seen[node] = true
            if node.is_a?(Tee::Branch)
              tee = node.owner_tee
              skipped = node.catch_up
              if tee.branches.length > 1
                # (another one reads it, so what it is made from is up to date;
                # or none has, and only what would stop the player moves)
                node.graph.each { |n| n.catch_up if n.is_a?(Tee::Branch) && n.reader.overflowed? } if skipped == 0
                return
              end
              node = tee
            end
            node.sources.each_value { |s| catch_up_from(s, seen) }
          end
          private :catch_up_from

          # (Session::Container::Placed reads what its container kept)
          private def source_values(_frame, count) = @source.sample(count)

          # False: a broadcast cable moves the knob's own value, every
          # reader the same (Knob::MemberCable moves each member's).
          def member? = false

          # (its `wire` line was canceled, as MemberCable#cancel!: nothing of it
          # is anywhere yet)
          def cancel! = self

          # What the text of it says (Session::WireText::Row).
          def source_ruby = @origin

          # The amount in its units ("1.0 oct", "3.0 dB", "800.0").
          def amount_text
            n = Knob.number(amount_value)
            case @curve
            when :pitch then "#{n} oct"
            when :db then "#{n} dB"
            else n.to_s
            end
          end

          def to_s
            "#{@name} #{amount_text}#{@muted ? ' (muted)' : (@on ? '' : ' (off)')}"
          end
        end

        # What a cable of either kind says of itself as text.
        module Printed
          # The cable on +knob+ as a row of the patch (Session::WireText),
          # +muted+ or not; +number+ counts it among those of its word, for
          # another name than it has, and +amount+ is its amount if not the
          # one now.
          def row(knob, muted: muted?, number: name_parts[1], amount: nil)
            path = ->(i) { Session::Name.join(knob.name, i == 0 ? name_parts[0] : "#{name_parts[0]}[#{i}]") }
            Session::WireText::Row.new(to: knob.name, path: path.(number), source: source_ruby, amount: amount_ruby(amount), muted: muted, after: (0...number).map(&path))
          end

          # The word of its name and its number among the knob's cables of
          # that word: ["key", 1] for key[1].
          def name_parts
            word, n = @name.to_s.match(/\A(.*?)(?:\[(\d+)\])?\z/).captures
            [word, n.to_i]
          end

          # The amount as Ruby in its units ("1.0.oct", "-6.0.db", "800.0").
          # One that follows a node is its knob's default, as a set's `knob`
          # line has it: the follow is a `turn` line of its own.
          def amount_ruby(v = nil)
            v ||= @amount.is_a?(Knob) && @amount.follow_source ? Param.magnitude(@amount.spec.default) : amount_value
            n = RubyValue.number(v)
            case @curve
            when :pitch then "#{n}.oct"
            when :db then "#{n}.db"
            else n
            end
          end
        end
        Cable.include(Printed)

        # The knob's live cables (see Cable), in the order they were wired.
        def cables
          @cables || []
        end

        # Member cables built for this knob that wait to land (for a later
        # bar): a voice built meanwhile gets their lanes too
        # (Session::Container#wire_member_cables), and their amounts' knobs
        # are kept.
        def waiting_cables
          @lock.synchronize { @waiting_cables.dup } || []
        end

        # Notes that +cable+ waits to land, until #cable_done.
        def cable_waiting(cable)
          @lock.synchronize { @waiting_cables = [*@waiting_cables, cable].uniq(&:__id__) }
        end

        # +cable+ landed, or was canceled (MemberCable#cancel!).
        def cable_done(cable)
          @lock.synchronize {
            @waiting_cables = @waiting_cables&.reject { |c| c.equal?(cable) }
            @waiting_cables = nil if @waiting_cables&.empty?
          }
        end

        # Adds +cable+ (a Cable) from the knob's next span on.  Returns it.
        def add_cable(cable)
          unless cable.member? || cable.is_a?(Session::Container::Wire)
            # (also a knob of this very sound: the same source moves the cable of
            # the sound after it, Session::Container#copy_cable)
            @session&.read_by_name([cable.source, *cable.source.graph].uniq(&:__id__))
            cable.catch_up
          end
          # (listed before it goes into the voices: two wires of one source
          # for the same bar leave nothing of the second there, and a voice
          # being built on another thread finds it waiting or listed)
          @lock.synchronize {
            raise ArgumentError, "#{name.inspect} has a cable named #{cable.name.inspect} already" if (@cables || []).any? { |c| c.name == cable.name }
            @cables = (@cables || []) + [cable]
            cables_changed
          }
          begin
            cable.attach! if cable.member? # (its lanes: Knob::MemberCable)
          rescue StandardError
            # (refused by a voice, inside `.oversample`: left listed, it
            # went into the voices as the track's code was run again)
            @lock.synchronize {
              @cables = (@cables || []).reject { |c| c.equal?(cable) }
              @cables = nil if @cables.empty?
              cables_changed
            }
            raise
          end
          cable
        rescue StandardError
          cable.cancel! if cable.member? # (it waits no longer)
          raise
        end

        # Removes the cable named +cname+, returning it (nil if none).
        def remove_cable(cname)
          c = @lock.synchronize {
            c = (@cables || []).find { |x| x.name == cname.to_sym } or return nil
            @cables = @cables - [c]
            @cables = nil if @cables.empty?
            cables_changed
            c
          }
          c.detach! if c.member?
          c
        end

        # The cable named +cname+, or nil.
        def cable(cname)
          (@cables || []).find { |x| x.name == cname.to_sym }
        end

        # The cables as they are now ([[cable, on?, defined, muted?],
        # ...]), for undo.
        def cables_state
          (@cables || []).map { |c| [c, c.on?, c.defined, c.muted?] }
        end

        # Puts back cables_state +state+.
        def restore_cables(state)
          # (member cables wire their lanes in and out: Knob::MemberCable)
          (@cables || []).each { |c| c.detach! if c.member? && c.attached? && state.none? { |x, _, _| x.equal?(c) } }
          state.each { |c, _, _| c.catch_up unless c.member? || @cables&.any? { |x| x.equal?(c) } }
          @lock.synchronize {
            @cables = state.map { |c, on, defined, muted| c.muted = !!muted; c.on = on; c.defined = defined; c }
            @cables = nil if @cables.empty?
            cables_changed
          }
          # (listed first: each finds the lanes the ones before it took, and
          # goes in its place among the others, the ones after it inside)
          state.each_with_index { |(c, _, _), i| c.attach!(inside: state.drop(i + 1).map(&:first)) if c.member? && !c.attached? }
        end

        # Undo of a command that wired or unwired (Session#note_undo_extra
        # with the knob): its cables as they were.
        def restore_undo_state(state)
          restore_cables(state)
        end

        # The wires on this knob whose sources +holder+ holds: the Session
        # (those that move every reader), or a voice (Session::Container::Run).
        def wires_in(holder)
          @cables&.select { |c| c.is_a?(Session::Container::Wire) && c.member? == !holder.equal?(@session) } || []
        end

        # The Sources the Session holds for the voices' wires on this knob
        # (`$l` in `track.velocity * $l`).
        def wires_through_voices
          @in_voices ? @cables.select { |c| c.is_a?(Session::Container::Wire) && c.member? }.flat_map { |w| w.outside.map { |n| @session.held_source(n) } } : []
        end

        # True with a wire whose source the Session holds.
        def wired? = !@broadcast.nil? && !wires_in(@session).empty?

        # True while voices see a knob of their own in this one's place
        # (Session::Container::VoiceKnob).
        def in_voices? = @in_voices

        private

        # (the broadcast cables apart, and the next read renders the span
        # with them; called with the lock held)
        def cables_changed
          b = @cables&.reject(&:member?)
          if Session::Container::Run.enabled
            b = b&.map { |c| c.is_a?(Session::Container::Wire) ? @session.placed(c) : c }
            was = @in_voices
            @in_voices = !!@cables&.any? { |c| c.is_a?(Session::Container::Wire) && c.member? }
            Plan.settings_changed! if was != @in_voices # (plans ask its readers in Ruby: Reader#plan_param_state)
            Session::Container::Run.wires_changed!
          end
          @broadcast = b.nil? || b.empty? ? nil : b
          @span_frame = nil
          wake
        end
      end
    end
  end
end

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
        # over 5 ms and keeps its amount.  +muted+ is true while `mute`
        # holds it off (live knobs M4): COMPARE leaves a muted cable off
        # and doesn't count it, and `ruby :x` prints its `mute` line.
        # +defined+ is true once it is part of the sound's definition
        # (`update!`; a cable written in code is a map node instead).
        class Cable
          # A place where a cable of any kind moves its knob: in voice +lane+ of
          # +synth+ (nil: for every reader alike), by node +source+ as it is
          # there.
          Place = Data.define(:synth, :lane, :source)

          # +origin+ is the source as the `wire` line gave it (+source+ is a
          # branch of it, resampled to the knob's rate where that differs).
          # Another cable like it reads a branch of its own from there, in step
          # with this one's (Container#copy_cable).
          attr_reader :name, :source, :origin, :amount, :curve
          # +wired+ is its number in the order its knob's cables were wired,
          # +knob+ the knob it is on.
          attr_accessor :defined, :wired, :knob

          def initialize(name:, source:, amount:, curve:, defined: false, origin: source)
            @name = name.to_sym
            @source = source.get_sampler
            @origin = origin
            @amount = amount
            @curve = curve
            @defined = defined
            @muted = false
            @on = true
            @gate = Gate.new
            @leaves = false # (TakenOut)
            @buf = nil
            @heard = nil
          end

          # The last value of its source in the block before (without the amount),
          # or nil if it moved nothing yet.
          attr_reader :heard

          # Where it moves the knob (Place): here, for every reader.
          def places = [Place.new(synth: nil, lane: nil, source: @source)]

          # True while it fades on or off.
          def fading? = turning? || @gate.moving?

          # True while it moves the knob (or fades out).
          def on? = @on

          # Switches it on or off, fading (Gate).
          def on=(v)
            catch_up if v && !active?
            Knob.cable_changes += 1
            @on = !!v && !@leaves
          end

          # True once it is on or off and its gate has yet to be told.
          def turning? = @gate.open? != on?

          # Opens or closes its gate as it is on or off now.  It glides where
          # +heard+ (the knob's sound plays: Session::Knobs#knob_heard?), and a
          # cable there from a sound's first sample is all there from it.
          def turn_gate(heard = heard_here?) = @gate.turn(on?, glide: heard)

          # Ends a fade at once: nothing heard it.
          def settle! = turn_gate(false)

          # True once nothing of it is heard.
          def gone?(_frames) = !turning? && @gate.shut?

          # It moved its knob before, so some of it may be heard.
          private def heard_here? = !@buf.nil?

          # True while `mute` holds it off (see Session#cable_on).
          def muted? = @muted

          # Mutes it (true: off, fading) or unmutes it
          # (on again), its amount kept either way.
          def muted=(v)
            @muted = !!v
            self.on = !@muted
          end

          # True while it has anything to add (on, or fading out).
          def active? = on? || !@gate.shut?

          # The amount's value now (a number).
          def amount_value
            @amount.is_a?(Knob) ? @amount.latest_value : @amount
          end

          # Moves +base+ (a Float or an SFloat of +count+ samples, the
          # knob's span) by this cable over +count+ samples starting at
          # +frame+, returning an SFloat (written into +out+).
          def apply(out, base, frame, count)
            turn_gate if turning?
            s = source_values(frame, count)
            n = count
            s = s.real if s.is_a?(Numo::SComplex) || s.is_a?(Numo::DComplex)
            amt = @amount.is_a?(Numeric) ? @amount : @amount.read(frame, count)
            t = (@buf = (@buf&.length == n ? @buf : Numo::SFloat.zeros(n)))
            # (a source that ended moves the knob no further: its part is 0)
            t.fill(0)
            unless s.nil? || s.empty?
              t[0...[s.length, n].min] = s[0...[s.length, n].min]
              @heard = s[-1]
            end
            t.inplace!
            t = (t * amt).not_inplace!
            if (levels = @gate.glide(n, rate_here) || (0.0 if @gate.shut?))
              t.inplace!
              t = (t * levels).not_inplace!
              Knob.cable_changes += 1 if @gate.shut? # (it reads no more)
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
          # between spans.  Only what nothing else reads now moves on
          # (Session::Strip#read_now): a graph that plays has branches that
          # wait for others on purpose (beside `.oversample`, `.with_buffer`),
          # and other cables of the same source may rest too, or be gone.
          # Without a knob in a Session nothing can say what is read, and
          # nothing moves (a cable is brought up as it goes on its knob).
          def catch_up
            session = @knob&.session or return
            Knob.catch_up(@source, session.read_now(except: self))
          end

          # (the rate its knob's values are computed at)
          private def rate_here = @knob&.sample_rate || @source.sample_rate

          # (Session::Container::Placed reads what its container kept)
          private def source_values(_frame, count) = @source.sample(count)

          # False: a broadcast cable moves the knob's own value, every
          # reader the same (Knob::MemberCable moves each member's).
          def member? = false

          # It has no lanes to build before it lands or to let go of
          # (MemberCable#prepare!, #cancel!).
          def attached? = true
          def cancel! = self

          # Off its knob: silent, whether or not its fade was over.
          def detach!
            settle!
            self
          end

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

        # Moves +node+, which nothing read for a while, and what it is made from
        # to where that is now (Cable#catch_up; a node a knob follows again:
        # Knob#follow).  +read+ holds what is read now, by __id__
        # (Session::Strip#read_now).
        def self.catch_up(node, read, seen = {}.compare_by_identity)
          return if seen[node] || !node.respond_to?(:sources)
          seen[node] = true
          if node.is_a?(Tee::Branch)
            node.catch_up
            node = node.owner_tee
            # (what it is made from is up to date)
            return if node.branches.any? { |b| read.key?(b.__id__) }
          end
          node.sources.each_value { |s| (s.is_a?(Array) ? s : [s]).each { |n| catch_up(n, read, seen) } }
        end

        # What every kind of cable does as it is taken out.
        module TakenOut
          # It fades, and leaves once it is #gone? (Leaving).  Nothing switches it
          # on meanwhile (the end of a COMPARE that had it off), but an undo.
          def leave!
            @leaves = true
            self.on = false
          end

          # An undo has it back (Knob#restore_cable).
          def stay!
            @leaves = false
            self
          end
        end
        Cable.include(TakenOut)

        # What a cable of either kind says of itself as text.
        module Printed
          # The cable on +knob+ as a row of the patch (Session::WireText),
          # +muted+ or not; +number+ counts it among those of its word, for
          # another name than it has, and +amount+ is its amount if not the
          # one now.
          def row(knob, muted: muted?, number: name_parts[1], amount: nil)
            path = ->(i) { Session::Name.join(knob.name, i == 0 ? name_parts[0] : "#{name_parts[0]}[#{i}]") }
            Session::WireText::Row.new(to: knob.name, path: path.(number), source: source_ruby, amount: amount_ruby(amount), muted: muted, after: (0...number).map(&path), refused: refused_by(knob))
          end

          # Why no `wire` line can make it on +knob+ now, or nil: a per-note
          # cable stays on its knob through a new instrument, whose voices
          # may not read the knob themselves.
          def refused_by(knob)
            return nil if !member? || (c = knob.cell&.container).nil? || c.voiced?(knob)

            "no voice of #{c.name.inspect} reads #{knob.name.inspect} directly now, so a per-note source can't move it"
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

        NONE = [].freeze
        private_constant :NONE

        # Waits until a cable that was taken out is silent, and lets go of it.
        # The knob polls it each span (Knob#follows_begin).
        class Leaving
          # Seconds after which no cable in voices is heard any more: its fade is
          # long over in those that play, under a `.with_buffer` too, which reads
          # far ahead, and the others (a stopped track's, an older build's) read
          # nothing that could end it.
          LONGEST = 0.1

          def initialize(cable, knob)
            @cable = cable
            @knob = knob
            @since = nil
          end

          def fused?(frame)
            @since ||= frame
            return true unless @knob.leaving?(@cable) # (an undo brought it back, or it was let go)
            return false unless @cable.gone?(frame - @since)

            @knob.let_go(@cable)
            true
          end
        end

        # The knob's live cables (see Cable), in the order they were wired.
        def cables
          @cables || NONE
        end

        # Those, and the ones taken out that still fade.
        def moving_cables = @leaving ? [*@cables, *@leaving].sort_by(&:wired) : cables

        # True while +cable+, taken out, fades.
        def leaving?(cable) = !!@leaving&.any? { |c| c.equal?(cable) }

        # Lets go of +cable+, or of every cable that was taken out, silent or not.
        def let_go(cable = nil)
          gone = @lock.synchronize {
            gone, left = (@leaving || []).partition { |c| cable.nil? || c.equal?(cable) }
            next [] if gone.empty?
            @leaving = left.empty? ? nil : left
            cables_changed
            gone
          }
          gone.each(&:detach!)
        end

        # Member cables built for this knob that wait to land (for a later
        # bar): a voice built meanwhile gets their lanes too
        # (Session::Container#wire_member_cables), and their amounts' knobs
        # are kept.
        def waiting_cables
          return NONE if @waiting_cables.nil?
          @lock.synchronize { @waiting_cables.dup } || NONE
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

        # Adds the Tee branches that this knob's own cables read (not the
        # voices' MemberCables, which are in their graphs) to +set+, an
        # identity Hash: those of cables that are on (or fading), but not of
        # +except+.  With +now+ (the Session's frame, between spans) only if
        # the knob has been read up to there.
        def cable_branches(set, now: nil, except: nil)
          return set if @broadcast.nil? || (now && !cables_read_to?(now))

          @broadcast.each { |c|
            next if c.equal?(except) || !c.active?

            [c.source, *c.source.graph].each { |n| set[n] = true if n.is_a?(Tee::Branch) }
          }
          set
        end

        # True if it has live cables of its own (not the voices': see
        # #cable_branches), on or off.
        def cables_itself? = !@broadcast.nil?

        # True if it has cables of its own and was read up to +frame+.
        def cables_read_to?(frame)
          !@broadcast.nil? && !@next_frame.nil? && @next_frame >= frame
        end

        # Brings the cables up to where their sources are (Cable#catch_up) if
        # this knob missed spans before +frame+: it was gone from the Session
        # (`untrack`, then `undo`).  Called between spans.
        def catch_up_cables(frame)
          @broadcast.each(&:catch_up) if @broadcast && @next_frame && @next_frame < frame
        end

        # Adds +cable+ (a Cable) from the knob's next span on.  Returns it.
        def add_cable(cable)
          unless cable.member? || cable.is_a?(Session::Container::Wire)
            # (also a knob of this very sound: the same source moves the cable of
            # the sound after it, Session::Container#copy_cable)
            @session&.read_by_name([cable.source, *cable.source.graph].uniq(&:__id__))
            cable.knob = self
            cable.catch_up
          end
          # (listed before it goes into the voices: two wires of one source
          # for the same bar leave nothing of the second there, and a voice
          # being built on another thread finds it waiting or listed)
          @lock.synchronize {
            raise ArgumentError, "#{name.inspect} has a cable named #{cable.name.inspect} already" if (@cables || []).any? { |c| c.name == cable.name }
            cable.wired ||= (@cables_wired += 1)
            @cables = (@cables || []) + [cable]
            cables_changed
          }
          begin
            cable.attach! if cable.member? # (its lanes: Knob::MemberCable)
          rescue StandardError
            # (refused by a voice: left listed, it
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

        # Removes the cable named +cname+, returning it (nil if none).  It is no
        # cable of the knob's from here on, and is heard until it has faded; at
        # once without +fade+, or a Session to run the knob.
        def remove_cable(cname, fade: !@session.nil?)
          c = @lock.synchronize {
            c = (@cables || []).find { |x| x.name == cname.to_sym } or return nil
            @cables = @cables - [c]
            @cables = nil if @cables.empty?
            @leaving = [*@leaving, c] if fade
            cables_changed
            c
          }
          if fade
            c.leave!
            follows_begin(Leaving.new(c, self))
          elsif c.member?
            c.detach!
          end
          c
        end

        # The cable named +cname+, or nil.
        def cable(cname)
          (@cables || []).find { |x| x.name == cname.to_sym }
        end

        # The cable named +cname+ and whether it is muted, or nil without one:
        # for undo.  (Not COMPARE's switch, which goes back on as the comparing
        # ends, nor its place in the definition, which `update!` undoes.)
        def cable_state(cname)
          (c = cable(cname)) && [c, c.muted?]
        end

        # Puts the cable named +cname+ back to +state+ (#cable_state's; nil:
        # takes +now+ out, if it is here; another in its place takes its name
        # from it), leaving the knob's other cables as
        # they are, off with +compared+ (COMPARE has it off now).  One that
        # comes back goes among them in the order they were wired: where it
        # was, which can be heard (an amount in octaves under a linear one).
        def restore_cable(cname, state, now: nil, compared: false)
          return (remove_cable(cname) if now && cable(cname).equal?(now)) if state.nil?

          c, muted = state
          remove_cable(cname) if now && !now.equal?(c) && cable(cname).equal?(now)
          c.catch_up unless c.member? || cable(cname).equal?(c) || leaving?(c)
          raise ArgumentError, "#{name.inspect} has a cable named #{cname.inspect} already" unless cable(cname).nil? || cable(cname).equal?(c)
          # (outside the lock: it asks the Session who hears the knob)
          c.stay!
          c.muted = muted
          c.on = false if compared
          later = @lock.synchronize {
            @leaving = nil if (@leaving = @leaving&.reject { |x| x.equal?(c) })&.empty?
            @cables = [*@cables, c].uniq(&:__id__).sort_by(&:wired)
            cables_changed
            @cables.drop(@cables.index { |x| x.equal?(c) } + 1)
          }
          # (listed first: a voice being built on another thread finds it)
          c.attach!(inside: later) if c.member? && !c.attached?
          c
        rescue StandardError
          # (refused, by a voice or its name: #add_cable)
          remove_cable(cname) if cable(cname).equal?(c)
          c.cancel! if c&.member? && !c.attached?
          raise
        end

        # The wires on this knob whose sources +holder+ holds: the Session
        # (those that move every reader), or a voice (Session::Container::Run).
        def wires_in(holder)
          moving_cables.select { |c| c.is_a?(Session::Container::Wire) && c.member? == !holder.equal?(@session) }
        end

        # The Sources the Session holds for the voices' wires on this knob
        # (`$l` in `track.velocity * $l`).
        def wires_through_voices
          @in_voices ? moving_cables.select { |c| c.is_a?(Session::Container::Wire) && c.member? }.flat_map { |w| w.outside.map { |n| @session.held_source(n) } } : []
        end

        # True if a cable is on it or it follows a node, now or from a frame to
        # come: without, nothing but turns moves it.  (Asked of every knob
        # between two blocks: it makes no object.)
        def moved_by_another?
          return true if (@cables && !@cables.empty?) || @leaving

          @segment.is_a?(Follow) || (!@pending.empty? && @pending.any?(Follow))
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
          all = moving_cables
          b = all.reject(&:member?)
          if Session::Container::Run.enabled
            b = b.map { |c| c.is_a?(Session::Container::Wire) ? @session.placed(c) : c }
            was = @in_voices
            @in_voices = all.any? { |c| c.is_a?(Session::Container::Wire) && c.member? }
            Plan.settings_changed! if was != @in_voices # (plans ask its readers in Ruby: Reader#plan_param_state)
            Session::Container::Run.wires_changed!
          end
          @broadcast = b.empty? ? nil : b
          @span_frame = nil
          wake
          Knob.cable_changes += 1
        end
      end
    end
  end
end

module MB
  module Sound
    class Session
      class Container
        # What a container does as it plays (a trial, off by default:
        # Run.enabled, or MB_SOUND_CONTAINERS=1 in the environment): it holds
        # things, runs each of them once a block, in order, before anything
        # reads them, and keeps what they gave until the next.
        #
        # The Session is one, and so is every voice of a Synth (Voice).  What
        # they hold here are the sources of `wire` lines (Source):
        #
        #     wire :"lead/cutoff", 3.hz.lfo, 1.oct       # one, held by the Session
        #     wire :"lead/cutoff", track.hz.lfo, 1.oct   # one in every voice, held by it
        #
        # The two lines differ in who holds the source: the line itself (Wire),
        # the source, its cable (Placed), and what it moves (Knob::Kept) are the
        # same classes, run by the same code.  What a source reads that isn't
        # its holder's own (`track.velocity * $l`) is held by the Session, and
        # the source listens to it (Ear).
        #
        # A container answers for itself: its frame (#frame_here), its rate, the
        # timeline there (#position_here), how it sees a knob of the sound
        # (#knob_here), what it is handed rather than holds (#given?), and where
        # notes join it (#join_notes).  Only a voice sleeps (Voice#skip).
        module Run
          class << self
            # Whether `wire` lines are held and run by containers.
            attr_accessor :enabled

            # What the readers of a source hear once it is over: :hold (its
            # last value) or :silence (0).
            attr_accessor :over

            # Counts changes to the wires listed on any knob, for the lists
            # containers keep of what they run (#running).
            attr_reader :wire_changes

            def wires_changed! = @wire_changes += 1

            # Whether a voice's plan runs what the voice holds (Fused; off by
            # default: MB_SOUND_CONTAINERS=fused in the environment).
            attr_accessor :fused
          end
          self.enabled = %w[1 fused].include?(ENV['MB_SOUND_CONTAINERS'])
          self.fused = ENV['MB_SOUND_CONTAINERS'] == 'fused'
          self.over = :hold
          @wire_changes = 0

          # Runs what this container holds for the frames [+frame+, +frame+ +
          # +count+) of its own.
          def run_held(frame, count)
            list = @running_version == Run.wire_changes ? @running : running
            i = 0
            while i < list.length
              list[i].run(frame, count)
              i += 1
            end
          end

          # The Source that +given+, what a `wire` line was given, is here:
          # one for all the lines given the same.
          def held_source(given)
            unless given.is_a?(PerVoice)
              top = GraphNode.climb_tee_tree(given)
              given = top if top.respond_to?(:get_sampler) # (not a node of several outputs: `3.hz.lfo.duck(:k)`)
            end
            @held&.[](given) || Source.new(self, PerVoice.of(given, self)).tap { |s|
              @held = held_with(@held, given, s)
              session_here.share(s)
              s.ready
            }
          end

          # +wire+'s cable here.
          def placed(wire)
            @placed&.[](wire) || Placed.new(wire, self).tap { |x| @placed = held_with(@placed, wire, x) }
          end

          # Its cable here, or nil where it has none.
          def place_of(wire) = @placed&.[](wire)

          # The sources to run: those of the wires on the knobs read here, and
          # before each what it listens to here.
          def running
            @running_version = Run.wire_changes
            list = {}.compare_by_identity
            add = ->(s) {
              next if list[s] || !s.holder.equal?(self)
              s.listens_to.each(&add)
              list[s] = true
            }
            sources_read_here.each(&add)
            @running = list.keys.reject { |s| waits_here?(s) }
          end

          private

          # +hash+ (by identity) with +key+: another one, since the render
          # thread may be going through the one there is.
          def held_with(hash, key, value) = (hash ? hash.dup : {}.compare_by_identity).tap { |h| h[key] = value }
        end

        # A thing a container holds: no input, one output, run once a block
        # by the container whether or not anything listens, its result kept
        # for the block and read by frame.  Once it is over, readers hear
        # Run.over.
        class Source
          include GraphNode::Knob::Kept

          # The node it runs and the container it is in.
          attr_reader :node, :holder

          def initialize(holder, node)
            @holder = holder
            @node = node.get_sampler
            @node.owner_tee.kept_for = @node if @node.is_a?(GraphNode::Tee::Branch)
            init_kept
            @graph = @notes = @readers = @timeline = @random = @idle_checked = @never_idle = @generation = nil
            @steady = nil
            heard_by_all # (each reader at the rate it had)
            @next_frame = nil
            @value = 0.0
            @over = false
            @busy = false
          end

          # Once it listens to what isn't its own: the rest runs at the
          # container's rate, by a plan of its own.
          def ready
            rate_changed
            @holder.found_in_source(graph)
            @notes = graph.grep(MB::Sound::Notes::Node)
            @readers = [*graph.grep(GraphNode::Knob::Reader), *graph.filter_map { |n| n.is_a?(GraphNode::Tee::Branch) && n.ear ? n.port || n.ear : nil }]
            @timeline = graph.grep(Sequence::TimelineNode)
            @random = NodeTraits.catching_up(graph)
            @idle_checked = NodeTraits.idle_checked(graph)
            @never_idle = graph.any? { |n| NodeTraits.blocks_sleep?(n) }
            Plan.install([@node], lanes: false)
          end

          # The container's rate is another (a synth that `.oversample` goes
          # around); what it listens to keeps its own.
          def rate_changed = @node = at_rate(@node, @holder.rate_held)

          def ears = graph.filter_map { |n| n.ear if n.is_a?(GraphNode::Tee::Branch) }

          # The Sources it listens to.
          def listens_to = ears.map(&:source).uniq(&:__id__)

          # Every node it runs, Tees included: down to what it listens to
          # (Ear), which another Source runs, and to what its container is
          # given itself (a voice's notes).
          def graph
            @graph ||= begin
              seen = {}.compare_by_identity
              stack = [@node]
              while (n = stack.pop)
                next if seen[n]
                seen[n] = true
                next if n.is_a?(GraphNode::Tee::Branch) && n.ear
                n.sources.each_value { |v| Array(v).each { |x| stack << x if x.respond_to?(:sources) && !@holder.given?(x) } } if n.respond_to?(:sources) && n.sources.respond_to?(:each_value)
              end
              seen.keys
            end
          end

          # Has every other reader of its node listen to it.
          def heard_by_all
            return unless @node.is_a?(GraphNode::Tee::Branch) # (a knob: read by frame as it is)
            tee = @node.owner_tee
            tee.branches.reject { |b| b.equal?(@node) }.each { |b| heard_by(b) }
          end

          # Has Tee branch +b+, a reader of its node, listen to it.
          def heard_by(b) = b.listen(Ear.new(self))

          # (its graph is another now: something in it listens)
          def graph_changed! = @graph = nil

          # (what reads it, a Placed, reads by frame: no Tee)
          def get_sampler = self

          # True once the node has no more to give.
          def over? = @over

          def clock_frame = @holder.frame_here

          # True if it has run up to its container's frame +frame+ and can go on
          # from there.
          def in_step?(frame) = @next_frame == frame && !@over

          # It ran up to frame +frame+ as steps of a plan (Fused).
          def at_frame(frame) = @next_frame = frame

          # True if something in it follows the timeline.
          def timeline? = !@timeline.empty?

          # After a seek, what follows the timeline goes on from where that is.
          def follow_seek
            follow_timeline if @generation != @holder.generation_here
          end

          # Plan layer: its node's value, the last sample kept (see #finished).
          def plan_describe(p)
            v = p[@node]
            v = v.real if v.complex?
            p.keep_last(v, self, :@value)
            v
          end

          # Computes the container's frames [+frame+, +frame+ + +count+).
          def run(frame, count)
            @holder.from_ruby
            if @next_frame.nil?
              @holder.join_notes(@notes)
              @next_frame = frame
              follow_timeline
            else
              follow_seek
            end
            read_locked(frame, count)
          end

          # The values of frames [+frame+, +frame+ + +count+): an SFloat (its
          # last value for frames longer ago than it keeps).
          def read(frame, count)
            v = run(frame, count)
            v.is_a?(Numo::NArray) ? v : steady(count, v)
          end

          # Time passes without it running (no wire had it, or its voice
          # slept): what reads notes, follows the timeline, or draws random
          # numbers moves on, and the rest waits, as in a voice itself.
          def skip(count)
            return if @next_frame.nil?
            @notes.each { |n| n.advance(count) }
            NodeTraits.catch_up(@random, count) unless @random.empty?
            follow_timeline
          end

          # False while something in it (an envelope) has yet to come to rest,
          # and with something in it that never does (a tempo LFO).
          def idle? = !@never_idle && NodeTraits.all_idle?(@idle_checked)

          # The part of a block before the container runs in it: readers of
          # the Session's knobs count its frames.
          def skip_in_block(count) = @readers.each { |r| r.advance(count) }

          private

          # What follows the timeline goes on from where that is now (at its
          # start, after a rest, and after a seek).
          def follow_timeline
            @generation = @holder.generation_here
            return if @timeline.empty?
            pos = @holder.position_here
            @timeline.each { |n|
              from = n.is_a?(Sequence::Tween) && n.timeline_origin || pos # (it began once)
              n.start_at(pos, origin: from, launch: from, transport: @holder.session_here.transport)
            }
          end

          def at_rate(node, rate)
            return node if node.sample_rate.to_f == rate.to_f
            node.sample_rate = rate
            node
          rescue GraphNode::SampleRateHelper::SampleRateSupportError, NotImplementedError
            node.resample(rate).get_sampler
          end

          def render(frame, count)
            # (one that listens to itself hears its last value)
            return steady(count, @value) if @busy

            @busy = true
            begin
              @next_frame = frame + count
              finished(@over ? nil : @node.sample(count), count)
            ensure
              @busy = false
            end
          end

          def skip_to(frame)
            skip(frame - @next_frame)
            @next_frame = frame
          end

          # A frozen buffer of +count+ samples of +value+, the last one while
          # both stay the same.
          def steady(count, value)
            return @steady if @steady && @steady.length == count && @steady[0] == value
            @steady = BufferHelper.fill(Numo::SFloat.zeros(count), value).freeze
          end

          def finished(d, count)
            @over = true if d.nil? || d.empty?
            d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
            if d.nil? || d.empty?
              d = steady(count, Run.over == :hold ? @value : 0.0)
            elsif d.length < count
              out = BufferHelper.fill(Numo::SFloat.zeros(count), Run.over == :hold ? d[-1] : 0)
              out[0...d.length] = d
              d = out
            end
            @value = d[-1]
            d
          end
        end

        # One reader's place in a Source: it asks for the next frames, as every
        # reader does, and gets those of the block its container is in, at the
        # source's own rate (GraphNode::Tee::Branch#listen).
        class Ear
          include GraphNode::Knob::ByFrame

          attr_reader :source

          def initialize(source)
            @source = source
            @clock = @frame = nil
            @ahead = 0
          end

          def sample_rate = @source.holder.rate_held

          def sample(count) = @source.read(advance(count), count).dup.freeze

          # Moves on +count+ frames, returning the first.
          def advance(count)
            c = @source.holder.frame_here
            f = c == @clock ? @frame : frame_after(c)
            @clock = c
            @frame = f + count
            f
          end
        end

        # A `wire` line on +knob+ (GraphNode::Knob#cables lists it): its
        # source as given (a node, or a PerVoice), its amount's knob, and its
        # curve.  Where it moves the knob is a Placed for each container that
        # holds the source.
        class Wire
          include GraphNode::Knob::Printed
          include GraphNode::Knob::TakenOut

          attr_reader :name, :source, :amount, :curve
          attr_accessor :defined, :wired, :knob
          alias origin source

          def initialize(knob:, name:, source:, amount:, curve:)
            @knob = knob
            @name = name.to_sym
            @source = source
            @amount = amount
            @curve = curve
            @defined = false
            @wired = nil
            @attached = false
            @landings = 0
            @leaves = false # (TakenOut)
            @on = true
            @muted = false
          end

          # Where it moves the knob (GraphNode::Knob::Cable::Place): in each voice
          # that has a source for it, or in the Session, for every reader.
          def places = placed.map { |x, v| GraphNode::Knob::Cable::Place.new(synth: v&.synth, lane: v&.index, source: x.held.node) }

          # True while it fades on or off somewhere.
          def fading? = placed.any? { |x, _| x.fading? }

          # The last value of its source (Cable#heard), of one for all readers.
          def heard = placed.dig(0, 0)&.heard

          # [Placed, the Voice it is in or nil] of all there are now.
          def placed
            s = @knob.session or return []
            return [[s.place_of(self), nil]].select(&:first) unless member?

            s.voices_reading(@knob).filter_map { |v| (x = v.place_of(self)) && [x, v] }
          end
          private :placed

          # True if every voice holds a source of its own.
          def member? = @source.is_a?(PerVoice)

          # What such a source reads from outside the voices.
          def outside = member? ? @source.outside : []

          def on? = @on
          alias active? on?

          def on=(v)
            @on = !!v && !@leaves
            Run.wires_changed!
          end

          def muted? = @muted

          def muted=(v)
            @muted = !!v
            self.on = !@muted
          end

          def amount_value = @amount.is_a?(GraphNode::Knob) ? @amount.latest_value : @amount

          # Its places in +holders+ (the Session, or the voices there are
          # now), made off the render thread; a voice built later makes its
          # own.
          # (As MemberCable's: it waits for its bar until it is attached.)
          def prepare!(holders = nil, **)
            holders ||= member? ? @knob.session.voices_reading(@knob) : [@knob.session]
            holders.each { |h| h.placed(self) }
            @knob.cable_waiting(self) if member?
            self
          end

          def attach!(...)
            @landings += 1 unless @attached
            @attached = true
            cancel!
          end

          # (the change it waited for won't come, or has)
          def cancel!
            @knob.cable_done(self)
            self
          end

          def attached? = @attached

          # How often it landed in the voices.
          attr_reader :landings

          def detach!
            @attached = false
            placed.each { |x, _| x.settle! } unless member? # (a voice's: as it lands again, Placed#turn_gate)
            self
          end
          def catch_up = self

          # True once nothing of it is heard.
          def gone?(frames)
            # (asking each voice takes milliseconds)
            return frames >= GraphNode::Knob::Leaving::LONGEST * @knob.sample_rate if member?
            x = @knob.session.place_of(self)
            x.nil? || x.gone?(frames)
          end

          # What the text of it says (Session::WireText::Row).
          def source_ruby = member? ? @source.inspect : @source

          def amount_text
            n = GraphNode::Knob.number(amount_value)
            { pitch: "#{n} oct", db: "#{n} dB" }.fetch(@curve, n.to_s)
          end

          def to_s = "#{@name} #{amount_text}#{@muted ? ' (muted)' : (@on ? '' : ' (off)')}"
        end

        # A Wire in one container: the source held there moves the knob as
        # that container sees it.
        class Placed < GraphNode::Knob::Cable
          # Its Source.
          attr_reader :held

          def initialize(wire, holder)
            @wire = wire # (these three first in every one: one shape)
            @holder = holder
            @landings = nil # (the wire's as this one last looked)
            @held = holder.held_source(wire.source)
            super(name: wire.name, source: @held, amount: wire.amount.is_a?(GraphNode::Knob) ? holder.knob_here(wire.amount) : wire.amount, curve: wire.curve)
          end

          def on? = @wire.on?

          # (a voice that didn't play as the wire was taken out has its gate as it
          # was: it begins shut as the wire lands again)
          def turning? = @landings != @wire.landings || super

          def turn_gate(heard = heard_here?)
            if @landings != @wire.landings
              @landings = @wire.landings
              @gate.turn(false, glide: false)
            end
            super
          end

          # True unless it fades on or off.
          def settled? = !fading?

          # Plan layer: Value +base+ moved by it, in #apply's float steps.
          def plan_steps(p, base)
            t = p[@held] * (@amount.is_a?(Numeric) ? @amount.to_f : p[@amount])
            return base + t if @curve == :linear
            t = t * GraphNode::MapNode::DB_OCTAVES if @curve == :db
            (p.fill(2.0) ** t) * base
          end

          private

          # (in a voice: it played before this block)
          def heard_here? = @holder.is_a?(Voice) ? @holder.played? : super
          def rate_here = @holder.rate_held
          def source_values(frame, count) = @held.read(frame, count)
        end

        # One voice of a Synth as a container: it runs what it holds for each
        # piece of a block the voice plays, just before the voice's own nodes,
        # which ask each other as ever.  Its frames are those it has played.
        class Voice
          include Run

          attr_reader :synth, :frame_here

          # The Synth::Voice it is.
          attr_reader :voice

          def index = @voice.index

          # [the node old synth +o+'s voice held, the one +n+'s holds] for each
          # source both have (Carry.plan); +map+ ({ old voice => new voice })
          # where they don't go on by their numbers (Carry::Voices#lanes).
          def self.held_pairs(o, n, map = nil)
            old = o.voices_held
            new = n.voices_held
            return [] unless old && new

            (map || old.each_index.to_h { |i| [i, i] }).flat_map { |i, j|
              a = old[i]
              b = new[j]
              a && b ? a.held_nodes.filter_map { |given, x| (y = b.held_nodes[given]) && [x, y] } : []
            }
          end

          # { what a wire was given => the node this voice has for it }
          def held_nodes = (@held || {}).transform_values(&:node)

          # +voice+ is the Synth::Voice.
          def initialize(synth, voice)
            @synth = synth
            @voice = voice
            @frame_here = 0
            @next_here = 0
            @slept = 0
            @played = !synth.idle_lane?(voice.lane) # (#played?)
            @resting = !@played
            @gates_version = @ran_until = nil
            @offset = 0
            @readers = []
            @knobs = {}.compare_by_identity
            @notes = nil
            @held = @placed = @running = @running_version = @session_here = nil # (one shape for every voice)
            @fused = @asked = @job = nil # (container_fused.rb)
            @by_plan = false
          end

          def sample_rate = @synth.sample_rate

          # The rate of what it holds.
          def rate_held = sample_rate

          # +readers+ are the voice's knob readers: where the voice has a
          # source on their knob, they read the voice's own.
          def readers=(readers)
            @readers = readers
            readers.each { |r| r.home = self }
            @running_version = nil
          end

          def found_in_source(graph)
            graph.each { |n| n.home = self if n.is_a?(GraphNode::Knob::Reader) }
          end

          # Its Session, whose sounds its sources may read too.
          attr_accessor :session_here

          # The voice's notes come from the track, which plays them.
          def given?(node) = node.is_a?(MIDI::Stream) || node.is_a?(MIDI::Allocator::Lane)

          # The timeline at the piece's first frame.
          def position_here
            span = Session.span
            Sequence::Transport.position_at(span.pos, @session_here.frame_here - span.frame + @offset, span.per_sample)
          end

          def generation_here = @session_here.generation_here

          # Runs what it holds for the next +count+ frames the voice plays:
          # +offset+ is where in the synth's block the piece begins.
          def run(count, offset = 0)
            @offset = offset
            now = @session_here&.frame_here
            # (a gap: its track was stopped)
            @played = !@resting && !(now && @ran_until && now - @ran_until > GraphNode::Knob::Leaving::LONGEST * @session_here.sample_rate)
            @ran_until = now && now + (offset + count) * @session_here.sample_rate / sample_rate
            @resting = false
            catch_up if @slept > 0
            turn_gates if @gates_version != Run.wire_changes
            @frame_here = @next_here
            @next_here += count
            return if @fused && by_plan(count)
            run_held(@frame_here, count)
            ask_for_plan if Run.fused
          end

          # The voice sleeps through +count+ frames; +wakes+ if it plays the
          # rest of the block (else its knobs' readers are left alone:
          # Synth#skip_span).
          def skip(count, wakes)
            @resting = true
            return if @held.nil?

            if wakes
              @knobs.each_value { |k| k.skip_in_block(count) }
              @held.each_value { |s| s.skip_in_block(count) }
            end
            @slept += count
            catch_up if @slept >= NodeTraits::CATCH_UP_CHUNK
          end

          # True if the voice sounded just before the piece that plays.
          def played? = @played

          # False while something it runs has yet to come to rest: the voice
          # plays on until it has.
          def idle? = @running.nil? || @running.all?(&:idle?)

          def catch_up
            n = @slept
            @slept = 0
            @held&.each_value { |s| s.skip(n) }
            @placed&.each_value(&:settle!)
          end
          private :catch_up

          def rate_changed
            @fused = @asked = nil
            @held&.each_value(&:rate_changed)
            @knobs.each_value(&:rate_changed)
          end

          # Its cables on +knob+, in the order they were wired; of one taken out,
          # that fades, only the place it had.
          def places_on(knob) = knob.wires_in(self).filter_map { |w| knob.leaving?(w) ? place_of(w) : placed(w) }

          # (what a voice holds runs as the voice plays)
          def waits_here?(_source) = false

          def knob_here(knob) = @knobs[knob] || VoiceKnob.new(knob, self).tap { |k| @knobs = held_with(@knobs, knob, k) }

          # The Notes a source here is made from: of its own on the voice's
          # stream (see Knob::MemberCable#notes_for).
          def notes = MB::Sound::Notes.new(@voice.lane, sustain: false, sample_rate: sample_rate).own_controls

          # Notes +nodes+ of a source that begins start where the voice is now.
          def join_notes(nodes)
            now = @synth.stream_time + @offset / sample_rate.to_r
            nodes.each { |n| n.join(now) if n.cursor != now } # (made with the voice: there already)
            own = nodes.find { |n| n.is_a?(MB::Sound::Notes::Pressure) } or return
            voices = @synth.graph_of(@voice.lane).find { |n| n.is_a?(MB::Sound::Notes::Pressure) && n.stream.equal?(own.stream) && !n.equal?(own) }
            own.start_from(voices) if voices
          end

          private

          # Has the gates of cables that came on or went off since follow, before
          # the voice plays: they glide where it was heard, and what comes with a
          # note, of the voice or of a layer in it that slept, is there from the
          # note's first sample.
          def turn_gates
            @gates_version = Run.wire_changes
            @readers.each { |r|
              places_on(r.knob).each { |x| x.turn_gate(@played && !@synth.asleep?(@voice.lane, r)) if x.turning? }
            }
          end

          def sources_read_here = @readers.map(&:knob).uniq(&:__id__).flat_map { |k| places_on(k) }.map(&:held)
        end

        # A knob as one voice sees it, once that voice holds a source on it:
        # its base is the sound's knob, with what moves every voice, and the
        # voice's cables move it from there.
        class VoiceKnob
          include GraphNode::Knob::Kept

          attr_reader :sample_rate

          def initialize(knob, voice)
            init_kept
            @knob = knob
            @voice = voice
            @base = GraphNode::Knob::Reader.new(knob)
            rate_changed
            @next_frame = 0
            @value = knob.latest_value
            @version = nil
          end

          def rate_changed = @base.sample_rate = @sample_rate = @voice.sample_rate

          # (see Source#at_frame)
          def at_frame(frame) = @next_frame = frame

          # What moves it here: a Placed for each wire, the last wired on the
          # knob itself and the first around the others, as per-note cables
          # nest (Knob::MemberCable): octaves over hertz are heard.
          def placed = @voice.places_on(@knob).reverse

          # Plan layer: the sound's knob moved by the voice's cables, in the
          # float steps of Knob::Kept#with_cables.
          def plan_describe(p)
            v = p.param(@base, complex: false)
            list = placed.select(&:active?)
            list.reduce(v) { |b, x| x.plan_steps(p, b) }
          end

          # (the fast 2 ** x, as Cable#apply: Plan::Op::Pow)
          def fast_power_base = true

          # (A per-note cable may move a voice past the knob's range, as one
          # written in the code does; the sound's knob stays inside its own.)
          def cables_clamped? = false
          def clock_frame = @voice.frame_here

          def read(frame, count)
            @voice.from_ruby
            if @version != Run.wire_changes
              @version = Run.wire_changes
              list = placed
              @broadcast = list.empty? ? nil : list
            end
            read_locked(frame, count)
          end

          def skip_in_block(count) = @base.advance((count * @knob.sample_rate / @sample_rate).round)

          private

          def render(frame, count)
            @next_frame = frame + count
            v = @base.plan_param(count)
            @value = v.is_a?(Numo::NArray) ? v[-1] : v
            v
          end

          def skip_to(frame) = @next_frame = frame
        end

        # What `track` stands for in a `wire` line: the voice a source is
        # made in.  It notes the calls made on it (`track.hz.lfo`), and makes
        # them on each voice's Notes.
        class PerVoice < BasicObject
          # +given+ as a node in +holder+: a PerVoice's own there, listening to
          # the nodes in it that the Session has for all of them (#outside).
          def self.of(given, holder)
            return given unless given.is_a?(PerVoice)

            GraphNode::Tee.building(holder.voice) { given.build(holder.notes) { |n| holder.session_here.listener(n) } }
          end

          # The PerVoice of a source named by a Symbol (`:velocity`).
          def self.named(word)
            name, *args = GraphNode::Knob::MemberCable.source(word)
            new([[name, args, {}, nil]], word.inspect)
          end

          # +text+ is how it was typed, if not as calls on `track`; +number+
          # what it starts from instead of the voice (`0.5 * track.velocity`).
          def initialize(calls = [], text = nil, number = nil)
            @calls = calls
            @text = text
            @number = number
          end

          def build(notes, &listener)
            here = ->(a) { a.is_a?(PerVoice) ? a.build(notes, &listener) : listener && outside?(a) ? listener.call(a) : a }
            @calls.reduce(@number ? @number.constant : notes) { |on, (name, args, keys, block)|
              on.public_send(name, *args.map(&here), **keys.transform_values(&here), &block)
            }
          end

          # The nodes given in it that are the same for every voice (`$l` in
          # `track.velocity * $l`).
          def outside
            @calls.flat_map { |_, args, keys, _|
              (args + keys.values).flat_map { |a| a.is_a?(PerVoice) ? a.outside : outside?(a) ? [a] : [] }
            }
          end

          def outside?(a) = a.is_a?(GraphNode) && !a.is_a?(GraphNode::Knob) && !a.is_a?(GraphNode::Constant)

          # (`0.5 * track.velocity`)
          def coerce(number) = [PerVoice.new([], nil, number), self]

          def is_a?(c) = c.equal?(PerVoice)
          alias kind_of? is_a?
          alias instance_of? is_a?
          def class = PerVoice
          def nil? = false
          def hash = __id__
          def eql?(other) = equal?(other)
          def respond_to?(name, _all = false) = %i[build inspect to_s coerce].include?(name)

          def inspect
            @text || @calls.reduce(@number ? @number.inspect : 'track') { |s, (name, args, keys, _)|
              list = args.map(&:inspect) + keys.map { |k, v| "#{k}: #{v.inspect}" }
              next "#{s} #{name} #{list[0]}" if name.match?(/\A[^a-z_]/i) && list.length == 1
              "#{s}.#{name}#{list.empty? ? '' : "(#{list.join(', ')})"}"
            }
          end
          alias to_s inspect

          # (a set's lines are read with it)
          def public_send(name, *args, **keys, &block) = method_missing(name, *args, **keys, &block)

          def method_missing(name, *args, **keys, &block) = PerVoice.new(@calls + [[name, args, keys, block]], nil, @number)
          def respond_to_missing?(*) = false
        end
      end

      include Container::Run

      # The Session as a container (Container::Run): its frame, and its knobs
      # as they are.
      def frame_here = @knob_frame || @frame
      def knob_here(knob) = knob
      def rate_held = silent_rate # (a wire opens no output)
      def found_in_source(graph)
        read_by_name(graph)
        hear_taps(graph)
      end

      def waits_here?(source) = waits?(source)
      def session_here = self
      def given?(_node) = false
      def position_here = @span.pos
      def generation_here = @generation
      def join_notes(_nodes) = nil
      def from_ruby = nil

      # What +source+ (of the Session, or of a voice) has in common with
      # another, or with a graph that plays or waits to, is a thing of its own,
      # held here and run once for all of them: each reader of it listens
      # (Container::Ear).  Between blocks: what plays may read the node already.
      def share(source)
        with_render_lock {
          listen_to_held([source.node], source, source.holder.equal?(self) ? playing_nodes : nil)
          @held&.each_value(&:graph_changed!)
          source.graph_changed!
        }
      end

      # A new reader of +node+, which is held here for all its readers.
      def listener(node) = with_render_lock { node.get_sampler.tap { |b| held_source(node).then { |s| b.ear || s.heard_by(b) } } }

      # Has the readers in the graph of +roots+ (one about to play, or
      # +source+'s) listen to what is held here, and holds what it has in
      # common with what is (+others+: nodes of other graphs, by identity).
      # Looks no further than where something listens.  True if any does.
      def listen_to_held(roots, source = nil, others = nil)
        return false if @held.nil?

        heard = false
        inside = nil
        seen = {}.compare_by_identity
        stack = roots.reverse
        while (n = stack.pop)
          next if seen[n]
          seen[n] = true
          if n.is_a?(GraphNode::Tee::Branch) && !(source && n.equal?(source.node))
            next if n.ear
            made = n.owner_tee.sources[:input]
            unless made.is_a?(GraphNode::Tee::Branch) || made.is_a?(GraphNode::Constant)
              held = @held[made]
              unless held
                inside ||= @held.each_value.reject { |o| o.equal?(source) }.flat_map(&:graph).to_h { |x| [x, true] }.compare_by_identity
                if others&.key?(made) || inside.key?(made)
                  held = held_source(made)
                  inside = nil # (their graphs end there now)
                end
              end
              if held
                held.heard_by(n) unless n.ear
                heard = true
                next
              end
            end
          end
          n.sources.each_value { |v| Array(v).each { |x| stack << x if x.respond_to?(:sources) } } if n.respond_to?(:sources) && n.sources.respond_to?(:each_value)
        end
        heard
      end

      # Says where an `.oversample` in the graph +nodes+ of player +name+ has
      # nothing to clean up: all that is in it is read from outside too, and
      # keeps its own rate (an LFO a `wire` line holds; `x.oversample(4) + x`).
      def say_idle_oversampling(nodes, name)
        nodes.uniq(&:__id__).each do |r|
          next unless r.is_a?(GraphNode::Resample) && r.oversample_multiplier
          own = false
          outside = []
          stack = r.sources.values
          while !own && (n = stack.pop)
            if n.is_a?(GraphNode::Tee::Branch) && n.resampled?
              outside << GraphNode.climb_tee_tree(n)
            elsif n.is_a?(GraphNode::Tee) || n.is_a?(GraphNode::Tee::Branch)
              stack.concat(n.sources.values)
            else
              own = true
            end
          end
          next if own || outside.empty?
          times = GraphNode::Knob.number(r.oversample_multiplier)
          what = outside.uniq(&:__id__).map { |n| begin GraphNode::Recipe::RubyWriter.new(n).to_s.lines(chomp: true).reject { |l| l.start_with?('#') }.last.to_s[0, 40] rescue n.to_s end }.join(', ')
          $stdout.puts "#{name.inspect}: .oversample(#{times}) has nothing to clean up here: #{what} is read elsewhere too, so it keeps its own rate.  " \
                       "Oversample what you make from it: (...).softclip.oversample(#{times})"
        end
      end

      # The nodes of the graphs that play, are kept, or wait to start.
      private def playing_nodes
        graphs = @mutex.synchronize { @players.values + @stopped.values }.map(&:input) + @changes.map(&:graph)
        graph_nodes(graphs.compact.uniq(&:__id__).flat_map { |g| g.respond_to?(:nodes) ? g.nodes : [] }).to_h { |n| [n, true] }.compare_by_identity
      end

      # (those of the wires on knobs that move, and what the voices' wires read
      # from outside: it runs whoever sleeps)
      private def sources_read_here
        wires = @awake_knobs.flat_map { |k| k.cables.grep(Container::Wire) }
        wires.flat_map { |w| w.member? ? w.outside.map { |n| held_source(n) } : [placed(w).held] }
      end
    end
  end
end

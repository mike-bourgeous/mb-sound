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
        # The two lines differ in who holds the source (PerVoice), and in
        # nothing else: the line itself (Wire), the source, its cable (Placed),
        # and the knob it moves (Knob::Kept) are the same objects run by the
        # same code.
        #
        # A container says what its own frame is (#frame_here) and how it
        # sees a knob of the sound (#knob_here).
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
          end
          self.enabled = ENV['MB_SOUND_CONTAINERS'] == '1'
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
            given = GraphNode.climb_tee_tree(given) unless given.is_a?(PerVoice)
            (@held ||= {}.compare_by_identity)[given] || Source.new(self, PerVoice.of(given, self)).tap { |s|
              @held[given] = s
              share(s)
            }
          end

          # +wire+'s cable here.
          def placed(wire)
            (@placed ||= {}.compare_by_identity)[wire] ||= Placed.new(wire, self)
          end

          # The sources to run: those of the wires on the knobs read here.
          def running
            @running_version = Run.wire_changes
            @running = knobs_read_here.flat_map { |k| k.wires_in(self) }.map { |w| placed(w).held }.uniq(&:__id__)
          end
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
            @node = at_rate(node, holder.sample_rate).get_sampler
            holder.found_in_source(graph)
            @notes = graph.grep(MB::Sound::Notes::Node)
            @readers = graph.grep(GraphNode::Knob::Reader)
            @random = NodeTraits.catching_up(graph)
            Plan.install([@node], lanes: false)
            @next_frame = nil
            @value = 0.0
            @over = false
            @busy = false
          end

          # Every node it runs, Tees included: down to what it listens to
          # (Ear), which another Source runs.
          def graph
            @graph ||= begin
              seen = {}.compare_by_identity
              stack = [@node]
              while (n = stack.pop)
                next if seen[n]
                seen[n] = true
                next if n.is_a?(GraphNode::Tee::Branch) && n.ear
                n.sources.each_value { |v| Array(v).each { |x| stack << x if x.respond_to?(:sources) } } if n.respond_to?(:sources) && n.sources.respond_to?(:each_value)
              end
              seen.keys
            end
          end

          # The branches in it that read +node+, which has +source+ to itself
          # from here on, listen to that.
          def listen(node, source)
            list = graph.select { |b| b.is_a?(GraphNode::Tee::Branch) && b.ear.nil? && !b.equal?(source.node) && GraphNode.climb_tee_tree(b).equal?(node) }
            return if list.empty?
            list.each { |b| b.listen(Ear.new(source)) unless b.owner_tee.sources[:input].is_a?(GraphNode::Tee::Branch) }
            @graph = nil
          end

          # (what reads it, a Placed, reads by frame: no Tee)
          def get_sampler = self

          # True once the node has no more to give.
          def over? = @over

          # Computes the container's frames [+frame+, +frame+ + +count+).
          def run(frame, count)
            if @next_frame.nil?
              @holder.source_begins(self)
              @next_frame = frame
            end
            read_locked(frame, count)
          end

          # The values of frames [+frame+, +frame+ + +count+): an SFloat.
          alias read run

          # Time passes for the container without it running (a voice asleep):
          # what reads notes or draws random numbers moves on, and the rest
          # waits, as in the voice itself.
          def skip(count)
            @notes.each { |n| n.advance(count) }
            NodeTraits.catch_up(@random, count) unless @random.empty?
          end

          # The part of a block before the container runs in it: readers of
          # the Session's knobs count its frames.
          def skip_in_block(count) = @readers.each { |r| r.advance(count) }

          private

          def at_rate(node, rate)
            return node if node.sample_rate.to_f == rate.to_f
            node.sample_rate = rate
            node
          rescue GraphNode::SampleRateHelper::SampleRateSupportError, NotImplementedError
            node.resample(rate)
          end

          def render(frame, count)
            # (one that listens to itself hears its last value)
            return Numo::SFloat.new(count).fill(@value) if @busy

            @busy = true
            begin
              @next_frame = frame + count
              finished(@over ? nil : @node.sample(count), count)
            ensure
              @busy = false
            end
          end

          # (the frames in between: no wire had it)
          def skip_to(frame)
            @holder.source_rested(self, frame - @next_frame)
            @next_frame = frame
          end

          def finished(d, count)
            @over = true if d.nil? || d.empty?
            d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
            if d.nil? || d.length < count
              out = Numo::SFloat.new(count).fill(Run.over == :hold ? (d.nil? || d.empty? ? @value : d[-1]) : 0)
              out[0...d.length] = d unless d.nil? || d.empty?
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
            @clock = @frame = @block_end = nil
            @ahead = 0
          end

          def sample_rate = @source.holder.sample_rate

          def sample(count)
            f = next_frame(@source.holder.frame_here, @source.holder)
            @frame = f + count
            @source.read(f, count).dup.freeze
          end

          private

          def next_frame(c, holder)
            f = c == @clock ? @frame : frame_after(c, holder)
            @clock = c
            f
          end
        end

        # A `wire` line on +knob+ (GraphNode::Knob#cables lists it): its
        # source as given (a node, or a PerVoice), its amount's knob, and its
        # curve.  Where it moves the knob is a Placed for each container that
        # holds the source.
        class Wire
          attr_reader :knob, :name, :source, :amount, :curve
          attr_accessor :defined
          alias origin source

          def initialize(knob:, name:, source:, amount:, curve:)
            @knob = knob
            @name = name.to_sym
            @source = source
            @amount = amount
            @curve = curve
            @defined = false
            @on = true
            @muted = false
          end

          # True if every voice holds a source of its own.
          def member? = @source.is_a?(PerVoice)

          def on? = @on
          alias active? on?

          def on=(v)
            @on = !!v
          end

          def muted? = @muted

          def muted=(v)
            @muted = !!v
            @on = !@muted
          end

          def amount_value = @amount.is_a?(GraphNode::Knob) ? @amount.latest_value : @amount

          # Its places in +holders+ (the Session, or the voices there are
          # now), made off the render thread; a voice built later makes its
          # own.
          def prepare!(holders)
            holders.each { |h| h.placed(self) }
            @knob.cable_waiting(self) if member?
            self
          end

          def attach!(...)
            @knob.cable_done(self)
            self
          end

          def cancel! = attach!
          def attached? = true
          def detach! = self
          def catch_up = self

          def source_text = @source.is_a?(PerVoice) ? @source.inspect : GraphNode::Recipe::RubyWriter.new(GraphNode.climb_tee_tree(@source)).to_s.lines(chomp: true).reject { |l| l.start_with?('#') }.join(' ')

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
            @wire = wire
            @held = holder.held_source(wire.source)
            super(name: wire.name, source: @held, amount: wire.amount.is_a?(GraphNode::Knob) ? holder.knob_here(wire.amount) : wire.amount, curve: wire.curve)
          end

          def on? = @wire.on?
          def active? = @wire.on? || @level > 0

          def apply(out, base, frame, count)
            @target = @wire.on? ? 1.0 : 0.0
            super
          end

          # Ends a fade at once: nothing heard it (the voice slept).
          def settle! = @level = @wire.on? ? 1.0 : 0.0

          private

          def source_values(frame, count) = @held.read(frame, count)
        end

        # One voice of a Synth as a container: it runs what it holds for each
        # piece of a block the voice plays, just before the voice's own nodes,
        # which ask each other as ever.  Its frames are those it has played.
        class Voice
          include Run

          # +block_end+ is the frame after the piece being played.
          attr_reader :synth, :index, :frame_here, :block_end

          # [the node old synth +o+'s voice held, the one +n+'s holds] for each
          # source both have (Carry.plan).
          def self.held_pairs(o, n)
            return [] unless o.voices_held && n.voices_held
            o.voices_held.zip(n.voices_held).flat_map { |a, b| a && b ? a.held_nodes.filter_map { |given, x| (y = b.held_nodes[given]) && [x, y] } : [] }
          end

          # { what a wire was given => the node this voice has for it }
          def held_nodes = (@held || {}).transform_values(&:node)

          def initialize(synth, index)
            @synth = synth
            @index = index
            @frame_here = 0
            @block_end = 0
            @slept = 0
            @offset = 0
            @readers = []
            @knobs = {}.compare_by_identity
            @notes = nil
          end

          def sample_rate = @synth.sample_rate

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

          # (a voice's sources are made for it alone)
          def share(source) = nil

          #
          # +offset+ is where in the synth's block the piece begins.
          def run(count, offset = 0)
            @offset = offset
            catch_up if @slept > 0
            @frame_here = @block_end
            @block_end += count
            run_held(@frame_here, count)
          end

          # The voice sleeps through +count+ frames; +wakes+ if it plays the
          # rest of the block (else its knobs' readers are left alone:
          # Synth#skip_span).
          def skip(count, wakes)
            return if @held.nil?

            if wakes
              @knobs.each_value { |k| k.skip_in_block(count) }
              @held.each_value { |s| s.skip_in_block(count) }
            end
            @slept += count
            catch_up if @slept >= NodeTraits::CATCH_UP_CHUNK
          end

          def catch_up
            n = @slept
            @slept = 0
            @held&.each_value { |s| s.skip(n) }
            @placed&.each_value(&:settle!)
          end
          private :catch_up

          def knob_here(knob) = @knobs[knob] ||= VoiceKnob.new(knob, self)

          # The Notes a source here is made from: of its own on the voice's
          # stream (see Knob::MemberCable#notes_for).
          def notes = MB::Sound::Notes.new(@synth.lanes[@index], sustain: false, sample_rate: sample_rate).own_controls

          # +source+ starts where the voice is now.
          def source_begins(source)
            nodes = source.graph.grep(MB::Sound::Notes::Node)
            now = @synth.stream_time + @offset / sample_rate.to_r
            nodes.each { |n| n.join(now) if n.cursor != now } # (made with the voice: there already)
            own = nodes.find { |n| n.is_a?(MB::Sound::Notes::Pressure) } or return
            voices = @synth.lane_graphs[@index].find { |n| n.is_a?(MB::Sound::Notes::Pressure) && n.stream.equal?(own.stream) && !n.equal?(own) }
            own.start_from(voices) if voices
          end

          def source_rested(source, frames) = source.skip(frames)

          private

          def knobs_read_here = @readers.map(&:knob).uniq(&:__id__)
        end

        # A knob as one voice sees it, once that voice holds a source on it:
        # its base is the sound's knob, with what moves every voice, and the
        # voice's cables move it from there.
        class VoiceKnob
          include GraphNode::Knob::Kept

          attr_reader :sample_rate

          def initialize(knob, voice)
            @knob = knob
            @voice = voice
            @sample_rate = voice.sample_rate
            @base = GraphNode::Knob::Reader.new(knob)
            @base.sample_rate = @sample_rate
            @next_frame = 0
            @value = knob.latest_value
            @version = nil
          end

          def range = @knob.range
          def spec = @knob.spec

          def read(frame, count)
            if @version != Run.wire_changes
              @version = Run.wire_changes
              list = @knob.wires_in(@voice).map { |w| @voice.placed(w) }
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
          # +given+ as a node in +holder+: a PerVoice's own there.
          def self.of(given, holder) = given.is_a?(PerVoice) ? given.build(holder.notes) : given

          # The PerVoice of a source named by a Symbol (`:velocity`).
          def self.named(word) = new([[GraphNode::Knob::MemberCable::SOURCES.fetch(word), [], {}, nil]], word.inspect)

          def initialize(calls = [], text = nil)
            @calls = calls
            @text = text
          end

          def build(notes)
            @calls.reduce(notes) { |on, (name, args, keys, block)|
              on.public_send(name, *args.map { |a| a.is_a?(PerVoice) ? a.build(notes) : a }, **keys, &block)
            }
          end

          def is_a?(c) = c.equal?(PerVoice)
          alias kind_of? is_a?
          alias instance_of? is_a?
          def class = PerVoice
          def nil? = false
          def hash = __id__
          def eql?(other) = equal?(other)
          def respond_to?(name, _all = false) = %i[build inspect to_s sample].include?(name)

          def inspect
            @text || @calls.reduce('track') { |s, (name, args, keys, _)|
              list = args.map(&:inspect) + keys.map { |k, v| "#{k}: #{v.inspect}" }
              next "#{s} #{name} #{list[0]}" if name.match?(/\A[^a-z_]/i) && list.length == 1
              "#{s}.#{name}#{list.empty? ? '' : "(#{list.join(', ')})"}"
            }
          end
          alias to_s inspect

          def method_missing(name, *args, **keys, &block) = PerVoice.new(@calls + [[name, args, keys, block]])
          def respond_to_missing?(*) = false
        end
      end

      include Container::Run

      # The Session as a container (Container::Run): its frame, and its knobs
      # as they are.
      def frame_here = @knob_frame || @frame
      def knob_here(knob) = knob
      def found_in_source(graph) = read_by_name(graph)

      # A node that two of the things here read is a thing of its own, run once
      # for both: those that read +source+'s node listen to it, and so does
      # +source+ to what it has in common with another.
      def share(source) = with_render_lock { share_nodes(source) }

      private def share_nodes(source)
        others = @held.each_value.reject { |s| s.equal?(source) }
        given = @held.key(source)
        others.each { |s| s.listen(given, source) }
        source.graph.grep(GraphNode::Tee::Branch).each do |b|
          next if b.ear || b.equal?(source.node)
          n = GraphNode.climb_tee_tree(b)
          next if n.is_a?(GraphNode::Constant) || b.owner_tee.sources[:input].is_a?(GraphNode::Tee::Branch)
          if (s = @held[n])
            source.listen(n, s)
          elsif others.any? { |o| o.graph.any? { |x| x.equal?(n) } }
            held_source(n)
          end
        end
      end

      # The frame after the span being rendered.
      attr_reader :block_end

      def source_begins(source)
        source.graph.each { |n| n.start_at(@span.pos, origin: @span.pos, launch: @span.pos, transport: @transport) if n.is_a?(Sequence::TimelineNode) }
      end

      def source_rested(source, _frames) = source_begins(source)

      private def knobs_read_here = @awake_knobs.select(&:wired?)
    end
  end
end

require 'forwardable'

module MB
  module Sound
    module GraphNode
      # Creates fan-out branches from a signal node (any object that responds
      # to #sample and returns a single audio buffer).
      #
      # When every branch reads each buffer once with the same count
      # (lockstep, the usual case in a Session), the source is sampled once
      # and every branch gets the same frozen, read-only view of the source's
      # output buffer, valid until the next buffer like any #sample result.
      # Otherwise (a branch reads again before another has read, asks for a
      # different count, or the source returns a short buffer) that buffer
      # goes into a CircularBuffer and each branch reads its own copy, until
      # all branches have caught up.  A branch that is never read keeps the
      # Tee in that mode until its reader falls a whole CircularBuffer behind
      # (it then raises BranchBufferOverflow if it ever reads, as before).
      # The CircularBuffer and the branches' readers (a second-long buffer
      # each) are made when the Tee first leaves lockstep, so Tees that
      # never do (every Tee in the bin/ scripts measured 2026-10-09) cost
      # no memory for them (sq80_voice: 719 Tees, 324 MB before).
      #
      # Nodes must not modify a frozen buffer they are given (copy it first;
      # see the nodes that process in place).  Numo raises for most writes to
      # a frozen view, but not for in-place arithmetic (`buf.inplace * 2`), so
      # with Tee.shared_check set (or MB_SOUND_CHECK_SHARED=1 in the
      # environment) each shared buffer is checked when the next one starts:
      # :raise raises naming the branches; :warn warns once and makes that Tee
      # copy for each branch instead (bin/sound.rb uses :warn, so a live set
      # keeps playing).  Tee.shared = false (MB_SOUND_SHARED_TEE=0) turns
      # sharing off.
      #
      # A node's Tee is its outlet: the one place that makes readers of it, and
      # the one that knows whose it is (#owner).
      #
      # The ideal way to create a Tee is with the GraphNode#tee method or
      # GraphNode#get_sampler method.
      #
      # Sample rates: a branch asked for another rate changes the rate of the
      # source and everything upstream, so every branch follows, while a graph
      # is built.  A source that a container took (`.oversample`: #container) or
      # that is read through a Port keeps its rate, and the branch gets a Port
      # (#keeps_rate?).
      #
      # Example:
      #     # Runnable in bin/sound.rb
      #     a, b, c = 200.hz.tee(3) ; nil
      #     d = a * 100.hz + b * 200.hz + c * 300.hz ; nil
      #     play d
      class Tee
        extend Forwardable

        include Nameable
        include Traversable
        include MultiOutput
        node_traits memory: :none, wiring: true

        # Raised when reading from a branch after its internal buffer
        # overflows.  This could happen if the downstream buffer size is
        # significantly larger than the Tee's internal buffer size, or if one
        # branch is being read more often than another.
        class BranchBufferOverflow < MB::Sound::CircularBuffer::BufferOverflow; end

        # Raised when trying to read from a branch that has been destroyed.
        class BranchDestroyedError < MB::Sound::CircularBuffer::ReaderClosedError; end

        # Raised (with Tee.shared_check :raise) when a downstream node
        # modified a buffer shared by all branches.
        class SharedBufferModified < RuntimeError; end

        # A branch's reader until the Tee first leaves lockstep and makes its
        # CircularBuffer (see #buffers!): nothing buffered, never overflowed.
        class IdleReader
          def length = 0
          alias count length

          def empty? = true
          def overflowed? = false
          def closed? = false
          def close; end
        end

        class << self
          # Whether lockstep branches share one buffer (default true; false
          # with MB_SOUND_SHARED_TEE=0).
          attr_accessor :shared

          # Whether to verify that shared buffers weren't modified: nil (off),
          # :raise, or :warn (see the class description).
          attr_accessor :shared_check
        end

        class << self
          # Runs the block, which builds +container+ (a Synth::Voice): the nodes
          # made in it, on this thread, are that one's (#owner).
          def building(container, &) = Internal.with_local(:mb_sound_building, container, &)

          # The outputs of the node that +node+ is one channel of, or nil.
          def channels(node)
            return nil if node.is_a?(Port) || node.is_a?(Branch)

            makers = [node.instance_variable_get(:@owner)]
            makers.concat(node.sources.values) if node.respond_to?(:sources) && node.sources.respond_to?(:values)
            makers.each { |m|
              next if m.equal?(node) || !m.respond_to?(:outputs) || m.method(:outputs).owner.equal?(MultiOutput) # (an input read as one node)

              outs = m.outputs
              return outs if outs.length > 1 && outs.any? { |o| o.equal?(node) }
            }
            nil
          end

          # Notes that +reader+ (a BufferAdapter or a Resample) reads
          # everything above +upstream+ at sizes of its own.  A Tee with
          # another reader too copies its source's buffer for them: sampling
          # the source again inside a block overwrites a buffer the other
          # reader may still hold (`x + x.oversample(2)` read parts of the
          # next piece, up to 0.5 off).
          def read_at(reader, upstream)
            stack = [upstream]
            seen = {}.compare_by_identity
            while (n = stack.pop)
              next if seen[n] || !n.respond_to?(:sources)

              seen[n] = true
              if n.is_a?(Branch)
                # (its reader marked everything above it when it was made)
                next if n.sized_by

                n.sized_by = reader
              end
              srcs = n.sources
              srcs.each_value { |v| v.is_a?(Array) ? stack.concat(v) : stack << v } if srcs.respond_to?(:each_value)
            end
          end

          # The Branch => true set of branches #pin_rates is pinning on
          # this thread, or nil.
          def rate_pins
            Thread.current[:mb_sound_tee_rate_pins]
          end

          # Runs the block (oversample regions setting the rates of their
          # inputs +upstreams+ to one rate; see Resample.apply_pending) with
          # the regions' branches of shared nodes pinned: walking the graph
          # from +upstreams+ through #sources (stopping at Resample nodes),
          # a Tee whose every branch is reached is inside the regions and
          # the walk continues from its source; branches of the other Tees
          # reached are pinned to the rate asked of them (read through
          # their own resamplers) instead of passing it upstream, so shared
          # nodes keep their rate.
          def pin_rates(upstreams)
            raise 'Nested Tee.pin_rates' if rate_pins

            seen = {}.compare_by_identity
            reached = {}.compare_by_identity
            inside = {}.compare_by_identity
            stack = Array(upstreams).dup
            loop do
              while (node = stack.pop)
                next if seen[node]

                seen[node] = true
                if node.is_a?(Branch)
                  reached[node] = true
                  next
                end
                next if node.is_a?(Resample)
                next unless node.respond_to?(:sources)

                srcs = node.sources
                next unless srcs.respond_to?(:each_value)

                srcs.each_value { |v| (v.is_a?(Array) ? v : [v]).each { |n| stack << n if n.respond_to?(:sample) || n.is_a?(Tee) } }
              end

              progress = false
              reached.each_key.map(&:owner_tee).uniq.each do |tee|
                next if inside[tee] || !tee.branches.all? { |b| reached[b] }

                inside[tee] = true
                progress = true
                stack << tee.sources[:input]
              end
              break unless progress
            end

            pins = reached.reject { |b, _| inside[b.owner_tee] }.compare_by_identity
            begin
              Thread.current[:mb_sound_tee_rate_pins] = pins
              yield
            ensure
              Thread.current[:mb_sound_tee_rate_pins] = nil
            end
          end

          # Sets +node+ and what it reads to +rate+, for a node there about
          # to read it in a graph that plays (a live change inside
          # `.oversample`), as a region sets its inputs when it is built:
          # branches of nodes read elsewhere too are pinned, so those keep
          # their rate.  Returns +node+.
          def at_rate(node, rate)
            return node if !node.respond_to?(:sample_rate=) || node.sample_rate == rate

            pin_rates([node]) { node.sample_rate = rate }
            node
          end

          # A count of branches added to and removed from every Tee, for
          # callers that cache something derived from Tee#branches (see
          # Synth#boundary).
          attr_accessor :branch_changes

          # Runs the block, returning an ObjectSpace::WeakMap (Branch =>
          # true, by identity) of the branches made on this thread while it
          # ran (nested calls add theirs to the outer map too).  Weak, so
          # branches nothing reads are still collected (a Notes node's
          # stream reader held here would hold its stream back from
          # ending).  Graphs that skip work while
          # idle (Synth lanes, drum voices) use it to tell a branch made
          # while building them but left unread (e.g. `band * 0.5` made in a
          # voice block and never used) from a reader elsewhere, which they
          # must keep in step with while skipped.
          def collect_branches
            outer = Thread.current[:mb_sound_tee_new_branches]
            made = ObjectSpace::WeakMap.new
            Thread.current[:mb_sound_tee_new_branches] = made
            yield
            made
          ensure
            Thread.current[:mb_sound_tee_new_branches] = outer
            made&.each { |b, v| outer[b] = v } if outer
          end

          # The map #collect_branches is filling on this thread, or nil.
          def collecting = Thread.current[:mb_sound_tee_new_branches]

          # Runs the block, a build of something that joins a playing graph
          # later (voices for a Synth: Synth::Growth), with the branches it
          # makes on Tees that were there before set aside: such a Tee, which
          # another thread may be reading, isn't touched until #take_in lets
          # the branch in.  Returns the Parking, which lists them.
          def parked
            outer = Thread.current[:mb_sound_tee_parking]
            Thread.current[:mb_sound_tee_parking] = parking = Parking.new
            yield
            parking
          ensure
            Thread.current[:mb_sound_tee_parking] = outer
          end

          # The Parking #parked is filling on this thread, or nil.
          def parking = Thread.current[:mb_sound_tee_parking]
        end

        class << self
          # Runs the block, returning the branches it destroyed
          # (Branch#destroy) without destroying them: the caller destroys
          # them once nothing reads them (a live member cable on an
          # envelope time, whose old GM scaling node a running plan still
          # reads until the worker's rebuild lands; see
          # Knob::MemberCable).  If the block raises they are destroyed
          # at once.
          def keeping_destroyed
            outer = Thread.current[:mb_sound_tee_kept]
            kept = Thread.current[:mb_sound_tee_kept] = []
            done = false
            begin
              yield
              done = true
              kept
            ensure
              Thread.current[:mb_sound_tee_kept] = outer
              kept.each(&:destroy) unless done
            end
          end
        end

        self.branch_changes = 0
        self.shared = ENV['MB_SOUND_SHARED_TEE'] != '0'
        self.shared_check = case ENV['MB_SOUND_CHECK_SHARED']
                            when nil, '', '0' then nil
                            when 'warn' then :warn
                            else :raise
                            end

        # An individual branch of a Tee, returned by Tee#branches.
        # The branches a build made on Tees of a playing graph (Tee.parked).
        class Parking
          # The branches still to be let in.
          attr_reader :branches

          def initialize
            @branches = []
            @made = {}.compare_by_identity
          end

          # Notes +tee+ as made by the build itself: its branches are ordinary.
          def made(tee) = @made[tee] = true
          def made?(tee) = @made.key?(tee)

          # Lets every branch in that the build still reads.
          def take_in
            @branches.select(&:reader).group_by(&:owner_tee).each { |tee, list| tee.take_in(list) }
            @branches = []
          end
        end

        class Branch
          extend Forwardable

          include GraphNode
          include NodeOutput
          node_traits memory: :none, wiring: true

          # Values for internal use by Tee.
          attr_reader :index, :reader

          # The Tee this branch belongs to (not +tee+, which is the DSL method
          # that splits this branch again).
          def owner_tee = @tee

          # For internal use by Tee: the branch's CircularBuffer reader (an
          # IdleReader until the Tee leaves lockstep for the first time).
          attr_writer :reader

          # The node that reads this branch, maybe through others, at sizes of
          # its own (a BufferAdapter or a Resample; see Tee.read_at), or nil.
          attr_reader :sized_by

          def sized_by=(reader)
            @sized_by = reader
            @tee.sizes_changed
          end

          # For internal use by Tee: the last shared frame this branch read.
          attr_accessor :frame

          # For internal use by Tee: the written samples [start, stop] of
          # this branch's last read from the CircularBuffer, or nil when it
          # last read a shared frame (see Tee#held_value_for).
          attr_accessor :held_window

          # For internal use by the plan layer: the number the source held
          # for the #replay buffer (false if it moved; nil: not given, the
          # Tee answers as before), so the replayed read's #held_value is
          # the region's (see Plan::Region#replay_unfused).
          attr_accessor :replay_held

          # For internal use by the plan layer (MB::Sound::Plan::Region): a
          # buffer the next #sample returns instead of reading the Tee, so
          # a region that already read its boundary inputs can run its nodes
          # unfused on the same data (ENDED replays an ended read: nil).
          attr_accessor :replay

          # A #replay value standing for a read that returned nil.
          ENDED = Object.new.freeze

          def_delegators :@tee, :reset

          # (every walk of a graph asks: a delegator makes a list of its arguments)
          def original_source = @tee.original_source

          def_delegators :@reader, :count, :length

          attr_reader :sources

          # For internal use by Tee.  Initializes one parallel branch of the tee.
          # Files left out of the branches' creation traces (plumbing).
          TRACE_SKIP = [__FILE__].freeze

          def initialize(tee, index, reader)
            @owner = tee
            @tee = tee
            @sized_by = nil
            @index = index
            @reader = reader
            # Where the branch was made, for error messages: one frozen
            # String of the nearest library and user frames
            # (Internal.creation_trace; omnibus13: an Array of 24 Locations
            # kept 25 old objects per branch for the graph's life)
            @trace = Internal.creation_trace(skip: TRACE_SKIP)
            @sources = { tee: @tee }
            @rate = nil
            @ear = nil
            @port = nil
            @own_copy = nil
            @held_window = nil
            @replay_held = nil
            @replayed = false
            @replayed_held = nil
            @node_type_name = 'Branch'
          end

          # Where the branch was made: "path:line" lines (see
          # Internal.creation_trace), for error messages.
          def creation_trace
            @trace
          end

          # The Port that reads it, or nil.
          attr_accessor :port

          # Reads from +tee+ on from here, wherever that is, in place of its own:
          # the node it was made for goes on reading it.
          def move_to(tee)
            @tee.leave(self)
            @ear = nil
            @owner = @tee = tee
            @sources = { tee: tee }
            @held_window = nil
            tee.adopt(self)
            GraphNode.structure_changed(self)
            Plan.changed(self)
            self
          end

          # For internal use by Tee#take_in: a parked branch reads from here.
          def join(index, reader, frame)
            @index = index
            @reader = reader
            @frame = frame
          end

          # Inform the tee that this branch will no longer be used.  This may
          # be useful for dynamically changing routing (see e.g. how
          # bin/fm_synth.rb interacts with Mixer).
          def destroy
            if (kept = Thread.current[:mb_sound_tee_kept])
              # (destroyed later, by the caller: Tee.keeping_destroyed)
              kept << self unless kept.any? { |b| b.equal?(self) }
              return nil
            end

            return nil if @reader.nil? # (two places a cable took over read it, and each lets go of it)
            return @reader = nil if @index.nil? # (parked: the Tee never had it)

            @tee.remove_branch(self)
            @reader.close
            @reader = nil
          end

          # Retrieves the next buffer for this branch.
          #
          # Raises BranchBufferOverflow if the read would not fit in the tee's
          # internal buffer, or if this branch has not been read for a long
          # time and has fallen too far behind.
          def sample(count)
            if (r = @replay)
              @replay = nil
              @replayed = !@replay_held.nil?
              @replayed_held = @replay_held || nil
              @replay_held = nil
              return r.equal?(ENDED) ? nil : r
            end
            @replayed = false

            raise BranchDestroyedError, "Branch #{index} has been destroyed." unless @reader

            if @rate && @rate != @tee.sample_rate
              buf = resampler.sample(count)
              @given += buf.length if buf
              return buf
            end
            return @ear.sample(count) if @ear
            return own_copy.sample(count) if @tee.kept_for && !@tee.kept_for.equal?(self)

            @tee.internal_sample(self, count)
          end

          # Reads on over +frames+ at +rate+ (the Session's) for a graph that
          # doesn't play (Session::Strip#read_while_asleep).  This branch may
          # give another number for them: it, or the node it shares, is inside
          # `.oversample`.  What is left of one waits for the next call.
          # Read as its own, a muted or stopped graph fell behind the playing
          # one.
          def pass(frames, rate)
            own = sample_rate
            return sample(frames) if own == rate

            @passing = (@passing || 0r) + frames * own.to_r / rate.to_r
            n = @passing.floor
            @passing -= n
            sample(n) if n > 0
          end

          # The source from its beginning, for a reader the Session doesn't
          # know (a bounce, a plot) while a container runs the source: reading
          # that would move it.
          private def own_copy
            @own_copy ||= GraphIO.load(GraphIO.dump(@tee.original_source))
          end

          # This branch's place in what a container keeps of the Tee's source
          # (Session::Container::Ear), once one runs it, or nil.
          attr_reader :ear

          # Reads +ear+ from here on, at the rate this branch had: the container
          # runs the source, which keeps its own rate whoever reads it
          # (containers trial).
          def listen(ear)
            return @tee.port([self], sample_rate).branch.listen(ear) if sample_rate.to_f != ear.sample_rate.to_f

            @ear = ear
            @sources = {}.freeze # (the graph this branch is in ends here)
            @tee.let_go(self)
            GraphNode.structure_changed(self)
            Plan.changed(self)
            self
          end

          # For internal use by Tee#port: listens in the place of +branch+.
          def take_ear(branch) = (@ear, @sources = branch.give_ear if branch.ear)

          # (what #take_ear gets)
          def give_ear = [@ear, @sources].tap { @ear = nil }

          # The rate this branch gives: the source's, unless an oversample
          # region pinned it (see the Tee class description).
          def sample_rate
            @rate || (@ear || @tee).sample_rate
          end

          # Sets the rate of this branch's source and everything upstream, and so of
          # every other branch; or, of a source that keeps its rate
          # (Tee#keeps_rate?), this branch's own, through a Port.
          def sample_rate=(new_rate)
            return if new_rate.to_f == sample_rate.to_f && (@ear || @tee.keeps_rate?)
            return @tee.port([self], new_rate) if @ear || @tee.keeps_rate?
            return @tee.come_in(self) if @tee.way_out? && @tee.sources[:input].branch.sample_rate.to_f == new_rate.to_f

            @tee.sample_rate = new_rate
          end

          # Sets the rate (see #sample_rate=), returning self.
          def at_rate(new_rate)
            self.sample_rate = new_rate
            self
          end

          # True if this branch reads the Tee's source through its own
          # resampler (pinned at another rate than the source's; see the
          # Tee class description).  Resampled branches are plan
          # boundaries.
          def resampled?
            !@ear.nil? || @tee.sources[:input].is_a?(Port)
          end

          # For internal use: gives this branch its own
          # +rate+ (nil to follow the source again).
          def pin_rate(rate)
            rate = rate&.to_f
            return if rate == @rate

            @rate = rate
            @tee.start_with_others(self) if @resampler.nil? && resampled?
            Plan.changed(self)
          end

          # Moves this branch forward to the furthest-ahead other branch of
          # its Tee, discarding the frames it skips (exactly: its next read
          # gives the frames the leader reads next), for a branch whose
          # graph hasn't played yet and should start in step with the
          # others (see Session::Strip#catch_up_waiting).  A branch that
          # overflowed gets a new reader there.  Returns the number of
          # frames skipped (nil if it had overflowed; 0 if it was already
          # level with or ahead of every other branch).
          def catch_up
            raise BranchDestroyedError, "Branch #{index} has been destroyed." unless @reader
            return 0 if @ear

            @tee.catch_up(self)
          end

          # The frames its Tee has read from the source that this branch
          # hasn't given yet (0 for one that has overflowed).
          def unread
            return 0 if @ear

            @tee.unread(self)
          end

          # The source's frames its Tee has read from what is heard of this branch
          # on: those unread, and those its Port has taken ahead.
          def lag = unread + (@port ? @port.ahead : 0)

          # The frames of the node behind it (through a Port too) that have been
          # read from what this branch gives next on.
          def behind
            port = @tee.sources[:input]
            return unread unless port.is_a?(Port)

            (unread * port.branch.sample_rate / port.sample_rate).round + port.waiting + port.branch.behind
          end

          # The number the Tee's source held for the buffer this branch last
          # read (GraphNode::Held), or nil: the source moved, isn't a
          # settable value, or this branch's last buffer isn't the source's
          # last (resampled, replayed, buffered, or another frame).
          def held_value
            return @replayed_held if @replayed
            return nil if @ear
            return nil if @rate && @rate != @tee.sample_rate

            @tee.held_value_for(self)
          end

          # For internal use by RateReader.
          def internal_raw_sample(count)
            @ear ? @ear.sample(count) : @tee.internal_sample(self, count)
          end

          private

          # The resampler from the source's rate to this branch's (made
          # again if either rate changed).
          def resampler
            from = @tee.sample_rate.to_f
            unless @resampler && @resampler_from == from && @resampler.sample_rate == @rate
              mode = @tee.original_source.is_a?(Constant) ? :libsamplerate_zoh : Resample::DEFAULT_MODE
              @resampler = Resample.new(upstream: @rate_reader = RateReader.new(self), sample_rate: @rate, mode: mode)
              @resampler_from = from
              @given = 0
            end
            @resampler
          end

          public

          # Describes this branch as a String.
          def to_s
            "Branch #{@index + 1} of #{@tee.branches.count}#{graph_node_name && " (#{graph_node_name})"}"
          end

          # Pass unknown methods through to the upstream node.
          def method_missing(m, *a, **ka)
            original_source.send(m, *a, **ka)
          end
        end

        # The source side of a resampled Branch (see Branch#sample_rate=):
        # reads the branch's share of the Tee at the source's rate.
        class RateReader
          # The frames read for the branch's resampler (Branch#lag).  Not
          # those skipped on the branch itself, which never go through it (a
          # graph that starts inside a buffer: Session::Strip#catch_up_graph).
          attr_reader :taken

          def initialize(branch)
            @branch = branch
            @taken = 0
          end

          def sample(count)
            buf = @branch.internal_raw_sample(count)
            @taken += buf.length if buf
            buf
          end

          def sample_rate
            @branch.owner_tee.sample_rate
          end

          def get_sampler
            self
          end
        end

        # The source node feeding into this Tee, in an array (see
        # GraphNode#sources).
        attr_reader :sources

        # The next upstream source that is not a Tee branch.
        attr_reader :original_source

        # Whose the source is: the container that was being built as it was made
        # (Tee.building), or nil for the Session's: whatever thread or block made
        # it, and whoever reads it first.
        def owner = @original_source.instance_variable_get(:@made_in)

        # The branches from the Tee (see GraphNode#tee).
        attr_reader :branches

        # The container that took the source as its own (Port.bring: an
        # Oversampling), whose rate it has from then on, or nil.
        attr_accessor :container

        # True once a reader can't change the source's rate: a container has it, or
        # another reads it through a Port.
        def keeps_rate?
          return false if Port.bringing?

          !@container.nil? || @branches.any?(&:port)
        end

        # True for the Tee of a container's way out (#add_branch).
        def way_out? = @source.is_a?(Port) && !@source.branch.owner_tee.container.nil? && @container.nil?

        # A Port to the source for its readers +branches+, at +rate+: the first
        # one's place becomes the port's.  One that is there already is shared.
        def port(branches, rate, mode: Resample::EDGE_MODE, container: nil)
          port = @branches.find { |b| b.port && b.port.sample_rate == rate.to_f && b.port.container.equal?(container) && !branches.include?(b) }&.port
          if port.nil?
            mine = Branch.new(self, nil, IdleReader.new)
            swap(branches[0], mine)
            @ported = true
            port = Port.new(mine, rate, mode: mode)
            port.container = container
            # (one that comes later: what is in the container is ahead)
            ahead = container ? (container.ahead * sample_rate).round : 0
            mine.sample(ahead) if ahead > 0
            port.join(container.together(self, port)) if container && port.kind == :sound && Tee.channels(@source)
          end
          tee = port.outlet
          tee.container = container
          branches.each { |b| b.move_to(tee) }
          port
        end

        # For internal use by Branch#sample_rate=: +branch+, made on a way out, is
        # for a node of the container after all.
        def come_in(branch) = branch.move_to(@source.branch.owner_tee)

        # For internal use by #port: has +new+ read from where +old+ was to.
        def swap(old, new)
          new.join(old.index, old.reader, old.frame)
          new.held_window = old.held_window
          new.take_ear(old)
          list = old.index ? @branches : Tee.parking&.branches || []
          i = list.index { |b| b.equal?(old) }
          list[i] = new if i
          Plan.changed(self)
          @branch_version += 1
          Tee.branch_changes += 1
        end

        # For internal use by Branch#move_to: +b+ reads elsewhere.
        def leave(b)
          return unless @branches.any? { |x| x.equal?(b) }

          remove_branch(b)
        end

        # For internal use by Branch#move_to: +b+ reads from where the others are
        # (from when it joins, in a build that does later: Tee.parked).
        def adopt(b)
          parking = Tee.parking
          return take_in([b]) if parking.nil?
          return b.join(nil, IdleReader.new, 0) unless parking.made?(self)

          parking.branches.delete_if { |x| x.equal?(b) }
          take_in([b])
        end

        # The one branch that reads the source while a container runs it
        # (Session::Container::Source), or nil.
        attr_accessor :kept_for

        # How many times this Tee gained or lost a branch (only grows): a
        # cache derived from #branches stays valid while the versions of
        # the Tees it read are unchanged (see BranchWatch), whatever other
        # Tees do meanwhile (Tee.branch_changes counts every Tee's).
        attr_reader :branch_version
        alias outputs branches

        def_delegators :@source, :sample_rate, :sample_rate=

        # Creates a Tee from the given +source+, with +n+ branches.  Generally
        # for internal use by GraphNode#tee and GraphNode#get_sampler.
        def initialize(source, n = 2, circular_buffer_size: 48000)
          raise "Source #{source} for a Tee must respond to #sample (and not be a Ruby Array)" unless source.respond_to?(:sample) && !source.is_a?(Array)
          raise "Source #{source} for a Tee must respond to #sample_rate" unless source.respond_to?(:sample_rate)

          Tee.parking&.made(self)
          @source = source
          @sources = { input: source }.freeze
          @original_source = @source
          @original_source = @original_source.original_source while @original_source.is_a?(Branch) || @original_source.is_a?(Port)

          # Made when first needed (#buffers!)
          @cbuf = nil
          @cbuf_size = circular_buffer_size

          @kept_for = nil # (the branch a container runs the source by)
          @ported = false
          @tail = nil
          @container = nil
          @way_out = nil # (the Port of what reads a container's node from outside it)
          @branch_index = 0
          @branch_version = 0 # (see #branch_version)
          @branches = []
          n.times { add_branch }

          @done = false

          # Shared fan-out state (see the class description)
          @frame = 0
          @frame_data = nil
          @frame_count = nil
          @frame_snapshot = nil
          @buffered = false
          @copying = false
          @views = nil # a FrozenView, made when first needed
          @sizes_version = nil # (#sizes_differ?)
          @sizes_differ = false

          # The numbers the source held (GraphNode::Held), so a branch knows
          # the number of the buffer it read however it read it: the
          # current shared frame's, and runs [start, number or nil] over
          # the samples written to the CircularBuffer (@cbuf_pos of them;
          # see #held_value_for)
          @holds = nil
          @frame_held = nil
          @cbuf_pos = 0
          @held_runs = []
        end

        # Adds a new branch to the Tee and returns it.
        #
        # This is part of the code to allow multiple references to a single
        # graph node without explicit teeing.
        def add_branch
          return park_branch if (parking = Tee.parking) && !parking.made?(self)
          return way_out.outlet.add_branch if @container && !Port.bringing? && @container.outer_rate != sample_rate.to_f

          reader = @cbuf ? @cbuf.reader : IdleReader.new
          branch = Branch.new(self, @branch_index, reader)
          branch.frame = @frame || 0

          @branch_index += 1
          @branch_version += 1
          Tee.branch_changes += 1

          @branches << branch
          start_with_others(branch)
          if (made = Thread.current[:mb_sound_tee_new_branches])
            made[branch] = true
          end
          # (a new reader: plans that only read this Tee at their boundary
          # needn't rebuild; see Plan::Installation#branch_added)
          Plan.changed(self, structure: :branch)
          Plan.changed(@source, structure: :branch)
          # (a Tee of a branch: the node behind the branch gained the
          # reader, and a region may compute it; no installation holds a
          # branch.  Knobs fixes 3, the round's second adversarial review,
          # finding 11: its region kept running, read from outside it)
          Plan.changed(@original_source, structure: :branch) unless @original_source.equal?(@source)

          branch
        end

        # The Port by which readers outside its container read the source.
        private def way_out
          return @way_out if @way_out && @branches.any? { |b| b.equal?(@way_out.branch) }

          mine = Internal.with_local(:mb_sound_port_bring, true) { add_branch }
          @way_out = Port.new(mine, @container.outer_rate)
        end

        # A branch for a reader that joins later (Tee.parked).
        private def park_branch
          branch = Branch.new(self, nil, IdleReader.new)
          branch.frame = 0
          Tee.parking.branches << branch
          Tee.collecting&.[]=(branch, true)
          branch
        end

        # For internal use by Parking#take_in: lets the branches +list+ in,
        # reading from where the others are.  Between blocks.
        def take_in(list)
          list.each do |branch|
            branch.join(@branch_index, @cbuf ? @cbuf.reader : IdleReader.new, @frame || 0)
            @branch_index += 1
            @branches << branch
            start_with_others(branch)
          end
          @branch_version += 1
          Tee.branch_changes += 1
          Plan.changed(self, structure: :branch)
          Plan.changed(@source, structure: :branch)
          Plan.changed(@original_source, structure: :branch) unless @original_source.equal?(@source)
        end

        # For internal use: puts the new +branch+ where the furthest of the
        # others at its rate is, not where the source is: a resampled one has
        # read ahead (Branch#lag).
        def start_with_others(branch)
          return if branch.index.nil? # (parked: #take_in comes here)
          return unless @branches.any? { |b| !b.equal?(branch) && b.port }

          lag = @branches.filter_map { |b| b.lag if !b.equal?(branch) && !b.reader.overflowed? }.min
          return if lag.nil? || lag > @cbuf_size
          # (one that was alone read the source itself, past what was buffered)
          @buffered = false if @branches.length == 2
          return begin_behind(branch, lag) unless @buffered

          branch.reader.close
          branch.reader = @cbuf.reader(lag)
        end

        # As #start_with_others where every reader has what the source gave last:
        # what isn't heard yet is what #source_sample kept.
        private def begin_behind(branch, lag)
          return unless lag > 0 && @tail && @tail.length >= lag
          return if @branches.length > 2 && @branches.any? { |b| b.frame < @frame && !b.equal?(branch) }

          buffers!
          @frame_data = @frame_snapshot = nil
          @buffered = true
          cbuf_write(@tail[-lag..], nil)
          @branches.each { |b| b.reader.discard(b.reader.length - (b.equal?(branch) ? lag : 0)) unless b.reader.overflowed? }
        end

        # The frames #source_sample keeps: more than any filter here reads ahead.
        TAIL = 256
        private_constant :TAIL

        # The source's next +count+ frames.  With a reader that hears them later (a
        # Port: it reads ahead) the last of them are kept, for one that comes.
        private def source_sample(count)
          data = @source.sample(count)
          return data unless @ported && data

          if data.length >= TAIL
            @tail = data[-TAIL..].dup
          else
            before = @tail.nil? || @tail.class != data.class ? data.class.zeros(0) : @tail[-MB::M.min(@tail.length, TAIL - data.length)..]
            @tail = before.concatenate(data)
          end
          data
        end

        # For internal use by Branch#sized_by=.
        def sizes_changed
          @sizes_version = nil
        end

        # For internal use by Branch#destroy.
        def remove_branch(b)
          @branches.delete(b)
          @branch_version += 1
          Tee.branch_changes += 1
          Plan.changed(self)
          Plan.changed(@source)
          @source.branch.destroy if @branches.empty? && @source.is_a?(Port)
        end

        # For internal use by Branch#listen: +b+ reads elsewhere from now on,
        # so nothing is kept for it here (it stays in the graph).
        def let_go(b)
          @branches.delete(b)
          @branch_version += 1
          Tee.branch_changes += 1
          Plan.changed(self)
          Plan.changed(@source)
        end

        # Wraps upstream #at_rate to return self instead of upstream.
        def at_rate(new_rate)
          @source.at_rate(new_rate)
          self
        end

        # For internal use by Branch#sample.  Returns the next +count+ samples
        # for +branch+ (fewer, or nil, once the source ends): the shared
        # buffer in lockstep, otherwise from the CircularBuffer (see the class
        # description).
        # For internal use by Branch#held_value: the source's held number
        # when +branch+'s last read was the source's last buffer (one
        # branch, or every branch in lockstep on the current frame).
        #
        # A branch whose last read came from the CircularBuffer (buffered,
        # lagging, or a Tee without shared frames) gets the number its
        # source held over every sample of that read, if it held one
        # number throughout (the runs written with the samples), so a
        # branch reads a Tee'd knob or Constant's number as the plan's
        # shared input does, wherever it reads it.
        def held_value_for(branch)
          @holds = @source.respond_to?(:held_value) if @holds.nil?
          return nil unless @holds
          return @source.held_value if @branches.count == 1
          return nil if branch.reader.overflowed?

          if (w = branch.held_window)
            held_in(w[0], w[1])
          else
            return nil if @buffered || !Tee.shared || branch.frame != @frame

            @frame_held
          end
        end

        def internal_sample(branch, count)
          return source_sample(count) if @branches.count == 1
          return buffered_sample(branch, count) if @buffered || !Tee.shared || branch.reader.overflowed?

          # This branch hasn't read the current shared buffer yet
          if branch.frame < @frame && @frame_data
            return switch_to_buffer(branch, count) if count != @frame_count

            branch.frame = @frame
            branch.held_window = nil
            return frame_data_for_branch
          end

          # This branch wants the next buffer: share it if the others are done
          # with this one (or have fallen a whole CircularBuffer behind)
          if @frame_data && @branches.any? { |b| b.frame < @frame && !b.reader.overflowed? }
            return switch_to_buffer(branch, count)
          end

          next_frame(count)
          return nil if @frame_data.nil?

          # A short read before the end goes through the CircularBuffer, which
          # fills the request from later buffers
          return switch_to_buffer(branch, count) if @frame_data.length < count

          branch.frame = @frame
          branch.held_window = nil
          frame_data_for_branch

        rescue BranchBufferOverflow
          raise

        rescue MB::Sound::CircularBuffer::BufferOverflow
          raise_overflow(branch)
        end

        # For internal use by Branch#catch_up: moves +branch+ to the
        # furthest-ahead other branch.  In lockstep a branch lags at most
        # the current shared buffer (the leader's next read would have left
        # lockstep otherwise); while buffered, the leader is the
        # non-overflowed reader with the least left to read (all readers
        # share one write position).
        def catch_up(branch)
          return 0 if @branches.length <= 1

          if @buffered
            lead = nil
            @branches.each do |b|
              next if b.equal?(branch) || b.reader.overflowed?

              len = b.lag # (a Port's: what is heard, not what it has read ahead)
              lead = len if lead.nil? || len < lead
            end
            return 0 if lead.nil?

            r = branch.reader
            if r.overflowed?
              r.restart(lead)
              skipped = nil
            else
              skipped = r.length - lead
              return 0 if skipped <= 0

              r.discard(skipped)
            end
            resume_lockstep
            return skipped
          end

          skipped = 0
          if branch.reader.overflowed?
            # Every other reader is empty in lockstep
            branch.reader.restart
            skipped = nil
          end

          if branch.frame < @frame
            skipped &&= @frame_data&.length || 0
            branch.frame = @frame
          end

          skipped
        end

        # #catch_up for each of +list+ (branches of this Tee), looking for the
        # leader once: 32 voices' branches of one controller took 32 * 32 looks.
        def catch_up_all(list)
          return list.each { |b| catch_up(b) } unless @buffered && @branches.length > 1

          lead = nil
          @branches.each do |b|
            next if b.reader.overflowed?

            len = b.lag
            lead = len if lead.nil? || len < lead
          end
          return if lead.nil?

          list.each do |b|
            r = b.reader
            if r.overflowed?
              r.restart(lead)
            elsif r.length > lead
              r.discard(r.length - lead)
            end
          end
          resume_lockstep
        end

        # See Branch#unread.  (A Tee's only branch reads from the source
        # itself, not what was buffered while there were others.)
        def unread(branch)
          return 0 if @branches.length <= 1
          return branch.reader.overflowed? ? 0 : branch.reader.length if @buffered

          branch.frame < @frame && @frame_data ? @frame_data.length : 0
        end

        private

        # Samples the source for the next shared buffer, checking the last one
        # first (see Tee.shared_check).
        def next_frame(count)
          check_frame if @frame_snapshot

          @frame += 1
          @frame_count = count
          @frame_data = nil
          @frame_snapshot = nil
          return if @done

          buf = source_sample(count)
          if buf.nil? || buf.empty?
            @done = true
            return
          end

          buf = buf.dup if sizes_differ?

          # A frozen source buffer is shared as it is (e.g. Notes nodes'
          # constant buffers, whose identity and generation say they are
          # unchanged); a reused one gets the same reused frozen view with a
          # new generation (see FrozenView)
          @frame_data = buf.frozen? ? buf : (@views ||= FrozenView.new).of(buf)
          @frame_snapshot = buf.to_binary if Tee.shared_check && !@copying
          @frame_held = source_held
        end

        # True if branches read at sizes of different readers (see
        # Tee.read_at).
        def sizes_differ?
          if @sizes_version != @branch_version
            @sizes_version = @branch_version
            @sizes_differ = @branches.any? { |b| !b.sized_by.equal?(@branches[0].sized_by) }
          end
          @sizes_differ
        end

        # The shared buffer, or a copy for each branch once a Tee has been
        # caught modifying its shared buffer with :warn.
        def frame_data_for_branch
          @copying ? @frame_data.dup : @frame_data
        end

        # Raises or warns if the last shared buffer was modified.
        def check_frame
          return if @frame_data.to_binary == @frame_snapshot

          message = "A node downstream of #{original_source} modified the buffer shared by its #{@branches.count} branches " \
            "(copy a frozen input before modifying it).  Branch creation traces:\n" +
            @branches.map { |b| "#{b}:\n\t#{b.creation_trace.gsub("\n", "\n\t")}" }.join("\n")

          if Tee.shared_check == :warn
            warn "#{message}\nCopying the buffer for each branch of this Tee from now on."
            @copying = true
          else
            raise SharedBufferModified, message
          end
        end

        # Makes the CircularBuffer and a reader for each branch, the first
        # time the Tee leaves lockstep (nothing was ever written before, so
        # every reader starts empty at the start of the buffer, as readers
        # made with the Tee would be).
        def buffers!
          return if @cbuf

          @cbuf = CircularBuffer.new(buffer_size: @cbuf_size)
          @branches.each { |b| b.reader = @cbuf.reader }
        end

        # Leaves lockstep: puts the current shared buffer into the
        # CircularBuffer for the branches that haven't read it, then serves
        # +branch+ from the CircularBuffer.
        def switch_to_buffer(branch, count)
          buffers!
          check_frame if @frame_snapshot
          @frame_snapshot = nil

          if @frame_data
            cbuf_write(@frame_data, @frame_held)
            @branches.each do |b|
              b.reader.discard(@frame_data.length) if b.frame >= @frame && !b.reader.overflowed?
            end
          end

          @frame_data = nil
          @buffered = true
          buffered_sample(branch, count)
        end

        # Reads +count+ samples for +branch+ from the CircularBuffer, sampling
        # the source as needed, and returns to lockstep once every branch has
        # caught up.
        def buffered_sample(branch, count)
          buffers!
          r = branch.reader

          while !@done && r.length < count
            # (only the frames this branch lacks: reading a whole +count+
            # more put the source up to a buffer ahead of every branch,
            # past the span a Session-fed source (MixSource, bus tap) can
            # give; fix-bus-resample-1)
            buf = source_sample(count - r.length)
            if buf.nil? || buf.empty?
              @done = true
            else
              cbuf_write(buf, source_held)
            end
          end

          data = r.empty? ? nil : r.read(MB::M.min(r.length, count))
          if data
            stop = @cbuf_pos - r.length
            w = (branch.held_window ||= [0, 0])
            w[0] = stop - data.length
            w[1] = stop
          else
            branch.held_window = nil
          end

          resume_lockstep
          data
        end

        # The number the source held for the buffer it just gave (nil if it
        # moved or holds no number; GraphNode::Held).
        def source_held
          (@holds = @source.respond_to?(:held_value)) if @holds.nil?
          @holds ? @source.held_value : nil
        end

        # Writes +buf+ (the source's next samples, holding +held+ or nil) to
        # the CircularBuffer, noting the run of held numbers it belongs to;
        # runs no reader can still read are dropped.
        def cbuf_write(buf, held)
          @cbuf.write(buf)
          last = @held_runs.last
          @held_runs << [@cbuf_pos, held] unless last && last[1].eql?(held)
          @cbuf_pos += buf.length
          oldest = @cbuf_pos - @cbuf.buffer_size
          @held_runs.shift while @held_runs.length > 1 && @held_runs[1][0] <= oldest
        end

        # The number the source held over written samples +start+ to
        # +stop+ (exclusive), or nil if it moved there or held none.
        def held_in(start, stop)
          runs = @held_runs
          k = runs.length - 1
          k -= 1 while k >= 0 && runs[k][0] > start
          return nil if k < 0
          return nil if k + 1 < runs.length && runs[k + 1][0] < stop

          runs[k][1]
        end

        # Goes back to sharing buffers once every branch has read everything
        # buffered (or has overflowed).
        def resume_lockstep
          return unless @buffered && Tee.shared && @branches.all? { |b| b.reader.overflowed? || b.reader.empty? }

          @buffered = false
          @branches.each { |b| b.frame = @frame }
        end

        def raise_overflow(branch)
          src = original_source

          raise BranchBufferOverflow, <<~EOF
          Read of #{branch} overflowed internal buffer.  This may mean a branch is not being read.  Buffers of all branches: #{@branches.map(&:reader).map(&:length)}

            Source node: #{src}

            Tee creation traces:
            #{@branches.map.with_index { |b|
              "\n\e[1m#{b}\e[0m:\n\t#{b.creation_trace.gsub("\n", "\n\t")}\n\n"
            }.join}
          EOF
        end

        public

        # Clears the "done" flag that returns nil if upstreams return nil, in
        # case the upstreams were restarted.
        def reset
          @done = false
        end

        # Ends every branch, as reading the source's end through one does: for
        # a plan, which reads the source itself (Plan::EndedInputs).
        def end_branches
          @done = true
        end
      end
    end
  end
end

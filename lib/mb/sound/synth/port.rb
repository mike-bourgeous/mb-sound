module MB
  module Sound
    class Synth
      # What a voice reads of what isn't its own: `$l`, a bus, a sound written
      # before the synth, a controller that all voices follow.
      #
      #     $l = 2.hz.lfo
      #     bg :a, seq(C3).loop.synth(voices: 8) { |v| v.hz.saw * $l * v.amp_env }
      #
      # The Synth reads each such source once a block (Inlet), whatever its voices
      # do.  Each voice has a Port to it, which looks into that by frame: one that
      # was asleep, or joined in the middle of a note, reads the frame the others
      # are at, and nobody has to find out who else reads the source.
      #
      # What is a voice's own is what was made as it was built (Tee.building), that
      # no other voice reads (Inlets#place_ports).
      class Port < GraphNode::Port
        node_traits memory: :none, wiring: true

        attr_reader :inlet

        # The inlet's frame it reads next.
        attr_reader :next_frame

        # How far it read ahead of what was heard, as it was read last: what reads
        # it may be before a filter (`.oversample`).
        attr_reader :lead

        # Has +voice+ read +inlet+ from +lead+ frames into its next block on.
        def initialize(inlet, voice, lead) # rubocop:disable Lint/MissingSuper
          @voice = voice
          @inlet = inlet
          @branch = inlet.branch
          @kind = :hold
          @node_type_name = 'Port'
          @sources = { input: @branch }.freeze
          @lead = lead
          @next_frame = inlet.frame + @lead
          @seen = inlet.frame # (the end of the block it was read in last)
          @in_step = false
        end

        attr_reader :sources

        # The Synth whose voice has it.
        def synth = @inlet.synth

        def sample_rate = @branch.sample_rate

        def sample_rate=(rate)
          @branch.sample_rate = rate unless @branch.sample_rate.to_f == rate.to_f
        end

        def at_rate(rate)
          self.sample_rate = rate
          self
        end

        # The next +count+ frames (fewer, or nil, where the source has ended).
        #
        # Nothing may have read it for a while, with the voice awake: a plan went on
        # with what a wire has replaced.  It goes on where the voice is.
        def sample(count)
          return nil if count == 0

          at = @next_frame
          if (data = @inlet.whole(at, count)) # (as nearly every read is)
            @lead = 0
            @in_step = true
            @seen = @next_frame = at + count
            return data
          end

          here = @inlet.heard_at
          if at < here
            if !sized? then at = here + @lead
            elsif at < here - KEPT then at += MB::M.max(@inlet.base - @seen, 0)
            end
          end
          @lead = at > here ? at - here : 0
          @seen = @inlet.frame
          @next_frame = at + count
          @in_step = @inlet.covers?(at, count)
          @inlet.take(at, count)
        end

        # How far behind what is heard one that is read at sizes of its own may be
        # (a filter that reads nothing ahead lags a few frames).
        KEPT = 32

        # True if what reads it does at sizes of its own (a resampler, a buffer of
        # some length), so that it may have some of a block left.
        def sized? # (told of as it begins: #sizes_changed)
          list = outlet.branches
          list.length == 1 ? !list[0].sized_by.nil? : list.any?(&:sized_by)
        end

        # Moves on over +count+ frames that nothing in the voice hears, returning
        # nil once the source has ended.
        def advance(count)
          at = @next_frame
          @next_frame = at + count
          @seen = @inlet.frame
          @inlet.over?(at) ? nil : self
        end

        # #advance over a part of the block at hand, for a voice that may have slept
        # through whole blocks before, its Ports left where they were (Inlet#rests?).
        def skip(count)
          @next_frame = @inlet.base + @lead if @next_frame < @inlet.base && !sized?
          advance(count)
        end

        # For internal use by its outlet: what reads it reads at other sizes now.
        def sizes_changed = (@inlet.read_in_parts if sized?)

        # Is where the source is, at +frame+, nothing in the voice having heard it.
        def pass_to(frame) = @next_frame = @seen = frame

        # For internal use by Tee#remove_branch: nothing in the voice reads it now.
        def left_unread
          @inlet.ports.delete(self)
          @voice.close_port(self)
        end

        # Goes on from the inlet's next block.
        def start = @next_frame = (@seen = @inlet.frame) + @lead

        # The number the source held for the block last read (GraphNode::Held).
        def held_value = @in_step ? @inlet.held : nil

        def resamples? = false

        # (it reads ahead of nothing by itself, and has no filter)
        def ahead = 0
        def waiting = 0
        def read_ahead = 0
        def mode_given? = true

        def to_s = 'Port of a voice'
      end

      # A source outside the voices, read once a block for all of them.
      class Inlet
        # Blocks after the last read that wasn't of the block at hand, until what
        # was before isn't kept any more.
        KEPT_BLOCKS = 64

        # The most frames kept for a voice that reads at sizes of its own (as a Tee
        # keeps).
        KEEP = 48_000

        # The synth's one place at the source, and that source's Tee as the voices
        # were built.
        attr_reader :branch, :tee

        # The voices' Ports to it.
        attr_reader :ports

        # Where the next block starts, in frames counted here.
        attr_reader :frame

        # The Synth that reads the source.
        attr_reader :synth

        # Where the block at hand starts.  (What was read of it, @data, may start
        # later: a voice had read the beginning already.)
        attr_reader :base

        # The number the source held for the whole of the block at hand, or nil.
        attr_reader :held

        # Reads +tee+ for +synth+, in the place of +reader+, a branch of it that a
        # voice was built with (nil: a new one).
        def initialize(tee, synth, reader = nil)
          @synth = synth
          @tee = tee
          @branch = reader ? tee.replace(reader) : tee.add_branch
          @frame = @base = @read = @data_from = 0
          @data = @held = nil
          @views = GraphNode::FrozenView.new
          @bufs = [nil, nil]
          @slot = 0
          @ports = []
          @over_from = nil
          @claims = 0 # (voices being built that will read it)
          @closed = false
          @lock = Mutex.new
          @behind = nil
          @in_parts = false # (#read_in_parts)
          @holds = @branch.owner_tee.sources[:input].respond_to?(:held_value) # (a knob, not a curve)
          @past = nil      # (kept while voices read other frames than the block's: #keep)
          @past_from = @past_length = 0
          @asked_apart = 0
        end

        # The frame at which what a voice reads now is heard.
        def heard_at = @base + @synth.heard_at

        # Reads the source for the synth's next +count+ frames.
        def begin_block(count)
          at = @frame
          return begin_apart(count) if @past || @in_parts || @read != at

          # (as nearly every block is: every voice is where the source is)
          @base = @data_from = at
          @read = @frame = at + count
          data = @branch.sample(count)
          data = rest_of(data, count) if data.nil? || data.length < count
          if data && data.length == count
            @held = @holds ? @branch.held_value : nil
            @over_from = nil
          else
            @held = nil
            @over_from = at + (data ? data.length : 0)
          end
          # (one reader alone has done with the block before it asks for more)
          @data = data && @ports.length > 1 ? own(data) : data
        end

        # #begin_block and Port#advance over all of it, for a drum that sleeps through
        # the block: the source is kept in step, and nothing of it is looked at.
        def pass(count)
          at = @frame
          port = @ports[0]
          if @ports.length != 1 || @past || @in_parts || @read != at || port.next_frame != at
            begin_block(count)
            return @ports.each { |p| p.advance(count) }
          end

          data = @branch.sample(count)
          data = rest_of(data, count) if data.nil? || data.length < count
          @over_from = data && data.length == count ? nil : at + (data ? data.length : 0)
          @data = @held = nil
          @base = @data_from = at
          @read = @frame = at + count
          port.pass_to(at + count)
        end

        # #begin_block where a voice has read ahead, or may be behind.
        private def begin_apart(count)
          if @past.nil?
            keep if @in_parts && behind?
          elsif (@asked_apart -= 1) <= 0 && @read <= @frame && !behind? # (a `.with_buffer` may have read far ahead)
            @past = nil
          end
          @base = @frame
          @frame += count
          n = @frame - @read
          @data = nil
          @held = nil
          return @branch.read_on = -n if n <= 0 # (a voice read as far already)

          @branch.read_on = 0

          @data_from = @read
          data = read(n)&.then { |buf| own(buf) }
          @held = @branch.held_value if n == count && data && data.length == n
          @over_from = data.nil? || data.length < n ? @data_from + (data&.length || 0) : nil
          @data = data
          append(data) unless @past.nil?
        end

        # The block at hand, if frames +at+ and +count+ on are all of it, else nil.
        def whole(at, count)
          data = @data
          data if at == @data_from && at == @base && data && data.length == count
        end

        # One reads at sizes of its own, so it may have some of a block left.
        def read_in_parts = @in_parts = true

        # True if a voice that sleeps through the block at hand may leave its Port
        # where it is: it finds its place as it reads again, the source hasn't ended,
        # and nobody asks how far behind it is.
        def rests? = @over_from.nil? && @past.nil? && !@in_parts

        # True if frames +at+ and +count+ on are in the block at hand: a number held
        # for all of it is held for the part a voice reads that wakes in it.
        def covers?(at, count) = !@data.nil? && at >= @data_from && at + count <= @data_from + @data.length

        # +count+ frames from frame +at+.
        def take(at, count)
          i = at - @data_from
          data = @data
          stop = i + count
          if i >= 0 && stop <= @frame - @data_from && (@past.nil? || (data && stop <= data.length))
            return nil if data.nil? || i >= data.length
            return data if i == 0 && count == data.length

            return data[i...MB::M.min(stop, data.length)].freeze
          end

          take_apart(at, count)
        end

        # True if the source had nothing left for frame +at+ of the block at hand.
        def over?(at) = !@over_from.nil? && at >= @over_from

        # Has #behind look again (a sound's numbers became knobs since, or a wire
        # landed there).
        def changed_behind = @behind = nil

        # { id => true } of what is behind it, up from the synth's place there.
        def behind = @behind ||= [@branch, *@branch.graph(include_tees: true)].to_h { |n| [n.__id__, true] }

        # Keeps it for a voice that is being built, which reads it once it has
        # joined.  False if it is closed already.
        def claim = @lock.synchronize { !@closed && (@claims += 1) && true }

        # That voice has joined, or never will.
        def unclaim = @lock.synchronize { @claims -= 1 }

        # Lets go of the source if nothing reads it.  True if so.
        def close_idle
          @lock.synchronize {
            return false unless @claims == 0 && @ports.empty?

            @closed = true
          }
          @branch.destroy
          @data = @past = nil
          true
        end

        private

        # The source's next +count+ frames: fewer only if it ended in them.
        def read(count)
          @read += count
          buf = @branch.sample(count)
          buf && buf.length == count ? buf : rest_of(buf, count)
        end

        # +buf+, which has less than +count+ frames, with what the source gives after
        # it; nil if nothing.
        def rest_of(buf, count)
          return nil if buf.nil? || buf.empty?

          parts = [buf.dup]
          n = buf.length
          while n < count && (more = @branch.sample(count - n)) && !more.empty?
            parts << more.dup
            n += more.length
          end
          parts.length == 1 ? parts[0] : parts[0].concatenate(*parts[1..])
        end

        # +buf+ where the source's next frames don't overwrite it: some voices may
        # still be at this block when one reads ahead (a lane group's first block
        # with a new voice in it).
        def own(buf)
          return buf if buf.frozen? && GraphNode::FrozenView.generation(buf) == 0 # (one that stays: a note's number)

          @slot = 1 - @slot
          mine = @bufs[@slot]
          mine = @bufs[@slot] = buf.class.zeros(buf.length) unless mine && mine.length == buf.length && mine.class == buf.class
          mine[true] = buf unless Kernels.copy_range(mine, 0, buf, 0, buf.length)
          @views.of(mine)
        end

        # What isn't in the block at hand: a part that reads ahead for its filter
        # (`.oversample`), or a buffer at a time (`.with_buffer`).
        def take_apart(at, count)
          keep if @past.nil?
          @asked_apart = KEPT_BLOCKS
          if at + count > @read
            @branch.owner_tee.keep_tail
            append(read(at + count - @read))
            @branch.read_on = @read - @frame
          end
          i = at - @past_from
          raise GraphNode::Tee::BranchBufferOverflow, "a voice reads frame #{at}, which isn't kept any more (from #{@past_from})" if i < 0

          stop = MB::M.min(i + count, @past_length)
          stop > i ? @past[i...stop].dup.freeze : nil
        end

        # True if a voice that read in the last block has some of it left.
        def behind?
          i = 0
          while i < @ports.length
            port = @ports[i]
            return true if port.next_frame < @frame && port.sized? && port.next_frame >= @base
            i += 1
          end
          false
        end

        # Keeps what is read from here on, the block at hand first.
        def keep
          @asked_apart = KEPT_BLOCKS
          @past = (@data || Numo::SFloat[]).class.zeros(KEEP * 2)
          @past_from = @data_from
          @past_length = 0
          put(@data) if @data
        end

        # The source's latest frames, +data+ (nil: it had none), after those kept.
        def append(data)
          return if data.nil?

          at = @read - data.length
          if at != @past_from + @past_length # (it was over, and came back)
            @past_from = at
            @past_length = 0
          end
          put(data)
        end

        def put(data)
          n = data.length
          if @past_length + n > @past.length
            kept = MB::M.min(KEEP, @past_length)
            was = @past
            @past = was.class.zeros(MB::M.max(KEEP * 2, kept + n * 2))
            @past[0...kept] = was[(@past_length - kept)...@past_length]
            @past_from += @past_length - kept
            @past_length = kept
          end
          @past = data.class.cast(@past) if data.is_a?(Numo::SComplex) && !@past.is_a?(Numo::SComplex)
          @past[@past_length...(@past_length + n)] = data
          @past_length += n
        end
      end

      # A voice's side: which nodes are its own, and its Ports.  (Of a Synth's Voice,
      # and of a drum's: Drums::Voice::Own.)
      module Reads
        # Its Ports (Inlets#place_ports), and those of them that its Notes nodes
        # read, which do so while it sleeps too ({ port => true }).
        attr_reader :ports, :ports_through

        # The voice (of another synth, or of a drum kit) that it is in, or nil.
        attr_reader :outer

        # Runs the block, in which nodes are made for this voice: as its block runs,
        # as its container takes it, as it is prepared or changed.  The one place
        # that says whose they are (GraphNode::Tee.building, for this thread).
        def building(&) = GraphNode::Tee.building(self, &)

        def open_port(port, through)
          @ports = [*@ports, port].freeze
          @ports_through[port] = true if through
          @boundary_cache = nil
        end

        def close_port(port)
          @ports = @ports.reject { |p| p.equal?(port) }.freeze
          @ports_through.delete(port)
          @boundary_cache = nil
        end

        # Its nodes are played no more.
        def close_ports = @ports.each { |p| p.inlet.ports.delete(p) }

        # True if node +n+ is behind one of its Ports.
        def outside?(n) = @ports.any? { |p| p.inlet.behind.key?(n.__id__) }

        # Something of its own has a reader outside it (`$e = v.amp_env` in its
        # block): it plays that on while it sleeps (Synth#boundary).  Told as the
        # reader is made (GraphNode::Tee#add_branch).
        def lend
          @lent = true
          @boundary_cache = nil
        end

        def lent? = @lent

        # True if +owner+ (Tee#owner) is this voice or one inside it.
        def made?(owner)
          owner = owner.outer while owner && !owner.equal?(self)
          !owner.nil?
        end

        # True if what +tee+ is of is this voice's own.  A node of its Notes is,
        # whoever asked for it first (a wire may); a controller, which all notes
        # follow, is not, but for a wire's, which the synth moves on (#followers).
        # A knob's reader finds its frame by itself, whoever made it.
        def own?(tee)
          node = tee.sources[:input]
          return true if node.is_a?(GraphNode::Knob::ByFrame)
          return made?(tee.owner) unless node.is_a?(Notes::Node) && !node.notes.equal?(@notes)

          node.notes.nil? ? !@followers.nil? && @followers.any? { |f| f.equal?(node) } : made?(tee.owner)
        end

        private

        # In +outer+, or in no voice; nothing is read yet.
        def owns_from(outer)
          @outer = outer
          @ports = [].freeze
          @ports_through = {}.compare_by_identity
          @lent = false
          @boundary_cache = nil
        end
      end

      # The Synth's side: which sources are outside its voices, and their Ports.
      module Inlets
        # The sources read once a block for all voices.
        attr_reader :inlets

        # Where in the block at hand what is read now is heard.
        attr_reader :heard_at

        private

        # Gives each of +voices+ (all there are, or new ones that join later: with
        # +coming+, an Array for the inlets they need) a Port to everything its nodes
        # read that isn't its own.  +graphs+ has each one's nodes, those that read
        # before what they read ({ voice => Array }), and gets them as they are then.
        # Returns the voices that play and made something that a new one reads too:
        # that is the synth's from then on (Growth#resettle).
        def place_ports(voices, graphs, coming: nil)
          @inlets.each(&:changed_behind)
          shared = shared_tees
          @upstream_of = {}.compare_by_identity
          owners = {}.compare_by_identity # (Tee => the voice whose own it is)
          several = {}.compare_by_identity # (Tee => true if another voice has it too)
          crossings = voices.to_h { |v| [v, crossings_in([*v.outputs, *graphs[v]], v, shared, owners, several)] }.compare_by_identity
          loop do
            behind = shared.keys.map { |tee| upstream_of(tee) }
            again = owners.select { |tee, _| !shared[tee] && (several[tee] || behind.any? { |up| up.key?(tee) }) }
            break if again.empty?

            again.each_key { |tee| shared[tee] = true }
            again.values.uniq(&:__id__).each { |v| crossings[v] = crossings_in([*v.outputs, *graphs[v]], v, shared, owners, several) }
          end
          crossings.each { |v, list|
            next if list.empty?

            cross(v, list, coming)
            graphs[v] = with_ports(graphs[v], list) || GraphNode.graphs(v.outputs, itself: false).uniq
          }
          return [] if coming.nil?

          makers = coming.filter_map { |i| i.tee.owner }
          @voice_list.select { |v| makers.any? { |o| v.made?(o) } }
        ensure
          @upstream_of = nil
        end

        # { Tee => true } of the sources that have an Inlet.
        def shared_tees = @inlets.to_h { |i| [i.tee, true] }.compare_by_identity

        # { node => true } of what +tee+ is made from.
        def upstream_of(tee)
          known = @upstream_of&.[](tee) and return known
          up = {}.compare_by_identity
          tee.graph(include_tees: true).each { |n| up[n] = true }
          @upstream_of[tee] = up if @upstream_of
          up
        end

        # [Tee branch, whether +voice+'s Notes nodes read it, the Tee to read] for
        # each place where +nodes+, of +voice+'s graph, read something outside it: a
        # source that wasn't made as it was built, or one of +shared+.  Notes whose own
        # each other one is in +owners+, and in +several+ those of another voice's.
        def crossings_in(nodes, voice, shared, owners = nil, several = nil)
          found = []
          through = nil
          nodes.each do |n|
            # (what a Glide's time reads is read by it while the voice sleeps)
            if n.is_a?(Notes::Node) && n.notes.equal?(voice.notes) && !n.sources.empty?
              n.graph(include_tees: true).each { |u| (through ||= {}.compare_by_identity)[u] = true }
            end
            next unless n.is_a?(GraphNode::Tee::Branch) && n.ear.nil? && !voice.outside?(n) # (behind a Port it has)

            tee = n.owner_tee
            source = tee.sources[:input]
            # (an `.oversample` in the voice reads by a port of its own, and what that
            # reads is outside)
            next if source.is_a?(GraphNode::Port) && (source.is_a?(Port) || !tee.way_out?)

            bus = bus_of(tee)
            own = bus.nil? && !shared[tee] && voice.own?(tee)
            unless own
              found << [n, false, bus || tee]
              several[tee] = true if several
              next
            end
            next if owners.nil?

            several[tee] = true if owners[tee] && !owners[tee].equal?(voice)
            owners[tee] ||= voice
          end
          return found if found.empty?

          # (a source outside has readers of its own)
          behind = found.map { |b, _, _| b.owner_tee }.uniq(&:__id__).map { |tee| upstream_of(tee) }
          found.reject! { |b, _, _| behind.any? { |up| up.key?(b) } }
          found.each { |c| c[1] = true if through.key?(c[0]) } if through
          found
        end

        # The nodes that +roots+ and what they read add to those +known+ (by id).
        def new_nodes(roots, known)
          seen = {}.compare_by_identity
          stack = roots.dup
          while (n = stack.pop)
            next if seen[n] || known.key?(n.__id__)

            seen[n] = true
            upstream(n) { |s| stack << s }
          end
          seen.keys
        end

        # +nodes+ with the Ports that +list+ (#crossings_in) got: each after what reads
        # it, and the synth's place at the source before that; nil where that doesn't
        # say all (a bus that another voice's node hears).
        def with_ports(nodes, list)
          ports = list.to_h { |b, _, _| [b, [b.owner_tee, b.owner_tee.sources[:input]]] }.compare_by_identity
          places = {}.compare_by_identity
          ports.each_value { |_, port| (places[port.inlet.tee] ||= {}.compare_by_identity)[port.branch] = true }
          had = {}.compare_by_identity
          nodes.each { |n| had[n] = true }
          out = []
          nodes.each { |n|
            out.concat(places.delete(n).keys.reject { |b| had[b] }) if places[n]
            out << n
            out.concat(ports[n]) if ports[n]
          }
          out if places.empty? && ports.each_key.all? { |b| had[b] }
        end

        # The Tee by which the synth hears the bus or track that +tee+ is of
        # (`bus(:k)`), or nil if it is of something else.  A bus is no voice's,
        # wherever it is written: `bus(:k)` in the voice block makes a node for each
        # voice, and those of voices that joined later were bound to no Session.
        def bus_of(tee)
          tap = tee.sources[:input]
          return nil unless tap.is_a?(GraphNode::BusTap::Channel)

          @bus_lock.synchronize { @buses[tap.heard] ||= tee }
        end

        # { Tee => Port#lead } of what +node+ of +voice+ reads through Ports.
        def leads_of(voice, node)
          return nil if voice.nil? || voice.ports.none? { |p| p.lead > 0 }

          found = nil
          seen = {}.compare_by_identity
          stack = [node]
          while (n = stack.pop)
            next if seen[n]

            seen[n] = true
            if n.is_a?(Port)
              (found ||= {}.compare_by_identity)[n.inlet.tee] = MB::M.max(found&.[](n.inlet.tee) || 0, n.lead)
            else
              upstream(n) { |s| stack << s }
            end
          end
          found
        end

        # Has +voice+ read +list+ (#crossings_in) through Ports; +leads+ (#leads_of)
        # are of what it takes the place of.
        def cross(voice, list, coming = nil, leads: nil)
          list.each do |branch, through, tee|
            port = open_port(voice, branch, tee, through, coming, leads)
            branch.move_to(port.outlet)
            port.sizes_changed
          end
        end

        def open_port(voice, branch, tee, through, coming, leads)
          inlet = @inlets.find { |i| i.tee.equal?(tee) }
          inlet = nil if inlet && coming && !inlet.claim
          inlet ||= coming&.find { |i| i.tee.equal?(tee) }&.tap(&:claim)
          if inlet.nil?
            inlet = GraphNode::Tee.building(@outer) { Inlet.new(tee, self, (branch if branch.owner_tee.equal?(tee))) }
            if coming then coming << inlet.tap(&:claim)
            else @inlets = [*@inlets, inlet].freeze
            end
          end
          # (where what it takes the place of was, before a filter; one that an
          # `.oversample` made for itself has read ahead already)
          port = Port.new(inlet, voice, branch.port ? branch.port.ahead : leads&.[](tee) || 0)
          inlet.ports << port unless coming
          voice.open_port(port, through)
          port
        end

        # Voice +voice+, built aside with inlets +coming+, joins: it reads from the
        # next block on.
        def join_ports(voice)
          voice.ports.each { |p|
            @inlets = [*@inlets, p.inlet].freeze unless @inlets.include?(p.inlet)
            p.inlet.ports << p
            p.start
            p.inlet.unclaim
          }
        end

        # The block's +count+ frames of every source; +passed+: the one voice sleeps
        # through them (Inlet#pass).
        def read_inlets(count, passed: false)
          list = @inlets
          @ports_rest = true
          i = 0
          while (inlet = list[i])
            if inlet.ports.empty? && inlet.close_idle then @inlets = (@inlets - [inlet]).freeze
            elsif passed then inlet.pass(count)
            else inlet.begin_block(count)
            end
            @ports_rest &&= inlet.rests?
            i += 1
          end
        end
      end
    end
  end
end

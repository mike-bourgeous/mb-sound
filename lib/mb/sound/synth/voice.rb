module MB
  module Sound
    class Synth
      # Everything a Synth keeps for one of its voices (active or spare): its
      # stream of notes, its graph, its plan, and how it sleeps.  The Synth
      # has them in the order of the allocator's lanes (Synth#voice_list),
      # and only the Synth and what carries it over (Session::Carry) write
      # to them.
      #
      # This was 41 Arrays by lane number, so a voice could join or leave a
      # playing Synth only by changing every one of them (voices-in-place-1).
      # What the Synth keeps by node (which are in a voice, which branches
      # were made with them) is still its own.
      #
      # The allocator's half, which note a voice has, is its LaneState
      # (MIDI::Allocator#lane_state).
      class Voice
        # Its MIDI::Allocator::Lane, and its place among the voices.
        attr_reader :lane, :index

        # Moves it to place +i+ (others joined or left: Growth).
        def index=(i)
          @index = @lane.index = i
        end

        # Its Notes, and the nodes the voice block gave as its outputs: as
        # given (+roots+, until the Synth is prepared), and as the Synth
        # reads them.
        attr_accessor :notes, :roots, :outputs

        # Set by Synth#prepare_lanes: every node of its graph, the sub-lanes
        # in it, and its Plan::Installation (nil without one).
        attr_accessor :graph, :parts, :plan

        # Its Session::Container::Voice, if it holds anything (Synth#voice).
        attr_accessor :container

        # True if its block built it another way than the first voice, so its
        # typed numbers stay the code's: only knobs the code names turn them
        # (Session::Container#adopt_lane).
        attr_accessor :uneven

        # Whether its block made values from how many voices there are, and how
        # many it was built as one of (Growth).
        attr_accessor :spread, :built_for

        # The Tee branches made with it (Tee.collect_branches), where it joined
        # later.
        attr_accessor :made

        # True once another plays in its place (its values were spread over
        # another count): it only rings out.
        attr_accessor :retired

        # Its level and whether it is quiet, as last measured
        # (Synth#measure_lane), where its stream was then (exact lanes), and
        # each channel's range over the grid cell so far (+cell_fresh+: none).
        attr_accessor :peak, :quiet, :quiet_pos, :cell_lo, :cell_hi, :cell_fresh

        # True once its graph has ended.
        attr_accessor :done

        # Idle skipping (Synth#setup_idle_skipping): whether it may be
        # skipped, by its nodes (+skippable_base+) and as its plans group it
        # (+skippable+); whether it is, since which generation of its stream;
        # its run of silent cells; the frames it slept that its random
        # streams have to catch up.
        attr_accessor :skippable_base, :skippable, :skipping, :skip_generation, :run, :slept

        # The nodes asked before it sleeps (+idle_ending+: as its volume
        # envelope has ended), and those that catch up as it wakes
        # (+catch_base+; +catch_ups+ leaves out what others keep running).
        attr_accessor :idle_nodes, :idle_ending, :catch_base, :catch_ups

        # What it still reads while skipped ([its Notes nodes, Tee branches,
        # knob readers]), the list found from that (Synth#boundary), and the
        # node its place in the stream is read from.
        attr_accessor :boundary, :boundary_cache, :clock

        # By node id: every node it has or had, those its Notes nodes read,
        # and those it doesn't read any more; and the nodes that came
        # (Synth#rewire_lane).
        attr_accessor :node_ids, :through, :unread, :added

        # Its Ports (Synth#place_ports), and those of them that its Notes nodes
        # read, which do so while it sleeps too ({ port => true }).
        attr_reader :ports, :ports_through

        # The nodes that follow it (Synth#follow_lane; nil for none), the
        # frame they were last moved at.
        attr_accessor :followers, :followed

        # The frame it rests from (Synth#rest_lanes; nil while it doesn't),
        # the nodes asked before it does, and whether its graph never ends
        # (nil: not looked at yet).
        attr_accessor :resting, :rest_checks, :endless

        # Arrays used again for every block: its channel buffers, those of a
        # piece, those joined from pieces around a grid point
        # (+joined_bufs+) or where it sleeps or wakes (+piece_bufs+).
        attr_reader :bufs, :got, :joined_bufs, :piece_bufs

        # +outer+ is the voice (of another synth) it is in, or nil.
        def initialize(lane, outer = nil)
          @lane = lane
          @outer = outer
          @ports = [].freeze
          @ports_through = {}.compare_by_identity
          @lent = false
          @index = lane.index
          @notes = @roots = @outputs = nil
          @graph = @parts = @plan = nil
          @container = nil
          @uneven = @spread = false
          @built_for = @made = nil
          @peak = 0.0
          @quiet = true
          @quiet_pos = nil
          @cell_lo = []
          @cell_hi = []
          @cell_fresh = true
          @done = false
          @skippable_base = @skippable = @skipping = false
          @skip_generation = nil
          @run = nil
          @slept = 0
          @idle_nodes = @idle_ending = @catch_base = @catch_ups = nil
          @boundary = @boundary_cache = @clock = nil
          @node_ids = @through = @unread = @added = nil
          @followers = nil
          @followed = 0
          @resting = @rest_checks = @endless = nil
          @bufs = []
          @got = []
          @joined_bufs = []
          @piece_bufs = []
        end

        # The voice of another synth that it is in, or nil.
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

        # (its graph and plan printed whole are a million characters)
        def inspect = "#<#{self.class} #{@index}#{' asleep' if @skipping}#{' ended' if @done}, #{@graph&.length || 'no'} nodes>"

        # Its graph has ended: silent from now on.
        def ended!
          @done = @quiet = true
          @peak = 0.0
        end

        # Its graph is about to change: forgets what was found from it.
        def release
          @graph = @plan = @endless = @rest_checks = nil
        end

        # True if its output since the last grid point (Synth#cells?) is
        # quiet, so its Notes don't count it quiet by a record made before
        # it played.
        def cell_quiet?
          @cell_fresh || cell_swing <= QUIET
        end

        # Half the widest channel's range in the grid cell.
        def cell_swing
          swing = 0.0
          c = 0
          while c < @cell_lo.length
            sw = (@cell_hi[c] - @cell_lo[c]) * 0.5
            swing = sw if sw > swing
            c += 1
          end
          swing
        end

        # True if it stayed within QUIET of zero in the last recorded grid
        # cell (not settled at an offset).
        def silent_cell?
          c = 0
          while c < @cell_hi.length
            return false if @cell_hi[c] > QUIET || @cell_lo[c] < -QUIET
            c += 1
          end
          true
        end

        # Goes on for voice +old+ of the Synth this one's replaces
        # (Session::Carry.carry_synth), +shift+ seconds later in its stream:
        # what was measured, and its sleep (a voice asleep stays so) where
        # both Synths are prepared.  Its nodes' states go over by themselves.
        def take_over(old, shift)
          @peak = old.peak
          @quiet = old.quiet
          @quiet_pos = old.quiet_pos && old.quiet_pos - shift
          @cell_lo = old.cell_lo.dup
          @cell_hi = old.cell_hi.dup
          @cell_fresh = old.cell_fresh
          @done = old.done
          return unless @run && old.run

          @skipping = old.skipping
          @run = old.run.dup
        end
      end
    end
  end
end

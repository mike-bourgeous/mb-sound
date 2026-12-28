module MB
  module Sound
    class Notes
      # An Envelope made through a Notes instance (Notes#env, #amp_env,
      # #fm_env, #filter_env): its gate, trigger, velocity, and choke inputs
      # come from the Notes, it registers with the Notes for Notes#idle?,
      # and with #gm (on by default) its attack, decay, and release times
      # are multiplied by the GM2 sound controllers CC 73 (Notes#attack_time),
      # CC 75 (#decay_time), and CC 72 (#release_time): x1/8 at 0, x1 at 64,
      # x8 at 127, exponentially, read through nodes so knobs act at once.
      #
      # Times given as numbers or lengths in seconds are scaled as they are;
      # musical lengths (Durations) and sample counts are converted to
      # seconds when set, so with #gm they no longer follow the tempo.  Times
      # given as nodes are multiplied by the factor nodes.
      #
      # Multi-segment envelopes (see Envelope.segments) scale each segment
      # by its role (Envelope.segment_role): the first segment by the attack
      # time, the rest before the release by the decay time, and the
      # release segments by the release time.
      #
      # In a mono voice it says itself how a note meets the last (#legato,
      # #retrigger; MIDI::Touching), and its own inputs (+:strikes+, an
      # EnvelopeInputs) do it (Strikes).
      class NoteEnvelope < MB::Sound::Envelope
        include MeetSettings

        # The Notes method for each segment role's GM2 time controller.
        GM_TIMES = { attack: :attack_time, decay: :decay_time, release: :release_time }.freeze

        # The Notes instance this envelope belongs to.
        attr_reader :notes

        # Takes the Envelope options, plus the +:notes+ it belongs to and
        # whether +:gm+ scaling is on (see the class description).
        # +:strikes+ is the EnvelopeInputs that makes its trigger; without
        # one, it strikes at every note, as a plain Envelope does.
        def initialize(notes:, gm: true, strikes: nil, **options)
          @notes = notes
          @strikes = strikes
          start = notes.note_stream.reader
          @time = start.cursor # stream time of the next buffer (see #sample)
          start.close
          @gm = false
          @frames = 0
          @base_times = {}
          @gm_nodes = {}
          @gm_factors = {} # (the controllers that scale them, by segment: #gm_factor)
          @start_time = nil
          @idle_at_start = nil
          @grid_buf = nil
          @plan_note_stream = nil
          @amp = false
          super(**options)
          strikes&.envelope = self
          gm(gm)
        end

        # True if its own inputs say how notes meet (see the class
        # description).
        def strikes? = !@strikes.nil?

        # Marks it as made by Notes#amp_env, which makes a voice's volume.
        def amp! = @amp = true
        def amp? = @amp

        # True for one that moves a pitch or a cutoff, not a level.
        def bends? = !@octaves.nil? || @hold_last

        # The attack (seconds) up to which a struck note starts from where the
        # envelope is, if nothing says from how far down.
        QUICK_ATTACK = 0.010

        # How far down a note struck while the last still sounds starts, 0 to
        # 1: as #retrigger says, else the voice (Synth's +retrigger:+), else in
        # a mono voice by the attack: 1 - QUICK_ATTACK / attack.
        def strike_depth(as_code: false)
          r = @retrigger.nil? ? @notes.part_retrigger : @retrigger
          return r == :add ? 0.0 : r unless r.nil?
          return 0.0 unless @notes.mono_voice?
          a = seconds_now(@names[0], as_code: as_code)
          a && a > QUICK_ATTACK ? 1.0 - QUICK_ATTACK / a : 0.0
        end

        # True if it goes on through a legato note, whatever its shape: unless
        # #legato says otherwise, or for one that doesn't say, the voice
        # (Synth's +legato:+).  One that adds its strikes (+retrigger: :add+:
        # a struck thing, as a Synth's :add, :string, and :ring make all of
        # its envelopes) strikes at every note, joined or not, unless
        # something says `legato: true` (the maintainer, 2026-12-27).
        def goes_on?
          return @legato unless @legato.nil?
          @retrigger == :add && @notes.mono_voice? ? @notes.part_legato == true : @notes.part_legato != false
        end

        # The seconds from a strike to silence while the key stays down.
        def struck_seconds
          dies_away? ? seconds_of(@names[0...@release_node]) : Float::INFINITY
        end

        # The seconds from the key's release to silence, at release velocity
        # +lift+.
        def release_seconds(lift = nil)
          return Float::INFINITY if @hold_last
          s = seconds_of(@names[@release_node..])
          @lift && lift ? s * self.class.lift_scale(lift.to_f) : s
        end

        # Each segment's time as given, before GM2 time scaling (x1 without
        # its controllers): name => time.
        attr_reader :base_times

        # Turns GM2 time scaling on or off (see the class description).
        # Returns self.
        def gm(enabled = true)
          enabled = !!enabled
          return self if enabled == @gm

          @gm = enabled
          names.each { |seg| set_time(seg, @base_times[seg]) }
          self
        end

        # Returns +count+ samples, or a short buffer (then nil) where the
        # graph ends: at the first point of Notes::Node::END_GRID (every 800
        # samples of the envelope's own output, from its first sample) after
        # the Notes' stream has ended (a non-looping clip or a MIDI file has
        # played its last event) where every envelope of the Notes is idle
        # and the Notes' output is quiet (see Notes#grid_idle; Notes#quiet?
        # is a Synth lane's output under -90 dB), so e.g. `noise * clip.env`
        # ends with its clip like the Notes gate does, while an envelope
        # into a resonant filter lets the filter ring out.  Envelopes on
        # looping or live streams never end.  Waiting for every envelope
        # (not just this one) keeps a short envelope (e.g. Notes#cutoff's
        # filt_env) from ending a voice while a longer one (the amp_env) is
        # still releasing.
        #
        # Buffers crossing a grid point after the stream's last event render
        # in pieces split there, so each envelope knows its state on the
        # point and records it (the last envelope to reach a point in a
        # buffer decides; envelopes rendered before it in that buffer return
        # full buffers, which arithmetic cuts at the decider's short one, and
        # nil from their next buffer on).  The graph so ends on the same
        # sample at any buffer size, where 800-sample buffers ended it before
        # (fixes-13, 2026-10-14; before, it ended at the first buffer start
        # where every envelope was idle, so a resonant filter after
        # `saw * env` was cut -77 to -99 dB down, 0..799 samples earlier, at
        # other buffer sizes).
        #
        # The end is judged from stream time counted by the envelope and the
        # time of the stream's last event (MIDI::Stream#music_end), so it
        # doesn't depend on which other nodes of the stream exist or have
        # been sampled first in this buffer (Notes#ended? waits for every
        # reader of the stream, and skipped Synth lanes don't sample their
        # envelopes).
        def sample(count)
          count = count.round
          return lane_sample(count) unless @notes.envelope_grid?

          stream = @notes.note_stream
          e = @notes.grid_end_frame
          return nil if e && e <= @frames

          @start_time = @time
          @idle_at_start = idle?
          start = @frames
          @time = stream.advance(@time, count, @sample_rate)
          @frames += count
          cut = e && e < @frames ? e - start : nil
          last = stream.music_end
          return super if cut.nil? && (last.nil? || last >= @time)

          grid_sample(count, start, stream, last, cut)
        end

        # The frames this envelope has rendered (fused or not; see
        # Notes#grid_idle).
        def grid_frames
          @frames
        end

        # True if this envelope was sounding (not #idle?) at stream time
        # +time+, the start of a buffer, whether or not it has rendered that
        # buffer yet: its state before the buffer that starts at +time+ if
        # it has (kept from before rendering it), else its current state.
        # Notes::KeyTrigger asks this to tell re-strikes of a sounding
        # voice from fresh notes regardless of which node of the graph is
        # sampled first (see Notes#adding_at?).  An envelope that lags
        # behind +time+ (e.g. in a skipped Synth lane) is idle, so it gives
        # its current state too.
        def sounding_at?(time)
          if @start_time && @start_time <= time && time < @time
            !@idle_at_start
          else
            !idle?
          end
        end

        # Moves this envelope's stream time and frame count +count+ samples
        # on without rendering (the same bookkeeping as rendering an idle
        # buffer), for a Synth sub-lane that sleeps while the envelope is
        # idle (see GraphNode::SubLane).  Returns self.
        def advance(count)
          count = count.round
          @start_time = @time
          @idle_at_start = idle?
          @time = plan_note_stream.advance(@time, count, @sample_rate)
          @frames += count
          self
        end

        # See Node#arrive: it rests while its graph does.
        def arrive(now, shared)
          if @frames == 0 then @time = now if @time < now
          else
            behind = now - @time
            advance((behind * @sample_rate.to_r).floor) if behind > (shared ? 0 : MIDI::Source::AHEAD)
          end
          self
        end

        # #advance by +count+ samples, but not past stream time +now+ (see
        # Node#pass_over).
        def pass_over(count, now)
          ahead = ((now - @time) * @sample_rate.to_r).floor
          count = ahead if ahead < count
          advance(count) if count > 0
          self
        end

        # True if the stream's last event was before the start of the next
        # buffer (never for looping and live streams).
        def stream_over?
          last = @notes.note_stream.music_end
          !last.nil? && last < @time
        end

        # True if GM2 time scaling is on (see #gm).
        def gm?
          @gm
        end

        # The segment times as given (a Hash of segment name to time; the
        # attack, decay, and release for ADSR envelopes), before GM2
        # scaling.
        def base_times
          @base_times.dup
        end

        # Sets segment +name+'s time (see Envelope#set_time), scaled by its
        # GM2 time controller if #gm is on.
        def set_time(name, time)
          name = segment_name(name)
          super(name, gm_time(name, time))
        end

        # The shortest segment +name+ can be in samples (see
        # Envelope#busy_through?): a GM2-scaled fixed time at its
        # controller's shortest factor (x1/8; Notes::GM_CONTROLS), else as
        # Envelope says.
        def min_segment_samples(name)
          gm = @gm_nodes[name]
          return super unless gm.is_a?(GmTime)

          role = self.class.segment_role(names.index(name), release_node)
          gm.time * Notes::GM_CONTROLS.fetch(GM_TIMES.fetch(role)).range.begin * @sample_rate
        end

        # (scaled by GM2: at its controller's shortest factor)
        def resting_time(name)
          t = super
          return t unless t && @gm
          t * Notes::GM_CONTROLS.fetch(GM_TIMES.fetch(self.class.segment_role(names.index(name), release_node))).range.begin
        end

        private

        def held_by_gate? = @strikes.nil? && super

        def from_zero? = @strikes.nil? && super

        # True if a held note falls silent by itself.
        def dies_away?
          return false if @loop_node || @hold_last
          level = @levels[@names[@release_node - 1]]
          level = knob_value(GraphNode::Declared.knob_of(level)) if level.respond_to?(:sample)
          level == 0
        end

        # Segment +name+'s time as it is now, in seconds, or nil where that
        # can't be told (a time worked out from an LFO).
        # +as_code+: as the code has it, before any turn of its knob.
        def seconds_now(name, as_code: false)
          t = @times[name]
          return t.constant_samples(@sample_rate) / @sample_rate unless t.node?

          given = unmoved(@base_times.fetch(name, t.length))
          k = GraphNode::Declared.knob_of(given) || GraphNode::Declared.knob_of(t.node)
          return Length.seconds(given, sample_rate: @sample_rate).to_f if k.nil? && (given.is_a?(Numeric) || (given.is_a?(Length) && given.fixed?))
          # (a number that a script's `param` or a document holds in a node)
          if k.nil?
            n = GraphNode.climb_tee_tree(given.respond_to?(:sample) ? given : t.node)
            return n.is_a?(GraphNode::Constant) ? n.constant.to_f / (t.unit == :samples ? @sample_rate : 1) : nil
          end
          v = knob_value(k, as_code)
          return nil unless v.is_a?(Numeric)
          k.spec.param&.type == :duration ? Sequence.current_transport.seconds_of(v).to_f : v.to_f
        end

        # What the wire (`around`) on time +node+ moves it from, where it moves it
        # by nothing now; else +node+.
        def unmoved(node)
          map = node.respond_to?(:sample) ? GraphNode.climb_tee_tree(node) : nil
          return node unless map.is_a?(GraphNode::MapNode)
          amount = map.amount
          amount = knob_value(GraphNode::Declared.knob_of(amount)) if amount.respond_to?(:sample)
          amount.respond_to?(:zero?) && amount.zero? ? unmoved(map.base) : node
        end

        # Knob +k+'s value now, or the one the code gave it (while a line
        # typed again is built, the number that is about to land).
        def knob_value(k, as_code = false)
          return nil unless k
          d = k.cell&.then { |c| c.next_written.nil? ? c.defined : c.next_written } if as_code
          d.is_a?(Numeric) ? d : k.latest_value
        end

        # What the GM2 controller of segment +name+ multiplies its time by now.
        def gm_factor(name)
          node = @gm_factors[name] if @gm
          node.respond_to?(:value) ? node.value : 1
        end

        # The seconds segments +names+ take in all (for good, where one can't
        # be told: a wave then doesn't take the voice for silent).
        def seconds_of(names) = names.sum { |n| (s = seconds_now(n)) ? s * gm_factor(n) : Float::INFINITY }

        # (their knobs are a mono voice's, and those of what the code said)
        def shown_retrigger
          return super if @strikes.nil?
          strike_depth(as_code: true).to_f
        end

        def shown_legato = @strikes.nil? ? super : goes_on?

        # The time as the patch gave it, before GM2 scaling (see
        # Envelope::Preview).
        def preview_time_source(name)
          @gm && @base_times.key?(name) ? @base_times[name] : super
        end

        # #sample in a Synth lane (Notes#envelope_grid? is false), which
        # doesn't end: the Synth does (see Node#finished?).  In a lane that
        # doesn't rest (Notes#rests?), nil once the stream ended before this
        # buffer, every envelope of the Notes is idle, and the lane is quiet.
        def lane_sample(count)
          return nil if !@notes.rests? && idle? && stream_over? && @notes.envelopes_idle? && @notes.quiet?

          @start_time = @time
          @idle_at_start = idle?
          @time = @notes.note_stream.advance(@time, count, @sample_rate)
          @frames += count
          run(count)
        end

        # #sample for a buffer from frame +start+ that may hold the graph's
        # end: rendered in pieces split at the END_GRID points after the
        # stream's last event (+last+), recording this envelope's idle state
        # on each (see Notes#grid_idle), and cut where the graph ends (or at
        # +cut+, where another envelope ended it).
        def grid_sample(count, start, stream, last, cut)
          @grid_buf = Numo::SFloat.zeros(count) if @grid_buf.nil? || @grid_buf.length != count
          out = @grid_buf
          grid = Notes::Node::END_GRID
          limit = cut || count
          g = (start / grid + 1) * grid
          o = 0
          while o < limit
            stop = MB::M.min(g - start, limit)
            piece = run(stop - o)
            return o == 0 ? nil : out[0...o] if piece.nil?

            out[o...(o + piece.length)] = piece
            return out[0...(o + piece.length)] if piece.length < stop - o

            o = stop
            next unless o == g - start

            if !last.nil? && last < stream.advance(@start_time, o, @sample_rate) && idle? && @notes.grid_idle(self, g)
              return out[0...o]
            end
            g += grid
          end

          o < count ? out[0...o] : out
        end

        # Records +time+ as the base time of +segment+ and returns it scaled
        # if #gm is on.  Lets go of the scaling node made for the previous
        # time, if any.
        def gm_time(segment, time)
          @base_times[segment] = time
          drop_gm_node(segment)
          return time unless @gm

          # A zero time scaled is zero for any (finite) GM factor: no node,
          # so the planner has no 0 * x to fold (2026-10-10)
          return time if time.is_a?(Numeric) && time == 0
          return time if time.is_a?(Length) && !(time.respond_to?(:node) && time.node) &&
            Length.seconds(time, sample_rate: @sample_rate).to_f == 0

          role = self.class.segment_role(names.index(segment), release_node)
          # (made at the controller's rate, then read at this envelope's:
          # they differ in a live change inside `.oversample`.  A product
          # sets what it reads to its first input's rate, and so moved the
          # controller, for all that read it, to the time's)
          factor = @notes.public_send(GM_TIMES.fetch(role))
          rate = factor.sample_rate
          node = case time
                 when Numeric
                   GmTime.new(factor, time.to_f, sample_rate: rate)
                 when Length
                   return time if time.respond_to?(:node) && time.node # node lengths stay unscaled
                   GmTime.new(factor, Length.seconds(time, sample_rate: @sample_rate).to_f, sample_rate: rate)
                 else
                   return time unless time.respond_to?(:sample)
                   GraphNode::Port.at_rate(time, rate, self) * factor
                 end

          @gm_factors[segment] = GraphNode.climb_tee_tree(factor)
          @gm_nodes[segment] = GraphNode::Port.at_rate(node, @sample_rate, self)
          node
        end

        # Reads GM-scaled fixed times through GmTime#length_samples (a
        # number while the controller holds still) with Kernels.notes_fast?.
        def read_length(key, source, count)
          gm = @gm_nodes[key]
          return super unless gm.is_a?(GmTime) && Kernels.notes_fast?
          fit(key, gm.length_samples(count, @sample_rate), count)
        end

        # Destroys the Tee branches of a scaling node that is no longer used
        # (see #gm_time), so the shared controller's Tee stops feeding it.
        def drop_gm_node(segment)
          @gm_factors.delete(segment)
          node = @gm_nodes.delete(segment)
          return unless node

          node.sources.each_value do |src|
            src.destroy if src.is_a?(GraphNode::Tee::Branch)
          end
        end

        # A fixed time in seconds scaled by a GM2 time controller (see
        # NoteEnvelope#gm): the controller's buffer times the time, in
        # single precision like a Multiplier.  NoteEnvelope reads it through
        # #length_samples, which gives the length in samples as one number
        # (computed once per controller value) when the controller's buffer
        # is constant, skipping a buffer multiply per segment per buffer.
        class GmTime
          include GraphNode
          include GraphNode::SampleRateHelper
          node_traits memory: :none

          # The controller node (a sampler branch).
          attr_reader :factor

          # The time in seconds before scaling.
          attr_reader :time

          def initialize(factor, time, sample_rate: 48000)
            @factor = factor.get_sampler
            @time = time.to_f
            @sample_rate = sample_rate.to_f
            @buf = nil
            @node_type_name = 'GM time'
          end

          # Returns +count+ samples of the scaled time in seconds, or nil if
          # the controller ended.
          def sample(count)
            f = @factor.sample(count)
            return nil if f.nil?

            @buf = Numo::SFloat.zeros(f.length) if @buf.nil? || @buf.length != f.length
            scale(@buf, f)
          end

          # Returns the scaled time in samples at +sample_rate+ for the next
          # +count+ samples: a Float when the controller's buffer is
          # constant, else an SFloat (the same values #sample gives, times
          # the rate in single precision, as Length::Source#samples
          # computes), or nil if the controller ended.
          def length_samples(count, sample_rate)
            f = @factor.sample(count)
            return nil if f.nil?

            # The same frozen buffer as last time with the same generation
            # (e.g. a Notes controller's constant buffer passed through a
            # Tee; see GraphNode::FrozenView) holds the same values
            key = (@steady_buf ||= GraphNode::FrozenView::Key.new)
            return @steady_samples if sample_rate == @steady_rate && key.match?(f)
            key.clear

            if f.length == count && (v = f[0]) == f.max && v == f.min
              if v != @steady_factor || sample_rate != @steady_rate
                @steady_factor = v
                @steady_rate = sample_rate
                @steady_samples = (scale(Numo::SFloat.zeros(1), Numo::SFloat[v]) * sample_rate)[0]
              end
              key.set(f)
              return @steady_samples
            end

            @buf = Numo::SFloat.zeros(f.length) if @buf.nil? || @buf.length != f.length
            scale(@buf, f) * sample_rate
          end

          def sources
            { factor: @factor }
          end

          def to_s
            "GM time #{MB::M.sigfigs(@time, 4)} s"
          end

          private

          # Fills +buf+ with the time times +f+ (Multiplier's operations).
          def scale(buf, f)
            buf.fill(@time)
            buf.inplace * f
            buf.not_inplace!
          end
        end
      end
    end
  end
end

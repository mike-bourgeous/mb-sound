module MB
  module Sound
    module UI
      # The slow, structural part of what panes show (tracks, scenes, queued
      # changes, the form, knob ranges), gathered a few times a second on
      # the painter thread by Poll from public APIs that never take the
      # render lock.  Frozen plain data.
      Slow = Data.define(:tracks, :scenes, :scene, :queued, :recording, :armed, :form, :knob_specs, :buses, :routes, :landed, :clips, :midi,
                         :matrix, :racks, :clocks, :inspector, :render_source, :cue_heard, :stopped, :build_knobs, :knob_users, :editor,
                         :inner_knobs, :keys, :keys_to) do
        # (The fields ux-1 r3 added default to empty: +buses+ BusInfos,
        # +routes+ (player => { to:, send: { bus => level } }), +landed+
        # LandedInfos (newest last), +clips+ ClipInfos, +midi+ a MidiInfo;
        # UI round 4: +matrix+ a MatrixInfo (or nil), +racks+ Rack::RackInfos;
        # time-automation: +clocks+ ClockInfos; sound-design-ui-1: +inspector+
        # an Inspect::InspectInfo while a pane needs :inspect, else nil;
        # sound-design-ui-2: +render_source+ the inspected track's
        # PatchRender::Source while a pane needs :render, else nil;
        # ui-scaffold-1: +cue_heard+ Session#cue_heard?, where auditions play;
        # knobs-pane-keys-1: +stopped+ the names Session#resume can bring
        # back (Session#stopped), +build_knobs+ the knobs patches read while
        # building (Arrangement::BuildKnobs: a turn rebuilds, so keys turn
        # them a step a press, never a held sweep); tracks-enter-1:
        # +knob_users+ { player name => [knob names] } the knobs each
        # player's graph reads (Session#knob_readers) with the build knobs
        # each track's patch read; clip-editor-1: +editor+ an EditorInfo
        # while a pane needs :edit, else nil; live knobs M3b: +inner_knobs+
        # the names of the tracks' inner numbers, cells, which the knobs
        # pane leaves out at its first zoom; device model: +keys+ which
        # keyboard `design` moved and where, "KRONOS>bass" (or nil), and
        # +keys_to+ the tracks what is played is captured into: the armed
        # ones, or the one `design` has the keys on)
        def initialize(tracks:, scenes:, scene:, queued:, recording:, armed:, form:, knob_specs:, buses: [].freeze, routes: {}.freeze,
                       landed: [].freeze, clips: [].freeze, midi: nil, matrix: nil, racks: [].freeze, clocks: [].freeze, inspector: nil, render_source: nil,
                       cue_heard: false, stopped: [].freeze, build_knobs: [].freeze, knob_users: {}.freeze, editor: nil, inner_knobs: Set.new.freeze, keys: nil, keys_to: armed)
          super
        end

        def self.empty
          @empty ||= new(tracks: [].freeze, scenes: [].freeze, scene: nil, queued: [].freeze, recording: [].freeze, armed: [].freeze, form: nil, knob_specs: {}.freeze)
        end
      end

      # The clip editor's track (clip-editor-1; Poll, while a pane needs
      # :edit): +track+ (its name, or nil), +clip+ (the Clip or Kit the
      # track plays next: its clip queued last, else playing; immutable,
      # read by the editor's model), +name+ (the clip's name or slot
      # label), +error+ (why there is nothing to edit, or nil).  (Whether
      # the track plays: Snapshot#lane_state; Poll never takes the render
      # lock.)
      EditorInfo = Data.define(:track, :clip, :name, :error) do
        def initialize(track:, clip: nil, name: nil, error: nil)
          super
        end
      end

      # A Session clock (time-automation): +name+, +what+ in words ("31.1 s
      # period"), its +unit+ (:cycles or :whole_notes), and where it is
      # when polled: +count+ (whole cycles or bars from the start, from 1)
      # and +phase+ (0...1 of the cycle or bar).
      ClockInfo = Data.define(:name, :what, :unit, :count, :phase) do
        # "tide 31.1 s period 4+0.42"
        def to_s = "#{name} #{what} #{count}+#{format('%.2f', phase)}"
      end

      # A bus (Session#bus_info): +name+, where it goes (+to+), its chain's
      # +description+, +asleep+, +muted+, the players sending a level into
      # it (+sends+) and routed to it (+sources+, `to:`).  A send and a
      # `to:` are the same thing at two depths: a level into the bus, or
      # all of the player.
      BusInfo = Data.define(:name, :to, :description, :asleep, :muted, :sends, :sources) do
        def initialize(name:, to:, description:, asleep:, muted:, sends: [].freeze, sources: [].freeze)
          super
        end
      end

      # A change that landed (the journal): +seq+, +kind+, +subject+, where
      # it landed (+lands+, bar:beat text; +pos+ whole notes), and +at+ (the
      # clock when the poll heard it land; nil for changes from before the
      # UI started).
      LandedInfo = Data.define(:seq, :kind, :subject, :lands, :pos, :at)

      # A clip the set uses: +name+, +kind+ (seq, clip, kit, grid), +bars+
      # (its length), +pattern+ (a one-line picture of its onsets), +used+
      # (where: track names and scene names).  UI round 4 (the clip
      # matrix and detail pane): +key+ (a stable display key: the name, or
      # "bass#3" for an unnamed clip in slot 3 of track :bass), +loop+,
      # +length+ (whole notes), +events+ (NoteInfos), +ruby+ (its to_ruby
      # text, or nil), +range+ (lowest..highest note, or nil).  ux-r4b:
      # +history+ (a `tweak` version's lineage: the clip its tweaks started
      # from, then each transform as tweak takes it, e.g. ["bass_a",
      # "transpose: 2", ":reverse"]; empty for other clips).
      ClipInfo = Data.define(:name, :kind, :bars, :pattern, :used, :key, :loop, :length, :events, :ruby, :range, :history) do
        def initialize(name:, kind:, bars:, pattern:, used:, key: nil, loop: false, length: 0r, events: [].freeze, ruby: nil, range: nil, history: [].freeze)
          super
        end
      end

      # A note of a clip (ClipInfo#events), in whole notes: +start+,
      # +length+, +note+ (a MIDI note number, or nil), +velocity+ (0..1),
      # +row+ (a kit row's name, or nil), +marks+ (Symbols: :accent,
      # :slide, :flam, :fill, :pitch).
      NoteInfo = Data.define(:start, :length, :note, :velocity, :row, :marks)

      # The clip matrix (Poll): +tracks+ (LaneInfos) and +scenes+
      # (SceneInfos).
      MatrixInfo = Data.define(:tracks, :scenes)

      # A track in the clip matrix: +name+, +q+ (launch quantization as
      # text), +state+ (:playing or :stopped as of landed changes; see
      # Snapshot#lane_state for the player's state per buffer), +playing+
      # (the slot index playing, or nil), +queued+ (LaunchInfos), +slots+
      # (ClipInfos, append-only: an index never changes in a session).
      LaneInfo = Data.define(:name, :q, :state, :playing, :queued, :slots)

      # A launch waiting to land: +seq+ (journal), +kind+ (:launch, :stop,
      # :scene), +slot+ (index, or nil), where it +lands+ (bar:beat text)
      # and +pos+ (whole notes).
      LaunchInfo = Data.define(:seq, :kind, :slot, :lands, :pos)

      # A scene row of the clip matrix: +name+, +cells+ ({ track => slot
      # index, :stop, or :keep }), +current+, +queued+ (a LaunchInfo or nil).
      SceneInfo = Data.define(:name, :cells, :current, :queued)

      # A note held on one of the Session's MIDI inputs (Snapshot#notes):
      # +note+ and +velocity+ (0..127), +channel+ (0-based), +source+
      # (:input, or the label of an added source such as :keyboard), the
      # MidiInput's name (+input+, nil for the default), and where its
      # note-on landed (+frame+, +pos+).
      HeldNote = Data.define(:note, :velocity, :channel, :source, :input, :frame, :pos)

      # Recent MIDI (Session#midi_log, read without the render lock):
      # +events+ ([stamp text, source name, kind, text], newest last), +ccs+
      # ({ number => last value 0..127 }), +mapped+ ([knob name, cc number]).
      MidiInfo = Data.define(:events, :ccs, :mapped)

      # A track: +name+, +q+ (its launch quantization, as text), +clip+ (the
      # clip's name, or "graph"), +armed+, +trigger+ (true for a trigger track,
      # heard only by sidechains; SidechainMethods#sidechain), +level+ (its
      # level in dB, a Float, when set away from unity; Session::Faders),
      # +instrument+ (the Library::Entry the track's patch plays: track
      # :bass, L.inst.x; nil for patch blocks and graphs; ui-scaffold-1,
      # the library picker marks it), +pan+ (its strip pan, -1..1, a
      # Float, when set away from the center; Session::Faders#pan), +auto+
      # (its automation level in dB, a Float, when a scene or section set
      # it away from unity; it multiplies +level+: Session::Faders).
      TrackInfo = Data.define(:name, :q, :clip, :armed, :trigger, :level, :instrument, :pan, :auto) do
        def initialize(name:, q:, clip:, armed:, trigger: false, level: nil, instrument: nil, pan: nil, auto: nil)
          super
        end
      end

      # A queued change: +kind+ (:add, :stop, :knob, ...), +subject+, and
      # where it +lands+ (bar:beat text) and its timeline position +pos+
      # (whole notes, or nil); +source+ the journal entry's (:set for the
      # set's own changes, a song form's launches: the queue pane's x
      # leaves those).
      QueuedInfo = Data.define(:seq, :kind, :subject, :lands, :pos, :source) do
        def initialize(source: nil, **rest) = super(source: source, **rest)
      end

      # A recording: the track +name+ and where it ends (+ends+, bar:beat
      # text; +pos+ in whole notes), or +queued+ if it hasn't started.
      RecordingInfo = Data.define(:name, :ends, :pos, :queued)

      # The form playing: +section+, +pass+, the section's start and end
      # (+from+, +to+: timeline positions, whole notes), the +next+ section
      # and its start (+next_at+, bar:beat), and whether it is +committed+,
      # +looping+, or +ended+; +sections+ lists the form's sections as
      # Form::Playback#section_rows does ([name, text] pairs, frozen).
      FormInfo = Data.define(:section, :pass, :from, :to, :next, :next_at, :committed, :looping, :ended, :sections) do
        def initialize(sections: [].freeze, **rest) = super(sections: sections, **rest)
      end

      # Master meter readings over one snapshot's buffers: +peak+ and +rms+
      # (Arrays, one dBFS value per channel), +true_peak+ (dBTP, the
      # loudest channel's oversampled peak) and short-term loudness
      # +lufs_s+ (LUFS, BS.1770 over the last 3 s).
      MasterLevels = Data.define(:peak, :rms, :true_peak, :lufs_s)

      # The CPU used by one part: +name+, +kind+ (:player, :bus, :master),
      # +state+ (see Session::UIFeed::UIPart), and +load+ (its share of the
      # snapshot's audio time, e.g. 0.12 for 12%); a player's own +muted+
      # and +soloed+ flags.
      PartLoad = Data.define(:name, :kind, :state, :load, :muted, :soloed) do
        def initialize(name:, kind:, state:, load:, muted: false, soloed: false)
          super
        end
      end

      # A knob's +value+ as of the snapshot, with its +spec+
      # (GraphNode::Knob::Spec: range, curve, unit), its MIDI controller
      # +cc+ (learned or declared: a number or a MIDI::ParamNumber; the
      # spec's when not given), and +learning+ (true while a `learn` waits
      # for a controller; midi-params-1, for the controller history).
      KnobValue = Data.define(:name, :value, :spec, :cc, :learning, :bits) do
        def initialize(name:, value:, spec:, cc: spec.respond_to?(:cc) ? spec.cc : nil, learning: false, bits: spec.respond_to?(:bits) ? spec.bits : nil)
          super
        end
      end

      # What every pane draws from: published by the render thread once per
      # buffer while the painter keeps up ("snapshots in, cells out"), so
      # the painter never touches the Session.  Frozen plain data (a
      # Ractor or another process could draw from it too).
      #
      # Fast fields: +seq+ (publish count), +time+ (MB::U.clock_now when
      # published), +frame+, +pos+ (timeline position in whole notes),
      # +bar+, +beat+ (Rational, counting from 1), +bpm+, +bar_length+
      # (whole notes), +playing+, +paused+ (the transport is paused while
      # effects ring out: Session::TransportPause), +sample_rate+, +buffer_size+, +load+ and
      # +load_max+ (render time over buffer time, mean and worst over the
      # snapshot's buffers), +parts+ (PartLoads), +master+ (MasterLevels,
      # or nil without a meter pane), +scope+ (frozen Numo::SFloats, one per
      # channel, the latest samples; nil without a scope pane),
      # +underruns+ (the output's count, or nil), +queue+ and +queue_base+
      # (a sound card output's queue limit and its size for the profile, in
      # the card's frames, or nil; live-low-1: the status row shows a queue
      # raised after dropouts), +knobs+ (KnobValues),
      # +latency+ (seconds from this buffer's write to the speakers: the
      # output's queue and the card's buffer; 0 without a sound card).
      # +slow+ is the latest Slow.
      #
      # UI round 4 (contract in design/notes/terminal_ui.md): +bus_levels+
      # ({ bus => BusLevels }) and +send_levels+ ({ [player, bus] =>
      # SendLevel }) while a pane needs :buses (else nil); +notes+ (the
      # HeldNotes on the Session's MIDI inputs, always); +sounding+
      # (reserved for notes after a scale transform; nil); midi-charts-1:
      # +midi_chart+ (the Session's MIDI::Chart, the same object every
      # snapshot, read without a lock; nil without a Session);
      # midi-events-1: +midi_log+ (a MidiLogView on the Session's MIDI log,
      # the same object every snapshot; nil without a Session).
      # knobs-fixes-1: +learning+ (the knob a learn waits for, a Symbol, or
      # nil: the status row shows it while it waits).  stage-1: +long_scope+
      # (as +scope+, Feed::LONG_SCOPE samples, while a pane needs :long_scope).
      Snapshot = Data.define(
        :seq, :time, :frame, :pos, :bar, :beat, :bpm, :bar_length, :playing, :paused,
        :sample_rate, :buffer_size, :load, :load_max, :parts, :master, :scope,
        :underruns, :knobs, :slow, :latency, :bus_levels, :send_levels, :notes, :sounding, :queue, :queue_base, :midi_chart, :midi_log,
        :learning, :long_scope
      ) do
        # Defaults for every field (a stopped transport at bar 1).
        def self.defaults
          {
            seq: 0, time: 0.0, frame: 0, pos: 0r, bar: 1, beat: 1r, bpm: 120, bar_length: 1r, playing: false, paused: false,
            sample_rate: 48000, buffer_size: 800, load: nil, load_max: nil, parts: [].freeze, master: nil, scope: nil,
            underruns: nil, knobs: [].freeze, slow: Slow.empty, latency: 0.0,
            bus_levels: nil, send_levels: nil, notes: [].freeze, sounding: nil, queue: nil, queue_base: nil, midi_chart: nil, midi_log: nil,
            learning: nil, long_scope: nil,
          }
        end

        # A snapshot with defaults for the fields not given (for specs,
        # demos, and the painter before the first buffer).
        def self.fake(**fields)
          new(**defaults, **fields)
        end

        # The players among #parts.
        def players = parts.select { |p| p.kind == :player }

        # bar:beat with a whole beat ("17:3").
        def stamp = "#{bar}:#{beat.floor}"

        # The time signature ("4/4", "7/8").
        def meter = Sequence::Transport.meter_label(bar_length)

        def tracks = slow.tracks
        def scenes = slow.scenes
        def scene = slow.scene
        def queued = slow.queued
        def recording = slow.recording
        def armed = slow.armed
        def keys = slow.keys
        def keys_to = slow.keys_to
        def form = slow.form
        def buses = slow.buses
        def routes = slow.routes
        def landed = slow.landed
        def clips = slow.clips
        def midi = slow.midi
        def matrix = slow.matrix
        def racks = slow.racks
        def clocks = slow.clocks
        def inspector = slow.inspector
        def render_source = slow.render_source
        def cue_heard = slow.cue_heard
        def stopped = slow.stopped
        def build_knobs = slow.build_knobs
        def knob_users = slow.knob_users
        def editor = slow.editor

        # Track +name+'s state for the clip matrix: the player's state this
        # buffer (#parts: :playing, :starting, :stopping, :ringing,
        # :fading, :muted, :asleep), else :stopped.
        def lane_state(name)
          parts.find { |p| p.kind == :player && p.name == name }&.state || :stopped
        end

        # When what this snapshot shows is heard: its time plus the
        # output's latency (ux-1 r3 item 32b).
        def heard_at = time + latency.to_f
      end

      # Master meters on the render thread (see MasterLevels): sample peaks
      # and RMS per channel, true peak (BS.1770 Annex 2, in C), and
      # short-term loudness from K-weighted energy in blocks of at least
      # 100 ms (so its window moves in block steps).
      class MasterMeter
        # Blocks kept for short-term loudness (3 s of 100 ms blocks).
        BLOCKS = 30

        def initialize(channels, sample_rate)
          @channels = channels
          @sample_rate = sample_rate.to_f
          @filters = Array.new(channels) { Loudness.k_weighting(@sample_rate) }
          @weights = Loudness.default_weights(channels)
          @phases = Loudness::TruePeak::MATRICES[:annex2]
          @history_length = @phases.shape[1] - 1
          @history = Array.new(channels) { Numo::DFloat.zeros(@history_length) }
          # The native path's buffers (see .native): history plus the new
          # samples, the widened samples, and the kernel's results
          @ext = Array.new(channels)
          @x = Array.new(channels)
          @result = [0.0, 0.0, 0.0]
          @block_length = (@sample_rate * 0.1).round
          @block_energy = 0.0
          @block_frames = 0
          @energies = []
          @frames = []
          @peak = Array.new(channels, 0.0)
          @sumsq = Array.new(channels, 0.0)
          reset_interval
        end

        # Adds one buffer (an Array of Numo::SFloat, one per channel).
        def process(mix)
          n = mix[0].length
          return if n == 0

          c = 0
          while c < @channels
            buf = mix[c] || mix[0]
            if buf.is_a?(Numo::SFloat) && buf.contiguous?
              # Allocation-free (Kernels.meter_block: FastLoudness.meter_block)
              x = native_block(c, buf, n)
              peak, sumsq, tp = @result
            else
              x = Numo::DFloat.cast(buf)
              x = x.dup if x.equal?(buf)

              peak = x.abs.max
              sumsq = (x * x).sum

              ext = history_of(c).concatenate(x)
              tp = Kernels.true_peak(ext, n, @phases)
              @history[c] = ext[-@history_length..].dup
            end
            @peak[c] = peak if peak > @peak[c]
            @sumsq[c] += sumsq
            @true_peak = tp if tp > @true_peak

            if @weights[c] != 0
              shelf, highpass = @filters[c]
              x.inplace!
              shelf.process(x)
              highpass.process(x)
              x.not_inplace!
              @block_energy += Kernels.sum_squares(x) * @weights[c]
            end
            c += 1
          end
          @count += n

          @block_frames += n
          return if @block_frames < @block_length

          @energies << @block_energy
          @frames << @block_frames
          if @energies.length > BLOCKS
            @energies.shift
            @frames.shift
          end
          @block_energy = 0.0
          @block_frames = 0
        end

        # The readings since the last #take (MasterLevels), starting a new
        # interval.  Short-term loudness covers the last 3 s whatever the
        # interval.
        def take
          rms = @sumsq.map { |s| @count > 0 ? Math.sqrt(s / @count).to_db : -Float::INFINITY }
          frames = @frames.sum
          lufs = frames > 0 && @energies.sum > 0 ? Loudness.lufs(@energies.sum / [frames, @block_length * BLOCKS].max) : -Float::INFINITY
          levels = MasterLevels.new(
            peak: @peak.map { |p| p > 0 ? p.to_db : -Float::INFINITY }.freeze,
            rms: rms.freeze,
            true_peak: @true_peak > 0 ? @true_peak.to_db : -Float::INFINITY,
            lufs_s: lufs
          )
          reset_interval
          levels
        end

        # The Ruby mirror of FastLoudness.meter_block (see #native_block):
        # +buf+ widened into +x+ and after the history in +ext+, [peak, sum
        # of squares, true peak] into +result+, then the last taps - 1
        # samples of +ext+ moved to its start.
        def self.meter_block_ruby(buf, ext, x, phases, result)
          n = buf.length
          history = phases.shape[1] - 1
          v = Numo::DFloat.cast(buf)
          x[true] = v
          ext[history...(history + n)] = v if n > 0
          peak = 0.0
          sumsq = 0.0
          v.each_with_index do |s, i|
            a = s.abs
            peak = a if a > peak || i == 0
            sumsq += s * s
          end
          tp = Loudness::TruePeak.oversampled_max_ruby(ext[0...(history + n)], n, phases)
          ext[0...history] = ext[n...(n + history)].dup if history > 0
          result[0] = peak
          result[1] = sumsq
          result[2] = tp
          result
        end

        # The Ruby mirror of FastLoudness.sum_squares: the squares added in
        # order.
        def self.sum_squares_ruby(x)
          raise ArgumentError, 'Values must be a contiguous one-dimensional Numo::DFloat' unless x.class == Numo::DFloat && x.ndim == 1 && x.contiguous?

          sum = 0.0
          x.each { |v| sum += v * v }
          sum
        end

        private

        # FastLoudness.meter_block for channel +c+ into its reused buffers
        # (results in @result); returns the widened samples.
        def native_block(c, buf, n)
          ext = @ext[c]
          if ext.nil? || ext.length != @history_length + n
            old = ext ? ext[0...@history_length] : @history[c]
            ext = @ext[c] = Numo::DFloat.zeros(@history_length + n)
            ext[0...@history_length] = old
            @x[c] = Numo::DFloat.zeros(n)
          end
          Kernels.meter_block(buf, ext, @x[c], @phases, @result)
          @x[c]
        end

        # The Numo path's history of channel +c+ (from the native path's
        # buffer if that ran last).
        def history_of(c)
          if (ext = @ext[c])
            @history[c] = ext[0...@history_length].dup
            @ext[c] = nil
          end
          @history[c]
        end

        def reset_interval
          # (refilled: #take maps them into new Arrays, so these never leave)
          @peak.fill(0.0)
          @sumsq.fill(0.0)
          @true_peak = 0.0
          @count = 0
        end
      end

      # The latest +length+ samples of each channel, kept in a ring on the
      # render thread.
      class ScopeRing
        attr_reader :length

        def initialize(channels, length)
          @length = length
          @rings = Array.new(channels) { Numo::SFloat.zeros(length) }
          @pos = 0
        end

        # Adds one buffer (an Array of Numo::SFloat).
        def write(mix)
          n = mix[0].length
          if n >= @length
            @rings.each_with_index { |r, c| r[0..] = (mix[c] || mix[0])[(n - @length)..] }
            @pos = 0
            return
          end

          first = MB::M.min(n, @length - @pos)
          c = 0
          while c < @rings.length
            r = @rings[c]
            m = mix[c] || mix[0]
            # (Kernels.circular_write: the same copy without views)
            unless MB::Sound::Kernels.circular_write(r, m, @pos)
              r[@pos...(@pos + first)] = m[0...first]
              r[0...(n - first)] = m[first...n] if first < n
            end
            c += 1
          end
          @pos = (@pos + n) % @length
        end

        # The samples oldest first (new frozen SFloats, one per channel).
        def to_a
          # (Kernels.circular_read into a new SFloat: one object a channel;
          # Numo's concatenate of two views was about 25; ui-perf-2 round 3)
          out = Array.new(@rings.length)
          c = 0
          while c < @rings.length
            r = @rings[c]
            a = Numo::SFloat.zeros(@length)
            unless MB::Sound::Kernels.circular_read(r, @pos, @length, a)
              a = @pos == 0 ? r.dup : r[@pos..].concatenate(r[0...@pos])
            end
            out[c] = a.freeze
            c += 1
          end
          out.freeze
        end
      end

      # The render thread's side of the UI ("snapshots in"): attached to a
      # Session as its #ui_feed, it accumulates each buffer (load, and with
      # #needs, master meters and a scope ring) and, whenever the painter
      # has taken the last snapshot, publishes a new frozen Snapshot (one
      # reference swap; nothing waits).  So snapshots come at most once per
      # buffer and at most as often as the painter draws, and meters cover
      # every buffer in between (peaks are never missed).
      class Feed
        # Samples per channel kept for scope panes.
        SCOPE_LENGTH = 1024

        # ... and for a pane that needs :long_scope (three cycles of a bass
        # note from where one starts).
        LONG_SCOPE = 4096

        # (#build's bus and send levels without a :buses pane)
        NO_BUS_LEVELS = [nil, nil].freeze

        # What visible panes need besides the basics (:meters, :scope).
        attr_reader :needs

        # The Slow data (set by the painter's Poll) included in every
        # snapshot.
        def slow = @polled[0]

        def slow=(slow)
          @polled = [slow, @polled[1]].freeze
        end

        # Sets the Slow data and the knobs to read (#knob_refs=) together,
        # so no snapshot pairs a new Slow with the knobs of the poll before
        # (fix-flaky-1104: the RENDER pane once rendered the first poll's
        # render source with no knobs).
        def polled(slow, refs)
          @polled = [slow, refs.freeze].freeze
        end

        # Snapshots published so far.
        attr_reader :published

        # The live wave displays' tap (UI::WaveView::Tap; the render thread
        # publishes its watched values after every buffer), or nil (the
        # default: nothing to do; ui-wave-perf-1).
        attr_accessor :wave_tap

        def initialize(scope_length: SCOPE_LENGTH)
          @scope_length = scope_length
          @needs = [].freeze
          @polled = [Slow.empty, [].freeze].freeze # ([Slow, knob refs]: one value, read once per snapshot)
          @taken = true
          @latest = nil
          @published = 0
          @parts = @record = nil # (a capture waiting to be published)
          @long_scope = nil # (made while a pane needs it)
          @wave_tap = nil
          @knob_values = [].freeze # (the last snapshot's KnobValues, see #knob_values)
          @knob_objects = [] # (the knobs they were read from)
          @midi_log_view = nil # (MidiLogView: made once per Session, see #midi_log_view)
          reset_interval
        end

        # Sets what panes need (Symbols; see #needs).
        def needs=(list)
          @needs = list.uniq.freeze
        end

        # Knobs to read into each snapshot: an Array of [name, knob]
        # (GraphNode::Knob), replaced by the painter's Poll.
        def knob_refs=(refs)
          @polled = [@polled[0], refs.freeze].freeze
        end

        # The render thread's BusMeter for +session+ while a pane needs
        # :buses (see Session::Buses#render_routed), else nil.
        def bus_meter(session)
          return @bus_meter = nil unless @needs.include?(:buses)
          ch = session.channels
          @bus_meter = nil if @bus_meter && @bus_meter.channels != ch
          @bus_meter ||= BusMeter.new(ch, session.sample_rate)
        end

        class << self
          # ui-perf-1 (on by default since ui-looks-1, UI::Smooth): capture the parts and
          # the transport at the end of a buffer's render whenever none is
          # pending, not only after the painter took the last snapshot, and
          # publish after the write of any buffer during which the painter
          # took it.  With the default handshake the capture point (before
          # the write) comes before the painter could take the snapshot
          # published after the last write, so 800-frame buffers come 60
          # times a second but snapshots 30 (bin/ui_bench.rb), and the scope
          # and meters change on screen 30 times a second while the painter
          # draws 60.  Captures stay one per snapshot (a pending one waits
          # for the painter: with short buffers its parts and transport may
          # be up to a frame old when published), so the render thread
          # allocates no more than by default.
          # MB_SOUND_UI_EVERY_BUFFER=0 (or MB_SOUND_UI_SMOOTH=0) turns it off at start.
          attr_accessor :every_buffer
        end
        self.every_buffer = Smooth.default('MB_SOUND_UI_EVERY_BUFFER')

        # True when no capture is pending and the painter has taken the last
        # snapshot (the Session then calls #capture), or with
        # Feed.every_buffer whenever no capture is pending.  (By default
        # none is ever pending here: a capture is published after the same
        # buffer's write.)
        def wants_capture?
          @parts.nil? && (@taken || Feed.every_buffer)
        end

        # The render thread, with the render lock held: reads the parts and
        # the transport record for the next snapshot.
        def capture(session)
          @parts = session.ui_parts
          @record = session.transport_record
        end

        # The render thread, after each buffer is written: accumulates it,
        # and publishes a snapshot if #capture ran.
        def publish(session, mix, count, load)
          @frames += count
          if load
            @load_sum += load * count
            @load_max = load if load > @load_max
          end

          if @needs.include?(:meters)
            @meter ||= MasterMeter.new(mix.length, session.sample_rate)
            @meter.process(mix)
          end
          if @needs.include?(:scope)
            @scope = nil if @scope && @scope.length != @scope_length
            @scope ||= ScopeRing.new(mix.length, @scope_length)
            @scope.write(mix)
          end
          if @needs.include?(:long_scope)
            (@long_scope ||= ScopeRing.new(mix.length, LONG_SCOPE)).write(mix)
          end
          @wave_tap&.publish(count)

          return unless @parts && @record
          return unless @taken # (Feed.every_buffer: captured, but the painter hasn't taken the last one yet)

          @latest = build(session)
          @published += 1
          @taken = false
          @parts = @record = nil
          reset_interval
        end

        # The newest snapshot, marked as taken (so the render thread makes
        # another after its next buffer); nil before the first.
        def take
          s = @latest
          @taken = true
          s
        end

        # The newest snapshot without taking it.
        def latest
          @latest
        end

        private

        def build(session)
          rate = session.sample_rate.to_f
          seconds = @frames / rate
          rec = @record
          stamp = Session::Stamp.at(rec[:pos], session.transport)
          parts = @parts.map { |p|
            PartLoad.new(name: p.name, kind: p.kind, state: p.state, load: seconds > 0 ? p.cpu / seconds : 0.0, muted: p.muted, soloed: p.soloed)
          }.freeze
          out = session.output
          underruns = out.respond_to?(:underruns) ? out.underruns : nil
          queue_base = out.respond_to?(:base_queue) ? out.base_queue : nil
          bus_levels, send_levels = @needs.include?(:buses) && @bus_meter ? @bus_meter.take : NO_BUS_LEVELS
          slow, refs = @polled

          Snapshot.new(
            seq: @published + 1, time: MB::U.clock_now, frame: rec[:frame], pos: rec[:pos],
            bar: stamp.bar, beat: stamp.beat, bpm: rec[:bpm], bar_length: rec[:bar_length], playing: rec[:playing], paused: !!rec[:paused],
            sample_rate: rate, buffer_size: session.buffer_size,
            load: @frames > 0 && @load_sum > 0 ? @load_sum / @frames : nil, load_max: @load_max > 0 ? @load_max : nil,
            parts: parts,
            master: @needs.include?(:meters) && @meter ? @meter.take : nil,
            scope: @needs.include?(:scope) && @scope ? @scope.to_a : nil,
            underruns: underruns,
            knobs: knob_values(refs),
            slow: slow,
            latency: out.respond_to?(:latency) ? out.latency.to_f : 0.0,
            bus_levels: bus_levels, send_levels: send_levels,
            notes: session.respond_to?(:held_notes) ? session.held_notes : [].freeze,
            sounding: nil,
            queue: queue_base && out.queue_limit, queue_base: queue_base,
            midi_chart: session.respond_to?(:midi_chart) ? session.midi_chart : nil,
            midi_log: midi_log_view(session),
            learning: session.respond_to?(:controls) ? session.controls.learning : nil,
            long_scope: @needs.include?(:long_scope) && @long_scope ? @long_scope.to_a : nil
          )
        end

        # A MidiLogView on +session+'s MIDI log (the same one each snapshot
        # of a Session: nothing allocated per buffer), or nil for a Session
        # without one.
        def midi_log_view(session)
          return nil unless session.respond_to?(:midi_log_length)
          v = @midi_log_view
          return v if v&.of?(session)
          @midi_log_view = MidiLogView.new(session)
        end

        # The snapshot's KnobValues for +refs+ ([name, knob] pairs): the last
        # snapshot's frozen Array when no knob changed (nothing allocated on
        # the render thread, and panes keyed on the Array's identity keep
        # their caches), else a new one reusing the unchanged KnobValues
        # (ui-perf-2 round 3: 2 objects per knob per snapshot before).
        def knob_values(refs)
          prev = @knob_values
          held = @knob_objects
          n = refs.length
          same = prev.length == n
          i = 0
          while same && i < n
            name, k = refs[i]
            kv = prev[i]
            same = kv.name.equal?(name) && held[i].equal?(k) && kv.spec.equal?(k.spec) && kv.value.eql?(k.value) && kv.cc.equal?(k.cc) && kv.learning == k.learning? && kv.bits == k.bits
            i += 1
          end
          return prev if same

          out = Array.new(n)
          i = 0
          while i < n
            name, k = refs[i]
            kv = prev[i]
            value = k.value
            spec = k.spec
            cc = k.cc
            learning = k.learning?
            bits = k.bits
            out[i] = kv && kv.name.equal?(name) && held[i].equal?(k) && kv.spec.equal?(spec) && kv.value.eql?(value) && kv.cc.equal?(cc) && kv.learning == learning && kv.bits == bits ? kv : KnobValue.new(name: name, value: value, spec: spec, cc: cc, learning: learning, bits: bits)
            held[i] = k
            i += 1
          end
          held.slice!(n..) if held.length > n
          @knob_values = out.freeze
        end

        def reset_interval
          @frames = 0
          @load_sum = 0.0
          @load_max = 0.0
        end
      end

      Kernels.register :meter_block, c: FastLoudness.method(:meter_block), ruby: MasterMeter.method(:meter_block_ruby)
      Kernels.register :sum_squares, c: FastLoudness.method(:sum_squares), ruby: MasterMeter.method(:sum_squares_ruby)
    end
  end
end

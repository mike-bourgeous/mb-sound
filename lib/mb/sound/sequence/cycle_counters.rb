module MB
  module Sound
    module Sequence
      class Clip
        # Where each cycle of a bake cut into cycles (Clip#bake_cycles,
        # #bake_varying) starts counting: the counters of its transforms
        # (MIDI::Transform#counters) at the end of the cycle before, as
        # they stand after playing every cycle from the first.  A cycle's
        # counters are recorded as the cycle before is baked, or computed
        # forward from the latest earlier cycle known (a launch, seek, or
        # swap landing late in a song), so any cycle bakes the same way in
        # any order, at any buffer size.  The values never change once
        # known, so threads making cycles at once (a pregenerate and the
        # render thread) write the same ones.
        #
        # Cost (cycle-counters-1, the maintainer, 2026-12-09: "1, but if
        # CPU costs rise beyond acceptable, statistical approximations may
        # be acceptable when direct computation of note count is not
        # possible"): walking forward runs the block given to .new for each
        # cycle in between, which counts the cycle without playing it where
        # its transform can (CycleCount: MIDI::Transform#count_cycle) and
        # bakes it otherwise.  Counters are kept at every CHECKPOINT-th
        # cycle and for the last RECENT cycles, not for every cycle, so a
        # clip playing for hours keeps a few hundred small Arrays; a late
        # read walks from the nearest checkpoint.  Clips that play the same
        # notes through transforms counting the same way (the same Ruby
        # text with its seeds, the same MIDI::Transform#count_key, tempo,
        # and meter) share their checkpoints (Shared), whatever the seeds
        # of their transforms: so a swap retrying another :random arp over
        # the same generator line walks only from the nearest checkpoint.
        class CycleCounters
          # Cycles between kept counters: each kept entry is two small
          # frozen Arrays, about 80 bytes (10 KB per thousand cycles), and a
          # late read walks at most this many cycles past the nearest
          # (measured on the Mac container, an echo-and-arp generator line
          # at cycles 727-1000 with checkpoints kept: 4, 8, 16, 32 -> 6.5,
          # 4.6, 15, 32 ms per read, the first read at cycle 0 ~8 ms).
          CHECKPOINT = 8

          # The latest cycles kept besides the checkpoints (playback asks
          # for each cycle's counters right after recording them).
          RECENT = 4

          # How cycles move forward (see .mode).
          MODES = [:count, :bake, :check].freeze

          # Raised in :check mode when a cycle's count differs from its bake.
          class Mismatch < RuntimeError; end

          @mode = :count

          class << self
            # How cycles move forward: :count (default) counts cycles
            # whose transform can count without playing (CycleCount) and
            # bakes the others, sharing checkpoints between clips; :bake
            # bakes every cycle (the reference, nothing shared); :check
            # does both for every countable cycle and raises Mismatch where
            # they differ (nothing shared).  `MB_SOUND_CYCLE_COUNT=check`
            # sets it at load.
            attr_reader :mode

            def mode=(mode)
              mode = mode.to_sym
              raise ArgumentError, "CycleCounters mode must be one of #{MODES.map(&:inspect).join(', ')} (got #{mode.inspect})" unless MODES.include?(mode)
              @mode = mode
            end

            # The counters at the end of cycle +cycle+ (playing +events+, a
            # cycle's played events as Clip.bake_cycle takes them, +length+
            # whole notes long, the transforms' timeline at +start+) from
            # +counters+: counted by +count+ (a CycleCount, or nil) where
            # it can, else the block's (a bake's) result, as .mode says.
            def advance(count, events, length, start, counters)
              counted = count && @mode != :bake ? count.call(events, length, start: start, counters: counters) : nil
              return counted if counted && @mode == :count

              baked = yield
              if counted && counted != baked
                raise Mismatch, "#{count}: a cycle at #{Duration.format(start)} counted #{counted.inspect}, its bake #{baked.inspect} (from #{counters.inspect})"
              end
              baked
            end
          end
          self.mode = ENV['MB_SOUND_CYCLE_COUNT'] if ENV['MB_SOUND_CYCLE_COUNT']

          # Checkpoints shared between clips (see the class description):
          # the counters at every CHECKPOINT-th cycle, without their seeds,
          # per key (CycleCounters.share_key), for the LIMIT keys used most
          # recently.
          module Shared
            # Keys kept (each a few dozen small Arrays per thousand cycles).
            LIMIT = 32

            # (guards the tables, their entries, and every CycleCounters'
            # own entries; held only for lookups and stores, never while a
            # cycle is counted or baked)
            LOCK = Mutex.new

            @tables = {}

            module_function

            # The checkpoint table (an Array: counters at cycle k *
            # CHECKPOINT at index k, nil where unknown) for +key+.  Call
            # with LOCK held.
            def table(key)
              tables = Shared.instance_variable_get(:@tables)
              table = tables.delete(key) || []
              tables.shift while tables.length >= LIMIT
              tables[key] = table
            end

            # Forgets every shared table (Library.reload!: a library
            # generator's text may make other notes now).
            def forget
              LOCK.synchronize { Shared.instance_variable_get(:@tables).clear }
            end

            # The number of keys kept (for specs and measurements).
            def size
              LOCK.synchronize { Shared.instance_variable_get(:@tables).length }
            end
          end

          # The key under which clips share checkpoints (see the class
          # description): +clip+'s Ruby with its seeds, the library's
          # generation (Library.generation), and +rest+ (the transform's
          # MIDI::Transform#count_key, tempo, meter, ...), or nil (nothing
          # shared) for a clip whose Ruby wouldn't rebuild it (a block
          # without source, a local from the code around it), or that reads
          # moving params (knobs, LFOs: each cycle is made with their values
          # at the time).
          def self.share_key(clip, *rest)
            return nil if rest.any?(&:nil?) || !GraphNode::Recipe.enabled || moving?(clip)
            writer = GraphNode::Recipe::RubyWriter.new(clip, seeds: true)
            text = writer.to_s
            return nil unless writer.problems.empty?
            [text, Library.generation, *rest].freeze
          rescue StandardError
            nil
          end

          # True if +obj+ (a clip), or what its recorded calls (the recipe
          # GraphNode::Recipe keeps) were made on, plays a steered generator
          # or was made with a moving param (MIDI::Param.param?).
          def self.moving?(obj)
            64.times do
              return true if obj.is_a?(Clip) && obj.steered?
              call = GraphNode::Recipe.record_of(obj)&.call
              return false unless call
              return true if moving_value?(call.args) || moving_value?(call.kwargs)
              obj = call.receiver
            end
            true
          end

          # True if +value+ (an argument, Array, or Hash of them) holds a
          # moving param.
          def self.moving_value?(value)
            case value
            when Array then value.any? { |v| moving_value?(v) }
            when Hash then value.each_value.any? { |v| moving_value?(v) }
            else MIDI::Param.param?(value)
            end
          end
          private_class_method :moving_value?

          # +first+: the counters of the first cycle (0); the block is called
          # with a cycle and its counters and returns the counters at its
          # end (see CycleCounters.advance).  +share+ is the key to share
          # checkpoints under (CycleCounters.share_key, worked out when the
          # clip is made: a library generator reloaded later doesn't change
          # a clip made before), or nil.
          def initialize(first, share: nil, &run)
            @first = first
            @run = run
            @share = share
            @table = nil # (checkpoints: see Shared.table; seedless when @shared)
            @shared = false
            @recent = {}
          end

          # The counters cycle +cycle+ starts with (the first cycle's for
          # cycles before it, where nothing played).
          def at(cycle)
            return @first if cycle <= 0

            table = checkpoints
            base, counters = Shared::LOCK.synchronize { @recent[cycle] ? [cycle, @recent[cycle]] : nearest(cycle, table) }
            j = base
            while j < cycle
              counters = @run.call(j, counters)
              j += 1
              keep(j, counters) if j % CHECKPOINT == 0 && j < cycle
            end
            record(cycle, counters) if base < cycle
            counters
          end

          # Records +counters+ as where +cycle+ starts (the cycle before it
          # was just baked from its #at counters).
          def record(cycle, counters)
            return if cycle <= 0
            Shared::LOCK.synchronize do
              @recent[cycle] = counters
              @recent.shift while @recent.length > RECENT
            end
            keep(cycle, counters) if cycle % CHECKPOINT == 0
          end

          # The number of cycles whose counters this keeps (checkpoints
          # and recent cycles; for specs and measurements).
          def kept
            Shared::LOCK.synchronize { (@table || []).count { |c| !c.nil? } + @recent.length }
          end

          # True if this shares its checkpoints with other clips (known
          # once they were first needed).
          def shared?
            @shared
          end

          private

          # [cycle, counters] for the latest cycle at or before +cycle+
          # whose counters are known (+table+: the checkpoints).  Call with
          # the lock held.
          def nearest(cycle, table)
            best = 0
            found = @first
            @recent.each { |c, v| best, found = c, v if c <= cycle && c > best }
            k = MB::M.min(cycle / CHECKPOINT, table.length - 1)
            k -= 1 while k > 0 && table[k].nil?
            if k > 0 && k * CHECKPOINT > best
              best = k * CHECKPOINT
              found = @shared ? dress(table[k]) : table[k]
            end
            [best, found]
          end

          # Keeps +counters+ as cycle +cycle+'s checkpoint (a multiple of
          # CHECKPOINT).
          def keep(cycle, counters)
            table = checkpoints
            value = @shared ? strip(counters) : counters
            Shared::LOCK.synchronize { table[cycle / CHECKPOINT] ||= value }
          end

          # The checkpoint table, shared when a key was given and cycles
          # are counted (see CycleCounters.mode when it's first needed).
          def checkpoints
            return @table if @table
            key = CycleCounters.mode == :count ? @share : nil
            Shared::LOCK.synchronize do
              unless @table
                @shared = !key.nil?
                @table = key ? Shared.table(key) : []
              end
            end
            @table
          end

          # +counters+ without their seeds (the first of each transform's;
          # see MIDI::Transform#count_key).
          def strip(counters)
            counters.map { |c| c && [nil, *c.drop(1)].freeze }.freeze
          end

          # Seedless +counters+ with this clip's seeds.
          def dress(counters)
            counters.each_with_index.map { |c, i| c && [@first[i][0], *c.drop(1)].freeze }.freeze
          end
        end

        # The count-only pass for one cycle of a bake cut into cycles
        # (CycleCounters.advance): the cycle's played events turned into
        # the note edges the bake's clip source would read
        # (Clip.bake_notes), handed to the one transform's
        # MIDI::Transform#count_cycle.  Made by .for, which gives nil unless
        # the bake plays one transform straight from the clip and that
        # transform counts.
        class CycleCount
          # The transform counting.
          attr_reader :transform

          # A CycleCount for the bake whose probe stream is +stream+
          # (Clip.bake_probe; reused, so no second seed is drawn) at
          # +transport+'s tempo, or nil.
          def self.for(stream, transport)
            nodes = [stream, *stream.graph].uniq
            transforms = nodes.grep(MIDI::Transform)
            return nil unless transforms.length == 1 && nodes.grep(MIDI::ClipSource).length == 1
            return nil unless nodes.all? { |n| n.is_a?(MIDI::Transform) || n.is_a?(MIDI::ClipSource) || n.instance_of?(MIDI::Stream) }
            t = transforms[0]
            return nil if t.counters.nil? || !t.respond_to?(:count_cycle)
            t.start_at(0r, transport: transport) if t.is_a?(TimelineNode)
            new(t, transport.whole_notes_per_second)
          end

          def initialize(transform, wnps)
            @transform = transform
            @wnps = wnps
          end

          # What clips counting through this share (see
          # CycleCounters.share_key): the transform's
          # MIDI::Transform#count_key and the tempo, or nil.
          def key
            k = @transform.count_key
            k && [k, @wnps].freeze
          end

          # The counters at the end of a cycle playing +events+ (as
          # Clip.bake_cycle takes them) +length+ whole notes long, the
          # transforms' timeline at +start+, from +counters+ (a list as
          # Clip.counters_of gives), or nil when this cycle can't be counted
          # without playing it.
          def call(events, length, start:, counters:)
            return counters if events.empty?

            # As Clip.bake_cycle: early notes move the clip later
            lo = events.map(&:start).min
            shift = lo < 0 ? -lo : 0r
            clip_length = length + shift

            # The clip source's reads (Clip::BAKE_READ seconds each) end
            # with the one that passes the clip's end, where the input ends
            read = TempoMap.whole_notes_for(Clip::BAKE_READ, @wnps)
            ends_at = ((clip_length / read).floor + 1) * read
            edges = []
            events.each do |e|
              # (fill marks are decided where they're read: played instead)
              return nil if e.fill_mark
              on = e.start + shift
              # (in Clip#edges' order: ends, notes of no length, starts)
              whole = e.length == 0
              edges << [[TempoMap.seconds_for(on, @wnps), whole ? 1 : 2, edges.length], [:on, e.value, 0]]
              edges << [[TempoMap.seconds_for(on + e.length, @wnps), whole ? 1 : 0, edges.length], [:off, e.value, 0]]
            end
            edges = edges.sort_by(&:first).map { |(time, *), edge| [time, *edge] }
            out = @transform.count_cycle(counters[0], edges, ends: TempoMap.seconds_for(ends_at, @wnps), read: Clip::BAKE_READ, start: start - shift, wnps: @wnps)
            out && [out].freeze
          end

          def to_s
            "count(#{@transform})"
          end
        end
      end
    end
  end
end

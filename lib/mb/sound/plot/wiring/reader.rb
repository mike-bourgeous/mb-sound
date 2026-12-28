module MB
  module Sound
    module Plot
      # Reads +node+ (a graph, a bundle, an instrument playing a clip) into
      # a Wiring::Snapshot: its modules, its cables, and what every module
      # puts out, from a second copy (Wiring::Copy: the node itself is
      # never sampled or changed).  +fold+ folds copies (Snapshot
      # #fold_copies).  Raises Wiring::CopyError for a graph that can't be
      # copied.
      #
      #     snap = MB::Sound::Plot.wiring(110.hz.saw.lp4(800))
      #     snap.parts.map(&:title) # => ["saw 110 Hz", "lp4"]
      def self.wiring(node, title: nil, fold: true, max_boxes: GraphView::MAX_BOXES)
        snap = Wiring::Reader.new(title: title, max_boxes: max_boxes) { Wiring::Copy.new(node) }.snapshot
        fold ? snap.fold_copies : snap
      end

      module Wiring
        # The walk and the recording behind Plot.wiring (mb-sound's side of
        # the plot boundary).  The walk is GraphView's; this keeps the boxes
        # worth a picture (what makes or shapes sound, and a sum or product
        # of two moving signals) and hangs the rest on the cables: a gain
        # becomes a label where it lands, a scaled envelope the range it
        # sweeps, note plumbing nothing.
        class Reader
          # Seconds of the note that are read, and the longest wait for a
          # sound to start (a clip that begins with rests).
          NOTE = 0.6
          WAIT = 4.0

          # Where in the note the scopes look (seconds after it starts):
          # past a pluck's attack, before a short note ends.
          LOOK = 0.15

          # Periods the scopes show, and the seconds shown without a pitch.
          PERIODS = 3
          SPAN = 0.12

          # Samples read at a time.
          BLOCK = 256

          # The level a sound has started at.
          SOUNDING = 1e-3

          # Classes that carry notes rather than sound.
          NOTE_CLASSES = /\AMB::Sound::(Notes|MIDI|Sequence::Tempo|\w+::NoteFeed)/

          attr_reader :snapshot

          # Feedback loops looked into at most (each takes a copy).
          LOOPS = 4

          # Reads the copies the block makes (each a Wiring::Copy, or
          # anything with its #outputs, #frequency, #run, and #close).
          # +pace+ is called between steps (nil: never), for a reader on a
          # worker beside a live session; +key+ gives a node's Part#key.
          def initialize(title: nil, max_boxes: GraphView::MAX_BOXES, pace: nil, key: nil, &copy)
            @new_copy = copy
            @pace = pace
            @key = key
            @max = max_boxes
            lanes = nil # (the voice of each synth to show; first the first)
            3.times do
              @copy = @new_copy.call
              begin
                heard = @copy.run { listen(lanes) }
                if lanes == heard || (lanes.nil? && heard.all?(0))
                  look_into_loops(heard)
                  @snapshot = build(title)
                end
              ensure
                @copy.close
              end
              break if @snapshot

              lanes = heard # (another voice played the note: listen to that one in a new copy)
            end
            raise CopyError, 'its voices changed while it was read' unless @snapshot
          end

          private

          # --- Listening ---------------------------------------------------

          # Walks the copy (each synth stands for one voice, its +lanes+'
          # one), then plays it, keeping what every node puts out.  Returns
          # the voice that played of each synth.
          def listen(lanes)
            synths = synths_of(@copy)
            lanes ||= synths.map { 0 }
            @view = walk(@copy, synths, lanes)
            @nodes = @view.nodes
            @rate = @copy.outputs.first.respond_to?(:sample_rate) ? @copy.outputs.first.sample_rate.to_f : 48000.0
            taps = synths.map { |syn| syn.output_tap = Tap.new }
            record
            taps.zip(lanes).map { |tap, lane| tap.loudest || lane }
          end

          def synths_of(copy)
            copy.outputs.flat_map(&:graph).grep(Synth).uniq(&:__id__)
          end

          def walk(copy, synths, lanes)
            replace = {}.compare_by_identity
            synths.zip(lanes) do |synth, lane|
              outs = synth.lane_output_nodes[lane]
              replace[synth] = outs
              synth.outputs.to_a.zip(outs) { |o, l| replace[o] = l unless o.equal?(synth) }
            end
            GraphView.new(copy.outputs, max_boxes: @max, replace: replace)
          end

          # What nodes inside feedback loops put out: a loop runs a sample at
          # a time in C, where nothing can listen.  But its output is all its
          # inside needs, so in one more copy the loop's variable is given
          # that output (early by the loop's latency, which its delays make
          # up for) and its body runs as a plain graph.
          def look_into_loops(lanes)
            @nodes.each_index.select { |i| @nodes[i].is_a?(GraphNode::FeedbackLoop) && @loops.key?(@nodes[i]) }.first(LOOPS).each do |i|
              loop_node = @nodes[i]
              copy = @new_copy.call
              begin
                copy.run do
                  view = walk(copy, synths_of(copy), lanes)
                  nodes = view.nodes
                  twin = nodes[i]
                  replay(twin, heard_in(loop_node), view) if twin.is_a?(GraphNode::FeedbackLoop)
                end
              ensure
                copy.close
              end
            end
          end

          # The loop's own output from time 0 (without the dry signal it may
          # mix in), early by its latency.
          def heard_in(loop_node)
            out = joined(@loops[loop_node], 0, @done).dup
            # (either may be a knob's, or a signal's, which counts as all of it)
            wet, dry = loop_node.output_mix_gains&.map { |g| number(g) || 1.0 }
            if wet && wet != 0
              dry_in = @loops[@view.box_node(loop_node.sources[:input])]
              out = (out - (dry_in ? joined(dry_in, 0, @done) * dry : 0)) / wet
            end
            early = loop_node.latency.to_f.round.clamp(0, @done - 1)
            early > 0 ? out[early..].concatenate(Numo::SFloat.zeros(early)) : out
          end

          def replay(twin, data, view)
            nodes = view.nodes
            inside = nodes.each_index.select { |k| @waves[@nodes[k]].nil? }
            pos = 0
            chunks = inside.to_h { |k| [k, tapped(nodes[k], view) { pos }] }
            while pos + BLOCK <= data.length
              @pace&.call
              twin.variable.data = data[pos...pos + BLOCK].dup
              break unless twin.body.sample(BLOCK)

              pos += BLOCK
            end
            chunks.each { |k, lists| keep_waves(@nodes[k], lists) }
          end

          # Which voice of a synth is heard (Synth#output_tap).
          class Tap
            def initialize = @peaks = Hash.new(0.0)

            def write(lanes)
              lanes.each_with_index do |bufs, i|
                Array(bufs.is_a?(Numo::NArray) ? [bufs] : bufs).each { |b| @peaks[i] = [@peaks[i], b.abs.max.to_f].max if b && b.length > 0 }
              end
            end

            def loudest = @peaks.select { |_, v| v > 0 }.max_by { |i, v| [v, -i] }&.first
          end

          # Plays the copy until its note has sounded for NOTE seconds.
          # @waves: node => what it put out from just before it sounded.
          def record
            loops = @nodes.grep(GraphNode::FeedbackLoop)
            keep = (loops + loops.map { |l| @view.box_node(l.sources[:input]) if l.sources[:input] }.compact).to_h { |n| [n, true] }.compare_by_identity
            chunks = @nodes.to_h { |n| [n, tapped(n, @view) { @done }] }.compare_by_identity
            @done = 0
            onset = nil
            out = []
            limit = ((WAIT + NOTE) * @rate).ceil
            while @done < limit && (onset.nil? || @done < onset + (NOTE * @rate).ceil)
              @pace&.call
              bufs = @copy.outputs.map { |o| o.sample(BLOCK)&.dup }
              break if bufs.none?

              out << bufs.map { |b| b && b.length > 0 ? real_part(b).abs.max.to_f : 0.0 }
              onset ||= @done if out.last.max > SOUNDING
              @done += BLOCK
              if onset.nil?
                # (nothing heard yet: only the last block is kept, or the last
                # one of a node that stopped, a voice whose note is over: its
                # box has a flat line, not none)
                chunks.each { |n, lists| lists.each { |l| l.select! { |start, *| start >= MB::M.min(@done - BLOCK, l.last[0]) } unless l.empty? } unless keep.key?(n) }
                out = out.last(1)
              end
            end
            raise CopyError, 'it plays nothing' if out.empty?

            @first = onset || [@done - BLOCK, 0].max
            @length = @done - @first
            @silent = onset.nil?
            @waves = {}.compare_by_identity # node => [what each output put out]
            @rates = {}.compare_by_identity # node => samples it makes per sample heard (an oversampled part's)
            chunks.each { |n, lists| keep_waves(n, lists) }
            @loops = chunks.select { |n, lists| keep.key?(n) && lists[0]&.any? }.transform_values(&:first).compare_by_identity
            @peaks = out.transpose.map(&:max) # (of each channel)
          end

          # A list per output of node +n+ that collects what it puts out from
          # now on, as [the block's start (the block given says), samples
          # into that block, buffer].  None for a note stream.
          def tapped(n, view)
            outs = n.is_a?(GraphNode::MultiOutput) ? view.outputs_of(n) : []
            outs = [n] if outs.empty?
            outs.filter_map do |o|
              next unless o.respond_to?(:spy) && o.respond_to?(:sample) && !o.is_a?(MIDI::Stream)

              list = []
              o.spy(handle: :wiring) do |b, *|
                next unless b.is_a?(Numo::NArray) && b.length > 0

                start = yield
                last = list.last
                list << [start, last && last[0] == start ? last[1] + last[2].length : 0, real_part(b).dup]
              end
              list
            end
          end

          def real_part(b)
            Numo::SFloat.cast(b.is_a?(Numo::SComplex) || b.is_a?(Numo::DComplex) ? b.real : b)
          end

          # What node +n+'s outputs put out, those that were read.
          def heard_of(n) = (@waves[n] || []).compact

          def keep_waves(n, lists)
            return if lists.all?(&:empty?)

            @rates[n] = rate_of(lists.find(&:any?))
            @waves[n] = lists.map { |l| joined(l, @first, @length) unless l.empty? } # (nil: an output nothing reads)
          end

          # Samples made per sample heard: 1, or more inside an oversampled
          # part (less in a slower one).
          def rate_of(list)
            blocks = list.group_by(&:first).values.map { |l| l.sum { |c| c[2].length } }
            blocks.max <= BLOCK && blocks.include?(BLOCK) ? 1 : (blocks.sum.to_f / blocks.length / BLOCK).then { |x| (x - x.round).abs < 0.02 && x >= 1 ? x.round : x }
          end

          # The buffers of +list+ on the clock heard, +length+ samples from
          # +first+.
          def joined(list, first, length)
            wave = Numo::SFloat.zeros(length)
            return wave.freeze if list.empty?

            ratio = rate_of(list)
            all = ->(parts) { parts.length == 1 ? parts[0][2] : parts[0][2].concatenate(*parts.drop(1).map { |c| c[2] }) }
            blocks = list.group_by(&:first).transform_values(&all)
            if ratio != 1
              # (a part at another rate reads on without a gap, and ahead of what is
              # heard: its first block is longer than the others)
              d = all.(list)
              blocks = { list[0][0] => d[(Numo::DFloat.new([(d.length / ratio).floor, 1].max).seq * ratio).floor.clip(0, d.length - 1).cast_to(Numo::Int64)] }
            end
            blocks.each do |start, d|
              d = d[-start + first..] if start < first && start - first > -d.length
              start = [start, first].max
              at = start - first
              next if at < 0 || at >= length

              len = [d.length, length - at].min
              wave[at...at + len] = d[0...len]
            end
            wave.freeze
          end

          # What cable +w+ of the walk carried.
          def carried(w)
            waves = @waves[@nodes[w.from]]
            waves && (waves[w.out] || waves.compact[0])
          end

          # --- The modules and cables --------------------------------------

          def build(title)
            @boxes = @view.graph.boxes
            @ins = Array.new(@nodes.length) { [] }
            @view.graph.wires.each { |w| @ins[w.to] << w }
            @outs = @view.graph.wires.group_by(&:from)
            @audio = audio_path
            @real = {}
            @nodes.each_index { |i| real?(i) }
            ids = @nodes.each_index.select { |i| @real[i] }
            raise CopyError, 'nothing in it makes or shapes sound' if ids.empty?

            @pos = ids.each_with_index.to_h
            @cables = []
            drafts = ids.map { |i| draft(i) }
            window(drafts)
            outs = output_gains
            drafts = without_pass_through(drafts, outs)
            parts = drafts.map { |d| @pace&.call; part(d, outs[d[:index]]) }
            Snapshot.new(parts: parts.freeze, cables: @cables.map { |c| Internal.plain_copy(c) }.freeze, rate: @rate, at: @at, span: @span, period: @period,
                         title: heading(title), total: @nodes.length).sorted
          end

          def heading(title)
            words = [title&.to_s, ("silent for its first #{Wiring.number(@done / @rate)} s" if @silent)].compact.join(': ')
            Internal.plain_copy(words) unless words.empty?
          end

          # The boxes the sound goes through ({ index => true }): back from
          # the outputs through everything but settings.
          def audio_path
            stack = @copy.outputs.filter_map { |o| index_of(o) }
            seen = {}
            until stack.empty?
              i = stack.pop
              next if seen[i]

              seen[i] = true
              n = @nodes[i]
              next if n.is_a?(Tone) || n.is_a?(Envelope)

              @ins[i].each { |w| stack << w.from if arithmetic?(n) || @boxes[i].ins[w.in].type == :audio }
            end
            seen
          end

          def index_of(output) = @view.box_node(output).then { |x| @nodes.index { |n| n.equal?(x) } }

          def arithmetic?(n) = n.is_a?(GraphNode::Multiplier) || n.is_a?(GraphNode::Mixer) || n.is_a?(GraphNode::BinaryOperation) || scales?(n)

          # True for `x * 3 + 200` as a track builds it (one map node, so that
          # its numbers can turn: GraphNode::MapNode.operator).
          def scales?(n)
            n.is_a?(GraphNode::MapNode) && n.arithmetic? && n.curve == :linear && !number(n.base).nil? && !number(n.amount).nil?
          end

          # +x+ as a number: one the code wrote, or a knob's that nothing moves
          # (the copy's knobs hold still while it plays).
          def number(x)
            return x if x.is_a?(Numeric)
            x = GraphNode.climb_tee_tree(x) if x.is_a?(GraphNode)
            x = x.knob if x.is_a?(GraphNode::Knob::Reader)
            x.value.to_f if x.is_a?(GraphNode::Knob) && x.cables.empty?
          end

          # The number +n+ divides by, or nil when it does something else.
          def divisor(n)
            return nil unless n.is_a?(GraphNode::BinaryOperation) && n.operator == '/'

            x = GraphNode.climb_tee_tree(n.sources[:operand])
            x = x.constant if x.is_a?(GraphNode::Constant)
            x if x.is_a?(Numeric) && x != 0
          end

          # +drafts+ without the modules that hand on their one input as it
          # is (a kit's voice, a bundle's channel): their readers read what
          # they read.
          def without_pass_through(drafts, outs)
            loop do
              k = drafts.each_index.find { |j|
                d = drafts[j]
                ins = @cables.select { |c| c.to == j }
                %i[scope mix].include?(d[:kind]) && d[:rows].empty? && ins.length == 1 && ins[0].label.nil? && !ins[0].feedback && d[:copies].empty? && same?(d[:wave], drafts[ins[0].from][:wave])
              }
              return drafts unless k

              from = @cables.find { |c| c.to == k }.from
              out = outs.delete(drafts[k][:index])
              outs[drafts[from][:index]] ||= out if out
              @cables = @cables.reject { |c| c.to == k }.map { |c| c.from == k ? c.with(from: from) : c }
              @cables = @cables.map { |c| c.with(from: c.from - (c.from > k ? 1 : 0), to: c.to - (c.to > k ? 1 : 0)) }.uniq { |c| [c.from, c.to, c.row, c.feedback] }
              drafts = drafts.reject.with_index { |_, j| j == k }
            end
          end

          def same?(a, b)
            a && b && (a - b).abs.max <= 1e-4 * [a.abs.max, 1e-3].max
          end

          # True if box +i+ stays a module.
          def real?(i)
            return @real[i] if @real.key?(i)

            @real[i] = false # (a cycle reads as folded while it is decided)
            n = @nodes[i]
            @real[i] =
              case n
              when GraphNode::Constant, GraphNode::Knob, GraphNode::FeedbackLoop, GraphNode::FeedbackLoop::Variable then false
              when GraphNode::Multiplier, GraphNode::Mixer, GraphNode::BinaryOperation
                (bends?(n) && @audio[i] && @ins[i].any? { |w| moves?(w.from) }) ||
                  !joins_a_sum?(i) && @ins[i].reject(&:feedback).select { |w| moves?(w.from) }.uniq(&:from).length >= 2
              when ->(x) { scales?(x) } then false
              else !plumbing?(n) && !n.instance_of?(GraphNode::Channels) # (a bundle; Dynamics is a kind of one)
              end
          end

          # True for arithmetic that bends a wave (a power, one over it).
          def bends?(n) = n.is_a?(GraphNode::BinaryOperation) && !divisor(n)

          # True for a sum that only another sum reads (through gains): one
          # sum of everything.
          def joins_a_sum?(i)
            return false unless @nodes[i].is_a?(GraphNode::Mixer)

            loop do
              return false unless @outs[i]&.length == 1 && !@outs[i][0].feedback

              i = @outs[i][0].to
              n = @nodes[i]
              return true if n.is_a?(GraphNode::Mixer)
              return false unless scales?(n) || n.is_a?(GraphNode::Multiplier) && n.constant.is_a?(Numeric) && @ins[i].length == 1
            end
          end

          def plumbing?(n)
            return false if n.is_a?(Tone) || n.is_a?(Envelope)

            n.class.name.to_s.match?(NOTE_CLASSES) || GraphNode::Traversable.port_type_of(n) == :notes
          end

          # True if box +i+ is a module or reads one.
          def moves?(i, seen = {})
            return false if seen[i]

            seen[i] = true
            return true if real?(i) || @nodes[i].is_a?(GraphNode::FeedbackLoop::Variable)
            return false if plumbing?(@nodes[i])

            @ins[i].reject(&:feedback).any? { |w| moves?(w.from, seen) }
          end

          # The modules behind box +i+ through what folded: [[box, gain,
          # offset, feedback], ...] (what arrives is the module's wave times
          # the gain plus the offset).
          def sources_of(i, gain = 1.0, offset = 0.0, fb = false, seen = {})
            return [[i, gain, offset, fb]] if @real[i]
            return [] if seen[i] || plumbing?(@nodes[i])

            seen[i] = true
            n = @nodes[i]
            gain *= n.constant if n.is_a?(GraphNode::Multiplier) && n.constant.is_a?(Numeric)
            gain /= divisor(n) if divisor(n)
            offset += gain * number(n.constant) if n.is_a?(GraphNode::Mixer) && number(n.constant)
            if scales?(n)
              offset += gain * number(n.base)
              gain *= number(n.amount)
            end
            list = @ins[i]
            list = list.select { |w| @boxes[i].ins[w.in].name == :body } if n.is_a?(GraphNode::FeedbackLoop) # (it puts out its body)
            found = list.flat_map { |w| sources_of(w.from, gain * input_gain(i, w), 0.0, fb || w.feedback, seen) }
            # (one module heard along two paths arrives as their sum)
            found = found.group_by { |h, _, _, f| [h, f] }.map { |(h, f), l| [h, l.sum { |x| x[1] }, l.sum { |x| x[2] }, f] }
            found[0][2] += offset unless found.empty?
            found
          end

          # The gain a sum gives its input at wire +w+.
          def input_gain(i, w)
            n = @nodes[i]
            return 1.0 unless n.is_a?(GraphNode::Mixer)

            g = n[@boxes[i].ins[w.in].name.to_s[/\d+/].to_i - 1] # (input_1 is summand 0)
            number(g) || 1.0
          end

          # Module +i+ before its curve: a Hash.
          def draft(i)
            n = @nodes[i]
            rows = []
            tone = n.is_a?(Tone)
            mix = arithmetic?(n)
            input = nil
            cutoff = nil
            pitch = nil
            @boxes[i].ins.each_with_index do |s, k|
              w = @ins[i].find { |x| x.in == k }
              if w.nil?
                next if (tone && s.name == :frequency) || (s.name == :phase && s.value == '0') || s.value == '…'
                next if s.name.match?(/\Ah\d+\z/) # (a Chebyshev shaper's fifteen harmonics: its curve shows them)

                text = section_text(source_named(n, s.name), s.name)
                next if text == :written

                rows << [s.name == :constant ? (n.is_a?(GraphNode::Mixer) ? 'plus' : 'by') : s.name.to_s, text || s.value.to_s]
                next
              end
              hits = sources_of(w.from)
              wave = carried(w)
              if (s.type == :audio || mix) && !n.is_a?(Tone)
                input ||= wave
                own = input_gain(i, w)
                hits.each do |h, gain, offset, fb|
                  @cables << Cable.new(from: @pos[h], to: @pos[i], label: gain_text(gain * own, offset * own), type: s.type == :control ? :control : :audio, feedback: fb || w.feedback)
                end
                next
              end
              next if hits.empty? && %i[inputs gate trigger velocity choke reset].include?(s.name)

              cutoff = wave if s.name == :cutoff
              pitch = wave if tone && s.name == :frequency && !hits.empty?
              hits.each { |h, _, _, fb| @cables << Cable.new(from: @pos[h], to: @pos[i], row: rows.length, type: :control, feedback: fb) }
              text = hits.empty? ? section_text(@nodes[w.from], s.name) : nil
              next if text == :written

              rows << [s.name.to_s, text || knob_text(@nodes[w.from], s.name) || range_text(wave, hits.empty?)]
            end
            { index: i, node: n, kind: bends?(n) && @ins[i].length == 1 ? :shaper : kind_of(n), rows: rows, wave: heard_of(n)[0], copies: heard_of(n).drop(1), rate: @rate * (@rates[n] || 1), input: tone ? nil : input, cutoff: cutoff, pitch: pitch }
          end

          # A gain and offset folded into a cable, or nil for neither.
          def gain_text(gain, offset = 0.0)
            level =
              if (gain - 1.0).abs < 1e-6 then nil
              elsif gain > 0 then format('%+.3g dB', 20 * Math.log10(gain))
              else "×#{Wiring.number(gain + 0.0)}" # (turned over, or nothing)
              end
            [level, (format('%+.3g', offset) if offset.abs > 1e-6)].compact.join(' ').then { |t| t unless t.empty? }
          end

          # What +n+ reads as +name+: its own, or its first output's (a
          # compressor's).
          def source_named(n, name)
            [n, *(n.outputs.first(1) if n.is_a?(GraphNode::MultiOutput))].each do |x|
              src = x.respond_to?(:sources) && x.sources[name]
              return src if src
            end
            nil
          end

          # What an effect's own setting says (a BuilderSection's, a node of its
          # own where a track builds it): :written for a number as the code has
          # it, which no box says for an effect built elsewhere either; the
          # knob's value once it turned; the length of a time in beats.  Its
          # wave is not what the effect read: that reads the knob itself.  Nil
          # for anything else.
          def section_text(n, name)
            n = GraphNode.climb_tee_tree(n) if n.is_a?(GraphNode)
            n = GraphNode.climb_tee_tree(n.reads) while n.is_a?(GraphNode::FromHeld) && n.reads
            return unless n.is_a?(GraphNode::BuilderSection::Setting)

            v = n.declared_value
            return "#{Wiring.number(MB::Sound::Length.seconds(v, sample_rate: @rate))} ♪" if v.is_a?(MB::Sound::Sequence::Duration)
            v = GraphNode.climb_tee_tree(v)
            v = v.knob if v.is_a?(GraphNode::Knob::Reader)
            return :written if v.is_a?(Numeric)
            return knob_text(v, name) if v.is_a?(GraphNode::Knob)
          end

          # A setting a knob gives: the knob's name and value, or the value with
          # its unit where the name is the setting's own (+setting+), as for a
          # number the code wrote.
          def knob_text(n, setting)
            return unless n.is_a?(GraphNode::Knob)
            leaf = Session::Name[n.name].leaf
            return "#{leaf} #{Wiring.number(n.value.to_f)}" unless leaf.to_s == setting.to_s
            return n.typed_text(n.value.to_f) if n.spec.param&.type == :duration

            [Wiring.number(n.value.to_f), n.spec.unit].compact.join(' ')
          end

          # A setting while the note plays: one value, a swing, or a travel;
          # ♪ marks one the note gave.
          def range_text(wave, still)
            return '♪' if wave.nil? || wave.length == 0

            lo, hi = wave.minmax
            return "#{Wiring.number(hi)}#{' ♪' if still}" if (hi - lo).abs <= 1e-3 * [hi.abs, lo.abs, 1e-9].max

            mid = (hi + lo) / 2
            (mid - wave.mean).abs < 0.08 * (hi - lo) ? "#{Wiring.number(mid)} ± #{Wiring.number((hi - lo) / 2)}" : "#{Wiring.number(lo)}…#{Wiring.number(hi)}"
          end

          def kind_of(n)
            case n
            when Tone then :osc
            when Envelope then :env
            when GraphNode::Mixer, GraphNode::Multiplier, GraphNode::BinaryOperation then :mix
            when GraphNode::Shaper, GraphNode::Chebyshev, GraphNode::DbShaper, GraphNode::CurveShaper, GraphNode::Quantize then :shaper
            when GraphNode::FourPole then :filter
            when Filter::Delay then :delay
            when Filter::SampleWrapper then n.preview_data ? :filter : n.base_filter.is_a?(Filter::Delay) ? :delay : :scope
            else :scope
            end
          end

          def title_of(d)
            n = d[:node]
            title = GraphView.title(n)
            return ['sum', 'sum'] if n.is_a?(GraphNode::Mixer) && title == '+'
            return ['times', 'times'] if n.is_a?(GraphNode::Multiplier) && title == '×'

            hz = n.is_a?(Tone) ? n.param_info[:frequency]&.value : nil
            [hz ? "#{title} #{Wiring.number(hz.to_f)} Hz" : title, title]
          end

          # What each module becomes at the sound's outputs, for those that
          # reach one through nothing but folded gains: { box => [gain,
          # offset, that output's peak] }.
          def output_gains
            @copy.outputs.each_with_index.each_with_object({}) do |(o, channel), out|
              i = index_of(o) or next
              sources_of(i).each { |h, gain, offset, _| out[h] = [gain, offset, @peaks[channel]] if out[h].nil? || @peaks[channel] > out[h][2] }
            end
          end

          def part(d, out)
            title, name = title_of(d)
            rows = d[:rows]
            back = read_back(d)
            rows += [['time', "#{Wiring.number(back * 1000.0 / @rate)} ms"]] if back
            over = nil
            full = 1.0
            if out
              gain, offset, peak = out
              text = gain_text(gain, offset)
              rows += [['out', text]] if text
              full = 1.0 / gain.abs if gain != 0
              over = 20 * Math.log10(peak) if peak > 1.001 && gain != 0
            end
            wave = d[:wave]
            Part.new(
              title: String.new(title).freeze, name: String.new(name).freeze, kind: d[:kind],
              rows: rows.map { |r| r.map { |t| String.new(t).freeze }.freeze }.freeze,
              wave: wave, input: d[:input], pitch: d[:pitch], slow: slow?(d), curve: Curves.of(d, @at, @span), read_back: back,
              copies: d[:copies].freeze, over: over, key: @key&.call(d[:node]), full: full
            )
          end

          # The time a delay holds still at, in samples, or nil.
          def read_back(d)
            return nil unless d[:kind] == :delay

            f = d[:node].is_a?(Filter::SampleWrapper) ? d[:node].base_filter : d[:node]
            delay = f.delay.is_a?(GraphNode) ? GraphNode.climb_tee_tree(f.delay) : f.delay
            delay = delay.held_number if delay.is_a?(GraphNode::BuilderSection::Setting) && delay.declared_value.is_a?(Numeric)
            delay.is_a?(Numeric) && delay > 0 ? (delay * @rate).round : nil
          end

          # --- The window --------------------------------------------------

          # Sets @at, @span, and @period: a few periods of the note from a
          # rising zero of the module nearest the output that has one, or
          # SPAN seconds of a sound without a pitch.
          def window(drafts)
            kit = @nodes.any? { |n| n.is_a?(Drums::Kit) } # (a drum's note number is no pitch)
            freq = @copy.frequency || tone_frequency unless kit
            look_at(drafts, freq && freq >= 20 && freq < @rate / 8 ? @rate / freq : nil)
            look_at(drafts, nil) if @period && !@copy.frequency && !repeats?
          end

          def look_at(drafts, period)
            @period = period
            @span = (period ? PERIODS * period : SPAN * @rate).round.clamp(16, [@length, 16].max)
            @at = (period ? (LOOK * @rate).round : 0).clamp(0, [@length - @span, 0].max)
            return unless period

            ref = drafts.find { |d| d[:wave] && d[:kind] == :osc && !slow?(d) } || drafts.reverse.find { |d| d[:wave] && !slow?(d) }
            @at = (@at + rising(ref[:wave], @at, period.ceil)).clamp(0, [@length - @span, 0].max) if ref
          end

          # Whether the output does the same thing every period (an
          # oscillator inside noise is no pitch).
          def repeats?
            out = heard_of(@view.box_node(@copy.outputs.first))[0]
            k = @period.round
            return true if out.nil? || out.length < @at + @span + k

            a = out[@at...@at + @span]
            b = out[@at + k...@at + k + @span]
            all = Math.sqrt((a * a).sum.to_f * (b * b).sum)
            all < 1e-12 || (a * b).sum / all > 0.2
          end

          # The pitch of a graph without notes: its oscillator nearest the
          # output that is in hearing range.
          def tone_frequency
            @nodes.each do |n|
              next unless n.is_a?(Tone)

              hz = n.param_info[:frequency]&.value || resting(n.sources[:frequency])
              return hz.to_f if hz && hz.to_f >= 20
            end
            nil
          end

          # The frequency a moving one swings around: the number added to a
          # modulator, else the middle of what it read.
          def resting(source)
            return nil unless source.is_a?(GraphNode)

            n = GraphNode.climb_tee_tree(source)
            n.is_a?(GraphNode::Mixer) && n.constant.is_a?(Numeric) && n.constant >= 20 ? n.constant : heard_of(n)[0]&.median
          end

          # Slow: an envelope, or what hardly moves inside the window but
          # does over the note; in a sound without a pitch, what never
          # crosses zero (a trigger, a shaped envelope).
          def slow?(d)
            return true if d[:kind] == :env

            wave = d[:wave]
            return false if wave.nil? || wave.length < @at + @span
            return wave.min >= 0 || wave.max <= 0 unless @period

            w = wave[@at...@at + @span]
            all = wave.max - wave.min
            return false unless all > 0 && (w.max - w.min) < 0.1 * all

            above = w.ge(0).count
            above == 0 || above == w.length
          end

          def rising(wave, from, range)
            r = wave[from..[from + range, wave.length - 1].min]
            return 0 if r.length < 2

            (r[0...-1].lt(0) & r[1..].ge(0)).where.to_a.first&.succ || 0
          end
        end
      end
    end
  end
end

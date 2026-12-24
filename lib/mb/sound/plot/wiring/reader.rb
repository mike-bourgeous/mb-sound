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
            lane = 0
            2.times do
              @copy = @new_copy.call
              begin
                heard = @copy.run { listen(lane) }
                if heard == lane
                  look_into_loops(lane)
                  @snapshot = build(title)
                end
              ensure
                @copy.close
              end
              break if @snapshot

              lane = heard # (another voice played the note: listen to that one in a new copy)
            end
            raise CopyError, 'its voices changed while it was read' unless @snapshot
          end

          private

          # --- Listening ---------------------------------------------------

          # Walks the copy (a synth stands for its voice +lane+), then plays
          # it, keeping what every node puts out.  Returns the voice that
          # played.
          def listen(lane)
            synth = synth_of(@copy)
            @view = walk(@copy, synth, lane)
            @nodes = @view.nodes
            @rate = @copy.outputs.first.respond_to?(:sample_rate) ? @copy.outputs.first.sample_rate.to_f : 48000.0
            tap = Tap.new
            synth.output_tap = tap if synth
            record
            synth ? tap.loudest || lane : lane
          end

          def synth_of(copy)
            copy.outputs.flat_map { |o| o.graph }.find { |n| n.is_a?(Synth) }
          end

          def walk(copy, synth, lane)
            replace = synth && { synth => synth.lane_output_nodes[lane] }.compare_by_identity.merge!(synth.outputs.to_a.zip(synth.lane_output_nodes[lane]).to_h.compare_by_identity)
            GraphView.new(copy.outputs, max_boxes: @max, replace: replace)
          end

          # What nodes inside feedback loops put out: a loop runs a sample at
          # a time in C, where nothing can listen.  But its output is all its
          # inside needs, so in one more copy the loop's variable is given
          # that output (early by the loop's latency, which its delays make
          # up for) and its body runs as a plain graph.
          def look_into_loops(lane)
            @nodes.each_index.select { |i| @nodes[i].is_a?(GraphNode::FeedbackLoop) && @loops.key?(@nodes[i]) }.first(LOOPS).each do |i|
              loop_node = @nodes[i]
              copy = @new_copy.call
              begin
                copy.run do
                  nodes = walk(copy, synth_of(copy), lane).nodes
                  twin = nodes[i]
                  replay(twin, heard_in(loop_node), nodes) if twin.is_a?(GraphNode::FeedbackLoop)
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
            wet, dry, = loop_node.output_mix_gains
            if wet && wet != 0
              dry_in = @loops[loop_node.sources[:input]] || @loops[GraphNode.climb_tee_tree(loop_node.sources[:input])]
              out = (out - (dry_in ? joined(dry_in, 0, @done) * dry : 0)) / wet
            end
            early = loop_node.latency.to_f.round.clamp(0, @done - 1)
            early > 0 ? out[early..].concatenate(Numo::SFloat.zeros(early)) : out
          end

          def replay(twin, data, nodes)
            inside = nodes.each_index.select { |k| @waves[@nodes[k]].nil? }
            chunks = {}
            here = Hash.new(0)
            pos = 0
            inside.each do |k|
              list = []
              chunks[k] = list if tapped(nodes[k]) { |b|
                list << [pos + here[k], b]
                here[k] += b.length
              }
            end
            while pos + BLOCK <= data.length
              here.clear
              @pace&.call
              twin.variable.data = data[pos...pos + BLOCK].dup
              break unless twin.body.sample(BLOCK)

              pos += BLOCK
            end
            chunks.each { |k, l| @waves[@nodes[k]] = joined(l, @first, @length) unless l.empty? }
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
            chunks = {}.compare_by_identity
            here = {}.compare_by_identity
            loops = @nodes.grep(GraphNode::FeedbackLoop)
            keep = (loops + loops.map { |l| GraphNode.climb_tee_tree(l.sources[:input]) }).to_h { |n| [n, true] }.compare_by_identity
            @nodes.each do |n|
              list = []
              chunks[n] = list if tapped(n) { |b|
                at = here[n] || 0
                here[n] = at + b.length
                list << [@done + at, b]
              }
            end
            @done = 0
            onset = nil
            out = []
            limit = ((WAIT + NOTE) * @rate).ceil
            while @done < limit && (onset.nil? || @done < onset + (NOTE * @rate).ceil)
              here.clear
              @pace&.call
              bufs = @copy.outputs.map { |o| o.sample(BLOCK)&.dup }.compact
              break if bufs.empty?

              out << bufs.map { |b| b.is_a?(Numo::SComplex) || b.is_a?(Numo::DComplex) ? Numo::SFloat.cast(b.real) : Numo::SFloat.cast(b) }
              onset ||= @done if out.last.any? { |b| b.abs.max > SOUNDING }
              @done += BLOCK
              if onset.nil? # (nothing heard yet: only the last block is kept)
                chunks.each { |n, l| l.select! { |at, _| at >= @done - BLOCK } unless keep.key?(n) }
                out = out.last(1)
              end
            end
            raise CopyError, 'it plays nothing' if out.empty?

            @first = onset || [@done - BLOCK, 0].max
            @length = @done - @first
            @waves = {}.compare_by_identity
            chunks.each { |n, l| @waves[n] = joined(l, @first, @length) unless l.empty? }
            @loops = chunks.select { |n, l| keep.key?(n) && !l.empty? }
            @peak = out.flatten.map { |b| b.abs.max.to_f }.max
          end

          # Gives the block a copy of every buffer node +n+ (its first output,
          # when it has several) puts out from now on.  False for a node
          # nothing can listen to (a note stream).
          def tapped(n)
            n = GraphView.outputs(n).first || n if n.is_a?(GraphNode::MultiOutput) && !n.respond_to?(:spy)
            return false unless n.respond_to?(:spy) && n.respond_to?(:sample) && !n.is_a?(MIDI::Stream)

            n.spy(handle: :wiring) do |b, *|
              next unless b.is_a?(Numo::NArray) && b.length > 0

              b = b.real if b.is_a?(Numo::SComplex) || b.is_a?(Numo::DComplex)
              yield Numo::SFloat.cast(b).dup
            end
            true
          end

          def joined(list, first, length)
            wave = Numo::SFloat.zeros(length)
            list.each do |at, b|
              at -= first
              next if at < 0 || at >= length

              len = [b.length, length - at].min
              wave[at...at + len] = b[0...len]
            end
            wave.freeze
          end

          # --- The modules and cables --------------------------------------

          def build(title)
            @boxes = @view.graph.boxes
            @ins = Array.new(@nodes.length) { [] }
            @view.graph.wires.each { |w| @ins[w.to] << w }
            @outs = @view.graph.wires.group_by(&:from)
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
                         title: title && Internal.plain_copy(title.to_s), total: @nodes.length).sorted
          end

          # +drafts+ without the modules that hand on their one input as it
          # is (a kit's voice, a bundle's channel): their readers read what
          # they read.
          def without_pass_through(drafts, outs)
            loop do
              k = drafts.each_index.find { |j|
                d = drafts[j]
                ins = @cables.select { |c| c.to == j }
                %i[scope mix].include?(d[:kind]) && d[:rows].empty? && ins.length == 1 && ins[0].label.nil? && !ins[0].feedback && same?(d[:wave], drafts[ins[0].from][:wave])
              }
              return drafts unless k

              from = @cables.find { |c| c.to == k }.from
              gain = outs.delete(drafts[k][:index])
              outs[drafts[from][:index]] = [outs[drafts[from][:index]] || 0, gain].max if gain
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
              when GraphNode::Constant, GraphNode::Knob, GraphNode::FeedbackLoop, GraphNode::FeedbackLoop::Variable, GraphNode::Channels then false
              when GraphNode::Multiplier, GraphNode::Mixer, GraphNode::BinaryOperation
                !joins_a_sum?(i) && @ins[i].reject(&:feedback).select { |w| moves?(w.from) }.uniq(&:from).length >= 2
              else !plumbing?(n)
              end
          end

          # True for a sum that only another sum reads (through gains): one
          # sum of everything.
          def joins_a_sum?(i)
            return false unless @nodes[i].is_a?(GraphNode::Mixer)

            loop do
              return false unless @outs[i]&.length == 1 && !@outs[i][0].feedback

              i = @outs[i][0].to
              n = @nodes[i]
              return true if n.is_a?(GraphNode::Mixer)
              return false unless n.is_a?(GraphNode::Multiplier) && n.constant.is_a?(Numeric) && @ins[i].length == 1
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
          # feedback], ...].
          def sources_of(i, gain = 1.0, fb = false, seen = {})
            return [[i, gain, fb]] if @real[i]
            return [] if seen[i] || plumbing?(@nodes[i])

            seen[i] = true
            n = @nodes[i]
            gain *= n.constant.abs if n.is_a?(GraphNode::Multiplier) && n.constant.is_a?(Numeric)
            list = @ins[i]
            list = list.select { |w| @boxes[i].ins[w.in].name == :body } if n.is_a?(GraphNode::FeedbackLoop) # (it puts out its body)
            list.flat_map { |w| sources_of(w.from, gain, fb || w.feedback, seen) }.uniq { |h, *| h }
          end

          # Module +i+ before its curve: a Hash.
          def draft(i)
            n = @nodes[i]
            rows = []
            tone = n.is_a?(Tone)
            mix = n.is_a?(GraphNode::Mixer) || n.is_a?(GraphNode::Multiplier)
            input = nil
            cutoff = nil
            pitch = nil
            @boxes[i].ins.each_with_index do |s, k|
              w = @ins[i].find { |x| x.in == k }
              if w.nil?
                next if (tone && s.name == :frequency) || s.name == :constant || s.value == '…' || (s.name == :phase && s.value == '0')

                rows << [s.name.to_s, s.value.to_s]
                next
              end
              hits = sources_of(w.from)
              wave = @waves[@nodes[w.from]]
              if !tone && (s.type == :audio || mix)
                input ||= wave
                hits.each do |h, gain, fb|
                  @cables << Cable.new(from: @pos[h], to: @pos[i], label: gain_text(gain), type: s.type == :control ? :control : :audio, feedback: fb || w.feedback)
                end
                next
              end
              next if hits.empty? && %i[inputs gate trigger velocity choke reset].include?(s.name)

              cutoff = wave if s.name == :cutoff
              pitch = wave if tone && s.name == :frequency && !hits.empty?
              hits.each { |h, _, fb| @cables << Cable.new(from: @pos[h], to: @pos[i], row: rows.length, type: :control, feedback: fb) }
              rows << [s.name.to_s, knob_text(@nodes[w.from]) || range_text(wave, hits.empty?)]
            end
            { index: i, node: n, kind: kind_of(n), rows: rows, wave: @waves[n], input: tone ? nil : input, cutoff: cutoff, pitch: pitch }
          end

          def gain_text(g)
            (g - 1.0).abs < 1e-6 || g <= 0 ? nil : format('%+.3g dB', 20 * Math.log10(g))
          end

          # A setting a knob gives: the knob's name and value.
          def knob_text(n)
            "#{n.name.to_s.split('/').last} #{Wiring.number(n.value.to_f)}" if n.is_a?(GraphNode::Knob)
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

          # The gain from each module to the sound's outputs, for those that
          # reach one through nothing but folded gains: { box => gain }.
          def output_gains
            @copy.outputs.map { |o| @nodes.index { |n| n.equal?(folded(o)) } }.compact.uniq.flat_map { |i| sources_of(i) }
                 .each_with_object({}) { |(h, gain, _), out| out[h] = [out[h] || 0, gain].max }
          end

          def folded(o)
            @view.box_node(o)
          end

          def part(d, out_gain)
            title, name = title_of(d)
            rows = d[:rows]
            back = read_back(d)
            rows += [['time', "#{Wiring.number(back * 1000.0 / @rate)} ms"]] if back
            over = nil
            if out_gain
              text = gain_text(out_gain)
              rows += [['out', text]] if text
              over = 20 * Math.log10(@peak) if @peak > 1.001
            end
            wave = d[:wave]
            Part.new(
              title: String.new(title).freeze, name: String.new(name).freeze, kind: d[:kind],
              rows: rows.map { |r| r.map { |t| String.new(t).freeze }.freeze }.freeze,
              wave: wave, input: d[:input], pitch: d[:pitch], slow: slow?(d), curve: Curves.of(d, @at, @span, @rate), read_back: back,
              copies: [].freeze, over: over, key: @key&.call(d[:node]), full: out_gain && out_gain > 0 ? 1.0 / out_gain : 1.0
            )
          end

          # The time a delay holds still at, in samples, or nil.
          def read_back(d)
            return nil unless d[:kind] == :delay

            f = d[:node].is_a?(Filter::SampleWrapper) ? d[:node].base_filter : d[:node]
            f.delay.is_a?(Numeric) && f.delay > 0 ? (f.delay * @rate).round : nil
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
            out = @waves[@view.box_node(@copy.outputs.first)]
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
            n.is_a?(GraphNode::Mixer) && n.constant.is_a?(Numeric) && n.constant >= 20 ? n.constant : @waves[n]&.median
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

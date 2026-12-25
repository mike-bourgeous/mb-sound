module MB
  module Sound
    module Plot
      module Wiring
        # Raised when a graph can't be copied to be listened to (it reads a
        # live input, or holds something a graph document can't).
        class CopyError < StandardError; end

        # A second copy of a graph, to listen to every node of it without
        # touching the one that may be playing: the graph's own document
        # (GraphIO.dump, as saving writes it) loaded again, in a Session of
        # its own that never renders.  So it plays the same settings, seeds,
        # and clip from their start.  Live MIDI becomes one held note.
        class Copy
          # The note played for a graph whose notes come from live MIDI.
          NOTE = 45

          # The copy's outputs (one per channel), and its note's frequency
          # in Hz (nil without notes).
          attr_reader :outputs, :frequency

          def initialize(node)
            check_live(node)
            @session = private_session(node)
            text = files_from_root(GraphIO.dump(node))
            given = GraphIO.document_of(node)&.input_objects || {}
            graph = Internal.with_private_rng(0) do
              Session.with_context(session: @session) do
                GraphIO.load(text, inputs: inputs(text, given), base_dir: '/', session: @session)
              end
            end
            @outputs = Copy.outputs_of(graph)
            @files = @outputs.flat_map(&:graph).grep(FFMPEGInput).uniq(&:__id__)
            @frequency = note_frequency
          rescue GraphIO::DumpError, GraphIO::LoadError => e
            close
            why = e.message.lines.first.to_s.strip.delete_prefix('(graph document)')
            raise CopyError, why.match?(/block|trust|never allowed/) ? "it has a Ruby block a copy can't run: #{why[0, 120]}" : why[0, 160]
          rescue StandardError
            close
            raise
          end

          # Runs the block as the copy's code runs: in its session.
          def run(&block)
            Session.with_context(session: @session, &block)
          end

          def close
            @files&.each { |f| f.close if f.respond_to?(:close) }
            @files = nil
            @session&.close
            @session = nil
          end

          # The channels of +graph+, each a node.
          def self.outputs_of(graph)
            outs = graph.respond_to?(:outputs) && !graph.is_a?(GraphNode::Tee) ? GraphView.outputs(graph) : []
            outs.empty? ? [graph] : outs
          end

          private

          # A Session with the current one's tempo, key, tuning, and the
          # values of the knobs +node+ reads, on nothing that plays.
          def private_session(node)
            live = Session.existing
            t = live&.transport || Sequence.transport
            knobs = node.graph(include_tees: true).filter_map { |n|
              n = n.knob if n.is_a?(GraphNode::Knob::Reader)
              [n.name, n.value, n.spec] if n.is_a?(GraphNode::Knob)
            }.uniq(&:first)
            source = UI::PatchRender::Source.new(track: nil, clip: nil, bpm: t.bpm, bar_length: t.bar_length, key: t.key, tuning: live&.tuning, channels: 2, note: nil)
            UI::PatchRender.scope_for(UI::PatchRender::Job.new(seq: 0, key: nil, source: source, input: nil, knobs: knobs, seconds: 0), 48000)
          end

          # +text+ with the sound files it names given from the root (a
          # document names files inside its base_dir, here the root: the
          # graph has them open already).
          def files_from_root(text)
            text.gsub(/(?<!named\()"([^"\n#\\]*[.\/][^"\n#\\]*)"/) { File.file?($1) ? "\"#{File.expand_path($1).delete_prefix('/')}\"" : $& }
          end

          # What the document +text+'s named inputs read: +given+'s clips as
          # they are (values), a copy of a graph, one held note for live
          # notes.
          def inputs(text, given)
            doc = GraphIO.parse(text)
            doc.inputs.to_h do |name|
              x = given[name]
              notes = doc.input_types[name] == :notes || name == :midi
              [name, clip?(x) ? x : notes ? held_note : raise(CopyError, "it reads something made outside it (#{name})")]
            end
          end

          def clip?(x)
            x.is_a?(Sequence::Clip) || x.is_a?(Sequence::Kit)
          end

          def held_note
            feed = UI::PatchRender::NoteFeed.new
            feed.play(NOTE, 0.8, 0.45)
            @held = Notes.new(feed, sustain: false, sample_rate: 48000)
          end

          # Refuses a graph whose copy would open a sound card's input.
          def check_live(node)
            live = Copy.outputs_of(node).any? { |o|
              o.graph.any? { |n| n.is_a?(GraphNode::InputChannelSplit::InputChannelNode) && !n.original_source.is_a?(FFMPEGInput) }
            }
            raise CopyError, 'it reads a live input' if live
          end

          # The frequency of the first note the copy plays.
          def note_frequency
            number = NOTE if @held
            @outputs.flat_map { |o| o.graph }.each do |n|
              break if number
              next unless n.is_a?(MIDI::ClipSource)

              e = UI::PatchRender.first_note(n.clip)
              number = UI::PatchRender.note_number(e.value) if e
            end
            number && (Session.existing&.tuning || Tuning.default).frequency_of(number).to_f
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end

module MB
  module Sound
    module GraphNode
      class Knob
        # Where a cable of the notes' (Knob::MemberCable) enters a sound after
        # its voices: a filter that all the notes go through (`synth(...) { ...
        # }.lp4(cutoff)`), or a sound without a synth (`c.tone.saw.lp4(cutoff)`).
        # The cable has one lane there, with this in place of the lane's Synth:
        # the notes it listens to, and where they are now.  (The maintainer's
        # GK3, 2026-12-24: "a "shared" filter on a monophonic voice isn't
        # shared", and "Mapping a per-note control to a shared filter could take
        # whatever the most recent event was".)
        #
        # What the notes share is read as in a voice (the wheel, the bend, a
        # controller, channel pressure).  What each note has for itself is the
        # sounding note's where there is one voice, and the newest note's where
        # there are several (Notes::Newest).
        class SharedPlace
          # The words that are each note's own, as Notes#newest has them.
          NEWEST = { velocity: :velocity, keytrack: :key, key: :key }.freeze
          PRESSURE = %i[aftertouch pressure].freeze

          # The node the cable goes on, the stream of notes there, and the rate
          # of the graph.
          attr_reader :node, :stream, :rate

          # The place at +node+ in a sound of the nodes +all+, or nil where no
          # notes play it.  The notes are those of the synth before it, or of
          # any, else of the notes' own nodes (+inside+ holds what is in a voice
          # already, of a synth or a drum kit).
          def self.at(node, all, inside)
            synths = all.grep(MB::Sound::Synth).reject { |s| inside.key?(s) }.uniq(&:__id__)
            if synths.map { |s| s.allocator.stream.__id__ }.uniq.length > 1
              up = GraphNode.graph(node).to_h { |n| [n.__id__, true] }
              before = synths.select { |s| up.key?(s.__id__) || s.outputs.any? { |o| up.key?(o.__id__) } }
              synths = before unless before.empty?
            end
            return new(node, synth: synths[0]) unless synths.empty?

            notes = all.select { |n| n.is_a?(MB::Sound::Notes::NoteNode) && !inside.key?(n) }
            notes.empty? ? nil : new(node, notes: notes)
          end

          def initialize(node, synth: nil, notes: nil)
            @node = node
            @synth = synth
            @notes = notes
            @mono = synth.nil? || synth.lanes.length == 1
            @stream = synth.nil? ? notes[0].stream : (@mono ? synth.lanes[0] : synth.allocator.stream)
            @rate = (synth || notes[0]).sample_rate
          end

          # The source of a cable of +word+, from +notes+ (a Notes of the
          # cable's own on #stream).
          def source(notes, word)
            return notes.newest(NEWEST[word], mono: @mono) if NEWEST.key?(word)
            return MB::Sound::Notes::Aftertouch.new(notes.newest(:pressure, mono: @mono), notes.pressure, sample_rate: @rate) if PRESSURE.include?(word)

            notes.public_send(*MemberCable.source(word))
          end

          # What a Synth does for the sources of its voices' cables
          # (Synth#follow_lane): they start where the notes are now.  They need
          # no keeping there, since what is after the voices never sleeps apart.
          def follow_lane(_idx, nodes, _reader)
            now = @synth ? @synth.stream_time : @notes.select { |n| n.sample_rate == @rate }.map(&:cursor).max || @notes[0].cursor
            nodes.each { |n| n.join(now) }
            self
          end

          def unfollow_lane(*) = self
          def follow_handover(*) = self
          def rewire_lane(_idx, _node) = yield
          def lane_graphs = nil

          # True until it has played: a cable is there from the first sample.
          def asleep?(_idx, _node) = @synth ? !@synth.rendered? : @notes.none?(&:read?)
          def rendered_frames = @synth&.rendered_frames
          def rendered_lately? = @synth.nil? || @synth.rendered_lately?
        end
      end
    end
  end
end

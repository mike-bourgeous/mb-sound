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
          # notes play it.  The notes are those of the synth whose voices all
          # read it, of the one before it, or of any, else of the notes' own
          # nodes (+inside+ holds what is in a voice already, of a synth or a
          # drum kit).
          def self.at(node, all, inside) = Finder.new(all, inside).at(node)

          # .at for several nodes of one sound: what it looks for in +all+ is
          # found once.
          class Finder
            def initialize(all, inside)
              @all = all
              @inside = inside
              @lanes = {}.compare_by_identity
            end

            def at(node)
              synths = @synths ||= @all.grep(MB::Sound::Synth).reject { |s| @inside.key?(s) }.uniq(&:__id__)
              synths.each do |s|
                lanes = lanes_of(s)[node]
                return SharedPlace.new(node, synth: s, lanes: lanes) if lanes
              end
              if synths.map { |s| s.allocator.stream.__id__ }.uniq.length > 1
                up = GraphNode.graph(node).to_h { |n| [n.__id__, true] }
                before = synths.select { |s| up.key?(s.__id__) || s.outputs.any? { |o| up.key?(o.__id__) } }
                synths = before unless before.empty?
              end
              return SharedPlace.new(node, synth: synths[0]) unless synths.empty?

              @notes ||= @all.select { |n| n.is_a?(MB::Sound::Notes::NoteNode) && !@inside.key?(n) }
              @notes.empty? ? nil : SharedPlace.new(node, notes: @notes)
            end

            private

            # { node => [the voices of +synth+ that have it] }
            def lanes_of(synth)
              @lanes[synth] ||= synth.lane_graphs.each_with_index.with_object({}.compare_by_identity) { |(g, i), h| g.each { |n| (h[n] ||= []) << i } }
            end
          end
          private_constant :Finder

          # Answers #at(node) as .at does, for the sound of +all+ and +inside+.
          def self.finder(all, inside) = Finder.new(all, inside)

          # +lanes+ are the voices of +synth+ that read +node+, if it is no
          # later than they are (nil after them).
          def initialize(node, synth: nil, notes: nil, lanes: nil)
            @node = node
            @synth = synth
            @notes = notes
            @lanes = lanes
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
          # (Synth#follow_lane): they start where the notes are now.  After the
          # voices they need no keeping there, since nothing there sleeps apart;
          # what the voices read is kept in time by the synth.
          def follow_lane(_idx, nodes, reader)
            return @synth.follow_lane(lanes[0], nodes, reader) && self if @lanes

            now = @synth ? @synth.stream_time : @notes.select { |n| n.sample_rate == @rate }.map(&:cursor).max || @notes[0].cursor
            nodes.each { |n| n.join(now) }
            self
          end

          def unfollow_lane(_idx, nodes)
            lanes.each { |l| @synth.unfollow_lane(l, nodes) } if @lanes
            self
          end

          def follow_handover(_idx, node, old, new)
            @synth.follow_handover(lanes[0], node, old, new) if @lanes
            self
          end

          # (every voice that reads the node has what it keeps in step looked
          # at again)
          def rewire_lane(_idx, node, &)
            (lanes || []).reduce(-> { yield }) { |change, i| -> { @synth.rewire_lane(i, node, &change) } }.call
          end

          def lane_graphs = nil
          def graph_of(_at) = nil

          # The lanes of the voices that all read the node, or nil: those there
          # are now (more may join, or some leave: Synth::Growth).
          def lanes = @lanes && @synth.voice_list.select { |v| v.node_ids.key?(@node.__id__) }.map(&:lane)

          # The notes to start from (MIDI::Allocator#notes_now).
          def notes_now(_idx) = @synth ? @synth.notes_now : @notes.map(&:notes_now).max_by(&:length)

          # True until it has played: a cable is there from the first sample.
          def asleep?(_idx, node)
            return @notes.none?(&:read?) unless @synth
            return !@synth.rendered? unless @lanes

            lanes.all? { |l| @synth.asleep?(l, node) }
          end

          def rendered_frames = @synth&.rendered_frames
          def rendered_lately? = @synth.nil? || @synth.rendered_lately?
        end
      end
    end
  end
end

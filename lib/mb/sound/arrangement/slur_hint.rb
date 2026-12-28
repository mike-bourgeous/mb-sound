module MB
  module Sound
    class Arrangement
      # What a one-voice sound does with notes that a transform made to
      # overlap: an echo, or an arpeggio with a long gate.  They are joined, so
      # an envelope that falls to nothing goes on through them, and the line is
      # one note that dies away (midi.md, "How notes meet").  That is the rule,
      # and nobody wrote a slide: the console says it once for each track, with
      # the word that strikes them (the maintainer, 2026-12-27, of `.echo` on
      # one voice).  Nothing is said of `~` or `.legato(1)`, which were meant.
      module SlurHint
        # Notes of a clip looked at, at most.
        MOST = 512

        # The first of envelopes +graph+'s one-voice sounds have that falls to
        # nothing and goes on through joined notes without having said so, or
        # nil: where every envelope that makes the volume does.
        def self.envelope(graph)
          outs = graph.respond_to?(:outputs) ? graph.outputs : Array(graph)
          notes = GraphNode.graphs(outs.grep(GraphNode)).grep(Notes::NoteEnvelope).map(&:notes).uniq(&:__id__)
          notes.select(&:mono_voice?).each do |n|
            all = n.volume_envelopes
            next if all.empty? || !all.all? { |e| e.legato_mode.nil? && e.goes_on? && e.struck_seconds.finite? }
            return all.first
          end
          nil
        end

        # True if notes of +clip+ that a transform made (their lengths are
        # their own: Sequence::Event's +legato+ false) sound into others.
        def self.slurred?(clip)
          return false unless clip.is_a?(Sequence::Clip)
          events = (clip.looping? ? clip.events_for(0) : clip.events).first(MOST)
          return false unless events.any? { |e| e.legato == false }

          starts = events.map(&:start).uniq.sort
          starts << starts[0] + clip.length if clip.looping?
          events.any? { |e|
            next if e.legato != false || e.slid
            at = starts.bsearch { |s| s > e.start }
            at && at <= e.start + e.sounds
          }
        end

        private

        # Says so, once a track, where +clip+ is slurred on +name+'s sound
        # (+graph+, or what plays).  Never raises: it is only a hint.
        def slur_hint(name, clip, graph = nil)
          return if !MB::Sound.live? || Session.context&.replaying? || TrackKnobs.loading?
          return if @slurs_said.key?(name) || !SlurHint.slurred?(clip)
          env = SlurHint.envelope(graph || @session.player_graph(name)) or return

          @slurs_said[name] = true
          knob = env.cell_of(:legato)&.name || Session::Name.param(name, :"env/legato")
          $stdout.puts "\e[2mtrack #{name.inspect}: its notes run into each other (an echo, a long gate), and one voice plays them as one that dies away: " \
                       ".legato(false) on its envelope strikes each, and slides still slide: turn #{knob.to_sym.inspect}, false\e[0m"
        rescue StandardError => e
          warn "track #{name.inspect}: couldn't look at how its notes meet (#{e.class}: #{e.message})"
        end
      end

      include SlurHint
    end
  end
end

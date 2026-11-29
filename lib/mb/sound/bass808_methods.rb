module MB
  module Sound
    # The melodic 808 (melodic-808-1, 2026-11-29; see Bass808 and
    # design/notes/library.md, The melodic 808).  MB::Sound extends itself
    # with this module.
    module Bass808Methods
      # A melodic 808 bass (Bass808) playing +source+: the TR-808 kick's
      # body struck at each note's pitch, falling onto it, ringing while
      # held, gliding into notes that start while another is held (slides:
      # `~A1`).  +name+ is a preset (:trap_808 by default;
      # Bass808.preset_names: :trap_808, :dirty_808, :jungle_808,
      # :clean_808).  +source+ is a Clip, Notes, MIDI file or stream (nil
      # for live MIDI), or a pitch (a Note or MIDI number) for one half
      # note.  Settings override the preset's (see Bass808's params: decay,
      # release, glide, punch, sweep, drive, tone, click, retrigger, level;
      # numbers or nodes such as knobs).  +seed+ seeds the Synth's lane
      # (drawn when nil, as graph documents record; the voice itself has no
      # randomness).  Alias #melodic808.
      #
      #     play bass808(seq(E1.n4, E1.n8, (~G1).n8, A1.n2))     # a slide into A1
      #     play bass808(E1, :dirty_808)                         # one note
      #     play bass808(:jungle_808, A1)                        # (either order)
      #     track :bass, seq(E1.n2, (~A1).n4, G1.n4).loop, L.inst.trap_808
      #     play bass808(clip, decay: 1.5, glide: 0.15, drive: 0.7)
      #     play bass808(E1, punch: 12.st)                       # the strike starts an octave up (punch: 1)
      def bass808(source = nil, name = :trap_808, seed: nil, **settings)
        source, name = name, source if source.is_a?(Symbol)
        name = :trap_808 if name.nil?
        source = Bass808.note_clip(source) if source.is_a?(Note) || source.is_a?(Integer)
        source ||= midi
        Bass808.build(source, name, seed: seed, **settings)
      end
      alias melodic808 bass808
    end
  end
end

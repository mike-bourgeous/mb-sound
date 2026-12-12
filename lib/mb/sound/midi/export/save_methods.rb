module MB
  module Sound
    module MIDI
      module Export
        # Sequence::Clip#save_midi (Seqs, grid rows, generators, captures,
        # imported clips).
        module ClipSave
          # Writes this clip to the MIDI file +path+ (a Standard MIDI File,
          # format 1 at 960 PPQN; see MIDI::Export for what each mark
          # becomes), as a clip track plays it from its start: one cycle of
          # a loop (+cycles:+ more, or +bars:+ bars of the session meter or
          # a Duration such as 8.bars; generators and variations make each
          # cycle anew), at the session tempo (+bpm:+ another) and meter,
          # on channel 1, or 10 for a drum grid's row (+channel:+ counted
          # from 1, +drums: true+), the track named for the clip (+name:+).
          # An existing file stays unless +overwrite: true+.  Returns an
          # Export::Result (it prints what was written).
          #
          #     riff = seq(A2, ~C3, !E3, G3).n16.loop
          #     riff.save_midi('riff.mid')
          #     L.gen.acid_bass.save_midi('acid.mid', bars: 8)
          #     midi_clip('riff.mid')       # back as a clip
          def save_midi(path, cycles: nil, bars: nil, channel: nil, drums: nil, name: nil, bpm: nil, overwrite: false)
            Export.save_clip(path, self, cycles: cycles, bars: bars, channel: channel, drums: drums, name: name, bpm: bpm, overwrite: overwrite)
          end
        end

        # Sequence::Kit#save_midi (drum grids).
        module KitSave
          # Writes this kit's rows (stacked, Kit#to_clip) to the MIDI file
          # +path+ as one drum track on channel 10, each row on its own
          # note (the GM drum or the grid's map; see Clip#save_midi for the
          # options).  `midi_kit('beat.mid')` reads it back.
          #
          #     grid(16, kick: 'x...x...', snare: '....x...', hat: 'x.x.x.x.').loop.save_midi('beat.mid')
          def save_midi(path, **options)
            Export.save_kit(path, self, **options)
          end
        end

        # MIDI::Stream#save_midi.
        module StreamSave
          # Writes a clip's stream through its transforms
          # (`riff.stream.echo(1.n8, 3)`, `.arp(:up, 16)`, `.transpose(7)`)
          # to the MIDI file +path+: the stream is made again from the clip
          # (this one is never read), for one cycle of the clip, +cycles:+,
          # or +bars:+ (see Clip#save_midi for the other options).  Live
          # input and streams of MIDI files raise.
          def save_midi(path, **options)
            Export.save_stream(path, self, **options)
          end
        end

        # Notes#save_midi.
        module NotesSave
          # Writes the stream these notes play (Notes#stream; see
          # Stream#save_midi) to the MIDI file +path+.
          def save_midi(path, **options)
            Export.save_stream(path, stream, **options)
          end
        end

        # Take#save_midi.
        module TakeSave
          # Writes the MIDI the session's inputs read during the take (the
          # take's MIDI log, #midi: what was played on keyboards and
          # controllers, as played) to the MIDI file +path+: one track per
          # input, at the timeline's positions (bar N of the file is bar N
          # of the session) with the session's tempo map and meters.  See
          # Export.save_take.
          #
          #     t = take
          #     # ... play ...
          #     t.save_midi('played.mid')
          def save_midi(path, name: nil, overwrite: false)
            Export.save_take(path, midi, session.transport, name: name, overwrite: overwrite)
          end
        end

        # Take::Replay#save_midi.
        module ReplaySave
          # Writes the replay's MIDI log (a saved take's `r.midi` rows) to
          # the MIDI file +path+ like Take#save_midi, with the tempo and
          # meters the take started with (tempo lines typed during the take
          # aren't followed).
          def save_midi(path, name: nil, overwrite: false)
            Export.save_take(path, midi_events, Export.replay_transport(@start), name: name, overwrite: overwrite)
          end
        end

        # Library::Entry#save_midi (L.gen entries).
        module EntrySave
          # Saves the clip or beat a generator entry makes (its default
          # settings; `L.gen.acid_rhythm.(seed: 4)` makes another to save),
          # the track named for the entry, beats on channel 10 (see
          # Clip#save_midi for the options).  Other entries raise: what
          # plays them is a song.
          #
          #     L.gen.acid_rhythm.save_midi('acid.mid', bars: 8)
          def save_midi(path, name: nil, **options)
            unless kind == :generator
              raise ArgumentError, "#{head_path} is #{kind == :instrument ? 'an' : 'a'} #{kind}: save_midi saves what a generator makes (L.gen), " \
                                   "a clip, or a song that plays it (save_midi('song.mid', bars: 8) { ... })"
            end
            value = call
            raise ArgumentError, "#{head_path} made a #{value.class}, which save_midi can't save" unless value.respond_to?(:save_midi)
            # (beats make clips of drum notes: channel 10)
            options = { drums: true }.merge(options) if family == :beat || tags.include?(:drums)
            value.save_midi(path, name: name || self.name.to_s, **options)
          end
        end

        Sequence::Clip.include(ClipSave)
        Sequence::Kit.include(KitSave)
        Stream.include(StreamSave)
        MB::Sound::Notes.include(NotesSave)
        MB::Sound::Take.include(TakeSave)
        MB::Sound::Take::Replay.include(ReplaySave)
        Library::Entry.include(EntrySave)
      end
    end
  end
end

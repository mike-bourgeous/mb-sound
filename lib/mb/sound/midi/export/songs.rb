module MB
  module Sound
    module MIDI
      module Export
        # An offline render that writes a MIDI file of what a song's tracks
        # played instead of audio (MidiMethods#save_midi): the render
        # (PlaybackMethods#render's window options: +bars:+, +from:+,
        # +to:+, +preroll:+) calls #attach with its Session, sets #origin
        # where a window starts, asks #done? every buffer, and calls
        # #finish with the frame where it ended.
        class SongJob
          # The Result, once written.
          attr_reader :result

          # +path+: the MIDI file; +stop_at_jump+: end where the timeline
          # first jumps back (a looping flow, once through);
          # +one_section+: end where the next section pass starts;
          # +channels+, +name+: see Recorder#write.
          def initialize(path, stop_at_jump:, one_section: false, channels: :tracks, name: nil)
            @path = path
            @stop_at_jump = stop_at_jump
            @one_section = one_section
            @channels = channels
            @name = name
            @recorder = nil
            @origin = 0
            @result = nil
          end

          def attach(session)
            @recorder = Recorder.new(session, stop_at_jump: @stop_at_jump)
            @recorder.origin = @origin
          end

          def origin=(frame)
            @origin = frame
            @recorder.origin = frame if @recorder
          end

          def done?
            return false unless @recorder
            @recorder.done? || (@one_section && !next_section_frame.nil?)
          end

          def finish(end_frame)
            stop = @one_section && next_section_frame
            end_frame = stop if stop && stop < end_frame
            @result = @recorder.write(@path, end_frame, channels: @channels, name: @name)
          end

          # Where the second section pass of the window starts, or nil.
          def next_section_frame
            @recorder.section_starts.find { |f| f > @origin }
          end
        end

        # A render output that keeps nothing (the render's audio isn't
        # needed); prints as the MIDI file it stands for.
        def self.sink(path, channels: 2, sample_rate: 48000)
          out = NullOutput.new(channels: channels, sample_rate: sample_rate, sleep: false)
          label = path.to_s
          out.define_singleton_method(:to_s) { label }
          out.define_singleton_method(:inspect) { label }
          out
        end

        # The Ruby that loads the current set (+arrangement+'s tracks,
        # scenes, knobs, and flow) into a render (GraphIO.dump; its
        # warnings print), or raises if it has no flow.
        def self.set_text(arrangement)
          unless TransportMethods.loaded_flow(arrangement)
            raise ArgumentError, 'save_midi: no flow to play (flow do ... end, or demo); ' \
                                 "give the song as a block (save_midi('song.mid', bars: 16) { ... }) or a clip (save_midi 'riff.mid', riff)"
          end
          GraphIO.dump(arrangement)
        end

        # Loads set document +text+ into the current Session (a render's)
        # and plays its flow from the start.
        def self.play_set(text)
          session = Session.current
          doc = GraphIO.load(text, session: session)
          form = (doc.respond_to?(:form) && doc.form) || TransportMethods.loaded_flow(session.arrangement)
          raise ArgumentError, 'save_midi: the set has no flow to play' unless form
          MB::Sound.play_form(form)
        end
      end
    end
  end
end

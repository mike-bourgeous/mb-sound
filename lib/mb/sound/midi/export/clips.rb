module MB
  module Sound
    module MIDI
      module Export
        # Saving clips, kits, and streams (Sequence::Clip#save_midi,
        # Sequence::Kit#save_midi, Stream#save_midi, Notes#save_midi): the
        # events a MIDI::ClipSource sends when the clip plays from its
        # start, read at one tempo, so loops, generators, variations,
        # controller lanes, and marks come out as they play (the same
        # source tracks play clips through).
        module_function

        # Writes +clip+ (a Sequence::Clip) to the MIDI file +path+ (see
        # Sequence::Clip#save_midi for the options).  Returns a Result.
        def save_clip(path, clip, cycles: nil, bars: nil, channel: nil, drums: nil, name: nil, bpm: nil, overwrite: false)
          check_path(path, overwrite)
          transport = transport_for(bpm)
          drums = !Sequence::Kit.row_name(clip).nil? if drums.nil?
          ch = channel_of(channel, drums)
          length = length_for(clip.length, cycles, bars, transport)
          source = ClipSource.new(clip, channel: ch, transport: transport)
          rows = stream_rows(Stream.new(source), length, clip.length, transport)
          name ||= clip.respond_to?(:named?) && clip.named? ? clip.name.to_s : File.basename(path.to_s, '.*')
          write(path, tracks: [Track.new(name: name, channel: ch, rows: rows, drums: drums)],
                      tempos: [[0r, transport.bpm]], meters: [[0r, transport.bar_length]], length: length)
        end

        # Writes +kit+ (a Sequence::Kit: a grid) as one drum track
        # (Kit#to_clip: every row stacked, on channel 10 unless
        # +channel:+).  Returns a Result.
        def save_kit(path, kit, drums: true, name: nil, **options)
          clip = kit.to_clip or raise ArgumentError, 'save_midi: the kit has no rows'
          name ||= kit.named? ? kit.name.to_s : nil if kit.respond_to?(:named?)
          save_clip(path, clip, drums: drums, name: name, **options)
        end

        # Writes +stream+ (a MIDI::Stream made from a clip's #stream through
        # transforms: echo, arp, transpose, ...) to +path+: the stream is
        # made again from its clip and transforms (Stream#lineage), so the
        # one given (perhaps playing) is never read.  +cycles:+ counts the
        # clip's loops (one by default), +bars:+ bars.  Returns a Result.
        def save_stream(path, stream, cycles: nil, bars: nil, channel: nil, drums: nil, name: nil, bpm: nil, overwrite: false)
          check_path(path, overwrite)
          lineage = stream.lineage
          root = lineage&.root
          unless root.is_a?(ClipSource)
            why = lineage.nil? ? "it can't be made again (live input, a merge, or a transform given a block)" : 'it reads a MIDI file (that file is one already)'
            raise ArgumentError, "save_midi: this stream can't be saved: #{why}; save the clip it plays (clip.save_midi), or render the song (save_midi 'song.mid') { ... }"
          end

          transport = transport_for(bpm)
          clip = root.clip
          drums = !Sequence::Kit.row_name(clip).nil? if drums.nil?
          ch = channel_of(channel, drums)
          length = length_for(clip.length, cycles, bars, transport)
          copy = Stream.new(ClipSource.new(clip, channel: root.channel, transport: transport))
          lineage.steps.each { |step, args, kwargs| copy = copy.public_send(step, *args, **kwargs) }
          rows = stream_rows(copy, length, clip.length, transport)
          name ||= clip.respond_to?(:named?) && clip.named? ? clip.name.to_s : File.basename(path.to_s, '.*')
          write(path, tracks: [Track.new(name: name, channel: ch, rows: rows, drums: drums)],
                      tempos: [[0r, transport.bpm]], meters: [[0r, transport.bar_length]], length: length)
        end

        # Rows of +stream+ from its start for +length+ whole notes, read
        # on +transport+ (a constant tempo), plus note-offs up to one more
        # +cycle+ later (notes still sounding at the end keep their length).
        def stream_rows(stream, length, cycle, transport)
          tail = MB::M.max(cycle.to_r, 1r)
          reader = stream.reader(at: 0r)
          events = reader.events(0r, transport.seconds_of(length + tail))
          events.map { |e| Row.new(pos: transport.whole_notes_of(e.time), event: e, flam: flam_of(e, nil, transport), source: 0) }
        ensure
          reader&.close
        end

        # Whole notes between a flam-marked note-on's grace note and its
        # hit (its mark's own seconds, or +lead+, the kit's spacing, or
        # Drums::Machine::DEFAULT_FLAM for a plain mark), at +transport+'s
        # tempo; nil for other events.
        def flam_of(e, lead, transport)
          return nil unless e.flam && e.note_on?
          seconds = e.flam == true ? (lead || Drums::Machine::DEFAULT_FLAM) : e.flam
          transport.whole_notes_of(seconds.to_r)
        end

        # A Transport at +bpm+ (else the current transport's tempo) and the
        # current meter.
        def transport_for(bpm)
          current = Sequence.current_transport
          Sequence::Transport.new(bpm: bpm || current.bpm, bar_length: current.bar_length)
        end

        # The wire's channel number (MIDI::Channel.of) for +channel+
        # (counted from 1), else channel 10 for drums and 1 otherwise.
        def channel_of(channel, drums)
          return Channel.of(channel) if channel
          drums ? 9 : 0
        end

        # The length (whole notes) to save of a clip +cycle+ whole notes
        # long: +cycles+ of it, +bars+ (a number of bars of +transport+'s
        # meter, or a Duration), else one cycle.
        def length_for(cycle, cycles, bars, transport)
          raise ArgumentError, 'save_midi: give cycles: or bars:, not both' if cycles && bars
          length =
            if bars
              bars.is_a?(Numeric) ? Sequence::Duration.rational(bars) * transport.bar_length : Sequence::Duration.whole_notes(bars)
            elsif cycles
              raise ArgumentError, "save_midi: cycles: is a positive number (got #{cycles.inspect})" unless cycles.is_a?(Numeric) && cycles > 0
              cycles.to_r * cycle.to_r
            else
              cycle.to_r
            end
          raise ArgumentError, "save_midi: nothing to save (a length of #{RubyValue.to_ruby(length)} whole notes)" unless length > 0
          length
        end

        # Checks that +path+ names a MIDI file, and that it may be written.
        def check_path(path, overwrite)
          unless path.is_a?(String) || path.is_a?(Pathname)
            raise ArgumentError, "save_midi takes a file name ending in .mid (got #{path.inspect})"
          end
          unless path.to_s.downcase.end_with?('.mid', '.midi')
            raise ArgumentError, "save_midi: #{path} is not a MIDI file name (end it in .mid)"
          end
          raise IOMethods::FileExists.new(path.to_s) if !overwrite && File.exist?(path.to_s)
        end
      end
    end
  end
end

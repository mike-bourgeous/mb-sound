module MB
  module Sound
    module MIDI
      module Export
        module_function

        # Writes the MIDI a take's session inputs read (Take#midi,
        # Take::Replay#midi_events: +rows+, a Hash from input name, nil
        # for the default input, to [epoch, pos, bytes] rows) to +path+, one
        # track per input, the messages as played (their own channels), at
        # their timeline positions, so bar N of the file is bar N of the
        # session.  +transport+ gives the tempo map and meters.  A take that
        # jumped on the timeline (a seek or a flow's goto: a new epoch)
        # plays each later epoch after the one before, from the bar line
        # after its last event (where on the old timeline the jump happened
        # isn't in the log).  Returns a Result.
        def save_take(path, rows, transport, name: nil, overwrite: false)
          check_path(path, overwrite)
          epochs = rows.each_value.flat_map { |list| list.map { |epoch, _pos, _bytes| epoch } }.uniq.sort
          raise ArgumentError, 'save_midi: the take holds no MIDI (its session read none since it started)' if epochs.empty?

          # Each epoch's offset on the file's timeline
          offsets = {}
          last_end = nil
          epochs.each do |ep|
            positions = rows.each_value.flat_map { |list| list.filter_map { |e, pos, _| pos.to_r if e == ep } }
            first = positions.min
            last = positions.max
            if last_end.nil?
              offsets[ep] = 0r
            else
              start_bar = transport.bar_position(transport.bar_at(first).floor)
              offsets[ep] = last_end - start_bar
            end
            last_end = transport.next_bar_line(last + offsets[ep])
            last_end += transport.bar_length(last + offsets[ep]) if last_end <= last + offsets[ep]
          end
          length = last_end

          tracks = rows.map do |input, list|
            out = []
            list.each do |ep, pos, bytes|
              p = pos.to_r + offsets[ep]
              Event.parse_all(bytes.is_a?(String) ? bytes : Array(bytes)).each do |e|
                out << Row.new(pos: p, event: e, flam: nil, source: 0) if e.bytes && e.type != :system && e.type != :sysex
              end
            end
            Track.new(name: (input || 'MIDI in').to_s, channel: nil, rows: out, drums: false)
          end

          map = transport.tempo_map
          tempos = []
          epochs.each_with_index do |ep, i|
            from = offsets[ep]
            to = i + 1 < epochs.length ? offsets[epochs[i + 1]] : length
            tempos.concat(tempo_rows(map, from - offsets[ep], to - offsets[ep]).map { |pos, bpm| [pos + offsets[ep], bpm] })
          end
          meters = transport.meters.filter_map { |m| [m.pos.to_r.clamp(0r, length), m.bar_length] if m.pos.to_r < length }
          meters = [[0r, transport.bar_length(0r)]] if meters.empty?
          write(path, tracks: tracks, tempos: tempos, meters: meters, length: length, name: name)
        end

        # [pos, bpm] rows of tempo map +map+ from +from+ to +to+ whole
        # notes: each step, and a ramp's tempo every 16th note.
        def tempo_rows(map, from, to)
          rows = []
          pos = from.to_r
          while pos < to
            rows << [pos, map.bpm_at(pos)]
            nxt = map.next_break(pos)
            nxt = [nxt, pos + 1/16r].compact.min if map.varying_at?(pos)
            break if nxt.nil? || nxt <= pos
            pos = nxt
          end
          rows
        end

        # A Transport with a Take::Replay's start state (+start+: bpm,
        # tempo map rows, bar length, meters).
        def replay_transport(start)
          t = Sequence::Transport.new(bpm: start[:bpm], bar_length: start[:bar_length])
          (start[:meters] || []).each { |pos, len| t.meter(len, at: pos) }
          t.tempo_map = Sequence::TempoMap.from_rows(start[:tempo_map]) if start[:tempo_map]
          t
        end
      end
    end
  end
end

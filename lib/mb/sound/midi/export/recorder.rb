module MB
  module Sound
    module MIDI
      module Export
        # Records what a Session's players read from their MIDI streams
        # while it renders, for a MIDI file of a song (MidiMethods#save_midi
        # renders the song offline with one): one track per player name
        # (a set track), with what its graph actually played (scenes,
        # swaps, launches, generators, clip and stream transforms, fills),
        # on one linear timeline: positions count the whole notes the
        # timeline moved through, so a flow's gotos and seeks play on in
        # the file instead of going back.  The conductor gets every tempo
        # the render played (a ramp's tempo cells), the meters, and a
        # marker where each pass of a section starts.
        #
        # The Session calls it (Session#midi_export): #player_started when
        # a player starts (its graph's streams get a spy), #player_retired
        # when one stops being read (its held notes end there), and
        # #span_done after each span (the timeline's tempo, meter, and
        # moves).  A graph's streams are those a node other than a stream
        # reads (a Synth's input, a Notes node's, a MIDI out's), but not a
        # Synth's lanes (Allocator::Lane); players whose graphs read none
        # (audio, samples, plain graphs) are listed as skipped.
        class Recorder
          # The session frame where the file starts (a render window's
          # first frame; 0 by default).
          attr_accessor :origin

          # The session frame where the timeline first jumped back (a
          # flow's goto), or nil.
          attr_reader :jump_frame

          # Where the jump went: a timeline position (whole notes) for a
          # seek, a section name for a flow's goto.
          attr_reader :jump_to

          # +stop_at_jump+ (true): #done? once the timeline jumps back (a
          # looping flow played once through).
          def initialize(session, stop_at_jump: true)
            @session = session
            @rate = session.output.sample_rate.to_r
            @origin = 0
            @stop_at_jump = stop_at_jump
            @jump_frame = nil
            @jump_to = nil
            @spans = [] # [frame, count, linear start, advance, per_sample, bar_length]
            @linear = 0r # (the linear position where the next span starts)
            @last_end = nil # [frame, timeline position] where the last span ended
            @meter_marks = [] # [linear position, bar_length] inside spans
            @streams = {}.compare_by_identity # stream => source id
            @source_serial = {} # source id => the serial of the player reading it
            @source_lead = {} # source id => its clip source's flam lead (seconds) or nil
            @source_held = {} # source id => { [channel, note] => true }
            @source_rows = {} # source id => its player name's rows
            @rows = {} # name => [[frame, event, flam frames or nil, source id]]
            @order = [] # names, in the order they first started
            @skipped = {} # name => why
            @drums = {}
            @marks = MixReport::SectionMarks.new(session)
            @max_pass = nil # ([instruction index, pass] of the song form's furthest pass)
            @form_end_frame = nil # (where the song form played its end)
            @frame = 0 # (where the last span ended)
            session.midi_export = self
          end

          # The session frames where section passes started (a song form's;
          # MixReport::SectionMarks).
          def section_starts
            @marks.boundaries.map(&:first)
          end

          # The session frame where the song form played its end
          # (Form::Playback#end_pos), or nil.
          attr_reader :form_end_frame

          # True once the timeline jumped back with +stop_at_jump+, or the
          # song form has ended.
          def done?
            (@stop_at_jump && !@jump_frame.nil?) || (!@form_end_frame.nil? && @frame >= @form_end_frame)
          end

          # Stops recording (removes the spies and the Session's hook).
          def detach
            @streams.each_key { |s| s.clear_spies(handle: self) }
            @session.midi_export = nil if @session.midi_export.equal?(self)
          end

          # Called by Session#start_player for each new player +p+.
          def player_started(p)
            name = p.name
            return if Session::Name.monitored(name) || Session::Name.cued(name)

            nodes = p.input.respond_to?(:graph) ? p.input.graph(include_tees: true) : []
            streams = Recorder.frontier(nodes)
            @order << name unless @order.include?(name)
            if streams.empty?
              @skipped[name] ||= 'no MIDI notes in its graph (audio, samples, or a plain graph)' unless @rows.key?(name)
              return
            end

            @skipped.delete(name)
            @drums[name] = true if Recorder.drums?(nodes, streams)
            list = (@rows[name] ||= [])
            streams.each do |s|
              id = @streams[s]
              if id.nil?
                id = @streams[s] = @streams.length + 1
                @source_lead[id] = Recorder.flam_lead(s)
                @source_held[id] = {}
                @source_rows[id] = list
                s.spy(handle: self) { |e, stamp| note(list, id, e, stamp) }
              end
              @source_serial[id] = p.serial
            end
          end

          # Called by Session#retire when player +p+ stops being read at
          # session frame +frame+: the notes its streams hold end there.
          def player_retired(p, frame)
            @source_serial.each do |id, serial|
              next unless serial == p.serial
              held = @source_held[id]
              next if held.empty?
              list = @source_rows[id]
              held.each_key { |c, n| list << [frame, Event.note_off(n, channel: c), nil, id] }
              held.clear
            end
          end

          # Called by Session#render_span after each span: +count+ frames
          # from session frame +frame+, the timeline from +from+ to +to+
          # (whole notes; equal when it stood still), +per_sample+ whole
          # notes per frame (the span's tempo).
          def span_done(frame, count, from, to, per_sample)
            t = @session.transport
            if @last_end && from != @last_end[1] && from < @last_end[1] && @jump_frame.nil?
              @jump_frame = frame
              @jump_to = from
            end
            @last_end = [frame + count, to]

            advance = to - from
            bar_length = t.bar_length(from)
            last = @spans.last
            if last && last[0] + last[1] == frame && last[2] + last[3] == @linear && last[4] == per_sample && last[5] == bar_length && (last[3] > 0) == (advance > 0)
              last[1] += count
              last[3] += advance
            else
              @spans << [frame, count, @linear, advance, per_sample, bar_length]
            end
            if advance > 0
              t.meters.each do |m|
                @meter_marks << [@linear + (m.pos - from), m.bar_length] if m.pos > from && m.pos < to
              end
            end
            seen = @marks.boundaries.length
            @marks.note(frame, count, pos: from)
            note_form_jump if @marks.boundaries.length > seen
            note_form_end(frame, count, from, per_sample) if @form_end_frame.nil?
            @linear += advance
            @frame = frame + count
          end

          # A section pass just started (the last SectionMarks boundary): a
          # pass of an earlier instruction of the form than one already
          # played is a goto back (forms don't move the timeline back for
          # gotos; they play on), which ends a looping flow's one time
          # through.
          def note_form_jump
            pb = @session.arrangement.playback
            return unless pb&.index

            key = [pb.index, pb.pass || 1]
            if @max_pass && (key <=> @max_pass) <= 0 && @jump_frame.nil?
              @jump_frame = @marks.boundaries.last[0]
              @jump_to = pb.section
            end
            @max_pass = key if @max_pass.nil? || (key <=> @max_pass) > 0
          end

          # Notes the frame where the song form ended, once its end
          # position is in or before the span (+count+ frames from +frame+,
          # from timeline position +from+ at +per_sample+).
          def note_form_end(frame, count, from, per_sample)
            pb = @session.arrangement.playback
            e = pb&.end_pos
            return unless e

            k = e <= from ? 0 : Sequence::Transport.frame_at(e, from, per_sample)
            @form_end_frame = frame + k if k < count || e <= from
          end

          # The linear position (whole notes) of session frame +frame+.
          def linear(frame)
            i = @spans.bsearch_index { |s| s[0] + s[1] > frame } || (@spans.length - 1)
            return 0r if i.nil? || i < 0
            s = @spans[i]
            k = frame - s[0]
            k = 0 if k < 0
            k = s[1] if k > s[1]
            s[3] > 0 ? s[2] + k * s[3] / s[1] : s[2]
          end

          # Writes what was recorded from #origin up to session frame
          # +end_frame+ (or where the timeline jumped back) to +path+.
          # +channels+: :tracks gives each track its own channel (drums
          # 10, the others 1, 2, 3, ... skipping 10), :keep the channels
          # the clips sent.  +name+ names the conductor track.  Returns a
          # Result.
          def write(path, end_frame, channels: :tracks, name: nil)
            detach
            end_frame = @jump_frame if @stop_at_jump && @jump_frame && @jump_frame < end_frame
            end_frame = @form_end_frame if @form_end_frame && @form_end_frame < end_frame
            start = linear(@origin)
            length = linear(end_frame) - start
            window = ->(f) { f >= @origin && f < end_frame }

            tempos = []
            meters = []
            @spans.each do |f, c, lin, _adv, per_sample, bar_length|
              next if f + c <= @origin || f >= end_frame
              pos = [lin - start, 0r].max
              tempos << [pos, Sequence::TempoMap.bpm_of(per_sample * @rate)]
              meters << [pos, bar_length]
            end
            @meter_marks.each { |lin, bl| meters << [lin - start, bl] if lin > start && lin - start < length }
            meters.sort_by!.with_index { |(pos, _), i| [pos, i] }
            markers = @marks.boundaries.filter_map { |f, label| [linear(f) - start, label] if window.(f) }

            melodic = 0
            tracks = @order.filter_map do |n|
              rows = @rows[n]
              next if rows.nil? || rows.empty?

              drums = @drums[n] || false
              ch =
                case channels
                when :keep then nil
                when :tracks
                  if drums
                    9
                  else
                    c = melodic % 15
                    melodic += 1
                    c >= 9 ? c + 1 : c
                  end
                else
                  raise ArgumentError, "save_midi: channels: is :tracks or :keep (got #{channels.inspect})"
                end
              list = rows.each_with_index.sort_by { |r, i| [r[0], i] }.filter_map { |(f, e, flam, id), _i|
                next if f < @origin
                next if f >= end_frame && !e.note_off?
                pos = linear(f) - start
                flam_wn = flam && (pos - (linear(f - flam) - start))
                Row.new(pos: pos, event: e, flam: flam_wn, source: id)
              }
              Track.new(name: n.to_s, channel: ch, rows: list, drums: drums)
            end
            skipped = @skipped.map { |n, why| [n.to_s, why] }
            silent = tracks.select { |t| t.rows.none? { |r| r.event.note_on? } }.map(&:name)
            Export.write(path, tracks: tracks, tempos: tempos, meters: meters, markers: markers, length: length, name: name,
                               skipped: skipped + silent.map { |n| [n, 'played no notes in the window'] })
          end

          # The streams among graph +nodes+ that something other than a
          # stream reads (see the class description).
          def self.frontier(nodes)
            found = []
            nodes.each do |n|
              next if n.is_a?(Stream) || n.is_a?(Source) || !n.respond_to?(:sources)
              srcs = n.sources
              vals = srcs.is_a?(Hash) ? srcs.values : Array(srcs)
              vals.each do |s|
                next unless s.is_a?(Stream) && !s.is_a?(Allocator::Lane)
                found << s unless found.any? { |x| x.equal?(s) }
              end
            end
            found
          end

          # The source at the root of +stream+ (through its transforms).
          def self.root_source(stream)
            s = stream
            8.times do
              src = s.source
              return src unless src.is_a?(Transform)
              s = src.parent or return nil # (a merge has several roots)
            end
            nil
          end

          # True if a graph (+nodes+, reading +streams+) plays drums: drum
          # voices, a sampler on a drum map, or grid rows.
          def self.drums?(nodes, streams)
            return true if nodes.any? { |n| n.is_a?(Drums::Voice) || (n.is_a?(GraphNode::SamplerVoice) && n.instrument.respond_to?(:drum_map) && n.instrument.drum_map) }
            streams.any? { |s|
              src = s.source
              case src
              when Transform::Merge then drums?([], src.inputs)
              when Transform then drums?([], [src.parent])
              when ClipSource then !Sequence::Kit.row_name(src.clip).nil?
              end
            }
          end

          # The flam lead (seconds) of +stream+'s clip source, if it plays
          # flams early (ClipSource#play_flams_early), else nil.
          def self.flam_lead(stream)
            src = root_source(stream)
            src.is_a?(ClipSource) ? src.flam_lead : nil
          end

          private

          # Keeps event +e+ (stamped +stamp+) of source +id+ in +list+ if
          # the player reading it now is the one it was started for.
          def note(list, id, e, stamp)
            return unless stamp
            # (what the keys play isn't the song's; a key can end a note of it)
            return if e.live && !(e.note_off? && @source_held[id].key?([e.channel, e.note]))

            rp = @session.reading_player
            return unless rp && rp.serial == @source_serial[id]

            frame = stamp.frame
            flam = nil
            if e.flam && e.note_on?
              lead = @source_lead[id]
              seconds = e.flam == true ? (lead || Drums::Machine::DEFAULT_FLAM) : e.flam
              flam = (seconds * @rate).round
              # (sent early by the spacing: the hit is on its step)
              frame += flam if lead
            end
            held = @source_held[id]
            if e.note_on?
              held[[e.channel, e.note]] = true
            elsif e.note_off?
              held.delete([e.channel, e.note])
            end
            list << [frame, e, flam, id]
          end
        end
      end
    end
  end
end

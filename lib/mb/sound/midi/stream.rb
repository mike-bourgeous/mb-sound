module MB
  module Sound
    module MIDI
      # Reads a MIDI Source once for any number of readers, like a Tee does
      # for samples.  Each Reader has its own cursor in Rational seconds of
      # stream time; when a reader asks for events past what has been read,
      # the stream reads the source up to there, and it drops events once
      # every reader has passed them.  Readers may run at different sample
      # rates or buffer sizes, since they ask in seconds.
      #
      # Transforms (#channel, #transpose, #sustain, #velocity_curve,
      # #bend_range) return new Streams that read this one through their own
      # reader, so the original stream is unchanged and each transform runs
      # once for all of its readers.
      #
      # The root stream (the one reading a Source directly) keeps track of
      # each channel's pitch bend range from RPN 0 messages (2 semitones
      # until one arrives) and stores it in every :bend Event's +bend_range+
      # (see Event#bend_semitones and #bend_range).
      #
      # Streams take part in graph traversal (#sources, #graph, #draw) so
      # MIDI nodes show up in graph views and Session finds a ClipSource's
      # timeline, but they are not GraphNodes: they have no audio output and
      # no sample rate (so sample rate changes pass them by), and the audio
      # DSL methods don't apply to them.
      #
      # Example:
      #     stream = MB::Sound::MIDI::Stream.new(MB::Sound::MIDI::FileSource.new('song.mid'))
      #     bass = stream.channel(2).transpose(-1.oct).reader
      #     bass.next(800r / 48000)   # events for the first 800-sample buffer
      class Stream
        include GraphNode::Nameable
        include GraphNode::Traversable

        # The (frozen) result of a read without events.
        NO_EVENTS = [].freeze

        # One consumer's view of a Stream, with its own cursor.  Create with
        # Stream#reader.
        class Reader
          # The Stream being read.
          attr_reader :stream

          # Stream time (Rational seconds) up to which this reader has read.
          attr_reader :cursor

          def initialize(stream, cursor)
            @stream = stream
            @cursor = cursor.to_r
          end

          # Returns the events with times in [+from+, +to+) seconds and moves
          # the cursor to +to+.  +from+ may be after the cursor (skipping
          # events) but not before it.  Late events from a live source can
          # have times before +from+; they are moved to the time they
          # arrived (see Stream).  The Array is frozen (readers of the same
          # range may share it).
          def events(from, to)
            @stream.read_for(self, from.to_r, to.to_r)
          end

          # Returns the events in the next +duration+ seconds (e.g.
          # `count.to_r / sample_rate`) and advances the cursor.
          def next(duration)
            events(@cursor, @cursor + duration.to_r)
          end

          # True once the source has ended and this reader has read every
          # event.
          def ended?
            @stream.ended_for?(self)
          end

          # The stream's Stream#generation, which changes when the content
          # jumps (seek, restart, timeline jumps, clip swaps).
          def generation
            @stream.generation
          end

          # The stream time of the last event, or nil (see Source#music_end).
          def music_end
            @stream.music_end
          end

          # Stops following the stream, so it no longer keeps events for
          # this reader.
          def close
            @stream.remove_reader(self)
            self
          end

          # Used by Stream.
          def cursor=(time)
            @cursor = time
          end
        end

        # Keeps each channel's pitch bend range from RPN 0 (MSB = semitones,
        # LSB = cents) and adds it to :bend Events.  Used by root streams
        # and Stream#bend_range.
        #
        # Which parameter Data Entry goes to follows ParamDecoder::Selection,
        # the decoder's own rule (midi-params-1), so the two never disagree.
        # The data itself applies at once and an MSB keeps the cents (not
        # the decoder's window and "an MSB resets the LSB"): bend ranges
        # stay exactly as they were (a question for the maintainer in the
        # midi-params-1 report).
        class BendTracker
          def initialize(range)
            @default = range
            @selections = ParamDecoder::Selection.new
            reset
          end

          # Forgets RPN selections and per-channel ranges.
          def reset
            @ranges = Array.new(16) { @default }
            @selections.reset
          end

          # Returns +event+, with the bend range added to bend events, after
          # following its RPN messages.
          def process(event)
            ch = event.channel
            return event unless ch && ch < 16

            case event.type
            when :bend
              return event.with(bend_range: @ranges[ch])

            when :cc
              n = event.note
              if n == 6
                if @selections.rpn?(ch, 0)
                  cents = (@ranges[ch] * 100) % 100
                  @ranges[ch] = event.raw + Rational(cents, 100)
                end
              elsif n == 38
                @ranges[ch] = @ranges[ch].floor + Rational(event.raw, 100) if @selections.rpn?(ch, 0)
              else
                @selections.follow(ch, n, event.raw)
              end
            end

            event
          end
        end

        # Returns a Stream reading +obj+: a Source, a Stream (returned as-is),
        # a Sequence::Clip (ClipSource), a grid Sequence::Kit (its rows
        # stacked, Kit#to_clip), a MIDIFile, a MIDI filename (FileSource; a
        # .jsonl MIDI event log: EventLogSource), a
        # live MIDI::Input (LiveSource), or anything with #to_midi_stream
        # (e.g. MB::Sound::Notes, whose stream is used).
        def self.for(obj)
          return obj.to_midi_stream if obj.respond_to?(:to_midi_stream)

          case obj
          when Stream then obj
          when Source then new(obj)
          when Input then new(LiveSource.new(obj))
          when Sequence::Clip then new(ClipSource.new(obj))
          when Sequence::Kit then new(ClipSource.new(obj.to_clip))
          when String then new(EventLog.path?(obj) ? EventLogSource.new(obj) : FileSource.new(obj))
          when MIDIFile then new(FileSource.new(obj))
          else raise ArgumentError, "Cannot make a MIDI stream from #{obj.inspect}"
          end
        end

        # Returns a Stream of live MIDI input: a LiveSource reading a new
        # MIDI::Input connected to +:connect+ (part of a source's name, or nil
        # for a port to connect to later), with +options+ for LiveSource.new
        # (+:timing+, +:output+, +:latency+) and MIDI::Input.new.  Close it
        # with `stream.source.close`.
        #
        #     MB::Sound::MIDI::Stream.live(connect: 'Launchkey', output: out)
        def self.live(connect: nil, **options)
          new(LiveSource.new(connect: connect, **options))
        end

        # The Source (or transform) this stream reads.
        attr_reader :source

        # Stream time (Rational seconds) up to which the source has been
        # read.
        attr_reader :read_to

        # +source+ is a Source.  Pass +:bend_range+ (an Interval or
        # semitones) to change the default bend range of a root stream.
        #
        # Root streams decode RPNs, NRPNs, and 14-bit controller pairs
        # into :param Events beside the controllers (MIDI::ParamDecoder,
        # #param_decoder): +:window+ (seconds an MSB waits for its LSB,
        # ParamDecoder::WINDOW by default), +:pairs+ (controllers 0..31
        # always decoded with n + 32), +:detect+ (false: pairs only when
        # opted in); +params: false+ decodes nothing (a Session input's
        # taps, whose input already did).
        def initialize(source, bend_range: Event::DEFAULT_BEND_RANGE, params: true, window: ParamDecoder::WINDOW, pairs: nil, detect: true)
          @source = source
          @read_to = source.position
          @log = []
          @readers = ObjectSpace::WeakMap.new
          @bends = source.is_a?(Transform) ? nil : BendTracker.new(Interval.semitones(bend_range))
          @params = source.is_a?(Transform) || !params ? nil : ParamDecoder.new(window: window, pairs: pairs, detect: detect)
          # (a live source whose stamps are coarser than arrival widens the
          # window by that much; see LiveSource#stamp_quantum)
          @params_window = @params&.window
          @stamp_quantum = nil
          # Set while reading (here so every stream has one instance
          # variable layout; see GraphNode::IvarPreset)
          @last_from = @last_to = @last_events = nil
          @advance_from = @advance_to = @advance_count = @advance_rate = @advance_step = @advance_forward = nil
          @graph_node_name = nil
          # Set by #spy
          @take_over = @handed = nil # (see #take_over)
          @standing = @standing_epoch = nil # (see #standing_from)
          @played_on = false # (see #played_on)
          @spies = nil
          @spy_frame = nil
          @spy_base = nil
          @spy_from = nil
          @spy_session = nil
          # How it was made (see #lineage, stream_lineage.rb)
          @lineage = nil
        end

        # Calls the block with each event this stream reads from its
        # source, once per event however many readers it has, as
        # +|event, stamp|+:
        # - +event+: the MIDI::Event as the stream's readers get it (a
        #   frozen Data: type, channel, note, value, velocity, raw, bytes (a
        #   frozen String), time (Rational stream seconds), bend_range,
        #   legato, pitch, flam, length_hint (a Duration or nil)); the same
        #   object the readers share, safe to keep.
        # - +stamp+: a Session::Stamp (frozen Data: frame (Integer), pos
        #   (Rational whole notes), bar_length, meter_pos, meter_bar; #bar,
        #   #beat, #to_s "bar:beat") of the exact frame and timeline
        #   position the event lands on while a Session renders, nil outside
        #   one.
        # Spies run on the render thread: queue what they get for a painter,
        # never draw there.  Pass +:handle+ to remove the spy later with
        # #clear_spies.  Returns self.
        #
        #     notes = []
        #     midi.stream.spy { |e, at| notes << [e, at] if e.type == :note_on }
        def spy(handle: nil, &block)
          raise ArgumentError, 'Pass a block to receive events' unless block
          ((@spies ||= {})[handle] ||= []) << block
          self
        end

        # Removes the spies added with +handle+ (or all of them).
        def clear_spies(handle: nil)
          return self unless @spies
          handle ? @spies.delete(handle) : @spies.clear
          @spies = nil if @spies.empty?
          self
        end

        # Returns a new Reader starting at +:at+ seconds, or by default where
        # the slowest current reader is (or where the source has been read
        # to, if there are no readers).
        def reader(at: nil)
          at ||= min_cursor || @read_to
          Reader.new(self, at).tap { |r| @readers[r] = true }
        end

        # The Source this stream reads: a clip's or file's source, live
        # input, or a Transform of another stream (Transform#parent).
        def source
          @source
        end

        # The MIDI::ParamDecoder making this stream's :param Events (a
        # transform's: its root stream's), or nil if it decodes nothing.
        #
        # (Not #params: that is Traversable's parameter list.)
        #
        #     midi_stream.param_decoder.pair(1)   # CC 1 with 33 as one 14-bit value
        def param_decoder
          return @params if @params || !@source.is_a?(Transform)
          parent = @source.parent
          parent.respond_to?(:param_decoder) ? parent.param_decoder : nil
        end

        # Counts content jumps (see Source#generation).
        def generation
          @source.generation
        end

        # Where the latest of them was (see Source#jumped_at).
        def jumped_at = @source.jumped_at

        # Restarts the root source (see Source#restart).  Every stream
        # reading that source sees the jump.
        def restart
          @source.restart
          self
        end

        # Seeks the root source to +time+ seconds of content (see
        # Source#seek).
        def seek(time)
          @source.seek(time)
          self
        end

        # True once the source has ended and every reader has read every
        # event.
        def ended?
          @source.ended? && (@log.empty? || @log.last.time < (min_cursor || @read_to))
        end

        # The stream time of the last event, or nil (see Source#music_end).
        def music_end
          @source.music_end
        end

        # The note to chase after the latest content jump, or nil (see
        # Source#chase; transforms pass it through).
        def chase
          @source.chase
        end

        # The first note of the content, or nil (see Source#first_note).
        def first_note
          @source.first_note
        end

        # The number of events read from the source and not yet passed by
        # every reader.
        def pending_count
          @log.length
        end

        # Returns a stream with only events on +channels+ (an Integer from 1
        # to 16, or an Array or Range of them).  Channels count from 1, as
        # on synths (drums are channel 10; MIDI::Channel).  System and
        # sysex events pass through.
        def channel(channels)
          Stream.new(Transform::Channel.new(self, channels))
        end

        # Returns a stream with only the notes (note-ons, note-offs, poly
        # pressure) of the given note numbers (Integers, Ranges, or Notes);
        # channel-wide events (controllers, bend, chokes) pass through.  For
        # routing drum notes to drum voices (see MB::Sound::Drums), or
        # splitting a keyboard.
        #
        #     stream.keys(36)              # GM kick drum
        #     stream.keys(42, 44)          # closed and pedal hi-hats
        #     stream.keys(C2..B2)          # one octave
        def keys(*notes)
          Stream.new(Transform::Keys.new(self, notes))
        end

        # Returns a stream with note numbers (including poly pressure)
        # shifted by +step+: scale degrees of +:scale+ (chromatic by
        # default, so plain numbers are semitones), an Interval (`7.st`,
        # `-1.oct`), or an Array of them added together (see
        # Transform::Steps).  Notes between scale notes keep their distance
        # from the scale note below.  Notes outside 0..127 or between
        # semitones are kept but have no MIDI bytes.
        #
        #     stream.transpose(12)
        #     stream.transpose(2, scale: :minor, root: :a)   # up a diatonic third
        def transpose(step, scale: nil, root: nil, **options)
          if Param.param?(step)
            # A moving step (a knob, cc, clip, ...) read at each note-on;
            # note-offs follow their notes (Transform::MovingTranspose)
            return Stream.new(Transform::MovingTranspose.new(self, step, scale: scale, root: root, **options))
          end
          raise ArgumentError, "unknown keywords: #{options.keys.map(&:inspect).join(', ')}" unless options.empty?
          Stream.new(Transform::Transpose.new(self, step, scale: scale, root: root))
        end

        # Returns a stream with piano pedals applied to the notes, the only
        # place sustain is handled in the new MIDI design:
        # - Sustain (CC 64 >= 64) holds note-offs until the pedal lifts.
        # - Sostenuto (CC 66 >= 64) holds only the notes sounding (keys down
        #   or held by sustain) when it went down.
        # - Soft (CC 67 >= 64) multiplies note-on velocities by +:soft+
        #   (0.7 by default, about -3 dB for linear velocity).
        # A note struck again while it is held gets its held note-off just
        # before the new note-on.  All sound off (CC 120) and reset
        # controllers (CC 121) release every held note at once (121 also
        # lifts the pedals).  The pedal CCs pass through unchanged.
        def sustain(soft: Transform::Sustain::SOFT_VELOCITY)
          Stream.new(Transform::Sustain.new(self, soft: soft))
        end

        # Returns a stream where a note-on for a key already held on its
        # channel first ends the held note (a note-off at the same time),
        # and the note-off that would have ended the older note is dropped,
        # so the output never has overlapping notes on one key.  This is
        # +same_key: :restrike+ for readers without an Allocator (Notes on
        # real-time input; see Allocator and Source#realtime_input?): a
        # keyboard that dropped a note-off is fixed by pressing the key
        # again.  All notes off (CC 123-127) forgets the channel's notes.
        def restrike
          Stream.new(Transform::Restrike.new(self))
        end

        # Returns a stream with note-on velocities (0..1) passed through a
        # curve: an exponent (1 is linear, 2 softer, 0.5 louder), a Range
        # (0..1 mapped linearly onto it, e.g. 0.4..0.9 to compress), or a
        # block (or Proc) from velocity to velocity.  Results are clamped
        # to 0..1.  See also #vel (a fixed velocity).
        #
        #     stream.velocity_curve(2)
        #     stream.velocity_curve(0.5..1.0)
        #     stream.velocity_curve { |v| 0.3 + 0.7 * v }
        def velocity_curve(curve = 1, &block)
          Stream.new(Transform::VelocityCurve.new(self, block || curve))
        end

        # Returns a stream whose :bend events have a bend range of +interval+
        # (an Interval or semitones, e.g. `12.st`) until an RPN 0 message on
        # their channel sets another.  See Event#bend_semitones.
        def bend_range(interval)
          Stream.new(Transform::BendRange.new(self, interval))
        end

        # Has this stream, new in a rebuilt graph, go on for one whose readers
        # hold the notes +held+ ({ [channel, note] => count }; Session::Carry):
        # at its first read a note that it has in progress too plays on, one
        # that it hasn't ends, and one of its own starts.
        # +seconds+ is how far back it looks for what is still to come
        # (#past_seconds; the most that any stream of its source asks for).
        def take_over(held, seconds = past_seconds)
          @take_over = [held, seconds]
          self
        end

        # The events that #take_over made, or nil.
        attr_reader :handed

        # What this stream would have sent before stream time +time+ if it had
        # been there, at least the notes in progress then and what came in the
        # last +seconds+ (Transform#past).
        def past(time, seconds)
          return standing(time).select(&:note_on?) if @played_on
          @source.respond_to?(:past) ? @source.past(time, seconds) : []
        end

        # True once anything has read this stream.
        def read? = !@last_to.nil?

        # Says that this stream was there before the graph that asks for its past
        # (Session::Carry): what it sent is what was heard.
        def played_on = @played_on = true

        # How long after a note the transforms of this stream may still send
        # something of it (seconds).
        def past_seconds
          return 0 unless @source.is_a?(Transform)
          @source.past_seconds + @source.sources.each_value.grep(Stream).map(&:past_seconds).max.to_f
        end

        # A transform's input stream, skipping the transform itself (it
        # shows as this stream's name), except for transforms that follow
        # the timeline (Transform::Timeline), which a Session must find.
        # True if the stream is fed from a real-time input (see
        # Source#realtime_input?).
        def realtime_input?
          @source.respond_to?(:realtime_input?) && @source.realtime_input?
        end

        # Port type of the output (see GraphNode::Traversable#port_type).
        def port_type
          :notes
        end

        # MIDI controllers read by the moving parameters (MIDI::Param, e.g.
        # `cc(1)`) of the transforms making this stream, up through every
        # stream they read (see MIDI::ControlMap).
        def param_control_specs
          seen = {}.compare_by_identity
          todo = [self]
          specs = []
          until todo.empty?
            st = todo.pop
            next if seen[st]
            seen[st] = true
            src = st.source
            next unless src.is_a?(Transform)
            specs.concat(src.param_control_specs)
            src.sources.each_value { |v| todo << v if v.is_a?(Stream) }
          end
          specs.uniq
        end

        def sources
          unless @source.is_a?(Transform)
            # A steered generator clip's knobs (documents' knob headers,
            # Sessions adopting them; see Generative::Steer)
            nodes = @source.respond_to?(:param_nodes) ? @source.param_nodes : []
            return { source: @source } if nodes.empty?
            return { source: @source, **nodes.each_with_index.to_h { |n, i| [:"param_#{i + 1}", n] } }
          end
          @source.is_a?(Sequence::TimelineNode) ? { transform: @source } : @source.sources
        end

        def to_s
          @source.is_a?(Transform) ? "MIDI #{@source}" : "MIDI Stream"
        end

        # Returns +time+ (Rational seconds) plus +count+ samples at
        # +sample_rate+, exactly.  The readers of one stream (e.g. the nodes
        # of a Notes instance) advance from the same time by the same
        # buffer, so the last result is shared instead of each reader
        # allocating its own Rational.
        def advance(time, count, sample_rate)
          # (identity first: readers pass back the time this returned)
          return @advance_to if time.equal?(@advance_from) && count.equal?(@advance_count) && sample_rate.equal?(@advance_rate)

          if count != @advance_count || sample_rate != @advance_rate
            @advance_count = count
            @advance_rate = sample_rate
            @advance_step = Rational(count) / sample_rate.to_r
            @advance_forward = count >= 0
            @advance_from = nil
          end

          unless @advance_from && @advance_from == time
            @advance_from = time
            @advance_to = Stream.shared_advance(time, @advance_step)
          end

          @advance_to
        end

        # +time+ + +step+, shared by every Stream advancing from the same
        # time by the same step (a Session's streams all read from one time:
        # 11-27 streams per buffer gave 11-27 equal Rationals; alloc-2).  Two
        # entries, each a frozen [time, step, sum] replaced whole, so another
        # thread's read never sees a half-written one.
        def self.shared_advance(time, step)
          a = @shared_a
          return a[2] if a && a[0].eql?(time) && a[1].eql?(step)
          b = @shared_b
          return b[2] if b && b[0].eql?(time) && b[1].eql?(step)

          sum = time + step
          @shared_b = a
          @shared_a = [time, step, sum].freeze
          sum
        end
        @shared_a = nil
        @shared_b = nil

        # Used by Reader#events.
        def read_for(reader, from, to)
          # A reader reading on from its cursor by the step #advance just
          # gave (the usual read) passes the checks without comparing times
          unless from.equal?(reader.cursor) && from.equal?(@advance_from) && to.equal?(@advance_to) && @advance_forward
            raise ArgumentError, "MIDI read must not end (#{to}) before it starts (#{from})" if to < from
            raise ArgumentError, "MIDI reader already read up to #{reader.cursor} (asked from #{from})" if from < reader.cursor
          end

          # Readers asking for the range just read (e.g. the nodes of one
          # Notes instance, each reading the same buffer) share its events.
          # Still valid: later fills only add events at or after +to+, and
          # drops only remove events before the slowest reader's cursor.
          if @last_events && ((from.equal?(@last_from) && to.equal?(@last_to)) || (@last_from == from && @last_to == to))
            reader.cursor = to
            return @last_events
          end

          fill(to)

          log = @log
          if log.empty? || log[0].time >= to
            # Nothing logged before +to+, so nothing to read or drop (no
            # reader is past it; drop's reader scan allocates)
            events = NO_EVENTS
            past = false
          else
            start = log.bsearch_index { |e| e.time >= from } || log.length
            stop = log.bsearch_index { |e| e.time >= to } || log.length
            events = start == stop ? NO_EVENTS : log[start...stop].freeze
            past = true
          end
          @last_from = from
          @last_to = to
          @last_events = events

          reader.cursor = to
          drop if past
          events
        end

        # What stands on this stream at +time+ (see Standing), for a node that
        # begins to read there.
        def standing(time) = standing_from(@read_to).before(time)

        # The controllers that stand on this stream as far as it was read.
        def standing_controls = standing_from(@read_to).controls

        # (see Source#standing_epoch)
        def standing_epoch = @source.standing_epoch

        # Used by Reader#ended?.
        def ended_for?(reader)
          @source.ended? && (@log.empty? || @log.last.time < reader.cursor)
        end

        # Used by Reader#close.
        def remove_reader(reader)
          @readers.delete(reader)
          drop
        end

        private

        # At the first read after #take_over: the note-offs and note-ons that
        # take the notes +held+ to those this stream has in progress at +from+.
        def notes_taken_over(from)
          held, seconds = @take_over
          @take_over = nil
          left = held.dup
          now = {}
          past(from, seconds).each { |e|
            key = [e.channel, e.note]
            if e.note_on? then (now[key] ||= []) << e
            elsif e.type == :note_off && (list = now[key])
              list.shift
              now.delete(key) if list.empty?
            end
          }
          starts = now.flat_map { |key, list|
            n = MB::M.min(left[key] || 0, list.length)
            left[key] -= n if n > 0
            list.drop(n).map { |e| e.at(from) }
          }
          left.flat_map { |(channel, note), n| Array.new(n) { Event.note_off(note, channel: channel, time: from) } } + starts
        end

        # Reads the source up to +to+ seconds.
        def fill(to)
          return if to.equal?(@read_to) || to <= @read_to

          from = @read_to
          if @take_over
            @handed = notes_taken_over(from)
            @log.concat(@handed)
            standing_from(from).note(@handed)
            call_spies(@handed, from) if @spies
          end
          events = @source.read(from, to)
          @read_to = to
          widen_params_window if @params && @source.respond_to?(:stamp_quantum)

          if events.empty?
            # (a half whose window ends in this read goes out in it)
            return unless @params&.pending?
            events = @params.decode(events, to)
            return if events.empty?
            @log.concat(events)
            standing_from(from).note(events)
            call_spies(events, from) if @spies
            return
          end

          # Late events (from live sources) play where they arrived
          events = events.map { |e| e.time < from ? e.at(from) : e } if events.any? { |e| e.time < from }
          events = events.each_with_index.sort_by { |e, idx| [e.time, idx] }.map(&:first) unless sorted?(events)
          events = events.map { |e| @bends.process(e) } if @bends
          events = @params.decode(events, to) if @params

          @log.concat(events)
          standing_from(from).note(events)
          call_spies(events, from) if @spies
        end

        # The Standing of this stream, which begins at +time+ with what stands
        # on its source then (a transform's parent; the Session's input), and
        # anew when its source forgot that (a take's start:
        # Session::MidiInput#reset_pairs!).
        def standing_from(time)
          epoch = @source.standing_epoch
          return @standing if @standing && @standing_epoch == epoch

          @standing_epoch = epoch
          @standing = Standing.new.note(@source.standing_controls.map { |e| e.at(time - BEFORE) })
        end

        BEFORE = 1/1_000_000r
        private_constant :BEFORE

        # Sets the parameter decoder's window to the stream's window plus
        # the live source's stamp quantum when that changed.
        def widen_params_window
          q = @source.stamp_quantum
          return if q.equal?(@stamp_quantum) || q == @stamp_quantum
          @stamp_quantum = q
          @params.window = @params_window + q
        end

        # Gives +events+ (read from stream time +from+) to the spies (see
        # #spy), stamped on the Session frame they land on: the frame the
        # player reading the stream starts the span on (the span's first
        # frame, or a later one for a player starting or waking partway
        # through it: Session#player_frame) plus their offset from the
        # stream time read first in that span (readers read whole spans at
        # a time).
        def call_spies(events, from)
          span = MB::Sound::Session.span
          if span
            if @spy_frame != span.frame || !span.session.equal?(@spy_session)
              @spy_frame = span.frame
              @spy_session = span.session
              @spy_from = from
              # (midi-export-1: a player launched partway through a span
              # read its first events from there, stamped that much early)
              @spy_base = (span.session.player_frame || span.frame) - span.frame
            end
            # (exact: a Float rate times a Rational time floors to the
            # sample before an edge that lands on a whole sample)
            rate = span.sample_rate.to_r
          end

          events.each do |e|
            stamp = span && span.stamp(@spy_base + [((e.time - @spy_from) * rate).floor, 0].max)
            @spies.each_value do |list|
              list.each do |s|
                s.call(e, stamp)
              rescue => err
                warn "Stream spy #{s} raised #{MB::U.highlight(err)}"
              end
            end
          end
        end

        def sorted?(events)
          i = 1
          while i < events.length
            return false if events[i - 1].time > events[i].time
            i += 1
          end
          true
        end

        # The earliest reader cursor, or nil if there are no readers.
        def min_cursor
          min = nil
          @readers.each_key do |r|
            c = r.cursor
            min = c if min.nil? || c < min
          end
          min
        end

        # Drops events that every reader has passed.
        def drop
          return if @log.empty?

          horizon = min_cursor || @read_to
          count = @log.bsearch_index { |e| e.time >= horizon } || @log.length
          # (one at a time: Array#shift(n) returns a new Array)
          while count > 0
            @log.shift
            count -= 1
          end
        end
      end
    end
  end
end

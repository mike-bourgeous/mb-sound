require 'weakref'

module MB
  module Sound
    class Session
      # The keys of one track: its synth reads its clip and what the MIDI
      # inputs aimed at it play, together (one synth per track; the
      # maintainer, 2026-12-22: "Do we absolutely need two copies of the
      # track?  On a normal daw the clips and midi input would get
      # interleaved and share a single synth").  A track's graph is built
      # with its Hands (Hands.building), so each MIDI::ClipSource on the
      # track's clip has a Port that adds the keys to the clip's notes.
      # Arming, disarming, `design`, and undo then only #aim the inputs
      # (Arrangement::OneSynth): nothing is built, and nothing that sounds is
      # touched.  With no input aimed, a source reads its clip alone.
      #
      # What is held down ends on the track where it began: a note's
      # note-off, a pedal's release, and a bent wheel's or pressed
      # aftertouch's way back go to the track that had it, also after the
      # input is aimed elsewhere, and keys already down when it gets here are
      # not this track's.  A pedal, wheel, or aftertouch standing off its
      # rest when the input gets here is played here too (the pedal is down,
      # whichever track the next key plays).
      #
      # #follow reads the inputs once a span, after its changes landed and
      # before any graph renders, so an aim takes effect on its frame at any
      # buffer size.  To its Ports a Hands is a MIDI input (a
      # MidiInput::Tap reads it: #span, #holding?).
      class Hands
        NONE = [].freeze

        # Items (what an event holds down, an Integer as MidiInput::Tap.item)
        # of a channel's bend and aftertouch.
        BEND_ITEMS = MidiInput::Tap::PEDAL_ITEMS + (16 << 7)
        PRESSURE_ITEMS = BEND_ITEMS + 16

        # How far from its center a wheel still rests (of 8192: a worn one
        # rests a little off), and aftertouch from 0.
        BEND_REST = 64
        PRESSURE_REST = 2

        # The item event +e+ holds, moves, or lets go; :notes_off for all of a
        # channel's notes; nil for what just happens.
        def self.item(e)
          case e.type
          when :bend then BEND_ITEMS + (e.channel.to_i & 15)
          when :channel_pressure then PRESSURE_ITEMS + (e.channel.to_i & 15)
          when :poly_pressure then ((e.channel.to_i & 15) << 7) | (e.note.to_i & 127)
          else MidiInput::Tap.item(e)
          end
        end

        # True if +e+ lets its item go.
        def self.ends?(e)
          case e.type
          when :bend then (e.raw.to_i - 8192).abs <= BEND_REST
          when :channel_pressure then e.raw.to_i <= PRESSURE_REST
          when :poly_pressure then false
          else MidiInput::Tap.ends?(e)
          end
        end

        # The Build of the track being built on this thread, or nil: the
        # clip sources made meanwhile get their Ports from it.
        def self.building = Thread.current[:mb_sound_hands_build]

        # A silent clip for a synth that waits for the keys, for a track
        # that plays +clip+ (a Clip or nil, or a Kit, whose rows it keeps).
        # Performed, so a kit built for it has every drum at the keys'
        # levels.
        def self.rest_for(clip)
          return @rest ||= silence unless clip.is_a?(Sequence::Kit)
          RESTS[clip] ||= Sequence::Kit.new(clip.rows.transform_values { silence }).tap { |k| k.rows.each_value { |c| RESTING[c] = WeakRef.new(k) } }
        end

        # The clip or kit of .rest_for's that +clip+ is, is a row of, or was
        # made from; nil for any other clip.
        def self.rest_of(clip)
          last = clip&.lineage&.last
          k = last && RESTING[last] or return nil
          true.equal?(k) ? last : k.__getobj__
        rescue WeakRef::RefError
          last # (its kit is gone with the clip it was for)
        end

        # True if +clip+ is one of .rest_for's, or a row of one, or made from it.
        def self.rest?(clip) = !clip.nil? && RESTING.key?(clip.lineage.last)

        def self.silence = Sequence::Clip.new([], length: 1, loop: true, performed: true).tap { |c| RESTING[c] = true }
        private_class_method :silence

        RESTS = ObjectSpace::WeakKeyMap.new
        RESTING = ObjectSpace::WeakKeyMap.new
        private_constant :RESTS, :RESTING

        attr_reader :session, :track

        def initialize(session, track)
          @session = session
          @track = track
          @inputs = NONE # (the inputs aimed here, as of the last span)
          @target = NONE # (as last landed)
          @turns = nil # ([frame, inputs] landed since the last span)
          @owned = {}.compare_by_identity # ({ input => { item => MIDI::Event } }: what is down that began here)
          @standing = NONE # (#standing)
          @span = nil
          @id = 0
          @now = nil # (the first frame of the span being rendered)
          @ports = 0
          @heard = [] # (MidiInput::Stamped: #history)
          @heard_lock = Mutex.new
          @clip_held = false
          @clip_turn = nil # (the frame #hold_clip last landed on)
        end

        # The MidiInputs aimed here as last landed (a frozen Array).
        def inputs = @target

        # True while an input is aimed here.
        def open? = !@target.empty?

        # True while an input is aimed here, or something that began here is
        # still held.
        def playing? = open? || !@owned.empty?

        # Aims +inputs+ (MidiInputs) here from session frame +frame+ on, in
        # place of those before: called as a change lands, under the render
        # lock.  +anew+: for a synth that starts now, so keys that began on
        # one before it are nobody's.
        def aim(inputs, frame, anew: false)
          @target = inputs.dup.freeze
          (@turns ||= []) << [frame, @target, anew]
        end

        # Silences the clip from session frame +frame+ on, or brings it back
        # with its next note (Session::Holds): the keys play on.
        def hold_clip(on, frame)
          return if on == @clip_held
          @clip_held = on
          @clip_turn = frame
        end

        attr_reader :clip_held, :clip_turn

        # Whether the track's graph as last built hears its keys (one whose
        # patch reads only its clip's shape has no Port).
        def ports? = @ports > 0

        # Runs the block, a build of the track's graph for +clip+, with its
        # clip sources reading these Hands (+cue+: only once it plays as the
        # track, for its copy on CUE; +aimed+: keys play the track already).  Returns the block's value.
        def build(clip, cue: false, aimed: false)
          b = Build.new(self, clip, cue: cue, aimed: aimed)
          graph = Internal.with_local(:mb_sound_hands_build, b) { yield }
          @ports = b.ports.length unless cue
          b.fit(graph)
          graph
        end

        # Reads the span's events (render thread, once a span).  +frame+ and
        # +count+ are the span's.
        def follow(frame, count, rate)
          @now = frame
          turns = @turns
          @turns = nil
          return if turns.nil? && @inputs.empty? && @owned.empty?

          if turns.nil? && @owned.empty? && @inputs.length == 1 && ((s = @inputs[0].span).nil? || s.events.empty?)
            return
          end

          hubs = @inputs
          turns&.each { |_, list| hubs |= list }
          hubs |= @owned.keys unless @owned.empty?
          all = nil
          hubs.each { |h|
            s = h.span
            next if s.nil? || s.events.empty? || s.frame != frame
            all ||= []
            i = -1
            s.events.each { |st| all << [st.frame, i += 1, h, st] }
          }
          return if all.nil? && turns.nil?
          all = all ? (hubs.length > 1 ? all.sort_by.with_index { |x, i| [x[0], i] } : all) : NONE

          out = []
          all.each { |f, _i, h, st|
            turn(turns.shift, out, frame, rate) while turns && !turns.empty? && turns[0][0] <= f
            out << st if hears?(h, st.event)
          }
          note_heard(out) unless out.empty?
          turn(turns.shift, out, frame, rate) while turns && !turns.empty?
          @owned.delete_if { |_, items| items.empty? } unless @owned.empty?
          stand unless @owned.empty? && @standing.empty?
          return if out.empty?
          @span = MidiInput::Span.new(id: @id += 1, frame: frame, count: count, events: out.freeze)
        end

        # The events of the pedals down, bent wheels, and pressed aftertouch
        # that are this track's (a frozen Array): what a graph that starts
        # reading here now has to know.
        attr_reader :standing

        # (its Ports give a graph that starts what stands: #standing)
        def standing_controls(_frame) = NONE
        def standing_epoch = 0

        # True while item +k+ (MidiInput::Tap.item) that began here is down.
        def holding?(k) = @owned.any? { |_, items| items.key?(k) }

        # True if item +k+ that began here is down as session frame +frame+ of
        # the span being rendered begins.
        def down_at?(k, frame)
          st = frame && span&.events&.find { |x| x.frame >= frame && Hands.item(x.event) == k }
          st ? Hands.ends?(st.event) : holding?(k)
        end

        # What the track hears in the span being rendered, as its Ports read
        # it (a MidiInput::Span; its id counts only spans that had some), or
        # nil for nothing.
        def span = @span && @span.frame == @now ? @span : nil

        # What the track heard, as MidiInput#history and #note_positions give
        # what an input did, for `rec` and `capture`.
        def history(from, to, epoch: @session.epoch)
          heard(epoch) { |s| s.pos >= from && s.pos < to }.map { |s| [s.pos, s.event] }
        end

        def note_positions(epoch: @session.epoch)
          heard(epoch) { |s| s.event.type == :note_on || s.event.type == :note_off }.map { |s| [s.pos, s.event.type] }
        end

        # (as a MidiInput's, for its Taps)
        def span_id = @id
        def sample_rate = @session.midi_in.sample_rate
        def player_frame = @session.player_frame
        def detached? = false
        def closed? = false
        def input = @target.first&.input

        def to_s = "keys of #{@track.inspect}"
        def inspect = "#<Hands #{@track.inspect}#{" #{@target.map(&:to_s).join(', ')}" if open?}>"

        private

        def heard(epoch) = @heard_lock.synchronize { @heard.select { |s| s.epoch == epoch && yield(s) } }

        def note_heard(list)
          @heard_lock.synchronize {
            list.each { |s| @heard << s if s.pos }
            over = @heard.length - MidiInput::HISTORY_LIMIT
            @heard.shift(over) if over > 0
          }
        end

        # An aim taking effect: what stands off its rest on an input new
        # here (a pedal, a wheel, aftertouch) is played here.
        def turn((at, list, anew), out, frame, rate)
          @owned.each_value { |items| items.delete_if { |k, _| k < MidiInput::Tap::PEDAL_ITEMS } } if anew
          (list - @inputs).each { |h|
            h.standing_at(at).each { |k, e|
              (@owned[h] ||= {})[k] = e
              f = MB::M.max(at, frame)
              out << MidiInput::Stamped.new(frame: f, pos: nil, epoch: nil, event: e.at(Rational(f, rate)))
            }
          }
          @inputs = list
        end

        def stand
          list = @owned.each_value.flat_map { |items| items.filter_map { |k, e| e if k >= MidiInput::Tap::PEDAL_ITEMS } }
          @standing = list.empty? ? NONE : list.freeze
        end

        # True if event +e+ of input +h+ is this track's, keeping track of
        # what is down.
        def hears?(h, e)
          open = @inputs.include?(h)
          k = Hands.item(e)
          return open if k.nil?
          items = @owned[h]
          if k == :notes_off
            ch = e.channel.to_i & 15
            mine = items&.reject { |i, _| i >= MidiInput::Tap::PEDAL_ITEMS || (i >> 7) != ch }
            mine&.each_key { |i| items.delete(i) }
            return open || (!mine.nil? && !mine.empty?)
          end
          return items&.key?(k) if e.type == :poly_pressure
          if Hands.ends?(e)
            mine = items&.delete(k)
            # (another keyboard holds it down here still)
            return false if @owned.length > 1 && @owned.any? { |i, held| !i.equal?(h) && held.key?(k) }
            return mine || (open && k >= MidiInput::Tap::PEDAL_ITEMS)
          end
          return false unless open || (k >= MidiInput::Tap::PEDAL_ITEMS && items&.key?(k))
          (@owned[h] ||= {})[k] = e
          true
        end
      end
    end
  end
end

require_relative 'hands/build'
require_relative 'hands/port'

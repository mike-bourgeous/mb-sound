module MB
  module Sound
    class Notes
      # Where a wave starts over (see Notes#key_trigger): an impulse at the
      # samples where its phase resets.
      #
      # In a mono voice (Strikes says when the volume, Notes#volume_envelopes,
      # is at zero):
      # - a note that comes to silence starts it over, since there is nothing
      #   to go on from;
      # - a note struck while the last still sounds does with +retrigger+, at
      #   the note, whatever the volume does there: a step in the wave is a
      #   click, which a sound may want (the maintainer, 2026-12-27:
      #   "Oscillator reset should still be part of an instrument definition,
      #   as clicks may be desired in some sounds").  Else it runs on;
      # - a legato note doesn't, unless +legato+ is false, which takes it as a
      #   struck one.
      # With +wave+ false (an LFO) a legato note that comes to silence leaves it
      # running too: its movement goes on.
      #
      # In a voice of a polyphonic Synth, every note does, but those that add
      # energy to a voice that is still sounding: while an envelope of the
      # Notes with +retrigger: :add+ is (Notes#adding_at?).  Whether one is is
      # asked once per buffer, as of the buffer's start (so it doesn't depend
      # on whether the envelopes have rendered the buffer yet; see
      # NoteEnvelope#sounding_at?); after a note-on in the buffer, the :add
      # envelopes count as sounding for the rest of it.
      class KeyTrigger < Trigger
        include Joins

        # The wave's own choices (see the class description); +legato+ nil goes
        # by the voice's (Synth's +legato:+), else true.
        attr_accessor :retrigger, :legato

        settings :@retrigger, :@legato, :@wave

        def initialize(stream, notes:, retrigger: false, legato: nil, wave: true, sample_rate: 48000)
          super(stream, notes: notes, sample_rate: sample_rate)
          @retrigger = retrigger
          @legato = legato
          @wave = wave
          @stack = NoteStack.new
          @ended_at = nil
          @from = nil
          @adding = nil
          @strikes = @strike_times = @of_envelopes = @of_times = nil
          @node_type_name = 'Notes Key Trigger'
        end

        # What it does at a struck and at a legato note, as it plays.
        def goes_on? = @legato.nil? ? @notes.part_legato != false : @legato

        def sample(count)
          @from = @reader.cursor
          super
        ensure
          @from = nil
        end

        private

        def render(buf, items)
          return poly_render(buf, items) unless mono_voice?

          BufferHelper.zero(buf)
          first = sample_at(@from, 0)
          quiet = true
          items.each do |off, item|
            if item.is_a?(MIDI::Source::Chase)
              @stack.clear
              next
            end
            next unless take(item, first + off)
            buf[off] = item.velocity.to_f
            quiet = false
          end
          quiet ? 0.0 : nil
        end

        # Takes +event+ at sample +at+: true if the wave starts over at it.
        def take(event, at)
          case event.type
          when :note_on
            joined = joined?(event)
            @stack.note_on(event)
            started_over(event, at, joined)
          when :note_off
            if @stack.note_off(event)
              note_ended(event)
              strikes.each { |s| s.let_go(at, event.velocity) } unless @stack.held?
            end
            nil
          when :choke
            cut(at)
          when :cc
            cut(at) if event.all_sound_off?
            @stack.clear if event.all_notes_off?
            nil
          end
        end

        def cut(at)
          @stack.clear
          strikes.each { |s| s.choke(at) }
          nil
        end

        def started_over(event, at, joined)
          list = strikes
          silent = list.none? { |s| s.sounding?(at) }
          list.each { |s| s.note_on(event, at, joined) }
          return @wave && silent && list.any? if joined && goes_on?
          @retrigger || silent
        end

        def strikes
          envs = @notes.volume_envelopes
          # (the marks are another Array once a snapshot was put back)
          return @strikes if @strikes && @of_envelopes.equal?(envs) && @of_times.equal?(@strike_times)
          @strike_times = Strikes.none(envs.length) unless @strike_times && @strike_times.length == envs.length * 4
          @strikes = envs.each_with_index.map { |e, i| Strikes.new(e, @sample_rate, @strike_times, i) }
          @of_envelopes = envs
          @of_times = @strike_times
          @strikes
        end

        def poly_render(buf, items)
          @adding = @notes.adding_at?(@from || @reader.cursor)
          BufferHelper.zero(buf)
          quiet = 0.0
          items.each do |off, item|
            next if item.is_a?(MIDI::Source::Chase)
            v = impulse(item)
            if v && v > buf[off]
              buf[off] = v
              quiet = nil
            end
          end
          quiet
        end

        def impulse(event)
          return nil unless event.type == :note_on
          return nil if @adding

          @adding = @notes.add_envelopes?
          event.velocity
        end
      end
    end
  end
end

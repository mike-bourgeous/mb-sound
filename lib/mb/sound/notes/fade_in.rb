module MB
  module Sound
    class Notes
      # Rises linearly from 0 to 1 over +delay+ seconds (a number or a node,
      # read where each fade starts) after every note-on but a legato one
      # (Joins; those too with +legato: false+), then stays at 1: the fade-in of
      # a delayed vibrato (see NotePitch#vibrato).  It is 1
      # before the first note and whenever the delay is 0.
      class FadeIn < Node::Held
        include GraphNode::Declared
        param :delay, -> { (0.0.seconds..5.0.seconds).at(0.0.seconds) }, role: :time, tier: :note, deliver: true, description: 'Time each note takes to fade in',
          read: -> { @delay }, write: ->(v) { @seconds = v.to_f }

        exempt :legato, "the LFO's own"

        include Joins

        settings :@seconds, :@legato

        def initialize(stream, delay:, notes: nil, sample_rate: 48000, legato: nil)
          super(stream, notes: notes, sample_rate: sample_rate)
          @delay = delay.respond_to?(:sample) ? delay.get_sampler : delay.to_f
          @seconds = @delay.is_a?(Numeric) ? @delay : nil # (turned; @delay is the code's, which #sources lists)
          @legato = legato
          @position = nil
          @length = 0
          @stack = NoteStack.new
          @ended_at = nil
          @node_type_name = 'Notes Fade In'
        end

        def sample(count)
          if @delay.is_a?(Numeric)
            @delay_buf = nil
          else
            @delay_buf = @delay.sample(count.round)
            return nil if @delay_buf.nil?
          end
          super
        end

        def sources
          { stream: @stream, delay: @delay }
        end

        # Keeps the place in a fade in progress.
        def sample_rate=(rate)
          old = @sample_rate
          super
          if @position && old != @sample_rate
            @position = (@position * @sample_rate / old).round
            @length = (@length * @sample_rate / old).round
          end
          self
        end

        private

        def render(buf, items)
          @segment_start = 0
          super
        end

        def handle(event)
          case event.type
          when :note_on
            joined = joined?(event)
            @stack.note_on(event)
            return if joined && @legato != false
          when :note_off
            note_ended(event) if @stack.note_off(event)
            return
          else
            @stack.clear if event.type == :choke || event.all_sound_off? || event.all_notes_off?
            return
          end
          @position = 0
          seconds = @delay_buf ? @delay_buf[MB::M.min(@segment_start, @delay_buf.length - 1)] : @seconds
          @length = (seconds * @sample_rate).round
        end

        # 1 once the fade has finished, else nil (ramping; see
        # Node::Held#steady_level).
        def steady_level
          @position.nil? || @length <= 0 || @position >= @length ? 1.0 : nil
        end

        def fill(buf, from, to)
          @segment_start = to
          if @position.nil? || @length <= 0 || @position >= @length
            buf[from...to] = 1.0
            return
          end

          n = to - from
          ramp = Numo::SFloat.new(n).seq(@position + 1) / @length
          buf[from...to] = ramp.clip(0.0, 1.0)
          @position += n
        end
      end
    end
  end
end

module MB
  module Sound
    # When a foreground playback is over: one rule for every kind of sound
    # (play-ui-1, 2026-11-02; the maintainer's "bin/play.rb didn't exit
    # after cry4bass.mod ended").  PlaybackMethods#play, #play_genre,
    # #play_tracker, and bin/play.rb's Player wait on one of these.
    #
    # Each #check observes the Session and moves through the states:
    #
    #     :starting  nothing has sounded yet
    #     :playing   the sound is playing (+busy+ is true)
    #     :tail      the source is over (+over+, e.g. a form ended) while
    #                something still plays: at most MAX_TAIL_SECONDS of
    #                rendered audio more
    #     :ended     done (+leftovers+: the tail ran out with players
    #                still playing, which the caller stops)
    #     :failed    the render thread stopped with an error (#reason),
    #                or stopped while no reconnect waits for the output
    #     :stalled   no buffer rendered for STALL_SECONDS while not
    #                paused (the output stopped taking audio)
    #
    # While the Session waits for its output to come back (a server
    # restart, Reconnector; Session#playing_on?), the timeline doesn't move
    # and nothing renders, so a playback neither ends nor stalls: it plays
    # on when audio is back (reconnect-scripts-1).
    #     :closed    the Session was closed
    #
    # Before, each kind had its own lambda (`!started || busy`), which
    # waited forever when nothing ever started (a form whose start block
    # ran late was skipped), when the render thread died (silence, and the
    # players never left), or when the output stopped taking audio.
    #
    # Times count rendered frames (Session#frames_rendered), so a pause
    # doesn't run them out, and a virtual-clock NullOutput gives the same
    # states every run; only the stall check reads the wall clock.
    class PlaybackEnd
      # The states (see the class comment).
      STATES = %i[starting playing tail ended failed stalled closed].freeze

      # The states a playback ends in.
      ENDS = %i[ended failed stalled closed].freeze

      # What #check observes, in priority order: :closed, :failed,
      # :stalled, then :busy (something plays), :over (the source is over),
      # :tail_out (MAX_TAIL_SECONDS of tail rendered), :start_out
      # (START_SECONDS rendered without anything sounding), :waiting (not
      # yet), :quiet.
      EVENTS = %i[closed failed stalled busy over tail_out start_out waiting quiet].freeze

      # [state, event] => next state; pairs not listed keep the state.
      TABLE = {
        [:starting, :busy] => :playing, [:starting, :start_out] => :ended, [:starting, :over] => :ended,
        [:playing, :quiet] => :ended, [:playing, :over] => :tail,
        [:tail, :quiet] => :ended, [:tail, :tail_out] => :ended,
      }.freeze

      # Seconds of rendered audio a playback may take to start sounding
      # (a launch queued for the next bar, a form's first section).
      START_SECONDS = 8

      # Seconds of tail after the source is over (Session::MAX_TAIL_SECONDS).
      MAX_TAIL_SECONDS = Session::Master::MAX_TAIL_SECONDS

      # Wall-clock seconds without a rendered buffer that count as a stall.
      STALL_SECONDS = 3.0

      # The PlaybackEnd of a set played by a form (+playback+, a
      # Form::Playback): busy while players play, or, until the form ends,
      # while its scheduled blocks wait (scene launches ahead); over once
      # the form ended (its tail plays out, then leftovers stop).
      #
      # (play-ui-1: the form's last block runs ahead of its time, the end
      # of a module's one-tick :fin, and Session#schedule_waiting? counts
      # it until the timeline reaches that time; but :fin's cut left
      # nothing playing, and a live timeline paused short of it whenever
      # the last buffer ended inside the tick (5 ms of declick, then idle:
      # every time at 512-frame JACK buffers), so the old rule, which
      # counted waiting blocks whether the form had ended or not, waited
      # forever.  Forms now keep the timeline moving to their end, see
      # Form::Playback#keeps_time?; this rule holds either way.)
      def self.for_form(session, playback)
        ended = playback.respond_to?(:ended?) ? -> { playback.ended? } : -> { false }
        new(
          session,
          busy: -> { !session.idle? || (!ended.call && (session.schedule_waiting?(repeating: false) || session.schedule_due?)) },
          over: ended
        )
      end

      # When nothing more of a play will be heard (.quietly): +seconds+ of
      # quiet, and nothing in +lines+ (delays, loops, convolvers) that will
      # sound without a new input.  +inside+: [[a Synth's voice, the lines in
      # it], ...], which count until the voice has ended (nothing reads them
      # then, whatever they hold).
      Quiet = Data.define(:seconds, :lines, :inside) do
        # True if the lines hold nothing to come (NodeTraits' idle check).
        def empty? = NodeTraits.all_idle?(lines) && inside.all? { |voice, list| voice.done || NodeTraits.all_idle?(list) }
      end

      # Seconds of quiet where the graph has a node that can't say what it
      # holds (a reverb): a tail that a slow LFO or a gate behind it silences
      # for a while comes back within it, but for the slowest.
      UNSURE_SECONDS = 3

      # Nodes without a main input that have nothing of their own to come once
      # the notes are over: numbers, knobs, what only moves other things (an
      # LFO, a drift, the tempo: one that sounds is RingHint's drone), the
      # silence a reverb rings into, a loop's own output, an envelope, a note's
      # gate.  Any other (a file, a sample, grains) may sound after a silence.
      PASSIVE = [GraphNode::Constant, GraphNode::Knob, GraphNode::Knob::Reader, GraphNode::Silence, GraphNode::Drift, GraphNode::Dust,
                 GraphNode::FeedbackLoop::Variable, Sequence::TempoNode, Tone, Envelope, MB::Sound::Notes::Node, Synth, Synth::Output].freeze

      # Nodes that may hold or start something whatever comes in: a Ruby block,
      # and a part of a sequence with a length of its own (`phrase.and_then(tone
      # .until(2.seconds))`).
      OWN_TIME = [GraphNode::ProcNode, GraphNode::TimeLimit].freeze

      # A Synth as Session#end_after asks it (Synth#notes_over?).
      Voices = Data.define(:synth) do
        def ended? = synth.notes_over?
      end

      # What ends a play of +nodes+ (a node a channel) once nothing more of it
      # will be heard, or nil where that isn't known, so its graph's own end
      # does: a callable taking the Session and the player's name, true once
      # the player has it (one queued for the next bar hasn't yet).
      #
      # It ends when every synth's notes are over, and what comes out has been
      # quiet for Quiet#seconds with nothing left in the effects.  A Synth gives
      # ten seconds of silence after its last voice (Synth::TAIL_SECONDS), so
      # that what follows it can ring, and a play waited them out: "Play waited
      # a long time before returning" (his desk, 2026-12-26: 11 s after a bass
      # line).  The graph's own end still ends it where that comes first.
      def self.quietly(nodes)
        ends, quiet = quiet_of(nodes)
        ends && ->(session, name) { session.end_after(name, ends, max_tail: Float::INFINITY, hush: quiet) > 0 }
      end

      # [the Synths' Voices and the clips read without one, Quiet] for
      # .quietly, or nil.
      def self.quiet_of(nodes)
        # (a sum with a drone or falling dust in it sounds on)
        return unless nodes.all? { |n| GraphNode::RingHint.after_notes(n) == :quiet }

        # (nodes of several outputs, a ping-pong's, are no GraphNodes)
        all = nodes.flat_map { |n| [n, *n.graph(include_tees: true)] }.uniq(&:__id__).grep_v(Numeric)
        synths = all.grep(Synth)
        own = {}
        synths.each { |s| [*s.graph, *s.voice_list.flat_map { |v| v.graph.to_a }].each { |n| own[n.__id__] = true unless n.equal?(s) } }
        after = all.reject { |n| own[n.__id__] }
        # (a voice without a synth, a drum head struck by a clip's trigger:
        # over with its clip; membrane_thud's play never returned)
        clips = after.grep(MIDI::ClipSource)
        return if synths.empty? && clips.empty?

        sounding = after.reject { |n| n.is_a?(MIDI::Source) || n.is_a?(MIDI::Stream) || !n.respond_to?(:sources) }
        return if sounding.any? { |n| OWN_TIME.any? { |c| n.is_a?(c) } || !(PASSIVE.any? { |c| n.is_a?(c) } || GraphNode::RingHint.fed?(n)) }

        shots = after.grep(Envelope).select(&:one_shot?)
        long = ->(list) { list.uniq(&:__id__).select { |n| NodeTraits.of(n).memory == :long }.partition { |n| NodeTraits.of(n).idle_check } }
        lines, unsure = long.(after)
        voices = synths.flat_map(&:voice_list).filter_map { |v|
          asked, not_asked = long.(v.graph.to_a)
          unsure += not_asked
          [v, asked.freeze].freeze unless asked.empty?
        }
        # (a reverb can't say what its network holds, but its predelay can)
        lines += unsure.grep(GraphNode::Reverb).flat_map(&:predelays).select { |n| NodeTraits.of(n).idle_check }
        [synths.map { |s| Voices.new(synth: s) } + clips + shots,
         Quiet.new(seconds: unsure.empty? ? QuietRun::QUIET_SECONDS : UNSURE_SECONDS, lines: lines.freeze, inside: voices.freeze)]
      end
      private_class_method :quiet_of

      attr_reader :state

      # True if the tail ran out with players still playing (the caller
      # stops them).
      attr_reader :leftovers

      # +session+ the Session playing; +busy+ a Proc, true while the sound
      # plays; +over+ a Proc (or nil), true once its source is over though
      # things may still play (a form that ended).  +clock+ returns wall
      # seconds (for specs).
      def initialize(session, busy:, over: nil, clock: -> { MB::U.clock_now })
        @session = session
        @busy = busy
        @over = over
        @clock = clock
        @state = :starting
        @leftovers = false
        @start_frame = session.frames_rendered
        @tail_frame = nil
        @seen_frame = @start_frame
        @seen_at = clock.call
        # (the first look, while the sound just started is queued or
        # playing: a sound that started and ended before the waiter's
        # first #check, a 10 ms `play` while the console's scope band set
        # itself up, was never seen busy and waited START_SECONDS of
        # rendered audio, 8 s; fixes-19)
        check
      end

      # Observes the Session and returns the state.
      def check
        return @state if ENDS.include?(@state)

        event = observe
        if %i[closed failed stalled].include?(event)
          @state = event
        else
          nxt = TABLE[[@state, event]]
          if nxt
            @leftovers = true if @state == :tail && event == :tail_out
            @tail_frame = @session.frames_rendered if nxt == :tail
            @state = nxt
          end
        end
        @state
      end

      # True once the playback is over (checks first).
      def over?
        ENDS.include?(check)
      end

      # What ended it, in words (nil while it plays).
      def reason
        case @state
        when :ended then @leftovers ? "the song ended; stopped what still played after #{MAX_TAIL_SECONDS} s" : nil
        when :failed
          e = @session.render_error
          e ? "the render thread stopped: #{e.class}: #{e.message}" : 'the render thread stopped'
        when :stalled then "the output took no audio for #{STALL_SECONDS} s"
        when :closed then 'the session was closed'
        end
      end

      def inspect
        "#<MB::Sound::PlaybackEnd #{@state}#{' (leftovers)' if @leftovers}>"
      end

      private

      def observe
        s = @session
        return :closed if s.closed?
        return :failed if s.render_error || (s.realtime? && !s.playing_on?) # (a reconnect plays on: Session#playing_on?)
        return :stalled if stalled?

        rate = s.sample_rate.to_f
        frames = s.frames_rendered
        over = @over&.call
        busy = @busy.call
        if @state == :tail
          return :tail_out if frames - @tail_frame >= MAX_TAIL_SECONDS * rate
          return busy ? :busy : :quiet
        end
        return :over if over && (@state == :playing || !busy)
        return :busy if busy
        return :start_out if @state == :starting && frames - @start_frame >= START_SECONDS * rate
        @state == :starting ? :waiting : :quiet
      end

      # True if no buffer was rendered for STALL_SECONDS while the Session
      # isn't paused.
      def stalled?
        return false unless @session.realtime?
        now = @clock.call
        frames = @session.frames_rendered
        if frames != @seen_frame || @session.paused? || @session.pause_state == :paused || @session.reconnecting?
          @seen_frame = frames
          @seen_at = now
          return false
        end
        now - @seen_at >= STALL_SECONDS
      end
    end
  end
end

require 'fileutils'
require 'prism'
require 'rbconfig'

module MB
  module Sound
    # The take: an always-on log of a live performance in the console
    # (bin/sound.rb): every line typed, when it was typed, and exactly when
    # each change it made landed (see Session::Journal).  `take.save` writes
    # it as a Ruby script that replays the performance bit for bit, at any
    # buffer size (see Take::Replay).
    #
    # Console lines reach the take through Pry's :before_eval and
    # :after_eval hooks (see #begin_line and #end_line; bin/sound.rb sets
    # them up).  Lines are evaluated again at their recorded times when the
    # take replays, with every change forced to land where it landed live,
    # so replays are exact as long as the code is deterministic: MB::Sound's
    # random seeds are (the take restores the root generator), but `rand`,
    # `Time.now`, and files edited between takes are not.  MIDI the
    # session's inputs read (live playing, controller moves) is saved with
    # the take and replayed on the same timeline positions (see #midi).
    #
    # Example (bin/sound.rb):
    #     take                 # what has been played so far
    #     take.save            # writes a replay script and prints its path
    #     take.save 'sets/night_bus.rb'
    #     take.save_debug :tmp, 'a bug'   # with what the console printed (Take::Output)
    #     take.restart         # starts a new take
    class Take
      # Notes, tags, and other descriptions of the take (`take.note('the
      # verse idea')`; Meta::Carrier), saved as the replay's `meta:`.
      include Meta::Carrier

      # A console line: its +id+ (unique in the process: .next_line_id), the Ruby +code+, the Stamp where it was
      # +issued+, and the timeline positions (+lands+) where each change it
      # made landed, in the order they were made, and the +epoch+ (how many
      # seeks had landed since the take started; see Session#epoch).
      #
      # +choices+ are answers given while the line ran that a replay can't
      # ask again ([kind, key, choice] rows; see .note_choice), e.g. how a
      # rack conflict of a loaded document was settled.
      #
      # +held+ is the frames into a pause of the transport where a line
      # typed while paused landed (Session#pause_held_frames; nil
      # otherwise): the timeline stands still then, so its position can't
      # tell those lines apart (pause-tails-1).
      #
      # +started+ is the monotonic clock (MB::U.clock_now) when the line
      # began, and +took+ its wall time in seconds once it finished (nil
      # while it runs): in the console from #begin_line until Pry asks for
      # the next prompt (Take::Output's window: the evaluation and the
      # printing of its result, not the typing of the next line), for #line
      # until its code returns.  Only #save_debug writes it (`# took 1.84 s`;
      # take-timing-1), and +started+ as seconds since the take began
      # (`# typed at 12.34 s`; take-typed-at-1: a saved take's timeline
      # positions can't say when lines were typed while the timeline stood
      # still, so console replays read these).
      #
      # +raised+ is the error the line raised to the prompt, as one line of
      # text (.raised_text; set by #note_raised, nil if none).  Only
      # #save_debug writes it (`# raised: TypeError: ...`; ux-friction-12).
      #
      # +from+ says what ran a line that wasn't typed ('surface': the
      # control surface's gesture or key; 'ui key l': a screen key), or
      # nil for a typed one: saved as a `# from: surface` comment under the
      # line (knobs-fixes-1, so a take tells typed lines apart; a replay
      # ignores it).
      #
      # +hand+ is true for a line a hand ran (a fader's, a screen key's:
      # UI.run_line), whose knobs are those of the sound heard while a typed
      # line's are the newest one's (Session::Sounds): saved as `hand: true`.
      Line = Struct.new(:id, :code, :issued, :lands, :skipped, :epoch, :choices, :held, :started, :took, :raised, :from, :hand, keyword_init: true) do
        # The landings as they are now: the Changes still waiting when
        # their line ran by where they have landed since.
        # (a Change is let go once it has: it holds a graph)
        def lands
          list = landings
          list.each_index { |i|
            c = list[i]
            list[i] = Take.landing(c) if c.is_a?(Session::Changes::Change) && (c.lands || c.entry&.status != :queued)
          }
          list.map { |l| l.is_a?(Session::Changes::Change) ? Take.landing(l) : l }
        end

        # The list they are kept in (#lands resolves it).
        def landings = self[:lands]
      end

      # Commands that play in the foreground or show things (they would
      # block or draw during a replay).  Lines of nothing but these are kept
      # in the script as comments, except `play` and `plot`, which a replay
      # runs without playing or drawing (see Take::Foreground).
      FOREGROUND = %w[play plot vis visualize wait spy take changes players stopped scheduled scenes tracks markers metas knobs snaps buses routes help now lesson monitor monitor_gain preview_gain ls ui keys fg jobs debug_dump].freeze

      # A `play` line with no sound (only launch points): the transport's
      # start (TransportMethods#start), which replays, unlike foreground
      # plays.
      TRANSPORT_PLAY = /\A\s*play\s*(\(\s*\)|\(?\s*(at|on|in):[^\n]*)?\s*\z/

      # Line ids come from one counter for the process, so they are unique
      # across takes: the change journal is the session's, and its entries,
      # undo steps, and hand-tune history rows name the line that made them
      # by id (fixes-25: ids counted from 1 in every take, so a second take
      # on one session, after Take.restart, claimed the first one's changes
      # in #entries).
      @line_ids = 0
      @line_id_lock = Mutex.new

      class << self
        # A new console line id (see above).
        def next_line_id
          @line_id_lock.synchronize { @line_ids += 1 }
        end

        # The console's take, created when first needed.
        def current
          @current ||= new
        end

        # The console's take if one was started (nil in scripts and specs
        # that never asked for one).
        def active
          @current
        end

        # Replaces the console's take with a fresh one.
        def restart
          old = @current
          @current = new
          if old&.autosave_path # (the new take autosaves in place of the old one, which saves once more)
            old.stop_autosave
            @current.autosave!
          end
          @current
        end

        # A fresh binding like the console's (Pry's binding in MB::Sound:
        # self and constants are MB::Sound's), with no local variables yet.
        def console_binding
          MB::Sound.module_eval('binding')
        end

        # Runs the block with a throwaway take as .current (console lines
        # evaluated in it go to no take: UI.warm_up_console's).  Returns
        # the block's value.
        def discarding
          old = @current
          @current = new
          yield
        ensure
          @current = old
        end

        # The id of the console line being evaluated on this thread, or nil.
        def current_line_id
          Session.context&.take_line&.last&.id
        end

        # Records +choice+ for question +kind+ about +key+ (e.g. :rack,
        # :dub, :rename) in the console line being evaluated on this thread,
        # so its replay gets the same answer without asking (see
        # .replay_choice).
        def note_choice(kind, key, choice)
          _take, line = Session.context&.take_line
          line.choices << [kind, key, choice] if line
        end

        # Records the console line being evaluated on this thread with the
        # first call to +name+ the block picks (yielded each Prism CallNode
        # of that name without a receiver, in order) written as +code+
        # instead, so a command that read something a replay can't read
        # again (a file edited since) records what it read: `retune :kick`
        # is kept as `retune :kick, document: "..."` (HandTune.retune).
        # Returns true if the line was changed (false outside a take's
        # line, or when no call matched).  With +receiver: true+, calls
        # with a receiver are yielded too (`refine.apply`).  +code+ may be a
        # Proc given the matched CallNode, returning the code.
        def record_call_as(name, code, receiver: false)
          _take, line = Session.context&.take_line
          return false unless line
          tree = Prism.parse(line.code)
          return false unless tree.success?
          stack = [tree.value]
          until stack.empty?
            n = stack.shift
            if n.is_a?(Prism::CallNode) && n.name == name && (receiver || n.receiver.nil?) && (!block_given? || yield(n))
              src = line.code.b
              text = code.respond_to?(:call) ? code.call(n) : code
              src[n.location.start_offset...n.location.end_offset] = text.b
              line.code = src.force_encoding(line.code.encoding)
              return true
            end
            stack.concat(n.compact_child_nodes)
          end
          false
        end

        # Records how a `play` the console line on this thread typed plays
        # (PlaybackMethods#play), as a choice of the line: :bg for one that
        # isn't in the foreground, else :refused until it has started, then
        # :played, or :stopped when Ctrl-C ends it (an undo step of its own).
        # Returns the row (its last field is the answer), or nil for a `play`
        # that isn't the line's own (in a #render block, a scheduled block).
        def note_audition(how)
          take, = Session.context&.take_line
          return nil unless take&.session_ok?(Session.current) && ArrangementMethods.console_line?
          note_choice(:play, nil, how)&.last
        end

        # In a replay, how the `play` running now went live (see
        # .note_audition).  Nil outside a replay and for a `play` that isn't
        # the line's own, which plays.  One the take has no answer for never
        # started live (Ctrl-C while its sound was built), so nothing after it
        # ran either: the line ends there, and with it a `loop { play x }`.
        def replay_audition
          ctx = Session.context
          return nil unless ctx&.replaying? && ctx.forced && !ctx.song_replay && !ctx.batch &&
                            ctx.perform_session.equal?(Session.current) && ArrangementMethods.console_line?
          rows = ctx.choices.to_a.select { |k, _, _| k == :play }
          row = rows[ctx.forced.auditions]
          ctx.forced.auditions += 1
          return row.last if row
          raise StopIteration, 'this play never started live' unless rows.empty?
          :refused
        end

        # Runs the block as a console line of its own, +code+, in the take of
        # the line being evaluated: what ended a song `play` was waiting for,
        # at the time it did (+from+: see Line).  What the line has after that
        # `play` becomes a line too, so it runs after +code+ in a replay.
        def line_within(code, from:, &block)
          take, line = Session.context&.take_line
          return yield unless line
          take.line_within(code, from: from, &block).tap { take.split_line(line) }
        end

        # The choice a replaying take line recorded for +kind+ and +key+, or
        # nil (not replaying, or not recorded).
        def replay_choice(kind, key)
          Session.context&.choices&.reverse_each { |k, n, c| return c if k == kind && n == key }
          nil
        end

        # Records where a change landed in the console line being evaluated
        # on this thread (see Session::Changes#change).
        def note_change(session, change)
          take, line = Session.context&.take_line
          return unless line && take.session_ok?(session)
          return if Session.context.audition # (a replay doesn't audition: PlaybackMethods#play)
          return if change.kind == :route # (it lands with the change before it: Session::Rows#apply_route)

          land = change.lands&.pos
          if change.entry&.data&.[](:gesture)
            # A live gesture's turn (a held key; Session::Knobs#preview_turn)
            # played from its first step, so the replay lands it there
            line.landings << change.time
            return
          end
          # A change for a time already past lands now, but its action
          # sees its own time (a lead: track starting before the beat; a
          # held change keeps it as +given+ while it waits: Changes#change)
          # (one held for a warm-up, or for the start it follows, lands
          # later than it was queued: where, once it has: Line#lands)
          return line.landings << change if land.nil? && (change.hold || change.follows)
          line.landings << landing(change)
        end

        # Where +change+ landed, or will: a position, or [position, the time
        # its action sees].
        def landing(change)
          land = change.lands&.pos
          given = change.given
          return [land || change.time, given] if given
          land && change.time && change.time < land ? [land, change.time] : (land || change.time)
        end
      end

      # The lines recorded so far (see Line).
      attr_reader :lines

      # The state when the take started: tempo, bar length, master gain,
      # default fades, sample rate, the root random generator and the seed
      # it began from, and when.
      attr_reader :start

      # The session frame the take began on (its lines' and levels' seconds
      # count from it).
      attr_reader :start_frame

      # A directory for saved takes that overrides the default (see #save);
      # a standalone set (e.g. a song script) sets it to keep its takes with
      # it.
      attr_accessor :home

      def initialize(session: nil)
        @session = session
        @lines = []
        @mutex = Mutex.new
        @start = start_state
        @start_epoch = (@session || Session.default).epoch
        @start_frame = (@session || Session.default).frame
        @started_at = MB::U.clock_now # (the clock of Line#started: #save_debug's `# typed at`)
        @midi_from = (@session || Session.default).midi_log_length
        # (the replay decodes MIDI from an empty decoder: pairs detected
        # before the take are forgotten live too, from the next span;
        # Session::MidiInput#reset_pairs!)
        s = @session || Session.default
        s.midi_inputs.each_value(&:reset_pairs!) if s.respond_to?(:midi_inputs)
        @decisions_from = (@session || Session.default).decision_log_length
        @autosave = nil # (the #autosave! thread)
        @autosave_path = nil
        # The text of what was played, kept between saves (#write_performance)
        @written_lock = Mutex.new
        @written_midi = nil
        @written_steps = {}.compare_by_identity
        @carried_meta = nil # (Meta::Carrier: #note, #with_meta)
        # What the console printed (Take::Output; #add_printed, #printed)
        @printed_lock = Mutex.new
        @printed = []
        @printed_seq = 0
        @printed_dropped = 0
        @printed_line = nil # (the console line whose output @printed_count counts)
        @printed_count = 0
        @printed_between = 0 # (lines from other threads since the last console line began)
        @printed_last_line = @printed_last_between = nil # (the last Entry kept of each group: dropped lines count on it)
        @line_seqs = {} # (line id => the last printed seq before it began)
        @levels_heard = false # (#levels_before: the last levels row written had sound)
      end

      # Decisions made during the take by params read ahead of time (see
      # Session::Decisions): [name, epoch, pos, value] rows, epochs counted
      # from the take's start.
      def decisions
        session.decision_log(@decisions_from).filter_map { |d|
          next if d.epoch < @start_epoch
          [d.name, d.epoch - @start_epoch, d.pos, d.value]
        }
      end

      # The raw steps of the knob gestures made during the take (racks-pane
      # holds; see Session::Gestures): [knob name, epoch, timeline position,
      # [[frames, value], ...]] rows, epochs counted from the take's start,
      # leaving out gestures smoothed on purpose (Session#smooth_gesture).
      # Replays play these, so they sound as they did; the lines print the
      # fitted keyframes.
      def gestures
        s = session
        s.gesture_entries.filter_map { |e|
          next unless e.status == :landed && e.issued && e.issued.frame >= @start_frame && e.data[:pos]
          next if s.smoothed_gestures.include?(e.seq)
          ep = e.data[:epoch].to_i - @start_epoch
          next if ep < 0
          [e.subject, ep, e.data[:pos], e.data[:raw]]
        }
      end

      # The MIDI the session's inputs read since the take started (see
      # Session::MidiIn#midi_log): a Hash from input name (nil for the
      # default) to [epoch, pos, bytes] rows, epochs counted from the
      # take's start.  Replays play it on the same frames, so knobs moved
      # from MIDI, monitored playing, and recorded clips come back exactly.
      def midi
        rows = session.midi_log(@midi_from)
        rows.each_with_object({}) { |(name, epoch, pos, bytes), h|
          next if epoch < @start_epoch
          (h[name] ||= []) << [epoch - @start_epoch, pos, bytes]
        }
      end

      # The session whose changes this take records: the one given to
      # .new, or the background session (MB::Sound.bg's).
      def session
        @session || Session.default
      end

      # True if changes made to +session+ belong in this take.
      def session_ok?(session)
        session.equal?(self.session)
      end

      # Starts recording a console line (Pry's :before_eval hook).  Returns
      # the Line, or nil for a blank line (Enter on nothing changes nothing,
      # so takes leave it out; ux-friction-1: his take kept three).
      def begin_line(code, from: nil, hand: false)
        if code.to_s.strip.empty?
          Session.set_context_fields(take_line: nil)
          Output.line_began(self, nil)
          return nil
        end
        line = add_line(code, from: from, hand: hand)
        Session.set_context_fields(take_line: [self, line])
        Output.line_began(self, line)
        line
      end

      # See Take.line_within.
      def line_within(code, from:)
        line = add_line(code, from: from, hand: false)
        Session.with_context_fields(take_line: [self, line]) { yield }
      ensure
        finish_line(line)
      end

      # Goes on with what +line+ (being evaluated) has after its only `play`
      # as a line of its own, typed now.  Nothing for a `play` inside
      # something else, or with none after it.
      def split_line(line)
        head, tail = Foreground.split_at_play(line.code)
        return unless tail
        rest = add_line(tail, from: line.from, hand: line.hand)
        line.code = head
        finish_line(line)
        Session.set_context_fields(take_line: [self, rest])
        Output.line_began(self, rest)
      end

      private def add_line(code, from:, hand:)
        line = @mutex.synchronize {
          Line.new(id: Take.next_line_id, code: code.to_s, issued: session.clock, lands: [], skipped: Foreground.skipped?(code), epoch: session.epoch - @start_epoch, choices: [],
                   held: session.pause_held_frames, started: MB::U.clock_now, from: from&.to_s&.freeze, hand: hand)
        }
        @mutex.synchronize { @lines << line }
        @printed_lock.synchronize do
          @line_seqs[line.id] = @printed_seq
          @printed_between = 0
        end
        line
      end

      # A copy of the take's Lines, oldest first (see Line).
      def lines
        @mutex.synchronize { @lines.dup }
      end

      # The library writes line +l+ made live (save, collect, promote:
      # recorded as its choices by Library::Saving and LibraryMethods),
      # which its replay skips.
      def library_writes(l)
        l.choices.to_a.filter_map { |kind, key, _| kind == :save ? 'save' : (kind == :library ? key.to_s : nil) }.uniq
      end

      # The code of the last +n+ console lines, oldest first ([[Stamp
      # issued, code], ...]; ui.note keeps them with each UI note).
      def recent_lines(n = 8)
        @mutex.synchronize { @lines.last(n).map { |l| [l.issued, l.code] } }
      end

      # Keeps +text+ (one line, cleaned by Take::Output) as printed by
      # console +line+ (a Line), or, with +line+ nil, by another thread
      # between lines, at the timeline position the render thread last
      # published.  Within Output's limits; returns the Entry kept, or nil.
      def add_printed(line, text)
        s = session
        if line.nil?
          rec = s.transport_record
          pos = rec ? rec[:pos] : s.transport.position
          epoch = s.epoch - @start_epoch
        end
        @printed_lock.synchronize do
          if line
            unless @printed_line.equal?(line)
              @printed_line = line
              @printed_count = 0
            end
            @printed_count += 1
            over = @printed_count > Output::LINE_LIMIT
          else
            @printed_between += 1
            over = @printed_between > Output::BETWEEN_LIMIT
          end
          if over
            last = line ? @printed_last_line : @printed_last_between
            last.more += 1 if last
            next nil
          end
          @printed_seq += 1
          e = Output::Entry.new(@printed_seq, line&.id, pos, epoch, text, 0)
          line ? (@printed_last_line = e) : (@printed_last_between = e)
          @printed << e
          while @printed.length > Output::LIMIT
            @printed.shift
            @printed_dropped += 1
          end
          e
        end
      end

      # The console output kept so far (Output::Entry copies, oldest first;
      # see Take::Output), and how many older lines the limit dropped.
      def printed
        @printed_lock.synchronize { [@printed.map(&:dup), @printed_dropped] }
      end

      # Stops recording the current line (Pry's :after_eval hook).  Its
      # time runs on until the next prompt (see #finish_line).
      def end_line
        Session.set_context_fields(take_line: nil)
      end

      # Records +line+'s wall time (Line#took) unless it has one: Take::Output
      # calls it when Pry asks for the next prompt, #line when its code
      # returns.  One clock read; nothing allocated.
      def finish_line(line)
        line.took ||= MB::U.clock_now - line.started if line&.started
        nil
      end

      # Evaluates +code+ in +binding+ as a console line (for scripts and
      # specs that perform without Pry, and the UI's lines; +from+ what ran
      # it and whether a hand did, see Line).  Returns the result.
      def line(code, binding, from: nil, hand: false)
        l = begin_line(code, from: from, hand: hand)
        binding.eval(code)
      ensure
        finish_line(l)
        end_line
      end

      # A line's wall time as save_debug writes it: whole milliseconds
      # under a second ("took 12 ms", "took <1 ms"), else seconds with two
      # decimals ("took 1.84 s"); "still running when saved" without one.
      def self.took_text(seconds)
        return 'still running when saved' if seconds.nil?
        ms = (seconds * 1000).round
        return 'took <1 ms' if ms < 1
        return "took #{ms} ms" if ms < 1000
        format('took %.2f s', seconds)
      end

      # When a line began (Line#started), +seconds+ after its take began,
      # as save_debug writes it: "typed at 12.34 s" (two decimals).
      def self.typed_text(seconds)
        format('typed at %.2f s', seconds)
      end

      # +exception+ as a debug take's `# raised:` line: "Class: message"
      # (the message's first line, at most Output::WIDTH characters) and
      # where it was raised, the first backtrace frame outside Ruby itself
      # with the checkout's path made relative and the home directory as ~
      # ("lib/mb/sound/scale.rb:267:in 'Kernel#Integer'").
      def self.raised_text(exception)
        message = exception.message.to_s.lines.first.to_s.strip
        text = message.empty? ? exception.class.name.to_s : "#{exception.class.name}: #{message}"
        text = "#{text[0, Output::WIDTH]}…" if text.length > Output::WIDTH
        frame = exception.backtrace&.find { |l| !l.start_with?('<internal:') }
        return text unless frame
        if (dir = Internal.checkout_dir) && frame.start_with?("#{dir}/")
          frame = frame.delete_prefix("#{dir}/")
        elsif (home = Dir.home rescue nil) && !home.to_s.empty? && frame.start_with?("#{home}/")
          frame = "~/#{frame.delete_prefix("#{home}/")}"
        end
        "#{text} (at #{frame})"
      end

      # Keeps +exception+ as what console +line+ (a Line) raised to the
      # prompt (Take::Output.raised, from bin/sound.rb's exception handler):
      # the first error only.
      def note_raised(line, exception)
        return unless line
        text = Take.raised_text(exception)
        @mutex.synchronize { line.raised ||= text }
      end

      # The journal entries for the changes this take's lines made.
      def entries
        ids = @mutex.synchronize { @lines.map(&:id) }
        session.journal.changes.select { |e| ids.include?(e.line) }
      end

      # The song as played, as a Form (its inspect and #to_ruby print a
      # `flow do ... end` block to paste or edit): the passes of the song
      # form that played (its sections in the order they played, repeats
      # as times:), or, without a form, the scene launches as sections lasting until
      # the next launch.
      def form
        pb = session.arrangement.playback
        return form_from_history(pb) if pb && !pb.history.empty?
        form_from_scenes
      end

      # A linear Form of a form playback's passes.
      def form_from_history(pb)
        runs = pb.played.chunk_while { |a, b| a == b }.map { |r| [*r.first, r.length] }
        linear_form(runs) { |name| pb.form.sections[name] }
      end

      # A linear Form of the scene launches (each lasting until the next,
      # the last until now), in bars.
      def form_from_scenes
        t = session.transport
        launches = session.journal.changes.select { |e| e.kind == :scene && e.status == :landed }.map { |e| [e.subject, e.lands.pos] }
        launches = launches.chunk_while { |a, b| a[0] == b[0] }.map(&:first)
        return Form.new(sections: {}, order: []) if launches.empty?

        ends = launches.drop(1).map(&:last) + [[t.position, launches.last.last].max]
        lengths = launches.zip(ends).map { |(name, from), to| [name, t.bar_at(to) - t.bar_at(from)] }
        sections = {}
        # (one section per scene, each launch for its own length)
        runs = lengths.map { |name, bars|
          bars = bars.denominator == 1 ? bars.to_i : bars
          bars = 1 if bars.zero?
          sections[name] ||= Form::Section.new(name: name, length: bars)
          [name, bars, 1]
        }
        linear_form(runs) { |name| sections[name] }
      end

      # Builds a linear Form from [name, length, passes] runs, taking each section's
      # length, fill, scene, and fade from the block's Section (with
      # the flow's gotos and picks resolved: the form plays as it was
      # played).
      def linear_form(runs)
        sections = {}
        order = runs.map { |name, length, count|
          sections[name] ||= yield(name).with(times: count, length: length)
          own = Form.same_length?(length, sections[name].length) ? nil : length
          Form::Play.new(name: name, times: count == sections[name].times ? nil : count, length: own)
        }
        Form.new(sections: sections, order: order)
      end
      private :form_from_history, :form_from_scenes, :linear_form

      def to_s
        n = @mutex.synchronize { @lines.length }
        m = midi.each_value.sum(&:length)
        "take: #{n} line#{n == 1 ? '' : 's'}, #{entries.length} changes#{m > 0 ? ", #{m} MIDI events" : ''} since #{@start[:time]}"
      end

      def inspect
        lines = @mutex.synchronize { @lines.last(12) }
        body = lines.map { |l|
          lands = l.lands.map { |t| session.stamp(Array(t).first).to_s }.uniq
          "  #{l.issued}#{lands.empty? ? '' : " -> #{lands.join(', ')}"}  #{l.code.lines.first.to_s.strip[0, 70]}"
        }
        ["#<#{self}", *body].join("\n") + '>'
      end

      def pretty_print(q)
        q.text(inspect)
      end

      # The replay script (see #save).
      #
      # With +printed: true+ (Take#save_debug), what the console printed
      # goes in as comments (see Take::Output); the code is the same.
      def to_ruby(title: nil, note: nil, printed: false)
        lines = @mutex.synchronize { @lines.dup }
        title ||= "take started #{@start[:time]}"

        out = +"#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 ruby\n"
        out << "# Replay of a live mb-sound #{title}: #{lines.length} console lines.\n"
        note.to_s.strip.each_line.with_index { |l, i| out << "##{i == 0 ? ' Note: ' : '       '}#{l.rstrip}\n".sub(/ +\n\z/, "\n") }
        out << "# Each line runs again at the time it was typed, with every change it\n"
        out << "# made landing exactly where it landed live.\n"
        out << "#\n"
        out << "#     ruby #{'this_file.rb'} -o take.flac     # renders it (-f overwrites)\n"
        out << "#     ruby #{'this_file.rb'}                  # plays it\n"
        out << "#     ruby #{'this_file.rb'} -o t.flac -b 367,368   # alternating buffer sizes\n"
        # In a checkout, its bundle; an installed gem's takes load the
        # installed gems
        if (checkout = Internal.checkout_dir)
          out << "ENV['BUNDLE_GEMFILE'] ||= #{File.join(checkout, 'Gemfile').inspect}\n"
          out << "require 'bundler/setup'\n"
        end
        out << "require 'mb-sound'\n\n"
        out << "MB::Sound::Take::Replay.new(\n"
        @start.each do |k, v|
          next if k == :time
          out << "  #{k}: #{ruby_value(v)},\n"
        end
        out << "  ends: #{ruby_value(session.transport.position)},\n"
        out << "  ends_epoch: #{session.epoch - @start_epoch},\n" if session.epoch > @start_epoch
        out << "  seconds: #{length_seconds.round(3)},\n"
        out << "  meta: #{meta.to_ruby},\n" unless meta.empty?
        out << "  hands: true,\n"
        out << "  named: true,\n" if session.questions_names?
        out << "  one_synth: #{one_synth_kind.inspect},\n" if one_synth_kind
        out << "  versions: #{ruby_value(Versions.current)},\n"
        out << ") do |r|\n"
        write_performance(out)
        rows = decisions
        unless rows.empty?
          out << "  r.decisions [\n"
          rows.each { |name, epoch, pos, value| out << "    [#{name.inspect}, #{epoch}, #{ruby_value(pos)}, #{ruby_value(value)}],\n" }
          out << "  ]\n"
        end
        if printed
          entries, dropped = self.printed
          seqs = @printed_lock.synchronize { @line_seqs.dup }
          between = entries.reject(&:line)
          by_line = entries.select(&:line).group_by(&:line)
          out << "  # Console output as comments (take.save_debug; a replay ignores them): `# printed:`\n"
          out << "  # lines under the console line that printed them, `# printed at <bar position>:`\n"
          out << "  # lines other threads printed between lines; `# typed at 12.34 s` is when a line\n"
          out << "  # began, in wall-clock seconds since the take began; `# took 1.84 s` its wall time\n"
          out << "  # from its start until the console's next prompt; `# raised:` the error it raised.\n"
          out << "  # (the oldest #{dropped} printed line#{dropped == 1 ? ' was' : 's were'} dropped: a take keeps #{Output::LIMIT})\n" if dropped > 0
          drops = DeviceOutput::DropoutLog.since(@started_at)
          dropouts_header(out) unless drops.empty?
          levels = levels_rows
          levels_header(out, levels) if levels
        end
        lines.each do |l|
          dropouts_before(out, drops, l.started) if drops && l.started
          levels_before(out, levels, l.issued&.frame) if levels
          printed_between(out, between, seqs[l.id]) if printed
          if l.skipped
            first, *more = l.code.strip.lines.map(&:chomp)
            out << "  # skipped (foreground): #{first}\n"
            more.each { |c| out << "  # ... #{c}\n" }
            out << "  # from: #{l.from}\n" if l.from
            took_line(out, l) if printed
            printed_lines(out, by_line[l.id]) if printed
            next
          end
          if (writes = library_writes(l)) && !writes.empty?
            # (the line runs; its library writes don't: Replay::Saves)
            out << "  # #{writes.join(', ')} skipped in replay (a replay does not write to your library): #{l.code.lines.first.to_s.strip}\n"
          end
          # (the heredoc ends at a word no line of the code is, and the code's
          # first line starts at the margin, so <<~ takes off only what is
          # added here)
          code = l.code.lstrip
          word = +'RUBY'
          word << '_' while code.each_line.any? { |c| c.strip == word }
          out << "  r.line #{ruby_value(l.issued.pos)}, #{ruby_value(l.lands)}, <<~'#{word}'#{l.epoch.to_i > 0 ? ", epoch: #{l.epoch}" : ''}#{l.held ? ", held: #{l.held}" : ''}#{l.choices.to_a.empty? ? '' : ", choices: #{l.choices.inspect}"}#{', hand: true' if l.hand}\n"
          code.each_line { |c| out << "    #{c.chomp}\n" }
          out << "  #{word}\n"
          out << "  # from: #{l.from}\n" if l.from
          took_line(out, l) if printed
          printed_lines(out, by_line[l.id]) if printed
        end
        dropouts_before(out, drops, nil) if drops
        levels_before(out, levels, nil) if levels
        printed_between(out, between, nil) if printed
        out << "end.main(ARGV, __FILE__)\n"
        out
      end

      # A Replay of this take (see Replay), as #save would write it.
      #
      # With +console: true+, types the take's lines into new consoles at
      # the times they were typed instead, with the dropout probe on, and
      # returns the table of what each run's probe saw (a
      # ConsoleReplay::Result; take-replay-1, for latency A/B tests): this
      # take, or the saved take at +path+.  Options go to ConsoleReplay
      # (+arms:+, +rounds:+, +out:+, +output:+, ...).
      #
      #     take.replay(console: true)
      #     take.replay('tmp/takes/take_x.rb', console: true, arms: [0, :on, :all], rounds: 2)
      def replay(path = nil, console: false, **opts)
        if console
          return ConsoleReplay.new(path || self, **opts).run
        end
        raise ArgumentError, "take.replay(#{path.inspect}) replays a file in consoles (console: true); a saved take replays offline as a script: ruby #{path}" if path
        raise ArgumentError, "take.replay takes options only with console: true (got #{opts.keys.map(&:inspect).join(', ')})" unless opts.empty?

        lines = @mutex.synchronize { @lines.reject(&:skipped) }
        Replay.new(**@start.except(:time), ends: session.transport.position, ends_epoch: session.epoch - @start_epoch, seconds: length_seconds, meta: meta, hands: true, one_synth: one_synth_kind, named: session.questions_names?, versions: Versions.current(dirty: false)) do |r|
          midi.each { |name, rows| r.midi(rows, input: name) }
          r.decisions(decisions)
          r.gestures(gestures)
          lines.each { |l| r.line(l.issued.pos, l.lands.dup, l.code, epoch: l.epoch.to_i, choices: l.choices.to_a.dup, held: l.held, hand: l.hand) }
        end
      end

      # Saves the replay script and prints where.  With no +path+, saves to
      # #home if set, else to the project's sets/ directory with +repo:
      # true+, else to the user data directory (see .data_dir).  +path+
      # :tmp saves to mb-sound's tmp/takes/ (for debugging hand-offs;
      # maintainer, 2026-10-18).  A +note+ (the second argument, or
      # +note:+) goes into the script's header comment, and into a file
      # name #save makes, as words (`take_20261031_173152_ux_friction.rb`;
      # ux-notes-1, the maintainer typed `take.save :tmp, 'UX friction'`).
      # Returns the path.
      #
      #     take.save :tmp, 'UX friction'
      #     take.save note: 'second verse idea'
      def save(path = nil, note_text = nil, repo: false, note: note_text)
        write_take(path, note, repo: repo, printed: false)
      end

      # Saves the take as #save does, with what the console printed while
      # it ran kept as comments (see Take::Output): each line's output
      # under it (`# printed: ...`), and what other threads printed
      # between lines at its timeline position (`# printed at 59/40r:
      # ...`).  With the session's per-second levels on (the console's:
      # Session::AudioStats), each second's RMS, peak, short-term LUFS, and
      # tilt for the master and each track go in as `# levels` comments
      # before the line typed after it, and each dropout's likely cause
      # (DeviceOutput::DropoutLog) under the line it came after.  For debugging hand-offs: the code, and so the
      # replay, is the same as #save's; plain #save leaves the output out
      # (the maintainer, 2026-12-06: "others' takes ... don't have to
      # include all the output").  Returns the path.
      #
      #     take.save_debug :tmp, 'a stuck note'
      def save_debug(path = nil, note_text = nil, repo: false, note: note_text)
        write_take(path, note, repo: repo, printed: true)
      end

      # A note's first words for a file name (`_ux_friction`, at most 40
      # characters), or '' for none.
      def self.file_words(note)
        words = note.to_s.lines.first.to_s.downcase.gsub(/[^a-z0-9]+/, '_').gsub(/\A_+|_+\z/, '')[0, 40].sub(/_+\z/, '')
        words.empty? ? '' : "_#{words}"
      end

      # How often the console's take saves itself (#autosave!), in seconds.
      AUTOSAVE_SECONDS = 60

      # How many autosaved takes .data_dir keeps (the oldest go first).
      AUTOSAVE_KEEP = 10

      # Saves the take every +every+ seconds (and once more by #stop_autosave)
      # to one file in .data_dir, autosave_<start time>.rb, so a crash, even
      # a native one, leaves the take (maintainer, 2026-10-18: the `finish`
      # crash lost the session's take).  Keeps the newest AUTOSAVE_KEEP
      # autosaves.  Started by bin/sound.rb.  Returns the path.
      def autosave!(every: AUTOSAVE_SECONDS, dir: self.class.data_dir)
        stop_autosave(save: false)
        lookup = Versions.prefetch
        FileUtils.mkdir_p(dir)
        @autosave_path = File.join(dir, "autosave_#{Time.now.strftime('%Y%m%d_%H%M%S')}_#{Process.pid}.rb")
        Dir[File.join(dir, 'autosave_*.rb')].sort_by { |f| File.mtime(f) rescue Time.at(0) }.reverse.drop(AUTOSAVE_KEEP - 1).each { |f| File.delete(f) rescue nil }
        # (what a killed process left half written)
        Dir[File.join(dir, 'autosave_*.rb.part-*')].each { |f| File.delete(f) if File.mtime(f) < Time.now - 3600 rescue nil }
        path = @autosave_path
        @autosave = Thread.new do
          Thread.current.name = 'take autosave'
          # (known-failures-1: the first write waits for the versions
          # lookup it started, so no autosave says `dirty: nil` and the
          # next one `dirty: false` from a `git status` that finished in
          # between; take_spec's autosave example raced it under load.
          # Only this background thread waits, at most STATUS_TIMEOUT.)
          lookup&.join(Versions::STATUS_TIMEOUT + 1)
          loop do
            sleep every
            # (behind the render thread: a take of many lines is still
            # some ms of Ruby)
            Internal.yielding_to_render { write_autosave(path) }
          end
        end
        path
      end

      # The file #autosave! writes, or nil.
      attr_reader :autosave_path

      # Stops #autosave! (writing the take once more unless +save: false+).
      def stop_autosave(save: true)
        t = @autosave
        @autosave = nil
        t&.kill
        t&.join(1)
        write_autosave(@autosave_path) if save && @autosave_path
        nil
      end

      private def write_autosave(path)
        write_take_file(path, to_ruby)
      rescue StandardError => e
        warn "Take autosave to #{path} failed: #{e.class}: #{e.message}" if MB::Sound.live?
      end

      # Starts a new take (the console's take, if this is it).  Returns the
      # new take.
      def restart
        equal?(self.class.current) ? self.class.restart : self.class.new(session: @session)
      end

      # Where `take.save :tmp` writes: mb-sound's tmp/takes/ in a checkout,
      # else the user data directory's tmp/takes (Internal.scratch_dir);
      # takes/ of $MB_SOUND_CHECKOUT_TMP when set (see .data_dir).
      def self.tmp_dir
        o = Internal.checkout_tmp_override
        o ? File.join(o, 'takes') : Internal.scratch_dir('takes')
      end

      # The user data directory for takes: $XDG_DATA_HOME/mb-sound/takes
      # (~/.local/share/mb-sound/takes) on Linux, ~/Library/Application
      # Support/mb-sound/takes on macOS.  Where the console autosaves its
      # take and `take.save` writes with no path.  A console started with
      # $MB_SOUND_CHECKOUT_TMP (an agent's, or a console replay's) keeps
      # its takes in takes/ there instead (take-replay-1: their autosaves
      # pushed the user's own out of the newest AUTOSAVE_KEEP).
      def self.data_dir
        o = Internal.checkout_tmp_override
        o ? File.join(o, 'takes') : Internal.user_data_dir('takes')
      end

      # How long the take has run, in seconds of the session's output (a
      # replay's time limit counts from it; see Replay#render).
      def length_seconds
        s = session
        (s.frame - @start_frame).to_f / (s.output_open? ? s.sample_rate : 48000)
      end

      private

      # Writes the take's MIDI and gestures (#midi, #gestures) to +out+.
      # Both only grow, and each row's text never changes, so the text made
      # for one save is kept for the next: an autosave writes out the rows
      # of the last minute, not the whole evening's (dropouts-real-1: with
      # 19 000 rows each autosave made 280 000 objects, and the render
      # thread waited for it once a minute).
      def write_performance(out)
        @written_lock.synchronize do
          s = session
          before = @written_midi if @written_midi && @written_midi[:session].equal?(s)
          from = before ? before[:from] : @midi_from
          rows = s.midi_log(from)
          added = {}
          rows.each do |name, epoch, pos, bytes|
            next if epoch < @start_epoch
            (added[name] ||= +'') << "    [#{epoch - @start_epoch}, #{ruby_value(pos)}, #{bytes.inspect}],\n"
          end
          # (kept in one step: a save cut off anywhere, an autosave's thread
          # killed at exit, leaves what was kept as it was)
          text = before ? before[:text].dup : {}
          added.each { |name, t| text[name] = text[name] ? text[name] + t : t }
          @written_midi = { session: s, from: from + rows.length, text: text }
          @written_midi[:text].each do |name, text|
            out << "  r.midi [\n" << text << "  ]#{name.nil? ? '' : ", input: #{name.inspect}"}\n"
          end

          g = gestures
          kept = {}.compare_by_identity # (steps => their text; smoothed gestures go)
          unless g.empty?
            out << "  r.gestures [\n"
            g.each do |name, epoch, pos, steps|
              kept[steps] = @written_steps[steps] || ruby_value(steps)
              out << "    [#{name.inspect}, #{epoch}, #{ruby_value(pos)}, #{kept[steps]}],\n"
            end
            out << "  ]\n"
          end
          @written_steps = kept
        end
      end

      # #save and #save_debug.
      def write_take(path, note, repo:, printed:)
        return nil if Session.context&.replaying? # (a replay writes no takes, as it writes nothing to the library)
        cmd = printed ? 'take.save_debug' : 'take.save'
        note = note&.to_s&.strip
        note = nil if note&.empty?
        name = "take_#{Time.now.strftime('%Y%m%d_%H%M%S')}#{Take.file_words(note)}.rb"
        path = File.join(self.class.tmp_dir, name) if path == :tmp
        raise ArgumentError, "#{cmd} takes a path or :tmp (got #{path.inspect}), then a note: #{cmd} :tmp, 'UX friction'" if path.is_a?(Symbol)
        path = File.expand_path(path.to_s) if path # `~/x.rb` is a home path, as in a shell
        path = "#{path}.rb" if path && File.extname(path).empty? # a take is a script (`take.save 'tmp/verse'` writes tmp/verse.rb)
        path ||= File.join(home || (repo && Internal.checkout_dir ? File.join(Internal.checkout_dir, 'sets') : self.class.data_dir), name)
        FileUtils.mkdir_p(File.dirname(path))
        what = printed ? " with #{count_of(self.printed[0].length, 'printed line')}" : ''
        saved = "Saved the take#{what}#{note ? " (#{note.lines.first.strip})" : ''} to \e[1m#{path}\e[0m"

        # Every save waits for the uncommitted-changes lookup, so its
        # versions header says dirty: true or false, not nil (the
        # maintainer, 2026-12-20: "wait for the git version before
        # saving").  The text is taken now; in the console the write waits
        # in a background thread (at most STATUS_TIMEOUT), never the
        # console's or the render thread; a script waits where it is.
        lookup = Versions.prefetch
        text = to_ruby(note: note, printed: printed)
        unless lookup&.alive?
          write_take_file(path, text)
          puts saved
          return path
        end

        if MB::Sound.live?
          puts "\e[2mSaving the take to #{path} once the git version lookup finishes (at most #{Versions::STATUS_TIMEOUT} s)\e[0m"
          t = Thread.new do
            Thread.current.name = 'take save'
            lookup.join(Versions::STATUS_TIMEOUT + 1)
            write_take_file(path, with_known_versions(text))
            puts saved
          rescue StandardError => e
            warn "#{cmd} to #{path} failed: #{e.class}: #{e.message}"
          end
          t.report_on_exception = false
          (@saving ||= []) << t
          @saving.select!(&:alive?)
        else
          lookup.join(Versions::STATUS_TIMEOUT + 1)
          write_take_file(path, with_known_versions(text))
          puts saved
        end
        path
      end

      # Waits up to +timeout+ seconds for saves still waiting on the
      # versions lookup (see #save) to write.  Returns true when none is
      # left.
      public def wait_for_saves(timeout = Versions::STATUS_TIMEOUT + 2)
        deadline = MB::U.clock_now + timeout
        (@saving || []).each { |t| t.join([deadline - MB::U.clock_now, 0].max) }
        (@saving || []).none?(&:alive?)
      end

      def write_take_file(path, text)
        Internal.replace_file(path, text, mode: 0o755)
      end

      # +text+ (a take's script) with its versions header line replaced by
      # the versions known now.
      def with_known_versions(text)
        text.sub(/^  versions: .*,\n/) { "  versions: #{ruby_value(Versions.current)},\n" }
      end

      # "1 line", "3 lines".
      def count_of(n, noun)
        "#{n} #{noun}#{n == 1 ? '' : 's'}"
      end

      # The session's per-second levels since the take began
      # (Session::AudioStats rows, the second being measured included), or
      # nil when it measures none.  #save_debug writes them.
      def levels_rows
        stats = session.audio_stats or return nil
        stats.rows(from: @start_frame, partial: true)
      rescue StandardError => e
        warn "take.save_debug: the levels left out (#{e.class}: #{e.message})"
        nil
      end

      # The header's `one_synth:` (Replay.new), or nil on a Session whose keys
      # play a second copy.
      def one_synth_kind
        a = session.arrangement
        return nil unless a.one_synth?
        a.hands_win? ? true : :last_note
      end

      # The comment explaining the `# levels` rows.
      def levels_header(out, rows)
        out << "  # Levels each second (Session::AudioStats; a replay ignores them): `# levels <seconds since\n"
        out << "  # the take began>, <timeline position>, { bus => [rms dBFS, peak dBFS, short-term LUFS (3 s),\n"
        out << "  # tilt dB/octave] }` before the line typed after that second, the master first (after its\n"
        out << "  # chain), then each track as it reaches the mix (after fade, level, pan, mute); a bus silent\n"
        out << "  # all second is left out.  The arguments read as Ruby: Session::AudioStats.read(file).\n"
        out << "  # (#{rows.length} second#{rows.length == 1 ? '' : 's'} measured; the newest #{Session::AudioStats::ROWS} are kept)\n"
        @levels_heard = false
      end

      # Writes (and takes from +rows+) the `# levels` rows of the seconds
      # that ended by session frame +upto+ (all for nil): a silent second
      # only after one with sound (where the sound stopped).
      def levels_before(out, rows, upto)
        rate = session.audio_stats&.sample_rate || 48000.0
        while (r = rows.first) && (upto.nil? || r.frame + r.frames <= upto)
          rows.shift
          heard = !r.buses.empty?
          if heard || @levels_heard
            out << Session::AudioStats.comment(r, start: @start_frame, sample_rate: rate, epoch: r.epoch - @start_epoch)
          end
          @levels_heard = heard
        end
      end

      # The comment explaining the `# dropout at` rows.
      def dropouts_header(out)
        out << "  # Dropouts (DeviceOutput::DropoutLog): `# dropout at <seconds since the take began, as typed\n"
        out << "  # at>: <likely cause>` under the line it came after: gc (garbage collection), render\n"
        out << "  # (computing the sound took too long), gvl (another thread computed meanwhile, probably\n"
        out << "  # holding Ruby's lock), os_wake (the sound thread woke late), waiting (nothing computed: a\n"
        out << "  # lock, the system, or a pause between sounds), unknown.  The times are since the queue was\n"
        out << "  # last full.  `dropouts` watches closer.\n"
      end

      # Writes (and takes from +drops+) the dropouts before +upto+, when the
      # next line began (all for nil).
      def dropouts_before(out, drops, upto)
        while (d = drops.first) && (upto.nil? || d.at < upto)
          drops.shift
          out << "  # #{d.text(@started_at)}\n"
        end
      end

      # Writes when line +l+ began and its wall time as comments (see
      # .typed_text and .took_text).
      def took_line(out, l)
        out << "  # #{Take.typed_text(l.started - @started_at)}\n" if l.started
        out << "  # #{Take.took_text(l.took)}\n"
        out << "  # raised: #{l.raised}\n" if l.raised
      end

      # Writes the kept Output::Entry rows of a console line as comments.
      def printed_lines(out, entries)
        entries&.each do |e|
          out << "  # printed: #{e.text}\n"
          out << "  # printed: (#{count_of(e.more, 'more line')})\n" if e.more > 0
        end
      end

      # Writes (and takes from +between+) the lines other threads printed
      # up to seq +upto+ (all for nil), with their timeline positions.
      def printed_between(out, between, upto)
        while (e = between.first) && (upto.nil? || e.seq <= upto)
          between.shift
          out << "  # printed at #{ruby_value(e.pos)}#{e.epoch.to_i > 0 ? ", epoch #{e.epoch}" : ''}: #{e.text}\n"
          out << "  # printed: (#{count_of(e.more, 'more line')})\n" if e.more > 0
        end
      end

      # The state a replay starts from.
      def start_state
        s = @session || Session.default
        {
          bpm: s.transport.bpm,
          bar_length: s.transport.bar_length(0),
          meters: s.transport.meters.drop(1).map { |m| [m.pos, m.bar_length] },
          key: s.transport.key.then { |k| [k.spelling, k.mode] },
          master_gain: s.master_gain,
          master_gain_post: s.master_gain_post?,
          fade_in: s.fade_in,
          fade_out: s.fade_out,
          replace_declick: s.replace_declick,
          # (console lines count MIDI channels from 1; takes saved before
          # midi-one-based-1 don't say so, and replay counting from 0)
          midi_one_based: true,
          # (where the drive of an lp4 that doesn't say sits; takes saved
          # before 2026-12-23 don't say so, and replay with :input)
          drive_mode: s.drive_mode || Filter::FourPole::DEFAULT_DRIVE_MODE,
          touching_strikes: !s.old_strikes, # (takes saved before 2026-12-25 don't say so)
          reverb_makeup: s.reverb_makeup, # (takes saved before set format 50 don't say so)
          echo_dry: s.echo_dry || 1, # (takes saved before set format 51 don't say so)
          exact_points: !s.old_points, # (Session#old_points; takes saved before 2026-12-26 don't say so)
          typed_blocks: !s.old_blocks, # (Session#old_blocks; takes saved before 2026-12-27 don't say so)
          rng: [Marshal.dump(MB::Sound::Internal.root_rng)].pack('m0'),
          root_seed: MB::Sound::Internal.root_seed,
          time: Time.now.strftime('%Y-%m-%d %H:%M:%S'),
        }.tap { |h|
          # Clocks count session run frames (see Session::Clocks): a take
          # starting after the timeline ran replays from the same count
          h.merge!(run_frame: s.run_frame, odometer: s.odometer) if s.run_frame > 0
          # The tempo map's history (tempo-2): a ramp in progress plays on
          # in the replay, and seeks read the tempo the live timeline had
          # there (a followed source as the tempo it reads now)
          h[:tempo_map] = tempo_rows(s.transport) unless s.transport.tempo_map.static?
        }
      end

      # The rows of +transport+'s tempo map for the start state (see
      # Sequence::TempoMap#rows).
      def tempo_rows(transport)
        map = transport.tempo_map
        rows = map.rows
        i = map.segments.index { |x| x.equal?(map.segment_at(transport.position)) }
        rows[i] = [rows[i][0], transport.bpm] if i && map.segments[i].is_a?(Sequence::TempoMap::Follow)
        rows
      end

      # Ruby source for a value in the replay script.
      def ruby_value(v)
        RubyValue.to_ruby(v)
      end
    end
  end
end

require_relative 'take/foreground'
require_relative 'take/versions'
require_relative 'take/replay'
require_relative 'take/reader'
require_relative 'take/output'
require_relative 'take/console_replay'

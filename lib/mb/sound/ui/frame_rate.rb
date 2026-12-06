module MB
  module Sound
    module UI
      # Measured frame rate for a screen (Band, Tiles; ux-1 item 12: `ui.fps`
      # returned the target, so "I don't know if that's display fps or
      # target fps"): #fps is frames written per second over the last
      # WINDOW seconds, #target_fps the painter's rate (settable), and
      # #frame_rate a readout with the painter's CPU per frame and the
      # bytes per second.  Uses @target_fps and @written (set by the
      # screen's constructor through #init_frame_rate).
      module FrameRate
        # Seconds of written frames #fps counts.
        WINDOW = 2.0

        class << self
          # ui-perf-1 (on by default since ui-looks-1, UI::Smooth): the painter times its
          # frames to the render thread's snapshots (UI::Pacer#timing,
          # SnapshotTiming), for screens made after it is set.
          # MB_SOUND_UI_SNAPSHOT_TIMED=0 (or MB_SOUND_UI_SMOOTH=0) turns it off at start.
          attr_accessor :snapshot_timed
        end
        self.snapshot_timed = Smooth.default('MB_SOUND_UI_SNAPSHOT_TIMED')

        # The painter's pacing (konsole-pacing, 2026-11-21; `ui.pace`):
        # :exact writes frames on the target's deadlines; :terminal also
        # keeps frame writes at least the detected terminal's
        # TerminalProfile#min_gap apart (Konsole before 26.04: 12 ms), so
        # every frame written is shown (Pacer#min_gap).  On a terminal with
        # no gap (any other, or none detected) the two are the same.
        # :terminal is the default (pace-default-1, the maintainer,
        # 2026-11-21: "Pace by default: On older Konsole keep writes at
        # least 12 ms apart automatically (at most about 83 a second),
        # whatever target is typed"); MB_SOUND_UI_PACE=exact turns it off
        # at start.
        PACES = %i[exact terminal].freeze

        class << self
          # :exact or :terminal (see PACES), for every screen.
          attr_reader :pace

          def pace=(mode)
            raise ArgumentError, "pace is one of #{PACES.map(&:inspect).join(', ')} (got #{mode.inspect})" unless PACES.include?(mode)
            @pace = mode
          end

          # True once the "this terminal can't show that rate" notice has
          # printed (once a process).
          attr_accessor :pace_noticed
        end
        self.pace = ENV['MB_SOUND_UI_PACE'] == 'exact' ? :exact : :terminal
        self.pace_noticed = false

        # When the newest snapshot's data becomes visible, for
        # Pacer#timing, read on the painter thread from the Feed's newest
        # snapshot alone (the render thread does nothing more): snapshots
        # are published at the end of each buffer (with Feed.every_buffer;
        # else every other one), so the next comes about a buffer after
        # the newest, and with an output latency they become visible
        # (Follow#heard) that much later; the times of the last snapshots
        # seen are kept, so a heard time is exact rather than predicted.
        # Buffers shorter than MIN_SHARE of a frame period time nothing:
        # every frame on the grid has a new snapshot then.  Allocates
        # nothing.
        class SnapshotTiming
          MIN_SHARE = 0.5

          # Snapshot times kept (for heard times under output latency).
          KEEP = 8

          # Seconds without a snapshot after which frames keep the grid (a
          # paused or stopped render thread).
          STALE = 0.1

          # +feed+ a Proc returning the screen's Feed; +pacer+ its Pacer.
          def initialize(feed, pacer)
            @feed = feed
            @pacer = pacer
            @seq = nil
            @times = Array.new(KEEP, -Float::INFINITY)
            @pos = 0
            @last_seq = nil
            @exact = false
          end

          # At each frame's start: notes the newest snapshot.
          def mark
            s = @feed.call&.latest
            @seq = s&.seq
            note(s)
          end

          # The time at or after +time+ when new data becomes visible, or
          # nil (no snapshots, stale ones, or short buffers).
          def next_after(time)
            s = @feed.call&.latest or return nil
            note(s)
            buf = s.buffer_size.to_f / s.sample_rate
            return nil if buf < MIN_SHARE * @pacer.period || time - s.time > STALE + buf
            lat = s.latency.to_f
            # (a kept snapshot heard at or after +time+: exact)
            best = nil
            i = 0
            while i < KEEP
              h = @times[i] + lat
              best = h if h >= time && (best.nil? || h < best)
              i += 1
            end
            @exact = !best.nil?
            return best if best
            base = s.time + lat
            base + ((time - base) / buf).ceil * buf
          end

          # True when the data #next_after named has arrived: a kept
          # snapshot's heard time, or a snapshot newer than the frame's.
          def arrived?
            return true if @exact
            s = @feed.call&.latest
            !s.nil? && s.seq != @seq
          end

          private

          def note(s)
            return if s.nil? || s.seq == @last_seq
            @last_seq = s.seq
            @times[@pos] = s.time
            @pos = (@pos + 1) % KEEP
          end
        end

        # Frames per second the painter ran lately: its refreshes over the
        # last WINDOW seconds, the first number of the status line's
        # readout (NAV f, "60/60 Hz"; ui-api-1: `ui.fps` counted written
        # frames, which skip frames with no change, so it read 48.5 while
        # the painter ran 60).  See #written_fps.
        def fps
          r = @pacer.breakdown(window: WINDOW)[:refreshes]
          r > 0 ? r : written_fps
        end

        # Frames per second written to the terminal lately (frames with no
        # change aren't written).
        def written_fps
          times = @written_lock.synchronize { @written.map(&:first) }
          return 0.0 if times.empty?
          now = @clock.call
          recent = times.count { |t| t > now - WINDOW }
          (recent / WINDOW).round(1)
        end

        # The painter's target rate (refreshes per second).
        attr_reader :target_fps

        # Sets the painter's target rate (1..240).
        def target_fps=(rate)
          raise ArgumentError, "target_fps is a rate from 1 to 240 (got #{rate.inspect})" unless rate.is_a?(Numeric) && rate >= 1 && rate <= 240
          @target_fps = rate
          @pacer.fps = rate
          @rates.fps = rate
          pace_notice
        end

        # The terminal's TerminalProfile (when it shows what is written),
        # unless set: from the terminal's XTVERSION answer (the console's
        # at startup, MB::Sound::TerminalInfo, or the screen's own probe,
        # #terminal_identified), else from the environment
        # (KONSOLE_VERSION); nil when unknown or for terminals without a
        # pacing rule.
        def terminal_profile
          return @terminal_profile if defined?(@terminal_profile)
          if TerminalInfo.asked?
            @terminal_answer = TerminalInfo.version
            @terminal_asked = true
            @terminal_source = @terminal_answer ? :answer : :environment
          end
          @terminal_profile = TerminalProfile.detect(xtversion: @terminal_answer)
        end

        # Sets the profile (a TerminalProfile or nil; the bench's model
        # terminal), and applies the pacing again.  A profile set here
        # wins over what the terminal answers later.
        def terminal_profile=(profile)
          @terminal_profile = profile
          @terminal_source = :set
          apply_timing
        end

        # The terminal's XTVERSION answer ("XTerm(390)", "Konsole 23.08.5"),
        # or nil (not asked, or no answer).
        attr_reader :terminal_answer

        # The screen asked the terminal its name at start (term-detect-1,
        # the maintainer, 2026-12-06: "The console prints warnings about
        # konsole even when run in xterm"; an xterm started from Konsole
        # inherits KONSOLE_VERSION): +answer+ is its XTVERSION answer, or
        # nil when none came (then the console's startup answer, or else
        # the environment, decides).  A terminal answering another name
        # (XTerm, kitty, WezTerm, foot) is not Konsole, whatever the
        # environment says.  Applies the pacing again, unless a profile was
        # set (#terminal_profile=).  Returns the profile.
        def terminal_identified(answer)
          answer ||= TerminalInfo.version if TerminalInfo.asked?
          @terminal_answer = answer
          @terminal_asked = true
          return @terminal_profile if @terminal_source == :set
          @terminal_source = answer ? :answer : :environment
          @terminal_profile = TerminalProfile.detect(xtversion: answer)
          apply_timing
          @terminal_profile
        end

        # What was detected and how frames are paced for it (kept until
        # #apply_timing runs again), as a Hash
        # ({name:, from:, profile:, paced:, gap_ms:, short:} and +text+, a line ("terminal:
        # XTerm(390), unpaced"; "terminal: Konsole 23.08 (KONSOLE_VERSION,
        # no XTVERSION answer), paced 12 ms"), for ui.frame_rate; +short+
        # ("Konsole 23.08.5 paced", nil when unpaced) ends NAV f's readout.
        def terminal_info
          @terminal_info ||= describe_terminal
        end

        private def describe_terminal
          pr = terminal_profile
          gap = pr&.min_gap
          paced = !gap.nil? && FrameRate.pace == :terminal
          tmux = ENV['TMUX'] ? 'tmux' : ENV['STY'] ? 'screen' : nil
          from = @terminal_source || :environment
          name =
            if from == :set then pr ? "#{pr.name} (set)" : 'none (set)'
            elsif tmux then "behind #{tmux}"
            elsif @terminal_answer then @terminal_answer
            elsif pr then "#{pr.name} (KONSOLE_VERSION#{from == :environment && @terminal_asked ? ', no XTVERSION answer' : ''})"
            else @terminal_asked ? 'unknown (no XTVERSION answer)' : 'unknown'
            end
          how = paced ? "paced #{(gap * 1000).round} ms" : gap ? 'unpaced (ui.pace :exact)' : 'unpaced'
          # (NAV f's row names the terminal only when it paces writes: the
          # row is full already; ui.frame_rate[:terminal] has the rest)
          short = paced ? "#{@terminal_answer || pr.name} paced" : nil
          { name: name, from: from, profile: pr&.name, paced: paced, gap_ms: gap && (gap * 1000).round(1), text: "terminal: #{name}, #{how}", short: short }
        end

        # The pacing in use (FrameRate.pace).
        def pace = FrameRate.pace

        # Once a process: a line when the typed target is more than the
        # terminal shows.  Paced (:terminal, the default) on a terminal
        # with a gap, above its #max_shown_fps (Konsole before 26.04: about
        # 83): writes are paced, and target 60 is the smoothest; with
        # :exact, where the target collapses (above 100 there: about 25
        # shown a second).  Returns the line printed, or nil.
        def pace_notice(out = $stdout)
          pr = terminal_profile
          return nil if FrameRate.pace_noticed || pr.nil? || pr.min_gap.nil?
          best = pr.max_shown_fps.floor
          who = pr.name.start_with?('Konsole') ? 'Konsole before 26.04' : pr.name
          if FrameRate.pace == :terminal
            return nil unless @target_fps > best
            line = "#{who} shows at most about #{best} frames a second: pacing writes; target 60 is the smoothest on a 120 Hz display; ui.pace :exact turns pacing off"
          else
            return nil unless pr.collapses?(1.0 / @target_fps)
            line = "#{pr.name} shows a frame only #{(pr.short * 1000).round} ms after output stops, so at #{@target_fps.round} fps it shows about " \
                   "#{pr.collapsed_fps.round} a second: ui.target_fps = 60 (or up to #{best}), or ui.pace :terminal (frames spaced for it)"
          end
          FrameRate.pace_noticed = true
          out.puts "\e[33m#{line}\e[0m"
          line
        end

        # The painter's pacing (UI::Pacer): deadlines, and each frame's
        # paint, write, and wait times.
        attr_reader :pacer

        # The panes' adaptive rates (UI::PaneRates): live panes at the
        # target rate, slowing in steps under load.
        attr_reader :rates

        # fps (frames written), the painter's CPU per frame (p50 ms), kB/s
        # written, and the pacing breakdown (UI::Pacer#breakdown: refreshes
        # against the target, paint, write, and wait times), as a Hash and
        # as text ("60/60 Hz · 30 written · paint 0.4 write 0.1 wait
        # 15.9+0.1 ms · 18 kB/s").  Written frames top out near the fastest
        # visible pane's rate (meters and scopes: 30/s): nothing changes
        # between its draws.
        def frame_rate
          now = @clock.call
          rows = @written_lock.synchronize { @written.select { |t, _| t > now - WINDOW } }
          kbs = rows.sum { |_, b| b } / WINDOW / 1000.0
          cpu = UI.percentiles(@frames.last(120).map { |f| f[0] * 1000 })[:p50] || 0
          f = (rows.length / WINDOW).round
          pace = @pacer.breakdown(window: WINDOW)
          text = pace[:refreshes] > 0 ? "#{@pacer.readout(window: WINDOW)} · #{kbs.round} kB/s" : "#{f} fps · #{format('%.1f', cpu)} ms · #{kbs.round} kB/s"
          # (the live panes' redraws, when the slowest is under the painter's
          # rate: the painter ran 60/60 Hz while the envelope preview drew
          # 9.5 times a second, rates level 3; inspector-nav-1, the
          # maintainer: "the UI heading says it's at 60fps")
          slow = slowest_live_pane(now)
          if slow && slow[1] < @target_fps * 0.9
            note = " (#{slow[0]} #{slow[1] >= 10 ? slow[1].round : slow[1]}/s)"
            text = text.include?(' Hz') ? text.sub(' Hz', " Hz#{note}") : text.sub(' fps', " fps#{note}")
          end
          text += " · #{@rates.readout}" if @rates.level > 0
          # (what was detected, and whether writes are paced for it:
          # term-detect-1)
          term = terminal_info
          text += " · #{term[:short]}" if term[:short]
          { terminal: term[:text], fps: f, cpu_ms: cpu, kb_per_s: kbs.round(1), pacing: pace, rates: @rates.to_h, live_panes: slow && { name: slow[0], fps: slow[1] }, text: text }
        end

        # The UI::Perf recording this screen's frames (`ui.perf`), or nil.
        def perf = @pacer.perf

        # Starts recording frames into a new UI::Perf (replacing one that
        # runs); options as for Perf.new (+ack:+ defaults to the screen's
        # #perf_ack).  Returns it.
        def start_perf(**opts)
          stop_perf
          p = Perf.new(clock: @clock, ack: perf_ack, target: @target_fps, **opts)
          p.count_data(feed) if respond_to?(:feed) && feed.respond_to?(:published)
          perf_identify(p)
          @pacer.perf = p
          @rates.perf = p
          p
        end

        # Stops recording; returns the UI::Perf (kept for its report), or
        # nil.
        def stop_perf
          p = @pacer.perf
          @pacer.perf = nil
          @rates.perf = nil
          p&.stop
        end

        private

        # The terminal query kind ui.perf uses on this screen (nil: none,
        # the band's input is Reline's).
        def perf_ack = nil

        # Fills in the terminal's identity (screens with a terminal of
        # their own also ask it).
        def perf_identify(p)
          p.identify(size: [@rows, @cols])
        end

        # [name, measured redraws/s] of the slowest visible pane that wants
        # the painter's rate (meters and live panes, UI::PaneRates), or nil
        # (screens without per-pane draws: #live_panes is theirs).
        def slowest_live_pane(now)
          names = respond_to?(:live_panes, true) ? live_panes : nil
          return nil if names.nil? || names.empty?
          m = @rates.measured(now)
          names.map { |n| [n, m[n] || 0.0] }.min_by(&:last)
        end

        def init_frame_rate(target)
          @target_fps = target
          @written = []
          @written_lock = Mutex.new
          @pacer = Pacer.new(target, clock: @clock)
          @rates = PaneRates.new(target, clock: @clock)
          @render_load = nil
          @terminal_answer = nil # (#terminal_identified)
          @terminal_asked = false
          @terminal_source = nil
          @terminal_info = nil # (cached #terminal_info, cleared by #apply_timing)
          @pacer.on_frame = ->(f) { @rates.observe(f.paint + f.write, @render_load, f.at) }
          apply_timing
        end

        public

        # Times frames to snapshots or not, as FrameRate.snapshot_timed says
        # now (at start, and from `ui.smooth` while the screen runs).
        def apply_timing
          @terminal_info = nil
          @pacer.min_gap = FrameRate.pace == :terminal ? terminal_profile&.min_gap : nil
          if FrameRate.snapshot_timed
            @pacer.timing ||= SnapshotTiming.new(-> { @feed }, @pacer)
            # (timed frames come up to the window early: panes at the
            # painter's rate stay due on each of them)
            @rates.slack = Pacer::TIMING_WINDOW
          else
            @pacer.timing = nil
            @rates.slack = 0.0
          end
          nil
        end

        private

        # Which of the panes due this frame draw (UI::PaneRates): +items+
        # are [key, name, pane, explicit rate or nil, drawn_at]; all of
        # them on a +full+ frame.  Returns the keys that draw, and notes
        # the render load from +snap+.
        def panes_to_draw(items, now, full, snap)
          @render_load = snap&.load
          @rates.begin_frame(now)
          # (reused Arrays, no per-pane candidate Arrays: the painter's
          # steady state allocates nothing here; ui-perf-1.  The keys come
          # back in no particular order: callers ask include?)
          out = (@draw_keys ||= [])
          keys = (@cand_keys ||= [])
          lates = (@cand_lates ||= [])
          out.clear
          keys.clear
          lates.clear
          items.each do |key, name, pane, explicit, drawn_at|
            pr = PaneRates.priority_of(name, pane)
            if full || (pr == :meter && (drawn_at.nil? || @rates.due?(pr, pane.rate, explicit, drawn_at, now)))
              out << key
            elsif drawn_at.nil?
              keys << key
              lates << Float::INFINITY
            elsif pr != :meter && @rates.due?(pr, pane.rate, explicit, drawn_at, now)
              keys << key
              lates << (now - drawn_at) * @rates.rate(pr, pane.rate, explicit)
            end
          end
          @rates.pick_into(out, keys, lates)
          out
        end

        # A pane's rate for NAV f's badges: measured redraws per second
        # ("60/s").
        def rate_text(name, now = @clock.call)
          r = @rates.measured(now)[name] || 0
          "#{r >= 10 ? r.round : r}/s"
        end

        # The painter thread's loop: frames on the Pacer's deadlines until
        # +stop+ (a Proc) is true, a failing refresh warned once.
        def paced_loop(stop)
          Thread.current.name = 'MB::Sound::UI'
          Thread.current.priority = -1
          # (a live thread: code it calls takes cached data rather than
          # reading files, e.g. Library::Index#document_entries)
          Thread.current[:mb_sound_live] = true
          @pacer.run(stop) do |now|
            yield_to_render
            refresh(now)
          rescue => e
            warn "UI painter: #{e.class}: #{e.message}" unless @painter_warned
            @painter_warned = true
            nil
          end
        rescue => e
          warn "UI painter stopped: #{e.class}: #{e.message}"
        ensure
          stop_yielding
        end

        # The painter (and, on the tiled screen, its input thread) hand the
        # GVL to the followed Session's render thread whenever that wakes
        # (UI::Yielding, Yielding.painter; ui-perf-2): a pane draw otherwise
        # kept the render thread waiting up to Ruby's 10 ms timeslice.
        # Joins when the render thread is first known or changes (a new
        # Session), on the painter thread before each frame: two ivar reads
        # and a comparison when nothing changed, no allocation.
        #
        # The Session to follow is the one the frame attaches to: before the
        # first frame attached it, the painter's first frame (a cold one,
        # 10-17 ms of layout and first compiles) ran without yielding, and
        # :low's 11 ms queue ran dry at a new Session's first play
        # (fixes-19).
        def yield_to_render
          return unless Yielding.painter
          s = @attached || (respond_to?(:follow_target, true) ? follow_target : nil)
          t = s&.render_thread
          t = nil unless t&.alive?
          return if t.equal?(@yield_render)
          @yield_render = t
          input = Yielding.input && defined?(@reader) ? @reader : nil
          if t
            Yielding.join(Thread.current, render: t)
            Yielding.join(input, render: t) if input
          else
            stop_yielding
          end
        end

        # The painter and input threads stop yielding (the painter's loop
        # ended, or no render thread to follow).
        def stop_yielding
          @yield_render = nil
          Yielding.leave(Thread.current)
          Yielding.leave(@reader) if defined?(@reader) && @reader
        end

        # Times a terminal write for the Pacer's breakdown.
        # (with `ui.pace :terminal` the write first waits out the
        # terminal's least gap since the last one: Pacer#hold_before_write)
        def timed_write
          @pacer.hold_before_write
          t = @clock.call
          yield
        ensure
          t1 = @clock.call
          @pacer.note_write(t1 - t)
          @pacer.wrote_at(t1)
          @pacer.perf&.wrote(t, t1)
        end

        # Notes a frame of +bytes+ written at +now+.
        def note_written(now, bytes)
          @written_lock.synchronize do
            @written << [now, bytes]
            @written.shift while @written.length > 1 && @written[0][0] < now - WINDOW
          end
        end
      end
    end
  end
end

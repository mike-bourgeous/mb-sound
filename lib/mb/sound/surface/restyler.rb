module MB
  module Sound
    module Surface
      # Changes encoder ring styles to suit what the encoders turn (the
      # maintainer, 2026-12-13: "B+C as a setting, D opt-in.  It might be
      # useful to define a custom preset for the encoder LEDs per song as
      # well").  The mapper reports the kinds of the encoders showing after
      # every refresh (Mapper#on_rings: RingStyle kinds with where each
      # came from); this decides by #setting (RingStyle::SETTINGS) whether
      # that refresh restyles, and the profile sends it (Profile#send_rings:
      # on a B-Control one chain of the encoders whose style changes, each
      # at its current value, no value message after).
      #
      # What a restyle costs on a B-Control (hw3-hw5, 2026-12-13): ~55 ms
      # an encoder (765 ms for eight); the ring blanks while it is defined
      # again, even with its default at the current value; the unit's fader
      # motors engage audibly on every partial upload.  So:
      #
      # - only encoders whose style changes are sent, in one chain;
      # - requests within COALESCE seconds become one (a quick double page
      #   change sends the last styles once);
      # - it waits until the page's values and motor targets have gone out
      #   (at most SETTLE seconds), so the blank and the motors fall into
      #   the faders' own move;
      # - an encoder under a hand (Model#quiet?) waits for the hand to
      #   leave (looked at again every RETRY seconds);
      # - a chain that fails leaves the profile's idea of the unit's styles
      #   as it was and says so once;
      # - the motor guard covers the upload (Model#guard_motors);
      # - nothing is sent while the profile does not know the unit's styles
      #   (before its setup's upload, with `setup: false`, after a failed
      #   upload).
      # What `surface.rings` shows: a row per encoder (+n+, +label+ the
      # param, +kind+ and +source+ from Mapper#ring_kinds, +style+ the
      # device's name for the style it should show, +unit+ the one it shows
      # as far as the profile knows), and the +setting+.
      RingView = Data.define(:setting, :rows) do
        def to_s
          lines = ["rings: #{setting.inspect} (#{RingStyle::SETTINGS[setting]})"]
          w = [rows.map { |r| r.label.to_s.length }.max || 0, 8].max
          rows.each do |r|
            lines << format("  E%d %-#{w}s %-9s %-5s %-14s%s", r.n, r.label || '-', r.kind, r.style,
                            r.source == :pages_differ ? 'generic: pages differ' : "from #{r.source}",
                            r.unit == r.style ? '' : " (the unit shows #{r.unit || 'unknown'})")
          end
          lines.join("\n")
        end

        def inspect = to_s
        def pretty_print(q) = q.text(to_s)
      end

      # One encoder of a RingView.
      RingView::Row = Data.define(:n, :label, :kind, :source, :style, :unit)

      class Restyler
        # Seconds after the last request before sending.
        COALESCE = 0.15

        # Most seconds to wait for the page's values to leave first.
        SETTLE = 1.0

        # Seconds between looks at encoders waiting for a hand to leave.
        RETRY = 0.1

        attr_reader :setting, :link, :last_status

        # The kinds the setting takes from the last report ({ n => [kind,
        # source] }): under :design in a track focus those decided across
        # its pages (Mapper#aligned_ring_kinds), else the page's
        # (Mapper#ring_kinds).
        def kinds = @lock.synchronize { chosen_kinds }

        # +link+: a Surface::Link; +setting+: a RingStyle::SETTINGS key;
        # +out+ is called with messages; +thread+ false sends at once from
        # #want (specs: then #flush runs on the caller's thread).
        def initialize(link, setting: :design, out: nil, clock: nil, thread: true)
          @link = link
          @profile = link.profile
          @model = link.model
          @setting = Mappings.check_ring_styles(setting)
          @out = out
          @clock = clock || -> { MB::U.clock_now }
          @lock = Mutex.new
          @cond = ConditionVariable.new
          @wanted = nil
          @sending = false
          @kinds = {}.freeze
          @aligned = nil
          @due = nil
          @failed = nil
          @last_status = nil
          @stop = false
          @thread = nil
          start if thread && available?
        end

        # True when the device can set ring styles.
        def available? = !@profile.ring_style(:generic).nil?

        # The mapper's report: +kinds+ ({ n => [kind, source] }) gathered for
        # +reason+ (:focus, :page, :encoders, or :console: a command), and
        # +aligned+, a track focus's kinds decided across its pages (nil in
        # DESIGN): what :design gives there, set once on entering the focus
        # (the maintainer, 2026-12-13), while :pages follows each page.
        def want(kinds, reason, aligned = nil)
          @lock.synchronize do
            @kinds = kinds.freeze
            @aligned = aligned&.freeze
          end
          request(reason)
        end

        # True when a refresh for +reason+ restyles under the setting.
        def applies?(reason)
          case @setting
          when :static then false
          when :design then reason != :encoders
          else true
          end
        end

        # Changes when rings follow (RingStyle::SETTINGS): :static sends
        # the base styles back, the others the styles of the encoders
        # showing.
        def setting=(setting)
          # (the setting and its request together: a report gathered under
          # the old setting can't land after them)
          request(nil, setting: Mappings.check_ring_styles(setting))
        end

        # Forgets a waiting request (`surface.reload`: the base styles stay
        # until the next change).
        def forget
          @lock.synchronize { @wanted = nil }
        end

        # Sends what can go now of the waiting request: the encoders whose
        # style differs from the unit's and are not under a hand.  Returns
        # the profile's status line, or nil when nothing was sent.
        def flush
          wanted = @lock.synchronize { @wanted } or return nil
          unit = @profile.unit_rings
          if unit.empty?
            # (styles unknown: no upload yet, `setup: false`, or one that
            # failed; nothing is written to the unit until one works)
            @lock.synchronize { @wanted = nil if @wanted.equal?(wanted) }
            return nil
          end
          changes = {}
          waiting = false
          wanted.each do |n, style|
            next if style.nil? || unit[n] == style

            id = Mapper::ENCODER_IDS[n]
            if @model.quiet?(id)
              waiting = true
              next
            end
            changes[n] = [style, @model.value(id) || 0.0]
          end
          @lock.synchronize do
            @wanted = nil if @wanted.equal?(wanted) && !waiting
            @sending = !changes.empty?
          end
          return nil if changes.empty?

          status = begin
            @profile.send_rings(@link, changes)
          ensure
            @lock.synchronize { @sending = false }
          end
          @model.guard_motors
          @last_status = status
          if status.to_s.start_with?('sysex: sent')
            changes.each { |n, (_, v)| @model.redefined(Mapper::ENCODER_IDS[n], v) }
            @failed = nil
          else
            # (once: a failed chain is not tried again until the next change)
            @lock.synchronize { @wanted = nil if @wanted.equal?(wanted) }
            say("ring styles not changed: #{status}; the unit's rings are taken as they were") unless @failed == status
            @failed = status
          end
          status
        end

        # True while a request waits or its chain is being sent.
        def waiting? = @lock.synchronize { !@wanted.nil? || @sending }

        # A line for `surface`'s status.
        def status
          return nil unless available?

          "rings: #{@setting.inspect} (#{RingStyle::SETTINGS[@setting]}); #{@profile.partial_uploads} partial " \
            "upload#{'s' unless @profile.partial_uploads == 1} (each engages the motors)" \
            "#{"; the last failed: #{@failed}" if @failed}"
        end

        # Stops the thread.
        def close
          @lock.synchronize do
            @stop = true
            @cond.broadcast
          end
          @thread&.join(2)
          @thread = nil
        end

        private

        # (under the lock) See #kinds.
        def chosen_kinds = @setting == :design && @aligned ? @aligned : @kinds

        # Waits the styles of the setting (+setting+: a new one, set here)
        # to be sent, if it restyles for +reason+ (nil: always).
        def request(reason, setting: nil)
          @lock.synchronize do
            @setting = setting if setting
            return if reason && !applies?(reason)

            k = chosen_kinds
            styles = @setting == :static ? @profile.base_rings : (k.empty? ? nil : k.transform_values { |kd, _| @profile.ring_style(kd) })
            return if styles.nil?

            @wanted = styles
            @due = @clock.call + COALESCE
            @cond.broadcast
          end
          flush unless @thread
        end

        def say(text) = @out&.call("surface: #{text}")

        def start
          @thread = Thread.new do
            Thread.current.name = 'surface rings'
            Thread.current.report_on_exception = false
            run
          end
        end

        def run
          until @stop
            due = @lock.synchronize do
              @cond.wait(@lock) while !@stop && @wanted.nil?
              @due
            end
            break if @stop

            # (requests coming in meanwhile move it later: the last one goes)
            loop do
              wait = due - @clock.call
              break if wait <= 0

              @lock.synchronize { @cond.wait(@lock, wait) unless @stop }
              break if @stop

              due = @lock.synchronize { @due }
            end
            break if @stop

            settle_by = @clock.call + SETTLE
            sleep 0.005 while @link.feedback.pending? && @clock.call < settle_by && !@stop
            begin
              flush
            rescue StandardError => e
              say("ring styles: #{e.message}")
              forget
            end
            sleep RETRY if waiting? && !@stop
          end
        end
      end
    end
  end
end

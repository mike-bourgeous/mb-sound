module MB
  module Sound
    module Surface
      # The mapping at work: listens to a Model's events and turns them into
      # session actions through a SessionSide, and sends the session's state
      # back as values and lights (control_surface.md, Mapping).  One focus
      # at a time (DESIGN in this slice): a list of pages inside a fixed
      # frame:
      #
      # - the frame (never remapped): page keys :page1-4 choose a page
      #   (pressed again: the same page wide, then columns again; SHIFT +
      #   :page4 is the fifth page), column 8 is the master column (fader 8
      #   the listening level, encoder 8 the phones level, :lower8 DIM),
      #   :user4 is SHIFT;
      # - a page's body: by the column rule (columns view: column N's fader
      #   and encoder turn param N, fader coarse, encoder fine (14 bits,
      #   eight slow turns end to end); wide view: faders params 1-7,
      #   encoders params 8-14), or a free page's own controls;
      # - the focus's keys: actions by name (ACTIONS), on press, on a hold
      #   (+holds+: once the key is held that long), with SHIFT.
      #
      # Moves are live and unjournaled while a control moves
      # (SessionSide#preview) and become one console line, one undo step,
      # GAP seconds after it stops (SessionSide#commit).  Slow actions
      # (saving, loading the next preset, auditioning, gathering a page)
      # run on a worker thread, never the surface's reading thread.  What
      # an action said (a refusal's reason too) is #message, shown on the
      # :surface pane and printed on the console.
      class Mapper
        # Seconds after a control's last move before its gesture becomes
        # one console line (UI::TurnGesture::GAP, the screen's).
        GAP = 0.6

        # Seconds between reads of the session's values (knob positions,
        # the listening level) and of what differs from the saved sound.
        POLL = 0.1
        DIFF_POLL = 0.5

        # Seconds after a control's last move during which the session's
        # value of its param is not read back onto it (a live move lands on
        # the render thread's next buffer: read sooner, the old value would
        # pull the control back).
        SETTLE = 1.5

        # In columns view a column's fader follows its encoder once the
        # encoder has been still this long (one motor move per turn, not a
        # stream of them: the replays of his hand logs sent 419 motor
        # targets in 49 s otherwise), and never within HANDS seconds of the
        # fader's own last move (a hand may still rest on it).
        FOLLOW = 0.3
        HANDS = 2.0

        # Listening level drop of DIM (dB).
        DIM_DB = 20.0

        # Actions by name, what they do (focus keys name them).
        ACTIONS = {
          revert: 'turns its column\'s param back to the saved value (the light: differs from saved)',
          prev: 'loads the previous preset of the shelf onto the track', next: 'loads the next preset of the shelf',
          compare: 'while held, plays the saved sound (the tuned one again on release)',
          audition: 'auditions the track\'s library entry', revert_all: 'turns every param back to the saved sound',
          ab: 'switches between the tuned and the saved sound (latched compare)',
          save: 'saves the tuned sound as a new preset (a bumped name)', save_over: 'saves the tuned sound over the loaded preset',
          reset: 'turns the encoder\'s param back to the saved value (wide view: pushes)',
        }.freeze

        attr_reader :model, :side, :focuses, :focus, :page_index, :view, :track, :bindings, :message, :messages, :diffs

        # +model+: a Surface::Model; +side+: a SessionSide (or a stand-in);
        # +focuses+: Focuses (Mappings.defaults); +track+: the track DESIGN
        # shows (nil: the inspector's); +worker+ false runs slow actions at
        # once (specs); +out+ is called with messages for the console.
        def initialize(model, side, focuses: Mappings.defaults, track: nil, clock: nil, worker: true, out: nil)
          @model = model
          @side = side
          @focuses = focuses
          @focus = focuses.first
          @page_index = 0
          @view = :columns
          @offset = 0
          @track = track
          @fixed_track = !track.nil?
          @bindings = { faders: {}, encoders: {} }
          @sections = {}
          @clock = clock || -> { MB::U.clock_now }
          @gestures = {}
          @touched = {}
          @follow = {}
          @last_poll = -Float::INFINITY
          @last_diff = -Float::INFINITY
          @diffs = {}
          @compare = nil
          @ab = nil
          @dim = nil
          @message = nil
          @messages = []
          @out = out
          @lock = Mutex.new
          @jobs = worker ? Queue.new : nil
          @worker = nil
          @listener = model.on_event { |e| handle(e) }
          start_worker if worker
          enqueue { refresh }
        end

        # Stops listening and the worker.
        def close
          @model.off_event(@listener)
          if @jobs
            @jobs << :stop
            @worker&.join(2)
          end
        end

        # The current Page, or nil.
        def page = @focus&.pages&.[](@page_index)

        # Shows track +track+ (nil: the inspector's again).
        def track=(track)
          @fixed_track = !track.nil?
          @track = track&.to_sym
          enqueue { refresh }
        end

        # Chooses page +n+ (0-based) of the focus, in columns view.
        def page=(n)
          @page_index = n.clamp(0, [@focus.pages.length - 1, 0].max)
          @view = :columns
          @offset = 0
          enqueue { refresh }
        end

        # Runs timed work (from the link thread): gesture ends, polls.
        def tick(now = @clock.call)
          unless @gestures.empty?
            due = @lock.synchronize { @gestures.select { |_, t| now - t >= GAP }.keys.each { |k| @gestures.delete(k) } }
            due.each { |k| enqueue { commit(k) } }
          end
          follow_faders(now)
          if now - @last_poll >= POLL
            @last_poll = now
            poll_values
          end
          if now - @last_diff >= DIFF_POLL
            @last_diff = now
            enqueue { poll_diff }
            enqueue { refresh } if !@fixed_track && @side.inspected_track && @side.inspected_track != @track
          end
        end

        # The columns for the pane: [[column, fader label, encoder label]]
        # (labels nil where nothing is bound).
        def columns
          b = @lock.synchronize { @bindings.transform_values(&:dup) }
          (1..8).map { |n| [n, b[:faders][n]&.label, b[:encoders][n]&.label] }
        end

        # "DESIGN  FILTER columns (bass)" for the pane and status.
        def title
          p = page
          name = p ? p.name.to_s.upcase : '(no page)'
          return "#{@focus.name.to_s.upcase}  #{name}  (no track: design :name, or surface.focus :design, track: :name)" unless @track

          view = p&.kind == :section && @sections.fetch(p.section, []).length <= 7 ? 'fits' : @view.to_s
          "#{@focus.name.to_s.upcase}  #{name} #{view} (#{@track})"
        end

        # The mapping as Ruby (every focus).
        def to_ruby = Mappings.to_ruby(@focuses)

        private

        def start_worker
          @worker = Thread.new do
            Thread.current.name = 'surface actions'
            Thread.current.report_on_exception = false
            loop do
              job = @jobs.pop
              break if job == :stop

              begin
                job.call
              rescue StandardError => e
                say("#{e.class == ArgumentError ? '' : "#{e.class}: "}#{e.message}")
              end
            end
          end
        end

        def enqueue(&block)
          @jobs ? @jobs << block : run_now(block)
        end

        def run_now(block)
          block.call
        rescue StandardError => e
          say("#{e.class == ArgumentError ? '' : "#{e.class}: "}#{e.message}")
        end

        def say(text)
          @message = text
          @messages << text
          @messages.shift if @messages.length > 20
          @out&.call("surface: #{text}")
        end

        # Gathers the page's params and puts them on the controls (faders
        # jump once; rings follow).
        def refresh
          @track = @side.inspected_track unless @fixed_track
          p = page
          faders = {}
          encoders = {}
          if p && @track
            if p.kind == :section
              @sections = @side.sections(@track)
              list = @sections.fetch(p.section, [])
              cols = p.eight ? 8 : 7
              if @view == :wide
                (1..cols).each { |n| faders[n] = list[@offset + n - 1] }
                (1..cols).each { |n| encoders[n] = list[@offset + cols + n - 1] }
              else
                (1..cols).each { |n| faders[n] = encoders[n] = list[@offset + n - 1] }
              end
            else
              label = ->(k) { Session::Name[k].leaf.to_s }
              p.faders.each { |n, k| faders[n] = SessionSide::Binding.new(knob: k, label: label.(k), param: nil) }
              p.encoders.each { |n, k| encoders[n] = SessionSide::Binding.new(knob: k, label: label.(k), param: nil) }
            end
          end
          faders.compact!
          encoders.compact!
          @lock.synchronize { @bindings = { faders: faders, encoders: encoders } }
          (1..8).each do |n|
            next if n == 8 && !(p&.eight)

            fb = faders[n]
            @model.set(:"fader#{n}", (fb && @side.position(fb.knob)) || 0.0, jump: true)
            eb = encoders[n]
            @model.set(:"encoder#{n}", (eb && @side.position(eb.knob)) || 0.0)
          end
          @model.set(:fader8, @side.level_position, jump: true) unless p&.eight
          page_lights
          @diffs = {}
          poll_diff
        end

        # Page keys: the current page steady (wide: slow blink), others off.
        def page_lights
          (1..4).each do |i|
            id = :"page#{i}"
            next unless @model.controls.key?(id)

            state = if i - 1 == @page_index || (i == 4 && @page_index >= 4)
                      @view == :wide ? :slow : :on
                    else
                      :off
                    end
            @model.led(id, state)
          end
          # (the focus code on the focus keys: DESIGN on, off)
          @model.led(:user1, :on) if @model.controls.key?(:user1)
          @model.led(:user2, :off) if @model.controls.key?(:user2)
        end

        def handle(e)
          case e.type
          when :move then move(e)
          when :press then press(e)
          when :release then release(e)
          when :hold then hold(e)
          when :hello then enqueue { refresh }
          end
        end

        def move(e)
          c = e.control
          n = c.index
          if n == 8 && !page&.eight
            master(c, e.value)
            return
          end
          b = @lock.synchronize { (c.fader? ? @bindings[:faders] : @bindings[:encoders])[n] } or return
          @side.preview(b.knob, e.value)
          t = e.time || @clock.call
          @lock.synchronize do
            @gestures[b.knob] = t
            @touched[b.knob] = t
          end
          # (the column's other control on the same param follows: a ring at
          # once, a motor fader once the encoder is still: #follow_faders)
          if @view == :columns
            if c.fader?
              @model.set(:"encoder#{n}", e.value)
            else
              @lock.synchronize { @follow[n] = [t, e.value] }
            end
          end
        end

        def master(c, v)
          if c.fader?
            @side.level_position = v
            @dim = nil
          else
            @side.preview(:phones, v) if @side.position(:phones)
          end
        end

        def press(e)
          id = e.id
          if (m = id.to_s.match(/\Apage(\d)\z/))
            i = m[1].to_i - 1
            i = 4 if i == 3 && e.shift
            choose_page(i)
            return
          end
          if id == :lower8
            dim
            return
          end
          keys = e.shift ? @focus.shift_keys : @focus.keys
          action = keys[id] or return
          act(action, e.control)
        end

        def release(e)
          a = @focus.keys[e.id]
          end_compare if a == :compare
        end

        def hold(e)
          holds = e.shift ? @focus.shift_holds : @focus.holds
          seconds, action = holds[e.id]
          return unless action && (e.duration.to_f - seconds).abs < 1e-6

          act(action, e.control)
        end

        def choose_page(i)
          return if i >= @focus.pages.length
          return say('no track to design: design :name (or surface.focus :design, track: :name)') unless @track || i != @page_index

          if i == @page_index && page&.kind == :section
            n = @sections.fetch(page.section, []).length
            if n <= 7
              say("#{page.name.to_s.upcase} fits (#{n} params)")
              return
            end
            if @view == :columns
              @view = :wide
            else
              @view = :columns
              @offset = @offset + 14 < n ? @offset + 14 : 0
            end
          else
            @page_index = i
            @view = :columns
            @offset = 0
          end
          enqueue { refresh }
        end

        def dim
          if @dim
            @side.level_position = @dim
            @dim = nil
            @model.led(:lower8, :off)
          else
            @dim = @side.level_position
            down = @dim <= 0 ? 0.0 : [@dim - DIM_DB / -SessionSide::LEVEL_FLOOR_DB, 0.0].max
            @side.level_position = down
            @model.led(:lower8, :on)
          end
          @model.set(:fader8, @side.level_position, jump: true) unless page&.eight
        end

        def act(action, control)
          track = @track
          unless track
            say('no track to design: design :name (or surface.focus :design, track: :name)')
            return
          end
          case action
          when :revert, :reset
            b = @lock.synchronize { (action == :reset ? @bindings[:encoders] : @bindings[:faders])[control.index] }
            return say('nothing on that column') unless b
            return say("#{b.label} is not a saved param of #{track}'s preset") unless b.param

            enqueue { @side.revert(track, b.param); say("#{b.label} back to the saved value"); refresh }
          when :revert_all then enqueue { @side.revert(track); say("#{track} back to the saved sound"); refresh }
          when :prev, :next
            enqueue do
              e = @side.step(track, action == :next ? 1 : -1)
              say("#{track} plays #{e&.name.inspect}")
              refresh
            end
          when :audition then enqueue { @side.audition(track); say("auditioning #{track}'s preset") }
          when :compare then start_compare(track)
          when :ab then @compare ? end_compare : start_compare(track, latched: true)
          when :save, :save_over
            enqueue do
              path = @side.save(track, replace: action == :save_over)
              say(path ? "saved #{track}'s sound: #{path}" : "#{track}: nothing saved")
            end
          else
            say("no action #{action.inspect} (#{ACTIONS.keys.map(&:inspect).join(', ')})")
          end
        end

        def start_compare(track, latched: false)
          saved = @side.saved_values(track)
          return say("#{track} plays as saved: nothing to compare") if saved.empty?

          @compare = @side.values(saved.keys)
          @side.restore(saved)
          @model.led(:lower3, latched ? :fast : :on) if @model.controls.key?(:lower3)
          @model.led(:lower6, :fast) if latched && @model.controls.key?(:lower6)
          say(latched ? 'B: the saved sound (A/B again: the tuned one)' : 'the saved sound while held')
        end

        def end_compare
          return unless @compare

          @side.restore(@compare)
          @compare = nil
          @model.led(:lower3, :off) if @model.controls.key?(:lower3)
          @model.led(:lower6, :off) if @model.controls.key?(:lower6)
          say('A: the tuned sound')
        end

        def commit(knob)
          @side.commit(knob)
        end

        # Moves a fader to its encoder's value once the encoder is still,
        # unless a hand moved the fader lately (see FOLLOW, HANDS).
        def follow_faders(now)
          return if @follow.empty?

          due = @lock.synchronize do
            next nil if @follow.empty?

            d = @follow.select { |_, (t, _)| now - t >= FOLLOW }
            d.each_key { |n| @follow.delete(n) }
            d
          end
          return unless due

          due.each do |n, (_, v)|
            last = @model.last_input(:"fader#{n}")
            next if last && now - last < HANDS

            @model.set(:"fader#{n}", v)
          end
        end

        # Values the session changed by itself (a console turn, a ramp)
        # back on the controls; never a control being moved.
        def poll_values
          now = @clock.call
          b = @lock.synchronize { @bindings }
          moving = @lock.synchronize { @touched.select { |_, t| now - t < SETTLE }.keys }
          b[:faders].each do |n, x|
            next if moving.include?(x.knob)

            v = @side.position(x.knob)
            @model.set(:"fader#{n}", v) if v && ((@model.value(:"fader#{n}") || -1) - v).abs > 0.5 / 1024
          end
          b[:encoders].each do |n, x|
            next if moving.include?(x.knob)

            v = @side.position(x.knob)
            @model.set(:"encoder#{n}", v) if v && ((@model.value(:"encoder#{n}") || -1) - v).abs > 0.5 / 16_384
          end
        end

        # The upper keys' lights: on for a column whose param differs from
        # the saved preset.
        def poll_diff
          return unless @track

          d = @side.diff(@track) || {}
          @diffs = d
          b = @lock.synchronize { @bindings[:faders] }
          (1..7).each do |n|
            id = :"upper#{n}"
            next unless @model.controls.key?(id) && @focus.keys[id] == :revert

            x = b[n]
            @model.led(id, x&.param && d.key?(x.param) ? :on : :off)
          end
        end
      end
    end
  end
end

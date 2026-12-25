module MB
  module Sound
    module Controls
      # A hand on a parameter: an Address on a device, held by a +layer+
      # (:set, learned or assigned, saved with the set; :sound, a knob's
      # own `cc:` from its code, a rack document, or `bind_cc`; :profile,
      # a device's panel control on its focused panel's column), moving
      # knob +target+ (a Session knob name: a parameter's cell, a track's
      # panel knob, a Session or rack knob), with +takeover+ (:pickup for a
      # control without a motor, :jump for one with; nil: the knob's own)
      # and +button+ (BUTTONS, or nil).  +device+ is the
      # Session MIDI input's name (nil: the default input).  +bits+ 7 pins
      # a plain controller 0..31 to 7 bits (else it follows its 14-bit
      # pair while the input's decoder holds it as one, as a knob's cc:
      # does).
      # +serial+: which knob a column has had, so a control picks the next
      # one up anew (ColumnFinder::Columns).
      Binding = Struct.new(:layer, :device, :address, :target, :takeover, :button, :control, :bits, :serial, keyword_init: true) do
        include OneLinePrint

        # The Ruby line that makes it (`assign :"pad/cutoff", cc: 74,
        # input: "KRONOS"`), for set documents and listings.
        def to_ruby
          opts = [address.to_ruby]
          opts << "input: #{device.inspect}" if device
          opts << "button: #{button.inspect}" if button && layer == :set
          opts << 'bits: 7' if bits == 7
          "assign #{target.inspect}, #{opts.join(', ')}"
        end

        def to_s
          from = [device, control ? control.to_s : address.label].compact.join(' ')
          "#{target} <- #{from} (#{layer}#{", #{takeover}" if takeover}#{", #{button}" if button})"
        end

        # The console shows the line that makes it.
        def inspect = "#<#{to_ruby}>"

        # The control it is, for the knobs it moves (Knob#controller_move's
        # source:), one object while it stays so: a move makes none.
        def source
          s = @source
          return s if s && s[0].equal?(device) && s[1].equal?(address.key) && s[2] == serial
          @source = (serial ? [device, address.key, serial] : [device, address.key]).freeze
        end
      end

      # The one controller layer (live knobs M2, plan.md section 1b): every
      # MIDI input device's controller events resolve here to at most one
      # binding, the set's over the sound's over the profile's, and move
      # that binding's knob on the event's own frame (the Session calls
      # #dispatch for each rendered span, after its inputs are read and its
      # changes land, before knobs advance; takes replay it as they replay
      # the inputs).  A device (#device) is a Session MIDI input with a
      # Profile (its controls' roles and addresses) and a focus: a
      # keyboard's panel follows the track its notes play (:notes; while
      # `design` has its keys, the track designed), DESIGN
      # (:design), or a named track.  Play controls go on to the track as
      # they always did (taps; sources stay sources); panel controls are
      # bound.  Controls without a motor pick a value up (the knob moves
      # once the control passes it); with one, they jump and are sent the
      # value when another hand moves it (#feedback!), never their own.
      # A control surface on a link (`surface 'BCF2000'`) reaches the same
      # set bindings through its mapper (#surface_event).
      #
      #     session.controls.device('KRONOS', profile: Profile.kronos, follow: :notes)
      #     session.assign(:"pad/cutoff", Address.new(kind: :cc, number: 22), input: 'KRONOS')
      #     session.learn(:"pad/cutoff")      # the next panel control moved
      class Layer
        # A device: its input's +name+, Profile (nil: none, every
        # controller a panel control), +follow+ (:notes, :design, or a
        # track name), +output+ (anything with #write(bytes): where
        # feedback goes; nil for none), and +surface+ (true when its
        # events come through a control surface's mapper).
        Device = Struct.new(:name, :profile, :follow, :output, :surface, keyword_init: true)

        # Seconds (of the session's frames) a learn waits for a panel
        # control; then it stops with a line (knobs-fixes-1: a learn the
        # sound pane's l key started waited silently and bound a slider
        # moved 44 s later, his "env attack seemed to auto-bind").  Counted
        # in frames from the learn's own frame, so a take's replay stops it
        # where it stopped live.
        LEARN_WAIT = 30

        attr_reader :session

        def initialize(session)
          @session = session
          @lock = Mutex.new
          @devices = {}.freeze
          @set = [].freeze
          @set_index = {}.freeze
          @learning = nil
          @learns = 0
          @state = {}
          @moving = {} # ({ device name => [its Columns, { control => Binding }] }: #column_binding)
          @moving_sound = {}.compare_by_identity # ({ knob => Binding }: #sound_binding)
          @fresh = {} # ({ device name => the track its columns were found fresh for }, while a span's events are dispatched: #stale?)
          @dispatching = false
          @toggles = {}.compare_by_identity # (knob => [last press, its frame]: #switch_position)
          @moved_by = {}
          @column_serial = 0 # (never one twice: a device that comes back picks up anew)
          @columns = {}.freeze # ({ device name => ColumnFinder::Columns })
          @replaced = {} # ({ device name => [[landing frame, the Columns before it], ...] } in the span: #landed_columns)
          @finder = ColumnFinder.new(self)
          @event_frame = nil # (the frame of the event resolving now)
          @moved_frame = {} # (the frame each device's panel last moved)
          @span_sound = nil # (the sound bindings, once a span: #sound_for)
          @sound_cache = nil # ([walk generation, controller generation, list]: #sound_list)
          @span_armed = nil # (the armed tracks, once a span: #focus_track)
          @said = Set.new # (what #once said)
        end

        # Adds or changes device +name+ (a Session MIDI input's name;
        # nil for the default input): +profile+ (a Profile or a shipped
        # profile's name), +follow+ (:notes, the default; :design; or a
        # track name), +output+ for feedback, +roles+ to re-role controls
        # for the set ({ ribbon: :panel }).  Returns the Device.
        def device(name, profile: nil, follow: nil, output: nil, roles: nil, surface: nil)
          name = device_name(name)
          dev = @lock.synchronize do
            d = @devices[name]&.dup || Device.new(name: name, profile: nil, follow: :notes, output: nil, surface: false)
            d.profile = profile.is_a?(Profile) ? profile : Profile.named(profile) if profile
            d.profile = d.profile.with_roles(roles) if roles && d.profile
            d.follow = follow.is_a?(String) ? follow.to_sym : follow if follow
            d.output = output if output
            d.surface = surface unless surface.nil?
            d.freeze
            @devices = @devices.merge(name => d).freeze
            # (its columns are found again, so the take running now has a
            # line that says them: they outlive a take and `clear_set`)
            @columns = @columns.reject { |k, _| k == name }.freeze
            @finder.forget(name)
            @said = Set.new
            # (set bindings made before the device came, a set document's:
            # their controls, takeover, and switches from its profile now)
            @set = @set.map { |b|
              next b unless b.device == name && b.control.nil? && d.profile
              c = control_of(name, b.address) or next b
              Binding.new(**b.to_h, control: c, takeover: b.takeover || (c.motor ? :jump : :pickup), button: b.button || c.button)
            }.freeze
            reindex
            d
          end
          # (its page at once, not at the first touch: that touch works, and
          # a take has the line that says the columns)
          @finder.look(dev) if panel_devices.include?(dev) && device_track(dev)
          dev
        end

        # The devices ({ name => Device }).
        def devices = @devices

        # True if what is on input +name+ reaches its bindings: a device, or an
        # input the Session reads (`arm :pad, input: 'KRONOS'`) without one.
        def here?(name) = name.nil? || @devices.key?(name) || !@session.midi_inputs[name]&.input.nil?

        # Forgets device +name+ (its set bindings stay, for when it comes
        # back).
        def forget_device(name)
          name = device_name(name)
          @lock.synchronize do
            @devices = @devices.reject { |k, _| k == name }.freeze
            @columns = @columns.reject { |k, _| k == name }.freeze
            @finder.forget(name)
          end
        end

        # The devices whose panel shows a page (keyboards; a surface has a
        # mapper of its own).
        def panel_devices = @devices.values.select { |d| !d.surface && d.profile&.controls&.any?(&:slot) }

        # The track device +d+'s panel follows, or nil.
        def device_track(d) = focus_track(d, fresh: true)

        # True while a take from before live knobs M5 replays: no line of it
        # says what a keyboard's knobs and sliders held, which was the
        # track's declared knobs in the order its code made them
        # (Take::Replay#schedule sets it; ColumnFinder#code_order).
        attr_writer :code_order

        # A surface's DESIGN page changed (ColumnFinder#show).
        def show_page(...) = @finder.show(...)

        # Another row was picked in the inspector: the panels that follow it
        # look again before a hand moves one.
        def look_again
          panel_devices.each { |d| @finder.look(d) if @finder.stale?(d, device_track(d)) }
        end

        # True while a hand is on device +name+'s panel at frame +f+: it moved
        # one of its controls less than ColumnFinder::HELD seconds ago.
        def hand_on?(name, f = @session.run_frame)
          at = @moved_frame[name]
          !at.nil? && f - at < ColumnFinder::HELD * @session.output.sample_rate
        end

        # True if one of device +name+'s controls moved after frame +f+.
        def moved_since?(name, f) = (at = @moved_frame[name]) ? at > f : false

        # What device +name+'s knobs and sliders turn (ColumnFinder::Columns),
        # as last landed, or nil.
        def columns_of(name) = @columns[name]

        # What each keyboard's knobs and sliders hold, as last landed (the
        # surface pane, on the painter's thread: a page gone stale is looked
        # for on the way); one with the columns +names+, a surface's drawn
        # above, only says so.
        def column_lines(names = nil)
          look_again
          panel_devices.filter_map do |d|
            cols = @columns[d.name] or next
            cols.names == names ? "#{d.name}: knobs and sliders 1-8 as the columns above" : "#{d.name} knobs and sliders: #{cols}"
          end
        end

        # Gives device +name+ the columns +names+ of +track+'s page +title+,
        # through the change queue, so a take replays it on the same frame.
        def columns(name, track, title, names)
          @session.change(:columns, name.to_s.to_sym, @session.now, data: { track: track, page: title }) { |_t| set_columns(name, track, title, names, @session.landing_frame) }
          nil
        end

        # (#columns, landing at session frame +frame+)
        def set_columns(name, track, title, names, frame = nil)
          @lock.synchronize do
            was = @columns[name]
            (@replaced[name] ||= []) << [frame, was] if frame
            serials = names.each_with_index.map { |n, i| was && was.names[i] == n ? was.serials[i] : (@column_serial += 1) }
            cols = ColumnFinder::Columns.new(track: track, title: title.dup.freeze, names: names.dup.freeze, serials: serials.freeze)
            @columns = @columns.merge(name => cols).freeze
          end
        end

        # Says that device +d+'s page couldn't be found (+e+), once.
        def trouble(d, e) = once([d.name, :columns, e.message], "#{d.name}: its knobs and sliders keep their last page (#{e.class}: #{e.message.lines.first&.strip})")

        # The name device or input +name+ goes by here: a device's or a
        # Session MIDI input's that is the same but for case (MIDI ports
        # match without case: `surface 'kronos'` is the KRONOS), else
        # +name+.  Nil for the default input.
        def device_name(name)
          return nil if name.nil?
          n = name.to_s
          return n if @devices.key?(n)
          @devices.each_key { |k| return k if k&.casecmp?(n) }
          @session.midi_inputs.each_key { |k| return k.to_s if k && k.to_s.casecmp?(n) }
          n
        end

        # The set's bindings (learned or assigned), in the order made.
        def bindings = @set

        # The set binding moving +target+ (the first, if several devices
        # hold it), or nil.
        def binding(target)
          t = target.to_sym
          @set.find { |b| b.target == t }
        end

        # Binds +address+ on device +device+ (an input name; nil for the
        # default input) to knob +target+ as a set binding, replacing what
        # that address had there.  +button+ :momentary, :toggle, or
        # :unit_toggle for a switch (BUTTONS); +takeover+ from the
        # device's control (:jump with a motor, else :pickup) unless given.
        # Returns the Binding.
        def assign(target, address, device: nil, button: nil, takeover: nil, bits: nil)
          address = Address.from(address)
          raise ArgumentError, "bits: is 7 or nil (got #{bits.inspect})" unless [nil, 7].include?(bits)
          unless button.nil? || BUTTONS.include?(button)
            raise ArgumentError, "button: is :momentary (on while held), :toggle (each press flips), or :unit_toggle " \
                                 "(each message flips: a switch that alternates on and off by itself) (got #{button.inspect})"
          end
          device = device_name(device)
          check_device!(device)
          ctrl = control_of(device, address)
          check_panel!(device, address, ctrl)
          b = Binding.new(layer: :set, device: device, address: address, target: target.to_sym,
                          takeover: takeover || (ctrl && (ctrl.motor ? :jump : :pickup)), button: button || ctrl&.button, control: ctrl, bits: bits)
          # (a 14-bit pair named outright: the input decodes it as one from
          # its first value, as a knob's cc: [1, 33] has it)
          @session.midi_inputs[device]&.param_decoder&.pair(address.number) if address.kind == :cc14
          @lock.synchronize do
            # (one binding a knob on each device: assigning it again on the
            # same device replaces the last, as a learn again does)
            @set = (@set.reject { |x| x.device == device && (same_address?(x.address, address) || x.target == b.target) } + [b]).freeze
            reindex
          end
          b
        end

        # Removes the set bindings moving +target+ (on +device+ only, if
        # given).  Returns the removed bindings.
        def unassign(target, device: nil)
          t = target.to_sym
          gone = nil
          @lock.synchronize do
            dn = device_name(device)
            gone, keep = @set.partition { |b| b.target == t && (device.nil? || b.device == dn) }
            @set = keep.freeze
            reindex
          end
          gone
        end

        # Takes the set bindings moving any of knobs +targets+ out (an
        # untracked track's; Session#drop_bindings).  Returns them.
        def take_bindings(targets)
          ts = targets.map(&:to_sym)
          gone = nil
          @lock.synchronize do
            gone, keep = @set.partition { |b| ts.include?(b.target) }
            @set = keep.freeze
            reindex
          end
          gone
        end

        # Puts +bindings+ (taken by #take_bindings) back as they were, each
        # replacing what holds its address or knob on its device now.
        def put_bindings(bindings)
          @lock.synchronize do
            set = @set
            bindings.each { |b|
              set = set.reject { |x| x.device == b.device && (same_address?(x.address, b.address) || x.target == b.target) } + [b]
            }
            @set = set.freeze
            reindex
          end
          bindings
        end

        # Learns knob +target+ from the next panel control moved on any
        # device, from session frame +from_frame+ on (a set binding), until
        # frame +until_frame+ (nil: no end; see LEARN_WAIT and
        # #expire_learning).  Returns self.
        def learn(target, from_frame: nil, bits: nil, until_frame: nil)
          # (the count last: what a learn passed by is said once a learn)
          @lock.synchronize { @learning = [target.to_sym, from_frame, bits, until_frame, @learns += 1] }
          self
        end

        # Stops a learn whose wait ended before session frame +frame+,
        # saying so (each span, and before an event: #dispatch, #event).
        def expire_learning(frame)
          l = @learning or return
          return unless l[3] && frame >= l[3]

          @lock.synchronize { @learning = nil if @learning.equal?(l) }
          say("learn #{l[0].inspect}: no panel control moved within #{LEARN_WAIT} s, so it stopped (learn #{l[0].inspect} again)")
        end

        # The knob waiting to be learned, or nil.
        def learning = @learning&.first

        # Stops a learn still waiting for +target+ (any, without).
        def stop_learning(target = nil)
          @lock.synchronize { @learning = nil if @learning && (target.nil? || @learning.first == target.to_sym) }
        end

        # True when #dispatch has anything to do.
        def active?
          !@devices.empty? || !@set.empty? || !@learning.nil? || !sound_list.empty?
        end

        # The knob control +id+ of device +device+ turns through its
        # profile (the focused panel's column), or nil.
        def slot_of(device, id)
          d = @devices[device&.to_s] or return nil
          c = d.profile&.control?(id) or return nil
          slot_target(d, c, fresh: true)
        end

        # The targets a controller +control+ (a number) moves on input
        # +input+ (a MidiInput), for the journal's :cc entries: its set
        # binding's, else the sound's knobs on it.
        def targets_on(input, control)
          name = input.respond_to?(:name) ? input.name&.to_s : input
          addr = Address.new(kind: :cc, number: control)
          set = (@set_index.dig(name, addr.key) || []).map(&:target)
          return set unless set.empty?
          sound_list.select { |k| sound_match_cc?(k, control) }.map(&:name)
        end

        # Moves bound knobs for the events of the span [+frame+, +frame+ +
        # +count+) on the Session's MIDI inputs (Session#render_span,
        # render thread).
        def dispatch(inputs, frame, count)
          @span_sound = nil
          @span_armed = nil
          @fresh.clear
          @dispatching = true
          inputs.each do |m|
            span = m.span or next
            next if span.events.empty? || m.wire_input? # (streams wired into a track play it, as before)
            dev = @devices[m.name&.to_s]
            next if dev&.surface # (its events come through its mapper)
            decoder = m.param_decoder
            span.events.each do |st|
              next if st.frame < frame || st.frame >= frame + count
              event(dev, m.name&.to_s, st.event, st.frame, decoder)
            end
          end
          @lock.synchronize { @replaced.each_value { |l| l.reject! { |at, _| at < frame + count } } } unless @replaced.empty?
        ensure
          @dispatching = false
        end

        # One event +e+ from device +dev+ (input +name+) at session frame
        # +f+.
        def event(dev, name, e, f, decoder)
          t = e.type
          return unless t == :cc || t == :param || t == :bend || t == :channel_pressure || t == :note_on || t == :note_off
          ctrl = dev&.profile&.control_for(e, decoder)
          role = ctrl ? ctrl.role : default_role(e, decoder, dev)
          note_page(dev, e, f) if t == :note_on && dev && !dev.surface
          unless role == :panel
            # (a play control moved while a learn waits: said once a learn,
            # with the re-role that makes it learnable; keys are just
            # playing)
            if (l = @learning)
              if ctrl && ctrl.kind != :keys && name
                once([:learn_play, name, ctrl.id, l[4]], "#{ctrl.name || ctrl.id} is a play control on #{name}, so learn passes it by; " \
                                                             "surface #{name.inspect}, roles: { #{ctrl.id}: :panel } makes it learnable")
              elsif ctrl.nil? && (t == :bend || t == :channel_pressure)
                what = t == :bend ? 'pitch bend' : 'aftertouch'
                once([:learn_play, name, t, l[4]], "#{what} on #{name || 'the default input'} plays the notes, so learn passes it by " \
                                                       '(it takes knobs, sliders, faders, and switches)')
              end
            end
            return
          end

          addr = Address.of(e)
          expire_learning(f) if @learning
          if (l = @learning) && (l[1].nil? || f >= l[1]) && (learned = ctrl ? ctrl.address : learned_address(e, addr, decoder, l[2]))
            was = bound_elsewhere(name, learned, l[0])
            assign(l[0], learned, device: name, button: ctrl&.button, bits: l[2] == 7 && learned.kind == :cc ? 7 : nil)
            @lock.synchronize { @learning = nil if @learning.equal?(l) }
            say(learned_line(l[0], name, ctrl, learned, was))
          end

          @moved_frame[name] = f
          @event_frame = f
          b = resolve(dev, name, e, addr, ctrl, decoder) or return
          apply(b, dev, e, addr, f)
        end

        # The binding event +e+ (on +addr+, from control +ctrl+ of device
        # +dev+) moves, or nil: the set's, else the sound's, else the
        # device profile's column.
        def resolve(dev, name, e, addr, ctrl, decoder)
          set = set_for(name, e, addr, decoder)
          return set if set

          if (k = sound_for(e, addr, decoder, dev))
            return sound_binding(k, name, addr, ctrl)
          end

          return nil unless ctrl&.slot && dev
          unless focus_track(dev)
            # (said once a device until its focus changes: a knob that turns
            # nothing says why)
            once([name, :focus], "#{name} #{ctrl.name}: no track plays from #{name} (arm :lead, input: #{name.inspect}), so its knobs and sliders turn nothing; " \
                                 "or surface #{name.inspect}, follow: :design")
            return nil
          end
          cols = columns_now(dev, @event_frame) or return nil
          column_binding(name, cols, ctrl)
        end

        # The binding of control +ctrl+ of device +name+ with its columns
        # +cols+ (nil: an empty column), kept while the columns are those.
        def column_binding(name, cols, ctrl)
          t = cols.names[ctrl.slot] or return nil
          kept = @moving[name]
          kept = @moving[name] = [cols, {}.compare_by_identity] unless kept && kept[0].equal?(cols)
          kept[1][ctrl] ||= Binding.new(layer: :profile, device: name, address: ctrl.address, target: t, takeover: ctrl.motor ? :jump : :pickup, button: ctrl.button, control: ctrl,
                                        serial: cols.serials[ctrl.slot])
        end

        # The binding of knob +k+'s own controller, moved by control +ctrl+ (or
        # nil) of device +name+ on +addr+, kept while that is so.
        def sound_binding(k, name, addr, ctrl)
          b = @moving_sound[k]
          return b if b && b.target == k.name && b.device == name && b.address == addr && b.control.equal?(ctrl)
          @moving_sound[k] = Binding.new(layer: :sound, device: name, address: addr, target: k.name, takeover: ctrl&.motor ? :jump : nil, control: ctrl)
        end

        # A drum played on device +dev+ (note event +e+ at frame +f+) brings
        # its voice's page to the panel, unless a hand was just on it or a
        # surface's DESIGN shows the track (it follows the drum itself).
        def note_page(dev, e, f)
          return if @session.midi_replaying?

          cols = @columns[dev.name]
          # (the first note since the device came, or since its track changed:
          # the page is there by the time a hand reaches a slider)
          return @finder.look(dev, e.note) if @finder.stale?(dev, focus_track(dev))
          return unless cols && @finder.kit?(dev, cols.track, e.note)
          return if hand_on?(dev.name, f)

          @finder.look(dev, e.note)
        end

        # Sends each device with an output the values other hands gave
        # its bound knobs since it last heard (a motor fader, a ring, a
        # light), never a value its own control set (no fight between two
        # devices' motors).  Call it from a poll off the render thread.
        # Returns the number of messages sent.
        def feedback!
          sent = 0
          @set.each do |b|
            d = @devices[b.device] or next
            out = d.output or next
            k = @session.heard_view { @session.knob_called(b.target) } or next
            pos = k.spec.position(k.latest_value).to_f.clamp(0.0, 1.0)
            st = state(b.device, b.address)
            hs = b.address.half_step
            next if st[:in] && (st[:in] - pos).abs <= hs
            next if st[:sent] && (st[:sent] - pos).abs <= hs
            b.address.messages(pos).each { |bytes| out.write(bytes); sent += 1 }
            st[:sent] = pos
          end
          sent
        end

        # Lines for people: every device and its focus (and its profile's
        # unassigned controls, with why), then every set binding.
        def lines
          out = @devices.values.flat_map { |d| device_lines(d) }
          out.concat(@set.map { |b| here?(b.device) ? b.to_ruby : "#{b.to_ruby}   (waiting for #{b.device})" })
          out << "learning #{learning.inspect}: move a panel control" if learning
          out
        end

        # Device +d+'s lines of #lines (a Device, or a device's name): what
        # it is, its controls, what its panel follows, and its notes.
        def device_lines(d)
          d = @devices[device_name(d).to_s] unless d.is_a?(Device)
          return [] unless d

          n = d.profile ? "#{d.profile.panel.length} panel, #{d.profile.play.length} play controls" : 'no profile'
          now = (d.follow == :notes || d.follow == :design) && !d.surface ? focus_track(d, fresh: true) : nil
          follows = d.follow == :notes && !d.surface && now.nil? ? ':notes (no track armed on it)' : "#{d.follow.inspect}#{" (#{now.inspect})" if now}"
          ["#{d.name || '(default input)'}: #{Layer.kind_of(d)}, #{n}; panel follows #{follows}",
           *(panel_devices.include?(d) && device_track(d) ? ["  knobs and sliders 1-8: #{page_text(d)}"] : []),
           *d.profile&.notes.to_a.map { |l| "  #{l}" }] # (its unassigned controls, and why)
        end

        # What device +d+'s knobs and sliders turn now, for people.
        def page_text(d)
          t, title, names = @finder.now(d)
          t ? ColumnFinder::Columns.new(track: t, title: title, names: names, serials: nil).to_s : 'nothing'
        rescue StandardError => e
          "(#{e.class}: #{e.message.lines.first&.strip})"
        end

        # What device +d+ is, for the status (knobs-fixes-1, his "Why does
        # it say 'none connected'?"): a motor surface, a surface, a
        # keyboard (a profile with keys), or a controller.
        def self.kind_of(d)
          controls = d.profile&.controls.to_a
          return controls.any?(&:motor) ? 'motor surface' : 'surface' if d.surface
          controls.any? { |c| c.kind == :keys } ? 'keyboard' : 'controller'
        end

        # A surface's model event (Surface::Event) from device +name+'s
        # mapper (Surface::Mapper#claim): true if a learn took it (a fader
        # or encoder moved while a learn waits: a set binding on its
        # address), else false.  The surface's frame keys stay its own.
        # +frame+: the event is one of the frame's own (a track focus's
        # column 8, SHIFT + fader 8).
        def surface_event(name, e, frame = false)
          l = @learning or return false
          d = @devices[name.to_s] or return false
          return false unless e.type == :move || e.type == :press
          unless (e.control&.fader? || e.control&.encoder?) && !frame
            once([:learn_surface, name.to_s, e.control&.id, l[4]], "#{e.control&.name || e.id} on #{d.name} isn't learned: learn takes its faders and encoders " \
                                                                       "(1-7 in PERFORM and MIX, where column 8 is the master; its keys are the frame's)") if e.control
            return false
          end
          return false unless e.type == :move
          c = d.profile&.control?(e.id) or return false
          was = bound_elsewhere(d.name, c.address, l[0])
          assign(l[0], c.address, device: d.name)
          @lock.synchronize { @learning = nil if @learning.equal?(l) }
          say(learned_line(l[0], d.name, c, c.address, was))
          true
        end

        # The knob a set binding gives control +id+ of surface +name+
        # (Surface::Mapper#overlay), or nil.
        def surface_target(name, id)
          return nil if @set.empty?
          d = @devices[name.to_s] or return nil
          c = d.profile&.control?(id) or return nil
          @set_index.dig(d.name, c.address.key)&.first&.target
        end

        private

        def say(text)
          @session.respond_to?(:controls_say) ? @session.controls_say(text) : nil
        end

        # Says +text+ once for +key+ (until the device changes: #device).
        def once(key, text)
          return if @said.include?(key)
          @said << key
          say(text)
        end

        def state(device, address) = ((@state[device] ||= {})[address.key] ||= {})

        # The knobs other than +target+ whose set bindings hold +address+
        # on device +device+ (a learn taking that control over).
        def bound_elsewhere(device, address, target)
          @set.select { |b| b.device == device && same_address?(b.address, address) && b.target != target }.map(&:target).uniq
        end

        # What a learn says when it catches a control: the knob, the
        # device, the control and its address, and the knobs the control
        # moved until then (+was+).
        #
        #     learned :"pad/cutoff": KRONOS knob 3 (cc 24)
        #     learned :cut: cc 74 (ch 1) on the default input, which moved :res until now
        def learned_line(target, device, ctrl, address, was)
          where = if ctrl&.name && device then "#{device} #{ctrl.name} (#{address.label})"
                  elsif device then "#{device} #{address.label}"
                  else "#{address.label} on the default input"
                  end
          text = +"learned #{target.inspect}: #{where}"
          text << ", which moved #{was.map(&:inspect).join(', ')} until now" unless was.empty?
          text
        end

        # Raises for device +name+ when it is no device here but one is
        # nearly it (a typo: `input: 'KRONSO'`); a name nothing is near
        # waits for its device (a set loaded before its devices come).
        def check_device!(name)
          return if name.nil? || @devices.key?(name) || @devices.empty?
          known = @devices.keys.compact
          near = DidYouMean::SpellChecker.new(dictionary: known).correct(name)
          return if near.empty?
          raise ArgumentError, "no device #{name.inspect} (devices: #{known.map(&:inspect).join(', ')}); did you mean #{near.first.inspect}?"
        end

        # Raises when +address+ on device +name+ is a play control (it plays
        # the armed track, so a binding there never moves): one of its
        # profile's play controls, a key, or on a device without a profile
        # (the default input) a note, bend, or pressure.  A device not here
        # yet can't be checked.
        def check_panel!(name, address, ctrl)
          d = @devices[name]
          return if name && d.nil?
          dn = name || 'the default input'
          if ctrl&.play?
            raise ArgumentError, "#{address.label} is #{dn}'s #{ctrl.name || ctrl.id}, a play control (it plays the armed track): " \
                                 "assign takes panel controls; surface #{name.inspect}, roles: { #{ctrl.id}: :panel } re-roles it for the set"
          end
          if ctrl.nil? && d&.profile&.rest == :play
            kinds = d.profile.panel.map { |c| "#{c.kind}s" }.uniq.join(', ')
            raise ArgumentError, "#{address.label} is none of #{dn}'s panel controls (#{kinds}): the rest of what it sends plays the armed track"
          end
          return if ctrl || !%i[note bend pressure].include?(address.kind)
          return if d&.profile && address.kind != :note
          what = address.kind == :note ? 'a key' : address.label
          if d&.profile
            return unless d.profile.controls.any? { |c| c.play? && c.address.kind == :note }
          end
          raise ArgumentError, "#{address.label} on #{dn} is #{what}, which plays the armed track: assign takes panel controls (knobs, sliders, faders, switches)"
        end

        def same_address?(a, b) = a.key == b.key && (a.channel.nil? || b.channel.nil? || a.channel == b.channel)

        def reindex
          idx = {}
          @set.each { |b| ((idx[b.device] ||= {})[b.address.key] ||= []) << b }
          @set_index = idx.freeze
        end

        # The control on +address+ in device +device+'s profile, or nil.
        def control_of(device, address)
          pr = @devices[device]&.profile or return nil
          pr.controls.find { |c| c.address.key == address.key && (c.address.channel.nil? || address.channel.nil? || c.address.channel == address.channel) }
        end

        # A device without a profile (or a control its profile lacks):
        # controllers, NRPNs, RPNs, and pairs are panel controls; notes,
        # bend, and pressure play.  A profile with rest: :play plays all
        # of them.
        def default_role(e, decoder, dev)
          return :play unless e.type == :cc || e.type == :param
          return :play if dev&.profile&.rest == :play
          return :play if dev&.profile && e.type == :cc && e.note == 64 # (sustain stays with the notes)
          return nil if e.type == :cc && decoder&.claims?(e.channel.to_i, e.note)
          :panel
        end

        # What a learn takes from event +e+ on +addr+ (nil: nothing, a
        # controller that carries a parameter): an RPN or NRPN as itself; a
        # plain controller as itself on its channel, which follows its
        # 14-bit pair while the decoder holds it as one (the LSB of a pair
        # the decoder holds as its MSB); with +bits+ 14 a controller 0..63
        # as its pair, with 7 never the pair.
        def learned_address(e, addr, decoder, bits)
          ch = addr.channel
          if e.type == :param
            return addr unless addr.kind == :cc14
            return bits == 14 ? addr : Address.new(kind: :cc, number: addr.number, channel: ch)
          end
          return addr unless e.type == :cc
          n = addr.number
          return nil if decoder&.claims?(e.channel.to_i, n)
          return Address.new(kind: :cc14, number: n & 31, channel: ch) if bits == 14 && n < 64
          return Address.new(kind: :cc, number: n - 32, channel: ch) if bits.nil? && n.between?(32, 63) && decoder&.decodes_pair?(e.channel.to_i, n - 32)
          return nil if bits.nil? && n < 32 && decoder&.decodes_pair?(e.channel.to_i, n) # (its pair's :param event comes beside it)
          addr
        end

        # The set binding on device +name+ for +e+, or nil.
        def set_for(name, e, addr, decoder)
          here = @set_index[name] or return nil
          list = here[addr.key]
          if e.type == :param && addr.kind == :cc14
            # (a set binding on a plain controller follows its pair while
            # the decoder holds it as one, as knobs' cc: do)
            pl = here[[:cc, addr.number]]&.reject { |b| b.bits == 7 }
            list = list ? list + pl : pl if pl && !pl.empty?
          elsif list && e.type == :cc && e.note < 32 && decoder&.decodes_pair?(e.channel.to_i, e.note)
            list = list.select { |b| b.bits == 7 } # (the pair's :param event moves the others)
          end
          return nil if list.nil? || list.empty?
          i = 0
          while (b = list[i])
            return b if b.address.channel.nil? || b.address.channel == addr.channel
            i += 1
          end
          nil
        end

        # Knobs with their own controller (`cc:`), the sound's bindings:
        # kept until the knobs that sound or any knob's controller change
        # (Session::KnobWalk#walk_generation,
        # GraphNode::Knob.controller_generation), so a busy span costs no
        # copy of every knob, nor does one beside a track being built.
        def sound_list
          n = @session.walk_generation
          g = GraphNode::Knob.controller_generation
          c = @sound_cache
          return c[2] if c && c[0] == n && c[1] == g
          list = @session.controller_knobs.reject(&:listening).freeze
          @moving_sound = {}.compare_by_identity # (it keeps no knob that is gone)
          @sound_cache = [n, g, list]
          list
        end

        # The sound binding's knob for +e+, or nil: one knob, the device's
        # focused track's first if several hold the address.
        def sound_for(e, addr, decoder, dev)
          list = (@span_sound ||= sound_list)
          return nil if list.empty?
          found = nil
          i = 0
          while (k = list[i]) # (a return out of a block makes an object)
            i += 1
            next unless k.controller_match?(e, decoder)
            return k if dev.nil? || Session::Name[k.name].owner == focus_track(dev)
            found ||= k
          end
          found
        end

        def sound_match_cc?(k, n)
          cc = k.cc
          cc.is_a?(Integer) ? cc == n : (cc.respond_to?(:kind) && cc.kind == :cc14 && cc.number == n)
        end

        # The track device +d+'s panel follows now, or nil.
        def focus_track(d, fresh: false)
          case d.follow
          when :notes
            # (keys lent to a track take their panel along: Arrangement::Keys)
            @session.arrangement.landed_keys.each { |input, track| return track if input && d.name && input.to_s.casecmp?(d.name) }
            # (once a span on the render thread: Arrangement#armed takes its lock)
            armed = fresh ? @session.arrangement.armed : (@span_armed ||= @session.arrangement.armed)
            armed.each { |track, input| return track if input && d.name && input.to_s.casecmp?(d.name) }
            nil
          when :design
            defined?(UI::Inspect) ? UI::Inspect.shown_track(@session) : nil
          when Symbol then d.follow
          end
        rescue StandardError
          nil
        end

        # The knob control +c+ of device +d+ turns: its column (slider N and
        # knob N column N) of the page the device shows (ColumnFinder), or
        # nil.  +fresh+ finds the page now, on this thread; else the columns
        # as they last landed, none while the device's track is another (a
        # worker finds that track's).
        def slot_target(d, c, fresh: false)
          return nil unless c.slot
          return @finder.now(d)&.last&.[](c.slot) if fresh

          columns_now(d)&.names&.[](c.slot)
        end

        # Device +d+'s Columns at session frame +f+ (nil: as last landed), or
        # nil.  Where a worker finds them they are what landed, whatever
        # track the device follows by now: a device that moves on lands an
        # empty page first (ColumnFinder#leave_page), a line of the take, so
        # a replay's sliders turn the same knobs whatever its screen shows,
        # and at any buffer size.
        def columns_now(d, f = nil)
          replaying = @session.midi_replaying?
          t = focus_track(d) unless replaying && !@code_order
          return t && @finder.code_order(t) if replaying && @code_order
          @finder.look(d) if !replaying && stale?(d, t)
          cols = landed_columns(d.name, f)
          return cols if replaying || @finder.live?
          cols if cols && cols.track == t
        end

        # ColumnFinder#stale?, asked once a span while the columns are fresh:
        # what they were found from changes between spans.
        def stale?(d, t)
          return @finder.stale?(d, t) unless @dispatching
          return false if t && @fresh[d.name] == t
          return true if @finder.stale?(d, t)
          @fresh[d.name] = t
          false
        end

        # Device +name+'s Columns at session frame +f+: before a page that
        # landed later in the span, the one it replaced.
        def landed_columns(name, f)
          list = @replaced[name]
          later = f && list && list.find { |at, _| at > f }
          later ? later[1] : @columns[name]
        end

        # Moves binding +b+'s knob for event +e+ (value on +addr+) at
        # frame +f+.
        def apply(b, dev, e, addr, f)
          k = @session.heard_knob(b.target, f) or return
          st = state(b.device, b.address)
          if b.button
            on = addr.value_of(e) >= 0.5
            pos = switch_position(b, k, on, f) or return
            st[:in] = pos
            k.controller_move(f, pos, takeover: :jump, source: b.source)
            return
          end

          if e.type == :param && e.param.step
            st[:in] = nil
            k.controller_move(f, nil, delta: e.param.step * (k.spec.step || GraphNode::Knob::PARAM_STEP), takeover: b.takeover, source: b.source)
            return
          end

          v = addr.value_of(e)
          # (a motor's report of a value it was sent is its echo, not a
          # hand: it moves nothing)
          if dev&.output && st[:sent] && (st[:sent] - v).abs <= addr.half_step
            st[:in] = v
            st[:sent] = nil
            return
          end
          st[:in] = v
          k.controller_move(f, v, takeover: b.takeover, source: b.source)
        end

        # A switch binding's knob position for a press (+on+ true) or a
        # release: momentary, the range's end while on and its start when
        # off; toggle, each press flips between them (a release does
        # nothing); unit_toggle, every message is a press and flips (the
        # KRONOS's panel switches send 127 at one press and 0 at the next,
        # nothing at a release: his take of 2026-12-19).  Nil when nothing
        # changes.  A toggle flips from where the
        # knob is; what the last press on that knob set counts instead only
        # while that press (at frame +f+) hasn't reached the knob yet (two
        # presses in one block, from one switch or from two bound to the
        # knob).  So a console turn, an undo, or a rebind to another knob
        # is read from the knob (knobs fixes 3, the round's adversarial
        # review: a press after those did nothing), and two switches on one
        # knob pressed in one block flip it twice (its second review,
        # finding 21: the last press was kept by switch, so the second
        # read the knob and flipped it the same way).
        def switch_position(b, k, on, f = nil)
          if b.button == :toggle || b.button == :unit_toggle
            return nil unless on || b.button == :unit_toggle
            last = @toggles[k]
            pending = last && f && last[1] && last[1] >= k.next_frame
            prev = pending ? last[0] : k.spec.position(k.latest_value).to_f >= 0.5
            target = !prev
            @toggles[k] = [target, f]
            target ? 1.0 : 0.0
          else
            on ? 1.0 : 0.0
          end
        end
      end
    end
  end
end

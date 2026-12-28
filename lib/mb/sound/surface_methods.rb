module MB
  module Sound
    # The console's `surface` command: connects a control surface by part
    # of its MIDI port name (MB::Sound::Surface; design note
    # control_surface.md), with the profile its name calls for, and keeps
    # it for the session.
    #
    #     surface 'BCF2000'                  # connect (natively over ALSA or JACK)
    #     surface 'BCF2000', api: :bridge    # a unit bridged in from another machine
    #     surface                            # the status
    #     surface.reload                     # the base preset again (after an accidental LEARN or EDIT)
    #     surface.off                        # disconnect
    module SurfaceMethods
      # Profiles by name: [a Regexp of the port names that pick it, a
      # block making one] (read when called: the devices load later).
      # Profiles by name: [a Regexp of port names it is picked by (or one
      # matching none), a Proc making one].
      def self.profiles = { bcf: [BControl::PORTS, -> { BControl::Profile.new }], generic: [Surface::Generic::NEVER, -> { Surface::Generic.new }] }

      # Keyboards' controller-layer profiles by name (`surface 'KRONOS'`
      # picks :kronos by its port name; any port takes one by name, as a
      # MIDI merger carrying the KRONOS: `surface 'mioXL', profile:
      # :kronos`; Controls::Profile).
      def self.device_profiles = { kronos: -> { Controls::Profile.kronos }, kronos_127: -> { Controls::Profile.kronos_127 } }

      # Every profile `surface` takes, the surfaces' and the keyboards'.
      def self.profile_names = profiles.keys + device_profiles.keys

      # What `surface` returns: the connected surface and its commands;
      # prints as its status.
      class Console
        attr_reader :link, :setup_line

        # The Surface::Restyler at work (ring styles), or nil.
        attr_reader :restyler

        def initialize
          @link = nil
          @setup_thread = nil
          @setup_line = nil
          @hello = nil
          @mapper = nil
          @ticker = nil
          @busy = nil
          @args = nil
          @watchdog = nil
          @gone = false
          @follow_ui = false
          @restyler = nil
          @setup_failed = nil
          @ring_styles = :design
          @rings = nil
          @motor_follow = :smooth
          @follow_notes = true
          @across = nil
        end

        # Narrows DESIGN pages (and the inspector, which shares it:
        # UI::Inspect.filter) to the settings +filter+ matches: a Symbol (a
        # word of a label or knob name: :decay), a Regexp (/tune|pitch/,
        # matched against label, knob name, and drum voice), or nothing to
        # clear it.  Returns what the pages show now.
        #
        #     surface.only :decay
        #     surface.only /tune|pitch/
        #     surface.only
        def only(filter = nil)
          UI::Inspect.filter = filter
          @mapper&.refilter
          view_line
        end

        # One setting across a kit's drum voices (+param+ a Symbol: :decay),
        # a column a voice; nothing (or nil) leaves the view.  Returns what
        # the pages show now.
        #
        #     surface.across :decay
        #     surface.across
        def across(param = nil)
          raise ArgumentError, "across takes a setting's name as a Symbol (:decay), or nothing to leave it; got #{param.inspect}" unless param.nil? || param.is_a?(Symbol)

          @across = param
          @mapper.across = param if @mapper
          view_line
        end

        # True (the default) while a live note on a kit track in DESIGN
        # shows its drum voice's pages; false keeps the page.
        #
        #     surface.follow_notes = false
        attr_reader :follow_notes

        def follow_notes=(on)
          @follow_notes = !!on
          @mapper.follow_notes = @follow_notes if @mapper
        end

        # (the pages' narrowing, for #only and #across)
        def view_line
          note = @mapper&.view_note || [(UI::Inspect::Filter.describe(UI::Inspect.filter)), ("across #{@across.inspect}" if @across)].compact.join(', ')
          "surface: DESIGN pages #{note.nil? || note.empty? ? 'show every setting' : note}"
        end

        # How motor faders follow values the session changes by itself (the
        # inspector's arrow keys, a console `turn`, undo, WATCH): :smooth
        # (the default) glides them, 50 positions a second (a number gives
        # another rate: `surface.motor_follow = 25`); :stepped moves them at
        # most every 0.25 s.  Page and focus changes move faders directly.
        #
        #     surface.motor_follow = :stepped
        attr_reader :motor_follow

        def motor_follow=(setting)
          @motor_follow = Surface::MotorFollower.check(setting)
          @mapper.motor_follow = setting if @mapper
          motor_rate!
        end

        # (the link's motor rate limit keeps up with a smooth follow's rate)
        def motor_rate!
          return unless @link

          base = @link.profile.rates[:motor]
          rate = @mapper&.motor_rate
          @link.feedback.set_rate(:motor, rate && base ? [rate, base].max : base)
        end

        # When encoders change ring styles to suit their params
        # (Surface::RingStyle::SETTINGS): :design (the default) on DESIGN
        # page changes and on focus changes, :pages on every page change,
        # :static never (the base preset's styles).  Each change is a
        # partial upload: the ring blanks for a moment and the unit's fader
        # motors engage (`surface` counts them).
        #
        #     surface.ring_styles = :pages
        attr_reader :ring_styles

        def ring_styles=(setting)
          @ring_styles = Surface::Mappings.check_ring_styles(setting)
          @restyler.setting = @ring_styles if @restyler
        end

        # The set's own ring kinds by track and param, for a song: `surface.rings
        # bass: { cutoff: :highpass, q: :quality }` (Surface::RingStyle kinds;
        # params by their knob's last name part).  They belong to the set
        # loaded when they are given (a song script gives them after its
        # tracks; a set cleared or another demo loaded leaves them behind,
        # undo brings them back), come after a mapping page's `ring:` and
        # before each param's own kind, and are saved with the mapping
        # (`surface.save_mapping`; `load_mapping` gives them to the set
        # loaded then).  `surface.rings({})` drops them.  With no argument,
        # the styles showing and where each came from (a Surface::RingView).
        def rings(table = :show, **tracks)
          return ring_view if table == :show && tracks.empty?

          table = table == :show ? tracks : table.to_h.merge(tracks)
          @rings = { set: set_id, table: Surface::Mappings.check_rings(table) }
          rings_changed
          current_rings
        end

        # Sets encoder +n+'s ring kind for the param it turns now (in the
        # set's rings, see #rings).
        #
        #     surface.ring 3, :pan
        def ring(n, kind)
          need_link
          raise ArgumentError, 'no focus on the surface yet' unless @mapper
          raise ArgumentError, "encoders are 1..8 (got #{n.inspect})" unless n.is_a?(Integer) && n.between?(1, 8)

          kind = Surface::RingStyle.check(kind)
          b = @mapper.encoder_binding(n) or raise ArgumentError, "encoder #{n} turns nothing on this page"
          if (fixed = @mapper.page&.rings&.[](n))
            raise ArgumentError, "the mapping's page gives encoder #{n} ring: #{fixed.inspect}, which comes first (change it in the mapping)"
          end

          track = @mapper.focus.tracks? ? b.label.to_sym : @mapper.track
          raise ArgumentError, 'no track showing' unless track

          leaf = Session::Name[b.knob].leaf.to_sym
          table = current_rings.dup
          table[track] = (table[track] || {}).merge(leaf => kind).freeze
          rings(table)
        end

        # True when a focus change also shows its UI layout (`ui :studio`
        # for PERFORM, :mixer for MIX, :sound for DESIGN) with the
        # :surface pane in it, while a tiled screen is up.  Off by default.
        #
        #     surface.follow_ui = true
        attr_reader :follow_ui

        def follow_ui=(on)
          @follow_ui = !!on
          follow_focus(@mapper.focus) if @follow_ui && @mapper
        end

        # Seconds between checks that the device's port is still there.
        WATCH = 2.0

        # The mapping at work (a Surface::Mapper), or nil.
        attr_reader :mapper

        # Connects the surface on the port +name+ names (both directions;
        # +api+ :alsa, :jack, :core, or :bridge) with +profile+ (:bcf; by
        # default the one whose port names match).  With +setup+ (the
        # default) the profile prepares the device in the background: for
        # a B-Control, reading its global setup (never writing it),
        # uploading the base preset into its working memory (never a memory
        # slot), and asking for its values.  Returns self.
        def connect(name, api: nil, profile: nil, setup: true, track: nil, learned: nil)
          pr = learned ? learned_profile(learned) : profile_for(name, profile)
          off if @link
          Surface::WarmUp.run(pr) # (once per process, with YJIT: before a hand moves anything)
          @link = Surface::Link.new(pr, name, api: api)
          # (the surface is a device of the controller layer: a learn can
          # take its faders and encoders, set bindings show on them)
          Session.current.controls.device(name, profile: controls_profile(pr), surface: true, follow: :design)
          start_restyler
          @args = { name: name, api: api, profile: learned ? pr : profile, track: track }
          @setup_failed = nil
          @gone = false
          @hello = @link.model.on_event { |e| @link.model.resync if e.type == :hello }
          @setup_line = setup ? 'setting the device up...' : nil
          start_setup(then_focus: track) if setup
          focus(:design, track: track) unless setup
          start_watchdog
          self
        end

        # Puts focus +name+ (:design) on the surface, showing +track+ (nil:
        # the track the inspector shows, `design :bass`), with +mapping+
        # (Focuses, or mapping Ruby text; the default DESIGN focus without).
        # Returns self.
        def focus(name = :design, track: nil, mapping: nil)
          need_link
          if @mapper && mapping.nil?
            @mapper.track = track if track
            @mapper.focus = name unless @mapper.focus.name == name.to_sym
            return self
          end
          focuses = case mapping
                    when nil then Surface::Mappings.defaults
                    when String then take_mapping(Surface::Mappings.read(mapping))
                    else Array(mapping)
                    end
          i = focuses.index { |x| x.name == name.to_sym } or
            raise ArgumentError, "no focus #{name.inspect} in the mapping (#{focuses.map { |x| x.name.inspect }.join(', ')})"
          stop_mapper
          restyler = @restyler
          @mapper = Surface::Mapper.new(@link.model, Surface::SessionSide.new, focuses: focuses, track: track,
                                        out: ->(t) { Internal.console_puts(t) },
                                        rings_out: ->(kinds, why, aligned) { restyler&.want(kinds, why, aligned) }, ring_table: -> { current_rings },
                                        motor_follow: @motor_follow)
          @mapper.follow_notes = @follow_notes
          # (the controller layer: a learn takes a fader or encoder, a set
          # binding shows its knob on that column; live knobs M2)
          dev = @args && @args[:name]
          @mapper.claim = ->(e, master = false) { Session.current.controls.surface_event(dev, e, master) }
          @mapper.overlay = ->(id) { Session.current.controls.surface_target(dev, id) }
          @mapper.across = @across if @across
          motor_rate!
          @mapper.focus = i if i > 0
          @mapper.on_focus { |f| follow_focus(f) }
          follow_focus(@mapper.focus)
          @ticker = @link.on_tick { |now| @mapper&.tick(now) }
          @busy = @link.busy_while { @mapper&.following? }
          self
        end

        # Adds input device +name+ to the controller layer (live knobs M2):
        # +profile+ its controls' roles and addresses (:kronos, or a
        # Controls::Profile), +follow+ what its panel controls turn (:notes,
        # the track its notes play, `arm :lead, input: 'KRONOS'`; :design,
        # DESIGN's track; or a track name), +roles+ re-roles controls for
        # the set ({ ribbon: :panel }).  Its notes and play controls go to
        # the track armed on it, as any input's do; live MIDI from its
        # port is attached.  Returns the Controls::Layer::Device.
        def device(name, profile: nil, follow: nil, roles: nil)
          session = Session.current
          name = session.controls.device_name(name) # (ports match without case: 'kronos' is the KRONOS already here)
          known = session.controls.devices.key?(name.to_s)
          unless known || session.midi_inputs[name.to_s]&.input
            begin
              MB::Sound.send(:attach_live_midi, session, name.to_s)
            rescue => e
              Internal.console_puts("\e[2m#{name}: no live MIDI input yet (#{e.message}); its controls bind when it plays\e[0m") if MB::Sound.live?
            end
          end
          if follow.is_a?(Symbol) && !%i[notes design].include?(follow) && !session.arrangement.tracks.key?(follow) &&
             session.knobs.keys.none? { |k| Session::Name.under?(k, follow) } # (a panel of knobs without a track)
            tracks = session.arrangement.tracks.keys
            near = DidYouMean::SpellChecker.new(dictionary: tracks.map(&:to_s)).correct(follow.to_s)
            raise ArgumentError, "follow: #{follow.inspect} is no track (:notes, :design, or a track: #{tracks.map(&:inspect).join(', ')})" \
                                 "#{"; did you mean :#{near.first}?" unless near.empty?}"
          end
          Session.current.controls.device(name, profile: profile, follow: follow, roles: roles)
          # (what it is and follows: the value `surface 'KRONOS', ...` returns
          # shows it, DeviceView)
        end

        # What `surface 'KRONOS', ...` returns for a keyboard (or any
        # controller-layer device): the console, shown as that device's
        # lines alone (M2 friction: `surface 'KRONOS', follow: :design`
        # printed the BCF2000's whole status too).  `surface` alone still
        # shows everything.
        class DeviceView < SimpleDelegator
          def initialize(console, name)
            super(console)
            @device = name
          end

          def status = Session.current.controls.device_lines(@device).join("\n")
          def inspect = status
          def to_s = status
          def pretty_print(q) = q.text(status)
        end

        # The controller layer's profile for surface profile +pr+ (a
        # BControl::Profile, a learned Surface::Generic): every control a
        # panel control on the address it sends.
        def controls_profile(pr)
          return Controls::Profile.bcf2000 if pr.is_a?(BControl::Profile)
          return nil unless pr.is_a?(Surface::Generic)
          list = pr.map.filter_map { |(kind, ch, n), id|
            c = pr.control(id)
            addr = case kind
                   when :cc, :note then Controls::Address.new(kind: kind, number: n, channel: ch + 1)
                   when :cc14 then Controls::Address.new(kind: :cc14, number: n, channel: ch + 1)
                   when :nrpn, :rpn then Controls::Address.new(kind: kind, number: n, channel: ch + 1)
                   when :bend then Controls::Address.new(kind: :bend, channel: ch + 1)
                   end
            addr && Controls::Control.new(id: id, role: :panel, kind: c.kind, address: addr, motor: pr.echo && (c.fader? || c.encoder?),
                                          button: c.button? ? :momentary : nil, slot: c.button? ? nil : c.index - 1, name: c.name)
          }
          Controls::Profile.new(name: pr.name, controls: list)
        end

        # A map of the surface's controls by group and position with what
        # each does in the focus showing (Surface::PanelMap): which key is
        # which, without the unit's own numbers.
        #
        #     surface.map
        def map
          need_link
          raise ArgumentError, 'no focus on the surface yet' unless @mapper

          Surface::PanelMap::View.new(text: Surface::PanelMap.text(@mapper))
        end

        # The mapping in use as Ruby (what a mapping file holds; see
        # Surface::Mappings), or the default when none is in use.
        def mapping = Surface::Mappings.to_ruby(@mapper ? @mapper.focuses : Surface::Mappings.defaults, rings: current_rings, ring_styles: @ring_styles)

        # Learns a learned controller's controls (profile: :generic) in
        # order: move or press each as asked.  +what+ :skip skips the one
        # asked for (the device lacks it), :done stops; a control id starts
        # there.  Returns the control asked for.
        #
        #     surface.learn
        #     surface.learn :skip
        #     surface.learn :upper1
        def learn(what = nil)
          pr = generic!
          case what
          when nil then pr.learn(out: ->(t) { Internal.console_puts(t) })
          when :skip then pr.learn_skip
          when :done then pr.learn_done && nil
          else pr.learn(from: what, out: ->(t) { Internal.console_puts(t) })
          end
        end

        # Keeps a learned controller's controls as +name+ (a Symbol), beside
        # the saved mappings (surface/learned/NAME.rb), for `surface 'port',
        # profile: :generic, learned: name`.  Returns the path.
        def save_learned(name)
          pr = generic!
          path = learned_path(name)
          text = pr.to_ruby
          Surface::Generic.parse(text, path) # (what is saved reads back)
          FileUtils.mkdir_p(File.dirname(path))
          Internal.readable!(path) { Surface::Generic.load(path) }
          Internal.replace_file(path, "# mb-sound learned controller: `surface 'port', profile: :generic, learned: #{name.inspect}` uses it\n#{text}")
          path
        end

        # Where learned controller +name+ is kept.
        def learned_path(name) = File.join(File.dirname(mapping_path(name)), 'learned', "#{name}.rb")

        # Where mapping +name+ (a Symbol) is kept: beside the saved UI
        # layouts (UI.layouts_dir, MB_SOUND_UI_DIR), in surface/.
        def mapping_path(name)
          raise ArgumentError, "Mapping names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
          raise ArgumentError, "Mapping names are words (got #{name.inspect})" unless name.to_s.match?(/\A[a-z0-9_]+\z/i)

          File.join(UI.layouts_dir, 'surface', "#{name}.rb")
        end

        # Saves the mapping in use (#mapping) as +name+.  Returns the path.
        #
        #     surface.save_mapping :mine
        def save_mapping(name)
          path = mapping_path(name)
          text = mapping
          Surface::Mappings.parse(text, path) # (what is saved reads back)
          FileUtils.mkdir_p(File.dirname(path))
          Internal.readable!(path) { Surface::Mappings.load_all(path) }
          Internal.replace_file(path, "# mb-sound control surface mapping: `surface.load_mapping #{name.inspect}` uses it (see help :surface)\n#{text}")
          path
        end

        # Uses the mapping saved as +name+ (read as data, never run), on
        # focus +focus+ (default: the one shown, else the mapping's first).
        #
        #     surface.load_mapping :mine
        def load_mapping(name, focus: nil)
          need_link
          path = mapping_path(name)
          unless File.file?(path)
            saved = Dir.glob(File.join(File.dirname(path), '*.rb')).map { |f| File.basename(f, '.rb').to_sym.inspect }.sort
            raise ArgumentError, "no surface mapping #{name.inspect} (#{saved.empty? ? 'none saved: surface.save_mapping :name saves one' : "saved: #{saved.join(', ')}"})"
          end
          focuses = take_mapping(Surface::Mappings.load_all(path))
          want = focus || @mapper&.focus&.name
          want = focuses.first.name unless want && focuses.any? { |f| f.name == want.to_sym }
          self.focus(want, mapping: focuses)
        end

        # Uploads the base preset again (repairs a control an accidental
        # LEARN or EDIT changed on the unit), then sends every value and
        # light again.  Returns self.
        def reload
          need_link
          @restyler&.forget
          start_setup(full: false)
          self
        end

        # Disconnects, its lights off (the unit keeps mb-sound's preset in
        # its working memory and works as a plain controller; its PRESET
        # keys bring back a stored preset).  Returns self.
        def off
          stop_watchdog
          @setup_thread&.join(10)
          stop_mapper
          @restyler&.close
          @restyler = nil
          if @link && !@link.closed? && !@link.ended?
            @link.profile.controls.select(&:led).each { |c| @link.model.led(c.id, :off) rescue nil }
            @link.feedback.flush
          end
          @link&.close
          Session.current.controls.forget_device(@args[:name]) if @link && @args
          @link = nil
          @setup_thread = nil
          @setup_line = nil
          self
        end

        # Takes keyboard device +name+ out of the controller layer (`surface
        # 'KRONOS', off: true`): its controls turn nothing; the set's
        # bindings on it stay, waiting for it.  Returns self.
        def device_off(name)
          controls = Session.current.controls
          n = controls.device_name(name)
          raise ArgumentError, "no device #{name.inspect} (devices: #{controls.devices.keys.map(&:inspect).join(', ')})" unless controls.devices.key?(n)
          return off if @link && @args && controls.device_name(@args[:name]) == n
          controls.forget_device(n)
          self
        end

        # True while a surface is connected.
        def on? = !@link.nil? && !@link.closed?

        # The surface model (values, LEDs, events), or nil.
        def model = @link&.model

        # The device profile, or nil.
        def profile = @link&.profile

        # The status lines.
        def status
          layer = Session.current.controls.lines
          layer = layer.empty? ? '' : "controllers:\n#{layer.map { |l| "  #{l}" }.join("\n")}\n"
          unless @link
            # (no surface: the controllers alone, a "none connected" only
            # when nothing else is here or a surface was asked for and is
            # off; knobs-fixes-1, his "Why does it say 'none connected'?")
            return 'surface: none connected (surface "BCF2000" connects one; help :surface)' if layer.empty? && !@args
            return layer.chomp unless @args

            return "#{layer}surface: #{@args[:name]} not connected (surface #{@args[:name].to_s.inspect} connects it again)"
          end

          m = @link.model.snapshot
          return short_status(m, layer) if set_up?
          lines = ["surface: #{@link.profile.name} on #{@link.name}#{' (gone: the port or bridge ended)' if @link.ended?}" \
                   "#{"; setup FAILED: #{@setup_failed[0, 160]} (no mapping runs; surface.reload tries again)" if @setup_failed}"]
          lines.concat(@link.profile.status.map { |l| "  #{l}" })
          lines << "  #{@setup_line}" if @setup_line
          lines << "  focus #{@mapper.title}#{"; #{@mapper.message}" if @mapper.message}" if @mapper
          (r = @restyler&.status) and lines << "  #{r}"
          lines << "  motors #{m[:motors] ? 'on' : 'off'}; #{@link.received} messages in, #{@link.feedback.sent} out" \
                   "#{"; #{m[:counts][:stray]} stray" if m[:counts][:stray].to_i > 0}"
          lines << "  last: #{m[:recent].last(4).map(&:to_s).join('; ')}" unless m[:recent].empty?
          lines.join("\n") + (layer.empty? ? '' : "\n#{layer.chomp}")
        end
        alias to_s status

        # True once the surface's setup worked and it is still there.
        def set_up?
          @link && !@link.ended? && !@gone && @setup_failed.nil? && @setup_line && @setup_line.to_s.start_with?('sysex: sent')
        end
        private :set_up?

        # The status once set up (M2 friction 5: the setup's seven lines
        # long after it was set up): the controllers first, then the
        # surface in a few lines.
        def short_status(m, layer)
          unit = @link.profile.status.first.to_s.delete_prefix("#{@link.profile.name}, ")
          lines = ["surface: #{@link.profile.name} on #{@link.name}, set up#{" (#{unit})" unless unit.empty?}"]
          lines << "  focus #{@mapper.title}#{"; #{@mapper.message}" if @mapper.message}" if @mapper
          (r = @restyler&.status) and lines << "  #{r}"
          lines << "  motors #{m[:motors] ? 'on' : 'off'}; #{@link.received} messages in, #{@link.feedback.sent} out" \
                   "#{"; #{m[:counts][:stray]} stray" if m[:counts][:stray].to_i > 0}"
          lines << "  last: #{m[:recent].last(4).map(&:to_s).join('; ')}" unless m[:recent].empty?
          "#{layer}#{lines.join("\n")}"
        end
        private :short_status

        def inspect = status
        def pretty_print(q) = q.text(status)

        private

        # Checks every WATCH seconds that the device's port is still listed;
        # when it goes (unplugged, the bridge stopped) says so once, and when
        # it comes back connects again: the base preset again, its values,
        # the same focus (as Reconnector does for audio and MIDI ports).
        def start_watchdog
          @watchdog = Thread.new do
            Thread.current.name = 'surface watch'
            Thread.current.report_on_exception = false
            loop do
              sleep WATCH
              link = @link or break
              there = port_listed?(link)
              if (!there || link.ended?) && !@gone
                @gone = true
                gone = link.input.device_gone
                Internal.console_puts("surface: #{link.name} went away#{"; the bridge's host says #{gone}" if gone}; mb-sound connects again when it is back")
              end
              # (a port listed again: connect again; before, a port that came
              # back while its link had not ended was never reconnected)
              rejoin if @gone && there
            end
          end
        end

        def stop_watchdog
          w = @watchdog
          @watchdog = nil
          w&.kill unless w.equal?(Thread.current)
          w&.join(1)
        end

        # (MIDI::PortWatch's listing rule, shared with the bridge's host; a
        # bridged device whose host says it is gone is not listed)
        def port_listed?(link)
          there = MIDI::PortWatch.listed?(link.name, api: link.input.api)
          there.nil? ? true : there # (a listing that failed says nothing)
        end

        # Connects again after the device came back, keeping the focus.
        def rejoin
          focus_name = @mapper&.focus&.name || :design
          # (the mapping in use and its track come back too; before, a
          # return brought the default mapping back)
          focuses = @mapper&.focuses
          track = @mapper ? @mapper.fixed_track : @args[:track]
          old = @link
          stop_mapper
          old&.close rescue nil
          @restyler&.close
          a = @args
          @link = Surface::Link.new(old.profile, a[:name], api: a[:api])
          start_restyler
          @hello = @link.model.on_event { |e| @link.model.resync if e.type == :hello }
          @gone = false
          @setup_line = 'setting the device up again...'
          link = @link
          line = link.profile.setup(link)
          link.model.resync
          @setup_line = line
          focus(focus_name, track: track, mapping: focuses)
          Internal.console_puts("surface: #{link.name} is back: #{line}")
        rescue StandardError => e
          @gone = true
          Internal.console_puts("surface: #{a&.dig(:name)} is listed again but did not open: #{e.message}")
        end

        # (see #follow_ui) The focus's layout and the :surface pane, when a
        # tiled screen is up and the layout isn't already showing; never a
        # screen of its own (the console may be at its prompt).
        def follow_focus(focus)
          return unless @follow_ui && focus&.ui

          t = UI.tiles
          return unless t&.active?

          Internal.yielding_to_render { UI.show(focus.ui) } unless t.layout_name == focus.ui
          show_pane
        rescue StandardError => e
          Internal.console_puts("surface: follow_ui: #{e.message}")
        end

        public

        # Adds the :surface pane to the tiled screen up now when a surface
        # is connected and the pane isn't showing (as `ui.show :surface`
        # places it); never starts a screen.  Layout changes made for the
        # surface's sake call it (`design`, `follow_ui`): the maintainer,
        # 2026-12-14, "design should have a surface panel if there is a
        # surface", after `design :drums` dropped the one he had shown.
        # Returns true when it added one.
        def show_pane
          return false unless @link

          t = UI.tiles
          return false unless t&.active?

          panes = t.layout.panes
          # (beside the REPL, as `ui.show :surface` from the console puts it:
          # never in place of another pane; a screen without a REPL is left
          # as it is)
          return false if panes.include?(:surface) || !panes.include?(:repl)

          t.show(:surface, at: :repl)
          true
        end

        private

        def stop_mapper
          @link&.off_tick(@ticker) if @ticker
          @ticker = nil
          @link&.off_busy(@busy) if @busy
          @busy = nil
          @mapper&.close
          @mapper = nil
        end

        def generic!
          need_link
          pr = @link.profile
          raise ArgumentError, "#{pr.name} is not a learned controller (connect one with profile: :generic)" unless pr.is_a?(Surface::Generic)

          pr
        end

        def learned_profile(name)
          path = learned_path(name)
          unless File.file?(path)
            saved = Dir.glob(File.join(File.dirname(path), '*.rb')).map { |f| File.basename(f, '.rb').to_sym.inspect }.sort
            raise ArgumentError, "no learned controller #{name.inspect} (#{saved.empty? ? 'none saved: surface.save_learned :name saves one' : "saved: #{saved.join(', ')}"})"
          end
          Surface::Generic.load(path)
        end

        def start_restyler
          @restyler = Surface::Restyler.new(@link, setting: @ring_styles, out: ->(t) { Internal.console_puts(t) })
        end

        # (an identity for the set loaded now: its Arrangement, replaced by
        # clear_set and put back by its undo; object ids are never reused)
        def set_id = Session.current.arrangement.object_id

        # The set's rings when they belong to the set loaded now, else {}.
        def current_rings
          r = @rings
          r && r[:set] == set_id ? r[:table] : {}.freeze
        end

        # (the rings changed: the encoders showing restyle)
        def rings_changed
          return unless @mapper && @restyler

          @restyler.want(@mapper.ring_kinds, :console)
        end

        # A read mapping's rings (for the set loaded now) and setting; its
        # Focuses.
        def take_mapping(m)
          @rings = { set: set_id, table: m.rings } unless m.rings.empty?
          self.ring_styles = m.ring_styles if m.ring_styles
          m.focuses
        end

        def ring_view
          setting = @ring_styles
          return Surface::RingView.new(setting: setting, rows: []) unless @mapper && @link

          pr = @link.profile
          unit = pr.unit_rings
          shown = @restyler&.kinds
          shown = @mapper.ring_kinds if shown.nil? || shown.empty?
          rows = shown.map do |n, (kind, source)|
            b = @mapper.encoder_binding(n)
            label = n == 8 && source == :frame ? 'master' : b&.label
            style = pr.ring_style(kind)
            Surface::RingView::Row.new(n: n, label: label, kind: kind, source: source, style: style && pr.ring_style_name(style),
                                       unit: unit[n] && pr.ring_style_name(unit[n]))
          end
          Surface::RingView.new(setting: setting, rows: rows)
        end

        # (a profile without a setup to do says nothing: a learned controller)
        def setup_ok?(line) = line.nil? || line.to_s.start_with?('sysex: sent')

        # Says once, on the console, that the setup failed and why, with the
        # line to type when the route loses SysEx (PipeWire's JACK bridge of
        # ALSA MIDI); no mapping runs until a setup works (surface.reload).
        def setup_failed(link, why)
          @setup_failed = why.to_s
          hint = if link.input.api == :jack && link.name.to_s.include?('Midi-Bridge')
                   "; PipeWire's JACK route loses SysEx: surface #{@args[:name].to_s.inspect}, api: :alsa"
                 end
          Internal.console_puts("surface: setup FAILED on #{link.name}: #{why.to_s.sub(/[.\s]+\z/, '')}#{hint}.  " \
                                "No mapping runs: the unit's preset is not known to be mb-sound's.")
        end

        def need_link
          raise ArgumentError, 'no surface connected (surface "BCF2000" connects one)' unless @link
        end

        def profile_for(name, profile)
          if profile.is_a?(Surface::Profile)
            profile
          elsif profile
            entry = SurfaceMethods.profiles[profile.to_sym] or raise ArgumentError, "surface profiles are #{SurfaceMethods.profile_names.map(&:inspect).join(', ')} (got #{profile.inspect})"
            entry[1].call
          else
            entry = SurfaceMethods.profiles.values.find { |re, _| name.to_s.match?(re) } or
              raise ArgumentError, "no surface profile for #{name.inspect}: name one (profile: #{SurfaceMethods.profile_names.map(&:inspect).join(', ')})"
            entry[1].call
          end
        end

        def start_setup(full: true, then_focus: nil)
          link = @link
          began = MB::U.clock_now
          @setup_thread = Thread.new do
            Thread.current.name = 'surface setup'
            Thread.current.report_on_exception = false
            begin
              line = Internal.yielding_to_render { (full ? link.profile.setup(link) : link.profile.reload(link)).tap { link.model.resync } }
              @setup_line = line
              if setup_ok?(line)
                @setup_failed = nil
                # (it comes seconds later, among other lines' output: it
                # names the line it answers and when; M2 UX friction 13)
                Internal.console_puts("surface: #{link.name} is set up, #{format('%.1f', MB::U.clock_now - began)} s after " \
                                      "`surface #{@args[:name].to_s.inspect}`: #{link.profile.status.first}; #{line}")
                Internal.yielding_to_render { focus(:design, track: then_focus) } if @link.equal?(link) && @mapper.nil?
              else
                setup_failed(link, line)
              end
            rescue StandardError => e
              @setup_line = "setup failed: #{e.message}"
              setup_failed(link, e.message)
            end
          end
        end
      end

      class << self
        # The console's one Console.
        def console
          @console ||= Console.new
        end

        # The Console if one was made, else nil (asking makes none).
        def current_console = @console

        # Disconnects and forgets the console (specs).
        def reset
          @console&.off
          @console = nil
        end
      end

      # Connects a control surface (+name+: part of its MIDI port name;
      # +api+, +profile+, +setup+ as Console#connect), or with no name
      # returns the surface for its status and commands (`surface.reload`,
      # `surface.off`, `surface.model`).
      #
      #     surface 'BCF2000'
      #     surface.model.set(:fader1, 0.5)
      #
      # A keyboard or any input device with a controller profile joins the
      # controller layer instead (live knobs M2): its panel controls
      # (knobs, sliders, switches) turn the panel +follow+ names, with
      # pickup; its play controls (keys, wheels, joystick, pedals,
      # aftertouch) play the track armed on it.  Again with +follow:+ or
      # +roles:+ it changes them; +off: true+ takes it out (the set's
      # bindings on it wait for it).
      #
      #     surface 'KRONOS', profile: :kronos       # its panel follows the track its notes play
      #     arm :lead, input: 'KRONOS'
      #     surface 'mioXL', profile: :kronos        # the KRONOS (and pedals) merged on another port: name its profile
      #     surface 'KRONOS', follow: :design        # or DESIGN's track, as the BCF2000
      #     surface 'KRONOS', roles: { ribbon: :panel }
      #     surface 'KRONOS', off: true
      def surface(name = nil, api: nil, profile: nil, setup: true, learned: nil, follow: nil, roles: nil, off: false)
        c = SurfaceMethods.console
        return c if name.nil?
        return c.device_off(name) if off
        devices = Session.current.controls.devices
        known = devices[Session.current.controls.device_name(name)]
        profile ||= :kronos if profile.nil? && learned.nil? && Controls::Profile.kronos.ports.match?(name.to_s) && !known
        if controls_device?(name, profile) || ((follow || roles) && known && !known.surface)
          d = c.device(name, profile: profile, follow: follow, roles: roles)
          return Console::DeviceView.new(c, d.name)
        end

        c.connect(name, api: api, profile: profile, setup: setup, learned: learned)
      end

      private

      # True if +profile+ names a controller-layer profile (a keyboard's,
      # not a surface's).
      def controls_device?(_name, profile)
        profile.is_a?(Controls::Profile) || SurfaceMethods.device_profiles.key?(profile)
      end
    end
  end
end

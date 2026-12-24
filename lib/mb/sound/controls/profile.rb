module MB
  module Sound
    module Controls
      # One control of an input device as the controller layer sees it
      # (live knobs M2): +id+ (:knob3, :slider1, :joystick_x), its +role+
      # (:play: it travels with the notes to the track the device plays,
      # read by sounds as sources (`v.mod`, `midi.cc(1)`), never bound;
      # :panel: it turns a parameter through a binding), its +kind+ (:keys,
      # :knob, :slider, :fader, :encoder, :button, :switch, :axis, :ribbon,
      # :pedal, :pressure), its Address, +motor+ (it moves to host values:
      # a binding jumps it, never picks up), +button+ (BUTTONS:
      # :momentary: on while it sends on; :toggle: each press flips, a
      # release sends off and changes nothing; :unit_toggle: the switch
      # alternates on and off by itself, so every message is a press and
      # flips; nil for continuous controls), +slot+ (its column on the focused panel: slider N and
      # knob N on column N, as a fader and its encoder share one on the
      # BCF2000), +verified+ (false for a census from memory), and +name+
      # for people.
      Control = Data.define(:id, :role, :kind, :address, :motor, :button, :slot, :verified, :name) do
        include OneLinePrint

        def initialize(id:, role:, kind:, address:, motor: false, button: nil, slot: nil, verified: true, name: nil)
          raise ArgumentError, "a control's role is :play or :panel (got #{role.inspect})" unless ROLES.include?(role)
          raise ArgumentError, "a button is one of #{BUTTONS.inspect} (got #{button.inspect})" unless button.nil? || BUTTONS.include?(button)
          raise ArgumentError, "#{id}: an address is a Controls::Address (got #{address.inspect})" unless address.is_a?(Address)
          super(id: id.to_sym, role: role, kind: kind.to_sym, address: address, motor: !!motor, button: button, slot: slot, verified: !!verified,
                name: name || id.to_s.tr('_', ' '))
        end

        def panel? = role == :panel
        def play? = role == :play
        def to_s = "#{name} (#{role}, #{address.label}#{', unverified' unless verified})"
        def inspect = "#<Controls::Control #{id} #{role} #{address.label}>"
      end

      # The two roles a control can take.
      ROLES = %i[play panel].freeze

      # The kinds of switch (Control#button): :momentary, :toggle, and
      # :unit_toggle.
      BUTTONS = %i[momentary toggle unit_toggle].freeze

      # What an input device is to the controller layer (live knobs M2):
      # its controls, each with a role and an address.  Shipped profiles
      # (.kronos, .bcf2000) and learned ones; a set may re-role a control
      # (#with_roles).  A control the device has that sends nothing usable
      # (silent in the device's setup, or on another control's address) is
      # #unassigned, with the reason: it turns nothing, and #notes says
      # why.  Ruby data (#to_ruby, .parse): saved, never run.
      #
      #     Controls::Profile.kronos.control(:knob1)       # => knob 1 (panel, cc 22, unverified)
      #     Controls::Profile.kronos.play.map(&:id)        # => [:keys, :bend, :aftertouch, :sustain, ...]
      #     Controls::Profile.kronos.rest                  # => :play (its joysticks, whatever they send)
      #     Controls::Profile.kronos_127.notes             # => [..., "knob 8: unassigned (collides with the damper (CC 64))", ...]
      class Profile
        attr_reader :name, :controls

        # The device's controls that turn nothing ({ id => reason }).
        attr_reader :unassigned

        # The role of what the device sends on no control's address:
        # :panel (a controller, NRPN, or RPN it doesn't know is a panel
        # control, as on a device without a profile) or :play (everything
        # but its panel controls plays, as a keyboard whose joysticks
        # change per program).
        attr_reader :rest

        # +controls+: Controls; +name+ for people (and the device's input
        # name when it is one); +ports+ a Regexp of the MIDI port names it
        # is (nil: named, never guessed); +unassigned+ { id => reason } for
        # the device's controls that turn nothing; +rest+ the role of
        # what the device sends on no control's address (:panel, the
        # default, or :play).
        def initialize(name:, controls:, ports: nil, unassigned: {}, rest: :panel)
          raise ArgumentError, "rest: is :play or :panel (got #{rest.inspect})" unless ROLES.include?(rest)
          @name = name.to_s.freeze
          @controls = controls.freeze
          @ports = ports
          @rest = rest
          @unassigned = unassigned.to_h { |id, why| [id.to_sym, why.to_s.freeze] }.freeze
          @by_id = controls.to_h { |c| [c.id, c] }.freeze
          raise ArgumentError, "#{name}: two controls named #{dup_id.inspect}" if (dup_id = controls.map(&:id).tally.find { |_, n| n > 1 }&.first)
          raise ArgumentError, "#{name}: #{both.inspect} is a control and unassigned" if (both = @unassigned.keys.find { |id| @by_id.key?(id) })
          @by_key = {}
          controls.each { |c| (@by_key[c.address.key] ||= []) << c }
          @by_key.each_value(&:freeze)
          @by_key.freeze
        end

        attr_reader :ports

        # The control +id+ names; raises naming the controls otherwise (or
        # why it is unassigned).
        def control(id)
          @by_id.fetch(id.to_sym) {
            raise ArgumentError, "#{@name}'s #{Profile.spoken(id)} is unassigned: #{@unassigned[id.to_sym]}" if @unassigned.key?(id.to_sym)
            raise ArgumentError, "#{@name} has no control #{id.inspect}#{GraphIO.suggest(id, @by_id.keys)}"
          }
        end

        # Lines for status: each unassigned control with its own reason,
        # and the ones sharing a reason on one line.
        def notes
          @unassigned.group_by { |_, why| why }.map { |why, ids|
            "#{ids.map { |id, _| Profile.spoken(id) }.join(', ')}: unassigned (#{why})"
          }
        end

        # A control id for people (:knob8 is "knob 8", :foot_pedal "foot
        # pedal").
        def self.spoken(id) = id.to_s.tr('_', ' ').sub(/(?<=[a-z])(?=\d+\z)/, ' ')

        # The control +id+ names, or nil.
        def control?(id) = @by_id[id.to_sym]

        # The control event +e+ came from (decoded :param events
        # included), or nil.  +decoder+ (the input's MIDI::ParamDecoder,
        # or nil) tells which raw controllers carry a parameter: those are
        # no control's.
        def control_for(e, decoder = nil)
          a = Address.of(e) or return nil
          return nil if decoder && a.kind == :cc && decoder.claims?(e.channel.to_i, a.number)
          list = @by_key[a.key] || (a.kind == :note ? @by_key[ANY_NOTE] : nil) or return nil
          i = 0
          while (c = list[i])
            return c if c.address.channel.nil? || c.address.channel == a.channel
            i += 1
          end
          nil
        end

        ANY_NOTE = [:note, nil].freeze # (Address#key)
        private_constant :ANY_NOTE

        # The panel controls, and the play controls.
        def panel = @controls.select(&:panel?)
        def play = @controls.select(&:play?)

        # A copy with the roles in +roles+ ({ id => :play or :panel }), as
        # a set re-roles a control (the ribbon on a panel parameter).
        def with_roles(roles)
          return self if roles.nil? || roles.empty?
          roles.each_key { |id| control(id) }
          Profile.new(name: @name, ports: @ports, unassigned: @unassigned, rest: @rest, controls: @controls.map { |c| roles.key?(c.id) ? c.with(role: roles[c.id]) : c })
        end

        # The controls as Ruby data (`control :knob1, role: :panel, kind:
        # :knob, cc: 74`; `unassigned :knob8, "collides with ..."`), one
        # line each, as .parse reads them back.
        def to_ruby
          lines = ["profile #{@name.inspect}"]
          lines << "rest #{@rest.inspect}" unless @rest == :panel
          @controls.each do |c|
            opts = ["role: #{c.role.inspect}", "kind: #{c.kind.inspect}", c.address.to_ruby]
            opts << 'motor: true' if c.motor
            opts << "button: #{c.button.inspect}" if c.button
            opts << "slot: #{c.slot}" if c.slot
            opts << 'verified: false' unless c.verified
            lines << "control #{c.id.inspect}, #{opts.join(', ')}"
          end
          @unassigned.each { |id, why| lines << "unassigned #{id.inspect}, #{why.inspect}" }
          lines.join("\n") + "\n"
        end

        # A Profile from #to_ruby's text (read as data with
        # MB::Term::DataFile: never run).
        def self.parse(text, path = '(profile)')
          b = Builder.new
          MB::Term::DataFile.replay(b, MB::Term::DataFile.parse(text, path, calls: CALLS), path)
          new(name: b.name || 'device', controls: b.controls, unassigned: b.reasons, rest: b.rest_role)
        end

        # A profile file's calls (MB::Term::DataFile).
        CALLS = { nil => %i[profile control unassigned rest] }.freeze

        # Reads a profile file's calls.
        class Builder
          attr_reader :name, :controls

          # The unassigned controls read ({ id => reason }).
          def reasons = @unassigned

          # The role read for the rest (:panel unless a `rest` line says).
          def rest_role = @rest || :panel

          def initialize
            @name = nil
            @controls = []
            @unassigned = {}
            @rest = nil
          end

          def profile(name) = @name = name
          def rest(role) = @rest = role.to_sym
          def unassigned(id, reason) = @unassigned[id.to_sym] = reason

          def control(id, role:, kind:, channel: nil, motor: false, button: nil, slot: nil, verified: true, **address)
            @controls << Control.new(id: id, role: role, kind: kind, address: Address.from(channel: channel, **address), motor: motor, button: button,
                                     slot: slot, verified: verified)
          end
        end

        def to_s = "#<Controls::Profile #{@name}: #{panel.length} panel, #{play.length} play controls>"
        alias inspect to_s

        # The maintainer's KRONOS in External mode with the External Setup
        # he made for mb-sound in slot 126 (`profile: :kronos`; the
        # default for a port named KRONOS), all on channel 1, from his
        # setup (2026-12-19) and NOT yet seen in a take (verified: false
        # on everything but the keys).  Panel: knobs 1-8 on CC 22-29;
        # sliders 1-8 on CC 14, 15, 30, 31, 85, 86, 87, 89, and the master
        # slider on CC 90 (a ninth column, right of the eight); switches
        # 1-16 on CC 102-117, each alternating by itself (one press sends
        # 127, the next 0, nothing at a release: slot 127's take of
        # 2026-12-19), so bound as :unit_toggle: every message flips the
        # knob (his word, 2026-12-20: "just toggle for the two rows of 8 on
        # the kronos panel").
        # Play: the keys, pitch bend, channel pressure, the sustain
        # (continuous, a half-pedal), sostenuto, and soft pedals (CC 64,
        # 66, 67), and the expression pedal (CC 4); and everything else it
        # sends (rest: :play), since the joysticks and other controllers
        # change per program: they reach the armed track as sources
        # (`midi.cc(1)`), never a binding.
        def self.kronos
          @kronos ||= begin
            u = { verified: false }
            cc = ->(n) { Address.new(kind: :cc, number: n) }
            sliders = [14, 15, 30, 31, 85, 86, 87, 89]
            list = [
              Control.new(id: :keys, role: :play, kind: :keys, address: Address.new(kind: :note)),
              Control.new(id: :bend, role: :play, kind: :axis, address: Address.new(kind: :bend), name: 'pitch bend', **u),
              Control.new(id: :aftertouch, role: :play, kind: :pressure, address: Address.new(kind: :pressure), **u),
              Control.new(id: :sustain, role: :play, kind: :pedal, address: cc.(64), name: 'sustain pedal (continuous)', **u),
              Control.new(id: :sostenuto, role: :play, kind: :pedal, address: cc.(66), name: 'sostenuto pedal', **u),
              Control.new(id: :soft, role: :play, kind: :pedal, address: cc.(67), name: 'soft pedal', **u),
              Control.new(id: :expression, role: :play, kind: :pedal, address: cc.(4), name: 'expression pedal', **u),
              *(1..8).map { |i| Control.new(id: :"knob#{i}", role: :panel, kind: :knob, address: cc.(21 + i), slot: i - 1, name: "knob #{i}", **u) },
              *sliders.each_with_index.map { |n, i|
                Control.new(id: :"slider#{i + 1}", role: :panel, kind: :slider, address: cc.(n), slot: i, name: "slider #{i + 1}", **u)
              },
              Control.new(id: :master_slider, role: :panel, kind: :slider, address: cc.(90), slot: 8, name: 'master slider', **u),
              *(1..16).map { |i|
                Control.new(id: :"switch#{i}", role: :panel, kind: :button, address: cc.(101 + i), button: :unit_toggle, name: "switch #{i}", **u)
              },
            ]
            new(name: 'KRONOS', controls: list, ports: /kronos/i, rest: :play)
          end
        end

        # His earlier KRONOS layout, External Setup 127 (`profile:
        # :kronos_127`), verified on the unit 2026-12-19 from a
        # take of every control (all on channel 1): knobs 1-5 send CC 74,
        # 71, 79, 76, 83; sliders 1-4, 6-8 send CC 73, 75, 70, 72, 12, 11,
        # 4; switches 1-16 send CC 102-117 (each alternating by itself: one
        # press sends 127, the next 0, nothing at a release; bound as
        # :unit_toggle, every message flips, his word 2026-12-20); the keys
        # send notes.  NOT verified (nothing came
        # from them in the take: verified: false): the joystick, vector
        # joystick, ribbon, SW1/SW2, damper (half-damper: continuous), foot
        # switch, and aftertouch, all play, on their usual controllers (the
        # joystick's +Y on CC 1 and the vector joystick's CC 118/119 match
        # what the setup was built for).  Unassigned (#unassigned, with the
        # reason): knobs 6-7, slider 5, and the master slider send nothing;
        # knob 8 sends CC 64, the damper's controller, so it turns nothing
        # here (one move turns one thing) until it moves to a free
        # controller on the unit; the foot pedal's address is unknown (CC
        # 4, its usual one, is slider 8 here).  Slider N and knob N share
        # column N (the BCF2000's fader and encoder rule).
        def self.kronos_127
          @kronos_127 ||= begin
            u = { verified: false }
            cc = ->(n) { Address.new(kind: :cc, number: n) }
            knobs = { 1 => 74, 2 => 71, 3 => 79, 4 => 76, 5 => 83 }
            sliders = { 1 => 73, 2 => 75, 3 => 70, 4 => 72, 6 => 12, 7 => 11, 8 => 4 }
            list = [
              Control.new(id: :keys, role: :play, kind: :keys, address: Address.new(kind: :note)),
              Control.new(id: :joystick_x, role: :play, kind: :axis, address: Address.new(kind: :bend), name: 'joystick X', **u),
              Control.new(id: :joystick_up, role: :play, kind: :axis, address: cc.(1), name: 'joystick +Y', **u),
              Control.new(id: :joystick_down, role: :play, kind: :axis, address: cc.(2), name: 'joystick -Y', **u),
              Control.new(id: :vector_x, role: :play, kind: :axis, address: cc.(118), name: 'vector joystick X', **u),
              Control.new(id: :vector_y, role: :play, kind: :axis, address: cc.(119), name: 'vector joystick Y', **u),
              Control.new(id: :ribbon, role: :play, kind: :ribbon, address: cc.(16), **u),
              Control.new(id: :sw1, role: :play, kind: :switch, address: cc.(80), button: :momentary, name: 'SW1', **u),
              Control.new(id: :sw2, role: :play, kind: :switch, address: cc.(81), button: :momentary, name: 'SW2', **u),
              *knobs.map { |i, n| Control.new(id: :"knob#{i}", role: :panel, kind: :knob, address: cc.(n), slot: i - 1, name: "knob #{i}") },
              *sliders.map { |i, n| Control.new(id: :"slider#{i}", role: :panel, kind: :slider, address: cc.(n), slot: i - 1, name: "slider #{i}") },
              *(1..16).map { |i|
                Control.new(id: :"switch#{i}", role: :panel, kind: :button, address: cc.(101 + i), button: :unit_toggle, name: "switch #{i}")
              },
              Control.new(id: :damper, role: :play, kind: :pedal, address: cc.(64), name: 'damper (half-damper)', **u),
              Control.new(id: :foot_switch, role: :play, kind: :switch, address: cc.(82), button: :momentary, name: 'foot switch', **u),
              Control.new(id: :aftertouch, role: :play, kind: :pressure, address: Address.new(kind: :pressure), **u),
            ]
            silent = 'sends nothing in External Setup 127'
            unassigned = {
              knob6: silent, knob7: silent,
              knob8: 'collides with the damper (CC 64)',
              slider5: silent, master_slider: silent,
              foot_pedal: 'address unknown: CC 4, its usual controller, is slider 8',
            }
            new(name: 'KRONOS', controls: list, ports: /kronos/i, unassigned: unassigned)
          end
        end

        # The BCF2000 with mb-sound's base preset (BControl::Profile: every
        # control on channel 16; faders NRPN 129-136 with motors, encoders
        # NRPN 257-264, buttons notes by the unit's number), every control
        # panel.  Its events reach the layer through the surface's mapper
        # (`surface 'BCF2000'`).
        def self.bcf2000
          @bcf2000 ||= begin
            pr = BControl::Profile.new
            ch = BControl::Profile::CHANNEL
            list = pr.controls.map { |c|
              if c.fader? || c.encoder?
                Control.new(id: c.id, role: :panel, kind: c.kind, address: Address.new(kind: :nrpn, number: pr.nrpn_of(c), channel: ch),
                            motor: c.motor || c.ring, slot: c.index - 1, name: c.name)
              else
                Control.new(id: c.id, role: :panel, kind: :button, address: Address.new(kind: :note, number: pr.button_number(c), channel: ch),
                            button: :momentary, name: c.name)
              end
            }
            new(name: 'BCF2000', controls: list, ports: BControl::PORTS)
          end
        end

        # The shipped profiles by name (`surface 'KRONOS', profile:
        # :kronos`).
        def self.named(name)
          case name.to_sym
          when :kronos then kronos
          when :kronos_127 then kronos_127
          when :bcf2000, :bcf then bcf2000
          else raise ArgumentError, "no controller profile #{name.inspect} (shipped: :kronos, :kronos_127, :bcf2000)"
          end
        end
      end
    end
  end
end

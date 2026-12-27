module MB
  module Sound
    module Surface
      # One physical control of a surface, as the surface model sees it
      # (device-independent): +id+ (a Symbol: :fader1, :encoder3, :push2,
      # :upper5, :lower8, :user4, :page1; role and index readable), +role+
      # (:fader, :encoder, :push, :upper, :lower, :user, :page), +index+
      # (from 1 within its role), +kind+ (:fader, :encoder, or :button),
      # and its capabilities: +motor+ (a fader that moves to host values),
      # +ring+ (an encoder's LED ring), +led+ (a button's light), +bits+
      # (the resolution it really has: a motor fader's ~10, an encoder's
      # 14), +relative+ (sends steps rather than values), +name+ and +short+
      # (what people read: its group and position, never a device's own
      # number; the maintainer, 2026-12-13: "Numbers within a group are OK
      # if they go left-to-right, top-to-bottom, or a spatial index"):
      # "upper row 3" / "U3" by default (NAMES), a profile's own where the
      # group is not a row (BControl::Profile::USER_KEYS).
      Control = Data.define(:id, :role, :index, :kind, :motor, :ring, :led, :bits, :relative, :name, :short) do
        include OneLinePrint

        def initialize(id:, role:, index:, kind:, motor: false, ring: false, led: false, bits: 7, relative: false, name: nil, short: nil)
          group, abbr = NAMES.fetch(role) { [role.to_s, role.to_s[0].upcase] }
          super(id: id, role: role, index: index, kind: kind, motor: motor, ring: ring, led: led, bits: bits, relative: relative,
                name: name || "#{group} #{index}", short: short || "#{abbr}#{index}")
        end

        def fader? = kind == :fader
        def encoder? = kind == :encoder
        def button? = kind == :button

        # "fader 1", "upper row 3", "page key 2" (#name).
        def label = name

        def to_s = label
        def inspect = "#<Surface::Control #{id}>"
      end

      # Groups' spoken names and short forms, numbered left to right (page
      # keys left to right, then top to bottom).
      NAMES = {
        fader: %w[fader F], encoder: %w[encoder E], push: %w[push P], upper: ['upper row', 'U'], lower: ['lower row', 'L'],
        page: ['page key', 'PG'], user: ['user key', 'K'],
      }.freeze

      # What the surface model tells its listeners (Model#on_event):
      # +type+ :move (a fader or encoder to +value+, 0..1), :step
      # (+value+: a signed step of a relative encoder), :press, :release,
      # :hold (a button held +duration+ seconds; one event per
      # Model::HOLD_TIMES entry), :hello (the device's preset came back:
      # resync), :snapshot (a burst of every control: the values are taken,
      # no moves), :stray (a message outside the device's map: +value+ the
      # bytes); +control+ (a Control, or nil), +raw+ (the device's
      # number), +time+ (seconds), +shift+ (true while the shift key is
      # held, for the chord), +from+ (for a :move, what the control showed
      # before it, or nil).
      Event = Data.define(:type, :control, :value, :raw, :time, :shift, :duration, :from) do
        def initialize(type:, control: nil, value: nil, raw: nil, time: 0.0, shift: false, duration: nil, from: nil)
          super
        end

        def id = control&.id

        def to_s
          shown = case value
                  when Float then value.round(4)
                  when String then value.unpack1('H*').upcase.scan(/../).join(' ')
                  when Array then value.map { |b| format('%02X', b) }.join(' ')
                  else value
                  end
          parts = [type, control&.label, shown, (duration && "#{duration} s"), ('SHIFT' if shift)].compact
          parts.join(' ')
        end
      end
    end
  end
end

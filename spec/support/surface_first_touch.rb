# The first-touch sweep of a control surface's DESIGN pages over a shipped
# library entry (surface-hands-on-2): session_side_spec.rb runs every kit
# and the first instruments, first_touch_sweep_slow_spec.rb the rest.
module SurfaceFirstTouch
  # (bind lines the inspector offers that bind can't take yet, with why)
  KNOWN_BINDS = {
    'saw phase' => 'a literal inside a graph document track: `bind :t, saw: :phase` reads as the document param :saw following knob :phase',
  }.freeze

  # Problems found on +entry+'s track (an empty Array when none); the
  # including group closes the sessions in +@sessions+ after each example.
  def first_touches(entry)
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false)
    @sessions << s
    now = [100.0]
    said = []
    problems = []
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:t, entry) }
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
    side = MB::Sound::Surface::SessionSide.new(s)
    rings = []
    MB::Sound::Session.with_context(session: s) do
      mapper = MB::Sound::Surface::Mapper.new(model, side, track: :t, worker: false, clock: -> { now[0] }, out: ->(t) { said << t },
                                              rings_out: ->(k, _r, _a) { rings << k })
      mapper.focus.pages.each_with_index do |pg, i|
        next unless pg.kind == :section

        mapper.page = i
        n, b = mapper.instance_variable_get(:@bindings)[:faders].find { |_, x| x.bind && !x.knob }
        next unless b

        now[0] += 1
        model.tick(now[0])
        mapper.tick(now[0])
        pos = side.binding_position(b) || 0.5
        model.input(:"fader#{n}", :value, pos > 0.5 ? pos - 0.05 : pos + 0.05)
        now[0] += 2
        model.tick(now[0])
        mapper.tick(now[0])
        k = s.knob_named(b.bind_knob)
        if k
          # (the unbound column maps through its entry's Param: the bound
          # knob must map the same; surface-entries-1)
          would = b.default
          [0.1, 0.5, 0.9].each do |x|
            u = MB::Sound::Param.magnitude(would.value(x)).to_f
            v = MB::Sound::Param.magnitude(k.spec.value(x)).to_f
            problems << "#{pg.section} #{b.label}: the bind changed the mapping (#{x} -> #{u} unbound, #{v} bound)" unless (u - v).abs <= 1e-9 * [1, u.abs].max
          end
        elsif !KNOWN_BINDS.key?(b.label) && !said.last.to_s.include?('fixed when the patch builds')
          problems << "#{pg.section} #{b.label}: no knob after its first touch: #{said.last}"
        end
        mapper.send(:refresh)
      end
    end
    problems + said.grep(/Error|undefined method|Unknown launch point/).uniq + (rings.empty? ? ['no ring kinds reported'] : [])
  end
end

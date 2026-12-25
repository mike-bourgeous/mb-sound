require 'mb/sound/help'

# Both of a player's units, pretended, on an offline Session: a BCF2000 (the
# device-independent model with the B-Control profile's controls, its mapper,
# and the real session side) and a KRONOS (its profile, its messages a list
# of events).  Console lines are typed as text; one clock runs the audio,
# the hands, and the motors.  No MIDI port and no sound output is opened.
#
#     r = SurfaceRehearsal.new
#     r.type "track :lead, seq(C3).loop, L.inst.acid; bg :lead"
#     r.tap(:page3)              # AMP
#     r.columns                  # => [nil, nil, nil, nil, :"lead/env/attack", ...]
#     r.fader(5, 0.7)            # a hand moves it and lets go
#     r.slider(5, 0.2)           # the same on the KRONOS (it picks up)
#     r.close
#
# #misturned is the check of the sweep (rehearsal_sweep_spec.rb): every
# fader of a page moved, and what each did that its column doesn't say.
class SurfaceRehearsal
  BLOCK = 960
  RATE = 48_000
  KRONOS = 'mioXL Korg KRONOS'.freeze
  BCF = 'BCF2000'.freeze

  attr_reader :session, :model, :mapper, :side, :said

  def initialize(bpm: 120)
    mb = MB::Sound
    mb.rewind
    @session = mb::Session.new(output: mb::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: BLOCK, raise_errors: true,
                               transport: mb::Sequence::Transport.new(bpm: bpm))
    mb::Session.instance_variable_set(:@default, @session)
    @now = 100.0
    @said = []
    clock = -> { @now }
    @model = mb::Surface::Model.new(mb::BControl::Profile.new.controls, shift: :user4, clock: clock)
    @side = mb::Surface::SessionSide.new(@session)
    here do
      @session.controls.device(BCF, profile: mb::Controls::Profile.bcf2000, surface: true, follow: :design)
      @mapper = mb::Surface::Mapper.new(@model, @side, worker: false, clock: clock, out: ->(t) { @said << t })
      # (as SurfaceMethods::View#focus joins them)
      @mapper.claim = ->(e, master = false) { @session.controls.surface_event(BCF, e, master) }
      @mapper.overlay = ->(id) { @session.controls.surface_target(BCF, id) }
    end
  end

  def close
    here { @mapper.close }
    here { MB::Sound::UI::Design.close }
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @session.close
    MB::Sound.rewind
  end

  def here(&block) = MB::Sound::Session.with_context(session: @session, &block)

  # The KRONOS as `surface 'mioXL Korg KRONOS', profile: :kronos` has it
  # (+follow+: what its panel turns, by default the track it plays).
  def kronos(follow: nil)
    here { MB::Sound.module_eval("surface #{KRONOS.inspect}, profile: :kronos#{", follow: #{follow.inspect}" if follow}") }
    run(0.1)
  end

  # A console line, then +seconds+ of sound.
  def type(code, seconds = 0.2)
    here { MB::Sound.module_eval(code) }.tap { run(seconds) }
  end

  # Plays +seconds+; the surface's clock goes along.  Returns the peak.
  def run(seconds)
    peak = 0.0
    (seconds * RATE / BLOCK).round.clamp(1..).times do
      @now += BLOCK.fdiv(RATE)
      here do
        @session.process_buffer(BLOCK).each { |c| peak = [peak, c.abs.max].max }
        @model.tick(@now)
        @mapper.tick(@now)
      end
    end
    peak
  end

  # Past the next bar's launch and its settling.
  def bar = run(2.6)

  # --- the BCF2000 ---

  def press(id) = here { @model.input(id, :press) }
  def release(id) = here { @model.input(id, :release) }

  def tap(id)
    press(id)
    release(id)
    run(0.1)
  end

  # Page key +id+ held, +keys+ of the upper row pressed under it.
  def menu(id, *keys)
    press(id)
    keys.each { |k| press(k); release(k) }
    release(id)
    run(0.1)
  end

  # A hand moves faders ({ n => to }) in steps and lets go.
  def faders(moves, wait: 2.2)
    from = moves.to_h { |n, _| [n, @model.value(:"fader#{n}") || 0.0] }
    (1..4).each do |i|
      here { moves.each { |n, v| @model.input(:"fader#{n}", :value, from[n] + (v - from[n]) * i / 4) } }
      run(0.02)
    end
    run(wait)
  end

  def fader(n, v, **opts) = faders({ n => v }, **opts)

  # Where fader +n+ stands (0..1).
  def at(n) = @model.value(:"fader#{n}")

  # The knobs of the eight columns (nil an empty one), and what they say.
  def columns = @mapper.column_knobs.map { _2 }
  def labels = @mapper.columns.map { _2 }
  def title = @mapper.title

  # [[title, page of the focus, page of the section], ...] of what turns on
  # the track shown, by the page keys.
  def pages
    @mapper.focus.pages.each_with_index.flat_map do |p, i|
      next [] unless p.kind == :section

      @mapper.send(:pages_of, p).each_with_index.filter_map { |c, j| [c.title, i, j] unless c.empty? }
    end
  end

  def page!(i, j)
    here do
      @mapper.send(:place!, i, j)
      @mapper.send(:refresh)
    end
    run(1.1) # (the motors are there: one a hand was just on waits till it's let go, Model::HELD)
  end

  # --- the KRONOS ---

  # Controls moved from one end past where each is wanted, so they pick up:
  # { slider1: 0.4 }.
  def kronos_move(moves, wait: 1.0)
    list = moves.flat_map { |id, v|
      a = MB::Sound::Controls::Profile.kronos.control(id).address
      path = (0..32).map { |i| i / 32.0 } + (0..32).map { |i| 1 + (v - 1) * i / 32.0 }
      path.each_with_index.flat_map { |x, i| a.messages(x).map { |b| MB::Sound::MIDI::Event.parse(b, time: 0.005r + Rational(i, 200)) } }
    }
    play(list, wait)
  end

  def slider(n, v, **opts) = kronos_move({ "slider#{n}": v }, **opts)

  # Raw MIDI messages ([[seconds, bytes], ...]) from the KRONOS.
  def midi(messages, wait: 1.0)
    play(messages.map { |t, b| MB::Sound::MIDI::Event.parse(b, time: t.to_r) }, wait)
  end

  def play(events, wait)
    @session.midi_in(KRONOS).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.sort_by(&:time)))
    run(wait)
  end

  def note(n, velocity = 100, hold: 0.3) = midi([[0.005, [0x90, n, velocity]], [0.005 + hold, [0x80, n, 0]]], wait: hold + 0.2)

  def sliders
    @session.controls.look_again
    run(0.02)
    (1..8).map { |i| @session.controls.slot_of(KRONOS, :"slider#{i}") }
  end

  # --- what a move did ---

  def knob(name) = here { @side.knob_heard(name) }
  def value(name) = knob(name)&.latest_value

  # { knob => value } of everything heard now.
  def values = here { @session.heard_view { @session.knobs } }.transform_values(&:latest_value)

  # Where column +n+'s fader goes next: far from where it is, and not where
  # its neighbors go.
  def target(n, from) = (from < 0.5 ? 0.6 : 0.1) + 0.03 * n

  # Every fader of the page moved, then each first touch by itself: what one
  # did that its column doesn't say (Strings; [] when all is right).
  # +follow+: knobs that a link moves with them; +wait+: seconds after the
  # hands let go (over 2 the motors have had their say).
  def misturned(follow: [], wait: 2.2)
    names = columns
    live = names.each_with_index.filter_map { |k, i| [k, i + 1] if k && names.index(k) == i && knob(k) }
    out = moved_wrong(names, live, follow, wait)
    # (two effects' cutoffs would both be :"pad/fx/cutoff": the second is
    # named apart once the first is touched)
    (1..8).each do |n|
      now = columns
      k = names[n - 1] && now[n - 1]
      out.concat(moved_wrong(now, [[k, n]], follow, wait)) if k && !knob(k)
    end
    now = columns
    out << "columns now #{now.inspect}, before #{names.inspect}" unless names.zip(now).each_with_index.all? { |(a, b), i| a.nil? || a == b || (b && names.index(a) != i) }
    out.map { |x| "#{title}: #{x}" }
  end

  # { knob => [page, column] } of all pages.
  def places
    pages.each_with_object({}) do |(t, i, j), all|
      @mapper.send(:pages_of, @mapper.focus.pages[i])[j].bindings.each_with_index { |b, c| (k = b && (b.knob || b.bind_knob)) && (all[k] ||= [@mapper.focus.pages[i].name, t, c + 1]) }
    end
  end

  private

  # What went wrong as +list+ ([[knob, column], ...] of +names+) moved.
  def moved_wrong(names, list, follow, wait)
    return [] if list.empty?

    said = labels
    before = values
    moves = list.to_h { |_, n| [n, target(n, at(n) || 0.0)] }
    rebuilds = list.any? { |k, _| knob(k).nil? || here { @side.build_now?(k) } }
    faders(moves, wait: wait)
    bar if rebuilds
    now = values
    out = moves.filter_map { |n, to| wrong(names[n - 1], said[n - 1], n, to, before) }
    # (a number that a panel's knob gives is no column's: it moves with it)
    shown = places
    stray = before.filter_map { |name, v| name if shown.key?(name) && now.key?(name) && now[name] != v } - list.map(&:first) - follow
    out << "also moved: #{stray.inspect}" unless stray.empty?
    out
  end

  # What is wrong with fader +n+, sent to +to+ on knob +name+ (labeled
  # +label+), or nil.
  def wrong(name, label, n, to, before)
    k = knob(name) or return "fader #{n} #{label}: no knob #{name.inspect} (#{@said.last})"
    v = k.latest_value
    want = k.spec.value(to)
    near = v.is_a?(Numeric) && want.is_a?(Numeric) ? (k.spec.position(v).to_f - to).abs < 0.02 || (k.steps? && (v - want).abs <= 1.0001 * (k.spec.step || 1)) : v == want
    return "fader #{n} #{label} to #{to.round(2)}: #{name.inspect} is #{v.inspect}, from #{before[name].inspect} (wanted #{want.inspect}; #{@said.last})" unless near

    "fader #{n} #{label}: its motor went to #{at(n)&.round(3)} from #{to.round(3)}" if !k.steps? && (at(n).to_f - to).abs > 0.02
  end
end

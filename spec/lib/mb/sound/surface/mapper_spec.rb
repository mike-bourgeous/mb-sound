# The DESIGN mapping at work (surface-2) on a virtual clock, with a stand-in
# for the session side (the real one: session_side_spec.rb).
require_relative '../../../../support/surface_side'

RSpec.describe(MB::Sound::Surface::Mapper) do
  let(:now) { [10.0] }
  let(:clock) { -> { now[0] } }
  let(:profile) { MB::Sound::BControl::Profile.new }
  let(:sent) { [] }
  let(:model) { MB::Sound::Surface::Model.new(profile.controls, shift: :user4, quiet: 0.5, guard: 0.25, clock: clock, sink: ->(c, w, v) { sent << [c.id, w, v] }) }
  let(:side) { TracksMapperSpec::Side.new }
  let(:out) { [] }
  let(:mapper) do
    m = described_class.new(model, side, track: :bass, worker: false, clock: clock, out: ->(t) { out << t })
    m.page = 1 # (FILTER: ten params)
    m
  end

  def at(t)
    now[0] = t
    model.tick(t)
    mapper.tick(t)
  end

  def press(id, shift: false)
    model.input(:user4, :press) if shift
    model.input(id, :press)
    yield if block_given?
    model.input(id, :release)
    model.input(:user4, :release) if shift
  end

  it 'puts a section page on the columns, all eight, fader coarse and encoder fine on one param' do
    expect(mapper.title).to eq('DESIGN  FILTER 1/2 (bass)')
    expect(mapper.columns.first(3)).to eq([[1, 'p1', 'p1'], [2, 'p2', 'p2'], [3, 'p3', 'p3']])
    expect(mapper.columns.last).to eq([8, 'p8', 'p8'])
    expect(model.value(:fader8)).to eq(0.5) # (p8's, not the listening level)
    expect(model.led_state(:page2)).to eq(:on)
    expect(model.led_state(:page1)).to eq(:off)
    expect(model.led_state(:user1)).to eq(:on) # (the focus code: DESIGN on, off)

    at(11.0)
    model.input(:fader2, :value, 0.25)
    expect(side.calls.last).to eq([:preview, :"bass/p2", 0.25])
    expect(model.value(:encoder2)).to eq(0.25) # (its ring follows at once)
    at(11.3)
    expect(side.calls.count { |c| c[0] == :commit }).to eq(0)
    at(11.7)
    expect(side.calls.last).to eq([:commit, :"bass/p2"]) # (one journaled line, GAP after the last move)

    model.input(:fader8, :value, 0.3)
    expect(side.calls.last).to eq([:preview, :"bass/p8", 0.3])
    expect(side.level).to eq(0.8)
  end

  # His words, 2026-12-20: "The 8th fader on the BCF going to level feels
  # like a pretty big loss in the sound design focus; maybe changing level
  # could be a shift action with no motor feedback."
  describe 'SHIFT + fader 8' do
    def shift(on) = model.input(:user4, on ? :press : :release)

    it 'moves the listening level by as much as the fader moves, no motor, and one line; the param stays' do
      mapper
      at(11.0)
      sent.clear
      shift(true)
      [0.55, 0.6, 0.7].each_with_index { |v, i| at(11.1 + i * 0.05); model.input(:fader8, :value, v) }
      expect(side.level).to be_within(1e-9).of(1.0) # (0.8 and 0.2 more)
      model.input(:fader8, :value, 0.8) # (past the end: it stays there)
      model.input(:fader8, :value, 0.7) # (and comes back at once)
      expect(side.level).to be_within(1e-9).of(0.9)
      expect(side.calls.grep_v([:level, anything]).select { |c| c[0] == :preview }).to eq([])
      expect(sent.select { |id, w, _| id == :fader8 && w == :value }).to eq([])
      at(12.0)
      expect(out.grep(/listening level/)).to eq(['surface: listening level 0.90 (SHIFT + fader 8)'])
    end

    it 'turns nothing with what is left of the move when SHIFT is let go first, then goes back to its param' do
      mapper
      at(11.0)
      shift(true)
      at(11.1)
      model.input(:fader8, :value, 0.6)
      shift(false)
      sent.clear
      [0.65, 0.7, 0.72].each_with_index { |v, i| at(11.2 + i * 0.1); model.input(:fader8, :value, v) }
      expect(side.level).to be_within(1e-9).of(0.9)
      expect(side.calls.select { |c| %i[preview commit].include?(c[0]) }).to eq([])
      at(12.5)
      expect(sent.select { |id, _, _| id == :fader8 }).to eq([]) # (a hand may still be on it)
      at(11.4 + described_class::HANDS + 0.01)
      expect(sent.select { |id, w, _| id == :fader8 && w == :value }.last).to eq([:fader8, :value, 0.5])
      at(14.0)
      model.input(:fader8, :value, 0.4)
      expect(side.calls.last).to eq([:preview, :"bass/p8", 0.4])
    end

    it 'sends the faders that changed while SHIFT held the motors off again when it is let go' do
      mapper
      at(11.0)
      shift(true)
      side.positions[:"bass/p3"] = 0.9 # (an undo, SHIFT + user key 1)
      (1..40).each { |i| at(11.0 + i * 0.05) }
      expect(model.value(:fader3)).to be_within(0.001).of(0.9)
      sent.clear
      shift(false)
      expect(sent.select { |_, w, _| w == :value }.map { |id, _, v| [id, v.round(3)] }).to eq([[:fader3, 0.9]])
    end
  end

  # (the review of live knobs M5's thin layout: motors off, letting SHIFT go
  # moved faders, and the level jumped 12 dB at the first touch)
  it 'moves no motor that is off when SHIFT is let go, nor a fader a hand moved under it, and levels from where fader 8 stands' do
    mapper
    at(11.0)
    model.input(:user4, :press)
    model.input(:fader3, :value, 0.2)
    sent.clear
    model.input(:user4, :release)
    expect(sent.select { |_, w, _| w == :value }).to eq([])

    model.motors = false
    at(12.0)
    side.positions[:"bass/p8"] = 0.1 # (a console turn: fader 8 itself still stands at 0.5)
    side.positions[:"bass/p4"] = 0.9
    (1..40).each { |i| at(12.0 + i * 0.05) }
    model.input(:user4, :press)
    side.level_position = 0.5
    [0.5, 0.502].each { |v| model.input(:fader8, :value, v) }
    expect(side.level).to be_within(1e-9).of(0.502)
    sent.clear
    model.input(:user4, :release)
    expect(sent.select { |_, w, _| w == :value }).to eq([])
  end

  # A page key's release can be lost (a cable, the unit's dead time), and
  # two can be down at once.
  describe 'a page key that is still down' do
    def rows = described_class::MENU_KEYS.map { |k| model.led_state(k) }

    it 'gives its menu up to the next page key pressed, and the rows get their own lights back' do
      mapper
      at(11.0)
      before = rows
      model.input(:page2, :press) # (never let go)
      expect(rows).not_to eq(before)
      model.input(:page1, :press)
      model.input(:page1, :release)
      expect(mapper.title).to start_with('DESIGN  SOURCE')
      expect(rows).to eq(before)
      model.input(:page2, :release) # (late: the lit section stays)
      expect(mapper.title).to start_with('DESIGN  SOURCE')
    end

    it 'gives it up when the unit comes back' do
      mapper
      at(11.0)
      before = rows
      model.input(:page2, :press)
      model.input(nil, :hello)
      expect(rows).to eq(before)
      model.input(:page1, :press)
      model.input(:page1, :release)
      expect(mapper.title).to start_with('DESIGN  SOURCE')
    end

    it 'leaves no menu light on when it is let go while they are written' do
      mapper
      at(11.0)
      before = rows
      t = nil
      led = model.method(:led)
      model.define_singleton_method(:led) do |id, st|
        if t.nil? && st == :slow
          t = Thread.new { input(:page2, :release) } # (the link's thread)
          Thread.pass until t.stop?
        end
        led.call(id, st)
      end
      model.input(:page2, :press)
      t.join(5)
      expect(rows).to eq(before)
    end
  end

  it 'lands on the page chosen while a refresh was still working out the old one' do
    mapper
    at(11.0)
    chosen = false
    pages = side.method(:pages)
    m = mapper
    side.define_singleton_method(:pages) do |t|
      list = pages.call(t)
      unless chosen
        chosen = true
        m.send(:place!, 1, 1) # (the link's thread; its own refresh follows)
      end
      list
    end
    mapper.send(:refresh)
    mapper.send(:refresh)
    expect(mapper.title).to eq('DESIGN  FILTER 2/2 (bass)')
  end

  it 'sends no motor to a page left while its positions were read' do
    mapper
    at(11.0)
    m = mapper
    left = false
    position = side.method(:position)
    side.define_singleton_method(:position) do |k|
      unless left
        left = true
        m.send(:place!, 0, 0) # (page key 1, on the link's thread)
      end
      position.call(k)
    end
    sent.clear
    side.positions[:"bass/p3"] = 0.9
    mapper.send(:refresh)
    expect(sent.select { |_, w, _| w == :value }).to eq([])
    mapper.send(:refresh) # (the key's own)
    expect(mapper.title).to start_with('DESIGN  SOURCE')
  end

  # (knobs-fixes-1, his "it is very quiet" on Linux: fader 8 is the
  # listening level; nothing put it back after the setup's snapshot or a
  # console change, so his first touch set the level where it rested)
  describe 'the master fader and the listening level' do
    before { mapper.focus = :mix } # (the master's column in a track focus)

    it 'follows the listening level whatever set it, at the next poll' do
      mapper
      at(11.0)
      sent.clear
      side.level_position = 0.3 # (a console monitor_gain, the volume keys)
      at(11.2)
      expect(model.value(:fader8)).to eq(0.3)
      expect(sent.select { |id, w, _| id == :fader8 && w == :value }.map(&:last)).to eq([0.3])
      at(11.4)
      expect(sent.count { |id, _, _| id == :fader8 }).to eq(1) # (once)
    end

    it 'puts fader 8 back at the level after a snapshot answered with the old position (the setup)' do
      mapper
      at(11.0)
      sent.clear
      model.expect_snapshot(0.3)
      model.input(:fader8, :value, 0.2) # (the unit's old position, answered after the level went out)
      at(11.4) # (the snapshot's window ends)
      at(11.6)
      expect(model.value(:fader8)).to eq(0.8)
      expect(sent.select { |id, w, _| id == :fader8 && w == :value }.map(&:last)).to eq([0.8])
      expect(side.calls).not_to include([:level, 0.2]) # (a snapshot is no move)
    end

    it 'prints one line per fader-8 gesture, GAP after its last move, and one per DIM press' do
      mapper
      at(11.0)
      [0.5, 0.55, 0.6].each_with_index { |v, i| at(11.0 + i * 0.05); model.input(:fader8, :value, v) }
      at(11.5)
      expect(out.grep(/listening level/)).to eq([])
      at(11.8)
      expect(out.grep(/listening level/)).to eq(['surface: listening level 0.60 (fader 8)'])
      at(13.0)
      expect(out.grep(/listening level/).length).to eq(1)
      press(:lower8)
      expect(out.grep(/listening level/).last).to match(/\(DIM on\)/)
    end
  end

  # (surface-friction-2: every gesture on a param that couldn't turn
  # printed the same "No knob ..." and its did-you-mean in the console)
  it 'says an error from a move once per param and cause, again after a page change, never raising into the link' do
    failing = Class.new(MapperSpec::Side) do
      def preview(k, v)
        super
        raise ArgumentError, "No knob #{k.inspect}\nDid you mean?  :\"bass/pan\"" if k == :"bass/p2"
      end

      def commit(k)
        super
        raise ArgumentError, "No knob #{k.inspect} at the end" if k == :"bass/p2"
      end
    end
    s = failing.new
    m = described_class.new(model, s, track: :bass, worker: false, clock: clock, out: ->(t) { out << t })
    m.page = 1
    t = 11.0
    gesture = lambda do |fader|
      3.times do |i|
        now[0] = (t += 0.05)
        model.input(fader, :value, 0.2 + 0.1 * i)
        model.tick(t)
        m.tick(t)
      end
      now[0] = (t += 1.0)
      model.tick(t)
      m.tick(t)
    end
    3.times { gesture.(:fader2) }
    expect(out).to eq(["surface: No knob :\"bass/p2\"\nDid you mean?  :\"bass/pan\"", 'surface: No knob :"bass/p2" at the end'])
    gesture.(:fader3) # (another param: fine, nothing said)
    expect(out.length).to eq(2)
    m.page = 0
    m.page = 1 # (a page visit: said once again)
    now[0] = (t += 1.0) # (past the motor guard of the page's fader moves)
    model.tick(t)
    gesture.(:fader2)
    expect(out.length).to eq(4)
  end

  it 'says in its title when the track is not playing, following a launch and a stop within a poll' do
    side.playing = false
    mapper.page = 1
    expect(mapper.title).to eq('DESIGN  FILTER 1/2 (bass, not playing)')
    side.playing = true # (launched: a player now)
    at(10.05) # (the next poll: before, only a page change said so)
    expect(mapper.title).to eq('DESIGN  FILTER 1/2 (bass)')
    side.playing = false
    at(10.06)
    expect(mapper.title).to eq('DESIGN  FILTER 1/2 (bass)') # (polls come every POLL seconds)
    at(10.05 + described_class::POLL + 0.01)
    expect(mapper.title).to eq('DESIGN  FILTER 1/2 (bass, not playing)')
  end

  it 'gathers its pages again when the track\'s graph or patch changed (a bind, a new instrument): a bind before showed nothing new' do
    mapper.page = 1
    expect(mapper.columns[2][1]).to eq('p3')
    side.params = 2 # (the patch changed: two params on FILTER now)
    at(11.0)
    expect(mapper.columns[2][1]).to eq('p3') # (nothing said it changed)
    side.changed = true
    at(11.0 + described_class::DIFF_POLL + 0.01)
    expect(mapper.columns[2][1]).to be_nil
  end

  it 'moves a fader to its encoder once the encoder is still, never while a hand was just on the fader' do
    mapper
    at(11.0)
    sent.clear
    model.input(:encoder3, :value, 0.7)
    at(11.1)
    expect(sent.select { |id, _, _| id == :fader3 }).to eq([])
    at(11.4)
    t = 11.4
    (t += 0.005; at(t)) while t < 12.0 # (the fader glides there: MotorFollower)
    expect(sent.select { |id, _, _| id == :fader3 }.first[2]).to be < 0.7
    expect(sent.select { |id, _, _| id == :fader3 }.last).to eq([:fader3, :value, 0.7])

    model.input(:fader4, :value, 0.2)
    at(12.5)
    model.input(:encoder4, :value, 0.9)
    at(13.0) # (the fader moved 0.5 s ago: a hand may rest on it)
    expect(sent.select { |id, _, _| id == :fader4 }).to eq([])
  end

  it 'goes to a section\'s next page on its lit key tapped, and opens another section where it was left' do
    mapper
    at(11.0)
    press(:page2)
    expect(mapper.title).to eq('DESIGN  FILTER 2/2 (bass)')
    expect(mapper.columns.first(3)).to eq([[1, 'p9', 'p9'], [2, 'p10', 'p10'], [3, nil, nil]])
    press(:page1)
    expect(mapper.title).to eq('DESIGN  SOURCE (bass)')
    press(:page1)
    expect(mapper.message).to eq('SOURCE: one page')
    press(:page2)
    expect(mapper.title).to eq('DESIGN  FILTER 2/2 (bass)')
    press(:page2)
    expect(mapper.title).to eq('DESIGN  FILTER 1/2 (bass)')
  end

  describe 'the menu under a held page key' do
    let(:lit) { ->(ids) { ids.to_h { |id| [id, model.led_state(id)] }.reject { |_, s| s == :off } } }
    let(:rows) { described_class::MENU_KEYS }

    it 'shows the section\'s pages on the two rows and jumps there, two presses to any; letting go then changes nothing' do
      mapper
      at(11.0)
      side.diffs = { :"bass/p2" => [0.1, 0.5] }
      at(12.0)
      before = lit.(rows)
      expect(before).to include(upper2: :on, lower3: :on)
      calls = side.calls.length
      model.input(:page2, :press)
      expect(mapper.title).to eq('DESIGN  FILTER 1/2 (bass)') # (nothing moves at the press)
      expect(lit.(rows)).to eq(upper1: :slow, upper2: :on)
      expect(mapper.role(:upper2)).to eq('FILTER 2')
      at(12.6) # (a poll meanwhile leaves the menu's lights)
      expect(lit.(rows)).to eq(upper1: :slow, upper2: :on)
      model.input(:upper2, :press)
      expect(mapper.title).to eq('DESIGN  FILTER 2/2 (bass)')
      model.input(:upper2, :release)
      model.input(:lower1, :press) # (PREV, outside the menu)
      model.input(:lower1, :release)
      expect(mapper.message).to eq('no page on lower row 1')
      model.input(:page2, :release)
      expect(mapper.title).to eq('DESIGN  FILTER 2/2 (bass)')
      expect(side.calls.drop(calls).map(&:first) & %i[run step]).to eq([])
      at(13.5)
      expect(lit.(rows)).to eq(lower3: :on, lower5: :on, lower6: :on) # (p9 and p10 are as saved)
    end

    it 'puts MOD\'s pages on the upper row and FX\'s on the lower under page key 4, and a tap goes through both' do
      side.define_singleton_method(:sections) { |_t| { mod: [binding(1)], fx: (2..12).map { |i| binding(i) } } }
      m = mapper
      m.page = 3
      at(11.0)
      model.input(:page4, :press)
      expect(lit.(rows)).to eq(upper1: :slow, lower1: :on, lower2: :on)
      model.input(:lower2, :press)
      model.input(:lower2, :release)
      model.input(:page4, :release)
      expect(m.title).to eq('DESIGN  FX 2/2 (bass)')
      expect(model.led_state(:page4)).to eq(:on)
      press(:page4)
      expect(m.title).to eq('DESIGN  MOD (bass)')
      press(:page4)
      expect(m.title).to eq('DESIGN  FX 1/2 (bass)')
    end

    it 'holds SAVE and COMPARE back while it is up, and a focus change puts the rows\' lights back' do
      mapper
      at(11.0)
      calls = side.calls.length
      model.input(:page2, :press)
      %i[lower7 lower3].each { |id| model.input(id, :press) }
      at(12.1)
      %i[lower7 lower3].each { |id| model.input(id, :release) }
      expect(side.calls.drop(calls).select { |c| c[0] == :run }).to eq([])
      mapper.focus = :perform
      expect(lit.(rows)).to eq({})
      model.input(:page2, :release)
      expect(mapper.focus.name).to eq(:perform)
      expect(mapper.page_index).to eq(0)
    end
  end

  it 'keeps SHIFT + lower 8 for motors in every focus; upper 8 is a column\'s REVERT in DESIGN, WATCH in a track focus' do
    mapper
    at(11.0)
    press(:lower8, shift: true)
    expect(mapper.message).to eq('motors off in DESIGN')
    expect(model.motors?).to eq(false)
    press(:lower8, shift: true)
    expect(model.motors?).to eq(true)
    press(:upper8)
    expect(side.calls.last).to eq([:run, 'revert :"bass/p8"'])
    expect(mapper).not_to be_watching
    mapper.focus = :mix
    press(:upper8)
    expect(mapper).to be_watching
    press(:lower8, shift: true)
    expect(mapper.message).to eq('motors off in MIX')
    press(:upper8, shift: true) # (as before)
    expect(mapper.message).to eq('motors on in MIX')
  end

  it 'reverts a column, lights the columns whose param differs from the definition, and runs the preset row' do
    side.diffs = { "bass/p2": [0.1, 0.4] }
    mapper
    at(11.0)
    expect(model.led_state(:upper2)).to eq(:on)
    expect(model.led_state(:upper1)).to eq(:off)
    press(:upper2)
    press(:lower1)
    press(:lower2)
    press(:lower4)
    press(:lower5)
    expect(side.calls.reject { |c| %i[preview commit level].include?(c[0]) }).to eq([
      [:run, 'revert :"bass/p2"'], [:step, :bass, -1], [:step, :bass, 1], [:audition, :bass], [:run, 'revert :bass'],
    ])
    expect(out).to include('surface: revert: 1 back to the definition', 'surface: bass plays :next_one')
  end

  it 'compares while 43 is held, and latches A/B on 46' do
    side.diffs = { "bass/p1": [0.1, 0.6] }
    mapper
    side.positions[:"bass/p1"] = 0.6
    press(:lower3) do
      expect(side.positions[:"bass/p1"]).to eq(0.1)
      expect(model.led_state(:lower3)).to eq(:on)
    end
    expect(side.positions[:"bass/p1"]).to eq(0.6)
    press(:lower6)
    expect(side.positions[:"bass/p1"]).to eq(0.1)
    expect(model.led_state(:lower6)).to eq(:fast)
    press(:lower6)
    expect(side.positions[:"bass/p1"]).to eq(0.6)
  end

  # (live knobs M1b: a 1 s hold of SAVE is WRITE, `update!`, on every
  # track; SHIFT still saves over the loaded preset)
  it 'writes on a 1 s hold of 47 (SHIFT: saves over the loaded preset), and shows a refusal' do
    side.diffs = { "bass/p1": [0.1, 0.6] }
    mapper
    model.input(:lower7, :press)
    at(10.6)
    expect(side.calls.count { |c| c[0] == :run }).to eq(0)
    at(11.05)
    model.input(:lower7, :release)
    expect(side.calls.last).to eq([:run, 'update! :bass'])
    expect(mapper.message).to eq('update! :bass: 1 parameters written into the definition')

    model.input(:user4, :press)
    model.input(:lower7, :press)
    at(12.1)
    expect(side.calls.last).to eq([:save, :bass, true])
    model.input(:lower7, :release)
    model.input(:user4, :release)

    side.refuse = 'save: track :bass plays its own patch, not a library instrument'
    model.input(:user4, :press)
    model.input(:lower7, :press)
    at(13.2)
    expect(mapper.message).to eq('save: track :bass plays its own patch, not a library instrument')
    expect(out.last).to eq('surface: save: track :bass plays its own patch, not a library instrument')
  end

  # (surface-friction-3, the maintainer's take: "kit tune is not a saved
  # param of kick's preset" nine times in his console, a REVERT press each,
  # and "every time I press COMPARE the repl scrolls")
  it "says a key's refusal on the console once per cause until something changes, on the pane at every press" do
    plain = Class.new(MapperSpec::Side) do
      def binding(i) = i == 1 ? MB::Sound::Surface::SessionSide::Binding.new(knob: :"bass/p1", label: 'kit tune', param: nil) : super
    end
    s = plain.new
    m = described_class.new(model, s, track: :bass, worker: false, clock: clock, out: ->(t) { out << t })
    m.page = 1
    tick = ->(t) { now[0] = t; model.tick(t); m.tick(t) } # (#at would make the example's other mapper)
    5.times { press(:upper1) } # (REVERT on column 1)
    5.times { press(:lower3) } # (COMPARE)
    expect(out).to eq(['surface: revert :"bass/p1": nothing to revert (it plays as defined)', 'surface: compare :bass: nothing to compare (it plays as defined)'])
    expect(m.message).to eq('compare :bass: nothing to compare (it plays as defined)') # (the pane says it at every press)
    press(:upper1)
    expect(m.message).to eq('revert :"bass/p1": nothing to revert (it plays as defined)')

    # (the same page gathered again, a poll, the 2/s regather: still said)
    s.changed = true
    tick.(10.0 + described_class::DIFF_POLL + 0.01)
    press(:upper1)
    expect(out.length).to eq(2)

    # (something changed: what differs from the definition)
    s.diffs = { "bass/p2": [0.1, 0.4] }
    tick.(10.0 + 2 * described_class::DIFF_POLL + 0.02)
    press(:upper1)
    press(:upper1)
    expect(out.length).to eq(3)

    # (another page and back: said once again)
    m.page = 0
    m.page = 1
    press(:upper1)
    press(:upper1)
    expect(out.length).to eq(4)
  end

  # (surface-friction-3: every focus key and hold of every default focus,
  # pressed again and again on a track where each refuses, says each
  # refusal on the console once; a key added later that says its refusal
  # at every press fails here)
  it 'says no refusal twice on the console for any key or hold of any focus pressed again and again' do
    refusing = Class.new(TracksMapperSpec::Side) do
      def binding(i) = MB::Sound::Surface::SessionSide::Binding.new(knob: :"bass/p#{i}", label: "p#{i}", param: nil)
      def step(_t, _by) = raise(ArgumentError, 'track :bass plays no library instrument to step from')
      def audition(_t) = raise(ArgumentError, 'track :bass plays no library instrument to audition')
      def save(_t, replace: false) = raise(ArgumentError, 'save: track :bass plays its own patch, not a library instrument')
    end
    s = refusing.new
    s.tracks = []
    s.scenes = []
    m = described_class.new(model, s, track: :bass, worker: false, clock: clock, out: ->(t) { out << t })
    tick = ->(x) { now[0] = x; model.tick(x); m.tick(x) } # (#at would make the example's other mapper)
    t = 11.0
    by_focus = {}
    MB::Sound::Surface::Mappings.defaults.each do |f|
      m.focus = f.name
      out.clear
      ids = (f.keys.keys + f.holds.keys + f.shift_keys.keys + f.shift_holds.keys + %i[upper1 upper3 lower1 lower5 page1]).uniq
      ids.each do |id|
        [false, true].each do |shift|
          next if id == :user4 || (shift && %i[user1 user2 user3].include?(id)) # (SHIFT itself; undo, redo, panic do something)

          3.times do
            model.input(:user4, :press) if shift
            model.input(id, :press)
            tick.(t += 1.1) # (past every hold time)
            model.input(id, :release)
            model.input(:user4, :release) if shift
            tick.(t += 0.1)
          end
        end
      end
      by_focus[f.name] = out.dup
    end
    # (within a focus: a focus change is a change, so it may be said again)
    expect(by_focus.transform_values { |l| l.tally.select { |_, c| c > 1 } }).to eq(design: {}, perform: {}, mix: {})
    expect(by_focus[:design]).to include('surface: track :bass plays no library instrument to step from', 'surface: revert :"bass/p1": nothing to revert (it plays as defined)')
    expect(by_focus[:perform]).to include('surface: no track on column 1', 'surface: no scene 1')
  end

  it 'dims the listening level on 48 and back' do
    mapper
    press(:lower8)
    expect(side.level).to be_within(1e-9).of(0.8 - 20 / 48.0)
    expect(model.led_state(:lower8)).to eq(:on)
    press(:lower8)
    expect(side.level).to eq(0.8)
    expect(model.led_state(:lower8)).to eq(:off)
  end

  it 'shows values the session changed by itself, but not one a control just moved' do
    mapper
    at(11.0)
    side.positions[:"bass/p5"] = 0.9
    at(11.2)
    expect(model.value(:encoder5)).to eq(0.9)
    model.input(:encoder6, :value, 0.3)
    side.positions[:"bass/p6"] = 0.5 # (the session has not caught up yet)
    at(11.5)
    expect(model.value(:encoder6)).to eq(0.3)
  end
  # (surface-hands-on-2, the maintainer: "Holding a key on the keyboard
  # caused the fader to jump suddenly to the new increment set by the
  # keyboard, at the key repeat rate"; before, every poll moved the motor:
  # 10 moves in the second of keys)
  it 'follows a knob the keyboard turns with a few motor moves when stepped, the ring at every poll, never its own echo as a hand, and never under a hand' do
    mapper.motor_follow = :stepped
    t = 11.0
    at(t)
    sent.clear
    pos = 0.3
    keys = lambda do |presses|
      presses.times do
        pos += 0.02
        side.positions[:"bass/p2"] = pos # (one key repeat: the inspector turns the knob)
        8.times do
          t += 1.0 / 240
          at(t)
          # (the motor's own travel reported back right after a move)
          model.input(:fader2, :value, sent.last[2]) if sent.last && sent.last[0] == :fader2 && model.counts[:guarded] < 50
        end
      end
    end
    keys.(30) # (one second of key repeat at 30 a second)
    fader = sent.select { |id, w, _| id == :fader2 && w == :value }
    ring = sent.select { |id, w, _| id == :encoder2 && w == :value }
    expect(fader.length).to be <= 5
    expect(ring.length).to be >= 9
    expect(side.calls.none? { |c| c[0] == :preview }).to eq(true) # (the echoes were no gesture)
    while t < 12.5
      t += 0.01
      at(t)
    end
    expect(sent.select { |id, w, _| id == :fader2 && w == :value }.last[2]).to be_within(1e-9).of(pos) # (the last value lands exactly)

    # (a hand on the fader: the keys move the ring, not the motor, until it has let go)
    model.input(:fader2, :value, 0.5)
    pos = 0.5
    side.positions[:"bass/p2"] = pos
    sent.clear
    hand = t
    keys.(10)
    expect(sent.select { |id, w, _| id == :fader2 && w == :value }).to eq([])
    while t < hand + MB::Sound::Surface::Model::HELD + 0.4
      t += 0.01
      at(t)
    end
    expect(sent.select { |id, w, _| id == :fader2 && w == :value }.last&.at(2)).to be_within(1e-9).of(pos)
  end

  # (surface-hands-on-2, the maintainer: "As an alternative to delaying
  # fader moves from keyboard, you could smooth the fader moves and send
  # updates once per buffer or at a fixed frame rate like 50Hz, so fader
  # movements are smoother")
  describe 'smooth motor follow' do
    def follow_run(rate: 50, seconds: 2.0)
      mapper.motor_follow = rate
      t = [now[0], 11.0].max
      until_t = t + seconds
      at(t)
      sent.clear
      yield(->(dt) { t += dt; at(t) }, -> { t }) if block_given?
      (t += 0.002; at(t)) while t < until_t
      sent.select { |id, w, _| id == :fader2 && w == :value }.map(&:last)
    end

    def travel(start, values) = ([start] + values).each_cons(2).sum { |a, b| (b - a).abs }

    it 'glides a knob the keyboard turns at its rate, lands exactly, and adds no travel to the direct move' do
      start = 0.3
      side.positions[:"bass/p2"] = start
      mapper
      at(10.5)
      pos = start
      f = follow_run do |step, _now|
        30.times do # (a second of key repeat, 30 a second, 0.02 a press)
          pos += 0.02
          side.positions[:"bass/p2"] = pos
          8.times { step.(1.0 / 240) }
        end
      end
      expect(f.last).to be_within(1e-12).of(pos) # (exact)
      per_second = f.length / 1.1
      expect(per_second).to be_between(35, 55) # (50 a second while it differs, then none)
      expect(travel(start, f)).to be_within(1e-9).of(pos - start) # (no added travel)
      expect(f.each_cons(2).all? { |a, b| b >= a }).to eq(true)

      # (a jump the session made by itself: glides, ~90 ms to within the grit, no travel added)
      sent.clear
      side.positions[:"bass/p2"] = 0.2
      g = follow_run(seconds: 1.0)
      expect(g.last).to eq(0.2)
      expect(g.length).to be_between(4, 12)
      expect(travel(pos, g)).to be_within(1e-9).of(pos - 0.2)
    end

    it 'sends at 25 a second when set so, and :stepped moves at most every 0.25 s' do
      side.positions[:"bass/p2"] = 0.2
      mapper
      at(10.5)
      side.positions[:"bass/p2"] = 0.9
      f25 = follow_run(rate: 25)
      expect(f25.last).to eq(0.9)
      expect(mapper.motor_rate).to eq(25.0)
      expect { mapper.motor_follow = :smoth }.to raise_error(ArgumentError, /:smooth, :stepped, or a rate/)
    end

    # (what the unit's input takes: each position an NRPN of four
    # controller messages, 12 bytes; BUDGET caps all faders together)
    it 'sends about 2400 bytes a second for one gliding fader at the default 200 a second and stays under 2500 for eight' do
      profile = MB::Sound::BControl::Profile.new
      bytes = []
      fb = nil
      clk = -> { now[0] }
      out = Object.new
      clock_now = now
      out.define_singleton_method(:write) { |m| bytes << [clock_now[0], m.length] }
      fb = MB::Sound::MIDI::Feedback.new(out, rates: profile.rates.merge(motor: MB::Sound::Surface::MotorFollower::RATE), clock: clk)
      m8 = MB::Sound::Surface::Model.new(profile.controls, shift: :user4, quiet: 0.5, guard: 0.25, clock: clk, sink: ->(c, w, v) { profile.transmit(fb, c, w, v) })
      follower = MB::Sound::Surface::MotorFollower.new(m8)
      rate = lambda do |ids|
        bytes.clear
        t = now[0]
        ids.each { |id| m8.set(id, 0.0, jump: true) }
        fb.flush
        bytes.clear
        t0 = t
        while t < t0 + 1.0 # (a target that keeps moving: a held key, a slow scene fade)
          t += 0.002
          now[0] = t
          ids.each { |id| follower.target(id, (t - t0) * 0.6) }
          follower.tick(t)
          fb.flush
        end
        bytes.sum(&:last)
      end
      one = rate.([:fader1])
      eight = rate.((1..8).map { |i| :"fader#{i}" })
      expect(one).to be_between(1900, 2450) # (measured 1992: 166 positions in the second; ticks under one position wait)
      expect(eight).to be_between(2200, 2500) # (BUDGET: 200 positions a second for all)
    end

    it 'lets a hand grabbing the fader mid-glide win at once, and follows nothing there while it holds' do
      side.positions[:"bass/p2"] = 0.1
      mapper
      at(10.5)
      side.positions[:"bass/p2"] = 0.9
      grabbed = nil
      f = follow_run(seconds: 2.5) do |step, now|
        10.times { step.(0.01) } # (gliding up: a 0.8 glide takes 8 steps of MAX_SPEED, ~0.2 s)
        # (his hand holding it where it was a few steps ago: behind the
        # glide's last move, which no motor travel explains; a step is at
        # most MAX_SPEED / 50 = 0.1, so 0.15 back is outside it by more
        # than Model::TRACK)
        grabbed = model.value(:fader2) - 0.15
        model.input(:fader2, :value, grabbed)
        expect(model.counts[:guard_hands]).to eq(1)
        expect(side.calls.last).to eq([:preview, :"bass/p2", grabbed.round(3)]) # (a move: the hand's value turns the knob)
        n = sent.length
        step.(0.3)
        expect(sent.length).to eq(n) # (nothing to the held fader)
        now.()
      end
      expect(f.last).to eq(grabbed) # (the knob is where the hand put it; nothing more was sent)
    end
  end

  # (surface-hands-on-2: a ring kind that raised after the faders moved left
  # the rings and the diff lights of the page before)
  it 'sends nothing of a page whose refresh fails, says why once, and shows the page whole once it works' do
    kinds = []
    m = described_class.new(model, side, track: :bass, worker: false, clock: clock, out: ->(t) { out << t }, rings_out: ->(k, _r, _a) { kinds << k })
    m.page = 1
    at(11.0)
    sent.clear
    kinds.clear
    broken = true
    side.define_singleton_method(:ring_kind) { |k, filter: nil| broken ? raise(NoMethodError, 'a ring kind that fails') : :generic }
    m.page = 0
    expect(sent).to eq([])
    expect(kinds).to eq([])
    expect(out.last).to eq('surface: NoMethodError: a ring kind that fails')
    broken = false
    m.page = 0
    expect(sent.map(&:first)).to include(:fader2, :page1) # (the page whole: its faders and its light)
    expect(kinds.length).to eq(1)
  end

  # (surface-hands-on-2, the maintainer's notes: "The fader #2 moved under my
  # hand ..." and "Fader 3 just moved under my hand as well".  Every path that
  # puts a value on a fader, while a hand moves fader 2 with pauses past the
  # unit's dead time: none moves it until the hand has been still HELD, and
  # then only by more than the grit.)
  HELD_PATHS = {
    page: ->(m, _side, _model) { m.page = 0; m.page = 1 },
    regather: ->(_m, side, _model) { side.changed = true }, # (a bind's rebuild landed)
    read_back: ->(_m, side, _model) { side.positions[:"bass/p2"] = 0.9 }, # (a console turn, an undo)
    revert: ->(_m, _side, model) { model.input(:upper2, :press); model.input(:upper2, :release) },
    preset_step: ->(_m, _side, model) { model.input(:lower2, :press); model.input(:lower2, :release) },
    compare: ->(_m, _side, model) { model.input(:lower3, :press) },
    follow: ->(_m, _side, model) { model.input(:encoder2, :value, 0.9) },
    resync: ->(_m, _side, model) { model.resync },
    focus: ->(m, _side, _model) { m.focus = :mix; m.focus = :design },
    watch: ->(m, side, model) { m.focus = :perform; model.input(:upper8, :press); model.input(:upper8, :release); side.heard[:bass] = 0.1 },
  }.freeze

  HELD_PATHS.each do |name, path|
    it "never moves a fader a hand is on: #{name}" do
      side = TracksMapperSpec::Side.new
      m = described_class.new(model, side, track: :bass, worker: false, clock: clock, out: ->(t) { out << t })
      m.page = 1
      at(11.0)
      sent.clear
      hand = 0.2
      t = 11.0
      # (his gestures: moves every 20-60 ms, pauses up to 0.58 s)
      [0.02, 0.04, 0.5, 0.03, 0.55, 0.02, 0.3, 0.04].each_with_index do |dt, i|
        t += dt
        at(t)
        hand += 0.01
        model.input(:fader2, :value, hand)
        path.(m, side, model) if i == 2
      end
      last = t
      while t < last + MB::Sound::Surface::Model::HELD - 0.02
        t += 0.01
        at(t)
      end
      expect(sent.select { |id, w, _| id == :fader2 && w == :value }).to eq([]), "#{name}: a motor move under the hand"
    end
  end

  # (surface-friction-3, the maintainer at the unit: "these track rebuild
  # knobs are engaging the fader motors when they land".  A build knob's
  # gesture lands as one plain turn of the value its line prints, rounded
  # (0.3996 where the hand left the fader at 0.39963); at the launch point
  # the rebuild re-gathered the page and the refresh sent every such fader
  # again, a motor move of under one step.  Every path that puts the same
  # params back, with the session holding the hands' values rounded: no
  # motor moves.)
  STILL_PATHS = {
    regather: ->(_m, side) { side.changed = true }, # (a rebuild landed)
    same_page: ->(m, _side) { m.page = 1 },
    polls: ->(_m, _side) {},
    refusal: ->(m, _side) { m.send(:refuse, :key, 'nothing to do') },
  }.freeze

  STILL_PATHS.each do |name, path|
    it "sends no fader the unit already shows where the session's value is: #{name}" do
      side = MapperSpec::Side.new
      m = described_class.new(model, side, track: :bass, worker: false, clock: clock, out: ->(t) { out << t })
      m.page = 1
      tick = ->(x) { now[0] = x; model.tick(x); m.tick(x) } # (#at would make the example's other mapper)
      t = 11.0
      tick.(t)
      # (14-bit fader values a hand left, held by the knobs as their turn
      # lines print them)
      { 1 => 6547, 2 => 8547, 3 => 1234 }.each do |n, raw|
        model.input(:"fader#{n}", :value, raw / 16_383.0)
        side.positions[:"bass/p#{n}"] = (raw / 16_383.0).round(4)
      end
      (t += 0.01; tick.(t)) while t < 11.0 + MB::Sound::Surface::Model::HELD + described_class::SETTLE + 0.2
      sent.clear
      path.(m, side)
      (t += 0.01; tick.(t)) while t < 16.0
      expect(sent.select { |id, w, _| id.to_s.start_with?('fader') && w == :value }).to eq([]), "#{name}: a motor move for no move: #{sent.inspect}"
    end
  end
end

RSpec.describe(MB::Sound::Surface::Mapper, 'free pages') do
  it 'puts a free page\'s knobs on its controls, column 8 too on an eight page' do
    now = [5.0]
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
    side = MapperSpec::Side.new
    focuses = MB::Sound::Surface::Mappings.build do
      focus :organ do
        page :drawbars, eight: true do
          fader 1, :"organ/sixteen"
          fader 8, :"organ/one"
          encoder 2, :"organ/drive"
        end
      end
    end
    m = MB::Sound::Surface::Mapper.new(model, side, focuses: focuses, track: :organ, worker: false, clock: -> { now[0] })
    expect(m.columns.values_at(0, 1, 7)).to eq([[1, 'sixteen', nil], [2, nil, 'drive'], [8, 'one', nil]])
    now[0] = 6.0
    model.input(:fader8, :value, 0.4)
    expect(side.calls.last).to eq([:preview, :"organ/one", 0.4]) # (column 8 is the page's, not the listening level)
  end
end

RSpec.describe(MB::Sound::Surface::Mapper, 'live moves') do
  it 'moves a knob at most about 50 times a second, the latest value each time, and the last always lands' do
    now = [10.0]
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, guard: 0, clock: -> { now[0] })
    side = MapperSpec::Side.new
    m = MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: -> { now[0] })
    m.page = 1
    now[0] = 11.0
    20.times do |i| # (an encoder reporting every 2 ms)
      now[0] = 11.0 + i * 0.002
      model.input(:encoder2, :value, 0.3 + i * 0.01, time: now[0])
      m.tick(now[0])
    end
    previews = side.calls.select { |c| c[0] == :preview && c[1] == :"bass/p2" }
    expect(previews.length).to eq(2) # (at 11.000 and 11.020: 40 ms of moves)
    m.tick(11.06)
    expect(side.calls.select { |c| c[0] == :preview }.last).to eq([:preview, :"bass/p2", 0.49]) # (the last value)
    m.tick(11.7)
    expect(side.calls.last).to eq([:commit, :"bass/p2"])
  end
end

RSpec.describe(MB::Sound::Surface::Mapper, 'relative controls') do
  it "turns steps into moves by the control's step size, bursts and all, from where the param is" do
    now = [10.0]
    ctl = MB::Sound::Surface::Control.new(id: :encoder1, role: :encoder, index: 1, kind: :encoder, bits: 7, relative: true)
    others = MB::Sound::BControl::Profile.new.controls.reject { |c| c.id == :encoder1 }
    model = MB::Sound::Surface::Model.new([ctl, *others], shift: :user4, guard: 0, quiet: 0.05, clock: -> { now[0] })
    side = MapperSpec::Side.new
    m = MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: -> { now[0] })
    m.page = 1
    side.positions[:"bass/p1"] = 0.5
    # (one step, a burst of three, a burst of twelve back: the factory
    # transmit interval's bursts)
    [1, 3, -12].each_with_index do |n, i|
      now[0] = 11.0 + i * 0.05
      model.input(:encoder1, :step, n, time: now[0])
      m.tick(now[0])
    end
    previews = side.calls.select { |c| c[0] == :preview }.map(&:last)
    expect(previews).to eq([(0.5 + 1 / 127.0).round(3), (0.5 + 4 / 127.0).round(3), (0.5 - 8 / 127.0).round(3)])
    m.tick(12.0)
    expect(side.calls.last).to eq([:commit, :"bass/p1"])
    # (a new gesture starts from the param's own position)
    side.positions[:"bass/p1"] = 0.0
    now[0] = 13.0
    model.input(:encoder1, :step, -2, time: now[0]) # (clamped at the bottom)
    m.tick(now[0])
    expect(side.calls.select { |c| c[0] == :preview }.last).to eq([:preview, :"bass/p1", 0.0])
  end

  # (surface-entries-1: a stepped Param, the 19 musical lengths live-params-1
  # gives a tempo length, one value an encoder click)
  it 'steps a param of choices one value a click, bursts too, clamped at the ends' do
    now = [10.0]
    ctl = MB::Sound::Surface::Control.new(id: :encoder1, role: :encoder, index: 1, kind: :encoder, bits: 7, relative: true)
    others = MB::Sound::BControl::Profile.new.controls.reject { |c| c.id == :encoder1 }
    model = MB::Sound::Surface::Model.new([ctl, *others], shift: :user4, guard: 0, quiet: 0.05, clock: -> { now[0] })
    lengths = MB::Sound::Param.musical_lengths
    param = MB::Sound::Param.new(name: :time, range: lengths, default: lengths[9])
    side = MapperSpec::Side.new
    b = MB::Sound::Surface::SessionSide::Binding.new(knob: :"bass/time", label: 'time', param: nil, default: param)
    side.define_singleton_method(:sections) { |_t| { filter: [b] } }
    m = MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: -> { now[0] })
    m.page = 1
    side.positions[:"bass/time"] = param.position(lengths[9])
    [1, 3, -20].each_with_index do |n, i|
      now[0] = 11.0 + i * 0.05
      model.input(:encoder1, :step, n, time: now[0])
      m.tick(now[0])
    end
    previews = side.calls.select { |c| c[0] == :preview }.map(&:last)
    steps = previews.map { |pos| param.value(pos) }
    expect(steps.map(&:to_s)).to eq([lengths[10], lengths[13], lengths[0]].map(&:to_s)) # (one length a click; the burst of 20 stops at n64)
  end
end

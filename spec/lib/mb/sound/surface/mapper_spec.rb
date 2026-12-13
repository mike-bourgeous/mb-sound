# The DESIGN mapping at work (surface-2) on a virtual clock, with a stand-in
# for the session side (the real one: session_side_spec.rb).
module MapperSpec
  # Records what the mapper asks of the session.
  class Side
    attr_reader :calls, :positions
    attr_accessor :diffs, :refuse, :level

    def initialize(params = 10)
      @params = params
      @calls = []
      @positions = Hash.new(0.5)
      @diffs = {}
      @level = 0.8
      @refuse = nil
    end

    def inspected_track = nil
    def binding(i) = MB::Sound::Surface::SessionSide::Binding.new(knob: :"bass/p#{i}", label: "p#{i}", param: :"p#{i}")
    def sections(_t) = { source: [binding(1)], filter: (1..@params).map { |i| binding(i) } }
    def position(k) = k == :phones ? nil : @positions[k]
    def preview(k, v) = (@calls << [:preview, k, v.round(3)]; @positions[k] = v)
    def commit(k) = (@calls << [:commit, k]; "turn #{k.inspect}")
    def level_position = @level

    def level_position=(v)
      @calls << [:level, v.round(3)]
      @level = v
    end

    def diff(_t) = @diffs
    def revert(t, *p) = @calls << [:revert, t, *p]
    def step(t, by) = (@calls << [:step, t, by]; Data.define(:name).new(name: :next_one))
    def audition(t) = @calls << [:audition, t]
    def saved_values(_t) = { :"bass/p1" => 0.1 }
    def values(names) = names.to_h { |n| [n, @positions[n]] }
    def restore(v) = v.each { |k, x| @calls << [:restore, k, x]; @positions[k] = x }

    def save(t, replace: false)
      raise ArgumentError, @refuse if @refuse

      @calls << [:save, t, replace]
      "/user/#{t}_v2.rb"
    end
  end
end

RSpec.describe(MB::Sound::Surface::Mapper) do
  let(:now) { [10.0] }
  let(:clock) { -> { now[0] } }
  let(:profile) { MB::Sound::BControl::Profile.new }
  let(:sent) { [] }
  let(:model) { MB::Sound::Surface::Model.new(profile.controls, shift: :user4, quiet: 0.5, guard: 0.25, clock: clock, sink: ->(c, w, v) { sent << [c.id, w, v] }) }
  let(:side) { MapperSpec::Side.new }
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

  it 'puts a section page on the columns, fader coarse and encoder fine on one param, the master on column 8' do
    expect(mapper.title).to eq('DESIGN  FILTER columns (bass)')
    expect(mapper.columns.first(3)).to eq([[1, 'p1', 'p1'], [2, 'p2', 'p2'], [3, 'p3', 'p3']])
    expect(mapper.columns.last).to eq([8, nil, nil])
    expect(model.value(:fader8)).to eq(0.8) # (the listening level)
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

    model.input(:fader8, :value, 0.5)
    expect(side.calls.last).to eq([:level, 0.5])
  end

  it 'moves a fader to its encoder once the encoder is still, never while a hand was just on the fader' do
    mapper
    at(11.0)
    sent.clear
    model.input(:encoder3, :value, 0.7)
    at(11.1)
    expect(sent.select { |id, _, _| id == :fader3 }).to eq([])
    at(11.4)
    expect(sent.select { |id, _, _| id == :fader3 }).to eq([[:fader3, :value, 0.7]])

    model.input(:fader4, :value, 0.2)
    at(12.5)
    model.input(:encoder4, :value, 0.9)
    at(13.0) # (the fader moved 0.5 s ago: a hand may rest on it)
    expect(sent.select { |id, _, _| id == :fader4 }).to eq([])
  end

  it 'opens a page wide on its key pressed again, then columns again; a page that fits says so' do
    mapper
    at(11.0)
    press(:page2)
    expect(mapper.view).to eq(:wide)
    expect(mapper.columns.first(3)).to eq([[1, 'p1', 'p8'], [2, 'p2', 'p9'], [3, 'p3', 'p10']])
    expect(mapper.columns[3]).to eq([4, 'p4', nil])
    expect(model.led_state(:page2)).to eq(:slow)
    press(:page2)
    expect(mapper.view).to eq(:columns)
    press(:page1)
    expect(mapper.title).to eq('DESIGN  SOURCE fits (bass)')
    press(:page1)
    expect(mapper.message).to eq('SOURCE fits (1 params)')
  end

  it 'reverts a column, lights the columns whose param differs from saved, and runs the preset row' do
    side.diffs = { p2: [0.1, 0.4] }
    mapper
    at(11.0)
    expect(model.led_state(:upper2)).to eq(:on)
    expect(model.led_state(:upper1)).to eq(:off)
    press(:upper2)
    press(:lower1)
    press(:lower2)
    press(:lower4)
    press(:lower5)
    expect(side.calls.reject { |c| %i[preview commit restore level].include?(c[0]) }).to eq([
      [:revert, :bass, :p2], [:step, :bass, -1], [:step, :bass, 1], [:audition, :bass], [:revert, :bass],
    ])
    expect(out).to include('surface: p2 back to the saved value', 'surface: bass plays :next_one')
  end

  it 'compares while 43 is held, and latches A/B on 46' do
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

  it 'saves on a 1 s hold of 47 (SHIFT: over the loaded preset), and shows a refusal' do
    mapper
    model.input(:lower7, :press)
    at(10.6)
    expect(side.calls.count { |c| c[0] == :save }).to eq(0)
    at(11.05)
    model.input(:lower7, :release)
    expect(side.calls.last).to eq([:save, :bass, false])
    expect(mapper.message).to eq('saved bass\'s sound: /user/bass_v2.rb')

    model.input(:user4, :press)
    model.input(:lower7, :press)
    at(12.1)
    expect(side.calls.last).to eq([:save, :bass, true])
    model.input(:lower7, :release)
    model.input(:user4, :release)

    side.refuse = 'save: track :bass plays its own patch, not a library instrument'
    model.input(:lower7, :press)
    at(13.2)
    expect(mapper.message).to eq('save: track :bass plays its own patch, not a library instrument')
    expect(out.last).to eq('surface: save: track :bass plays its own patch, not a library instrument')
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

require_relative '../../../../support/surface_side'

# PERFORM and MIX/CUE, and the frame's keys in every focus (surface-3), on a
# virtual clock with a stand-in session.

RSpec.describe(MB::Sound::Surface::Mapper, 'track focuses') do
  let(:now) { [10.0] }
  let(:clock) { -> { now[0] } }
  let(:model) { MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, quiet: 0.5, guard: 0.25, clock: clock) }
  let(:side) { TracksMapperSpec::Side.new }
  let(:mapper) do
    m = described_class.new(model, side, track: :bass, worker: false, clock: clock)
    m.focus = :perform
    m
  end

  before { mapper }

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

  it 'puts the bank\'s tracks on the columns: faders their levels, encoders the page\'s, and banks on SHIFT + page keys' do
    expect(mapper.title).to start_with('PERFORM  MACRO_A  bank 1')
    expect(mapper.columns.first(2)).to eq([[1, 'drums', 'drums'], [2, 'bass', 'bass']])
    expect(mapper.bindings[:encoders][1].knob).to eq(:"drums/m0")
    press(:page4)
    expect(mapper.bindings[:encoders][2].knob).to eq(:"bass/pan")
    press(:page2, shift: true)
    expect(mapper.columns.first).to eq([1, 'perc', 'perc']) # (bank 2: track 8)
    expect(mapper.columns[1]).to eq([2, nil, nil])
    at(11.0)
    model.input(:fader1, :value, 0.4)
    expect(side.calls.last).to eq([:preview, :"perc/level", 0.4])
    expect(model.value(:encoder1)).not_to eq(0.4) # (the encoder is another param here: it does not follow)
    at(11.7)
    expect(side.calls.last).to eq([:commit, :"perc/level"]) # (one `level` line)
  end

  it 'cycles the focuses on the focus keys with their light code, goes home with both held, undoes and redoes with SHIFT' do
    expect([model.led_state(:user1), model.led_state(:user2)]).to eq(%i[off on]) # (PERFORM)
    press(:user2)
    expect(mapper.focus.name).to eq(:mix)
    expect([model.led_state(:user1), model.led_state(:user2)]).to eq(%i[on on])
    press(:user2)
    expect(mapper.focus.name).to eq(:design)
    expect([model.led_state(:user1), model.led_state(:user2)]).to eq(%i[on off])
    model.input(:user1, :press) # (DESIGN -> MIX)
    model.input(:user2, :press) # (both held)
    at(10.6)
    expect(mapper.focus.name).to eq(:perform)
    model.input(:user1, :release)
    model.input(:user2, :release)
    press(:user1, shift: true)
    press(:user2, shift: true)
    expect(side.lines).to eq(%w[undo redo!])
  end

  it 'plays, pauses, and unpauses on PLAY (SHIFT: panic), lighting it' do
    press(:user3)
    side.state = :playing
    press(:user3)
    side.state = :paused
    press(:user3)
    press(:user3, shift: true)
    expect(side.lines).to eq(%w[start pause unpause panic])
    at(11.0)
    expect(model.led_state(:user3)).to eq(:slow)
  end

  it 'selects, cues, and launches on the upper row, mutes and solos on the lower, scenes with SHIFT' do
    press(:upper2)
    expect(mapper.selected).to eq(:bass)
    model.input(:upper3, :press)
    at(10.6)
    model.input(:upper3, :release)
    expect(side.lines.last).to eq('cue :keys')
    side.cued << :keys
    model.input(:upper3, :press)
    at(11.2)
    model.input(:upper3, :release)
    expect(side.lines.last).to eq('launch :keys')
    press(:lower1)
    side.muted << :drums
    press(:lower1)
    press(:lower2, shift: true)
    press(:upper2, shift: true)
    expect(side.lines.last(4)).to eq(['mute :drums', 'unmute :drums', 'solo :bass', 'go :verse'])
    at(12.0)
    expect(model.led_state(:upper3)).to eq(:slow) # (cued)
    expect(mapper.selected).to eq(:keys) # (its press selected it before the hold cued it)
    expect(model.led_state(:upper2)).to eq(:off)
    expect(model.led_state(:lower1)).to eq(:on) # (muted)
  end

  it 'watches on 40: faders show what is heard, a real move latches a column, a light touch does not' do
    side.heard[:drums] = 0.3
    press(:upper8)
    expect(mapper.watching?).to eq(true)
    expect(model.led_state(:upper8)).to eq(:on)
    at(11.0)
    expect(model.value(:fader1)).to eq(0.3)
    model.input(:fader1, :value, 0.302) # (stiction: a touch that barely moves it)
    expect(side.calls.count { |c| c[0] == :preview }).to eq(0)
    model.input(:fader1, :value, 0.32)
    expect(side.calls.last).to eq([:preview, :"drums/level", 0.32])
    expect(mapper.message).to start_with('drums latched out of watch')
    side.heard[:drums] = 0.6
    at(11.2)
    expect(model.value(:fader1)).to eq(0.32) # (latched: not driven)
    press(:push1, shift: true)
    at(14.0)
    expect(model.value(:fader1)).to eq(0.6)
    press(:upper8, shift: true)
    expect(model.motors?).to eq(false)
    expect(model.led_state(:user4)).to eq(:slow)
  end

  it 'sets the tempo on SHIFT + encoder 8 by its change, and taps it on SHIFT + its push' do
    model.input(:user4, :press)
    model.input(:encoder8, :value, model.value(:encoder8) + 510 / 16_383.0)
    expect(mapper.message).to eq('tempo 121.0 BPM (lands when the encoder stops)')
    at(11.0)
    expect(side.lines.last).to eq('bpm 121.0')
    4.times { |i| now[0] = 12.0 + i * 0.5; model.input(:push8, :press, time: now[0]); model.input(:push8, :release) }
    model.input(:user4, :release)
    expect(side.lines.last).to eq('bpm 120.0')
  end

  it 'puts the cue mix, the preview gain, and the master gain on encoder 8 in MIX' do
    mapper.focus = :mix
    press(:page2)
    at(11.0)
    model.input(:encoder8, :value, 0.25)
    expect(side.calls.last).to eq([:preview, :cue_mix, 0.25])
    # (the gains by as much as it turns, never to where it stands: it showed
    # the cue mix's 0.25 a moment ago)
    press(:page3)
    model.input(:encoder8, :value, 0.26)
    expect(side.calls.last).to eq([:preview_gain, 0.76])
    expect(mapper.master_encoder_name).to eq('preview gain')
    side.preview_at = 0.1 # (typed in the console)
    at(11.1)
    model.input(:encoder8, :value, 0.27)
    expect(side.calls.last).to eq([:preview_gain, 0.11])
    [12.0, 13.0].each { |t| at(t) }
    expect(model.value(:encoder8)).to be_within(1e-3).of(0.11) # (and its ring follows)
    count = side.calls.length
    model.input(:encoder8, :value, 0.0)
    model.input(:encoder8, :value, 0.0)
    expect(side.calls.last).to eq([:preview_gain, 0.0])
    expect(side.calls.length).to be <= count + 1
    at(14.0)
    press(:page4)
    [15.0, 16.0].each { |t| at(t) }
    expect(model.value(:encoder8)).to be_within(1e-3).of(0.8)
    model.input(:encoder8, :value, 0.9)
    expect(side.calls.last).to eq([:master_gain, 0.9])
    press(:upper2)
    expect(side.lines.last).to eq('cue :bass')
  end
end

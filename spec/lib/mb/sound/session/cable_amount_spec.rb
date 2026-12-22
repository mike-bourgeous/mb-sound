# A cable's amount is the one its line gives, whatever an earlier cable of
# the same name left behind: its amount knob outlives it, so `wire`,
# `unwire`, and `wire` with another amount played the first one.
RSpec.describe('the amount a live cable is wired with', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  path = :"lead/lp4/cutoff"
  amount = :"#{path}/velocity.amount"

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # [the Session, its blocks] of a short riff with +at+ { block index =>
  # proc run at the console }.
  def play(at, count: 420)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    run(s) {
      track(:lead, events([0r, 1/8r, 45, 0.3], [1/4r, 1/8r, 52, 0.9], length: 1/2r).loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(600) * v.amp_env(0.01, 0.1, 0.6, 0.05) * 0.3 } }
      bg :lead
    }
    out = count.times.map { |i|
      at[i]&.then { |op| run(s, &op) }
      s.process_buffer[0].dup
    }
    [s, out]
  end

  def value(s, name) = s.knob_named(name).latest_value

  it 'is the new one after an unwire, in every voice' do
    again = ->(first, second) { play({ 20 => proc { wire path, :velocity, first }, 60 => proc { unwire :"#{path}/velocity" }, 200 => proc { wire path, :velocity, second } }) }
    s, got = again.(0.5.oct, 1.5.oct)
    expect(value(s, amount)).to be_within(1e-9).of(1.5)
    far = ->(b) { got.zip(b).last(200).map { |x, y| (x - y).abs.max }.max }
    expect(far.(again.(1.5.oct, 1.5.oct)[1])).to be < 1e-6
    expect(far.(again.(0.5.oct, 0.5.oct)[1])).to be > 1e-3
  end

  it 'is the new one in the line of the unwire, at a later bar, in another unit, and after a turn' do
    s, = play({ 20 => proc { wire path, :velocity, 0.5.oct }, 60 => proc { unwire :"#{path}/velocity"; wire path, :velocity, 1.oct } }, count: 80)
    expect(value(s, amount)).to be_within(1e-9).of(1)
    run(s) { turn amount, 0.25 }
    3.times { s.process_buffer }
    run(s) { unwire :"#{path}/velocity" }
    run(s) { at_bar(2) { wire path, :velocity, 300.hz } }
    3.times { s.process_buffer }
    expect(s.knob_named(path).cables).to be_empty
    400.times { s.process_buffer }
    expect(s.knob_named(path).cables.length).to eq(1)
    expect(value(s, amount)).to be_within(1e-9).of(300)
  end

  it 'comes back as it was with undo and redo!' do
    s, = play({ 20 => proc { wire path, :velocity, 0.5.oct }, 30 => proc { unwire :"#{path}/velocity" }, 40 => proc { wire path, :velocity, 1.oct } }, count: 60)
    step = ->(&op) { run(s, &op); 3.times { s.process_buffer }; [s.knob_named(path).cables.length, value(s, amount).round(9)] }
    expect(step.() { undo }).to eq([0, 0.5])
    expect(step.() { undo }).to eq([1, 0.5])
    expect(step.() { redo! }).to eq([0, 0.5])
    expect(step.() { redo! }).to eq([1, 1.0])
  end

  it 'is the new one for a cable every voice shares' do
    lfo = :"#{path}/lfo.amount"
    s, = play({ 20 => proc { wire path, 2.hz.lfo, 0.5.oct }, 30 => proc { unwire :"#{path}/lfo" }, 40 => proc { wire path, 3.hz.lfo, 1.oct } }, count: 60)
    expect(value(s, lfo)).to be_within(1e-9).of(1)
    run(s) { undo }
    3.times { s.process_buffer }
    expect(value(s, lfo)).to be_within(1e-9).of(0.5)
  end
end

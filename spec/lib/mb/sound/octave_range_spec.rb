# An LFO over a range in octaves (`lfo.at(0.oct..6.oct)`): the maintainer,
# 2026-12-24, typed `turn :'bass/env', 1.bar.lfo.at(0.oct..6.oct)` for a knob
# in octaves, and #at refused it, speaking of semitones.
RSpec.describe('at with a range in octaves', :aggregate_failures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false) }

  after {
    session.close
    MB::Sound.rewind
  }

  def lfo = 4.hz.lfo
  def render(node) = Array.new(4) { node.sample(4000).dup }.reduce(:concatenate)

  it 'gives octaves, the samples of the same plain numbers, and prints as written' do
    node = lfo.at(1.oct..6.oct)
    expect(node.octave_range?).to eq(true)
    expect(node.to_ruby).to include('.at(1.oct..6.oct)')
    expect(render(node)).to eq(render(lfo.at(1..6)))
    expect(render(eval(lfo.at(1.oct..6.oct).to_ruby))).to eq(render(lfo.at(1..6))) # rubocop:disable Security/Eval
    env = MB::Sound.adsr(0.1, 0.1, 0.5, 0.1)
    expect(env.at(0.oct..2.oct).octave_range?).to eq(true)
    expect(render(env.at(0.oct..2.oct))).to eq(render(MB::Sound.adsr(0.1, 0.1, 0.5, 0.1).at(0..2)))

    # (given a plain range after, it is plain)
    expect(lfo.at(1.oct..6.oct).at(0..1).octave_range?).to eq(false)
    expect { lfo.at(1.oct..6.st) }.to raise_error(ArgumentError, /not Intervals/)
  end

  # (the review: a cutoff took it as 0..2 Hz, silence)
  it 'is refused by anything but a knob' do
    [-> { 220.hz.saw.lp4(lfo.at(0.oct..2.oct)) }, -> { 220.hz.saw.unison(3, detune: lfo.at(0.oct..2.oct)) },
     -> { 220.hz.saw.pitch_shift(lfo.at(0.oct..2.oct)) }, -> { 220.hz.transpose(lfo.at(0.oct..2.oct)) },
     -> { lfo.at(0.oct..2.oct) * 1.0 }, -> { 220.hz.saw.lp4(MB::Sound.adsr(0.1, 0.1, 0.5, 0.1).at(0.oct..2.oct)) }].each_with_index do |build, i|
      expect(&build).to raise_error(ArgumentError, /signal in octaves .* knob in octaves/), "build #{i}"
    end
  end

  it "turns a knob in octaves, one in semitones by 12 times that, and no other" do
    MB::Sound::Session.with_context(session: session) do
      depth = session.knob(:depth, 2.0, range: 0..6, unit: 'oct')
      tune = session.knob(:tune, 0.0, range: -24..24, unit: 'st')
      cut = session.knob(:cut, 800.hz, range: 100.hz..8000.hz)
      plain = session.knob(:amount, 0.5, range: 0..6)

      session.turn(:depth, lfo.at(0.oct..6.oct))
      session.turn(:tune, lfo.at(0.oct..1.oct))
      seen = Array.new(30) { session.process_buffer; [depth.value, tune.value] }.transpose
      expect(seen[0].minmax).to match([be_within(0.3).of(0), be_within(0.3).of(6)])
      expect(seen[1].minmax).to match([be_within(0.6).of(0), be_within(0.6).of(12)])

      [[:cut, cut, 'Hz'], [:amount, plain, 'plain numbers']].each do |name, k, unit|
        before = k.value
        expect { session.turn(name, lfo.at(0.oct..1.oct)) }.to raise_error(MB::Sound::Param::Error, /is in octaves .* holds #{unit}; .*nothing was changed/)
        session.process_buffer
        expect(k.value).to eq(before)
      end
    end
  end

  it 'turns the octave knobs of a library bass, as he typed it' do
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.track :bass, MB::Sound::L.inst.house_bass
      MB::Sound.bg :bass, MB::Sound.seq(MB::Sound::C2).n4.loop
      4.times { session.process_buffer }
      MB::Sound.turn :'bass/env', 1.bar.lfo.at(0.oct..6.oct)
      k = session.knob(:'bass/env')
      seen = Array.new(250) { session.process_buffer; k.value }
      expect(seen.max - seen.min).to be > 4
    end
  end
end

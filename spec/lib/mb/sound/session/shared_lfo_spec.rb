# An LFO made outside a synth's voices, on a track: its `at(lo..hi)` moved
# out to the first voice's cable (Tone#range_cable!), and the voices after it
# read it at -1..1.
RSpec.describe('an LFO that a track\'s voices share', :aggregate_failures) do
  after do
    MB::Sound::Session::Containers.every_track = true
    MB::Sound::Plan.enabled = true
    MB::Sound.rewind
  end

  # The left channel of +patch+ on a track, with cells or as a script's.
  def render(patch, cells:, planned: true)
    MB::Sound::Session::Containers.every_track = cells
    MB::Sound::Plan.enabled = planned
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
    riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, riff, &patch); MB::Sound.bg(:x, riff) }
    60.times { s.process_buffer }
    Numo::DFloat.cast(out.captured[0])
  ensure
    s&.close
  end

  { 'lp4' => [->(v, l) { v.hz.saw.lp4(l) }, 400..1200], 'its resonance' => [->(v, l) { v.hz.saw.lp4(900, resonance: l) }, 0.2..0.9] }.each do |what, (f, range)|
    [false, *(true if what == 'lp4')].each do |after|
      it "has its range in every voice (#{what}#{', and an effect behind them' if after})" do
        patch = ->(c) {
          l = 2.hz.lfo.at(range)
          x = MB::Sound.synth(c, voices: 3) { |v| f.(v, l) * v.amp_env(0.001, 0.05, 1, 0.001) }
          after ? x.lp4(l) : x
        }
        script = render(patch, cells: false)
        expect(script.abs.max).to be > 0.01
        [true, false].each { |planned| expect((render(patch, cells: true, planned: planned) - script).abs.max).to be < 1e-3 }
      end
    end
  end

  voices = ->(c, n = 3, &f) { MB::Sound.synth(c, voices: n) { |v| v.hz.saw.lp4(f.()) * v.amp_env(0.001, 0.05, 1, 0.001) } }
  lfo = -> { 2.hz.lfo.at(400..1200) }

  it 'has its range in every voice that writes it' do
    patch = ->(c) { l = 2.hz.lfo; voices.(c) { l.at(400..1200) } }
    expect((render(patch, cells: true) - render(patch, cells: false)).abs.max).to be < 1e-3
  end

  # (it is still a Tone: the last #at and #gain win for every reader, as in a script)
  { 'another range' => ->(l) { l.at(0.2..0.9) }, 'a gain, then a range' => ->(l) { l.gain(0.5).at(0.2..0.9) }, 'two ranges' => ->(l) { l.at(100..200).at(0.2..0.9) },
    'a wave' => ->(l) { l.at(0..1).square }, 'a range, then a gain' => ->(l) { l.at(0.2..0.9).gain(0.5) }, 'a gain node' => ->(l) { l.at(3.hz.lfo.at(0.0001..0.001)) } }.each do |what, reader|
    it "plays as a script does with #{what} given after the voices" do
      patch = ->(c) { l = lfo.(); voices.(c) { l } * reader.(l) }
      script = render(patch, cells: false)
      [true, false].each { |planned| expect((render(patch, cells: true, planned: planned) - script).abs.max).to be < 1e-3 }
    end
  end

  it 'has its range, or the last one given, for one voice and an effect behind it' do
    [->(l) { l }, ->(l) { l.at(400..1200) }, ->(l) { l.at(300..900) }].each do |reader|
      patch = ->(c) { l = lfo.(); voices.(c, 1) { l }.lp4(reader.(l)) }
      script = render(patch, cells: false)
      [true, false].each { |planned| expect((render(patch, cells: true, planned: planned) - script).abs.max).to be < 1e-3 }
    end
  end

  # (one reader: its range is the filter's knob and cable)
  it 'is read by another track with the range it has, or the one given there' do
    MB::Sound::Plan.enabled = false
    riff = MB::Sound.seq(MB::Sound::A2).n4.loop
    { ->(q) { q } => 400..1200, ->(q) { q.at(400..1200) } => 400..1200, ->(q) { q.at(0.2..0.9) } => 0.2..0.9, ->(q) { q.at(0.5) } => -0.5..0.5,
      ->(q) { q.gain(0.5) } => 200..600, ->(q) { q.at(-1..1).at(3..4) } => 3..4 }.each do |reader, range|
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
      heard = []
      MB::Sound::Session.with_context(session: s) do
        l = lfo.()
        MB::Sound.track(:x, riff) { |c| voices.(c, 1) { l } }
        MB::Sound.track(:y, riff) { |c| voices.(c, 1) { 900 } * reader.(l).proc { |b| heard << b[0].to_f; b } }
        MB::Sound.bg(:y)
        60.times { s.process_buffer }
      end
      expect(heard.minmax).to match([be_within((range.end - range.begin) * 0.05).of(range.begin), be_within((range.end - range.begin) * 0.05).of(range.end)])
    ensure
      s&.close
    end
  end

  it 'keeps its range when the track that has it is built again' do
    riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)
    l = nil
    patch = ->(c) { voices.(c, 1) { l } }
    renders = [true, false].map { |cells|
      MB::Sound::Session::Containers.every_track = cells
      MB::Sound.rewind
      MB::Sound.seed(1)
      l = lfo.()
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      MB::Sound::Session.with_context(session: s) { 2.times { MB::Sound.track(:x, riff, &patch) }; MB::Sound.bg(:x, riff) }
      60.times { s.process_buffer }
      s.close
      Numo::DFloat.cast(out.captured[0])
    }
    expect((renders[0] - renders[1]).abs.max).to be < 1e-3
  end

  # (a plan that fused the oscillator before its port was used ran it twice)
  it 'runs once a block with a port first used after the voices' do
    [1, 3].each do |n|
      { wraps: ->(l) { l.wraps * 0.1 }, sync: ->(l) { 333.hz.saw.sync(l) * 0.2 } }.each do |port, reader|
        patch = ->(c) { l = 150.hz.saw.at(400..1200); voices.(c, n) { l } + reader.(l) }
        script = render(patch, cells: false, planned: false)
        [[true, true], [true, false], [false, true]].each do |cells, planned|
          expect((render(patch, cells: cells, planned: planned) - script).abs.max).to be < 1e-3, "#{port}, #{n} voices, cells #{cells}, planned #{planned}"
        end
      end
    end
  end

  # (its cutoff has no knob: the LFO's range is the LFO's)
  it 'loads a set whose lines turn or wire what the sound no longer has, saying which it left out' do
    session = -> { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800) }
    a, b = session.(), session.()
    text = MB::Sound::Session.with_context(session: a) {
      MB::Sound.track(:x, MB::Sound.seq(MB::Sound::A2).n4.loop) { |c| l = lfo.(); voices.(c) { l } }
      MB::Sound::GraphIO.dump(a.arrangement, name: 'q')
    }
    load = ->(line) { MB::Sound::Session.with_context(session: b) { MB::Sound::GraphIO.load("#{text}\n#{line}\n", session: b) } }
    ['turn :"x/lp4/cutoff", 0.3.hz.lfo.at(300..900)', 'wire :"x/lp4/cutoff", :velocity, 1.oct'].each do |line|
      expect { load.(line) }.to output(%r{x/lp4/cutoff: the set's #{line[/\w+/]} line names no knob of the sound: not applied}).to_stdout
      expect(b.arrangement.tracks).to include(:x)
    end
    # (said, and the rest loads, in a script too: compare-save-m5)
    expect { load.('wire :"x/lp4/resonance", :velocity, :nonsense') }.to output(/amount must be a number.*the rest of the set loads without it/).to_stderr
  ensure
    a&.close
    b&.close
  end
end

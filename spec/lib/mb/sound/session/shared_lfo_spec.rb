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
  it 'is read with its range by another track, which is refused another one by the knob that has it' do
    riff = MB::Sound.seq(MB::Sound::A2).n4.loop
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    MB::Sound::Session.with_context(session: s) do
      l = lfo.()
      MB::Sound.track(:x, riff) { |c| voices.(c, 1) { l } }
      [->(q) { q.at(0.2..0.9) }, ->(q) { q.at(0.5) }, ->(q) { q.gain(0.5) }].each do |reader|
        expect { MB::Sound.track(:y, riff) { |c| voices.(c, 1) { 900 } * reader.(l) } }.to raise_error(ArgumentError, %r{already drives x/lp4/cutoff.*make a second LFO})
      end
      heard = nil
      MB::Sound.track(:z, riff) { |c| voices.(c, 1) { l.at(400..1200).get_sampler.spy { |b| heard ||= b[0].to_f } } }
      MB::Sound.bg(:z)
      s.process_buffer
      expect(heard).to be_between(400, 1200)
    end
  ensure
    s&.close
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
end

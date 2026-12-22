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
end

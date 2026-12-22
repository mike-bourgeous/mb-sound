# The studio voices (keys, strings, brass, and retro synths; each is also a
# preset, checked against its document in save_presets_spec.rb): what a
# player relies on in every one of them.
require File.expand_path('../../../bin/synths/studio_voices.rb', __dir__)

RSpec.describe('bin/synths/studio_voices.rb', :aggregate_failures) do
  after { MB::Sound.rewind }

  before { MB::Sound.bpm(120) }

  # A note at 0 s and one overlapping it (glides), at +velocity+, with a
  # controller step at the start (+controls+: Seq events' controls).
  def clip(velocity: 0.7, **controls)
    MB::Sound.events(
      [0r, 1 / 4r, 48, velocity], [3 / 16r, 1 / 4r, 55, velocity], length: 1 / 2r,
      controls: controls.transform_values { |v| { points: [[0r, v]] } }
    )
  end

  def render(name, source = clip, seconds: 0.8, **knobs)
    data = MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(MB::Sound.studio_voice(source, name, **knobs), seconds) }
    Numo::DFloat.cast(data[0])
  end

  # The level of a signal's treble (its first difference) against its own,
  # in dB: higher is brighter.
  def brightness(x)
    rms_db(x[1..] - x[0..-2]) - rms_db(x)
  end

  MB::Sound::STUDIO_VOICES.each do |name, s|
    describe name.to_s do
      it 'sounds, without a jump at the start or a runaway level' do
        x = render(name)
        expect(rms_db(x)).to be > -40
        expect(x.abs.max).to be < 4
        expect(x[0].abs).to be < 0.05
      end

      it 'plays harder notes louder and brighter' do
        soft = render(name, clip(velocity: 0.3))
        hard = render(name, clip(velocity: 1.0))
        expect(rms_db(hard)).to be > rms_db(soft) + 2
        expect(brightness(hard)).to be > brightness(soft)
      end

      it 'answers the mod wheel and the pitch wheel' do
        still = render(name)
        { cc1: 1.0, bend: 0.5 }.each do |control, value|
          expect(rms_db(render(name, clip(**{ control => value })) - still)).to be > rms_db(still) - 30
        end
      end

      it 'plays at both ends of every knob' do
        s[:knobs].each do |knob, (default, range, about)|
          expect(range).to cover(default)
          expect(about).not_to be_empty
          [range.begin, range.end].each do |v|
            x = render(name, seconds: 0.5, knob => v)
            expect(x.isfinite.all?).to eq(true), "#{knob} #{v}"
            expect(x.abs.max).to be_between(1e-4, 6), "#{knob} #{v} peaks at #{x.abs.max}"
          end
        end
      end
    end
  end

  it 'digs into the solo cello with aftertouch while the pitch wheel bends it' do
    bent = render(:solo_cello, clip(bend: 0.5))
    both = render(:solo_cello, clip(bend: 0.5, pressure: 1.0))
    expect(brightness(both)).to be > brightness(bent) + 1
  end

  it 'swells the brass section with aftertouch' do
    expect(rms_db(render(:brass_section, clip(pressure: 1.0)))).to be > rms_db(render(:brass_section)) + 2
  end

  it 'names the knobs it has when given another' do
    expect { MB::Sound.studio_voice(clip, :neon_poly, shine: 1) }.to raise_error(ArgumentError, /no knob :shine.*cutoff/)
    expect { MB::Sound.studio_voice(clip, :neon_pony) }.to raise_error(ArgumentError, /Unknown studio voice :neon_pony/)
  end
end

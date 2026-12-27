# frozen_string_literal: true

# A plan reads what one Tee hands on from the Tee's source itself, unless a
# branch has a resampler between them (found by container-ports-1, 2026-12-26: a
# blend with a moving mix inside `.oversample` played 0.1 off in a sound of 0.28).
RSpec.describe MB::Sound::Plan do
  def voices(planned)
    was = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = planned
    clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop
    sound = clip.synth(voices: 2) { |v|
      v.hz.saw.blend(3.hz.lfo.around(0.31, 0.14)) { |x| x.lp4(700) }.oversample(2) * v.amp_env
    }
    Numo::SFloat.hstack(Array.new(60) { sound.sample(800).dup })
  ensure
    MB::Sound::Plan.enabled = was
  end

  it 'plays a moving blend inside .oversample as without a plan' do
    planned = voices(true)
    plain = voices(false)
    expect(plain.abs.max).to be > 0.05
    expect((planned - plain).abs.max).to be < 0.002 * plain.abs.max
  end
end

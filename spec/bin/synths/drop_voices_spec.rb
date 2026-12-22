# The drop voices (basses, stabs, leads, and risers for drops; each is also
# a preset, checked against its document in save_presets_spec.rb).
require File.expand_path('../../../bin/synths/drop_voices.rb', __dir__)

RSpec.describe('bin/synths/drop_voices.rb') do
  after { MB::Sound.rewind }

  voices = MB::Sound::DROP_VOICES
  basses = voices.select { |_, s| s[:tags].include?(:bass) }.keys

  let(:rate) { 48000 }

  # +name+'s register: F1 for basses, F4 for the rest.
  def base(name) = MB::Sound::DROP_VOICES.fetch(name)[:tags].include?(:bass) ? 29 : 65

  # Two overlapping notes (legato for the mono voices), then a chord
  # released at 0.45 s; long enough to hear a riser move.
  def phrase(name)
    b = base(name)
    patch_notes([b, 0, 0.2, 1.0], [b + 7, 0.18, 0.3, 0.7], [b, 0.32, 0.45, 0.9], [b + 3, 0.32, 0.45, 0.9], [b + 7, 0.32, 0.45, 0.9])
  end

  # The voice's channels, float.
  def render(name, notes = phrase(name), seconds = 0.6, **knobs)
    MB::Sound.with_seed(0) { render_patch(MB::Sound.drop_voice(notes, name, **knobs), seconds) }
  end

  # A held note with a controller lane (+lane+ :cc1 or :pressure at +value+).
  def held(name, note = base(name), velocity: 0.75, lane: nil, value: 1.0, seconds: 0.5, **knobs)
    controls = lane ? { lane => { points: [[0r, value]] } } : {}
    render(name, MB::Sound.events([0r, 1r / 4, note, velocity], length: 1r / 4, controls: controls), seconds, **knobs)
  end

  # How far +b+ is from +a+, in dB of a's level, the closest channel.
  def change_db(a, b)
    a.zip(b).map { |x, y| n = [x.length, y.length].min; rms_db(x[0...n] - y[0...n]) - rms_db(x) }.max
  end

  # +data+'s power between +lo+ and +hi+ Hz, in dB.
  def band_db(data, lo, hi)
    m = MB::Sound.real_fft(data).abs**2
    df = 24000.0 / (m.length - 1)
    10 * Math.log10(m[(lo / df).ceil..(hi / df).floor].sum + 1e-20)
  end

  # Its share above 150 Hz (a sub hides everything else).
  def centroid(data)
    m = MB::Sound.real_fft(data).abs**2
    df = 24000.0 / (m.length - 1)
    from = (150 / df).ceil
    f = (Numo::DFloat.new(m.length).seq * df)[from..]
    (m[from..] * f).sum / m[from..].sum
  end

  voices.each do |name, s|
    describe(name.to_s) do
      it 'plays at a usable level, finite, without DC, over four octaves' do
        [-5, 7, 19, 31].each do |up|
          held(name, base(name) + up).each do |c|
            expect(c.isfinite.all?).to be(true)
            expect(peak_db(c)).to be_between(-24, 6), "#{up}: #{peak_db(c).round(1)} dB"
            expect(c.mean.abs).to be < 0.02 * c.abs.max
          end
        end
      end

      it 'changes with every knob, and stays playable at both ends' do
        plain = render(name)
        loud = plain.map { |c| peak_db(c) }.max
        s[:knobs].each do |knob, (default, range, _description)|
          ends = [range.begin, range.end].reject { |v| v == default }.map { |v| [v, render(name, **{ knob => v })] }
          expect(ends.map { |_, data| change_db(plain, data) }.max).to be > -50, "#{knob} does nothing"
          ends.each do |v, data|
            expect(data.map { |c| c.isfinite.all? }).to all(be(true)), "#{knob} #{v}"
            expect(data.map { |c| peak_db(c) }.max).to be_between(loud - 26, loud + 14), "#{knob} #{v}: #{data.map { |c| peak_db(c) }.max.round(1)} dB, plain #{loud.round(1)}"
          end
        end
      end

      it 'answers velocity and the mod wheel' do
        soft, hard = [0.3, 1.0].map { |v| held(name, velocity: v) }
        expect(rms_db(hard[0]) - rms_db(soft[0])).to be > 4
        expect(change_db(held(name), held(name, lane: :cc1))).to be > -40
      end

      it 'answers aftertouch' do
        expect(change_db(held(name), held(name, lane: :pressure))).to be > -40
      end if s[:about].include?('aftertouch')
    end
  end

  it 'keeps the low end of every bass mono, and its two sides summing to the same mid at any width' do
    basses.select { |n| voices[n][:knobs].key?(:width) }.each do |name|
      narrow = held(name, width: 0)
      expect((narrow[0] - narrow[1]).abs.max).to be < 1e-6, name.to_s
      wide = held(name, width: 1)
      side = (wide[0] - wide[1]) * 0.5
      mid = (wide[0] + wide[1]) * 0.5
      expect(band_db(side, 20, 120)).to be < band_db(mid, 20, 120) - 18, name.to_s
      expect(band_db(side, 250, 8000)).to be > band_db(mid, 250, 8000) - 20, name.to_s
      expect(rms_db(mid - narrow[0]) - rms_db(mid)).to be < -80, name.to_s
    end
  end

  it 'plays harder notes brighter on the basses that drive' do
    %i[foghorn growl_bass wobble_bass donk].select { |n| voices.key?(n) }.each do |name|
      note = name == :donk ? 48 : 29
      soft, hard = [0.3, 1.0].map { |v| centroid(held(name, note, velocity: v)[0]) }
      expect(hard).to be > soft, "#{name}: #{soft.round} Hz soft, #{hard.round} Hz hard"
    end
  end

  it 'starts notes without a click on the mono basses, touching or apart' do
    basses.select { |n| voices[n][:tags].include?(:mono) }.each do |name|
      b = base(name)
      [0.25, 0.15].each do |length|
        starts = 6.times.map { |i| i * 0.25 }
        data = render(name, patch_notes(*starts.zip([0, 3, 7, 0, 5, 3]).map { |t, n| [b + n, t, t + length, 0.8] }), 1.5, **(voices[name][:knobs].key?(:drive) ? { drive: 1 } : {}))
        # (the third difference: a step in the waveform stands far above
        # anything a sounding bass does)
        x = (data[0] + (data[1] || data[0])) * 0.5
        3.times { x = x[1..] - x[0...-1] }
        x = x.abs
        near = starts.drop(1).map { |t| x[((t - 0.002) * rate).to_i...((t + 0.004) * rate).to_i].max }.max
        body = starts.map { |t| x[((t + 0.03) * rate).to_i...((t + 0.14) * rate).to_i].max }.max
        expect(near).to be < [body * 1.5, 0.006].max, "#{name}, notes of #{length} s: #{near} at the starts, #{body} between them"
      end
    end
  end

  if voices.key?(:warm_sub)
    it 'keeps warm_sub\'s power while warmth adds harmonics' do
      pure, warm = [0.0, 1.0].map { |w| held(:warm_sub, warmth: w, seconds: 0.45)[0] }
      expect(rms_db(warm) - rms_db(pure)).to be_between(-2, 2)
      expect(band_db(warm, 75, 250) - band_db(pure, 75, 250)).to be > 15
    end
  end

  if voices.key?(:chord_riser)
    it 'lands chord_riser on the played note after its bars and holds it there' do
      # (at 240 BPM a bar is one second; the strongest bin where the
      # fundamental can be, under the second harmonic of the lowest)
      data = MB::Sound.with_seed(0) {
        MB::Sound::Library::Bench.render_graph(bpm: 240, max_seconds: 1.9) {
          MB::Sound.drop_voice(MB::Sound.events([0r, 2r, 69, 0.8], length: 2r), :chord_riser, bars: 1, pulse: 0)
        }[0]
      }
      pitch = ->(from) {
        x = seconds(data[0] + data[1], from, from + 0.1)
        m = MB::Sound.real_fft(x.concatenate(Numo::SFloat.zeros(rate - x.length))).abs
        200 + m[200..460].max_index
      }
      expect(pitch.(0.02)).to be_between(220, 245)
      expect(pitch.(0.45)).to be_between(290, 335)
      expect(pitch.(1.2)).to be_between(435, 445)
      expect(pitch.(1.7)).to be_between(435, 445)
    end
  end

  if voices.key?(:wobble_bass)
    it 'wobbles in time, from the start of each note, faster with the wheel' do
      # (rate 2 at 120 BPM: an opening every quarter second)
      opens = ->(**o) {
        x = MB::Sound.with_seed(0) {
          MB::Sound::Library::Bench.render_graph(bpm: 120, max_seconds: 2) {
            lanes = o[:wheel] ? { cc1: { points: [[0r, 1.0]] } } : {}
            MB::Sound.drop_voice(MB::Sound.events([0r, 1r, 29, 0.8], length: 1r, controls: lanes), :wobble_bass, sub: 0)
          }[0][0]
        }
        bright = (0...96).map { |i| band_db(x[(i * 1000)...(i * 1000 + 1000)], 1200, 6000) }
        mean = bright.sum / bright.length
        bright.each_cons(2).count { |a, b| a < mean && b >= mean }
      }
      expect(opens.()).to be_between(7, 9)
      expect(opens.(wheel: true)).to be_between(28, 33)
    end
  end

  it 'refuses knobs a voice does not have' do
    name = voices.keys.first
    expect { MB::Sound.drop_voice(phrase(name), name, nope: 1) }.to raise_error(ArgumentError, /no knob :nope/)
    expect { MB::Sound.drop_voice(phrase(name), :nope) }.to raise_error(ArgumentError, /Unknown drop voice/)
  end
end

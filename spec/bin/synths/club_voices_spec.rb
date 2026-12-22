# The club voices (house, techno, and garage instruments; each is also a
# preset, checked against its document in save_presets_spec.rb): that every
# one plays, that every knob, velocity, the wheel, and aftertouch do
# something, and what each voice's description promises.
require File.expand_path('../../../bin/synths/club_voices.rb', __dir__)

RSpec.describe('bin/synths/club_voices.rb') do
  after { MB::Sound.rewind }

  # The note a voice is tested around: A1 for basses, A3 for the rest.
  def base(name)
    MB::Sound::CLUB_VOICES.fetch(name)[:tags].include?(:bass) ? 33 : 57
  end

  # A held note, one touching it (glides), then a repeated one after a gap.
  def phrase(name, velocity: 0.8)
    b = base(name)
    patch_notes([b, 0, 0.5, velocity], [b + 7, 0.5, 0.75, velocity], [b, 1.0, 1.2, velocity])
  end

  def render(name, seconds = 1.3, source: phrase(name), **knobs)
    MB::Sound.with_seed(0) { MB::Sound.bpm(120); MB::Sound.rewind; render_patch(MB::Sound.club_voice(source, name, **knobs), seconds) }
  end

  # +name+ playing one note with the controller events +events+ before it.
  def held(name, *events, note: base(name), velocity: 0.8, seconds: 0.6, **knobs)
    e = MB::Sound::MIDI::Event
    source = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events, e.note_on(note, velocity, time: 0r), e.note_off(note, time: 2r)))
    render(name, seconds, source: source, **knobs)
  end

  # How far +a+ is from +b+, in dB against +a+ (the loudest channel).
  def difference_db(a, b)
    a.zip(b).map { |x, y|
      n = [x.length, y.length].min
      rms_db(x[0...n] - y[0...n]) - rms_db(x[0...n])
    }.max
  end

  def mid(data)
    (data[0] + (data[1] || data[0])) * 0.5
  end

  # The amplitude spectrum's mean frequency in Hz.
  def brightness(data)
    x = Numo::DFloat.cast(data) * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(data.length).seq * (2 * Math::PI / data.length)))
    s = Numo::Pocketfft.rfft(x).abs
    (Numo::DFloat.new(s.length).seq * (48000.0 / x.length) * s).sum / s.sum
  end

  # (each builds the voice a dozen times or plays a Session: two voices in
  # the everyday tier; the library's own sweeps turn every preset too)
  SWEPT = SlowTier.slow_tier(MB::Sound::CLUB_VOICES.keys, keep: 2).freeze

  MB::Sound::CLUB_VOICES.each do |name, s|
    describe name do
      it 'plays at a usable level, finite, and falls silent after its last note' do
        data = render(name, 4)
        data.each do |c|
          expect(c.isfinite.all?).to be(true)
          expect(peak_db(c)).to be_between(-15, 3)
          expect(rms_db(seconds(c, 3.6, 4)) - rms_db(seconds(c, 0, 1))).to be < -50 if c.length > 3.7 * 48000
        end
      end

      it 'reads every knob: turning one changes the sound' do
        plain = render(name)
        s[:knobs].each do |knob, (default, range, *)|
          other = (default - range.begin).abs > (range.end - default).abs ? range.begin : range.end
          expect(difference_db(plain, render(name, **{ knob => other }))).to be > -50, "#{knob} #{default} -> #{other}"
        end
      end

      it 'plays harder notes louder and brighter' do
        soft = mid(held(name, velocity: 0.3))
        hard = mid(held(name, velocity: 1.0))
        expect(rms_db(hard) - rms_db(soft)).to be > 1.5
        expect(brightness(hard)).to be > brightness(soft) * (name == :rumble ? 1.0 : 1.03)
      end

      it 'does the same thing with the mod wheel and with aftertouch' do
        e = MB::Sound::MIDI::Event
        plain = held(name)
        wheel = held(name, e.cc_raw(1, 127, time: 0r))
        pressed = held(name, e.channel_pressure(1.0, time: 0r))
        expect(difference_db(plain, wheel)).to be > -30
        expect(difference_db(wheel, pressed)).to be < -60
      end

      it 'keeps its lows in the middle' do
        data = held(name, note: 36, **(s[:knobs].key?(:width) ? { width: 1.0 } : {}))
        next if data.length == 1

        low = data.map { |c| c - c.mean }
        side = (low[0] - low[1]) * 0.5
        power = ->(x) { band_share(x, 20, 100) * (Numo::DFloat.cast(x)**2).mean }
        expect(10 * Math.log10(power.(side) / power.(mid(low)))).to be < -9
      end

      next unless SWEPT.include?(name)

      it 'stays finite and under control with every knob at either end' do
        s[:knobs].each do |knob, (_default, range, *)|
          [range.begin, range.end].each do |value|
            render(name, 0.35, **{ knob => value }).each do |c|
              expect(c.isfinite.all?).to be(true), "#{knob} #{value}"
              expect(peak_db(c)).to be < 9, "#{knob} #{value}"
            end
          end
        end
      end

      it 'turns on a track: a live turn of its first knob is heard' do
        turned = lambda do |turn|
          MB::Sound.rewind
          out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
          live = MB::Sound::Session.new(output: out, realtime: false)
          MB::Sound::Session.with_context(session: live) do
            MB::Sound.with_seed(0) { MB::Sound.track(:t, MB::Sound.seq(MB::Sound::Note.new(base(name))).n4.loop, name); MB::Sound.bg(:t) }
            expect(live.listed_knobs.keys).to eq(MB::Sound::CLUB_VOICES[name][:knobs].keys.map { |k| MB::Sound::Session::Name.param(:t, k) })
            10.times { live.process_buffer }
            knob, (_, range,) = MB::Sound::CLUB_VOICES[name][:knobs].first
            MB::Sound.turn(:"t/#{knob}", range.end, on: :now) if turn
            40.times { live.process_buffer }
          end
          out.captured[0]
        ensure
          live&.close
        end
        plain = turned.(false)
        expect(rms_db(turned.(true) - plain) - rms_db(plain)).to be > -40
      end
    end
  end

  # (key sync restarting a sounding oscillator steps the wave: a click)
  %i[garage_bass bleep rumble log_drum].each do |name|
    it "glides #{name} between touching notes without a step" do
      # The largest sample-to-sample step around the second of two touching
      # notes, against the same note struck from silence
      b = base(name)
      still = { rumble: { roll: 0.0, hole: 0.0, noise: 0.0 }, bleep: { echo: 0.0 } }.fetch(name, {})
      step = ->(*notes) {
        d = seconds(mid(render(name, 0.8, source: patch_notes(*notes), **still)), 0.40, 0.44)
        (d[1..] - d[0...-1]).abs.max
      }
      expect(step.([b, 0, 0.41, 0.8], [b + 1, 0.41, 0.8, 0.8])).to be < step.([b + 1, 0.41, 0.8, 0.8]) * 1.6
    end
  end

  # (a note during the last one's release: restarted sines stepped 14 times
  # as far as the held tone does)
  { garage_bass: { warp: 0.0 }, bleep: { tone: 0.0, echo: 0.0, blip: 0.0 } }.each do |name, still|
    it "strikes #{name} again just after a note without a step" do
      b = base(name)
      [0.01, 0.02].product([1, 3, 5]).each do |gap, up|
        d = mid(render(name, 0.8, source: patch_notes([b, 0, 0.41 - gap, 0.8], [b + up, 0.41, 0.8, 0.8]), **still))
        steps = ->(from, to) { x = seconds(d, from, to); (x[1..] - x[0...-1]).abs.max }
        expect(steps.(0.405, 0.415)).to be < steps.(0.5, 0.7) * 2, "#{gap} s, #{up} up"
      end
    end
  end

  it 'plays a minor seventh from one key on the chord stab, and the chords its knobs pick' do
    # (each chord tone's strength at the fundamental, against a tone that isn't in it)
    tone = ->(data, semitones) {
      f = 220.0 * 2**(semitones / 12.0)
      peak = Numo::Pocketfft.rfft(Numo::DFloat.cast(data) * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(data.length).seq * (2 * Math::PI / data.length)))).abs
      bin = f * data.length / 48000
      peak[(bin.floor - 1)..(bin.ceil + 1)].max
    }
    minor = mid(held(:chord_stab, decay: 6.0, seconds: 0.8))
    major = mid(held(:chord_stab, decay: 6.0, third: 4.2, top: 10.8, seconds: 0.8))
    expect(tone.(minor, 3)).to be > tone.(minor, 4) * 5
    expect(tone.(major, 4)).to be > tone.(major, 3) * 5
    expect(tone.(minor, 10)).to be > tone.(minor, 11) * 5
    expect(tone.(major, 11)).to be > tone.(major, 10) * 5
  end

  it 'rolls the rumble in sixteenths and ducks it on the beat' do
    data = mid(held(:rumble, seconds: 2, roll: 1.0, hole: 0.0, noise: 0.0))
    level = (0...16).map { |i| t = i * 0.125; [rms_db(seconds(data, t + 0.02, t + 0.06)), rms_db(seconds(data, t + 0.115, t + 0.125))] }
    expect(level.drop(1)).to all(satisfy { |loud, quiet| loud - quiet > 6 })

    ducked = mid(held(:rumble, seconds: 2, roll: 0.0, hole: 1.0, noise: 0.0))
    (1..3).each do |b|
      expect(rms_db(seconds(ducked, b * 0.5, b * 0.5 + 0.03)) - rms_db(seconds(ducked, b * 0.5 - 0.2, b * 0.5 - 0.05))).to be < -10
    end
  end

  it 'gives a repeated note on the hypnotic pluck another brightness each time, and the same without cycle' do
    notes = -> { patch_notes(*Array.new(10) { |i| [57, i * 0.125, i * 0.125 + 0.06, 0.8] }) }
    each = ->(cycle) {
      data = mid(render(:hypno_pluck, 1.25, source: notes.(), cycle: cycle, width: 0.0))
      (1...10).map { |i| brightness(seconds(data, i * 0.125, i * 0.125 + 0.08)) }
    }
    moving = each.(1.0)
    still = each.(0.0)
    expect(moving.max / moving.min).to be > 1.5
    expect(still.max / still.min).to be < 1.1
  end

  it 'echoes the bleep and the dub chord a dotted eighth later, and not with echo at 0' do
    %i[bleep dub_chord].each do |name|
      note = -> { patch_notes([69, 0, 0.1, 0.9]) }
      after = ->(**k) { rms_db(seconds(render(name, 0.6, source: note.(), decay: 0.2, **k)[0], 0.375, 0.45)) }
      expect(after.(echo: 0.6)).to be > after.(echo: 0.0) + 20
    end
  end
end

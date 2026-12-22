# The ambient voices (slow instruments for quiet music; each is also a
# preset, checked against its document in save_presets_spec.rb).
require File.expand_path('../../../bin/synths/ambient_voices.rb', __dir__)

RSpec.describe('bin/synths/ambient_voices.rb') do
  after { MB::Sound.rewind }

  # A held note, then a chord let go at 1.1 s (velocity +vel+), so
  # attacks, tides, and releases all have time to show.
  def phrase(vel = 0.8)
    patch_notes([48, 0, 0.7, vel], [48, 0.75, 1.1, vel], [55, 0.75, 1.1, vel], [64, 0.8, 1.1, vel])
  end

  def render(name, seconds = 1.5, source: phrase, **knobs)
    MB::Sound.with_seed(0) { render_patch(MB::Sound.ambient_voice(source, name, **knobs), seconds) }
  end

  # The difference between two renders in dB against the first.
  def difference_db(plain, turned)
    plain.zip(turned).map { |a, b|
      n = [a.length, b.length].min
      rms_db(a[0...n] - b[0...n]) - rms_db(a[0...n])
    }.max
  end

  MB::Sound::AMBIENT_VOICES.each do |name, s|
    it "plays #{name} finite and centered, and every knob changes it" do
      plain = render(name)
      plain.each do |c|
        expect(c.isfinite.all?).to be(true)
        expect(peak_db(c)).to be_between(-30, 6)
        expect(c.mean.abs).to be < 0.01 * c.abs.max
      end
      s[:knobs].each do |knob, (default, range, _description)|
        other = (default - range.begin).abs > (range.end - default).abs ? range.begin : range.end
        turned = render(name, **{ knob => other })
        expect(turned.all? { |c| c.isfinite.all? }).to be(true), "#{knob} #{other}"
        expect(difference_db(plain, turned)).to be > -50, "#{knob} #{default} -> #{other}"
      end
    end

    it "moves #{name} with velocity, the mod wheel, and aftertouch" do
      note = ->(*first) {
        on = MB::Sound::MIDI::Event.note_on(60, 0.8, time: 0r)
        MB::Sound::MIDI::Stream.new(MIDIListSource.new(*first, on, MB::Sound::MIDI::Event.note_off(60, time: 9r)))
      }
      plain = render(name, 1.8, source: note.())
      soft = render(name, 1.8, source: patch_notes([60, 0, 9.0, 0.3]))
      wheel = render(name, 1.8, source: note.(MB::Sound::MIDI::Event.cc_raw(1, 127, time: 0r)))
      press = render(name, 1.8, source: note.(MB::Sound::MIDI::Event.channel_pressure(1.0, time: 0r)))
      expect(rms_db(soft[0])).to be < rms_db(plain[0]) - 1.5
      # (the piano's wheel holds its dampers off: nothing until the key is up)
      next if name == :felt_piano

      expect(difference_db(plain, wheel)).to be > -30
      expect(difference_db(plain, press)).to be > -30
    end
  end

  it 'rings felt_piano on after the key while the wheel lifts its dampers' do
    tail = ->(*first) {
      events = [*first, MB::Sound::MIDI::Event.note_on(60, 0.8, time: 0r), MB::Sound::MIDI::Event.note_off(60, time: 1/2r)]
      rms_db(seconds(render(:felt_piano, 1.5, source: MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events)), wear: 0)[0], 1.0, 1.4))
    }
    expect(tail.(MB::Sound::MIDI::Event.cc_raw(1, 127, time: 0r))).to be > tail.() + 20
  end

  it 'wakes rimmed_bowl slowly, and swells four times a turn of the stick' do
    source = -> { patch_notes([60, 0, 9.0, 0.8]) }
    data = render(:rimmed_bowl, 4.0, source: source.(), strike: 0, beat: 0, speed: 0.5)[0]
    expect(rms_db(seconds(data, 0.0, 0.3))).to be < rms_db(seconds(data, 2.0, 4.0)) - 10
    # (0.5 turns a second: the level's strongest movement is at 2 Hz)
    level = (0...80).map { |i| Math.sqrt((seconds(data, 2.0 + i * 0.025, 2.025 + i * 0.025)**2).mean) }
    mean = level.sum / level.length
    swing = ->(hz) { level.each_with_index.sum { |l, i| (l - mean) * Complex.polar(1, -2 * Math::PI * hz * i * 0.025) }.abs }
    expect([0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 4.0].max_by(&swing)).to eq(2.0)
  end

  it 'connects bamboo_breath\'s notes without a click' do
    data = render(:bamboo_breath, 1.5, source: patch_notes([62, 0, 0.5], [65, 0.5, 1.0], [67, 1.0, 1.5]), breath: 0)[0]
    # (the third difference: a jump stands far over a smooth tone; restarted phases gave -20 dB, running ones -58)
    edge = data[3..] - data[2...-1] * 3 + data[1...-2] * 3 - data[0...-3]
    [0.5, 1.0].each { |t| expect(peak_db(seconds(edge, t - 0.05, t + 0.05))).to be < -45 }
  end

  it 'beats tidal_pad at the same rate at every pitch' do
    [36, 72].each do |note|
      f = 440 * 2**((note - 69) / 12.0)
      l, r = render(:tidal_pad, 4.0, source: patch_notes([note, 0, 9.0, 0.8]), beat: 2.0, tide: 0, air: 0, attack: 0.01)
      # The two sides' lowest strings, 1 Hz either side of the note: the difference beats twice a second
      side = seconds(l, 1.0, 3.0) - seconds(r, 1.0, 3.0)
      n = side.length
      at = ->(hz) { (side * Numo::DFloat.new(n).seq.map { |i| Math.cos(2 * Math::PI * hz * i / 48000) }).sum.abs + (side * Numo::DFloat.new(n).seq.map { |i| Math.sin(2 * Math::PI * hz * i / 48000) }).sum.abs }
      expect(at.(f + 1) + at.(f - 1)).to be > 5 * at.(f + 3), "note #{note}"
    end
  end

  it 'plays finite phrases to their own end, whatever each part rings (a clip that ends once overflowed a shared note)' do
    { tongue_drum: { decay: 2.0 }, rain_chord: { decay: 3.0, release: 0.2 } }.each do |name, knobs|
      data = render(name, 20, source: patch_notes([60, 0, 0.2]), **knobs)
      expect(data[0].length).to be < 19 * 48000, name.to_s # (the MIDI list's 10 s of patience, then the ring)
      expect(peak_db(data[0][-480..])).to be < -60
    end
  end

  it 'takes nodes for knobs and refuses knobs a voice lacks' do
    expect(render(:pump_organ, 0.3, beat: 2.0.constant)).to eq(render(:pump_organ, 0.3, beat: 2.0))
    expect { MB::Sound.ambient_voice(phrase, :tidal_pad, wood: 1) }.to raise_error(ArgumentError, /tidal_pad has no knob :wood.*beat/)
    expect { MB::Sound.ambient_voice(phrase, :nope) }.to raise_error(ArgumentError, /Unknown ambient voice :nope/)
  end

  it 'gives every voice a description, tags with its role, and knob descriptions' do
    MB::Sound::AMBIENT_VOICES.each do |name, s|
      expect(s[:about]).to match(/\A[A-Z].{40,}[^.]\z/m), name.to_s
      expect(s[:tags] & %i[bass lead keys pad pluck]).not_to be_empty, name.to_s
      expect(s[:knobs].length).to be_between(4, 7)
      s[:knobs].each_value { |default, range, description| expect([range.cover?(default), description.length > 8]).to eq([true, true]) }
    end
  end
end

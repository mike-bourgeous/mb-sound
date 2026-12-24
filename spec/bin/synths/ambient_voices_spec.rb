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
      # (the pianos' wheel holds their dampers off: nothing until the key is up)
      next if %i[felt_piano].include?(name)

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

  it 'connects bamboo_flute\'s notes without a click' do
    data = render(:bamboo_flute, 1.5, source: patch_notes([62, 0, 0.5], [65, 0.5, 1.0], [67, 1.0, 1.5]), breath: 0)[0]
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

  # The level in dB of +data+ around each of +times+ (0.1 s windows).
  def levels(data, *times) = times.map { |t| rms_db(seconds(data, t, t + 0.1)) }

  it 'rings the pianos like strings: high notes die fast, then slowly, and stiffer strings run sharper' do
    low, high = [48, 84].map { |n| render(:felt_piano, 2.2, source: patch_notes([n, 0, 9.0, 0.8]), beat: 0)[0] }
    a, b, c = levels(low, 0.05, 0.6, 2.0)
    expect(a - b).to be_between(4, 14)
    x, y, z = levels(high, 0.05, 0.6, 2.0)
    expect(x - y).to be_between(15, 35) # (the first version, one long ring: about 8)
    expect(y - z).to be < (x - y) * 1.3 # (over 2.5 times as long: the slow after-sound)
    expect(b - c).to be > 0
    # (partial 3 of C6 over 3 times its fundamental, in cents: about 18; it was 3 at every pitch)
    peak = ->(data, around) {
      part = seconds(data, 0.02, 0.36)
      n = 65536
      spectrum = MB::Sound.real_fft(part.concatenate(Numo::SFloat.zeros(n - part.length))).abs
      lo, hi = [0.97, 1.06].map { |r| (around * r * n / 48000).round }
      (lo + spectrum[lo..hi].max_index) * 48000.0 / n
    }
    f = 440 * 2**((84 - 69) / 12.0)
    expect(1200 * Math.log2(peak.(high, 3 * f) / (3 * peak.(high, f)))).to be_between(8, 40)
  end

  it 'keeps pump_organ from fluttering as its cutoff opens' do
    data = render(:pump_organ, 5.0, source: patch_notes([50, 0, 9.0, 0.8]), cutoff: 6000.0, bellows: 0)[0]
    top = MB::Sound::Filter::Cookbook.new(:highpass, 48000, 1500, quality: 0.7).process(Numo::DFloat.cast(data))
    level = (0...400).map { |i| Math.sqrt((top[(48000 + i * 480)...(48000 + (i + 1) * 480)]**2).mean) }
    mean = level.sum / level.length
    flutter = (20..60).map { |k| (level.each_with_index.sum { |l, i| (l / mean - 1) * Complex.polar(1, -2 * Math::PI * k * i / 400) } * 2 / 400).abs }.max
    expect(flutter).to be < 0.06 # (5 to 15 Hz; the ranks' upper harmonics beat there before)
  end

  it 'moves tidal_pad to other notes only when evolve asks' do
    tones = ->(evolve) {
      data = render(:tidal_pad, 8.0, source: patch_notes([57, 0, 20.0, 0.8]), evolve: evolve, tide: 4.0, air: 0)[0]
      part = seconds(data, 1.0, 7.8)
      spectrum = MB::Sound.real_fft(part * Numo::SFloat.new(part.length).seq.map { |i| 0.5 - 0.5 * Math.cos(2 * Math::PI * i / part.length) }).abs
      # (the ninth, fourth, and fifths that aren't the held note's own harmonics)
      [2.25, 8 / 3.0, 4.5, 16 / 3.0].map { |r| k = (220 * r * part.length / 48000).round; spectrum[(k - 6)..(k + 6)].max / spectrum.max }.max
    }
    expect(tones.(0.0)).to be < 0.01
    expect(tones.(1.0)).to be > 0.05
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
      expect(s[:knobs].length).to be_between(4, 8)
      s[:knobs].each_value { |default, range, description| expect([range.cover?(default), description.length > 8]).to eq([true, true]) }
    end
  end

  # (each part of a piano's keyboard has strings of its own)
  it 'plays neighboring keys alike across the pianos\' five parts, quarter tones included' do
    level = ->(name, key) {
      source = patch_notes([key, 0, 0.6])
      data = MB::Sound.with_seed(0) { render(name, 0.6, source: source, action: 0.0)[0] }
      rms_db(Numo::DFloat.cast(data))
    }
    %i[felt_piano].each do |name|
      [43, 56, 68, 80].each { |low| expect(level.(name, low)).to be_within(3.2).of(level.(name, low + 1)), "#{name} #{low}" }
    end
    [43.5, 68.5].each { |key| expect(level.(:felt_piano, key)).to be_within(4).of(level.(:felt_piano, key.floor)), key.to_s }
  end

  it 'rains hundreds of short drops without DC' do
    x = Numo::DFloat.cast(render(:rain_chord, 1.5, source: patch_notes([36, 0, 2]), rate: 300.0, decay: 0.05, height: 0.0)[0])[24_000..]
    expect(x.mean.abs).to be < Math.sqrt((x**2).mean) * 0.1
  end

  it 'sings the drone\'s overtones nearest the keys played over it' do
    # D2 held; A3, F4, and C5 are its 3rd, 5th, and 7th overtones, near enough
    { 57 => 3, 65 => 5, 72 => 7 }.each do |key, overtone|
      x = Numo::DFloat.cast(render(:overtone_dance, 1.5, source: patch_notes([38, 0, 2], [key, 0.1, 2]), play: 1.0, focus: 1.0)[0])[36_000..]
      alone = Numo::DFloat.cast(render(:overtone_dance, 1.5, source: patch_notes([38, 0, 2]), play: 1.0, focus: 1.0)[0])[36_000..]
      gain = (2..12).to_h { |n| [n, bin_db(x, 73.416 * n) - bin_db(alone, 73.416 * n)] }
      expect(gain.max_by(&:last).first).to eq(overtone), "#{key}: #{gain}"
      expect(gain[overtone]).to be > 6
    end
  end

  # (a voice that asked all the time which key was the lowest became a drone
  # of its own as a chord was let go, with a click)
  it 'keeps singing overtones as a played chord is released, whatever order its keys lift in' do
    [[1.0, 1.0, 1.0], [0.9, 1.0, 1.1], [1.1, 1.0, 0.9]].each do |ends|
      x = Numo::DFloat.cast(render(:overtone_dance, 2.4, source: patch_notes([50, 0, ends[0]], [57, 0, ends[1]], [62, 0, ends[2]]), play: 1.0)[0])
      expect(bin_db(x[60_000..100_000], 220.0)).to be < bin_db(x[60_000..100_000], 146.832) - 40, ends.inspect
      bend = (x[2..] - x[1..-2] * 2 + x[0..-3]).abs
      expect(bend[40_000..].max).to be < bend[24_000...40_000].max * 2, ends.inspect
    end
  end

  it 'keeps the drone under seven played keys' do
    keys = [38, 57, 60, 62, 64, 66, 69]
    x, few = [7, 3].map { |n| Numo::DFloat.cast(render(:overtone_dance, 3, source: patch_notes(*keys.first(n).each_with_index.map { |q, i| [q, i * 0.1, 3] }), play: 1.0)[0])[96_000..] }
    expect(bin_db(x, 73.416)).to be > bin_db(few, 73.416) - 6
  end

  # The strongest bin within 4 Hz of +hz+, in dB.
  def bin_db(x, hz)
    p = Numo::Pocketfft.rfft(x).abs
    at = hz * x.length / 48_000.0
    20 * Math.log10(p[((at - 3).round)..((at + 3).round)].max + 1e-9)
  end
end

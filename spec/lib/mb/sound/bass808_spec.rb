require 'tmpdir'

# The melodic 808 (melodic-808-1): the TR-808 kick's body played on notes
# (`bass808(clip, :trap_808)`, L.inst.trap_808), mono, gliding into slides,
# in tune, on tracks with its settings as knobs.
RSpec.describe(MB::Sound::Bass808, :aggregate_failures) do
  include BufferSizeHelpers

  let(:s) { MB::Sound }
  let(:rate) { 48000 }

  after { MB::Sound.rewind }

  # +node+'s first +buffers+ buffers (mono), as a DFloat.
  def samples(node, buffers = 120)
    data = []
    buffers.times { (b = node.sample(800)) ? data << b.dup : break }
    Numo::DFloat.cast(SpecBuffers.join(data))
  end

  # The frequency of +x+ from +t0+ to +t1+ seconds: interpolated upward
  # zero crossings after a lowpass at 1.5 × +near+ Hz.
  def frequency(x, near, t0, t1)
    lp = MB::Sound::Filter::FilterChain.new(*4.times.map { MB::Sound::Filter::Cookbook.new(:lowpass, rate, near * 1.5, quality: 0.7) })
    y = Numo::DFloat.cast(lp.process(Numo::SFloat.cast(x)))
    zc = ((t0 * rate).to_i + 1...(t1 * rate).to_i).filter_map { |k| k - 1 + y[k - 1] / (y[k - 1] - y[k]) if y[k - 1] < 0 && y[k] >= 0 }
    (zc.length - 1) * rate.to_f / (zc[-1] - zc[0])
  end

  # RMS level in dB of +x+ from +t0+ to +t1+ seconds.
  def level(x, t0, t1)
    10 * Math.log10((x[(t0 * rate).to_i...(t1 * rate).to_i]**2).mean + 1e-30)
  end

  # The largest change between neighboring samples of +x+ from +t0+ to +t1+.
  def step(x, t0, t1)
    seg = x[(t0 * rate).to_i...(t1 * rate).to_i]
    (seg[1..] - seg[0...-1]).abs.max
  end

  # (dry voice settings: no click or drive, so the level is the ring's)
  let(:plain) { { click: 0, drive: 0, shaper: :soft, cutoff: 0, level: 1 } }

  it 'has entries for its presets, with Params for every setting' do
    names = described_class.preset_names
    expect(names).to match_array(%i[trap_808 dirty_808 jungle_808 clean_808])
    expect(s::L.inst.bass808.names).to match_array(names)
    e = s::L.inst.trap_808
    expect(e).to have_attributes(kind: :instrument, family: :bass808)
    expect(e.to_ruby).to eq('bass808(midi, :trap_808)')
    expect(e.params.keys).to match_array(described_class.preset_params.keys)
    names.each do |name|
      described_class.preset_entry(name).params.each_value do |p|
        expect(p.description).to be_a(String)
        expect(p.check(p.default)).to eq(p.default) # (every preset value inside its range)
      end
    end
    expect(s.find('808').first(4).map(&:name)).to match_array(names)
    expect { s.bass808(s::E1, :trap808) }.to raise_error(ArgumentError, /Unknown melodic 808 preset :trap808.*Did you mean\?.*:trap_808/m)
    expect { s.bass808(s::E1, legato: :sometimes) }.to raise_error(ArgumentError, /legato.*true.*false.*:sometimes/i)
    expect { s.bass808(s::E1, shaper: :tape) }.to raise_error(ArgumentError, /shaper :tape.*:soft, :triode, :fold, :fuzz/)
  end

  it 'plays every preset in tune from E1 to E4' do
    described_class.preset_names.each do |name|
      %i[E1 A1 E2 A2 E3 A3 E4].each do |n|
        note = s::Note.new(n)
        x = samples(s.bass808(s.seq(note).n1, name), 90)
        f = frequency(x, note.frequency, 0.2, 1.2)
        cents = 1200 * Math.log2(f / note.frequency)
        expect(cents.abs).to be < 1, "#{name} #{n}: #{f.round(3)} Hz, #{cents.round(3)} cents" # (measured within 0.1)
      end
    end
  end

  it 'falls onto the note from punch above it over the sweep' do
    # (the frequency of each cycle of the plain ring, from upward zero
    # crossings)
    cycles = ->(x) {
      zc = (1...x.size).select { |k| x[k - 1] < 0 && x[k] >= 0 }
      zc.each_cons(2).map { |p, q| rate.to_f / (q - p) }
    }
    f = s::E3.frequency
    up = cycles.(samples(s.bass808(s::E3, **plain, punch: 1.0, sweep: 0.1), 30))
    expect(up[0]).to be > 1.6 * f # (an octave up at the strike, falling: measured 284 Hz)
    expect(up.first(10)).to eq(up.first(10).sort.reverse)
    expect(up[60]).to be_within(0.5).of(f)
    flat = cycles.(samples(s.bass808(s::E3, **plain, punch: 0), 30))
    expect(flat[0]).to be_within(1).of(f)
  end

  it 'plays the 808 kick on a note at the kick\'s settings' do
    clip = s.seq(s::E1).n1
    kick = s::Drums::TR808::VOICES[:kick]
    a = samples(s.bass808(clip, **plain, punch: kick[:sigh], sweep: s::Drums::TR808::Build::KICK_SWEEP, decay: kick[:decay], release: kick[:decay],
      click: 1, tone: kick[:tone]), 90)
    t = clip.notes.trigger
    b = samples(s::Drums::TR808::Build.kick(t, tune: s::E1.frequency, decay: kick[:decay], tone: kick[:tone], sigh: kick[:sigh], level: 1), 90)
    expect(a.abs.max).to be > 0.3
    expect((a - b).abs.max).to be < 1e-4 # (-80 dB: a float32 glide frequency and decay node instead of numbers)
  end

  it 'rings over decay while held and over release after the note' do
    x = samples(s.bass808(s.seq(s::E2.n2, s::R.n2), **plain, decay: 3, release: 0.3), 120)
    held = (level(x, 0.7, 0.8) - level(x, 0.1, 0.2)) / 0.6
    expect(held).to be_within(2).of(-20) # (60 dB in 3 s)
    released = (level(x, 1.15, 1.2) - level(x, 1.05, 1.1)) / 0.1
    expect(released).to be_within(20).of(-200) # (60 dB in 0.3 s)
  end

  it 'glides into slides without a new strike, or strikes them with legato: false' do
    clip = s.seq((~s::E1).n4, s::A1.n2) # (E1 slides into A1 at 0.5 s)
    legato = samples(s.bass808(clip, **plain, glide: 0.1, legato: true), 60)
    always = samples(s.bass808(clip, **plain, glide: 0.1, legato: false), 60)
    before = level(legato, 0.47, 0.49)
    expect(level(legato, 0.51, 0.53)).to be_within(1).of(before) # (rings on)
    expect(level(always, 0.51, 0.53)).to be > before + 3 # (struck again)
    [legato, always].each { |x| expect(frequency(x, s::A1.frequency, 0.7, 0.95)).to be_within(0.05).of(s::A1.frequency) }
    expect(frequency(legato, 47, 0.53, 0.58)).to be_between(s::E1.frequency + 1, s::A1.frequency - 1) # (on the way)
  end

  # (the maintainer, 2026-12-27, of the trap 808: "slides and strikes" is good)
  it 'strikes the joined notes of :trap_808 and :dirty_808, and rings on through those of the others' do
    said = described_class.presets.to_h { |n| [n, described_class.settings(n)[:legato]] }
    expect(said).to include(trap_808: false, dirty_808: false, jungle_808: true, clean_808: true)
    clip = s.seq(s::E1, s::E1, s::E1, s::E1).n8.legato(1)
    struck = samples(s.bass808(clip, **plain, glide: 0.1, legato: false), 60)
    long = samples(s.bass808(clip, **plain, glide: 0.1, legato: true), 60)
    expect(level(struck, 0.76, 0.85)).to be_within(1.5).of(level(struck, 0.01, 0.1))
    expect(level(long, 0.76, 0.85)).to be < level(long, 0.01, 0.1) - 6
  end

  # (it was offered and struck nothing, and turned off took the glide away)
  it 'strikes joined notes or not as :"b/synth/legato" is turned, as `with` says it, and a set keeps it' do
    sessions = []
    make = -> { s.rewind; s.seed(1); sessions << s::Session.new(output: s::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true); sessions.last }
    within = ->(x, line) { s::Session.with_context(session: x) { s.module_eval(line) } }
    render = ->(x) { Numo::SFloat.hstack(Array.new(120) { x.process_buffer[0].dup }) }
    playing = ->(with) { "track :b, seq(E1, G1, A1, E1).n8.legato(1).loop, L.inst.#{with}; bg :b, on: :now" }
    described_class.preset_names.each do |name|
      said = described_class.settings(name)[:legato]
      within.(turned = make.(), playing.(name))
      turned.process_buffer
      within.(turned, "turn :\"b/synth/legato\", #{!said}")
      heard = render.(turned)
      within.(with = make.(), playing.("#{name}.with(legato: #{!said})"))
      with.process_buffer
      expect((heard - render.(with)).abs.max).to eq(0), name.to_s
      within.(plain = make.(), playing.(name))
      plain.process_buffer
      expect((heard - render.(plain)).abs.max).to be > 0.1, name.to_s

      loaded = [turned, with, plain].map { |x|
        text = s::GraphIO.dump(x.arrangement, name: 'set')
        s::GraphIO.load(text, session: (l = make.()))
        within.(l, 'bg :b, on: :now')
        render.(l)
      }
      expect((loaded[0] - loaded[1]).abs.max).to eq(0), name.to_s
      expect((loaded[0] - loaded[2]).abs.max).to be > 0.1, name.to_s
    end
  ensure
    sessions.each(&:close)
    s.rewind
  end

  # (`with` made a knob of each setting given, and a choice has no number: it
  # raised on a track, `shaper:` too)
  it 'takes a choice from the library on a track, and a set keeps it' do
    session = -> { s::Session.new(output: s::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true) }
    level = ->(x) { Numo::SFloat.hstack(Array.new(240) { x.process_buffer[0].dup })[-24_000..].abs.max }
    a, b = session.call, session.call
    line = ->(with) { "track :b, seq(E1, E1, E1, E1).n8.legato(1).loop, L.inst.jungle_808#{with}; bg :b" }
    s::Session.with_context(session: a) { s.module_eval(line.('.with(legato: false, shaper: :fold)')) }
    s::Session.with_context(session: b) { s.module_eval(line.('')) }
    text = s::GraphIO.dump(a.arrangement, name: 'set')
    expect(level.(a)).to be > 1.5 * level.(b)
    expect(text).to include('jungle_808.with(legato: false, shaper: :fold)')
    s::GraphIO.load(text, session: (c = session.call))
    expect(s::GraphIO.dump(c.arrangement, name: 'set')).to include('jungle_808.with(legato: false, shaper: :fold)')
  ensure
    [a, b, c].compact.each(&:close)
    s.rewind
  end

  # A strike while the last note rings plays on the other ring and chokes
  # the first (CHOKE), so the new note starts as cleanly as the first: a
  # resonator restarted mid-cycle jumped by about 0.36 here
  it 'strikes a note while the last one rings without a click' do
    x = samples(s.bass808(s.seq(s::E1.n4, s::E1.n4, s::G1.n4), **plain), 120)
    first = step(x, 0, 0.01)
    [0.5, 1.0].each { |t| expect(step(x, t - 0.005, t + 0.01)).to be < 2 * first + 0.01, "at #{t} s" }
    expect(level(x, 0.5, 0.52)).to be_within(1).of(level(x, 0, 0.02)) # (each strike at its own level)
  end

  it 'adds harmonics with drive' do
    h3 = ->(x, f) {
      seg = x[(0.3 * rate).to_i...(1.3 * rate).to_i]
      sp = Numo::Pocketfft.rfft(seg * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(rate).seq * 2 * Math::PI / rate))).abs
      bin = ->(k) { sp[((k * f).round - 2)..((k * f).round + 2)].max }
      20 * Math.log10(bin.(3) / bin.(1))
    }
    clean = samples(s.bass808(s.seq(s::E1).n1, drive: 0, shaper: :soft, cutoff: 0), 90)
    dirty = samples(s.bass808(s.seq(s::E1).n1, drive: 0.9, shaper: :soft, cutoff: 0), 90)
    expect(h3.(clean, s::E1.frequency)).to be < -80
    expect(h3.(dirty, s::E1.frequency)).to be > -30
    expect(h3.(samples(s.bass808(s.seq(s::E1).n1, :dirty_808), 90), s::E1.frequency)).to be > -30
  end

  # melodic-808-2 (the maintainer on dirty_808: "maybe we need to try
  # different clipping or waveshaping options"): the drive stage's shapers
  # by harmonic profile on a held E1 (0.1-0.6 s, drive 0.9 unless given)
  it 'drives through other shapers' do
    profile = ->(shaper, drive = 0.9) {
      x = samples(s.bass808(s.seq(s::E1).n1, :dirty_808, shaper: shaper, drive: drive, level: 1), 40)
      seg = x[(0.1 * rate).to_i...(0.6 * rate).to_i]
      sp = Numo::Pocketfft.rfft(seg * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(seg.size).seq * 2 * Math::PI / seg.size))).abs
      bin = ->(k) { b = (k * s::E1.frequency * seg.size / rate).round; sp[(b - 2)..(b + 2)].max }
      (2..5).to_h { |k| [k, 20 * Math.log10(bin.(k) / bin.(1))] }
    }
    soft = profile.(:soft)
    expect(soft[2]).to be < -60 # (symmetric: odd harmonics only)
    expect(soft[3]).to be > -20
    triode = profile.(:triode)
    expect(triode[2]).to be > -30 # (the tube curve's second harmonic)
    expect(triode[3]).to be > -30
    expect(profile.(:fold, 0.4)[3]).to be > -30
    fuzz = profile.(:fuzz)
    expect(fuzz[3]).to be > -20
    expect(fuzz[2]).to be < -60

    # (at drive 0 the fold passes a ring under full scale untouched, as the
    # soft clipper does under its threshold)
    a = samples(s.bass808(s.seq(s::E1).n1, :clean_808, level: 1), 30)
    b = samples(s.bass808(s.seq(s::E1).n1, :clean_808, level: 1, shaper: :fold), 30)
    expect((a - b).abs.max).to be < 1e-3
  end

  # melodic-808-2: keytrack (dB per octave from E2) evens out a line
  # spanning octaves; punch goes as far as a zap (20: over four octaves up)
  it 'strikes louder or quieter by octave with keytrack, and zaps with a big punch' do
    peak = ->(note, k) { 20 * Math.log10(samples(s.bass808(s.seq(note).n1, **plain, keytrack: k), 10).abs.max) }
    expect(peak.(s::E1, -3) - peak.(s::E1, 0)).to be_within(0.1).of(3)
    expect(peak.(s::E3, -3) - peak.(s::E3, 0)).to be_within(0.1).of(-3)
    expect(peak.(s::E2, -3) - peak.(s::E2, 0)).to be_within(0.01).of(0)
    # (a slide keeps the level it was struck at: E1's +6 dB, not E3's -6)
    slid = [-6, 0].map { |k| samples(s.bass808(s.seq((~s::E1).n4, s::E3.n2), **plain, keytrack: k, glide: 0.05, legato: true), 60) }
    expect(level(slid[0], 0.6, 0.62) - level(slid[1], 0.6, 0.62)).to be_within(0.5).of(6)

    x = samples(s.bass808(s::E2, **plain, punch: 20), 10)
    zc = (1...x.size).select { |k| x[k - 1] < 0 && x[k] >= 0 }
    expect(rate.to_f / (zc[1] - zc[0])).to be > 15 * s::E2.frequency
    expect(described_class.preset_params[:punch].check(20)).to eq(20)

    # Intervals (the maintainer: "Frequency multiple by default, but
    # accepting .st, .cents, etc"): their ratio less 1
    expect(samples(s.bass808(s::E2, **plain, punch: 12.st), 10)).to eq(samples(s.bass808(s::E2, **plain, punch: 1), 10))
    expect(samples(s.bass808(s::E2, **plain, punch: 1.oct), 10)).to eq(samples(s.bass808(s::E2, **plain, punch: 1), 10))
    cents = samples(s.bass808(s::E2, **plain, punch: 700.cents), 10)
    expect((cents - samples(s.bass808(s::E2, **plain, punch: 2**(7 / 12.0) - 1), 10)).abs.max).to be < 1e-6
    g = s.bass808(s.seq(s::E2).n2, punch: 7.st)
    expect(g.to_ruby(inputs: { midi: s.seq(s::E2).n2 })).to include('punch: 7.st')
  end

  # melodic-808-3 (the maintainer: "Some of my 808ish samples ring maybe
  # 30-150 cents sharp ... and then settle into the true root over
  # 400-1000ms"): settle and settle_time, after the strike's fast fall
  it 'rings sharp and settles onto the note with settle' do
    x = samples(s.bass808(s.seq(s::E2).n1, **plain, punch: 0, settle: 100, settle_time: 0.8), 110)
    zc = (1...x.size).filter_map { |k| k - 1 + x[k - 1] / (x[k - 1] - x[k]) if x[k - 1] < 0 && x[k] >= 0 }
    cents = ->(t) { i = zc.index { |z| z / rate >= t }; 1200 * Math.log2(rate * 4 / (zc[i + 4] - zc[i]) / s::E2.frequency) }
    expect(cents.(0.02)).to be_between(70, 100)
    expect(cents.(0.3)).to be_between(5, 50) # (measured +23)
    expect(cents.(0.9).abs).to be < 0.5
    expect(cents.(0.05)).to be > cents.(0.2)

    # (bass808-2: settle_curve shapes it; 0 falls evenly in cents)
    even = samples(s.bass808(s.seq(s::E2).n1, **plain, punch: 0, settle: 100, settle_time: 0.8, settle_curve: 0), 110)
    ez = (1...even.size).filter_map { |k| k - 1 + even[k - 1] / (even[k - 1] - even[k]) if even[k - 1] < 0 && even[k] >= 0 }
    i = ez.index { |z| z / rate >= 0.3 }
    expect(cents.(0.3)).to be < 1200 * Math.log2(rate * 4 / (ez[i + 4] - ez[i]) / s::E2.frequency) - 20 # (curve 30: +23; even: about +60)
  end

  # melodic-808-3 ("with a gentle low-pass after would do it"; "Needs less
  # drive at higher notes"): cutoff after the drive stage, drive_track
  it 'softens the drive stage with cutoff, and drives high notes less with drive_track' do
    hi = ->(x) { level(MB::Sound::Filter::FilterChain.new(*2.times.map { MB::Sound::Filter::Cookbook.new(:highpass, rate, 3000, quality: 0.7) }).process(Numo::SFloat.cast(x)).then { |y| Numo::DFloat.cast(y) }, 0.1, 0.5) }
    open = samples(s.bass808(s.seq(s::E1).n1, :dirty_808, cutoff: 0, level: 1), 40)
    soft = samples(s.bass808(s.seq(s::E1).n1, :dirty_808, cutoff: 1000, level: 1), 40)
    expect(hi.(soft)).to be < hi.(open) - 20

    h3 = ->(x, f) {
      seg = x[(0.1 * rate).to_i...(0.6 * rate).to_i]
      sp = Numo::Pocketfft.rfft(seg * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(seg.size).seq * 2 * Math::PI / seg.size))).abs
      bin = ->(k) { b = (k * f * seg.size / rate).round; sp[(b - 2)..(b + 2)].max }
      20 * Math.log10(bin.(3) / bin.(1))
    }
    flat = samples(s.bass808(s.seq(s::E4).n1, :clean_808, drive: 0.6, level: 1), 40)
    tracked = samples(s.bass808(s.seq(s::E4).n1, :clean_808, drive: 0.6, drive_track: -12, level: 1), 40)
    expect(h3.(tracked, s::E4.frequency)).to be < h3.(flat, s::E4.frequency) - 6
  end

  it 'plays a pitch, either argument order, an entry, and its audition' do
    expect(samples(s.bass808(s::E1), 30).abs.max).to be > 0.1
    expect(samples(s.bass808(:dirty_808, s::A1), 30)).to eq(samples(s.bass808(s::A1, :dirty_808), 30))
    expect(samples(s.melodic808(28), 30)).to eq(samples(s.bass808(s::E1), 30))
    expect(samples(s::L.inst.jungle_808.(s.seq(s::E1).n4), 30).abs.max).to be > 0.1
    pl = s::Playable.graph(s::L.inst.clean_808)
    expect(pl.description).to start_with('L.inst.clean_808 playing an 808 line')
  end

  it 'records, saves, and loads as written' do
    clip = s.seq(s::E1.n4, (~s::G1).n4, s::A1.n2)
    g = s.bass808(clip, :jungle_808, decay: 2)
    expect(g.to_ruby(inputs: { midi: clip })).to include('bass808(midi, :jungle_808, decay: 2')
    doc = s::GraphIO.dump(g, inputs: { midi: clip })
    expect(doc).to match(/bass808\(midi, :jungle_808, decay: 2, seed: drawn_seed\(\d+\)\)/)
    a = samples(s.bass808(clip, :jungle_808, decay: 2))
    b = samples(s::GraphIO.load(doc, inputs: { midi: clip }))
    expect(b).to eq(a)
  end

  it 'plays on a track with its settings as knobs' do
    clip = s.seq(s::E1.n4, (~s::G1).n4, s::A1.n2)
    out = s::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    session = s::Session.new(output: out, realtime: false)
    s::Session.with_context(session: session) do
      s.track(:bass, clip, s::L.inst.dirty_808)
      expect(session.knobs[:"bass/drive"].value).to eq(described_class.preset_settings(:dirty_808)[:drive])
      expect(session.knobs.keys).to include(:"bass/decay", :"bass/glide", :"bass/punch", :"bass/click", :"bass/settle", :"bass/settle_time", :"bass/settle_curve")
      expect(session.knobs.keys).not_to include(:"bass/retrigger", :"bass/level")
      s.bg(:bass, clip)
    end
    60.times { session.process_buffer }
    expect(Numo::DFloat.cast(out.captured[0]).abs.max).to be > 0.05
  ensure
    session&.close
  end

  it 'plays the same with knobs at its settings as with the numbers' do
    clip = s.seq(s::E1.n4, (~s::G1).n4, s::A1.n4, s::E1.n4)
    params = described_class.preset_entry(:dirty_808).params
    knobs = described_class::KNOB_PARAMS.to_h { |k| [k, s::GraphNode::Knob.new(k, params[k].default, range: params[k].range)] }
    a = samples(s.bass808(clip, :dirty_808), 120)
    b = samples(s.bass808(clip, :dirty_808, **knobs), 120)
    expect(a.abs.max).to be > 0.1
    expect((a - b).abs.max).to be < 1e-4 # (knobs are float32)
  end

  # (:clean_808 and :jungle_808 had cutoff 0, "none", which a track made a
  # knob: a filter at 0 Hz, 44 dB down)
  it 'plays every preset on a track as loud as its code' do
    play = ->(&block) {
      MB::Sound.rewind
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 1, buffer_size: 800)
      session = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      MB::Sound::Session.with_context(session: session) { MB::Sound.instance_exec(&block) }
      60.times { session.process_buffer }
      session.close
      level(Numo::DFloat.cast(out.captured[0]), 0, 1)
    }
    clip = MB::Sound.seq(MB::Sound::C2.n2)
    described_class.preset_names.each do |name|
      code = play.() { track(:t, clip) { |c| bass808(c, name) }; bg :t }
      expect(code).to be > -40
      expect(play.() { track(:t, clip, name); bg :t }).to be_within(0.1).of(code), name.to_s
    end
  end

  it 'gives the same samples at other buffer sizes' do
    clip = s.seq(s::E1.n8, s::E1.n8, (~s::G1).n8, s::A1.n8, s::R.n4, s::D2.n8, s::C2.n8).loop
    expect_invariant(-> { s.bass808(clip, :dirty_808) }, seconds: 2.1, tolerance: 1e-4)
  end

  it 'comes from library files' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'basses.rb'), <<~RUBY)
        library 12
        bass808 :long_808, decay: 8, glide: 0.2, tags: %i[long]
      RUBY
      old = ENV['MB_SOUND_PRESETS']
      begin
        ENV['MB_SOUND_PRESETS'] = dir
        MB::Sound::Library.reload!
        e = s::L.inst.long_808
        expect(e).to have_attributes(family: :bass808, settings: { decay: 8, glide: 0.2 })
        clip = s.seq(s::E1).n2
        expect(samples(e.(clip))).to eq(samples(s.bass808(clip, decay: 8, glide: 0.2)))
      ensure
        ENV['MB_SOUND_PRESETS'] = old
        MB::Sound::Library.reload!
      end
    end
  end

  # Levels: the louder of the Bench's two bass phrases (the 16th riff) at
  # about -12 LUFS before the master, the library's instrument level
  described_class.preset_names.each do |name|
    it "plays #{name} at about -12 LUFS before the master" do
      mat = MB::Sound::Library::Bench.phrase(:bass_riff)
      MB::Sound.bpm(mat.bpm)
      x = samples(s.bass808(mat.build, name), (8 * rate / 800.0).ceil) # (two bars twice at 120 BPM)
      lufs = MB::Sound.loudness([x, x]).integrated
      expect(lufs).to be_within(0.5).of(-12), "#{name}: #{lufs.round(2)} LUFS"
    end
  end
end

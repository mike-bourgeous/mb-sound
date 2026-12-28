# What reads a drawn curve: by the units of its x, or by where it stands
# (the maintainer, 2026-12-26: "Can curves use units as keys?  E.g.
# Curve[0.bars => 200.hz, 8.bars => 6000.hz]?", and an error unless `.fit` is
# written, "with a dim-text pointer to use .fit if it is omitted").
RSpec.describe 'What reads a drawn curve', :aggregate_failures do
  let(:curve) { MB::Sound::Curve }

  def ruby(code) = MB::Sound.module_eval(code, __FILE__, __LINE__)

  def input(*values) = MB::Sound::ArrayInput.new(data: [Numo::SFloat.cast(values)])

  def session(size = 800)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                               realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    (@sessions ||= []) << s
    s
  end

  after { @sessions&.each(&:close) }

  def run(s, code) = MB::Sound::Session.with_context(session: s) { ruby(code) }

  # +frames+ of what +script+ ([frames, code]) plays.
  def play(size, *script)
    s = session(size)
    run(s, 'bg :song, 0.constant, on: :now, fade: 0')
    out = []
    script.each do |frames, code|
      run(s, code) if code
      n = 0
      while n < frames
        out << s.process_buffer[0].dup
        n += out.last.length
      end
    end
    SpecBuffers.join(out)
  end

  # The voice's +code+ for each of +notes+, in the middle of the note.
  def keys(notes, code)
    y = ruby("seq(#{notes.join(', ')}).n4.synth(voices: 1) { |v| #{code} }").sample(24_000 * notes.length)
    notes.each_index.map { |i| y[24_000 * i + 12_000] }
  end

  describe 'units on x' do
    it 'are of one kind, a first 0 needing none where time or octaves start there' do
      {
        'Curve[0 => 200.hz, 8.bars => 6000.hz]' => [:bars, 0.0..8.0],
        'Curve[0.bars => 0, 1.n8 => 1, 3.beats => 0]' => [:bars, 0.0..0.75],
        'Curve[0 => 0, 250.ms => 1, 2.seconds => 0]' => [:seconds, 0.0..2.0],
        'Curve[C2 => 0, C4 => 1, C6 => 2]' => [:key, -2.0..2.0],
        'Curve[-2.oct => 0, 0 => 1, 12.st => 2]' => [:key, -2.0..1.0],
        'Curve[-60.db => -60.db, 0.db => -12.db]' => [:db, -60.0..0.0],
        'Curve[0 => 0, 1 => 1]' => [nil, 0.0..1.0],
      }.each { |code, (unit, domain)| expect([ruby(code).x_unit, ruby(code).domain]).to eq([unit, domain]), code }
      expect(ruby('Curve[C4.frequency.hz => 0, (C4.frequency * 2).hz => 1]').domain.end).to be_within(1e-9).of(1)
      expect(ruby('Curve[0 => 0, 1.bar => 1, 2.bars => 0.5]').(1.5)).to eq(0.75)
    end

    it 'print, save, and load as typed, .fit with them' do
      [
        'Curve[0 => 200.hz, 8.bars => 6000.hz]', 'Curve[0.bars => 0, 3.n8 => [1, 0.5], 1.bar => 0, curve: :through]', 'Curve[0 => [0, :hold], 2.beats => [1, -1, :through], 1.bar => 0]',
        'Curve[0 => 0, 2.seconds => 1]', 'Curve[C2 => -1, C4 => 0, C6 => 0.5].fit', 'Curve[-60.db => -60.db, 0.db => -12.db]',
        'Curve[(-2).oct => 0, 0 => 1, 7.st => 2]', 'Curve[0 => 0, 1 => 1, curve: :through].fit',
      ].each do |text|
        c = ruby(text)
        expect([c.to_ruby, ruby(c.to_ruby)]).to eq([text, c])
        line = "0.5.hz.phasor.aease(#{c.fit.to_ruby})"
        loaded = MB::Sound::GraphIO.load("graph #{MB::Sound::GraphIO::FORMAT}\n#{line}\n")
        expect(loaded.to_ruby).to include(line)
        expect(MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(loaded)).to_ruby).to include(line)
      end
    end

    it 'says what is wrong with them' do
      {
        'Curve[0 => 0, 8.bars => 1, 4.seconds => 2]' => /all of one kind \(got bars and seconds: 0, 8\.bars, 4\.seconds\)/,
        'Curve[1 => 0, 8.bars => 1]' => /1 needs a unit beside 8\.bars/,
        'Curve[0 => 0, C4 => 1]' => /0 needs a unit beside C4 \(notes and Hz have no 0/,
        'Curve[0 => 0.db, -20.db => -30.db]' => /0 needs a unit/,
        'Curve[0.hz => 0, 200.hz => 1]' => /frequency above 0/,
        'Curve[bar(1) => 0, bar(9) => 1]' => /tween\(bar\(1\) => 0\.2/,
      }.each { |code, message| expect { ruby(code) }.to raise_error(ArgumentError, message), code }
    end
  end

  describe '.fit, and the error without it' do
    it 'refuses a curve that the place cannot read, with the same call and .fit in it, which runs' do
      s = session
      run(s, 'knob :scrub, 64, range: 0..127')
      [
        'knob(:scrub).aease(Curve[0.bars => 200.hz, 8.bars => 6000.hz])', '110.hz.wavetable(Curve[0 => 0, 4 => 1, 8 => 0])',
        '110.hz.wavetable(Curve[0 => 200.hz, 0.5 => 900.hz, 1 => 200.hz])', 'noise.tremolo(1.n4, shape: Curve[0 => 0, 1.bar => 0.5], depth: 0)', 'Curve[C2 => 0, C6 => 1].lfo', 'Curve[0 => 0, 8 => 1].lfo(2.hz)',
        '1.hz.lfo.around(800.hz, 1.oct, curve: Curve[0 => 0, 1.bar => 0.5])', '0.5.constant.aease(Curve[0 => 0, 1.bar => 1], in: 0..5)',
        'noise.trem(1.n4, shape: Curve[0 => 0, 1.bar => 0.5])', 'noise.shape_curve(Curve[0 => 0, 1.bar => 0.5])', '110.hz.sine.ease(Curve[-60.db => 0, 0.db => 1])', '0.5.constant.ease(Curve[0 => 0, 1.bar => 1])',
      ].each do |code|
        error = (run(s, code); nil) rescue $!
        expect(error).to be_a(curve::Misread), code
        fitted = error.hint(code)[/: (.*)\z/, 1]
        expect(fitted).to include('.fit')
        expect(fitted.sub('.fit', '')).to start_with(code.delete_suffix(')')) unless fitted.include?('.lfo')
        expect(run(s, fitted).sample(800)).to be_a(Numo::SFloat), fitted
        # (what it says where the line isn't known names the call too)
        expect(error.hint).to include('.fit').and include(error.call.to_s)
      end
    end

    it 'prints it dim in the console, from the line typed, names and all' do
      code = 'bg :é, 110.hz.saw.lp4(110.hz.wavetable(wave))'
      error = (ruby('110.hz.wavetable(Curve[0 => 0, 2 => 1])') rescue $!)
      text = MB::Sound::ErrorFormat.console(error, color: true, code: code)
      expect(text.lines.last).to eq("\e[2mto stretch it over a cycle: bg :é, 110.hz.saw.lp4(110.hz.wavetable(wave.fit))\e[0m")
      # (whatever stands for the curve)
      { 'x.wavetable(true ? a : nil)' => '(true ? a : nil).fit', 'x.wavetable(a || b)' => '(a || b).fit', 'x.wavetable(a >> b)' => '(a >> b).fit',
        'x.wavetable(Curve[0 => 0, 2 => 1])' => 'Curve[0 => 0, 2 => 1].fit', 'x.wavetable(@a)' => '@a.fit', 'x.wavetable(s.wave)' => 's.wave.fit' }.each do |line, fitted|
        expect(error.hint(line)).to end_with("x.wavetable(#{fitted})")
      end
      expect(error.hint('x.wavetable(*a)')).to end_with('.wavetable(Curve[0 => 0, 2 => 1].fit)')
      shape = (ruby('noise.tremolo(4, shape: Curve[0 => 0, 2 => 1])') rescue $!)
      expect(shape.hint('shape = wave; noise.tremolo(4, shape:)')).to end_with('.tremolo(shape: Curve[0 => 0, 2 => 1].fit)')
      second = (ruby('wavetable_of(:sine, Curve[0 => 0, 2 => 1])') rescue $!)
      expect(second.hint('wavetable_of(:sine, wave)')).to end_with('wavetable_of(:sine, wave.fit)')
      ['noise.tremolo(4, law: Curve[0 => 0, 1.bar => 1])', 'MB::Sound::Gesture.new([[0, 1], [9, 2]], shapes: [Curve[0 => 0, 1.bar => 1], nil])'].each do |line|
        expect { ruby(line) }.to raise_error(curve::Misread), line
      end
      # (not the line's: twice there, or somewhere else)
      ['110.hz.wavetable(a) + 220.hz.wavetable(b)', 'demo :x', "a = 1\nplay 110.hz.wavetable(a)", 'broken('].each do |other|
        expect(error.hint(other)).to end_with('wavetable(Curve[0 => 0, 2 => 1].fit)')
      end
      begin
        MB::Sound.live = true
        expect { MB::Sound.live_error(error) }.to output(/live mode: ignored\)\n\e\[2mto stretch it/).to_stderr
      ensure
        MB::Sound.live = false
      end
      expect(error.full_message(highlight: false)).to include('to stretch it over')
    end

    it 'says so where .fit cannot help, naming both' do
      {
        '1.constant.around(0, 1, curve: Curve[0 => 0, 1.bar => 1])' => /bars.*around reads a signal, and \.fit can't tell how far/,
        '1.constant.ease(Curve[0 => 0, 4 => 1].fit)' => /can't tell how far a signal goes/,
        '1.constant.ease(Curve[0 => 0, 1.bar => 1].fit)' => /bars.*ease can't tell how far a signal goes.*in: 0\.\.1/,
        'Curve[C2 => 0, C6 => 1].fit.lfo' => /notes.*lfo\(1\.bar\)/,
        '110.hz.sine.tremolo(3, shape: Curve[0 => 3.hz, 1 => 3.hz].fit)' => /flat/,
        'noise.compand(Curve[0 => 0, 1.bar => 1].fit)' => /levels in dB both ways.*its x are bars/,
      }.each { |code, message| expect { ruby(code) }.to raise_error(ArgumentError, message), code }
    end

    it 'stretches x over what the place has, and y only where it must' do
      s = session
      run(s, 'knob :scrub, 64, range: 0..128')
      expect(run(s, 'knob(:scrub).aease(Curve[0.bars => 100.hz, 8.bars => 6400.hz].fit)').sample(1)[0]).to be_within(0.01).of(800)
      expect(input(-1, 0, 3).aease(ruby('Curve[0 => 0, 8.bars => 1].fit'), in: -1..3).sample(3).to_a).to eq([0, 0.25, 1])
      expect(ruby('1.hz.lfo.at(2..6).around(0, 1, curve: Curve[0 => 0, 8.bars => 1].fit)').sample(12_001)[12_000]).to be_within(1e-4).of(1)
      # (a knob by its travel, and over the range it has by now)
      run(s, 'knob :sweep, 632.4555, range: 20..20_000, curve: :exp; knob :low, 500, range: 0..1000, unit: "Hz"')
      halves = %w[sweep low].map { |k| run(s, "knob(:#{k}).aease(Curve[0 => 0, 8.bars => 1].fit)") }
      halves.each { |n| expect(n.sample(1)[0]).to be_within(1e-3).of(0.5) }
      run(s, 'knob :low, 500, range: 0..2000, unit: "Hz"')
      expect(halves[1].sample(1)[0]).to be_within(1e-3).of(0.25)
      # Hz by octaves
      c = ruby('Curve[0 => 100.hz, 1 => 400.hz, 2 => 1600.hz]').leveled(-1.0, 1.0)
      expect([0, 0.5, 0.75, 1].map { |x| c.(x).round(9) }).to eq([-1, 0, 0.5, 1])
      expect(curve.from(ruby('Curve[0 => 5, 2.bars => 7, 4.bars => 9].fit')).(0.25)).to be_within(1e-12).of(0.25)
      expect { curve.from(ruby('Curve[0 => 0, 2.bars => 1]')) }.to raise_error(curve::Misread, /goes from 0 to 1/)
    end
  end

  # (what a tween reads it by, at its clock's place)
  describe 'at a place: curve.at' do
    it 'takes a place as its points have them, or a number of what they count, and arrays' do
      c = ruby('Curve[0 => 100.hz, 2.bars => 400.hz, 4.bars => [100.hz, 50.hz]]')
      expect([c.at(ruby('1.bar')), c.at(3r), c.at(9), c.at(-1)].map { |v| v.round(6) }).to eq([200, 200, 50, 100])
      expect(c.at(Numo::DFloat[0, 1, 9]).to_a.map { |v| v.round(6) }).to eq([100, 200, 50])
      expect(ruby('Curve[C2 => 0, C4 => 1].at(C3)')).to eq(0.5)
      expect(ruby('Curve[-20.db => -30.db, 0.db => -10.db].at(-10.db)')).to be_within(1e-9).of(0.1)
      expect(ruby('Curve[0 => 0, 2 => 1].at(1)')).to eq(0.5)
      expect(curve[:quad].at(0.5)).to eq(0.25)
      expect(curve[:quad].at(1.5, round: true)).to eq(0.25)
      expect { c.at(ruby('2.seconds')) }.to raise_error(ArgumentError, /x are bars \(got 2\.seconds\)/)
      expect { ruby('Curve[0 => 0, 1 => 1].at(1.bar)') }.to raise_error(ArgumentError, /plain numbers/)
    end

    it 'holds its ends, or goes round from 0 with its joiners told, in any order and as one' do
      c = ruby('Curve[0.5 => 0.2, 1 => 1, 3 => -0.8, 4 => [0.2, 0.7], curve: :through]')
      expect([c.at(0), c.at(9)]).to eq([0.2, 0.7])
      random = Random.new(3)
      x = Numo::DFloat.cast(Array.new(500) { random.rand(-9.0..30.0) })
      y = c.at(x, round: true)
      x.length.times.to_a.shuffle(random: random).each { |i| expect(c.at(x[i], round: true)).to be_within(1e-9).of(y[i]) }
      expect(c.at(4 * 10**9 + 1, round: true)).to eq(1) # (a long song)
      loop = ruby('Curve[0 => 0, 1.n4 => 1, 1.n2 => [0, :hold]]')
      expect(['1.n2', '3.n4', '1.n1'].map { |t| loop.at(ruby(t), round: true) }).to eq([0, 1, 0])
      # (on the points too, where arrays and numbers have to agree)
      steps = ruby('Curve[0 => [0, :hold], 1.n8 => [1, :hold], 3.n8 => [2, :hold], 3.n4 => 0]')
      grid = (-80..4000).map { |i| i / 8r }
      expect(steps.at(Numo::DFloat.cast(grid), round: true).to_a).to eq(grid.map { |v| steps.at(v, round: true) })
      expect(steps.at([ruby('1.n8'), ruby('1.n2')])).to eq(Numo::DFloat[1, 2])
      expect { ruby('Curve[-1 => 0, 1 => 1]').at(0, round: true) }.to raise_error(ArgumentError, /from 0 to a last x/)
    end
  end

  it 'keeps the notes and frequencies it was drawn with in another tuning, in every form of it' do
    c = ruby('Curve[0 => [A4, :hold], 1 => A5]')
    k = ruby('Curve[220.hz => 0, 880.hz => 1]')
    domain = k.domain
    MB::Sound.tuning(a4: 220)
    forms = [c, c.fit, c.closed, c.cycle, c.progress]
    expect(forms.map { |f| f.at(0).round(6) }).to all(eq(440))
    expect(c.at(1, round: true).round(6)).to eq(440)
    expect(k.fit.domain).to eq(domain)
  ensure
    MB::Sound.tuning(a4: 440)
  end

  describe 'a key' do
    it 'reads notes from its octaves, its frequency, and its number alike' do
      %w[v.keytrack v.freq v.number].each do |source|
        got = keys(%w[C1 C3 C4 C5 C7], "#{source}.aease(Curve[C2 => -1, C4 => 0, C6 => 0.5])")
        got.zip([-1, -0.5, 0, 0.25, 0.5]).each { |a, b| expect(a).to be_within(1e-5).of(b), source }
      end
      got = keys(%w[C2 C4 C6], 'v.keytrack.around(800.hz, 1.oct, curve: Curve[C2 => -1, C4 => 0, C6 => 0.5])')
      got.zip([400, 800, 800 * 2**0.5]).each { |a, b| expect(a).to be_within(0.01).of(b) }
      expect(keys(%w[C2 C4], 'v.keytrack.aease(Curve[(-2).oct => -1, 0 => 0])').map { |v| v.round(6) }).to eq([-1, 0])
      expect(keys(%w[A4], 'v.freq.ease(Curve[220.hz => 0, 880.hz => 1])')[0]).to be_within(1e-4).of(0.5)
    end

    it 'keeps plain x the numbers of what it reads' do
      expect(keys(%w[A4], 'v.freq.aease(Curve[0 => 0, 880 => 1])')[0]).to be_within(1e-6).of(0.5)
      expect(keys(%w[C5], 'v.keytrack.aease(Curve[-2 => 0, 2 => 1])')[0]).to be_within(1e-6).of(0.75)
    end
  end

  describe 'a wave: pitch.wavetable(curve)' do
    let(:rate) { 48_000 }

    # The harmonics of 100 Hz in a second of +node+, 0 the DC.
    def harmonics(node, count)
      power = Numo::Pocketfft.rfft(Numo::DFloat.cast(node.sample(48_000))).abs / 24_000
      Array.new(count) { |h| power[h * 100] }
    end

    it 'plays the drawing without its DC, as loud as the library\'s tables' do
      wave = 'Curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0]'
      h = harmonics(ruby("100.hz.wavetable(#{wave})"), 6)
      c = ruby(wave)
      x = (Numo::DFloat.new(48_000).seq + 0.5) / 48_000
      drawn = Numo::Pocketfft.rfft(c.map(x)).abs / 24_000
      expect(h[0]).to be < 1e-5
      (2..5).each { |k| expect(h[k] / h[1]).to be_within(1e-3).of(drawn[k] / drawn[1]) }
      loud = MB::Sound::Wavetable::Loudness
      %w[Curve[0=>0,0.5=>0.2,1=>0] Curve[0=>-5,0.3=>40,1=>-5] Curve[0=>0,1=>1]].each do |text|
        expect(loud.frame_db(MB::Sound::Wavetable[ruby(text)].cycle_spectra[0, true])).to be_within(0.01).of(loud.reference_db), text
      end
      quiet = loud.frame_db(MB::Sound::Wavetable[ruby('Curve[0 => 0, 0.5 => 0.001, 1 => 0]')].cycle_spectra[0, true])
      expect(quiet).to be < loud.reference_db - 20 # (nearly flat, nearly silent)
    end

    it 'goes back to its first point where it ends before 1, and is told by joiners' do
      a = MB::Sound::Wavetable[ruby('Curve[0 => 0, 0.25 => 1, 0.5 => 0, 0.75 => -1]')].cycle_spectra
      b = MB::Sound::Wavetable[ruby('Curve[0 => 0, 0.25 => 1, 0.5 => 0, 0.75 => -1, 1 => 0]')].cycle_spectra
      expect((a - b).abs.max).to be < 1e-9
      c = ruby('Curve[0 => 0.2, 0.2 => 1, 0.6 => -0.8, 1 => 0.2, curve: :through]')
      slope = ->(k, x) { (k.(x + 1e-6) - k.(x)) / 1e-6 }
      expect(slope.(c, 0)).not_to be_within(0.1).of(slope.(c, 1 - 2e-6))
      expect(slope.(c.cycle, 0)).to be_within(1e-3).of(slope.(c.cycle, 1 - 2e-6))
    end

    it 'aliases far less than a phase through ease' do
      wave = 'Curve[0 => 0, 0.2 => 1, 0.6 => -0.8, 1 => 0]'
      stray = ->(node) {
        power = Numo::Pocketfft.rfft(Numo::DFloat.cast(node.sample(48_000))).abs**2
        own = Numo::Bit.zeros(power.length)
        (0...power.length).step(441) { |i| own[i] = 1 }
        10 * Math.log10(power[0..20_000][~own[0..20_000]].sum / power[own].sum)
      }
      expect(stray.(ruby("441.hz.wavetable(#{wave})"))).to be < -90
      expect(stray.(ruby("441.hz.phasor.ease(#{wave})"))).to be > -60
    end

    it 'is a frame of wavetable_of, and no LFO or waveshaper' do
      t = ruby('wavetable_of(:sine, Curve[0 => 0, 0.5 => 1, 1 => 0])')
      expect(t.frames.shape[0]).to eq(2)
      expect { ruby('1.bar.lfo.wavetable(Curve[0 => 0, 1 => 1])') }.to raise_error(ArgumentError, /\.lfo\(1\.bar\)/)
      expect { ruby('110.hz.sine.waveshape(Curve[0 => 0, 1 => 1])') }.to raise_error(ArgumentError, /ease\(Curve/)
    end
  end

  describe 'an LFO: curve.lfo' do
    it 'goes round in the time its x say: seconds, or lengths with the song' do
      y = ruby('Curve[0 => 0, 0.25 => 1, 0.5 => 0].lfo').sample(48_000)
      expect(y.to_a.values_at(0, 6_000, 12_000, 24_000, 36_000).map { |v| v.round(3) }).to eq([0, 0.5, 1, 0, 1])
      y = play(800, [96_000, 'bg :x, Curve[0 => 0.1, 1.n4 => 0.5, 1.n2 => 0.1].lfo, on: :now, fade: 0'])
      expect(y.to_a.values_at(24_000, 48_000, 72_000).map { |v| v.round(3) }).to eq([0.5, 0.1, 0.5])
      # (its values as drawn, DC and all, in their unit)
      expect(ruby('Curve[0 => 200.hz, 0.5 => 800.hz, 1 => 200.hz].lfo').sample(12_001)[12_000]).to be_within(0.1).of(400)
    end

    it 'takes a rate, over which x are a cycle' do
      { '4.hz' => 12_000, '4' => 12_000, '0.25.seconds' => 12_000, '1.n8' => 12_000, '4.constant' => 12_000 }.each do |given, n|
        y = ruby("Curve[0 => 0, 0.5 => 1, 1 => 0].lfo(#{given})").sample(24_000)
        expect(y.to_a.values_at(0, n / 2, n, n * 3 / 2).map { |v| v.round(3) }).to eq([0, 1, 0, 1]), given
      end
      expect(ruby('Curve[0 => 0, 3 => 1, 4.5 => 0].fit.lfo(1.hz)').sample(32_001)[32_000]).to be_within(1e-3).of(1)
      expect(ruby('Curve[:bounce].lfo(1.hz)').sample(48_000).minmax).to all(be_between(0, 1))
      expect { ruby('Curve[:bounce].lfo') }.to raise_error(ArgumentError, /needs a rate/)
      ['0', '-1.0', ':fast'].each { |bad| expect { ruby("Curve[0 => 0, 1 => 1].lfo(#{bad})") }.to raise_error(ArgumentError, /rate is/) }
    end

    it 'goes back from its last point by that one\'s shape, where it ends before the cycle does' do
      straight = ruby('Curve[0 => 0, 0.5 => 1].lfo(1.hz)').sample(48_000)[36_000]
      held = ruby('Curve[0 => 0, 0.5 => [1, :hold]].lfo(1.hz)').sample(48_000)[36_000]
      expect([straight.round(3), held]).to eq([0.5, 1])
      table = MB::Sound::GraphNode::TremoloMethods.drawn_table(ruby('Curve[0 => 0, 0.5 => [1, :hold]]'))
      expect(table.frames[0, 12_000]).to eq(1)
      # (a first point after 0: across the wrap)
      drawn = ->(text) { [ruby("Curve[#{text}].lfo(1.hz)").sample(48_000), MB::Sound::GraphNode::TremoloMethods.drawn_table(ruby("Curve[#{text}]")).frames[0, true]] }
      { '0.25 => 1, 0.5 => -1' => [-1 / 3.0, 1 / 3.0], '0.25 => 1, 0.5 => [-1, :hold]' => [-1, -1], '0.25 => 1, 0.5 => [-1, :bounce]' => [-1 + 2 * MB::Sound::Curve[:bounce].(0.5), 1] }.each do |text, want|
        lfo, trem = drawn.(text)
        expect([lfo[36_000], lfo[0]].map { |v| v.round(3) }).to eq(want.map { |v| v.round(3) }), text
        expect([trem[12_000], trem[0]].map { |v| v.round(3) }).to eq(want.map { |v| v.round(3) }), text
      end
    end

    it 'waits before a first point after 0, and prints, saves, and loads as typed' do
      y = ruby('Curve[0.25 => 0.3, 0.5 => [1, 0.6], 1 => 0].lfo').sample(48_000)
      expect(y.to_a.values_at(0, 11_000, 24_010).map { |v| v.round(2) }).to eq([0.3, 0.3, 0.6])
      ['Curve[0 => 200.hz, 1.beat => 900.hz, 1.bar => 200.hz, curve: :through].lfo', 'Curve[0 => 0, 3 => 1].fit.lfo(2.hz)', 'Curve[:bounce].lfo(1.bar)'].each do |text|
        expect(ruby(text).to_ruby).to include(text)
        loaded = MB::Sound::GraphIO.load("graph #{MB::Sound::GraphIO::FORMAT}\n#{text}\n")
        expect(loaded.to_ruby).to include(text)
        expect(loaded.sample(4800)).to eq(ruby(text).sample(4800))
      end
    end
  end

  describe 'in a designed track' do
    it 'has no knobs that its line could not print, and prints a stretched one\'s range from what it had' do
      s = session
      run(s, 'track(:lead, seq(A2).n4.loop) { |c| c.synth(voices: 1) { |v| v.hz.saw.lp4(Curve[0 => 200.hz, 1 => 900.hz].lfo) * 1.hz.lfo.at(20..120).aease(Curve[0 => 0, 2 => 1].fit) * v.amp_env } }; bg :lead, on: :now')
      run(s, 'design :lead')
      s.process_buffer
      # (its points; its length, the last one's x, is the code's)
      expect(s.knobs.keys.grep(/cutoff\/lfo/)).to match_array(%w[1 1/joint 1/x 2].map { |n| :"lead/lp4/cutoff/lfo/curve/#{n}" })
      high = s.knobs.keys.grep(/aease.*in_high/)
      expect(high.length).to eq(1)
      run(s, "turn #{high[0].inspect}, 100")
      s.process_buffer
      expect { run(s, 'ruby :lead') }.to output(/aease\(Curve\[0 => 0, 2 => 1\]\.fit, in: 20(\.0)?\.\.100(\.0)?\)/).to_stdout
    ensure
      MB::Sound::UI::Design.close
    end
  end

  describe 'a level: compand and shape_db' do
    it 'reads dB both ways, along the curve\'s own shapes' do
      points = '-60.db => -60.db, -30.db => -24.db, -12.db => -14.db, 0.db => -10.db'
      sine = '220.hz.sine.at(-20.db)'
      %w[compand shape_db].each do |name|
        plain = ruby("#{sine}.#{name}(#{points})").sample(4800).dup
        expect(ruby("#{sine}.#{name}(Curve[#{points}])").sample(4800)).to eq(plain), name
        cubic = ruby("#{sine}.#{name}(#{points}, interpolation: :cubic)").sample(4800).dup
        expect((ruby("#{sine}.#{name}(Curve[#{points}, curve: :through])").sample(4800) - cubic).abs.max).to be < 1e-3, name
        text = "#{sine}.#{name}(Curve[#{points}, curve: :through])"
        expect(ruby(text).to_ruby).to include(".#{name}(Curve[#{points}, curve: :through])")
      end
      step = ruby('0.05.constant.ashape_db(Curve[-60.db => -60.db, -20.db => [-20.db, -6.db], 0.db => -6.db])')
      expect(step.sample(1)[0]).to be_within(1e-4).of(0.05)
    end

    it 'leaves interpolation: to points' do
      %w[compand shape_db].each do |name|
        expect { ruby("noise.#{name}(Curve[-60.db => -60.db, 0.db => -12.db], interpolation: :cubic)") }.to raise_error(ArgumentError, /interpolation: is for points/)
      end
    end

    it 'asks for units: a plain number there is a gain, or dB' do
      expect { ruby('noise.compand(Curve[0 => 0, 1 => 0.5])') }.to raise_error(ArgumentError, /Curve\[-60\.db => -60\.db, 0\.db => -12\.db\].*x have no unit/)
      expect { ruby('noise.shape_db(Curve[-60.db => 0, 0.db => 1])') }.to raise_error(ArgumentError, /values have none/)
    end
  end

  describe 'curve: :through' do
    it 'goes through every point and never past one, in every unit' do
      random = Random.new(5)
      200.times do
        n = random.rand(2..7)
        points = Array.new(n) { |i| [i + random.rand(0.0..0.8), random.rand(1.0..100.0)] }
        unit = [nil, :hz, :db].sample(random: random)
        c = curve::Points.new(points.to_h { |x, y| [x, unit ? y.public_send(unit) : y] }, curve: :through)
        [c, c.closed].each do |k|
          k.rows.each_cons(2) do |(x0, _, a), (x1, b, _)|
            y = k.map(Numo::DFloat.linspace(x0, x1 - 1e-9, 100))
            lo, hi = [a, b].minmax
            expect(y.min).to be >= lo - 1e-9 * hi
            expect(y.max).to be <= hi + 1e-9 * hi
          end
        end
      end
    end

    it 'has no corner at a point, takes the slope of a stretch beside it, and looks at nothing across a jump' do
      slopes = ->(c, x) { [(c.(x - 1e-6) - c.(x - 2e-6)) / 1e-6, (c.(x + 2e-6) - c.(x + 1e-6)) / 1e-6] }
      pts = { 0 => 0, 1 => 0.2, 2 => 1, 3 => 1.3, 4 => 1.5 }
      all = curve::Points.new(pts, curve: :through)
      (1..3).each { |x| slopes.(all, x).then { |a, b| expect(a).to be_within(1e-3).of(b) } }
      line = curve::Points.new(pts.merge(2 => [1, :linear]), curve: :spline)
      expect(line.to_ruby).to end_with('curve: :through]')
      expect(slopes.(line, 2)).to all(be_within(1e-3).of(0.3))
      jump = curve::Points.new({ 0 => 0, 1 => [1, 5], 2 => 6, 3 => 9 }, curve: :through)
      expect(slopes.(jump, 1)).to all(be_within(1e-3).of(1))
      round = ruby('Curve[-1 => 0, 0 => 1, 1 => 0, curve: :through]').closed
      expect(slopes.(round, 0)).to all(be_within(1e-3).of(0))
      expect([(round.(-1 + 2e-6) - round.(-1 + 1e-6)) / 1e-6, (round.(1 - 1e-6) - round.(1 - 2e-6)) / 1e-6]).to all(be_within(1e-3).of(0))
      expect { curve.from(:through) }.to raise_error(ArgumentError, /joins the points of a drawn curve/)
    end
  end
end

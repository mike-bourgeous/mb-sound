# A drawn curve's points under a hand (the maintainer, 2026-12-26: "It might be
# fun to assign the eight faders on a surface to eight points in time on a
# curve-as-wavetable, with normalization and DC removal."; the joint above each:
# "one turn from held, through straight, to smooth").
RSpec.describe 'The points of a drawn curve', :aggregate_failures do
  let(:curve) { MB::Sound::Curve }
  let(:handles) { MB::Sound::Curve::Handles }
  let(:cycle) { MB::Sound::Wavetable::Cycle }

  after do
    MB::Sound.live = false
    @sessions&.each(&:close)
    MB::Sound.rewind
  end

  def ruby(code) = MB::Sound.module_eval(code, __FILE__, __LINE__)
  def run(s, code) = MB::Sound::Session.with_context(session: s) { ruby(code) }

  def session(size = 256)
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                               realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    (@sessions ||= []) << s
    s
  end

  # At least +frames+ of what plays.
  def play(s, frames) = SpecBuffers.join(Array.new((frames / s.buffer_size.to_f).ceil) { s.process_buffer[0].dup })

  # A Session where +code+ plays, its numbers knobs as at the console.
  def console(code, size = 256)
    MB::Sound.live = true
    session(size).tap { |s| run(s, "bg :x, #{code}, on: :now, fade: 0") }
  end

  EIGHT = [0.1, 0.9, 0.5, 0.7, -0.6, -0.2, -0.9, -0.4].freeze
  def eight(more = '', **at) = "Curve[#{EIGHT.each_with_index.map { |v, i| "#{i / 8.0} => #{at.fetch(:"p#{i + 1}", v)}" }.join(', ')}#{more}]"

  describe 'Curve.join, a joint as one number' do
    it 'is held at 0, straight at 0.5, and :through at 1, prints the names there, and saves' do
      { 0 => ':hold', 0.5 => ':linear', 1 => ':through' }.each do |j, name|
        a = ruby("Curve[0 => 0, 0.2 => [1, Curve.join(#{j})], 0.6 => 0.3, 1 => 0]")
        b = ruby("Curve[0 => 0, 0.2 => [1, #{name}], 0.6 => 0.3, 1 => 0]")
        x = Numo::DFloat.linspace(-0.1, 1.1, 1201)
        expect(a.map(x)).to eq(b.map(x)), name
        expect(a.to_ruby).to eq("Curve[0 => 0, 0.2 => [1, #{name}], 0.6 => 0.3, 1 => 0]")
      end
      text = 'Curve[0 => 200.hz, 0.2 => [900.hz, Curve.join(0.2)], 1 => 300.hz, curve: Curve.join(0.75)]'
      expect(ruby(text).to_ruby).to eq(text)
      loaded = MB::Sound::GraphIO.load("graph #{MB::Sound::GraphIO::FORMAT}\n1.hz.phasor.aease(#{text})\n")
      expect(loaded.to_ruby).to include(text)
      expect(ruby('Curve.join(0.3)')).to eq(ruby('Curve.join(0.3)'))
      expect(ruby('[Curve.join(0.8).(0.4), Curve.join(0.2).(0.999), Curve.join(0.2).(1)]')).to match([0.4, be_between(0.4, 0.8), 1])
      ['-0.1', '1.01', ':fast', '3.db', 'nil'].each { |bad| expect { ruby("Curve.join(#{bad})") }.to raise_error(ArgumentError, /0 \(held\) over 0\.5 \(straight\) to 1/), bad }
    end

    it 'never passes a point nor turns back between two, and moves without a jump as it turns' do
      r = Random.new(5)
      300.times do
        n = r.rand(2..9)
        xs = Array.new(n) { |i| (i + r.rand(0.0..0.8)) / n }
        xs[0] = 0.0 if r.rand < 0.5
        ys = xs.map { r.rand(-1.0..1.0) }
        js = xs.map { [0, 0.5, 1, r.rand, r.rand].sample(random: r) }
        draw = ->(j) { curve[xs.each_with_index.to_h { |x, i| [x, [ys[i], curve.join(j[i])]] }].cycle }
        c = draw.(js)
        n.times do |i|
          from, to = ys[i], ys[(i + 1) % n]
          y = c.map(Numo::DFloat.linspace(xs[i], (i + 1 < n ? xs[i + 1] : xs[0] + 1) - 1e-6, 60) % 1)
          expect(y.minmax).to all(be_between([from, to].min - 1e-12, [from, to].max + 1e-12))
          expect(((y[1..] - y[0...-1]) * (to <=> from)).min).to be >= -1e-12
        end
        k = r.rand(n)
        near = js.dup
        near[k] = (js[k] - 1e-6).abs
        x = Numo::DFloat.new(500).seq / 500
        expect((draw.(near).map(x) - c.map(x)).abs.max).to be < 3e-3
      end
    end

    it 'gets darker evenly from held to straight, and on to smooth' do
      r = Random.new(2)
      sets = Array.new(60) { Array.new(8) { r.rand(-1.0..1.0) } }
      top = [0, 0.125, 0.25, 0.375, 0.5, 0.65, 0.8].map { |j|
        sets.sum { |ys|
          p = MB::Sound::Wavetable.polynomial_spectrum(MB::Sound::Curve::Joiner.polynomials(Array.new(8) { |i| i / 8.0 }, ys, [j] * 8), 500).abs**2
          10 * Math.log10(p[9..].sum / p[1..].sum)
        } / sets.length
      }
      steps = top.each_cons(2).map { |a, b| a - b }
      expect(steps.first(4)).to all(be_between(2.4, 4.7)) # (were the line to come in with the turn: 1, 2, 3, 9)
      expect(steps.drop(4)).to all(be > 3)
    end

    it 'goes on round a cycle whose first point is after 0, and past other shapes' do
      a = ruby('Curve[0.25 => 1, 0.75 => -1, curve: Curve.join(0.8)]').cycle
      b = ruby('Curve[0 => -1, 0.5 => 1, curve: Curve.join(0.8)]').cycle
      x = Numo::DFloat.new(400).seq / 400
      expect((a.map((x + 0.75) % 1) - b.map(x)).abs.max).to be < 1e-9
      c = ruby('Curve[0 => 0, 0.3 => [1, :fast], 0.6 => [0.2, Curve.join(0.7)], 1 => 0]')
      expect(c.map(Numo::DFloat.linspace(0, 1, 1001)).minmax).to eq([0, 1])
    end
  end

  describe 'a cycle as a sound' do
    it 'has exactly the harmonics of the curve, without its DC, leveled by 24 dB at most, silent when it is flat' do
      ['', ', curve: :through', ', curve: :hold', ', curve: Curve.join(0.3)', ', curve: :fast', ', curve: :sharp'].each do |shape|
        c = ruby(eight(shape))
        row = MB::Sound::Wavetable.curve_spectrum(c, 2048)
        n = 2**19
        fine = MB::Sound::Wavetable::Builder.spectra_from_frames(c.cycle.map((Numo::DFloat.new(n).seq + 0.5) / n))[0, 0..1023]
        fine *= Numo::NMath.exp(Numo::DComplex.new(1024).seq * Complex(0, -Math::PI / n))
        expect((row - fine).abs.max).to be < 1e-5, shape
      end
      quiet = cycle.of(ruby('Curve[0 => 0.5, 0.5 => 0.501]'))
      loud = cycle.of(ruby('Curve[0 => 0, 0.5 => 1]'))
      db = ->(c) { MB::Sound::Wavetable::Loudness.frame_db(c.spectrum) }
      expect(db.(loud)).to be_within(1e-6).of(MB::Sound::Wavetable::Loudness.reference_db)
      expect(db.(loud) - db.(quiet)).to be > 20
      expect(ruby('A1.wavetable(Curve[0 => 0.3, 0.5 => 0.3])').sample(800).abs.max).to eq(0)
    end

    it 'has the levels of a table made whole' do
      c = cycle.of(ruby(eight(', curve: :through')))
      whole = MB::Sound::Wavetable.new(spectra: c.spectrum.reshape(1, 1024), size: 2048)
      expect(c.table.levels.map(&:to_a)).to eq(whole.levels.map(&:to_a))
    end
  end

  describe 'as knobs' do
    it 'is each a height, a place, and a joint, named from 1, that a name of its own finds' do
      s = console("A1.wavetable(#{eight})")
      names = s.knobs.keys.grep(/wave/)
      expect(names).to match_array((1..8).flat_map { |i| ["#{i}", "#{i}/x", "#{i}/joint"].map { |n| :"x/wavetable/wave/#{n}" } })
      run(s, 'turn :"x/wave/3", -0.9; turn :"x/wave/3/joint", 1; turn :"x/wave/4/joint", 0.2; turn :"x/wave/5/x", 0.55')
      play(s, 4800)
      expect { run(s, 'ruby :x') }.to output(/0\.25 => \[-0\.9, :through\], 0\.375 => \[0\.7, Curve\.join\(0\.2\)\], 0\.55 => -0\.6, 0\.625/).to_stdout
      run(s, 'undo 4')
      play(s, 4800)
      expect { run(s, 'ruby :x') }.to output(/#{Regexp.escape(eight)}/).to_stdout
    end

    it 'counts x as it was typed, moves a jump as one, and has no knob for what is no number' do
      s = console('A1.saw.lp4(Curve[0 => 300.hz, 0.2 => [3000.hz, 1500.hz, :fast], 1.beat => 600.hz, 2.beats => [900.hz, :hold], 1.bar => 300.hz].lfo)') rescue nil
      s ||= console('A1.saw.lp4(Curve[0 => 300.hz, 1.n16 => [3000.hz, 1500.hz, :fast], 1.beat => 600.hz, 2.beats => [900.hz, :hold], 1.bar => 300.hz].lfo)')
      at = 'x/lp4/cutoff/lfo/curve'
      expect(s.knobs.keys.grep(/curve/).grep_v(/resonance/)).to match_array(%w[1 1/x 1/joint 2 2/x 3 3/x 3/joint 4 4/x 4/joint 5].map { |n| :"#{at}/#{n}" })
      expect(s.knobs[:"#{at}/3/x"].value).to eq(1)
      run(s, "turn :\"#{at}/2\", 750.hz; turn :\"#{at}/3/x\", 1.5")
      play(s, 4800)
      expect { run(s, 'ruby :x') }.to output(/1\.n16 => \[1500\.hz, 750\.hz, :fast\], 1\.5\.beats => 600\.hz/).to_stdout
    end

    it 'plays at rest, to the last bit, what its numbers written in the code play' do
      wave = "A1.wavetable(#{eight(', curve: :through')})"
      moved = "A1.wavetable(#{eight(', curve: :through', p3: -0.9)})".sub('0.625 => -0.2', '0.65 => [-0.2, Curve.join(0.3)]')
      turns = ['wave/3', -0.9, 'wave/6/x', 0.65, 'wave/6/joint', 0.3]
      line = 'Curve[0 => 0.2, 0.3 => 0.9, 0.7 => -0.5, 1 => 0.2]'
      other = 'Curve[0 => 0.2, 0.3 => -0.4, 0.75 => [-0.5, :hold], 1 => 0.2]'
      list = {
        [wave, moved] => turns,
        ["#{wave}.sync(40.hz)", "#{moved}.sync(40.hz)"] => turns,
        ["#{wave}.fm(110.hz, 300)", "#{moved}.fm(110.hz, 300)"] => turns,
        ["(#{wave} * 0.5).oversample(2)", "(#{moved} * 0.5).oversample(2)"] => turns,
      }
      # (found in review: values stretched, ends that meet, a line that is a cycle until its end moves)
      stretched = 'Curve[0 => 0, 1 => %s, 4 => 10].fit'
      list[["A1.wavetable(#{stretched % 7})", "A1.wavetable(#{stretched % 3})"]] = ['wave/2', 3]
      ends = 'A1.wavetable(Curve[%s => 1, 0.6 => -1, 1 => 0.5])'
      list[[ends % 0.2, ends % 0]] = ['wave/1/x', 0]
      smooth = '3.hz.phasor.aease(Curve[0 => 0.2, 0.3 => 0.9, 0.7 => -0.5, %s => 0.2, curve: :through])'
      list[[smooth % 1, smooth % 0.8]] = ['curve/4/x', 0.8]
      levels = '0.5.hz.lfo.at(0..1).aease(Curve[-60.db => 0, %s => 0.7, 0.db => 1].fit)'
      list[[levels % '-20.db', levels % '-30.db']] = ['curve/2/x', '-30.db']
      ['3.hz.phasor.aease(%s)', '110.hz.sine.ease(%s)', '110.hz.sine.ease(%s, edges: :wrap)', '%s.lfo(3)', '%s.lfo * 0.5', '50.hz.sine.around(1, 0.4, curve: %s)'].each do |src|
        list[[src % line, src % other]] = ['curve/2', -0.4, 'curve/3/x', 0.75, 'curve/3/joint', 0]
      end
      list.each do |(was, now), pairs|
        [128, 800].each do |size|
          a = console(was, size)
          play(a, 4000)
          pairs.each_slice(2) { |n, v| run(a, "turn :\"x/#{n}\", #{v}") }
          play(a, 24_000)
          b = console(now, size)
          play(b, 4000)
          play(b, 24_000)
          y = play(b, 9600)
          expect(play(a, 9600)).to eq(y), "#{was} #{size}"
          expect(y.abs.max).to be > 0.1
        end
      end
    end

    it 'fades from one cycle to the next: no step that the wave hasn\'t, whatever the buffer' do
      [64, 256, 1024].each do |size|
        s = console("A1.wavetable(#{eight(', curve: :through')})", size)
        play(s, 9600)
        step = ->(x) { (x[1..] - x[0...-1]).abs.max }
        most = [step.(play(s, 9600))]
        x = SpecBuffers.join((0...(9600 / size)).map { |i|
          s.preview_turn(:'x/wavetable/wave/2', 0.9 * Math.cos(i * size / 1500.0)) { nil }
          play(s, size)
        })
        play(s, 9600)
        most << step.(play(s, 9600))
        expect(step.(x)).to be < most.max * 1.5, size.to_s
      end
    end

    it 'has one set for a unison\'s copies, and one cycle for a synth\'s voices' do
      s = console("A1.wavetable(#{eight}).unison(3)")
      expect(s.knobs.keys.grep(%r{wave/3\z}).length).to eq(1)
      [s, console("A1.unison(2) { |p| p.unison(3) { |q| q.wavetable(#{eight}) } }")].each do |u|
        expect(u.knobs.keys.grep(%r{wave/3\z}).length).to eq(1)
        expect(play(u, 4800).abs.max).to be > 0.1
        (1..8).each { |i| run(u, "turn :\"x/wave/#{i}\", 0") }
        play(u, 9600)
        expect(play(u, 4800).abs.max).to eq(0) # (a flat wave: every copy follows)
      end

      made = 0
      allow(cycle).to receive(:new).and_wrap_original { |m, *a, **k| made += 1; m.call(*a, **k) }
      t = session(512)
      run(t, "track(:p, seq([A1, E2, A2, C3]).n1.loop) { |c| c.synth(voices: 4) { |v| v.hz.wavetable(#{eight(', curve: Curve.join(0.9)')}) * 0.2 } }; bg :p, on: :now")
      play(t, 9600)
      made = 0
      10.times do |i|
        t.preview_turn(:'p/wavetable/wave/2', 0.08 * i) { nil }
        play(t, 512)
      end
      expect(made).to be_between(9, 11)
    end

    it 'starts a note after a rest, and a sound built again, on the curve its points make' do
      gate = '3.hz.phasor.aease(Curve[0 => 1, 0.5 => 1, 1 => 1]).named(:gate)'
      s = session
      line = ->(cut) { "track(:a, events([0r, 1/8r, 45, 0.9], length: 1r).loop) { |c| c.synth(voices: 1) { |v| (v.hz.saw.lp4(#{cut}) * v.amp_env(0.001, 0.1, 1, 0.01)) * #{gate} } }" }
      run(s, "#{line.(900)}; bg :a, on: :now, fade: 0")
      expect(play(s, 24_000).abs.max).to be > 0.1
      play(s, 24_000)
      run(s, '(1..3).each { |i| turn :"a/gate/curve/#{i}", 0 }') # (in the rest)
      expect(play(s, 96_000).abs.max).to eq(0)
      expect { run(s, line.(700)) }.to output(/kept your edits/).to_stdout
      expect(play(s, 192_000).abs.max).to eq(0)
    end

    it 'gives one copy of its numbers to a curve and its key, whatever turns meanwhile' do
      drawn = ruby(eight)
      h = handles.new(drawn, round: true)
      h[:height, 2] = 0.3
      allow(h).to receive(:moved).and_wrap_original { |m, *a, **k| h[:height, 2] = -0.8; m.call(*a, **k) }
      h.curve
      other = handles.new(drawn, round: true)
      other[:height, 2] = 0.3
      expect(other.curve.rows[2].last).to eq(0.3)
    end

    it 'makes the tables of an antialiased shaper as those of the sampled curve' do
      [eight(', curve: :through'), eight(', curve: Curve.join(0.2)'), 'Curve[0.2 => 0.3, 0.55 => [1, -1], 0.9 => [0.1, :fast]]'].each do |text|
        c = ruby(text).cycle
        quick = c.integral_table
        slow = MB::Sound::Curve.instance_method(:integral_table).bind_call(MB::Sound::Curve.new(vector: ->(x) { c.map(x) }), 4096)
        cells = quick[0].length - 1
        expect(cells).to be >= 4000
        expect((quick[0][-1] - slow[0][-1]).abs).to be < 1e-3
        x = Numo::Int32[0.1, 0.4, 0.7].class.cast(Numo::DFloat[0.1, 0.4, 0.7, 0.95] * cells)
        expect((quick[1][x] - c.map(x / cells.to_f)).abs.max).to be < 1e-9
        expect((quick[0][1..] - quick[0][0...-1] - (quick[2][0...-1] + quick[1][1..]) / 2 / cells).abs.max).to be < 1e-3
      end
    end

    it 'keeps its points in order: two that would pass each other meet halfway' do
      h = handles.new(ruby(eight), round: true)
      h[:x, 2] = 0.9
      xs = h.curve.rows.map(&:first)
      expect(xs.each_cons(2).map { |a, b| b - a }).to all(be > 0)
      expect(xs[2]).to be_within(1e-2).of(xs[3])
      expect(xs.values_at(0, 1)).to eq([0, 0.125])
      h[:x, 2] = 0.25
      expect(h.curve).to eq(ruby(eight))
      r = Random.new(4)
      200.times do
        8.times { |i| h[:x, i] = [0, 1, r.rand].sample(random: r) }
        expect { h.cycle.map(Numo::DFloat.linspace(0, 1, 100)) }.not_to raise_error
        top = cycle.now(h).spectrum.abs.max
        expect(top).to be_between(0, 20) # (a number)
      end
      s = console("A1.wavetable(#{eight})")
      run(s, 'turn :"x/wave/3/x", 0.9')
      play(s, 4800)
      expect { run(s, 'ruby :x') }.to output(/0\.25 => 0\.5, 0\.375.*\n?.*turn :"x\/wavetable\/wave\/3\/x", 0\.9/).to_stdout
    end

    it 'follows an LFO, and a set saves and loads with all of it' do
      s = session
      run(s, "track(:a, seq(A1, A2).n4.loop) { |c| c.synth(voices: 2) { |v| v.hz.wavetable(#{eight(', curve: :through')}).lp4(v.keytrack.around(900.hz, 1.oct, curve: Curve[C1 => -1, C3 => 0.5])) * v.amp_env } }; bg :a, on: :now")
      play(s, 4800)
      run(s, 'turn :"a/wave/3", -0.9; turn :"a/wave/2/joint", 0.2; turn :"a/keytrack/curve/2", 0; wire :"a/wave/5", 2.hz.lfo, 0.4')
      x = play(s, 24_000)
      expect(x.abs.max).to be_between(0.05, 3)
      text = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'k') }
      expect(text).to include('knob :"a/lp4/cutoff/keytrack/curve/2"', 'wire :"a/wavetable/wave/5", 2.hz.lfo, 0.4')
      t = session
      MB::Sound::GraphIO.load(text, session: t)
      again = MB::Sound::Session.with_context(session: t) { MB::Sound::GraphIO.dump(t.arrangement, name: 'k') }
      expect(again.sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))
    end
  end

  describe 'on the screen' do
    it 'is drawn with its points, the one touched last marked' do
      s = console("A1.wavetable(#{eight}).lp4(Curve[0 => 200.hz, 0.5 => 2000.hz].lfo(1.bar))")
      run(s, 'turn :"x/wave/3", -0.4')
      play(s, 2400)
      info = MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :x })
      drawn = info.nodes.select { |n| n.params.preview.is_a?(Hash) && n.params.preview[:kind] == :curve }
      expect(drawn.map(&:label)).to contain_exactly('wavetable', 'lfo')
      chart = lambda { |n, live = nil|
        b = MB::Sound::Plot::ChartBuilder.new(title: nil, x: nil, y: nil, legend: false, grid: true)
        MB::Sound::Plot::Panels.preview(n.params.node_class, n.params, b, live: live)
        b.build.lines(width: 60, height: 14).join("\n")
      }
      expect(chart.(drawn[0])).to include('▸3  -0.4 at 0.25, line')
      expect(chart.(drawn[0], { focus: :'wave/5/joint' })).to include('▸5 joint  -0.6 at 0.5')
      expect(chart.(drawn[1])).not_to include('▸')
    end
  end
end

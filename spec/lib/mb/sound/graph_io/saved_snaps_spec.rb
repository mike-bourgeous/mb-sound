# Snapshots in a saved set (`snap`, format 45; the maintainer's GK2,
# 2026-12-24), the line that says one, and its undo.
RSpec.describe('snapshots in a saved set', :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def empty
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2).tap { |s| sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # A library track, a track of code, a bus with a send, and a knob of the
  # set's own.
  def session
    s = empty
    run(s) do
      knob :mood, 0.25
      bus(:verb) { |x| x * 0.5 }
      track :pad, seq(MB::Sound::C3).n1.loop, MB::Sound::L.inst.dnb_pad, send: { verb: -6.db }
      track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth(voices: 2, seed: 1) { |v| v.hz.saw.lp4(500) * v.amp_env } }
      bg :pad, on: :now
      bg :lead, on: :now
    end
    3.times { s.process_buffer }
    s
  end

  def dump(s, **options) = run(s) { MB::Sound::GraphIO.dump(s.arrangement, **options) }

  def load(text)
    s = empty
    run(s) { MB::Sound::GraphIO.load(text, session: s) }
    s
  end

  it 'come back with recall, of the whole set and of a section, and save again as they were' do
    s = session
    run(s) do
      turn :'lead/lp4/cutoff', 1234.567
      turn :'pad>verb', -3.db
      level :pad, -7.db
    end
    2.times { s.process_buffer }
    run(s) { snap :all; snap :"lead/lp4", :dark }
    run(s) { turn :mood, 0.9; turn :'lead/lp4/cutoff', 300; turn :'pad>verb', -20.db }
    2.times { s.process_buffer }
    text = dump(s)
    expect(text).to match(/^snap :dark, "lead\/lp4\/cutoff" => 1234\.567\d*\.hz, "lead\/lp4\/resonance" => /)
    # (no number has a line of its own for being in a snapshot)
    expect(text.lines.grep(/^knob/)).to eq(dump(s.tap { |x| x.instance_exec { @snapshots = {} } }).lines.grep(/^knob/))

    t = load(text)
    expect(dump(t).lines.grep_v(/^graph|saved:/)).to eq(text.lines.grep_v(/^graph|saved:/))
    snaps = t.snapshots
    expect(snaps.keys).to eq(%i[all dark])
    expect(snaps[:all][:'lead/lp4/cutoff']).to eq(snaps[:dark][:'lead/lp4/cutoff'])
    run(t) { play }
    run(t) { recall :dark }
    3.times { t.process_buffer }
    expect(t.knob_named(:'lead/lp4/cutoff').value).to be_within(0.001).of(1234.567)
    expect(t.knob_named(:mood).value).to eq(0.9)
    run(t) { recall :all }
    3.times { t.process_buffer }
    expect(t.knob_named(:mood).value).to eq(0.25)
    expect(t.knob_named(:'pad>verb').value).to be_within(1e-6).of(10**(-3 / 20.0))
    expect(t.knob_named(:'pad/level').value).to be_within(1e-6).of(10**(-7 / 20.0))
  end

  it 'keep every value exactly' do
    s = session
    run(s) { snap :all }
    want = s.snapshots[:all]
    expect(want.length).to be > 10
    got = load(dump(s)).snapshots[:all]
    expect(got.keys).to eq(want.keys)
    want.each { |n, v| expect(got[n]).to be_within(v.abs * 1e-6).of(v), "#{n}: #{v} came back as #{got[n]}" }
  end

  it 'load with a name that is no knob now, say so, and keep it' do
    s = session
    run(s) { snap :'lead/lp4', :dark }
    text = dump(s).sub('"lead/lp4/cutoff" =>', '"lead/gone/cutoff" => 700.0, "lead/lp4/cutoff" =>')
    t = nil
    expect { t = load(text) }.to output(/snap :dark names 1 knob \(:"lead\/gone\/cutoff"\) the set doesn't have: `recall` leaves it out/).to_stdout
    expect(t.snapshots[:dark][:'lead/gone/cutoff']).to eq(700.0)
    run(t) { recall :dark }
    expect(dump(t)).to include('"lead/gone/cutoff" => 700.0')
  end

  it 'leave out the knobs of a track that is not in the set, and of a console player' do
    s = session
    run(s) { bg :wah, 100.hz.saw.lp4(300), on: :now }
    s.process_buffer
    run(s) { snap :all; snap :'pad/filter', :soft; untrack :pad }
    s.process_buffer
    text = nil
    expect { text = dump(s) }.to output(/snap :all is saved without the knobs of .*:pad.*snap :soft is saved without/m).to_stderr
    line = text[/^snap :all.*?(?=^\S|\z)/m]
    expect(line).to include('lead/lp4/cutoff', '"mood" => 0.25')
    expect(line).not_to match(/wah|"pad/)
    expect(text).not_to match(/^snap :soft/)
    expect { load(text) }.not_to output.to_stdout
  end

  it 'refuses a snap line that says anything else, and an older set has none' do
    s = session
    run(s) { snap :'lead/lp4', :dark }
    text = dump(s)
    expect { load(text.sub(/^snap :dark,/, 'snap :dark, knobs: [:mood],')) }.to raise_error(MB::Sound::GraphIO::LoadError, /snap in a set document takes a name and knobs/)
    expect(load(text.sub(/^snap :dark.*\z/m, '').sub(/^graph \d+/, 'graph 44')).snapshots).to eq({})
  end

  describe 'a typed snap with values' do
    it 'remembers them and turns nothing' do
      s = session
      was = s.knob_named(:'lead/lp4/cutoff').value
      run(s) { snap :bright, 'lead/lp4/cutoff' => 4000.hz, 'mood' => 1 }
      s.process_buffer
      expect(s.snapshots[:bright]).to eq({ 'lead/lp4/cutoff': 4000.0, mood: 1.0 })
      expect(s.knob_named(:'lead/lp4/cutoff').value).to eq(was)
      run(s) { recall :bright }
      2.times { s.process_buffer }
      expect(s.knob_named(:'lead/lp4/cutoff').value).to eq(4000.0)
    end

    it 'refuses a path that is no knob, a value outside its range, and a path or knobs: beside them' do
      s = session
      expect { run(s) { snap :x, 'lead/nope' => 1 } }.to raise_error(ArgumentError, /no parameter/)
      expect { run(s) { snap :x, 'mood' => 7 } }.to raise_error(ArgumentError, /"mood" goes from 0 to 1/)
      expect { run(s) { snap :'lead/lp4', :x, 'mood' => 1 } }.to raise_error(ArgumentError, /alone/)
      expect(s.snapshots).to eq({})
    end
  end

  describe 'undo' do
    it 'takes a new snapshot out at once, and redo! puts it back' do
      s = session
      run(s) { snap :dark }
      had = s.snapshots[:dark]
      run(s) { undo }
      expect(s.snapshots).to eq({})
      run(s) { redo! }
      expect(s.snapshots).to eq({ dark: had })
    end

    it 'puts back the one of that name before, and leaves others alone' do
      s = session
      run(s) { snap :dark }
      first = s.snapshots[:dark]
      run(s) { turn :mood, 0.75 }
      2.times { s.process_buffer }
      run(s) { snap :dark; snap :other }
      expect(s.snapshots[:dark][:mood]).to eq(0.75)
      run(s) { undo; undo }
      expect(s.snapshots).to eq({ dark: first })
      expect(s.knob_named(:mood).value).to eq(0.75)
    end

    it 'cancels one that waits for its bar' do
      s = session
      run(s) { snap :dark, on: :bar }
      run(s) { undo }
      200.times { s.process_buffer }
      expect(s.snapshots).to eq({})
    end
  end
end

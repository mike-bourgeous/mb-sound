# What a set document keeps of a session beyond its definitions (knobs
# fixes 2, from his hardware test of live knobs, 2026-12-20): knobs
# following a node (note 14: `turn :'wah/lp4/drive', 3.beat.lfo.at(0..1)`
# printed and saved as one sampled number).
RSpec.describe('set documents: what plays', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  def session
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      channels: 1, buffer_size: 800, realtime: false, raise_errors: true
    ).tap { |s| sessions << s }
  end

  # Runs console +code+ in +s+, then renders +buffers+ buffers.
  def run(s, code, buffers: 4)
    r = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }
    buffers.times { s.process_buffer }
    r
  end

  def printed(s, name)
    out = StringIO.new
    MB::Sound::Session.with_context(session: s) {
      allow(MB::Sound).to receive(:puts) { |*a| out.puts(*a) }
      MB::Sound.ruby(name)
    }
    out.string
  end

  WAH = <<~'RUBY'.freeze
    track :wah, seq(C3, E3, G3, C4).n8.loop.named(:riff) do |v|
      e = v.env(0.002, 0.3, 0, 0.2)
      v.hz.saw.lp4(e * 1500 + 2.hz.lfo * 200 + 400) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.5
    end
  RUBY

  describe 'a knob following a node (his note 14)' do
    def wah_following
      s = session
      run(s, WAH)
      run(s, 'bg :wah')
      run(s, "turn :'wah/lp4/drive', 3.beat.lfo.at(0..1)")
      s
    end

    it 'prints as its turn line, never as a sampled number' do
      s = wah_following
      text = printed(s, :wah)
      expect(text).to include(%(turn :"wah/lp4/drive", 3.beats.hz.lfo.at(0..1)))
      expect(text).not_to match(/drive: \d/)
      # (a later print is the same text: nothing sampled in it)
      run(s, '', buffers: 7)
      expect(printed(s, :wah)).to eq(text)
    end

    it 'saves as its turn line, and reloads following the same source' do
      s = wah_following
      text = io.dump(s.arrangement, name: 'wah')
      expect(text).to include(%(graph #{io::FORMAT},))
      expect(text).to include(%(\nturn :"wah/lp4/drive", 3.beats.hz.lfo.at(0..1)\n))
      expect(text).not_to include('knob :"wah/lp4/drive"')
      expect(text).not_to include('was following')

      s2 = session
      MB::Sound::Session.with_context(session: s2) { io.load(text, session: s2) }
      k = s2.knob_named(:"wah/lp4/drive")
      node, map = k.follow_source
      expect(map).to be_nil
      expect(node.to_ruby).to eq('3.beats.hz.lfo.at(0..1)')

      # (it moves: the LFO over 0..1 drives the knob)
      run(s2, 'bg :wah', buffers: 1)
      values = Array.new(96) { s2.process_buffer; k.value } # (1.6 s: a 3-beat cycle at 120 BPM)
      expect(values.min).to be >= 0
      expect(values.max).to be <= 1
      expect(values.max - values.min).to be > 0.5

      # (and saves again the same)
      expect(io.dump(s2.arrangement, name: 'wah').sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))
    end

    it 'saves a knob following another knob by name' do
      s = session
      run(s, "knob :sweep, 0.3\nknob :cut, 900, range: 100..8000, curve: :exp, unit: 'Hz'")
      run(s, 'turn :cut, :sweep')
      text = io.dump(s.arrangement, name: 'by_name')
      expect(text).to include(%(\nturn :cut, :sweep\n))
      expect(text).to include('knob :cut, (100..8000).at(900)')

      s2 = session
      MB::Sound::Session.with_context(session: s2) { io.load(text, session: s2) }
      expect(s2.knob_named(:cut).follow_source[0]).to equal(s2.knob_named(:sweep))
    end

    it 'names a follow it cannot save in its warnings, keeping the value' do
      bare = stub_const('BareSpecNode', Class.new do
        include MB::Sound::GraphNode
        def sample(count) = Numo::SFloat.zeros(count)
        def sample_rate = 48000
        def sources = {}
      end)
      s = session
      run(s, "knob :cut, 900, range: 100..8000, curve: :exp, unit: 'Hz'")
      MB::Sound::Session.with_context(session: s) { s.turn(:cut, bare.new) }
      4.times { s.process_buffer }
      w = io::SetWriter.new(s.arrangement, name: 'bare')
      text = w.to_s
      expect(text).not_to include('turn :cut')
      expect(text).to include('knob :cut, (100..8000).at(')
      expect(w.warnings.join("\n")).to match(/:cut follows .*which has no Ruby/)
      expect(text).to match(/WARNING\(graph-io\): :cut follows/)
    end

    it 'keeps its definition through update!' do
      s = wah_following
      msg = run(s, 'update! :wah')
      expect(msg).to include(':"wah/lp4/drive" follows a node, kept as a turn line')
      k = s.knob_named(:"wah/lp4/drive")
      expect(k.cell.defined).to eq(0)
    end
  end

  describe 'what was playing (his "a hint now, then sets save their playing state")' do
    PAD = "track :pad, seq(C3, G3).n4.loop.named(:pad_riff) do |v| v.hz.triangle * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.3 end\n".freeze

    def stable(text) = text.sub(/saved: "[^"]*"/, '')

    def load(text)
      s2 = session
      doc = MB::Sound::Session.with_context(session: s2) { io.load(text, session: s2) }
      4.times { s2.process_buffer }
      [s2, doc]
    end

    it 'saves the tracks playing; a loaded set starts them at the next play, and not before' do
      s = session
      run(s, WAH + PAD)
      run(s, 'bg :wah', buffers: 8)
      text = io.dump(s.arrangement, name: 'hw')
      expect(text).to include(%(graph #{io::FORMAT},))
      expect(text).to end_with("\nplaying :wah\n")

      s2, doc = load(text)
      expect(s2.players).to be_empty
      expect(io.loaded_set_line(doc)).to eq('Loaded set hw: tracks wah, pad; play starts :wah, as saved')
      expect(MB::Sound::Session.with_context(session: s2) { MB::Sound.playing }).to eq([:wah])
      # (saved again before it plays: still what the set plays)
      expect(stable(io.dump(s2.arrangement, name: 'hw'))).to eq(stable(text))

      status = MB::Sound::Session.with_context(session: s2) { MB::Sound.play }
      expect(status.state).to eq(:started)
      expect(status.detail).to eq('tracks :wah, as the set was playing when saved')
      4.times { s2.process_buffer }
      expect(s2.players.keys).to eq([:wah])
      expect(stable(io.dump(s2.arrangement, name: 'hw'))).to eq(stable(text))

      # (they start once: stopped, the next play names what to start)
      run(s2, 'stop :wah, fade: 0', buffers: 8)
      status = MB::Sound::Session.with_context(session: s2) { MB::Sound.play }
      expect(status.state).to eq(:idle)
      expect(status.detail).to eq('nothing to start: bg :name starts a track (:wah, :pad); or build a flow (flow do ... end)')
    end

    it 'names the stopped tracks and the scenes after loading a set that played nothing' do
      s = session
      run(s, WAH + "scene :drop, wah: :on\n")
      text = io.dump(s.arrangement, name: 'quiet')
      expect(text).not_to include('playing')
      s2, doc = load(text)
      expect(io.loaded_set_line(doc)).to eq('Loaded set quiet: tracks wah; scenes drop; stopped: bg :wah starts track :wah; go :drop launches a scene')
      status = MB::Sound::Session.with_context(session: s2) { MB::Sound.play }
      expect(status.to_s).to end_with('nothing to start: bg :wah starts track :wah; go :drop launches a scene; or build a flow (flow do ... end)')
    end

    it 'loads an older set stopped, naming what starts it' do
      s = session
      run(s, WAH)
      run(s, 'bg :wah', buffers: 8)
      text = io.dump(s.arrangement, name: 'old').sub(/graph \d+,/, 'graph 33,').sub(/^playing .*\n/, '')
      s2, doc = load(text)
      expect(s2.players).to be_empty
      expect(io.loaded_set_line(doc)).to eq('Loaded set old: tracks wah; stopped: bg :wah starts track :wah')
    end

    it 'saves no playing line while a flow plays (the flow is saved, and play starts it)' do
      s = session
      run(s, WAH + "scene :a, wah: :on\nflow { a 4 }\n", buffers: 8)
      text = io.dump(s.arrangement, name: 'f')
      expect(text).not_to include('playing')
      _, doc = load(text)
      expect(io.loaded_set_line(doc)).to eq('Loaded set f: tracks wah; scenes a; play starts its flow')
    end

    it 'takes track names in the console: the next play starts them' do
      s = session
      run(s, WAH + PAD)
      MB::Sound::Session.with_context(session: s) {
        expect(MB::Sound.playing(:pad)).to eq([:pad])
        expect { MB::Sound.playing(:nope) }.to raise_error(ArgumentError, /no track :nope/)
        MB::Sound.play
      }
      4.times { s.process_buffer }
      expect(s.players.keys).to eq([:pad])
      expect(MB::Sound::Session.with_context(session: s) { MB::Sound.playing }).to eq([:pad])
    end
  end

  describe 'captures (his hardware test: a captured clip missing after loading the set)' do
    let(:ev) { MB::Sound::MIDI::Event }

    # A session whose :larp track captured two clips from a stand-in
    # keyboard (the second with the mod wheel as a lane).
    def captured
      s = session
      notes = [[60, 2.1r, 2.35r], [64, 2.6r, 2.9r], [67, 3.3r, 4.5r]]
      events = notes.flat_map { |n, on, off| [ev.parse([0x90, n, 100], time: on), ev.parse([0x80, n, 64], time: off)] } + [ev.parse([0xb0, 1, 64], time: 2.5r)]
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.sort_by(&:time)))
      b = MB::Sound::Take.console_binding
      con = ->(code) { MB::Sound::Session.with_context(session: s) { b.eval(code) } }
      con.('track(:larp, q: 1) { |c| c.number * c.gate }')
      con.('arm :larp')
      con.('bg :clock, 0.constant, on: :now')
      200.times { s.process_buffer }
      con.('capture :larp, 1')
      60.times { s.process_buffer }
      con.('capture :larp, 2, cc: true')
      200.times { s.process_buffer }
      [s, con]
    end

    it 'saves them and loads them back into captures, when no track plays them' do
      s, con = captured
      expect(s.arrangement.captures.keys).to eq(%i[larp_1 larp_2])
      # (as he did: stop, disarm, untrack the track that played them)
      con.('disarm :larp')
      con.('stop :larp')
      con.('untrack :larp')
      4.times { s.process_buffer }
      text = io.dump(s.arrangement, name: 'caps')
      expect(text).to match(/^larp_1 = events\(/)
      expect(text).to match(/^larp_2 = events\(/)
      expect(text).to include("\ncaptures larp_1: larp_1, larp_2: larp_2\n")
      expect(text).to include('controls: {')

      s2 = session
      MB::Sound::Session.with_context(session: s2) { io.load(text, session: s2) }
      caps = s2.arrangement.captures
      expect(caps.keys).to eq(%i[larp_1 larp_2])
      %i[larp_1 larp_2].each do |k|
        expect(caps[k].to_ruby).to eq(s.arrangement.captures[k].to_ruby)
        expect(caps[k].name).to eq(k)
      end
      expect(io.dump(s2.arrangement, name: 'caps').sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))
    end

    it 'prints a capture a track plays once, the track and captures naming it' do
      s, = captured
      text = io.dump(s.arrangement, name: 'caps')
      expect(text.scan(/^larp_2 = /).length).to eq(1)
      expect(text).to match(/^track\(:larp, larp_2, q: 1\)/)
      s2 = session
      MB::Sound::Session.with_context(session: s2) { io.load(text, session: s2) }
      expect(s2.arrangement.tracks[:larp].clip).to equal(s2.arrangement.captures[:larp_2])
    end

    it 'keeps clips given to captures in the console' do
      s = session
      MB::Sound::Session.with_context(session: s) { MB::Sound.captures(riff: MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n8.loop) }
      expect(s.arrangement.captures[:riff].name).to eq(:riff)
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.captures(riff: 3) } }.to raise_error(ArgumentError, /captures takes names and clips/)
    end
  end
end

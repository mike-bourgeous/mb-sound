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
end

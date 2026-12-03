require_relative '../../../support/midi_writer'

RSpec.describe('Per-note pitch and reverse on kits, samplers, and MIDI (chop-gen-2)', :aggregate_failures) do
  let(:s) { MB::Sound }
  let(:r) { MB::Sound::Rest }

  # +n+ samples of mono +graph+ in 800-sample buffers.
  def render(graph, n = 9600)
    out = []
    while out.sum(&:length) < n
      b = graph.sample(800)
      break if b.nil?
      out << b.dup
    end
    SpecBuffers.join(out)[0...n]
  end

  # The frequency (Hz) of the strongest bin of +x+.
  def peak_hz(x)
    m = MB::Sound.real_fft(x).abs
    i = m[1..].max_index + 1
    i * 48000.0 / (2 * (m.size - 1))
  end

  # The peak of each 600-sample window of +x+.
  def windows(x, count)
    Array.new(count) { |i| x[(i * 600)...((i + 1) * 600)].abs.max }
  end

  context 'MIDI 1.0 bytes and live input' do
    let(:ev) { MB::Sound::MIDI::Event }

    it 'sends a reverse mark as REVERSE_CC around the note-on, after a pitch mark\'s bend' do
      e = ev.note_on(38, 1.0, channel: 9, reverse: true)
      expect(e.reverse).to be(true)
      expect(e.bytes.bytes).to eq([0xb9, 89, 127, 0x99, 38, 127, 0xb9, 89, 0])
      both = ev.note_on(38, 1.0, channel: 9, pitch: 12, reverse: true).bytes.bytes
      expect(both.first(3)).to eq([0xe9, 0, 96])
      expect(both.drop(3)).to eq(e.bytes.bytes)
      expect(ev.note_on(38, 1.0, channel: 9).bytes.bytes).to eq([0x99, 38, 127])
      expect(e.to_s).to include('rev')
    end

    it 'keeps a note-on\'s marks in its bytes through velocity, note, and channel changes' do
      e = ev.note_on(38, 1.0, channel: 9, pitch: 12, reverse: true)
      expect(e.with_velocity(0.5).bytes.bytes).to eq(ev.note_on(38, 0.5, channel: 9, pitch: 12, reverse: true).bytes.bytes)
      expect(e.with_note(40).bytes.bytes).to eq(ev.note_on(40, 1.0, channel: 9, pitch: 12, reverse: true).bytes.bytes)
      expect(e.with_channel(2).bytes.bytes).to eq(ev.note_on(38, 1.0, channel: 2, pitch: 12, reverse: true).bytes.bytes)
    end

    it 'reads REVERSE_CC held at 64 or more as a reverse mark for live notes' do
      path = MidiWriter.write(tmp_path('rev.mid'), tracks: [{
        channel: 0, notes: [[120, 240, 38, 100], [960, 1200, 38, 100], [1920, 2160, 38, 100]], cc: [[0, 89, 127], [480, 89, 0], [1900, 89, 100]],
      }])
      notes = s.midi_file(path)
      mark = render(notes.reverse_mark, 48000 * 2)
      # (120 BPM, 960 ticks a quarter note: notes at 0.0625, 0.5, and 1 s)
      expect([mark[3100], mark[24000 + 100], mark[48000 + 100]]).to eq([1.0, 0.0, 1.0])
    end
  end

  context 'samplers' do
    # One region: a decaying sine, 9000 samples
    let(:data) { Numo::SFloat.cast(Array.new(9000) { |i| Math.sin(i * 0.2) * Math.exp(-i / 3000.0) }) }
    let(:inst) { MB::Sound::Sampler::Instrument.new { |i| i.region(MB::Sound::Sample[data], keys: 38, keytrack: 0, root: 38) } }

    it 'plays reverse-marked notes as the region\'s first sixteenth, backwards, rising into the next step' do
      s.bpm(120)
      clip = s.events([0r, 1/16r, 38, 1.0], [1/4r, 1/16r, 38, 1.0, { reverse: true }], length: 1/2r)
      x = render(clip.sampler(inst), 36000)
      step = MB::Sound::Sampler::Instrument.reverse_samples
      expect(step).to eq(6000) # (a sixteenth at 120 BPM)
      fwd = x[0...6000]
      back = x[24000...30000]
      expect(fwd[0...600].abs.max).to be > fwd[5400...6000].abs.max * 2
      expect(back[0...5].abs.max).to be < 0.01 # (the fade-in where the cut lands)
      expect(back[5400...6000].abs.max).to be > back[300...900].abs.max * 2
      # The region's first 6000 samples backwards, the hit's start last
      expected = Numo::SFloat.cast((200...6000).map { |k| data[5999 - k] })
      expect((back[200...6000] - expected).abs.max).to be < 1e-3
      expect(x[30200...31000].abs.max).to be < 1e-3 # (silent once the trimmed hit has played)
    ensure
      s.bpm(120)
    end

    it 'reads reverse marks only for sources that may carry them, unless asked' do
      plain = s.events([0r, 1/16r, 38, 1.0], length: 1/4r)
      expect(MB::Sound::MIDI.marked?(plain, :reverse)).to be(false)
      g = plain.sampler(inst)
      expect(g.graph.count { |n| n.is_a?(MB::Sound::GraphNode::SamplerVoice) }).to eq(1)
      marked = s.events([0r, 1/16r, 38, 1.0, { reverse: true }], length: 1/4r)
      expect(marked.sampler(inst).graph.count { |n| n.is_a?(MB::Sound::GraphNode::SamplerVoice) }).to eq(2)
      expect(plain.sampler(inst, reverse: true).graph.count { |n| n.is_a?(MB::Sound::GraphNode::SamplerVoice) }).to eq(2)
      expect { inst.play(trigger: 1, number: 38, reverse: :yes) }.to raise_error(ArgumentError, /reverse: is :auto, true, or false/)
    end
  end

  context 'drum machines' do
    def tonal(machine, drum, steps)
      c = s.grid(16, drum => 'X...............').to_clip.chop(*steps)
      machine.call(c)
    end

    [
      ['tr909 low tom', ->(c) { MB::Sound.tr909(c) }, :low_tom],
      ['tr808 snare', ->(c) { MB::Sound.tr808(c) }, :snare],
      ['a kit builder body', ->(c) { MB::Sound.kit(c) { voice(:snare, tune: 120) { |h| h.body(h.tune, decay: 0.3) } } }, :snare],
      ['the 808 voices in a kit design', ->(c) { MB::Sound.kit(c) { tr808 :low_tom } }, :low_tom],
    ].each do |label, machine, drum|
      it "tunes each hit by its pitch mark (#{label})" do
        a = render(tonal(machine, drum, [0, r, r, r, r, r, r, r]), 32768)
        b = render(tonal(machine, drum, [[0, 7], r, r, r, r, r, r, r]), 32768)
        expect(peak_hz(b) / peak_hz(a)).to be_within(0.04).of(2**(7 / 12.0)) # (FFT bins 1.5 Hz apart)
      end
    end

    it 'keeps unmarked sources as they were: no pitch or reverse nodes' do
      k = s.tr909(s.grid(16, snare: 'X...', hat: 'x.x.').to_clip.loop)
      names = k.graph.map(&:class)
      expect(names).not_to include(MB::Sound::Notes::PitchMark, MB::Sound::Notes::ReverseMark)
      expect(s.tr909(s.grid(16, snare: 'X...').to_clip.chop([0, 2]).loop).graph.map(&:class)).to include(MB::Sound::Notes::PitchMark)
    end

    it 'swells a reversed hit on synthesized voices, and plays a sampled voice backwards' do
      s.bpm(120)
      snare = s.grid(16, snare: 'X...............').to_clip
      fwd = render(s.tr808(snare.chop(0, r, r, r)), 6000)
      back = render(s.tr808(snare.chop([0, 0, rev: true], r, r, r)), 6000)
      # Three strokes at 0, 1/48, 2/48 whole notes (0, 2000, 4000 samples), rising
      strokes = [0, 2000, 4000].map { |i| back[i...(i + 300)].abs.max }
      expect(strokes.each_cons(2).all? { |p, q| q > p }).to be(true), strokes.inspect
      expect(strokes.last).to be < fwd[0...200].abs.max
      hat = s.grid(16, hat: 'X...............').to_clip
      h = render(s.tr909(hat.chop([0, 0, rev: true], r, r, r)), 6000)
      w = windows(h, 10).drop_while { |x| x < 1e-3 } # (the 6-bit ROM's tail is silent)
      expect(w.length).to be >= 5
      expect(w.last).to be > w.first * 4 # (the 909's sampled hat rises, backwards)
      expect(w.each_cons(2).count { |p, q| q < p * 0.5 }).to eq(0) # (no strokes)
    ensure
      s.bpm(120)
    end

    it 'rebuilds for a swapped clip with marks it wasn\'t built for' do
      plain = s.grid(16, snare: 'X...').to_clip.loop
      k = s.tr909(plain)
      expect(k.plays_clip?(plain)).to be(true)
      expect(k.plays_clip?(plain.chop(0, [0, 2]).loop)).to be(false)
      expect(k.plays_clip?(plain.chop([0, 0, rev: true]).loop)).to be(false)
      expect(s.tr909(plain.chop([0, 2], [0, 0, rev: true]).loop).plays_clip?(plain.chop([0, 5]).loop)).to be(true)
    end
  end

  it 'keeps reverse marks in events rows of graph documents' do
    clip = s.events([0r, 1/16r, 38, 1.0, { reverse: true }], [1/8r, 1/16r, 38, 0.5], length: 1/4r)
    graph = s.tr909(clip.loop, seed: 5)
    text = MB::Sound::GraphIO.dump(graph, name: :rev)
    expect(text).to include('reverse: true')
    loaded = MB::Sound::GraphIO.load(text)
    a = render(graph, 4800)
    expect(a.abs.max).to be > 0.01
    expect(render(loaded, 4800)).to eq(a)
    expect(s.events([0r, 1r, 38, 1.0, { reverse: false }]).events[0].reverse).to be_nil
    expect { s.events([0r, 1r, 38, 1.0, { reverse: :yes }]) }.to raise_error(ArgumentError, /reverse: mark is true or false/)
  end
end

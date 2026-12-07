require_relative '../../../support/sf2_writer'

# What a looped SoundFont piano costs to render (piano-cost-1, 2026-12-02:
# the maintainer's `track :piano, sf2('FluidR3_GM', preset: 0)`, armed and
# looping a captured clip, reached 60% load at 256-frame buffers).  Every
# zone of such a piano loops, so a voice never ends by itself: after its
# volume envelope finishes, the looped sample plays on at zero gain and the
# modulation envelope releases over 100 s, so each lane that played a note
# kept rendering silence for good.  `ends: :envelope` (the default since
# voice-ends-1) ends the voice where its lane falls asleep after the
# envelope finished; `ends: :sample` keeps the earlier behavior.  These
# count lanes and voices, not wall time.
RSpec.describe('SoundFont piano render cost', :aggregate_failures) do
  let(:m) { MB::Sound }

  # The release is 0.5 s (-1200 timecents), the modulation release ~100 s.
  def piano
    @piano ||= m.sf2(SF2Writer.layered_piano(tmp_path('piano.sf2'), release: -1200), 0)
  end

  # Plays +clip+ on a patch track of the piano (+voices+, +ends+: nil for
  # the instrument's own) at +size+-frame buffers, yielding
  # [seconds, synth] before every buffer.
  def run(clip, seconds, size: 256, voices: 4, ends: nil)
    m.rewind
    m.seed(1)
    out = m::NullOutput.new(channels: 2, buffer_size: size, sleep: false)
    s = m::Session.new(output: out, realtime: false)
    @sessions << s
    syn = nil
    m::Session.with_context(session: s) {
      m.track(:piano) { |c| syn = piano.sampler(c, voices: voices, **(ends ? { ends: ends } : {})) }
      m.bg(:piano, clip)
    }
    (seconds * 48000 / size).ceil.times { |i| yield i * size / 48000.0, syn; s.process_buffer }
  end

  before { @sessions = [] }
  after {
    @sessions.each(&:close)
    m.rewind
  }

  def awake(syn) = syn.skippable_lanes.length - syn.skipped_lanes.length

  # One C4 held for a quarter note (0.5 s at 120 BPM), then 7.5 s of rests.
  let(:one_note) { m.seq(m::C4, *[m::Rest] * 15).n4.loop }

  it 'plays one stereo voice pair a note (lost-link left and right zones joined)' do
    run(one_note, 0.1) { |_, syn| @syn = syn }
    voices = @syn.graph.grep(m::GraphNode::SamplerVoice)
    expect(voices.length).to eq(2 * (4 + 2)) # (4 voices and 2 spares, each one stereo sampler voice pair)
  end

  it 'by default (ends: :envelope), sleeps a released note\'s lane once its release has finished' do
    # released at 0.5 s, silent after its 0.5 s release, asleep at the
    # next grid point after a silent cell of 800 samples: by 1.1 s
    expect(piano.ends).to eq(:envelope)
    seen = {}
    run(one_note, 2) { |t, syn| seen[t.round(2)] = awake(syn) if [0.25, 0.75, 1.1, 1.5, 1.99].any? { |x| (t - x).abs < 0.003 } }
    by_time = seen.sort.to_h
    expect(by_time.values_at(*by_time.keys.select { |t| t < 0.9 })).to all(eq(1))
    expect(by_time.values_at(*by_time.keys.select { |t| t > 1.05 })).to all(eq(0))
  end

  it 'with ends: :sample (the behavior before voice-ends-1), keeps the lane of a released looped note rendering' do
    last = nil
    run(one_note, 4, ends: :sample) { |_, syn| last = awake(syn) }
    expect(last).to eq(1)
    # (also as the instrument's own setting)
    @piano = m.sf2(piano.lineage[2][0], 0, ends: :sample)
    run(one_note, 4) { |_, syn| last = awake(syn) }
    expect(last).to eq(1)
  end

  it 'by default, doesn\'t pile up awake lanes over repeated notes (the climb)' do
    # 24 eighth notes on different keys (a note every 0.25 s, each held
    # 0.25 s, released over 0.5 s): about 0.25 + 0.5 s + a grid cell of
    # notes sound at once, so 3-4 lanes (a note-on wakes the other lanes
    # for a cell too: Synth wakes lanes on channel-wide events), and none
    # once they have rung out
    keys = (48..71).to_a
    clip = m.seq(*keys, *[m::Rest] * 40).n8.loop
    counts = []
    run(clip, 8, voices: 8) { |t, syn| counts << [t, awake(syn)] }
    during = counts.select { |t, _| t > 1 && t < 6 }.map(&:last)
    after_all = counts.select { |t, _| t > 7.0 }.map(&:last)
    expect(during.sum.to_f / during.length).to be < 5
    expect(after_all).to all(eq(0))

    # the behavior before voice-ends-1 (ends: :sample): every lane that
    # played stays awake
    counts.clear
    run(clip, 8, voices: 8, ends: :sample) { |t, syn| counts << [t, awake(syn)] }
    expect(counts.select { |t, _| t > 4 && t < 6 }.map(&:last).min).to be >= 8
    expect(counts.last.last).to be >= 8
  end

  it 'refuses other ends: values, naming the two' do
    expect { piano.play(m::Notes.new(m.seq(m::C4)), ends: :release) }.to raise_error(ArgumentError, /ends: is :sample or :envelope/)
    expect { m.sf2(piano.lineage[2][0], 0, ends: :release) }.to raise_error(ArgumentError, /ends: is :sample or :envelope/)
  end

  it 'takes ends: :sample from sf2 for a plain `track :piano, font`, and prints it (the default prints nothing)' do
    font = m.sf2(piano.lineage[2][0], 0, ends: :sample)
    expect(font.ends).to eq(:sample)
    m.rewind
    s = m::Session.new(output: m::NullOutput.new(channels: 2, buffer_size: 256, sleep: false), realtime: false)
    @sessions << s
    m::Session.with_context(session: s) {
      m.track(:piano, font)
      m.bg(:piano, one_note)
    }
    (2 * 48000 / 256).times { s.process_buffer }
    # (the track's synth: the one that played; the warm-up's sandbox copy didn't)
    syns = ObjectSpace.each_object(m::Synth).select { |y|
      y.graph.grep(m::GraphNode::SamplerVoice).any? { |v| v.instrument.regions.equal?(font.regions) } && y.skipped_lanes.any?
    }
    expect(syns.length).to eq(1)
    expect(awake(syns[0])).to eq(1)
    notes = m.seq(m::A4.n8).notes
    expect(m.synth(notes, voices: 1) { |v| font.play(v) }.to_ruby).to include('ends: :sample).play(v)')
    expect(m.synth(notes, voices: 1) { |v| piano.play(v) }.to_ruby).not_to include('ends:')
    expect(m.sf2(piano.lineage[2][0], 0, ends: :envelope).lineage).to eq(piano.lineage)
  end

  # A kit of short one-shots under a ~100 s release (acoustic SoundFont
  # kits' releaseVolEnv; sf2-cost-1): the hit's sample ends long before
  # its envelope, so the lane rendered silence while it released.
  it 'by default, sleeps a kit lane once its one-shot ended under a long release (not with ends: :sample)' do
    path = tmp_path('kit.sf2')
    data = Array.new(2400) { |i| Math.sin(i * 0.05) * Math.exp(-i / 500.0) }
    SF2Writer.write(path, samples: [{ name: 'hit', data: data, rate: 48000, pitch: 60 }],
      instruments: [{ name: 'Kit', global: { release_vol_env: 8000 }, zones: [{ key_range: [36, 38], sample_id: 0 }] }],
      presets: [{ name: 'Kit', program: 0, bank: 128, zones: [{ instrument: 0 }] }])
    beat = m.seq(m::C2, *[m::Rest] * 7).n8.loop
    [nil, :sample].each do |ends|
      kit = ends ? m.sf2(path, [128, 0], ends: ends) : m.sf2(path, [128, 0])
      m.rewind
      s = m::Session.new(output: m::NullOutput.new(channels: 2, buffer_size: 256, sleep: false), realtime: false)
      @sessions << s
      syn = nil
      m::Session.with_context(session: s) {
        m.track(:kit) { |c| syn = kit.sampler(c, voices: 4) }
        m.bg(:kit, beat)
      }
      counts = []
      (3 * 48000 / 256).times { |i| counts << awake(syn) if i * 256 > 48000; s.process_buffer }
      # (the 50 ms hit ends; a cell of silence later the lane sleeps until
      # the next hit, 2 s later; with :sample its envelope releases on)
      if ends.nil?
        expect(counts.count(0)).to be > counts.length * 0.8
      else
        expect(counts.min).to be >= 1
      end
    end
  end

  # Documents and library files saved while ends: :sample was the default
  # (graph format 18 and older, library format 2 and older) printed
  # nothing for it; they load as they played then.
  describe 'documents saved before voice-ends-1' do
    def samples(graph, buffers: 1000)
      graph = graph.mixdown
      out = []
      buffers.times { out << graph.sample(256).dup }
      SpecBuffers.join(out)
    end

    it 'loads sf2 instruments without ends: as ends: :sample in graph documents older than format 19, saving it back' do
      # (one voice, a note every 2 s held for 1 s: its 0.5 s release ends
      # before the next note reuses the lane)
      clip = m.seq(m::C4, m::Rest, m::E4, m::Rest).n2.loop
      path = piano.lineage[2][0]
      doc = m::GraphIO.dump(m.sf2(path, 0).sampler(clip, voices: 1), inputs: { midi: clip })
      expect(doc).to match(/^graph #{m::GraphIO::FORMAT}\b/)
      expect(doc).not_to include('ends:')

      base = File.dirname(path)
      doc = doc.gsub("#{base}/", '') # (documents name files relative to themselves)
      old = doc.sub(/^graph \d+\b/, 'graph 18')
      loaded = m::GraphIO.load(old, inputs: { midi: clip }, base_dir: base)
      # (and dc: :keep, since format :sf2_dc: sampler_dc_spec.rb)
      expect(m::GraphIO.dump(loaded, inputs: { midi: clip })).to include('ends: :sample, dc: :keep)')
      kept = samples(m.sf2(path, 0, ends: :sample, dc: :keep).sampler(clip, voices: 1))
      now = samples(m.sf2(path, 0).sampler(clip, voices: 1))
      expect(samples(loaded)).to eq(kept)
      expect((now - kept).abs.max).to be > 1e-3 # (the two differ in this clip: reused lanes)
      expect(samples(m::GraphIO.load(doc, inputs: { midi: clip }, base_dir: base))).to eq(now)
      # an explicit ends: stays as written
      explicit = m::GraphIO.load(old.sub('preset: 0)', 'preset: 0, ends: :envelope)'), inputs: { midi: clip }, base_dir: base)
      expect(m::GraphIO.dump(explicit, inputs: { midi: clip })).not_to include('ends:')
    end

    it 'loads sfz, Instrument.new, and .layered without ends: as ends: :sample in older documents' do
      dir = File.dirname(tmp_path('x'))
      wav = File.join(dir, 'tone.flac')
      m.write(wav, [Numo::NMath.sin(Numo::SFloat.new(4800).seq * 0.05)], overwrite: true)
      File.write(File.join(dir, 'tone.sfz'), "<global> ampeg_attack=0.001 ampeg_release=0.05\n<region> sample=tone.flac\n")
      sfz = m.sfz(File.join(dir, 'tone.sfz'))
      inst = m::Sampler::Instrument.new(envelope: [0.002, 0.02, 0.6, 0.03]) { |i| i.region(m::Sample[wav], keys: 0..64) }
      layered = m::Sampler::Instrument.layered(inst, m::Sampler::Instrument.new { |i| i.region(m::Sample[wav], keys: 60..127) })
      clip = m.seq(m::C4, m::E4).n8.loop
      graph = sfz.sampler(clip, voices: 1) + inst.sampler(clip, voices: 1) + layered.sampler(clip, voices: 1)
      doc = m::GraphIO.dump(graph, inputs: { midi: clip }).gsub("#{dir}/", '')
      expect(doc).not_to include('ends:')
      again = m::GraphIO.dump(m::GraphIO.load(doc.sub(/^graph \d+\b/, 'graph 18'), inputs: { midi: clip }, base_dir: dir), inputs: { midi: clip })
      expect(again).to include('sfz("tone.sfz", ends: :sample)')
      expect(again.scan('ends: :sample').length).to eq(5) # (sfz, new, layered, and the layered's two layers)
      expect(m.sfz(File.join(dir, 'tone.sfz'), ends: :sample).ends).to eq(:sample)
    end

    it 'upgrades library format 2 text: instrument calls without ends: gain ends: :sample' do
      fl = m::Library::FileLoader
      text = <<~RUBY
        library 2
        instrument :keys do |midi|
          a = sf2("GM", preset: 0)
          b = sf2 "GM", preset: 1
          c = Sampler::Instrument.new { |i| i.region(Sample["x.flac"]) }
          d = MB::Sound::Sampler::Instrument.layered(sf2("GM", 2, ends: :envelope), sfz("p.sfz"))
          font = sf2("GM")
          a.sampler(midi) + b.sampler(midi)
        end
      RUBY
      up = fl.upgrade(text, 2)
      expect(up).to start_with("library #{m::Library::FORMAT}\n")
      # (SoundFont instruments gain dc: :keep too, library format 4: sampler_dc_spec.rb)
      expect(up).to include('sf2("GM", preset: 0, ends: :sample, dc: :keep)', 'sf2 "GM", preset: 1, ends: :sample, dc: :keep', 'Sampler::Instrument.new(ends: :sample) { |i|',
                            'layered(sf2("GM", 2, ends: :envelope, dc: :keep), sfz("p.sfz", ends: :sample), ends: :sample)', 'font = sf2("GM")')
      expect(fl.upgrade(up, m::Library::FORMAT)).to equal(up)
      # (format 1 text gains both changes)
      expect(fl.upgrade("library 1\nclip :x, tween([0, 1])\ninstrument :y do |midi|\n  sfz('p.sfz').sampler(midi)\nend\n", 1)).to include(
        'tween([0, 1], loop: true)', "sfz('p.sfz', ends: :sample)"
      )
    end
  end
end

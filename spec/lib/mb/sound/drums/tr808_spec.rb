RSpec.describe(MB::Sound::Drums::TR808, :aggregate_failures) do
  # One accented hit (X) at 0 s and a plain hit (x) at 1 s (quarter notes at
  # 120 BPM), not looping.
  let(:hits) { MB::Sound.grid(4, 'X.x.') }

  # Samples +node+ in 800-sample buffers until it ends or +seconds+ pass.
  def collect(node, seconds = 5)
    out = []
    total = 0
    while total < seconds * 48000 && (buf = node.sample(800))
      out << buf.dup
      total += buf.length
    end
    Numo::SFloat.hstack(out)
  end

  def peak(data, from, to)
    data[(from * 48000).round...(to * 48000).round].abs.max
  end

  def rms(data, from, to)
    d = data[(from * 48000).round...(to * 48000).round]
    Math.sqrt((d**2).mean)
  end

  # Frequency from zero crossings between +from+ and +to+ seconds.
  def frequency(data, from, to)
    d = data[(from * 48000).round...(to * 48000).round]
    crossings = ((d[0...-1] * d[1..]) < 0).count_true
    crossings / 2.0 / (to - from)
  end

  described_class::VOICES.each do |name, defaults|
    describe ".#{name}" do
      it 'rings at its level for an accent, 6 dB lower for a plain hit, and ends' do
        data = collect(described_class.public_send(name, hits, level: 1))
        accent = peak(data, 0, 0.5)
        plain = peak(data, 1, 1.5)

        # The snare at snappy 0.3 (the user's pick) peaks lower: its noise
        # no longer stacks on the heads' first peak
        expect(accent).to be_between(name == :snare ? 0.6 : 0.7, 1.1)
        # (the clap is noise, whose peaks move by +-2 dB with the noise
        # drawn: its first 100 ms by RMS, -4.6 to -6.7 dB over seeds)
        ratio = name == :clap ? rms(data, 1, 1.1) / rms(data, 0, 0.1) : plain / accent
        expect(ratio.to_db).to be_between(-8.5, -3.5)
        expect(data.length).to be < 48000 * (2 + defaults[:decay] * 1.3 + 0.5)
        expect(data[-4800..].abs.max).to be < 1e-3
      end

      it 'scales with level' do
        a = collect(described_class.public_send(name, hits, level: 1), 0.5)
        MB::Sound.seed(0)
        b = collect(described_class.public_send(name, hits, level: 0.5), 0.5)
        MB::Sound.seed(0)
        expect(peak(b, 0, 0.5)).to be_within(0.15 * peak(a, 0, 0.5)).of(0.5 * peak(a, 0, 0.5))
      end
    end
  end

  it 'plays a trigger signal' do
    trig = MB::Sound::ArrayInput.new(data: [Numo::SFloat[1, *([0] * 9599)]])
    data = collect(described_class.kick(trig))
    expect(peak(data, 0, 0.1)).to be > 0.5
  end

  it 'takes every hit of a MIDI source' do
    data = collect(described_class.cowbell(MB::Sound::Notes.new(MB::Sound.grid(4, 'x.x.'))))
    expect(peak(data, 0, 0.3)).to be > 0.2
    expect(peak(data, 1, 1.3)).to be > 0.2
  end

  it 'tunes the kick, and takes Pitches and nodes as knobs' do
    low = collect(described_class.kick(hits, tune: 45), 1)
    high = collect(described_class.kick(hits, tune: 60), 1)
    note = collect(described_class.kick(hits, tune: MB::Sound::A1), 1)
    moving = collect(described_class.kick(hits, tune: 50.constant), 1)

    expect(frequency(low, 0.1, 0.9)).to be_within(1.5).of(45)
    expect(frequency(high, 0.1, 0.9)).to be_within(1.5).of(60)
    expect(frequency(note, 0.1, 0.9)).to be_within(1.5).of(55)
    expect(frequency(moving, 0.1, 0.9)).to be_within(1.5).of(50)
  end

  it 'sweeps the kick pitch up at the strike by sigh' do
    # The first half cycle (positive) ends sooner when the pitch starts high
    half = ->(d) { (d[10..] < 0).where.to_a.first + 10 }
    data = collect(described_class.kick(hits, sigh: 1.0, tone: 0), 0.1)
    flat = collect(described_class.kick(hits, sigh: 0, tone: 0), 0.1)
    expect(half.(flat)).to be_within(20).of(48000 / 52 / 2)
    expect(half.(data)).to be < 0.8 * half.(flat)
  end

  it 'makes longer decays ring longer' do
    short = collect(described_class.kick(hits, decay: 0.3), 1)
    long = collect(described_class.kick(hits, decay: 2), 1)
    expect(peak(short, 0.4, 0.5)).to be < 1e-3 * 2
    expect(peak(long, 0.4, 0.5)).to be > 0.1
  end

  it 'adds snare noise with snappy' do
    hf = ->(snappy) {
      MB::Sound.seed(0)
      d = collect(described_class.snare(hits, snappy: snappy), 0.3)
      (d[1..] - d[0...-1]).abs.sum # high-frequency content
    }
    expect(hf.(1.0)).to be > 3 * hf.(0.05)
  end

  it 'keeps the snare heads short and the noise longer (round 2 heads; noise at snappy 0.6)' do
    heads = collect(described_class.snare(hits, snappy: 0), 1)
    MB::Sound.seed(0)
    full = collect(described_class.snare(hits, snappy: 0.6), 1)
    # Heads ring 0.25 s to -60 dB: under -40 dB of their peak by 0.2 s
    expect(peak(heads, 0.2, 0.5) / peak(heads, 0, 0.1)).to be < 0.01
    # The noise (snappy 0.6: 0.25 s to -60 dB) is most of the first 50 ms
    noise = full[0...2400] - heads[0...2400]
    expect(Math.sqrt((noise**2).mean)).to be > Math.sqrt((heads[0...2400]**2).mean)
  end

  it 'brightens the kick click with tone' do
    hf = ->(tone) {
      d = collect(described_class.kick(hits, tone: tone), 0.02)
      (d[1..] - d[0...-1]).abs.max
    }
    expect(hf.(1.0)).to be > 2 * hf.(0.0)
  end

  it 'chokes the open hat with the choke source' do
    open = MB::Sound.grid(4, 'x...')
    closed = MB::Sound.grid(16, '..x.')
    data = collect(described_class.open_hat(open, choke: closed, decay: 2), 0.4)
    free = collect(described_class.open_hat(MB::Sound.grid(4, 'x...'), decay: 2), 0.4)
    # The closed hat hits at 0.25 s; the choke releases over 3 ms
    expect(peak(data, 0.27, 0.35)).to be < 0.01 * peak(data, 0, 0.1)
    expect(peak(free, 0.27, 0.35)).to be > 0.1 * peak(free, 0, 0.1)
  end

  it 'makes every hit full level with accent: 0.db' do
    data = collect(described_class.claves(hits, accent: 0.db), 1.5)
    expect(peak(data, 1, 1.5)).to be_within(0.01).of(peak(data, 0, 0.5))
  end

  describe 'velocity curves' do
    # Impulses at full velocity, the grid's plain velocity, and MIDI 64
    let(:heights) { [1.0, MB::Sound::Sequence::Clip::DEFAULT_VELOCITY, 64 / 127.0, 16 / 127.0] }
    def impulses
      MB::Sound::ArrayInput.new(data: [Numo::SFloat[*heights.flat_map { |h| [h, 0, 0, 0] }]])
    end

    def levels(curve, accent = 6.db)
      out = MB::Sound::Drums.accented(impulses, accent, curve: curve).sample(16)
      heights.each_index.map { |i| (out[i * 4] / out[0]).to_db }
    end

    it 'puts a grid x (velocity 0.75) accent dB below an X with :grid' do
      l = levels(:grid)
      expect(l[1]).to be_within(1e-4).of(-6)
      expect(l[2]).to be_within(0.01).of(-14.3)
      expect(levels(:grid, 12.db)[1]).to be_within(1e-4).of(-12)
      expect(levels(:grid, 2)[1]).to be_within(1e-4).of(-20 * Math.log10(2)) # a bare number is a linear gain
    end

    it 'puts MIDI velocity 64 accent dB below 127 with :midi, about linear at 6 dB' do
      l = levels(:midi)
      expect(l[1]).to be_within(0.05).of(-2.5)
      expect(l[2]).to be_within(1e-4).of(-6)
      expect(l[3]).to be_within(0.01).of(20 * Math.log10(16 / 127.0) * 1.008)
      expect(levels(:midi, 12.db)[2]).to be_within(1e-4).of(-12)
    end

    it 'raises for an unknown curve' do
      expect { MB::Sound::Drums.accented(impulses, 6.db, curve: :log) }.to raise_error(ArgumentError, /Unknown velocity curve :log/)
    end

    it 'picks :grid for clips and grids, :midi for MIDI files, or the given curve' do
      expect(described_class.kick(hits).knobs[:velocity_curve]).to eq(:grid)
      expect(described_class.kick(MB::Sound::Notes.new(hits)).knobs[:velocity_curve]).to eq(:grid)
      expect(described_class.kick(MB::Sound::Notes.new('spec/test_data/c2_sustain.mid')).knobs[:velocity_curve]).to eq(:midi)
      expect(described_class.kick(hits, velocity_curve: :midi).knobs[:velocity_curve]).to eq(:midi)
      expect(MB::Sound.tr808('spec/test_data/c2_sustain.mid')[:kick].knobs[:velocity_curve]).to eq(:midi)
      expect(MB::Sound.tr808(MB::Sound.grid(4, kick: 'x')).voices.values.map { |v| v.knobs[:velocity_curve] }).to eq([:grid])
      expect(MB::Sound.tr808(MB::Sound.seq(36, 38)).voices.values.map { |v| v.knobs[:velocity_curve] }).to eq([:grid, :grid])
    end

    it 'plays a performed clip (recorded from live MIDI) like live MIDI: :midi, every voice of the map' do
      ev = ->(note) { MB::Sound::Sequence::Event.new(start: 0r, length: 1 / 8r, value: note, velocity: 0.5) }
      played = MB::Sound::Sequence::Clip.new([ev.(36)], length: 1, loop: true, performed: true)
      expect(MB::Sound::Drums.velocity_curve(played)).to eq(:midi)
      expect(MB::Sound::Drums.velocity_curve(played.transpose(2).quantize(16))).to eq(:midi)
      kit = MB::Sound.tr808(played)
      expect(kit.names).to eq(described_class::VOICES.keys)
      expect(kit.voices.values.map { |v| v.knobs[:velocity_curve] }.uniq).to eq([:midi])
      # (an empty one too: a recording's placeholder)
      expect(MB::Sound.tr808(MB::Sound::Sequence::Clip.new([], length: 1, loop: true, performed: true)).names.length).to eq(described_class::VOICES.length)
      expect { MB::Sound.tr808(MB::Sound::Sequence::Clip.new([], length: 1, loop: true)) }.to raise_error(ArgumentError, /plays a TR-808 voice/)
    end

    it 'says which clips a kit can take in a swap (Kit#plays_clip?)' do
      ev = ->(note) { MB::Sound::Sequence::Event.new(start: 0r, length: 1 / 8r, value: note, velocity: 0.5) }
      kicks = MB::Sound::Sequence::Clip.new([ev.(36)], length: 1, loop: true)
      hats = MB::Sound::Sequence::Clip.new([ev.(42)], length: 1, loop: true)
      played = MB::Sound::Sequence::Clip.new([ev.(42)], length: 1, loop: true, performed: true)
      kit = MB::Sound.tr808(kicks)
      expect(kit.plays_clip?(kicks.transpose(0))).to eq(true)
      expect(kit.plays_clip?(hats)).to eq(false)   # no hat voice
      expect(kit.plays_clip?(MB::Sound::Sequence::Clip.new([ev.(36)], length: 1, performed: true))).to eq(false) # another curve
      live = MB::Sound.tr808(played)
      expect(live.plays_clip?(played.transpose(1))).to eq(true)
      expect(live.plays_clip?(kicks)).to eq(false)
      expect(MB::Sound.tr808(kicks, velocity_curve: :midi).plays_clip?(played)).to eq(false) # (no hat)
      expect(MB::Sound.tr808(played, velocity_curve: :grid).plays_clip?(hats)).to eq(true) # a given curve stays
    end

    it 'plays MIDI velocity 64 6 dB quieter than 127 with :midi (14.3 dB with :grid)' do
      notes = ->(curve) {
        clip = MB::Sound::Sequence::Clip.new([127, 64].each_with_index.map { |v, i| MB::Sound::Sequence::Event.new(start: i / 2r, length: 1 / 8r, value: 75, velocity: v / 127.0) })
        collect(described_class.claves(clip, velocity_curve: curve), 2)
      }
      d = notes.(:midi)
      expect((peak(d, 1, 1.15) / peak(d, 0, 0.5)).to_db).to be_within(0.1).of(-6)
      d = notes.(:grid)
      expect((peak(d, 1, 1.15) / peak(d, 0, 0.5)).to_db).to be_within(0.1).of(-14.3)
    end
  end

  it 'raises for unknown voices and knobs' do
    expect { described_class.voice(:tabla, hits) }.to raise_error(ArgumentError, /Unknown TR-808 voice/)
    expect { described_class.kick(hits, snappy: 1) }.to raise_error(ArgumentError, /Unknown kick knob :snappy.*tune/)
  end

  it 'finds voices by alias, GM name, and GM note' do
    expect(described_class.voice_name(:bd)).to eq(:kick)
    expect(described_class.voice_name(:hat)).to eq(:closed_hat)
    expect(described_class.voice_name(:pedal_hat)).to eq(:closed_hat)
    expect(described_class.voice_name(:ride)).to eq(:cymbal)
    expect(described_class.voice_name(56)).to eq(:cowbell)
    expect(described_class.voice_name(:tambourine)).to eq(:maracas) # (no tambourine: the roles' fallback, shaker; drum-gen-1)
    expect(described_class.voice_name(:crash_choke)).to be_nil
  end

  it 'routes every GM note to one voice' do
    notes = described_class::GM_MAP.values.flatten
    expect(notes.uniq.length).to eq(notes.length)
    expect(described_class::GM_MAP.keys.sort).to eq(described_class::VOICES.keys.sort)
  end

  describe MB::Sound::Drums::Voice do
    let(:tr808) { MB::Sound::Drums::TR808 }

    it 'skips an idle graph and wakes for the next hit, close to rendering every buffer' do
      pattern = MB::Sound.grid(4, 'x...').loop
      skipping = tr808.kick(pattern, decay: 0.2)
      exact = tr808.kick(MB::Sound.grid(4, 'x...').loop, decay: 0.2, skip_idle: false)
      a = collect(skipping, 4.5)
      b = collect(exact, 4.5)
      expect(skipping.skippable?).to eq(true)
      expect(exact.skippable?).to eq(false)
      expect(peak(a, 2, 2.5)).to be > 0.3
      expect((a - b).abs.max).to be < 1e-5
      expect(skipping.sleeping?).to eq(true)
    end

    it 'keeps knobs that follow notes in step while skipped' do
      notes = MB::Sound.seq(MB::Sound::A1, MB::Sound::A1, MB::Sound::E2, MB::Sound::E2).n4.loop
      kick = tr808.kick(MB::Sound.grid(4, 'x.x.').loop, tune: notes.freq, decay: 0.15, sigh: 0)
      data = collect(kick, 2)
      expect(kick.skippable?).to eq(true)
      # Hits at 0 s (A1) and 1 s (E2), the voice skipped in between
      expect(frequency(data, 0.02, 0.12)).to be_within(6).of(55)
      expect(frequency(data, 1.02, 1.12)).to be_within(8).of(82.4)
      expect(kick.sleeping?).to eq(true)
    end

    # (node-traits-1: a delay answers from its line, NodeTraits)
    it 'skips graphs with delays once their lines hold only silence' do
      clap = tr808.clap(MB::Sound.grid(4, 'x...').loop)
      collect(clap, 0.4)
      expect(clap.skippable?).to eq(true)
      expect(clap.sleeping?).to eq(true)
    end

    it 'describes itself' do
      v = tr808.kick(hits, tune: 48)
      expect(v.to_s).to include('kick', 'tune: 48')
      expect(v.name).to eq(:kick)
      expect(v.knobs[:tune]).to eq(48)
      expect(v.notes.length).to eq(1)
    end
  end

  describe 'idle skipping with shared nodes' do
    # Hits at 0 and 1.5 s: the voice sleeps for over a second in between
    let(:sparse) { MB::Sound.grid(4, 'x..x') }

    # fixes-9: what a sleeping voice reads was decided at its first buffer,
    # so a reader of its metal bank made later wasn't kept in step and the
    # voice's branch overflowed (BranchBufferOverflow) when it woke
    it 'keeps a branch read outside the voice in step, even one made after the voice started' do
      m = described_class.metal
      v = described_class.closed_hat(sparse, metal: m)
      v.sample(800)
      outside = m * 1
      sleeping = []
      out = 150.times.map { b = v.sample(800).dup; sleeping << v.sleeping?; outside.sample(800); b }
      expect(sleeping[60]).to eq(true)
      data = Numo::SFloat.hstack(out)
      expect(peak(data, 0, 0.1)).to be > 0.01
      expect(peak(data, 1.5, 1.6)).to be > 0.5 * peak(data, 0, 0.1)
    end

    # fixes-9: like Synth lanes (fixes-8), a branch made while building the
    # voice and read by nothing (an unused `band * 0.5`) made the voice
    # read its branch while asleep, running its noise and filter on
    it "isn't changed by unread nodes made while building the voice" do
      outs = [false, true].map { |extra|
        MB::Sound.seed(3)
        tap = nil
        own = MB::Sound::Drums::Voice::Own.new
        graph = own.building {
          tap = MB::Sound::Drums::Voice::Tap.new('trigger')
          band = MB::Sound.noise.filter(:bandpass, cutoff: 3000, quality: 1.5)
          _unread = band * 0.5 if extra # never read
          band * MB::Sound::Drums.decay_env(tap, 0.05)
        }
        v = MB::Sound::Drums::Voice.new(
          graph: graph, name: :noise, machine: :test, inputs: [[MB::Sound::Notes.new(sparse).trigger, tap]], own: own
        )
        sleeping = []
        out = 150.times.map { b = v.sample(800).dup; sleeping << v.sleeping?; b }
        expect(sleeping[60]).to eq(true)
        Numo::SFloat.hstack(out)
      }
      expect(peak(outs[0], 1.5, 1.6)).to be > 0.1
      expect(outs[1]).to eq(outs[0])
    end
  end
end

RSpec.describe(MB::Sound::Sampler, :aggregate_failures) do
  let(:ones) { MB::Sound::Sample[Numo::SFloat.ones(9600)] }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  # Samples of +node+ in buffers of +size+ (dup'd and joined).
  def take(node, n, size = 800)
    out = []
    got = 0
    while got < n
      b = node.sample([size, n - got].min)
      break if b.nil?
      out << b.dup
      got += b.length
    end
    Numo::SFloat.hstack(out)
  end

  describe MB::Sound::Sampler::Instrument do
    it 'reads region options' do
      s = ones
      inst = described_class.new { |i|
        i.region(s, keys: MB::Sound::C2..MB::Sound::B3, vel: 0.0..0.5, root: MB::Sound::C3)
        i.region(s, keys: 70, vel: 64...100, seq: [2, 3], rand: 0.25..0.5, keytrack: 0, veltrack: 1, tune: 1, gain: -6.db)
      }
      a, b = inst.regions
      expect(a.keys).to eq([36, 59])
      expect(a.vel).to eq([0, 64])
      expect(a.root).to eq(48)
      expect(b.keys).to eq([70, 70])
      expect(b.vel).to eq([64, 99])
      expect(b.seq).to eq([2, 3])
      expect(b.rand).to eq([0.25, 0.5])
      expect(b.gain).to be_within(1e-3).of(0.501)
      expect(inst.channel_count).to eq(1)
      expect(inst).to be_one_shot
      expect(inst.regions).to be_frozen
      expect { inst.region(s) }.to raise_error(FrozenError)
      expect { described_class.new { |i| i.region(s, seq: [3, 2]) } }.to raise_error(ArgumentError, /seq/)
      expect { described_class.new }.to raise_error(ArgumentError, /at least one/)
    end

    it 'plays from a synth on the exact note-on sample, holding one-shot voices until the sample ends' do
      transport = MB::Sound::Sequence::Transport.new(bpm: 120)
      clip = MB::Sound.seq(MB::Sound::C4.n32, MB::Sound::Rest.n4.d, MB::Sound::E4.n32).stream(transport: transport)
      s = ones
      syn = MB::Sound.synth(clip, voices: 1) { |v| s.play(v) }
      out = take(syn, 48000)
      on = (out.abs > 0.5).where
      expect(on[0]).to be <= 1
      # The 1/32 note is 3000 samples, but the one-shot plays all 9600
      expect(out[9000...9500].abs.min).to be > 0.5
      start = ((1/32r + 3/8r) * 2 * 48000).round # whole notes are 2 s at 120 BPM
      rise = (out[11000..].abs > 0.5).where[0] + 11000
      expect(rise).to be_within(1).of(start)
    end

    it 'plays stereo samples as a Channels bundle' do
      st = MB::Sound::Sample[[Numo::SFloat.ones(100), Numo::SFloat.ones(100) * -1]]
      out = st.node
      expect(out).to be_a(MB::Sound::GraphNode::Channels)
      l = take(out[0], 200)
      expect(l[10]).to be > 0.9
    end

    it 'plays a sample once as a node, then ends' do
      n = ones[0...1000].node
      a = n.sample(800)
      expect(a[100]).to be_within(1e-3).of(1)
      b = n.sample(800)
      expect(b[199]).to be_within(1e-3).of(1) if b
      expect(n.sample(800)).to be_nil
    end

    it 'chokes notes by group and off_by in synth voices, fading voices without an envelope like ChokeGate' do
      m = MB::Sound
      half = m::Sample[Numo::SFloat.new(9600).fill(0.5)]
      inst = described_class.new { |i|
        i.region(ones, keys: m::As2, group: :open, off_by: :closed) # cut by the closed hat, not by itself
        i.region(half, keys: m::Fs2, choke: :closed)                # cuts the open hat and itself
        i.region(half, keys: m::C2, choke: 0)                        # no group
      }
      expect(inst.regions.map { |r| [r.group, r.off_by] }).to eq([[:open, :closed], [:closed, :closed], [nil, nil]])
      expect { described_class.new { |i| i.region(ones, choke: 'hats') } }.to raise_error(ArgumentError, /choke group/)
      expect(described_class.new { |i| i.region(ones) }.choke_map).to be_nil

      transport = m::Sequence::Transport.new(bpm: 120)
      run = ->(*rows) {
        clip = m.events(*rows.map { |t, note| [t, 1/32r, note, 1.0] }, length: 1)
        take(m.synth(clip.stream(transport: transport), voices: 4) { |v| inst.play(v) }, 12000, 128)
      }
      open = run.([0, m::As2])
      closed = run.([0, m::Fs2])
      # the closed hat at 6000 samples cuts the open hat over 144 samples
      cut = run.([0, m::As2], [1/16r, m::Fs2])
      ramp = Numo::SFloat.new(144).seq(144, -1) / 144
      expect(cut[0...6000]).to eq(open[0...6000])
      expect((cut[6000...6144] - open[6000...6144] * ramp - closed[0...144]).abs.max).to be < 1e-6
      expect((cut[6144..] - closed[144...6000]).abs.max).to eq(0)
      # the open hat doesn't cut the closed one, nor itself; the closed hat cuts itself
      both = run.([0, m::Fs2], [1/16r, m::As2])
      expect((both[6000..] - closed[6000..] - open[0...6000]).abs.max).to be < 1e-6
      expect((run.([0, m::As2], [1/16r, m::As2])[6000..] - open[6000..] - open[0...6000]).abs.max).to be < 1e-6
      expect(run.([0, m::Fs2], [1/16r, m::Fs2])[6144..]).to eq(closed[144...6000])
      expect((run.([0, m::As2], [1/16r, m::C2])[6000..] - open[6000..] - run.([0, m::C2])[0...6000]).abs.max).to be < 1e-6

      # without a synth lane (no allocator), nothing chokes
      notes = m.events([0, 1/32r, m::As2, 1.0], [1/16r, 1/32r, m::Fs2, 1.0], length: 1).notes
      solo = take(inst.play(notes, seed: 1), 7000)
      expect(solo[6500]).to be_within(1e-3).of(0.5) # (one voice: the closed hat restrikes it)
    end

    it 'fades voices stolen by their synth (steal_fade, on by default)' do
      m = MB::Sound
      inst = described_class.new { |i| i.region(ones) }
      transport = m::Sequence::Transport.new(bpm: 120)
      # two voices and a spare: the third note (6000) steals the first lane
      clip = m.events([0, 1/4r, m::C4, 1.0], [1/32r, 1/4r, m::E4, 1.0], [1/16r, 1/4r, m::G4, 1.0], length: 1)
      run = ->(size, **opts) { take(m.synth(clip.stream(transport: transport), voices: 2, spares: 1) { |v| inst.play(v, **opts) }, 9000, size) }
      plain = run.(800, steal_fade: false)
      expect(plain[7000]).to be_within(1e-5).of(3) # without steal_fade the stolen voice rings on
      faded = run.(800)
      expect(run.(800, steal_fade: true)).to eq(faded)
      # (the stolen voice plays 1.0 there: its fade is the difference)
      ramp = Numo::SFloat.new(144).seq(144, -1) / 144
      expect(faded[0...6000]).to eq(plain[0...6000])
      expect(((plain - faded)[6000...6144] - (1 - ramp)).abs.max).to be < 1e-5
      expect(((plain - faded)[6144..] - 1).abs.max).to be < 1e-5
      expect(run.(127)).to eq(faded)
      expect(run.(7)).to eq(faded)
      ten = plain - run.(800, steal_fade: 10.ms)
      expect(ten[6000 + 240]).to be_within(1e-5).of(0.5)
      expect(ten[6479]).to be_within(1e-5).of(1 - 1 / 480.0)
      expect(ten[6480]).to be_within(1e-5).of(1)
      expect { inst.play(m.seq(m::C4).notes, steal_fade: -1) }.to raise_error(ArgumentError, /steal_fade/)

      # an enveloped instrument already fades through its envelope's choke
      env = described_class.new(envelope: [0.0005, 0.01, 1, 0.006]) { |i| i.region(ones) }
      a = take(m.synth(clip.stream(transport: transport), voices: 2, spares: 1) { |v| env.play(v, steal_fade: false) }, 9000)
      b = take(m.synth(clip.stream(transport: transport), voices: 2, spares: 1) { |v| env.play(v) }, 9000)
      expect((a - b).abs.max).to eq(0)
    end

    it 'plays chop clips with slice and pitch apart' do
      rec = MB::Sound::Sample[Numo::SFloat.cast(Numo::DFloat.new(4800).seq.map { |i| Math.sin(i * 0.05) })]
      brk = rec.slices(4)
      transport = MB::Sound::Sequence::Transport.new(bpm: 120)
      a = take(brk.chop(1, MB::Sound::Rest).stream(transport: transport).then { |c| brk.sampler(c) }, 4000)
      b = take(brk.chop(1, MB::Sound::Rest).transpose(12).stream(transport: transport).then { |c| brk.sampler(c) }, 4000)
      expect((a.abs > 0).where[-1]).to be_within(2).of(1199)
      expect((b.abs > 0).where[-1]).to be_within(2).of(599)
    end

    # (fixes-20, melodic-808-1's finding: a Bench line's `brk.chop(0, *[T]
    # * 31)` played one hit per two bars, since a tied slice is silent after
    # its own end)
    it 'warns when one slice followed only by ties holds its key past the slice, naming chop(*(0..n)) and a named run' do
      t = MB::Sound::Tie
      brk = MB::Sound::Sample[Numo::SFloat.ones(4800)].slices(4) # 25 ms slices
      expect { brk.chop(0, t, t, t) }.to output(
        /warning: chop: slice 0 followed only by ties holds its key for 4 steps \(0\.5 s\), but a slice is silent after its own end \(0\.03 s\), so this plays one hit, then silence; chop\(\*\(0\.\.3\)\) plays every slice in turn, and name\(all: 0\.\.3\)\.chop\(:all, \.\.\.\) holds the whole run as one hit/
      ).to_stderr
      expect { brk.name(k: 1).chop(:k, t) }.to output(/chop: slice :k followed only by ties/).to_stderr
      expect { brk.chop([2, 3], t) }.to output(/chop: slice 2 followed only by ties/).to_stderr
      expect { brk.chop(brk[3].rev, t) }.to output(/chop: a slice followed only by ties/).to_stderr
      # (ties after several hits, a lone slice, a named run of slices, and a
      # slice longer than its hold are fine)
      expect { brk.chop(0, 1, t, t) }.not_to output.to_stderr
      expect { brk.name(two: 0..1).chop(:two, t, t, t) }.not_to output.to_stderr
      expect { brk.chop(0) }.not_to output.to_stderr
      long = MB::Sound::Sample[Numo::SFloat.ones(96_000)].slices(2) # 1 s slices
      expect { long.chop(0, t, t, t) }.not_to output.to_stderr
    end
  end

  describe 'pitch marks' do
    it 'travel as per-note pitch, and as a bend at 24 semitones before the note-on in MIDI 1.0 bytes' do
      e = MB::Sound::MIDI::Event.note_on(38, 0.75, channel: 2, pitch: 3.0)
      expect(e.pitch).to eq(3.0)
      bend, note = MB::Sound::MIDI::Event.parse_all(e.bytes)
      expect(bend.type).to eq(:bend)
      expect(bend.channel).to eq(2)
      expect(bend.value).to be_within(1e-3).of(3 / 24.0)
      expect([note.type, note.note]).to eq([:note_on, 38])
      expect(MB::Sound::MIDI::Event.note_on(38, 0.75).bytes.bytesize).to eq(3)
      expect(MB::Sound::MIDI::Event.note_on(38, 0.75, pitch: 0.0).bytes.bytesize).to eq(6)
    end

    it 'reach a voice as Notes#pitch_mark from a clip, held from each note-on' do
      notes = MB::Sound.seq(MB::Sound::C4.pitch(2), MB::Sound::D4, MB::Sound::E4.pitch(-1.5)).n8.notes
      m = take(notes.pitch_mark, 72000)
      expect(m[0]).to eq(2)
      expect(m[18000]).to eq(0)
      expect(m[30000]).to eq(-1.5)
    end

    it 'are part of v.hz and v.freq (glides and mono note returns too), and leave unmarked notes unchanged' do
      s = MB::Sound
      marked = s.seq(s::C4.pitch(0.5), s::D4, s::E4.pitch(-1.5)).n8
      plain = s.seq(60.5, s::D4, 62.5).n8
      freq = ->(clip, &b) { n = clip.notes; take(b.call(n), 72000) }
      expect(freq.(marked) { |n| n.freq }).to eq(freq.(plain) { |n| n.freq })
      expect(freq.(marked) { |n| n.hz.transpose(7).freq }).to eq(freq.(plain) { |n| n.hz.transpose(7).freq })
      expect(freq.(marked) { |n| n.hz.glide(0.05).freq }).to eq(freq.(plain) { |n| n.hz.glide(0.05).freq })
      expect(freq.(marked) { |n| n.freq(marks: false) }).to eq(freq.(s.seq(s::C4, s::D4, s::E4).n8) { |n| n.freq })
      expect(freq.(marked) { |n| n.number }.to_a.uniq).to eq([60, 62, 64])
      expect(freq.(marked) { |n| n.number(marks: true) }.to_a.uniq).to eq([60.5, 62, 62.5])

      # An older held note uncovered by a release keeps its mark
      held = MB::Sound::MIDI::Stream.new(MIDIListSource.new(
        MB::Sound::MIDI::Event.note_on(60, pitch: 0.25, time: 0r), MB::Sound::MIDI::Event.note_on(64, time: 1/8r),
        MB::Sound::MIDI::Event.note_off(64, time: 1/4r), MB::Sound::MIDI::Event.note_off(60, time: 1/2r)
      ))
      n = take(MB::Sound::Notes.new(held).number(marks: true), 18000)
      expect([n[0], n[9000], n[15000]]).to eq([60.25, 64, 60.25])
    end

    it 'pitch keyboard slices played live with bend, and split keyboards play the last slice above the split' do
      rec = MB::Sound::Sample[Numo::SFloat.cast(Numo::DFloat.new(4800).seq.map { |i| Math.sin(i * 0.05) })]
      brk = rec.slices(4)
      inst = brk.keymap(from: 36, split: 60)
      transport = MB::Sound::Sequence::Transport.new(bpm: 120)
      clip = MB::Sound.seq(37, 72).n8.stream(transport: transport) # slice 1, then slice 1 an octave up
      out = take(inst.sampler(clip), 24000)
      expect((out[0...12000].abs > 0).where[-1]).to be_within(2).of(1199)
      expect((out[12000..].abs > 0).where[-1]).to be_within(2).of(599)
    end
  end

  describe 'SFZ' do
    let(:dir) { File.dirname(tmp_path('x')) }

    def wav(name, value, n = 2000)
      FileUtils.mkdir_p(File.dirname(File.join(dir, name)))
      MB::Sound.write(File.join(dir, name), [Numo::SFloat.new(n).fill(value)], overwrite: true)
    end

    it 'reads regions, groups, round robins, loops, and the envelope' do
      wav('s/soft.wav', 0.25)
      wav('s/hard a.wav', 0.5)
      wav('s/hard b.wav', 0.75)
      File.write(File.join(dir, 'kit.sfz'), <<~SFZ)
        // a test kit
        #define $KEY 62
        <control> default_path=s/
        <global> ampeg_attack=0.01 ampeg_release=0.3 ampeg_sustain=80 volume=-6
        <group> lokey=c4 hikey=d#4 pitch_keycenter=c4
        <region> sample=soft.wav hivel=63 loop_mode=loop_continuous loop_start=100 loop_end=900
        <group> key=$KEY seq_length=2 amp_veltrack=0 pan=-20 fil_type=lpf_2p group=2 off_by=1
        <region> sample=hard a.wav seq_position=1 lovel=64
        <region> sample=hard b.wav seq_position=2 lovel=64 tune=50 /* block
        comment */
        <region> sample=hard a.wav trigger=release
      SFZ
      inst = nil
      expect { inst = MB::Sound.sfz(File.join(dir, 'kit.sfz')) }.to output(/ignoring opcodes fil_type.*skipped 1 release/m).to_stderr
      expect(inst.regions.length).to eq(3)
      a, b, c = inst.regions
      expect(a.keys).to eq([60, 63])
      expect(a.vel).to eq([0, 63])
      expect(a.sample.loop_points).to eq([100.0, 901.0])
      expect(a.sample.loop_mode).to eq(:forward)
      expect(a.gain).to be_within(1e-3).of(0.501)
      expect(b.keys).to eq([62, 62])
      expect(b.seq).to eq([1, 2])
      expect(c.seq).to eq([2, 2])
      expect(c.tune).to eq(0.5)
      expect(b.veltrack).to eq(0)
      expect(a.veltrack).to eq(1)
      expect(c.sample.name).to eq('hard b.wav')
      expect([a.group, a.off_by, b.group, b.off_by]).to eq([nil, nil, 2, 1]) # (0 is none)
      expect(inst.envelope).to eq([0.01, 0.0, 0.8, 0.3])
      expect(inst.mips).to eq(:octave)
      expect { expect(MB::Sound.sfz(File.join(dir, 'kit.sfz'), mips: :default).mips).to eq(:default) }.to output(/ignoring/).to_stderr
      expect(MB::Sound::Sampler::SFZ.note('db3')).to eq(49)
    end

    it 'finds samples named in another letter case (a MediaIndex), only where every folder matches' do
      MB::Sound::MediaIndex.clear_cache
      wav('inst/samples/c4.wav', 0.25)
      wav('Shared/Low/C2.Wav', 0.5)
      wav('inst/other/d4.wav', 0.75)
      File.write(File.join(dir, 'inst/kit.sfz'), <<~SFZ)
        <region> sample=Samples\\C4.WAV key=60
        <region> sample=..\\shared\\LOW\\c2.wav key=36
      SFZ
      inst = MB::Sound.sfz(File.join(dir, 'inst/kit.sfz'))
      if File.exist?(File.join(dir, 'INST/SAMPLES/C4.WAV'))
        # A case-insensitive filesystem (macOS's APFS by default) opens the
        # names as written, so the lookup never runs; media_index_spec
        # covers MediaIndex itself
        expect(inst.regions.map { |r| r.sample.name.downcase }).to eq(['c4.wav', 'c2.wav'])
        skip 'the filesystem ignores letter case: names that differ only in case name the same file'
      end
      expect(inst.regions.map { |r| r.sample.name }).to eq(['c4.wav', 'C2.Wav'])

      # A file of that name in another folder is not taken
      File.write(File.join(dir, 'inst/bad.sfz'), "<region> sample=Samples/d4.wav key=62\n")
      expect { MB::Sound.sfz(File.join(dir, 'inst/bad.sfz')) }.to raise_error(/d4\.wav/)

      # In a graph document, the name found stays a document name
      ctx = MB::Sound::GraphIO::FileGuard::Context.new(dir, 'doc', nil)
      base = MB::Sound::GraphIO::FileGuard.register(+'inst/kit.sfz', ctx)
      found = MB::Sound::Sampler::SFZ.local_sample(base, MB::Sound::Sampler::SFZ.sample_path(base, 'SAMPLES/C4.wav'))
      expect(found).to eq('inst/samples/c4.wav')
      expect(MB::Sound::GraphIO::FileGuard.document_string?(found)).to eq(true)
    ensure
      MB::Sound::MediaIndex.clear_cache
    end

    it 'keeps sample paths inside a graph document directory' do
      ctx = MB::Sound::GraphIO::FileGuard::Context.new(dir, 'doc', nil)
      base = MB::Sound::GraphIO::FileGuard.register(+'kit.sfz', ctx)
      ok = MB::Sound::Sampler::SFZ.sample_path(base, 's/a.wav')
      expect(MB::Sound::GraphIO::FileGuard.resolve(ok)).to eq(File.join(dir, 's/a.wav'))
      bad = MB::Sound::Sampler::SFZ.sample_path(base, '../../etc/passwd')
      expect { MB::Sound::GraphIO::FileGuard.resolve(bad) }.to raise_error(MB::Sound::GraphIO::FileError)
    end
  end

  describe 'bounce' do
    it 'renders a graph or a block at a private tempo to the exact length' do
      bpm = MB::Sound.transport.bpm
      rec = MB::Sound.bounce(1.bar, bpm: 150) { 100.hz.saw.at(0.5) }
      expect(rec.length).to eq((48000 * 60 / 150.0 * 4).round)
      expect(rec.bpm).to eq(150)
      expect(rec.peak).to be_within(0.05).of(0.5)
      expect(MB::Sound.transport.bpm).to eq(bpm)

      g = MB::Sound.bounce(200.hz.sine, 0.5.seconds, root: MB::Sound::A3)
      expect(g.length).to eq(24000)
      expect(g.root).to eq(57)
      expect(300.hz.sine.bounce(2.n16, bpm: 120).length).to eq(12000)
      expect { MB::Sound.bounce(1.bar) }.to raise_error(ArgumentError, /graph or a block/)
      expect { MB::Sound.bounce(100.hz.sine) }.to raise_error(ArgumentError, /length/)
    end

    # (fixes-21: a stereo library instrument's .bounce ran per channel, its
    # reverb read one output at a time (42 "Output 0 sampled again"
    # warnings), then raised NoMethodError 'outputs' for a Sample)
    it 'bounces a stereo bundle with a multi-output reverb into one stereo Sample, as the block form does' do
      make = -> { MB::Sound.seq(MB::Sound::C4).n4.synth(voices: 1) { |v| v.hz.saw * v.env(0.01, 0.1, 0.5, 0.05) }.at(0.3).chorus.reverb(:hall, mix: 0.3) }
      expect(make.().channel_count).to eq(2)
      rec = nil
      expect { rec = make.().bounce(2.n16, bpm: 120) }.not_to output.to_stderr
      expect(rec.channel_count).to eq(2)
      expect(rec.length).to eq(12000)
      ref = MB::Sound.bounce(2.n16, bpm: 120, channels: 2) { make.() }
      expect(rec.data).to eq(ref.data)
      # (a stereo graph into one channel mixes down, as .mono does:
      # fx-recipes-1)
      mono = make.().bounce(2.n16, bpm: 120, channels: 1)
      expect(mono.channel_count).to eq(1)
      expect(mono.data).to eq(make.().mono.bounce(2.n16, bpm: 120, channels: 1).data)
    end

    # bounce-width-1 (the maintainer's pick, 2026-12-13: "bounce follows
    # the graph"): a default bounce of a stereo graph was one channel, the
    # left channel before fx-recipes-1 and the mixdown after it
    describe 'width by default (bounce follows the graph)' do
      let(:stereo) { -> { 110.hz.saw.at(0.25).pan(-0.5) } }
      let(:mono) { -> { 110.hz.saw.lp4(900).at(0.25) } }

      it 'bounces a mono graph to a mono Sample, the same samples as channels: 1, in every form' do
        one = MB::Sound.bounce(mono.(), 0.1.seconds, channels: 1)
        [
          MB::Sound.bounce(mono.(), 0.1.seconds),
          MB::Sound.bounce(0.1.seconds) { mono.() },
          mono.().bounce(0.1.seconds),
        ].each do |s|
          expect(s.channel_count).to eq(1)
          expect(s.data).to eq(one.data)
        end
      end

      it 'bounces a stereo graph to a stereo Sample in every form' do
        two = MB::Sound.bounce(stereo.(), 0.1.seconds, channels: 2)
        expect(two.data(0)).not_to eq(two.data(1))
        [
          MB::Sound.bounce(stereo.(), 0.1.seconds),
          MB::Sound.bounce(0.1.seconds) { stereo.() },
          stereo.().bounce(0.1.seconds),
        ].each do |s|
          expect(s.channel_count).to eq(2)
          expect(s.data).to eq(two.data)
        end
      end

      it 'keeps channels: 1 as the mixdown and channels: 2 as the upconvert' do
        down = MB::Sound.bounce(stereo.(), 0.1.seconds, channels: 1)
        expect(down.channel_count).to eq(1)
        expect(down.data).to eq(MB::Sound.bounce(stereo.(), 0.1.seconds).mono.data)
        up = MB::Sound.bounce(mono.(), 0.1.seconds, channels: 2)
        expect(up.channel_count).to eq(2)
        expect(up.data(0)).to eq(up.data(1))
      end

      it "keeps a stereo Sample's channels and a Sample's mono graph mono" do
        s = MB::Sound.bounce(stereo.(), 0.1.seconds)
        expect(MB::Sound.bounce(s, 0.1.seconds).channel_count).to eq(2)
        expect(MB::Sound.bounce(s.mono, 0.1.seconds).channel_count).to eq(1)
      end

      it 'keeps two channels when something past the graphs made them differ (a panned track)' do
        s = MB::Sound.bounce(2.bars) {
          MB::Sound.track(:a, pan: -0.5) { |v| v.hz.saw * v.env }
          MB::Sound.bg(:a, MB::Sound.seq(MB::Sound::C4).n4.loop)
          nil
        }
        expect(s.channel_count).to eq(2)
        expect(s.data(0)).not_to eq(s.data(1))
        plain = MB::Sound.bounce(2.bars) {
          MB::Sound.track(:a) { |v| v.hz.saw * v.env }
          MB::Sound.bg(:a, MB::Sound.seq(MB::Sound::C4).n4.loop)
          nil
        }
        expect(plain.channel_count).to eq(1)
        expect(plain.peak).to be > 0.1
      end

      it 'bounces a graph wider than stereo to as many channels; the block form says the mix is narrower' do
        four = -> { MB::Sound::GraphNode::Channels.new([110.hz.saw, 220.hz.saw, 330.hz.saw, 440.hz.saw].map { |t| t.at(0.1) }) }
        s = MB::Sound.bounce(four.(), 0.05.seconds)
        expect(s.channel_count).to eq(4)
        expect(s.data(3)).to eq(MB::Sound.bounce(440.hz.saw.at(0.1), 0.05.seconds).data(0))
        expect { MB::Sound.bounce(0.05.seconds) { four.() } }.to raise_error(MB::Sound::Session::WideGraph, /4 channels/)
      end

      it 'records the widest graph a Session played' do
        session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
        expect(session.widest_graph).to eq(0)
        session.add(100.hz.sine, on: :now)
        expect(session.widest_graph).to eq(1)
        session.add(100.hz.sine.pan(0.2), on: :now)
        expect(session.widest_graph).to eq(2)
      ensure
        session&.close
      end
    end

    # alloc-2: the capture output's #channels returned everything captured
    # so far, hstacked, and the Session reads #channels every buffer (its
    # CUE channel count), so a 16-bar bounce took 37 s instead of 1.7 s
    it 'renders in linear time (the capture output reports its channel count)' do
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2)
      out.write([Numo::SFloat[1, 2], Numo::SFloat[3, 4]])
      expect(out.channels).to eq(2)
      expect(out.captured.map(&:to_a)).to eq([[1, 2], [3, 4]])
      expect(out.captured(3).map(&:to_a)).to eq([[1, 2, 0], [3, 4, 0]])
    end

    # granular-2 found bin/songs/granular_song.rb bouncing its sources at the
    # default transport's 120 BPM in renders, after the song's `bpm 72` had
    # set only the render's own transport (fixes-14)
    it "bounces at the tempo a render's song just set, not the default transport's" do
      expect(MB::Sound::Sequence.transport.bpm).to eq(120)
      rec = nil
      size = nil
      out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
      MB::Sound.render(out, seconds: 0.01, channels: 1) {
        MB::Sound.bpm 72
        rec = MB::Sound.bounce(1.bar) { 100.hz.saw.at(0.5) }
        size = MB::Sound::Length.samples(1.n16)
      }
      expect(rec.bpm).to eq(72)
      expect(rec.length).to eq((48000 * 60 / 72.0 * 4).round)
      expect(size).to eq(48000 * 60 / 72.0 / 4)
      expect(MB::Sound::Sequence.transport.bpm).to eq(120)
    end

    it 'bounces at the tempo a scheduled block queued before it' do
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), realtime: false)
      rec = nil
      read = nil
      MB::Sound::Session.with_context(session: session) {
        MB::Sound.at_bar(1) {
          MB::Sound.bpm 90
          read = MB::Sound.bpm
          rec = MB::Sound.bounce(1.beat) { 100.hz.saw }
        }
      }
      2.times { session.process_buffer(800) }
      expect(read).to eq(90)
      expect(rec.bpm).to eq(90)
      expect(rec.length).to eq(32000)
      expect(session.transport.bpm).to eq(90)
    ensure
      session&.close
    end

    it 'presses a clip at its own tempo, its hits on the grid' do
      rec = MB::Sound.bounce(1.bar, bpm: 100) { MB::Sound.tr808(MB::Sound.grid(16, kick: 'X...X...X...X...')) }
      on = rec.onsets
      step = 48000 * 60 / 100.0
      expect(on.length).to eq(4)
      on.each_with_index { |o, i| expect(o).to be_within(40).of(i * step) }
    end
  end

  describe 'capture_audio' do
    def new_session
      out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
      MB::Sound::Session.new(master_gain: 0.5, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                             buffer_size: 800, realtime: false, raise_errors: true).tap { |s| sessions << s }
    end

    it 'captures the master bus from a launch point' do
      s = new_session
      cap = nil
      MB::Sound::Session.with_context(session: s) do
        s.add(1.0.constant, name: :dc, on: :now)
        cap = MB::Sound.capture_audio(4800.samples, at: MB::Sound::LaunchPoint.build(at: nil, on: 1/16r, offset: nil))
      end
      6.times { s.process_buffer(1000) }
      cap.wait(5)
      expect(cap).to be_done
      expect(cap.sample.length).to eq(4800)
      expect(cap.sample.data.to_a.uniq).to eq([0.5])
    end

    it 'captures a node with a silent player' do
      s = new_session
      cap = nil
      MB::Sound::Session.with_context(session: s) do
        cap = MB::Sound.capture_audio(1000.samples, from: 0.25.constant)
      end
      mix = Array.new(3) { s.process_buffer(800)[0].dup }
      expect(cap).to be_done
      expect(cap.sample.length).to eq(1000)
      expect(cap.sample.data.to_a.uniq).to eq([0.25])
      expect(mix.map { |m| m.abs.max }.max).to eq(0)
    end
  end

  # ux-friction-10: the maintainer recorded a take, then tried `sample
  # 'take.flac'`, `sampler 'take.flac'`, `sampler d` with d from read,
  # `sampler(z, z)`, `track :q, z` then `arm :q`, `z.sampler`, and
  # `sampler(:q, z)` before `play d.map(&:reverse)` played it backward.
  describe 'a recording on the keys and backward' do
    let(:ramp) { MB::Sound::Sample[[Numo::SFloat.linspace(0, 1, 4800), Numo::SFloat.linspace(0, -1, 4800)]] }

    it 'gives the instrument for one sound: a Sample, a file, or read\'s channels' do
      path = tmp_path('take.flac')
      MB::Sound.write(path, [Numo::SFloat.linspace(0, 0.5, 4800)])
      [ramp, path, MB::Sound.read(path), ramp.slices(4)].each do |sound|
        inst = MB::Sound.sampler(sound)
        expect(inst).to be_a(MB::Sound::Sampler::Instrument), sound.class.name
      end
      expect(ramp.instrument).to be_a(MB::Sound::Sampler::Instrument)
      expect(ramp.sampler).to be_a(MB::Sound::Sampler::Instrument)
      expect { MB::Sound.sampler(ramp, voices: 4) }.to raise_error(ArgumentError, /instrument alone and takes no options; sampler\(clip, sound, voices: 4\)/)
      expect { MB::Sound.sampler(MB::Sound.seq(MB::Sound::C4).n4) }.to raise_error(ArgumentError, /sampler takes a source and an instrument/)
    end

    it 'plays a clip on read\'s channels as on their Sample, and on sample.sampler(clip)' do
      clip = MB::Sound.seq(MB::Sound::C4, MB::Sound::G4).n8
      mono = MB::Sound::Sample[ramp.data(0)]
      a = take(MB::Sound.sampler(clip.stream, [ramp.data(0).dup]), 4000)
      b = take(MB::Sound.sampler(clip.stream, mono), 4000)
      c = take(mono.sampler(clip.stream), 4000)
      expect(a.abs.max).to be > 0.1
      expect(a).to eq(b)
      expect(c).to eq(b)
    end

    it 'explains the argument order when a sound or a name comes first' do
      expect { MB::Sound.sampler(ramp, ramp) }.to raise_error(ArgumentError,
        /sampler\(source, instrument\): the first is what plays the sound \(a clip, midi, a MIDI file\), the second the sound; for a sound on :keys's keys: track :keys, sampler\(sound\)/)
      expect { MB::Sound.sampler(:q, ramp) }.to raise_error(ArgumentError, /not a name; for a sound on :q's keys: track :q, sampler\(sound\) \(or sound.instrument\), then arm :q/)
      e = (MB::Sound.sampler(MB::Sound.seq(MB::Sound::C4).n4, ramp.to_a, ramp) rescue $!)
      expect(e).to be_a(ArgumentError)
      bad = (MB::Sound.sampler(MB::Sound.seq(MB::Sound::C4).n4, :sampler) rescue $!)
      expect(bad.message).to eq('Give sampler an Instrument, Sample, Slices, or sound file second (got :sampler)')
    end

    it 'says what chop needs for a Sample or read\'s channels, without printing the audio' do
      expect { MB::Sound.chop(ramp.to_a) }.to raise_error(ArgumentError, /got 2 channels of 4800 samples \(audio; Sample\[it\] makes a Sample\) \(a sound: slice it first, chop\(Sample\[it\].slices\(16\), ...\)\)\z/)
      expect { MB::Sound.chop(ramp) }.to raise_error(ArgumentError, /\(a Sample: slice it first, chop\(rec.slices\(16\), ...\)\)\z/)
    end

    it 'plays a reversed Sample backward with play (Playable)' do
      node = MB::Sound::Playable.graph(ramp.reverse, sample_rate: 48000).nodes[0]
      out = take(node, 4800)
      expect(out[0]).to be_within(0.01).of(1.0)
      expect(out[-1]).to be_within(0.01).of(0.0)
    end

    it 'puts a Sample on a track that arms and plays clips, and points a Sample graph track at its instrument' do
      require_relative '../../../support/midi_list_source'
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, channels: 2,
                                 transport: MB::Sound::Sequence::Transport.new(bpm: 120)).tap { |x| sessions << x }
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new) # (no live MIDI device here)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:keys, ramp.instrument)
        MB::Sound.track(:graph, ramp)
        MB::Sound.bg(:keys, MB::Sound.seq(MB::Sound::C4, MB::Sound::G4).n8.loop, on: :now)
      end
      peak = Array.new(6) { s.process_buffer(800)[0].abs.max }.max
      expect(peak).to be > 0.01
      MB::Sound::Session.with_context(session: s) { MB::Sound.arm(:keys, monitor: false) }
      s.process_buffer(800)
      expect(s.arrangement.armed.keys).to include(:keys)
      e = (MB::Sound::Session.with_context(session: s) { MB::Sound.arm(:graph, monitor: false) } rescue $!)
      expect(e.message).to eq('Track :graph plays a Sample as a graph; recording needs a track with a patch (track :graph do |clip| ... end); ' \
                              'for the sample on the keys: track :graph, sound.instrument (or sampler(sound))')
      MB::Sound::Session.with_context(session: s) { MB::Sound.disarm(:keys) }
      s.process_buffer(800)
    ensure
      MB::Sound.rewind
    end
  end

  # ux-friction-11 (the maintainer, 2026-12-09: "Release on note off by
  # default, option for one-shot"): before, a note on sample.instrument
  # played the whole sample whatever the key did.
  describe 'Sample#instrument releases at note-off' do
    let(:noise) { MB::Sound::Sample[Numo::SFloat.new(48000).rand(-0.5, 0.5)] }
    # (a quarter note at 120 BPM: the note-off at 24000)
    let(:clip) { MB::Sound.seq(MB::Sound::C4).n4.legato(1) }
    let(:off) { 24000 }

    # +syn+'s first second, zero padded after it ends.
    def second_of(syn)
      out = Numo::SFloat.zeros(48000)
      got = take(syn, 48000)
      out[0...got.length] = got
      out
    end

    it 'plays a held note as recorded, then fades over KEY_RELEASE and ends; one_shot: true plays to the end' do
      expect(MB::Sound::Sample::KEY_RELEASE).to eq(0.05)
      one = second_of(noise.to_instrument.sampler(clip))
      keys = second_of(noise.instrument.sampler(clip))
      shot = second_of(noise.instrument(one_shot: true).sampler(clip))
      expect(keys[0...off]).to eq(one[0...off])
      expect(keys[off + 2400..].abs.max).to eq(0)
      expect(keys[off + 120...off + 480].abs.max).to be > 0.01 # (fading, not cut)
      expect(one[off + 2400...36000].abs.max).to be > 0.4
      expect(shot).to eq(one)

      longer = second_of(noise.instrument(release: 0.3).sampler(clip))
      expect(longer[0...off]).to eq(one[0...off])
      expect(longer[off + 4800...off + 9600].abs.max).to be > 0.001
      expect(longer[off + 14_400 + 480..].abs.max).to eq(0)
      expect(second_of(noise.instrument(release: 0).sampler(clip))[off + 1..].abs.max).to eq(0)

      expect { noise.instrument(one_shot: true, release: 0.1) }.to raise_error(ArgumentError, /release: is for notes that end at their note-off/)
      expect { noise.instrument(one_shot: :yes) }.to raise_error(ArgumentError, /one_shot: is true or false/)
      expect { noise.instrument(release: -1) }.to raise_error(ArgumentError, /release: is a length of 0 or more/)
    end

    it 'releases in the forms for the keys, and plays to the end in the forms playing a clip, as before' do
      keys = second_of(noise.instrument.sampler(clip))
      one = second_of(noise.to_instrument.sampler(clip))
      expect(second_of(MB::Sound.sampler(noise).sampler(clip))).to eq(keys)
      expect(second_of(noise.sampler.sampler(clip))).to eq(keys)
      expect(second_of(MB::Sound.sampler(clip, noise))).to eq(one)
      expect(second_of(clip.sampler(noise))).to eq(one)
      expect(second_of(noise.sampler(clip))).to eq(one)
    end

    it 'prints as written, and loads documents older than format :sample_release as one-shots' do
      dir = File.dirname(tmp_path('x'))
      MB::Sound.write(File.join(dir, 'take.flac'), [Numo::SFloat.new(48000).rand(-0.5, 0.5)])
      rec = MB::Sound::Sample[File.join(dir, 'take.flac')]
      io = MB::Sound::GraphIO
      text = ->(g) { g.to_ruby.gsub("#{dir}/", '') }
      expect(text.(rec.instrument.sampler(clip))).to start_with('Sample["take.flac"].instrument.sampler(')
      expect(text.(rec.instrument(one_shot: true).sampler(clip))).to start_with('Sample["take.flac"].instrument(one_shot: true).sampler(')
      expect(text.(rec.reverse.instrument(release: 0.3, gain: 0.5).sampler(clip))).to start_with('Sample["take.flac"].reverse.instrument(release: 0.3, gain: 0.5).sampler(')

      first = io::FORMATS.key(:sample_release)
      doc = "graph %d, name: \"s\"\nSample[\"take.flac\"].instrument.sampler(seq(C4).n4)\n"
      load = ->(version) {
        path = File.join(dir, "v#{version}.mbg.rb")
        File.write(path, format(doc, version))
        io.load(path)
      }
      old = load.(first - 1)
      now = load.(first)
      expect(second_of(old)[off + 2400...36000].abs.max).to be > 0.4
      expect(second_of(now)[off + 2400..].abs.max).to eq(0)
      expect(io.dump(old).gsub("#{dir}/", '')).to include('Sample["take.flac"].instrument(one_shot: true).sampler(')
      expect(io.dump(now)).to match(/^graph #{io::FORMAT},/)
    end
  end
end

# Null tests for the fast paths of Notes nodes, NoteEnvelopes, and Synth
# (MB::Sound::Kernels' :notes_fast path): the same synth must give exactly
# the same samples with them on and off.
RSpec.describe('MB::Sound::Notes fast paths', :check_shared) do
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 150) }

  # A patch using every kind of Notes node: note nodes, channel nodes,
  # glide, vibrato (with its fade-in), envelopes with GM scaling and lift,
  # cutoff and quality.
  let(:patch) {
    ->(v, i) {
      pitch = v.hz.glide(0.03).vibrato(5, depth: 0.3, delay: 0.1)
      tone = pitch.saw * v.amp_env(0.01, 0.1, 0.6, 0.2) +
        v.hz.transpose(7).square * v.env(0, 0.2, 0.3, 0.1, lift: true) * v.velocity * 0.5
      filtered = tone.filter(:lowpass, cutoff: v.cutoff(800), quality: v.quality(2))
      extras = v.gate * 0.01 + v.trigger * 0.1 + v.choke * 0.2 + v.number * 0.001 + v.lift * 0.01
      filtered * (1 + v.pressure + v.bend * 0.5 + v.mod) + extras + v.freq * 0.0001
    }
  }

  # Renders a synth from +source+ (made by the block, once per run) with
  # buffers of +sizes+ in turn, for +seconds+.
  def render(fast, seconds:, sizes: [128], voices: 3, spares: 0, skip_idle: false, &source)
    MB::Sound::Kernels.set(notes_fast: fast ? :c : :ruby)
    synth = MB::Sound::Synth.new(source.call, voices: voices, spares: spares, seed: 3, tail: 0, skip_idle: skip_idle, &patch)
    out = []
    total = 0
    i = 0
    while total < seconds * 48000
      buf = synth.sample(sizes[i % sizes.length])
      break if buf.nil?
      out << buf.dup
      total += buf.length
      i += 1
    end
    SpecBuffers.join(out)
  end

  def null_test(**options, &source)
    fast = render(true, **options, &source)
    slow = render(false, **options, &source)
    expect(fast.length).to eq(slow.length)
    expect(fast.abs.max).to be > 0.01
    expect(fast.to_a).to eq(slow.to_a)
  end

  [
    'c_major.mid', 'pitch_bend.mid', 'mod_wheel.mid', 'c2_sustain.mid',
  ].each do |file|
    it "gives the same samples for #{file}" do
      null_test(seconds: 0.8, sizes: [128, 300, 64]) { "spec/test_data/#{file}" }
    end
  end

  it 'gives the same samples with voice stealing, chokes, and at 512 samples' do
    null_test(seconds: 1, sizes: [512], voices: 2, spares: 1) { 'spec/test_data/c_major.mid' }
  end

  it 'gives the same samples while GM time, brightness, and other controllers move' do
    ev = MB::Sound::MIDI::Event
    null_test(seconds: 0.8, sizes: [128, 200]) {
      MIDIListSource.new(
        [60, 64, 67].each_with_index.flat_map { |n, i|
          [ev.note_on(n, 0.8, time: Rational(i, 7)), ev.note_off(n, time: Rational(i, 7) + 0.2)]
        },
        [73, 75, 72, 74, 71, 1].each_with_index.flat_map { |cc, i|
          6.times.map { |k| ev.cc_raw(cc, (20 * k + 13 * i) % 128, time: Rational(k * 7 + i, 61)) }
        },
        ev.bend(0.3, time: 0.25r), ev.cc_raw(121, 0, time: 0.6r), ev.cc(99, 0, time: 1000r)
      )
    }
  end

  it 'gives envelope inputs with the samples of the gate, trigger, velocity, and choke nodes' do
    ev = MB::Sound::MIDI::Event
    src = -> {
      MIDIListSource.new(
        ev.note_on(60, 0.5, time: 0.01r), ev.note_on(64, 0.9, time: 0.02r), ev.note_off(60, time: 0.03r),
        ev.choke(64, time: 0.035r), ev.note_on(67, 0.3, time: 0.05r), ev.cc_raw(120, 0, time: 0.06r),
        ev.note_on(67, 0.7, time: 0.07r), ev.note_off(67, time: 0.08r), ev.cc(99, 0, time: 1000r)
      )
    }
    v = MB::Sound::Notes.new(src.call)
    w = MB::Sound::Notes.new(src.call)
    inputs = MB::Sound::Notes::EnvelopeInputs.new(w.stream, notes: w)
    # (kept: Notes memoizes nodes through WeakRefs, so asking again after a
    # GC made new nodes starting with nothing held)
    nodes = [v.gate, v.trigger, v.velocity, v.choke]
    [128, 100, 300, 128, 64, 1000].each do |n|
      GC.start if n == 300 # (a GC between buffers once failed the example)
      expected = nodes.map { |node| node.sample(n).dup }
      got = [inputs.sample(n).dup] + [inputs.trigger, inputs.velocity, inputs.choke].map { |p| p.sample(n).dup }
      expect(got.map(&:to_a)).to eq(expected.map(&:to_a))
    end
  end

  it "keeps a note frequency's value at its last sample when its steady buffer is reused after a restore" do
    # (a carry's spill-over hands an old node a new one's fresh snapshot
    # while its steady cache stays: the cached buffer must still set #value,
    # as the plan's keep op and #compute do; plan check once caught the
    # difference in carry_spec's spilled rebuild)
    ev = MB::Sound::MIDI::Event
    [true, false].each do |fast|
      MB::Sound::Kernels.set(notes_fast: fast ? :c : :ruby)
      notes = MB::Sound::Notes.new(MIDIListSource.new(ev.note_on(64, 1, time: 0r), ev.cc(99, 0, time: 1000r)))
      freq = MB::Sound::Notes::Frequency.new(notes.number)
      fresh = freq.plan_snapshot
      2.times { freq.sample(128) }
      buf = freq.sample(128)
      expect(buf).to be_frozen if fast # (the steady path)
      freq.plan_restore(fresh)
      out = freq.sample(128)
      expect(freq.value).to eq(out[-1]), "notes_fast #{fast}"
    end
  end

  it 'gives the same samples for a looping clip through seeks' do
    clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3.n4, MB::Sound::B3).n8.loop

    [true, false].map { |fast|
      MB::Sound::Kernels.set(notes_fast: fast ? :c : :ruby)
      src = MB::Sound::MIDI::ClipSource.new(clip, transport: transport)
      synth = MB::Sound::Synth.new(src, voices: 2, spares: 1, seed: 3, &patch)
      SpecBuffers.join(30.times.map { |i|
        src.seek(0.3) if i == 12
        synth.sample(400).dup
      }).to_a
    }.then { |fast, slow| expect(fast).to eq(slow) }
  end
end

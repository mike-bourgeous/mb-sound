RSpec.describe(MB::Sound::Notes::KeyTrigger, :check_shared) do
  let(:ev) { MB::Sound::MIDI::Event }

  def notes_for(*events)
    MB::Sound::Notes.new(MIDIListSource.new(events, ev.cc(99, 0, time: 1000r)))
  end

  # Mono: 69 at 0, struck again at 0.21 s, 1 ms after it ends (released at 0.3
  # s, a 50 ms release), then a fresh 69 at 0.71 s.  The half sample keeps
  # the strikes off sample boundaries.
  let(:events) {
    [
      ev.note_on(69, 1.0), ev.note_off(69, time: 209/1000r), ev.note_on(69, 0.5, time: 21/100r + 1/96000r),
      ev.note_off(69, time: 3/10r),
      ev.note_on(69, 1.0, time: 71/100r + 1/96000r), ev.note_off(69, time: 8/10r),
    ]
  }
  let(:restrike) { 10080 }  # the sample of the re-strike
  let(:fresh) { 34080 }    # the sample of the fresh note

  # Renders a key-synced sine times an amp_env with retrigger +mode+ (the
  # envelope first if +env_first+), and the same with a free sine.  Returns
  # [keyed, free, the Notes].
  def render(mode, env_first: false, buffer: 480, buffers: 100)
    out = [:keyed, :free].map { |kind|
      v = notes_for(*events)
      env = v.amp_env(0.001, 1, 0.5, 0.05).retrigger(mode)
      tone = kind == :keyed ? v.hz.sine : v.hz.sine.free
      graph = env_first ? env * tone : tone * env
      [SpecBuffers.join(buffers.times.map { graph.sample(buffer).dup }), v]
    }
    [out[0][0], out[1][0], out[0][1]]
  end

  it 'leaves out mono re-strikes of a sounding :add voice, so the phase continues' do
    keyed, free = render(:add)
    expect(keyed[0...fresh].to_a).to eq(free[0...fresh].to_a)

    # A fresh note after the release still resets
    expect((keyed[fresh...fresh + 200] - free[fresh...fresh + 200]).abs.max).to be > 0.1
  end

  # (a wave that starts over while the volume goes on is a click)
  it 'runs on at a note struck while the last still sounds, whatever the envelope does' do
    [0, 0.5, 1, nil].each do |from|
      keyed, free = render(from)
      expect(keyed[0...fresh].to_a).to eq(free[0...fresh].to_a), from.inspect
    end
  end

  it 'starts over there with retrigger, once the volume is at zero' do
    full = (MB::Sound::Envelope::CHOKE_TIME * 48000).round
    { 1 => [0, restrike + full, fresh], 0.5 => [0, fresh], 0 => [0, fresh] }.each do |from, wanted|
      v = notes_for(*events)
      env = v.amp_env(0.001, 1, 0.5, 0.05).retrigger(from)
      tone = v.hz.sine.retrigger
      out = Array.new(100) { [env.sample(480).dup, tone.own_trigger.sample(480).dup] }.transpose.map { |l| SpecBuffers.join(l) }
      at = out[1].to_a.each_index.select { |i| out[1][i] > 0 }
      expect(at).to eq(wanted), from.inspect
      expect(out[0][restrike + full]).to be < 0.02 if from == 1
    end
  end

  it 'takes a legato note as a struck one with legato(false)' do
    held = [ev.note_on(69, 1.0), ev.note_on(57, 1.0, time: 1/5r), ev.note_off(57, time: 1/2r)]
    at = ->(tone) { x = SpecBuffers.join(40.times.map { tone.own_trigger.sample(480).dup }); x.to_a.each_index.select { |i| x[i] > 0 } }
    v = notes_for(*held)
    v.amp_env(0.001, 1, 0.5, 0.05).legato(false).retrigger
    expect(at.(v.hz.sine.retrigger)).to eq([0])
    expect(at.(v.hz.sine.retrigger.legato(false))).to eq([0, 9600 + (MB::Sound::Envelope::CHOKE_TIME * 48000).round])
  end

  it 'gives the same samples whether the envelope or the tone is sampled first, and at other buffer sizes' do
    [:add, 0, 1].each do |mode|
      a = render(mode)[0]
      expect(render(mode, env_first: true)[0].to_a).to eq(a.to_a), mode.to_s

      # Tones differ by rounding (~1e-11) between buffer sizes; a reset more
      # or less would differ by far more
      [[96, 500], [800, 60]].each do |buffer, buffers|
        expect((render(mode, buffer: buffer, buffers: buffers)[0] - a).abs.max).to be < 1e-9, "#{mode} #{buffer}"
      end
    end
  end

  it 'keeps every note-on in #trigger, and leaves the re-strike out of #key_trigger' do
    v = notes_for(*events)
    env = v.amp_env(0.001, 1, 0.5, 0.05).retrigger(:add)
    trig = v.trigger
    key = v.key_trigger
    expect(v.key_sync_trigger).to equal(key)
    t = []
    k = []
    100.times do
      t << trig.sample(480).dup
      k << key.sample(480).dup
      env.sample(480)
    end
    t = SpecBuffers.join(t)
    k = SpecBuffers.join(k)
    expect(t.to_a.each_index.select { |i| t[i] > 0 }).to eq([0, restrike, fresh])
    expect(k.to_a.each_index.select { |i| k[i] > 0 }).to eq([0, fresh])
    expect(k[0]).to eq(1.0)
  end

  it 'is the same as #trigger for struck notes without envelopes' do
    v = notes_for(*events)
    trig = v.trigger
    key = v.key_trigger
    expect(v.volume_envelopes).to eq([])
    out = 100.times.map { [trig.sample(480).dup, key.sample(480).dup] }.transpose.map { |l| SpecBuffers.join(l) }
    expect(out[1].to_a).to eq(out[0].to_a)
  end

  it 'keeps resetting at every note-on with an explicit reset(v.trigger)' do
    v = notes_for(*events)
    env = v.amp_env(0.001, 1, 0.5, 0.05).retrigger(:add)
    graph = v.hz.sine.reset(v.trigger) * env
    keyed = SpecBuffers.join(100.times.map { graph.sample(480).dup })
    free = render(:add)[1]
    expect((keyed[restrike...restrike + 200] - free[restrike...restrike + 200]).abs.max).to be > 0.1
  end
end

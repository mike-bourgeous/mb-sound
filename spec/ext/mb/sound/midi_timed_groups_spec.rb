# Timed MIDI groups (ext/mb/sound/fast_audio/mb_midi_timed.h): a 14-bit
# NRPN's four controllers are queued as one group, so another NRPN can
# never land between them, whatever the producer's timing or a full port
# buffer does (surface-jack-timed-2: under a loaded suite one NRPN left in
# two cycles).  FastAudio.timed_midi_probe runs the queue without JACK, the
# producer's writes and the cycles interleaving exactly as listed, so
# nothing here depends on the machine's load.
RSpec.describe('MB::Sound::FastAudio timed MIDI groups', :aggregate_failures) do
  let(:fa) { MB::Sound::FastAudio }

  def nrpn(ch, number, value)
    s = 0xB0 | ch
    [[s, 99, number >> 7], [s, 98, number & 127], [s, 6, value >> 7], [s, 38, value & 127]]
  end

  # The emitted messages as [channel, controller] pairs
  def controllers(result) = result[:emitted].map { |_, b| [b.getbyte(0) & 15, b.getbyte(1)] }

  it 'shows why: four single messages written for one frame can leave split, another NRPN between them' do
    a = nrpn(0, 129, 1000)
    b = nrpn(1, 130, 2000)
    r = fa.timed_midi_probe([
      *a.first(2).map { |m| [:put, 10_000, *m] },
      [:cycle, 10_000, 256, 100], # (JACK's thread ran between the producer's writes)
      *a.last(2).map { |m| [:put, 10_000, *m] },
      *b.map { |m| [:put, 9_990, *m] }, # (another control's, due earlier)
      [:cycle, 10_256, 256, 100],
    ])
    expect(controllers(r)).to eq([[0, 99], [0, 98], [1, 99], [1, 98], [1, 6], [1, 38], [0, 6], [0, 38]])
  end

  it 'publishes a group at once: a cycle between writes takes all of it or none' do
    a = nrpn(0, 129, 1000)
    r = fa.timed_midi_probe([[:group, 10_000, a], [:cycle, 10_000, 256, 100]])
    expect(r[:emitted].map(&:first).uniq).to eq([10_000])
    expect(controllers(r)).to eq([[0, 99], [0, 98], [0, 6], [0, 38]])
    expect(r[:results]).to eq([true])
  end

  it 'keeps the rest of a group a full port buffer cut short ahead of anything staged later' do
    a = nrpn(0, 129, 1000)
    b = nrpn(1, 130, 2000)
    r = fa.timed_midi_probe([
      [:group, 10_000, a],
      [:cycle, 10_000, 256, 2], # (room for two messages: 99 and 98)
      [:group, 9_990, b], # (late, due before the rest of a)
      [:put, 9_995, 0x92, 60, 100], # (and a single one)
      [:cycle, 10_256, 256, 100],
    ])
    expect(controllers(r)).to eq([[0, 99], [0, 98], [0, 6], [0, 38], [1, 99], [1, 98], [1, 6], [1, 38], [2, 60]])
    expect(r[:emitted].map(&:first)).to eq([10_000, 10_000] + [10_256] * 7)
    expect(r).to include(sent: 9, dropped: 0, staged: 0)
  end

  it 'keeps a group cut short twice together, and sorts behind it as usual' do
    a = nrpn(0, 129, 1000)
    r = fa.timed_midi_probe([
      [:group, 10_000, a],
      [:cycle, 10_000, 256, 1],
      [:group, 9_000, nrpn(1, 130, 1)],
      [:cycle, 10_256, 256, 1],
      [:group, 9_500, nrpn(2, 131, 2)],
      [:cycle, 10_512, 256, 100],
    ])
    expect(controllers(r)).to eq([[0, 99], [0, 98], [0, 6], [0, 38], [1, 99], [1, 98], [1, 6], [1, 38], [2, 99], [2, 98], [2, 6], [2, 38]])
  end

  it 'refuses a group whole when the ring cannot take all of it' do
    ops = Array.new(8190) { |i| [:put, 50_000, 0xB0, 7, i & 127] }
    ops << [:group, 50_000, nrpn(1, 130, 5)]
    ops << [:put, 50_000, 0xB0, 8, 1]
    ops << [:put, 50_000, 0xB0, 8, 2]
    ops << [:put, 50_000, 0xB0, 8, 3]
    r = fa.timed_midi_probe(ops)
    expect(r[:results].last(4)).to eq([false, true, true, false])
    expect(r[:dropped]).to eq(5) # (the group's four and the last single)
    expect(r[:pending]).to eq(8192)
  end

  it 'leaves records in the ring while the stage is full instead of dropping them, groups whole' do
    ops = Array.new(4094) { |i| [:put, 20_000, 0xB0, 7, i & 127] }
    ops << [:cycle, 10_000, 256, 0] # (staged: 4094 waiting for frame 20 000)
    ops << [:group, 10_100, nrpn(1, 130, 5)]
    ops << [:cycle, 10_256, 256, 0] # (no room for four in the stage: they wait in the ring)
    r = fa.timed_midi_probe(ops)
    expect(r).to include(staged: 4094, pending: 4, dropped: 0)

    ops << [:cycle, 20_000, 256, 10] # (ten of the 4094 go)
    ops << [:cycle, 20_256, 256, 100]
    r = fa.timed_midi_probe(ops)
    expect(r[:dropped]).to eq(0)
    group = controllers(r).each_index.select { |i| controllers(r)[i][0] == 1 }
    expect(group).to eq((group.first...(group.first + 4)).to_a) # (together)
    expect(controllers(r).values_at(*group).map(&:last)).to eq([99, 98, 6, 38])
  end

  it 'drops a pinned rest with everything else on discard' do
    r = fa.timed_midi_probe([
      [:group, 10_000, nrpn(0, 129, 1)],
      [:cycle, 10_000, 256, 2],
      [:discard],
      [:put, 10_300, 0x90, 60, 1],
      [:cycle, 10_256, 256, 100],
    ])
    expect(controllers(r)).to eq([[0, 99], [0, 98], [0, 60]])
  end
end

RSpec.describe(MB::Sound::Synth::Voice) do
  let(:clip) { MB::Sound.seq(MB::Sound::C3.n8, MB::Sound::E3.n8, MB::Sound::R.n2).loop }

  # (a glide by note lengths isn't planned, so its voices may sleep)
  def synth(**opts) = clip.synth(voices: 2, **opts) { |v| v.hz.glide(:length, legato: true).sine * v.amp_env(0.002, 0.05, 0.6, 0.02) }

  it 'is one for each lane, spares too, in lane order' do
    s = synth(spares: 1)
    expect(s.voice_list.map(&:lane)).to eq(s.lanes)
    expect(s.voice_list.map(&:index)).to eq([0, 1, 2])
    expect(s.voice_list.map(&:notes)).to eq(s.notes)
    expect(s.voice_list.map { |v| v.graph.length }.uniq.length).to eq(1)
    expect(s.allocator.lanes.map { |l| s.allocator.lane_state(l.index).lane }).to eq(s.lanes)
  end

  # (the voice taken over may ring on under a crossfade)
  it 'takes over another voice with copies of what it measured, moved in time' do
    old = synth(exact_lanes: true)
    40.times { old.sample(800) }
    from = old.voice_list.find(&:skipping)
    expect(from).not_to be_nil
    to = synth.voice_list[1]
    to.take_over(from, 1r)
    expect(to).to have_attributes(skipping: true, quiet: from.quiet, peak: from.peak, quiet_pos: from.quiet_pos - 1, cell_lo: from.cell_lo)
    expect(to.run.quiet_from).to eq(from.run.quiet_from)
    expect(to.run).not_to equal(from.run)
    expect(to.cell_lo).not_to equal(from.cell_lo)
    expect { to.run.mark_loud(10_000_000) }.not_to change { from.run.quiet_from }
  end
end

# Envelope states carried into other envelopes (swap-envelope-1): plan
# check mode, Session::Carry, and the render pane's copies restore a
# snapshot through Envelope#restore_state, which copies a state of the same
# segment layout as it is and translates one of another layout by meaning
# (stage and level), so the kernel never sees a segment index outside its
# own list.  The sweep carries every stage of every layout below into every
# layout, then plays on (a note held, released, and a new note) with both
# kernels compared (Kernels :check).
RSpec.describe(MB::Sound::Envelope, 'carried states') do
  # Envelope layouts by name: [segments, release_at, extra options]; ADSR
  # is the classic three-segment form.
  CARRY_LAYOUTS = {
    adsr: nil,
    two: [[[1, 0.004], [0, 0.01]], 1],
    hold: [[[1, 0.004], [1, 0.006], [0.5, 0.01], [0, 0.01]], 3],
    delay_hold: [[[0, 0.003], [1, 0.004], [1, 0.006], [0.5, 0.01], [0, 0.01]], 4],
    loop: [[[1, 0.004], [0.3, 0.006], [1, 0.006], [0, 0.01]], 3, { loop: 1 }],
    two_releases: [[[1, 0.004], [0.5, 0.01], [0.2, 0.006], [0, 0.01]], 2],
    s_shape: [[[1, 0.004], [0.5, 0.01], [0, 0.01]], 2, { shape: :s }],
  }.freeze

  def envelope(name, gate)
    segs, release_at, extra = CARRY_LAYOUTS.fetch(name)
    return MB::Sound::Envelope.new(attack: 0.004, decay: 0.01, sustain: 0.5, release: 0.01, gate: gate) if segs.nil?

    MB::Sound::Envelope.new(segments: segs, release_at: release_at, gate: gate, **(extra || {}))
  end

  # [envelope, gate] for layout +name+
  def gated(name)
    g = 0.0.constant
    [envelope(name, g), g]
  end

  # The states a note passes through on layout +name+, as
  # { label => snapshot }: each segment while held, the sustain (or the
  # loop), each release segment, idle after the note, and idle before any.
  def states_of(name)
    env, g = gated(name)
    out = { fresh: env.plan_snapshot }
    g.constant = 1
    seen = {}
    400.times do
      env.sample(16)
      seen[env.stage] ||= env.plan_snapshot
      break if seen.length > env.release_node + 1
    end
    g.constant = 0
    400.times do
      env.sample(16)
      key = env.stage == :idle ? :after : env.stage
      seen[key] ||= env.plan_snapshot
      break if key == :after
    end
    out.merge(seen)
  end

  it 'reaches every segment of every layout in the sweep' do
    CARRY_LAYOUTS.each_key do |name|
      env, _ = gated(name)
      labels = states_of(name).keys
      expect(labels).to include(*env.names, :after), "#{name}: #{labels}"
    end
  end

  it 'restores a state of its own layout sample for sample' do
    CARRY_LAYOUTS.each_key do |name|
      states_of(name).each do |label, snap|
        env, _ = gated(name)
        env.plan_restore(snap)
        expect(env.plan_state.to_a).to eq(snap.data[:@state].to_a), "#{name} #{label}"
      end
    end
  end

  it 'carries every state of every layout into every other layout, playing on with both kernels' do
    MB::Sound::Kernels.with(:check) do
      CARRY_LAYOUTS.each_key do |from|
        states_of(from).each do |label, snap|
          CARRY_LAYOUTS.each_key do |to|
            next if to == from

            env, g = gated(to)
            g.constant = snap.data[:@state][MB::Sound::Envelope::STATE_GATE]
            env.plan_restore(snap)
            what = "#{from} #{label} -> #{to}"
            seg = env.plan_state[MB::Sound::Envelope::STATE_SEGMENT]
            expect(seg).to be_between(0, env.names.length - 1), what
            level = snap.data[:@state][MB::Sound::Envelope::STATE_LEVEL]

            # (no jump at the swap: the carried note goes on from its level)
            first = env.sample(1)[0]
            expect((first - level).abs).to be < 0.05, "#{what}: #{level} -> #{first}" unless %i[fresh after].include?(label)

            out = [env.sample(400)]
            g.constant = 0
            out << env.sample(1200)
            g.constant = 1
            out << env.sample(200)
            all = Numo::SFloat.zeros(0).concatenate(*out.map(&:dup))
            expect(all.isfinite.count_false).to eq(0), what
            expect(env.stage).not_to eq(:idle), "#{what}: a new note starts"
          end
        end
      end
    end
  end

  it 'translates by stage: held segments count back from the release, releases go on releasing, sustains glide' do
    hold = states_of(:hold)
    env, _ = gated(:adsr)

    # (the hold's decay, segment 2 of 4, is the ADSR's decay)
    env.plan_restore(hold[:t3])
    expect(env.stage).to eq(:decay)
    # (its release, segment 3, is the ADSR's release)
    env.plan_restore(hold[:t4])
    expect(env.stage).to eq(:release)
    # (idle after its last segment: idle at the ADSR's last)
    env.plan_restore(hold[:after])
    expect(env.stage).to eq(:idle)
    expect(env.plan_state[MB::Sound::Envelope::STATE_SEGMENT]).to eq(2)
    # (a sustain glides to the new sustain over the decay)
    env.plan_restore(hold[:sustain])
    expect(env.stage).to eq(:decay)
    expect(env.plan_state[MB::Sound::Envelope::STATE_POSITION]).to eq(0)
  end

  it 'clamps a corrupt segment index at the boundary, and both kernels refuse one given directly' do
    env, g = gated(:adsr)
    snap = env.plan_snapshot
    snap.data[:@state][MB::Sound::Envelope::STATE_SEGMENT] = 7
    env.plan_restore(snap)
    expect(env.plan_state[MB::Sound::Envelope::STATE_SEGMENT]).to eq(2)

    env.plan_state[MB::Sound::Envelope::STATE_SEGMENT] = 3
    g.constant = 1
    expect { MB::Sound::Kernels.with(:c) { env.sample(16) } }.to raise_error(ArgumentError, /Segment index 3 out of range/)
    expect { MB::Sound::Kernels.with(:ruby) { env.sample(16) } }.to raise_error(ArgumentError, /Segment index 3 out of range/)
  end
end

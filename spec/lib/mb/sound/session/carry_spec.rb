require_relative '../../../../support/sf2_writer'

# Running state carried across a track's rebuild (sound-design-2,
# Session::Carry): a bind (or a build knob's turn) mid-note keeps the held
# notes in their voices with their phases, envelope stages and levels, and
# filter states; with every stateful node matched, the rebuilt graph plays
# the old one's samples bit for bit (the swap is a cut, on its exact frame
# at any buffer size); where the structure changed it crossfades over the
# declick time, still without restarting the note.
RSpec.describe(MB::Sound::Session::Carry, :aggregate_failures) do
  CARRY_LEAD = ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(1200.hz, resonance: 0.25) * v.amp_env(0.05, 0.2, 0.5, 0.3) } }

  # A held note across bar 2:1 (where rebuilds land), then a loop restart
  CARRY_CLIP = MB::Sound.seq(MB::Sound::E3.n2, MB::Sound::G3.n1).loop

  after { MB::Sound.rewind }

  # The same rebuild a bind makes, without binding.
  CARRY_REBUILD = ->(s, carry = true) {
    arr = s.arrangement
    tr = arr.tracks.values.first
    s.command('rebuild') { arr.send(:start_track, tr, tr.clip, arr.send(:resolve, tr.q || arr.quant, tr, MB::Sound::LaunchPoint::NONE), nil, carry: carry) }
  }

  # The mono mix of +track+ playing +patch+ (a block, or an instrument
  # name) from CARRY_CLIP, with +act+ run (in the Session's context) after the
  # first 3200 frames; 160000 frames in +size+-frame buffers (+exact_lanes+:
  # Session#exact_lanes).  Returns
  # [samples, Session#last_carry].
  def play(act = nil, patch: CARRY_LEAD, size: 800, frames: 160_000, after: nil, exact_lanes: nil)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size)
    s.exact_lanes = exact_lanes
    MB::Sound::Session.with_context(session: s) do
      patch.is_a?(Symbol) ? MB::Sound.track(:lead, patch) : MB::Sound.track(:lead, &patch)
      MB::Sound.bg(:lead, CARRY_CLIP)
    end
    s.process_buffer while s.frame < 3200
    MB::Sound::Session.with_context(session: s) { act.call(s) } if act
    s.process_buffer while s.frame < frames
    after&.call(s)
    [Numo::DFloat.cast(out.captured[0])[0...frames], s.last_carry]
  ensure
    s&.close
  end

  CARRY_SWAP = 96_000 # (bar 2:1 at 120 BPM)

  def rms_db(x) = 20 * Math.log10(Math.sqrt((x**2).mean) + 1e-30)

  # (an insert put one node more before them, a delay's LFO and a noise traded
  # places, and the noise had no generator: the track stopped, on ambient_harp
  # and ambient_koto with a reverb)
  it 'gives a noise that takes the place of an LFO a generator of its own' do
    noise = MB::Sound.noise(seed: 5)
    lfo = 3.hz.lfo.sine
    lfo = lfo.sources.values.find { |x| x.is_a?(MB::Sound::Tone) } || lfo
    lfo.sample(100)
    noise.plan_restore(lfo.plan_snapshot)
    expect(noise.sample(800).abs.max).to be > 0.1
    lfo.plan_restore(noise.plan_snapshot)
    expect(lfo.state.noise).to be_nil

    %i[ambient_harp ambient_koto].each do |name|
      out, = play(->(_) { MB::Sound.fx(:lead, ->(x) { x.reverb(mix: 0.2) }) }, patch: name)
      expect(rms_db(out[CARRY_SWAP + 8000..])).to be > -60, name.to_s
    end
  end

  # (it runs on the render thread, under the render lock, in the block where
  # an `fx` or a `bind` lands: typed-lines-1; 82 objects a node before)
  it 'allocates little for each node it carries' do
    count = nil
    allow(described_class).to receive(:apply).and_wrap_original { |m, plan, **k|
      a = GC.stat(:total_allocated_objects)
      m.call(plan, **k).tap { count = (GC.stat(:total_allocated_objects) - a) / plan.pairs.length }
    }
    play(->(_) { MB::Sound.fx(:lead, :hall) }, patch: :jungle_keys, frames: 100_000)
    expect(count).to be_between(1, 65)
  end

  it 'carries a bound literal\'s rebuild mid-note: the same samples as no rebuild, bit for bit', every_track: false do
    plain, = play
    bound, plan = play(->(_) { MB::Sound.bind(:lead, lp4: :resonance) })
    expect(plan).to be_full
    expect(plan.synths.length).to eq(1)
    expect(bound).to eq(plain)
    # (a fresh graph, as before carrying: the held note is gone until the next one)
    fresh, = play(->(s) { CARRY_REBUILD.(s, false) })
    expect(fresh[0...CARRY_SWAP]).to eq(plain[0...CARRY_SWAP])
    expect(rms_db(fresh[CARRY_SWAP...(CARRY_SWAP + 4800)]) - rms_db(plain[CARRY_SWAP...(CARRY_SWAP + 4800)])).to be < -20
  end

  # Two rebuilds queued for one launch point (editability-1: two binds
  # before the bar landed only the first; the second was planned against
  # the graph the first replaces, and Session#add_now drops a rebuild whose
  # graph is gone): the second follows the first, carrying from it.
  it 'lands both of two rebuilds queued for one launch point, carrying through both bit for bit', every_track: false do
    plain, = play
    knobs = nil
    both, plan = play(->(s) {
      MB::Sound.bind(:lead, lp4: :resonance)
      s.process_buffer
      MB::Sound.bind(:lead, amp_env: :release)
    }, after: ->(s) {
      knobs = s.ui_graphs[:lead].graph.grep(MB::Sound::GraphNode::Knob::Reader).map { |r| r.knob.name }.uniq.sort
    })
    expect(knobs).to eq(%i[lead/release lead/resonance])
    expect(plan).to be_full
    expect(both).to eq(plain)

    # The second queued for a later launch point: it follows the first,
    # carrying from the graph the first started (bar 2:1, then 2:3)
    landed = nil
    later, plan = play(->(s) {
      MB::Sound.bind(:lead, lp4: :resonance)
      arr = s.arrangement
      tr = arr.tracks[:lead]
      s.command('rebuild') { arr.send(:start_track, tr, tr.clip, 3/2r, nil, carry: true, spill: true) }
    }, after: ->(s) { landed = s.journal.changes.select { |e| e.subject == :lead && e.kind == :bg }.map { |e| [e.status, e.lands.to_s] } })
    expect(landed.last(2)).to eq([[:landed, '2:1'], [:landed, '2:3']])
    expect(plan).to be_full
    expect(later).to eq(plain)
  end

  it 'lands on its exact frame at any buffer size' do
    plain, = play(size: 367)
    carried, plan = play(->(s) { CARRY_REBUILD.(s) }, size: 367)
    expect(plan).to be_full
    expect(carried).to eq(plain)
  end

  # (carry-1: a swap between samples split the buffer on the sample after
  # its time, so the state was copied a piece before the old graph stopped;
  # it splits on the floor sample, where the new graph starts)
  it 'lands between samples (137.5 BPM) bit for bit at any buffer size' do
    [800, *SlowTier.slow_tier([367])].each do |size|
      r = CarryCheck.compare(CARRY_LEAD, clip: CARRY_CLIP, size: size, frames: 120_000, bpm: 137.5)
      expect(r.plan).to be_full
      expect(r).to be_exact, "#{size}: #{r}"
    end
  end

  # (carry-1: a rebuild started a one-shot clip again from its start, and a
  # seek back before the rebuild left the new graph waiting for its start)
  it 'plays a one-shot clip on from its place, also after a seek back before the rebuild' do
    clip = MB::Sound.seq(MB::Sound::C3.n2, MB::Sound::E3.n2, MB::Sound::G3.n1, MB::Sound::C4.n1)
    r = CarryCheck.compare(CARRY_LEAD, clip: clip, frames: 150_000)
    expect(r.plan).to be_full
    expect(r).to be_exact, r.to_s
    seek = ->(s) { CARRY_REBUILD.(s); MB::Sound.at_bar(2, beat: 3) { MB::Sound.seek(1, 3) } }
    plain, = CarryCheck.play(CARRY_LEAD, clip: clip, act: ->(s) { MB::Sound.at_bar(2, beat: 3) { MB::Sound.seek(1, 3) } }, frames: 150_000)
    carried, plan = CarryCheck.play(CARRY_LEAD, clip: clip, act: seek, frames: 150_000)
    expect(plan).to be_full
    expect(carried).to eq(plain)
  end

  # (the maintainer, 2026-10-31: "Next buffer in sound design only";
  # 2026-10-30: "Immediately or within 1 beat if working on sound design")
  describe 'timing in sound design' do
    # The frame where the rebuild +act+ (run after 3200 frames) swapped,
    # in a Session playing CARRY_LEAD, designing it if +design+ (from the
    # start: designing a playing track rebuilds it to open its inner
    # parameters, which lands before +act+).
    def swap_frame(act, design:)
      MB::Sound.rewind
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, &CARRY_LEAD)
        MB::Sound.bg(:lead, CARRY_CLIP)
        MB::Sound::UI::Design.open(:lead) if design
        s.process_buffer while s.frame < 3200
        s.instance_variable_set(:@last_carry, nil)
        act.call(s)
        s.process_buffer while s.frame < 100_000 && s.last_carry.nil?
        entry = s.journal.entries.reverse.find { |e| e.kind == :bg && e.subject == :lead }
        [entry.lands.frame, s.last_carry]
      end
    ensure
      MB::Sound::UI::Design.close if design
      s&.close
    end

    it 'lands a fully carried rebuild on the next buffer while the track is designed, else at its launch point', every_track: false do
      # (designing a playing track rebuilds it to open its inner parameters,
      # fully carried, on the next buffer; a bind is then refused: its
      # numbers turn already)
      redefine = ->(_) { MB::Sound.track(:lead, &CARRY_LEAD) }
      frame, plan = swap_frame(redefine, design: true)
      expect(plan).to be_full
      expect(frame).to eq(3200) # (the next buffer)
      frame, = swap_frame(->(_) { MB::Sound.bind(:lead, lp4: :resonance) }, design: false)
      expect(frame).to eq(CARRY_SWAP)
    end

    it 'lands a rebuild that crossfades or spills on the next beat while the track is designed' do
      redefine = ->(_) { MB::Sound.track(:lead) { |c| CARRY_LEAD.(c).oversample(2) } }
      frame, plan = swap_frame(redefine, design: true)
      expect(plan).not_to be_full
      expect(frame).to eq(24_000) # (beat 2)
    end
  end

  it 'carries a mono synth with glide (dnb_reese) bit for bit' do
    plain, = play(patch: :dnb_reese)
    carried, plan = play(->(s) { CARRY_REBUILD.(s) }, patch: :dnb_reese)
    expect(plan).to be_full
    expect(carried).to eq(plain)
  end

  it 'keeps the held note where the structure changed (the init voice\'s sync turned on mid-note)' do
    plain, = play(patch: :init)
    synced, plan = play(->(_) { MB::Sound.turn(:"lead/sync", 1) }, patch: :init)
    # (OSC2 synced is the same tone with a sync input: every stateful node
    # has its partner, and the sync starts from the free tone's phase)
    expect(plan.matched).to eq(plan.stateful)
    expect(synced).not_to eq(plain)
    expect(synced[0...CARRY_SWAP]).to eq(plain[0...CARRY_SWAP])
    before = rms_db(plain[(CARRY_SWAP - 2400)...CARRY_SWAP])
    after = rms_db(synced[(CARRY_SWAP + 480)...(CARRY_SWAP + 2880)])
    expect(after - before).to be_within(4).of(0) # (the note plays on: no restart, no gap)
    # (no click: the swap's largest step between samples is the sound's own size)
    steps = (synced[(CARRY_SWAP - 480)...(CARRY_SWAP + 480)].diff).abs.max
    expect(steps).to be < 2 * plain[(CARRY_SWAP - 4800)...CARRY_SWAP].diff.abs.max
  end

  it 'crossfades a graph with memory it can\'t move (a resampler), saying so' do
    patch = ->(c) { CARRY_LEAD.(c).oversample(2) }
    _, plan = play(->(s) { CARRY_REBUILD.(s) }, patch: patch, frames: 100_000)
    expect(plan.uncarried).to be >= 1
    expect(plan).not_to be_full
    expect(plan.to_s).to include('with memory that starts fresh (crossfaded)')
  end

  # (research-snapshot-mutability: multitap and ping_pong weren't
  # GraphNodes, so Carry counted them as carried and cut their echoes with
  # no declick; every node kind declares its memory, NodeTraits, and since
  # carry-1 delays, reverbs, choruses, and formants adopt their partners'
  # state: the cut keeps the echoes)
  # (fixes-17, from merge train 7's carry sweep on a reese preset: the
  # rebuilt graph's TempoNode placed its LFO on the timeline grid again at
  # the carried start, one float ulp from the running phase, -133 dB;
  # TempoNode#carry_adopt)
  it 'carries a tempo-synced LFO (3.bars.hz.lfo, .sine) bit for bit' do
    [->(c) { CARRY_LEAD.(c) * 3.bars.hz.lfo.at(0.5..1) }, ->(c) { CARRY_LEAD.(c) * 1.bar.hz.sine.at(0.25..1) }].each do |patch|
      plain, = play(patch: patch, frames: 100_000)
      carried, plan = play(->(s) { CARRY_REBUILD.(s) }, patch: patch, frames: 100_000)
      expect(plan).to be_full
      expect(plan.adopts.map { |_, n| n.class }).to include(MB::Sound::Sequence::TempoNode)
      expect(carried).to eq(plain)
    end
  end

  it 'carries a multitap or a ping-pong\'s echoes bit for bit' do
    [->(c) { CARRY_LEAD.(c).multitap(0.2, 0.35) }, ->(c) { CARRY_LEAD.(c).ping_pong(0.25, feedback: 0.5) }].each do |patch|
      plain, = play(patch: patch, frames: 100_000)
      carried, plan = play(->(s) { CARRY_REBUILD.(s) }, patch: patch, frames: 100_000)
      expect(plan).to be_full
      expect(plan.adopts.map { |_, n| n.class }).to include(MB::Sound::GraphNode::MultitapDelay).or include(MB::Sound::GraphNode::DelayNetwork)
      expect(carried).to eq(plain)
    end
  end

  # (freq-shift-2: a feedback loop's lowered program holds its shifter's
  # state DFloat, so the shifter's adoption swaps the contents, not the
  # objects)
  it "carries a frequency shifter spiral's loop bit for bit" do
    patch = ->(c) { CARRY_LEAD.(c).feedback { |fb, x| x + fb.delay(0.05).freq_shift(30) * 0.6 } }
    plain, = play(patch: patch, frames: 100_000)
    carried, plan = play(->(s) { CARRY_REBUILD.(s) }, patch: patch, frames: 100_000)
    expect(plan).to be_full
    expect(plan.adopts.map { |_, n| n.class }).to include(MB::Sound::GraphNode::FrequencyShifter)
    expect(carried).to eq(plain)
  end

  it "carries a pitch shifter's taps bit for bit, mono and linked stereo" do
    [->(c) { CARRY_LEAD.(c).pitch_shift(7) }, ->(c) { CARRY_LEAD.(c).stereo.pitch_shift(-5, mix: 0.7) }, ->(c) { CARRY_LEAD.(c).stereo.pitch_shift(4, mode: :spectral) }].each do |patch|
      plain, = play(patch: patch, frames: 100_000)
      carried, plan = play(->(s) { CARRY_REBUILD.(s) }, patch: patch, frames: 100_000)
      expect(plan).to be_full
      expect(plan.adopts.map { |_, n| n.class }).to include(MB::Sound::GraphNode::PitchShifter)
      expect(carried).to eq(plain)
    end
  end

  # (freq-shift-dc-1: the DC blocker's SVF state moves with the shifter's)
  it "carries a DC-blocking frequency shifter spiral bit for bit" do
    patch = ->(c) { (CARRY_LEAD.(c) + 0.05).feedback { |fb, x| x + fb.delay(0.05).freq_shift(30, dc_block: true) * 0.6 } }
    plain, = play(patch: patch, frames: 100_000)
    carried, plan = play(->(s) { CARRY_REBUILD.(s) }, patch: patch, frames: 100_000)
    expect(plan).to be_full
    expect(carried).to eq(plain)
  end

  # (fix-batch-1101, SessionFuzz seed 768044: the rebuilt Synth took the
  # old one's lane frame count but not its output's, so its end, found in
  # the first, cut the second 96000 frames late: the track's player stayed
  # current, and a later scene launch built the patch again instead of
  # swapping its clip)
  it "ends a rebuilt synth's one-shot clip on the frame it ends without the rebuild" do
    clip = MB::Sound.seq(MB::Sound::C3.n2, MB::Sound::E3.n2, MB::Sound::G3.n1)
    ends = [nil, CARRY_REBUILD].map do |act|
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, &CARRY_LEAD)
        MB::Sound.bg(:lead, clip)
      end
      s.process_buffer while s.frame < 3200
      MB::Sound::Session.with_context(session: s) { act.call(s) } if act
      s.process_buffer while s.frame < 300_000 && !s.idle?
      expect(s.last_carry).to be_full if act
      s.sound_end_frame
    ensure
      s&.close
    end
    expect(ends[0]).to be_between(192_000, 230_000)
    expect(ends[1]).to eq(ends[0])

    # (a Synth's frame counts of its own time go over together, or its
    # times disagree: every *_position it has is in SYNTH_STATE)
    synth = MB::Sound.seq(MB::Sound::C3).n4.synth { |v| v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 0.1) }
    positions = synth.instance_variables.grep(/position\z/)
    expect(positions).to include(:@skip_position, :@out_position)
    expect(positions - MB::Sound::Session::Carry::SYNTH_STATE).to eq([])
  end

  # (fix-master-rack-fuzz, SessionFuzz seed 788988: the rebuilt Synth took
  # the old one's @grid_started, so the Session's exact_lanes, set when its
  # player starts, was ignored; the new synth measured its lanes per
  # buffer, and a buffer split at another track's landing freed a released
  # lane one note early.  The lanes' quiet positions are stream times of
  # the old allocator, moved to the new one's.)
  it "keeps exact lane allocation across a rebuild, with the lanes' quiet positions in the new stream time" do
    synths = nil
    play(CARRY_REBUILD, frames: 100_000, after: ->(s) {
      synths = MB::Sound::Session::Carry.graph_nodes(s.ui_graphs.fetch(:lead).instance_variable_get(:@nodes)).grep(MB::Sound::Synth)
    }, exact_lanes: true)
    expect(synths.length).to eq(1)
    expect(synths[0]).to be_exact_lanes

    old = MB::Sound.seq(MB::Sound::C3.n8, MB::Sound::E3.n8).loop.synth(voices: 2, exact_lanes: true) { |v| v.hz.saw * v.amp_env(0.002, 0.05, 0.6, 0.02) }
    5.times { old.sample(800) }
    fresh = MB::Sound.seq(MB::Sound::C3.n8, MB::Sound::E3.n8).loop.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.002, 0.05, 0.6, 0.02) }
    shift = MB::Sound::Session::Carry.carry_synth(old, fresh)
    expect(shift).to be > 0
    expect(fresh).to be_exact_lanes
    before = old.voice_list.map(&:quiet_pos)
    expect(before.compact).not_to be_empty
    expect(fresh.voice_list.map(&:quiet_pos)).to eq(before.map { |t| t && t - shift })

    # (settings a Synth fixes at its first sample, ignored once
    # @grid_started is set, go over with it: SYNTH_STATE has them all)
    src = File.read(File.expand_path('../../../../../lib/mb/sound/synth.rb', __dir__))
    fixed = src.scan(/(@\w+) = .* unless @grid_started$/).flatten.map(&:to_sym).uniq
    expect(fixed).to include(:@exact_lanes, :@grid_offset)
    expect(fixed - MB::Sound::Session::Carry::SYNTH_STATE).to eq([])
  end

  # (SessionFuzz seed 331786: a lane asleep at the rebuild woke on the new
  # graph's first block, because its sleep's stream generation was the old
  # source's, 2 after a clip swap, and the new source's start made 1; its
  # paused free-running oscillators ran on from the landing, so the next
  # note started at another phase.  In the seed it was every track's glide
  # time cell, which plans since knobs-glide-plan; glide times from note
  # lengths (:length) still aren't planned, so here the lane may sleep.)
  it 'keeps a lane asleep across a rebuild after a clip swap, bit for bit at its next note' do
    patch = ->(c) { c.synth(voices: 1) { |v| v.hz.glide(:length, legato: true).sine.free(true) * v.amp_env(0.002, 0.05, 0.6, 0.02) } }
    later = MB::Sound.seq(MB::Sound::R.n2, MB::Sound::E3.n8, MB::Sound::R.n4.d).loop
    runs = [nil, CARRY_REBUILD].map do |act|
      MB::Sound.rewind
      MB::Sound.seed(1)
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, &patch)
        MB::Sound.bg(:lead, MB::Sound.seq(MB::Sound::R.n2, MB::Sound::C3.n8, MB::Sound::R.n4.d).loop)
      end
      s.process_buffer while s.frame < 3200
      MB::Sound::Session.with_context(session: s) { MB::Sound.swap(:lead, later) } # (lands at bar 2:1)
      s.process_buffer while s.frame < 100_000
      MB::Sound::Session.with_context(session: s) { act.call(s) } if act # (lands at bar 3:1, asleep)
      s.process_buffer while s.frame < 288_000
      if act
        expect(s.last_carry).to be_full
        synth = MB::Sound::Session::Carry.graph_nodes(s.ui_graphs.fetch(:lead).instance_variable_get(:@nodes)).grep(MB::Sound::Synth).first
        expect(synth.voice_list.map(&:skippable)).to eq([true]) # (or the lane never sleeps: not this case)
      end
      Numo::DFloat.cast(out.captured[0])[0...288_000]
    ensure
      s&.close
    end
    expect(runs[0][240_000...246_000].abs.max).to be > 0.1 # (the note after the rebuild)
    expect(runs[1]).to eq(runs[0])
  end

  # (ux-notes-1, the maintainer's note of 2026-10-31: "now the clip is
  # playing at double speed": his patch redefinition read the clip in two
  # places, `it.tone ... cutoff: it.hz + 150`, after one; the new clip
  # sources didn't pair with the old one, so they played the clip the graph
  # was first built for, `design`'s half notes, instead of the whole notes
  # swapped in since)
  it 'plays the swapped-in clip after a redefinition that reads the clip in more places' do
    first = MB::Sound.seq(MB::Sound::C3).n2.loop
    later = MB::Sound.seq(MB::Sound::C2, MB::Sound::C4, MB::Sound::G2, MB::Sound::G3).n1.loop
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:growl) { |c| c.tone.ramp.at(-10.db) }
      MB::Sound.bg(:growl, first)
    end
    s.process_buffer while s.frame < 48_000
    MB::Sound::Session.with_context(session: s) { MB::Sound.swap(:growl, later) }
    s.process_buffer while s.frame < 48_000 * 3
    # (c.freq: since ux-notes-2, `c.hz + 150` warns that it adds 150 to a
    # sine; both read the clip in a second place)
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:growl) { |c| c.tone.ramp.at(-10.db).filter(:bp4, cutoff: c.freq + 150, resonance: 0.4) } }
    s.process_buffer while s.frame < 48_000 * 7
    input = s.ui_graphs.fetch(:growl)
    sources = MB::Sound::Session::Carry.graph_nodes(input.instance_variable_get(:@nodes)).grep(MB::Sound::MIDI::ClipSource)
    expect(sources.length).to eq(2)
    expect(sources.map(&:clip)).to all(equal(later))
  ensure
    s&.close
  end

  # (swap-envelope-1: a track playing one SoundFont preset given another
  # carries its voices' note envelopes, whose segment lists follow each
  # preset's generators: a hold segment makes four, none three.  The carry
  # copied each state as it was, so lanes idle after a four-segment note
  # sat at segment 3 of 3, and the next note the allocator gave such a
  # lane, bars later, raised "Segment index 3 out of range in envelope
  # state" and stopped the player.  Envelope#restore_state translates
  # states of another layout.)
  describe 'a sampler track given a SoundFont preset with other envelope segments' do
    # A font of two presets on one sine: 0 with a hold (four volume
    # envelope segments), 1 without (three)
    def two_envelope_font(path)
      data = Array.new(4800) { |i| Math.sin(2 * Math::PI * 440 * i / 48_000.0) * 0.5 }
      zone = { key_range: [0, 127], sample_id: 0 }
      SF2Writer.write(path,
        samples: [{ name: 'sine', data: data, rate: 48_000, pitch: 69, loop: [0, 4800] }],
        instruments: [{ name: 'Hold', global: { hold_vol_env: -2400 }, zones: [zone] }, { name: 'Plain', zones: [zone] }],
        presets: [{ name: 'Hold', program: 0, zones: [{ instrument: 0 }] }, { name: 'Plain', program: 1, zones: [{ instrument: 1 }] }])
      path
    end

    # The mono mix of a track playing a looping three-note clip on preset
    # +first+, given preset +second+ at 1.5 s (landing on bar 2), for 5 bars.
    # (with more presets, each later one given a bar after the one before)
    def swap_presets(first, *later, clip: MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::Rest).n8.loop)
      path = two_envelope_font(tmp_path('two_envelopes.sf2'))
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:keys, MB::Sound.sf2(path, preset: first))
        MB::Sound.bg(:keys, clip)
      end
      later.each_with_index do |preset, k|
        s.process_buffer while s.frame < 72_000 + 96_000 * k
        MB::Sound::Session.with_context(session: s) { MB::Sound.track(:keys, MB::Sound.sf2(path, preset: preset)) }
      end
      s.process_buffer while s.frame < 480_000
      [Numo::DFloat.cast(out.captured[0])[0...480_000], s.last_carry, s.players.keys]
    ensure
      s&.close
    end

    [[0, 1], [1, 0]].each do |first, second|
      it "plays on after preset #{first} gives way to preset #{second}, every lane waking for its notes" do
        mix, carry, players = swap_presets(first, second)
        expect(carry).not_to be_nil
        expect(players).to include(:keys)
        # (every eighth note of the last bar sounds: past the swap, the
        # allocator has given notes to every lane of the eight)
        3.times do |k|
          note = mix[(384_000 + 12_000 * k)...(384_000 + 12_000 * k + 6000)]
          expect(rms_db(note)).to be > -40, "note #{k} of the last bar"
        end
      end
    end

    # (a second reproduction: the n109 demo's pad track given a pad
    # preset, another with more segments, then the first again; a chord
    # voice of the second, released, woke in the first's fewer segments)
    it 'plays a chord track on after preset 1, preset 0, and preset 1 again' do
      hit = MB::Sound.seq(MB::Sound::C4, MB::Sound::Rest).n4
      chords = (hit & hit.transpose(4) & hit.transpose(7)).loop
      mix, carry, players = swap_presets(1, 0, 1, clip: chords)
      expect(carry).not_to be_nil
      expect(players).to include(:keys)
      # (both chords of the last bar sound, on beats 1 and 3)
      [0, 48_000].each do |at|
        expect(rms_db(mix[(384_000 + at)...(384_000 + at + 6000)])).to be > -40, "the chord at #{at} of the last bar"
      end
    end
  end

  # (fix-fuzz-1107: a carrying rebuild's player goes on as the one it
  # replaced from the swap frame, but hasn't played a frame until the next
  # render; events landing on that frame that asked whether a name's player
  # had started saw none, so a level cut instead of gliding (SessionFuzz
  # seed 327738), a cue launch dropped the rebuilt player instead of fading
  # it, and an instrument change cut it instead of spilling it.  Every
  # decision about what was heard reads Player#heard?; +started+ is read
  # only by the render mechanics listed here, each with why the carried
  # player's own state is the right one there.)
  STARTED_READS = {
    ['knobs.rb', 'knob_heard?'] => "a cable is there from its sound's first sample, a carried graph's too",
    ['session.rb', 'render_span'] => 'graphs waiting to start wake their ringing clips',
    ['session.rb', 'land_seek'] => 'a seek restarts the graphs that played; a carried one jumps at its own start (ClipSource#carry_seeked)',
    ['session.rb', 'render_player'] => 'a graph that has started has read every frame of the span; one that waits is kept in step elsewhere',
    ['session.rb', 'play_player'] => "starting a graph's timeline nodes, and the clock wait of one that played",
    ['strip.rb', 'catch_up_waiting'] => 'graphs whose input nothing has read yet',
    ['strip.rb', 'read_kept_graphs'] => 'graphs read by their own player',
    ['transport_pause.rb', 'hold_timeline_nodes'] => 'holding the timeline nodes of graphs that started them (a carried one holds from its first span)',
    ['transport_pause.rb', 'apply_play_on'] => 'releasing the timeline nodes of graphs that started them',
  }.freeze

  it 'reads what was heard of a player through Player#heard?, and +started+ only in the render mechanics' do
    root = File.expand_path('../../../../../lib/mb/sound', __dir__)
    reads = Hash.new(0)
    [File.join(root, 'session.rb'), *Dir[File.join(root, 'session', '*.rb')]].each do |f|
      method = nil
      File.foreach(f) do |line|
        next if line.match?(/\A\s*#/)

        method = line[/\A\s*def (?:self\.)?([\w?!=]+)/, 1] || method
        # (players are p, o, q, player, old, or np; chains, read through
        # c, chain, or x, have a +started+ of their own)
        line.scan(/(?<![\w.])(?:p|o|q|player|old|np)\.started(?![\w?!]|\s*=[^=])/) { reads[[File.basename(f), method]] += 1 }
      end
    end
    expect(reads.keys.sort).to eq(STARTED_READS.keys.sort)
    expect(MB::Sound::Session::Player.new(started: nil, carried: [0, 0, 0]).heard?).to eq(true)
    expect(MB::Sound::Session::Player.new(started: true).heard?).to eq(true)
    expect(MB::Sound::Session::Player.new.heard?).to eq(false)
  end
end

# A `wire` whose source reads a track or bus, in the one order of a span
# (Session::WireOrder; a spike, with Container::Run.enabled alone): the source
# and its knob run after what they read and before the tracks they move.
RSpec.describe(MB::Sound::Session::WireOrder, :aggregate_failures) do
  let(:cut) { :"lead/lp4/cutoff" }

  around do |ex|
    was = MB::Sound::Session::Container::Run.enabled
    MB::Sound::Session::Container::Run.enabled = true
    ex.run
  ensure
    MB::Sound::Session::Container::Run.enabled = was
  end

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(ses, &b) = MB::Sound::Session.with_context(session: ses) { MB::Sound.instance_exec(&b) }

  # A muted :k, which goes on for what reads it, and :lead with the patch given.
  def set_up(size: 128, &patch)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true)
    @sessions << s
    patch ||= ->(c) { c.hz.saw.lp4(400) * c.amp_env }
    run(s) {
      track(:k, seq(36).n4.loop) { |c| c.hz.sine.named(:hit) * c.amp_env(0.001, 0.1, 0, 0.05) }
      bg :k
      mute :k
      track(:lead, seq(48).n1.loop, &patch)
      bg :lead
    }
    s
  end

  def play(ses, seconds)
    left = (seconds * 48000).round
    out = []
    while left > 0
      n = [ses.buffer_size, left].min
      out << ses.process_buffer(n)[0].dup
      left -= n
    end
    SpecBuffers.join(out)
  end

  # What the block plays at 128 and 800 frames, which has to be the same.
  def at_both_sizes
    a, b = [128, 800].map { |z| yield z }
    expect(a).to eq(b)
    a
  end

  def written(&source) = set_up { |c| c.hz.saw.lp4(source.call.around(400, 4.oct)) * c.amp_env }

  {
    'a track' => -> { MB::Sound.bus(:k).mono.abs },
    'a node inside a track' => -> { MB::Sound.bus(:k, only: :hit).abs },
    'a track, among other things' => -> { 3.hz.lfo * (MB::Sound.bus(:k).mono.abs + 0.2) },
  }.each do |what, source|
    it "plays a wire from #{what} as the same source written in the track" do
      wired = at_both_sizes { |z|
        s = set_up(size: z)
        run(s) { wire :"lead/lp4/cutoff", source.call, 4.oct }
        play(s, 1)
      }
      expect(wired).to eq(play(written(&source), 1))
      expect((wired - play(set_up, 1)).abs.max).to be > 0.05
    end
  end

  # (the master's effects come after every track and bus; a bus's wait for :k,
  # which feeds nothing into it)
  %i[verb master].each do |where|
    it "moves the effects of #{where.inspect} by a track, as the same source written there" do
      heard = ->(size, how) {
        s = set_up(size: size)
        fx = ->(x) { x.lp4(how == :written ? MB::Sound.bus(:k).mono.abs.around(400, 4.oct) : 400) }
        run(s) {
          where == :master ? master(&fx) : bus(:verb, &fx)
          feed :lead, :verb, 0.5 unless where == :master
          wire :"#{where}/lp4/cutoff", bus(:k).mono.abs, 4.oct if how == :wired
        }
        play(s, 1)
      }
      wired = heard.(128, :wired)
      expect(wired).to eq(heard.(800, :wired))
      expect(wired).to eq(heard.(128, :written))
      expect((wired - heard.(128, :none)).abs.max).to be > 0.01
    end
  end

  # (a map keyed by the graphs compared a bus's chain by its fields, which move
  # every block: each order went through its graph again, between two blocks)
  it 'goes through a graph once for the knobs it reads, however often the order is made' do
    s = set_up
    run(s) {
      bus(:verb) { |x| x.lp4(3000).delay(0.1) }
      feed :lead, :verb, 0.5
      wire :"lead/lp4/cutoff", bus(:k).mono.abs, 4.oct
    }
    play(s, 0.1)
    kept = s.send(:playing_graphs).each_slice(2).map { |_, g| g.knob_readers }
    expect(kept.length).to eq(3)
    expect(kept).to all(be_an(Array))
    made = 0
    allow(s).to receive(:make_wire_order).and_wrap_original { |m, *a| made += 1; m.call(*a) }
    3.times do
      run(s) { mute :"lead/lp4/cutoff/abs" }
      play(s, 0.05)
      run(s) { unmute :"lead/lp4/cutoff/abs" }
      play(s, 0.05)
    end
    expect(made).to be >= 6
    expect(s.send(:playing_graphs).each_slice(2).map { |_, g| g.knob_readers }.zip(kept)).to all(satisfy { |a, b| a.equal?(b) })
  end

  # (the order was made before the follow, so the filter read the knob, still
  # to be moved, and stood still)
  it 'moves a knob linked to one that waits for a track, whichever line comes first' do
    out = %i[wire link none].map do |first|
      at_both_sizes { |z|
        s = set_up(size: z)
        run(s) { knob(:m, 400, range: 100..8000, curve: :exp) }
        wires = -> { run(s) { wire(:m, bus(:k).mono.abs, 3.oct) } }
        wires.() if first == :wire
        play(s, 0.1)
        run(s) { link(:m, :"lead/lp4/cutoff") }
        play(s, 0.1)
        wires.() if first == :link
        play(s, 1)
      }
    end
    # (the filter comes from another place in each for a moment)
    expect(out[0][4800..]).to eq(out[1][4800..])
    expect((out[0] - out[2]).abs.max).to be > 0.05
  end

  it 'moves a knob that follows such a one through arithmetic, and again after an undo' do
    s = set_up(size: 128)
    cutoff = -> { Array.new(200) { s.process_buffer; s.knobs[:"lead/lp4/cutoff"].value }.minmax }
    run(s) { knob(:m, 400, range: 100..8000, curve: :exp); wire(:m, bus(:k).mono.abs, 3.oct) }
    run(s) { turn(:"lead/lp4/cutoff", knob(:m) * 1.0) }
    play(s, 0.1)
    low, high = cutoff.()
    expect(high).to be > low * 1.5
    run(s) { turn(:"lead/lp4/cutoff", 1000) }
    play(s, 1)
    expect(cutoff.().uniq).to eq([1000])
    # (it waits for :k no more, so :k may wait for :lead)
    expect(s.heard_rows.map { |r| [r.from, r.to] }).not_to include([:k, :lead])
    run(s) { mute :"m/abs" }
    play(s, 0.1)
    2.times { run(s) { undo } }
    play(s, 0.1)
    low, high = cutoff.()
    expect(high).to be > low * 1.5
  end

  it 'lands at a bar, and undo leaves nothing of it' do
    at_both_sizes { |z|
      s = set_up(size: z)
      s.wire_param(cut, MB::Sound.bus(:k).mono.abs, 4.oct, start_time: 1/4r)
      before = play(s, 0.5)
      wired = play(s, 0.5)
      run(s) { undo }
      after = play(s, 0.5)
      expect(s.send(:heard_rows)).to eq([])
      expect(s.send(:routed?)).to be(false)
      plain = set_up(size: z)
      expect(before).to eq(play(plain, 0.5))
      expect((wired - play(plain, 0.5)).abs.max).to be > 0.05
      SpecBuffers.join([before, wired, after])
    }
  end

  it 'follows another sound of the track read, and goes with the sound it moves' do
    at_both_sizes { |z|
      s = set_up(size: z)
      run(s) { wire :"lead/lp4/cutoff", bus(:k).mono.abs, 4.oct }
      out = [play(s, 0.5)]
      run(s) { track(:k) { |c| c.hz.square * c.amp_env(0.001, 0.2, 0, 0.05) } }
      out << play(s, 2)
      expect(s.send(:heard_rows).map { |r| [r.from, r.to] }).to eq([[:k, :lead]])
      expect { run(s) { track(:lead) { |c| c.hz.square * c.amp_env } }; out << play(s, 3) }.to output(/dropped/).to_stdout
      expect(s.send(:heard_rows)).to eq([])
      SpecBuffers.join(out)
    }
  end

  it 'moves what a send, a level, an amount, and a voice read' do
    at_both_sizes { |z|
      s = set_up(size: z)
      run(s) {
        bus(:verb) { |x| x * 1.0 }
        feed :lead, :verb, 0.5
        level :lead, 0.5
        wire :"lead>verb", bus(:k).mono.abs, 0.5
        wire :"lead/level", bus(:k).mono.abs, 0.4
        wire :"lead/lp4/cutoff", 3.hz.lfo, 1.oct
        wire :"lead/lp4/cutoff/lfo.amount", bus(:k).mono.abs, 2
      }
      play(s, 1)
    }
  end

  it 'refuses a loop: on its own track, through another wire, and through a duck' do
    s = set_up
    expect { run(s) { wire :"lead/lp4/cutoff", bus(:lead).mono.abs, 1.oct } }.to raise_error(ArgumentError, /:lead would wait for :lead, which is itself \(a loop\)/)
    run(s) { track(:pad, seq(48).n1.loop) { |c| c.hz.saw.lp4(300) * c.amp_env } }
    run(s) { wire :"pad/lp4/cutoff", bus(:lead).mono.abs, 1.oct }
    expect { run(s) { wire :"lead/lp4/cutoff", bus(:pad).mono.abs, 1.oct } }.to raise_error(ArgumentError, /:lead would wait for :pad, which depends on :lead \(a loop\)/)
    expect { run(s) { bg :lead, (110.hz.saw * 0.1).duck(:pad) } }.to raise_error(ArgumentError, /a loop/)
  end
end

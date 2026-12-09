# Counting transforms (an :alternate or :random strum, a :random arp) over
# clips cut into cycles (Clip#bake_cycles, #bake_varying): the count-only
# pass, checkpoints, and counts shared between clips (cycle-counters-1).
RSpec.describe(MB::Sound::Sequence::Clip::CycleCounters, :midi_transforms) do
  let(:cc) { MB::Sound::Sequence::Clip::CycleCounters }

  before do
    @old_mode = cc.mode
    cc::Shared.forget
  end

  after do
    cc.mode = @old_mode
    cc::Shared.forget
  end

  # A generator of random notes: chords, overlaps, zero-length notes,
  # notes ringing past the cycle, early and late starts, notes near the
  # ends of the MIDI range (an arp's octaves drop them).
  def random_generator(seed, length = 1r)
    MB::Sound::Sequence::Clip.generate(length, seed: seed, reach: length * 3) { |_cycle, d|
      (0...d.int(0..6, :n)).flat_map { |i|
        start = Rational(d.int(-4..(length * 32).to_i + 6, :s, i), 32)
        len = d.pick([0r, 1/64r, 1/16r, 1/8r, 1/4r, 1/2r, length, length * 3 / 2], :l, i)
        note = d.pick([0, 5, 30, 60, 64, 67, 100, 120, 127], :v, i)
        notes = d.chance(0.3, :c, i) ? [note, note - 5] : [note]
        notes.select { |x| x.between?(0, 127) }.map { |x| [start, len, x, 0.7] }
      }
    }
  end

  # [method, args, kwargs] of counting transforms the fuzz plays.
  def counting_transforms
    [
      [:arp, [:random, 16], {}],
      [:arp, [:random, 8], { swing: 0.6 }],
      [:arp, [:random, [1.n4, 1.n8]], {}],
      [:arp, [:random, 12], { gate: 1.5 }],
      [:arp, [:random, 16], { octaves: 3 }],
      [:arp, [:random, 16], { octaves: 2, step: 7 }],
      [:arp, [:random, 16], { steps: [0, 12, 24, 36] }],
      [:arp, [:random, 16], { latch: true }],
      [:strum, [30.ms, :alternate], {}],
      [:strum, [20.ms, :random], { window: 10.ms }],
      [:strum, [1.n32, :alternate], { window: 1.n32 }],
    ]
  end

  # Records how many cycles were counted and how many baked.
  def tally
    counts = Hash.new(0)
    allow_any_instance_of(MB::Sound::Sequence::Clip::CycleCount).to receive(:call).and_wrap_original { |m, *args, **kw|
      m.call(*args, **kw).tap { |r| counts[r.nil? ? :baked : :counted] += 1 }
    }
    counts
  end

  it 'counts cycles exactly as baking them does (check mode) over random generators, loops, and transforms' do
    cc.mode = :check
    counts = tally
    cycles = [5, 2, 23, 40, 39]
    counting_transforms.each_with_index do |(op, args, kwargs), t|
      [[120, 1r], [97.3, 3/4r]].each_with_index do |(bpm, length), k|
        MB::Sound::Sequence.transport.bpm = bpm
        gen = random_generator(t * 10 + k, length)
        clip = gen.public_send(op, *args, **kwargs, seed: 3)
        cycles.each { |c| clip.events_for(c) }

        loop_clip = MB::Sound.seq([60, 64, 67], 62, [57, 60, 64], 65, [53, 57, 60]).n8.loop.humanize(8.ms, seed: t)
        loop_clip = loop_clip.chance(0.7) if k == 1
        looped = loop_clip.public_send(op, *args, **kwargs, seed: 4)
        cycles.each { |c| looped.events_for(c) }
      end
    end
    # (most cycles count; latch and steps: with late notes bake)
    expect(counts[:counted]).to be > 4 * counts[:baked]
  ensure
    MB::Sound::Sequence.transport.bpm = 120
  end

  describe 'checkpoints' do
    # A CycleCounters counting one per cycle, and how many cycles it ran.
    def counter(share: nil)
      runs = [0]
      c = cc.new([[7, 0]].freeze, share: share) { |_j, counters| runs[0] += 1; [[7, counters[0][1] + 1].freeze].freeze }
      [c, runs]
    end

    it 'keeps counters at every CHECKPOINT-th cycle and a few recent ones, not every cycle' do
      c, runs = counter
      expect(c.at(1000)).to eq([[7, 1000]])
      expect(runs[0]).to eq(1000)
      expect(c.kept).to be <= 1000 / cc::CHECKPOINT + cc::RECENT
      # A read anywhere walks from the nearest kept cycle
      runs[0] = 0
      expect(c.at(500)).to eq([[7, 500]])
      expect(runs[0]).to be < cc::CHECKPOINT
      expect(c.at(1003)).to eq([[7, 1003]])
      expect(c.at(1002)).to eq([[7, 1002]])
      expect(c.at(0)).to eq([[7, 0]])
      expect(c.at(-3)).to eq([[7, 0]])
    end

    it 'shares checkpoints under one key, each clip with its own seeds' do
      a, runs_a = counter(share: [:k])
      expect(a.at(200)).to eq([[7, 200]])
      expect(a.shared?).to eq(true)
      b_runs = [0]
      b = cc.new([[9, 0]].freeze, share: [:k]) { |_j, counters| b_runs[0] += 1; [[9, counters[0][1] + 1].freeze].freeze }
      expect(b.at(201)).to eq([[9, 201]])
      expect(b_runs[0]).to be < cc::CHECKPOINT
      expect(runs_a[0]).to eq(200)

      # Another key, or :bake and :check modes, share nothing
      c, runs_c = counter(share: [:other])
      c.at(200)
      expect(runs_c[0]).to eq(200)
      cc.mode = :bake
      d, runs_d = counter(share: [:k])
      d.at(200)
      expect(runs_d[0]).to eq(200)
      expect(d.shared?).to eq(false)
    end

    it 'keeps at most Shared::LIMIT keys' do
      (cc::Shared::LIMIT + 5).times { |i| counter(share: [:key, i])[0].at(20) }
      expect(cc::Shared.size).to eq(cc::Shared::LIMIT)
    end

    it 'shares between clips of the same Ruby only (seeds may differ), counting the same' do
      gen = MB::Sound::L.gen.pentatonic_bass.call
      make = ->(seed) { gen.arp(:random, 16, seed: seed) }
      counts = tally
      cc.mode = :bake
      want = make.(6).events_for(300)
      cc.mode = :count
      make.(5).events_for(300)
      walked = counts[:counted] + counts[:baked]
      expect(walked).to be >= 300
      expect(make.(6).events_for(300)).to eq(want)
      expect(counts[:counted] + counts[:baked] - walked).to be < cc::CHECKPOINT

      # Not after the library changed (Library.reload!: the same Ruby may
      # make other notes now)
      MB::Sound::Library.changed!
      walked = counts[:counted] + counts[:baked]
      make.(6).events_for(300)
      expect(counts[:counted] + counts[:baked] - walked).to be >= 300
    end

    it 'gives no key to clips whose Ruby would not rebuild them, or that read moving params' do
      gen = MB::Sound::L.gen.pentatonic_bass.call
      expect(cc.share_key(gen, :rest)).to be_a(Array)
      expect(cc.share_key(gen, nil)).to be_nil
      expect(cc.share_key(gen.swing(2.bars.lfo.at(0.5..0.6)), :rest)).to be_nil
      local = 3
      block = MB::Sound::Sequence::Clip.generate(1r, seed: 2) { |cycle, _d| [[0r, 1/8r, 60 + local + cycle % 2, 0.5]] }
      expect(cc.share_key(block, :rest)).to be_nil
    end
  end

  it 'gives a late cycle the counts of every cycle before it, counted or baked' do
    gen = MB::Sound::L.gen.pentatonic_bass.call
    make = -> { gen.arp(:random, 16, seed: 5) }
    cc.mode = :bake
    expected = [100, 99].map { |c| make.().events_for(c) }
    cc.mode = :count
    expect([100, 99].map { |c| make.().events_for(c) }).to eq(expected)
  end
end

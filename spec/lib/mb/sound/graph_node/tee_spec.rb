RSpec.describe(MB::Sound::GraphNode::Tee, aggregate_failures: true) do
  it 'can be created' do
    a, b = 123.hz.tee
    expect(a).to be_a(MB::Sound::GraphNode::Tee::Branch)
    expect(b).to be_a(MB::Sound::GraphNode::Tee::Branch)
  end

  it 'can create more than two branches' do
    branches = 123.hz.tee(5)
    expect(branches.length).to eq(5)
    expect(branches).to all(be_a(MB::Sound::GraphNode::Tee::Branch))
  end

  it 'gives the same data to two branches' do
    a, b = 157.hz.tee

    a1 = a.sample(100)
    b1 = b.sample(100)
    expect(a1).to eq(b1)

    ref = a1.dup

    b2 = b.sample(100)
    a2 = a.sample(100)
    expect(a2).to eq(b2)
    expect(ref).not_to eq(b2)
  end

  it 'shares one frozen buffer among branches read in lockstep' do
    a, b = 157.hz.tee
    a1 = a.sample(100)
    b1 = b.sample(100)
    expect(a1).to equal(b1)
    expect(a1).to be_frozen
  end

  it 'makes its CircularBuffer and readers only when it first leaves lockstep' do
    t = MB::Sound::GraphNode::Tee.new(157.hz.saw, 3)
    a, b, c = t.branches
    3.times { [a, b, c].each { |x| x.sample(64) } }
    expect(t.instance_variable_get(:@cbuf)).to be_nil
    expect([a, b, c].map(&:reader)).to all(be_a(MB::Sound::GraphNode::Tee::IdleReader))
    expect(a.length).to eq(0)

    a1 = a.sample(64).dup
    a2 = a.sample(64).dup # out of step: buffered from here
    expect(t.instance_variable_get(:@cbuf)).to be_a(MB::Sound::CircularBuffer)
    expect([a, b, c].map(&:reader)).to all(be_a(MB::Sound::CircularBuffer::Reader))
    expect(b.sample(64)).to eq(a1)
    expect(c.sample(128)).to eq(a1.concatenate(a2))
    d = t.add_branch
    expect(d.reader).to be_a(MB::Sound::CircularBuffer::Reader)
  end

  it 'destroys a branch that never left lockstep' do
    a, b = 157.hz.tee
    a.sample(10)
    b.sample(10)
    b.destroy
    expect { b.sample(10) }.to raise_error(MB::Sound::GraphNode::Tee::BranchDestroyedError)
    expect(a.sample(10).length).to eq(10)
  end

  it 'passes a frozen source buffer through as it is' do
    buf = Numo::SFloat.new(100).fill(0.5).freeze
    a, b = 0.constant.proc { buf }.tee
    expect(a.sample(100)).to equal(buf)
    expect(b.sample(100)).to equal(buf)
    expect(a.sample(100)).to equal(buf)
  end

  it 'gives each branch a copy with sharing turned off' do
    MB::Sound::GraphNode::Tee.shared = false
    a, b = 157.hz.tee
    a1 = a.sample(100)
    b1 = b.sample(100)
    expect(a1).not_to equal(b1)
    expect(a1).to eq(b1)
  ensure
    MB::Sound::GraphNode::Tee.shared = true
  end

  it 'gives the same data to many branches' do
    branches = 123.hz.tee(24)
    expect(branches.length).to eq(24)
    expect(branches.all?(MB::Sound::GraphNode::Tee::Branch)).to eq(true)

    samples = branches.map { |b| b.sample(100) }
    expect(samples.uniq(&:to_a).count).to eq(1)
  end

  it 'does not zero pad if the source returns less data at the very end' do
    source = MB::Sound::ArrayInput.new(data: [Numo::SFloat[]])
    # (5, then the 1 frame still missing, then the 3 the second read
    # lacks: a Tee asks only for what its branch lacks since
    # fix-bus-resample-1; this source gives more, then ends)
    expect(source).to receive(:sample).with(5).and_return(Numo::SFloat[1,2,3,4])
    expect(source).to receive(:sample).with(1).and_return(Numo::SFloat[5,6,7])
    expect(source).to receive(:sample).with(3).and_return(nil)
    allow(source).to receive(:tee).and_call_original

    t1, t2 = source.tee

    expect(t1.sample(5)).to eq(Numo::SFloat[1,2,3,4,5])
    expect(t2.sample(5)).to eq(Numo::SFloat[1,2,3,4,5])

    expect(t1.sample(5)).to eq(Numo::SFloat[6,7])
    expect(t2.sample(5)).to eq(Numo::SFloat[6,7])
  end

  it 'allows branches to be sampled more than once with different sample counts' do
    source = MB::Sound::ArrayInput.new(data: [Numo::SFloat[1,2,3,4,5,6,7,8,9,-10]])

    t1, t2, t3 = source.tee(3)

    expect(t1.sample(4)).to eq(Numo::SFloat[1,2,3,4])
    expect(t1.sample(3)).to eq(Numo::SFloat[5,6,7])
    expect(t2.sample(10)).to eq(Numo::SFloat[1,2,3,4,5,6,7,8,9,-10])
    expect(t3.sample(5)).to eq(Numo::SFloat[1,2,3,4,5])
    expect(t1.sample(3)).to eq(Numo::SFloat[8,9,-10])
    expect(t3.sample(5)).to eq(Numo::SFloat[6,7,8,9,-10])
  end

  it 'raises an error if one branch gets too far out of sync' do
    source = 1.constant

    t1, t2 = source.tee; line = __LINE__

    expect(t1.sample(47999)).to eq(Numo::SFloat.zeros(47999).fill(1))
    expect(t1.sample(2)).to eq(Numo::SFloat[1,1])
    # (the message names where each branch was made)
    expect { t2.sample(1) }.to raise_error(MB::Sound::GraphNode::Tee::BranchBufferOverflow, /tee_spec\.rb:#{line}\b/)
  end

  it 'keeps where each branch was made as one frozen String of library and user frames' do
    b = 1.constant.tee[0]; line = __LINE__
    trace = b.creation_trace
    expect(trace).to be_a(String).and be_frozen
    lines = trace.lines(chomp: true)
    expect(lines.grep(/tee_spec\.rb:#{line}\z/).length).to eq(1)
    # (plumbing left out; file names only: a checkout's path may hold
    # these words, as a worktree named fx-recipes-1 did)
    expect(lines.map { |l| File.basename(l) }.grep(/\Atee\.rb|ivar_preset|recipe/)).to be_empty
    expect(lines.length).to be <= 4 + 1 + 5
  end

  it 'returns nil if the source returns nil' do
    source = double(MB::Sound::GraphNode)
    allow(source).to receive(:sample_rate).and_return(48000)
    allow(source).to receive(:sample).and_return(Numo::SFloat[1,2,3], nil)

    t1, t2 = MB::Sound::GraphNode::Tee.new(source).branches

    expect(t1.sample(3)).to eq(Numo::SFloat[1,2,3])
    expect(t2.sample(3)).to eq(Numo::SFloat[1,2,3])

    expect(t1.sample(3)).to eq(nil)
    expect(t2.sample(3)).to eq(nil)
    expect(t1.sample(3)).to eq(nil)
    expect(t2.sample(3)).to eq(nil)
  end

  it 'returns nil if the source returns empty' do
    source = double(MB::Sound::GraphNode)
    allow(source).to receive(:sample_rate).and_return(48000)
    allow(source).to receive(:sample).and_return(Numo::SFloat[1,2,3], Numo::SFloat[])

    t1, t2 = MB::Sound::GraphNode::Tee.new(source).branches

    expect(t1.sample(3)).to eq(Numo::SFloat[1,2,3])
    expect(t2.sample(3)).to eq(Numo::SFloat[1,2,3])

    expect(t1.sample(3)).to eq(nil)
    expect(t2.sample(3)).to eq(nil)
    expect(t1.sample(3)).to eq(nil)
    expect(t2.sample(3)).to eq(nil)
  end

  describe '#at_rate' do
    it 'can change the source sample rate' do
      source = 100.constant
      t1, t2 = MB::Sound::GraphNode::Tee.new(source).branches

      expect(t1.at_rate(5432)).to equal(t1)

      expect(t1.sample_rate).to eq(5432)
      expect(t2.sample_rate).to eq(5432)
      expect(source.sample_rate).to eq(5432)
    end
  end

  describe '#sample_rate=' do
    it 'can change the source sample rate' do
      source = 100.constant
      t1, t2 = MB::Sound::GraphNode::Tee.new(source).branches

      t1.sample_rate = 5432

      expect(t1.sample_rate).to eq(5432)
      expect(t2.sample_rate).to eq(5432)
      expect(source.sample_rate).to eq(5432)
    end
  end

  describe '#add_branch' do
    it 'adds a new branch to an existing tee' do
      t = MB::Sound::GraphNode::Tee.new(13.constant)
      t1, t2 = t.branches

      t3 = t.add_branch

      expect(t.branches).to eq([t1, t2, t3])
    end

    it 'creates branches that function normally' do
      t = MB::Sound::GraphNode::Tee.new(13.constant, 0)
      t1 = t.add_branch

      expect(t1.sample(5)).to eq(Numo::SFloat[13,13,13,13,13])
    end
  end

  describe '::Branch' do
    describe '#destroy' do
      it 'removes a branch from the tee' do
        t = MB::Sound::GraphNode::Tee.new(5.constant)
        t1, t2 = t.branches
        t2.destroy
        expect(t.branches).to eq([t1])

        expect { t2.sample(4) }.to raise_error(MB::Sound::GraphNode::Tee::BranchDestroyedError)
      end
    end

    describe '#unread' do
      it 'is what the branch has yet to read of what others read, and nothing once it is the only one' do
        a, b = 100.hz.ramp.tee
        a.sample(10)
        expect([a.unread, b.unread]).to eq([0, 10])
        a.sample(10)
        expect(b.unread).to eq(20)
        b.sample(15)
        expect(b.unread).to eq(5)
        a.destroy
        expect(b.unread).to eq(0)

        c, d = 100.hz.ramp.tee
        c.sample(10)
        c.destroy
        expect(d.unread).to eq(0)
      end
    end

    describe '#catch_up' do
      let(:source) { MB::Sound::ArrayInput.new(data: [Numo::SFloat.new(200_000).seq]) }

      it 'skips the shared buffer a lockstep branch has not read' do
        a, b = source.tee
        a.sample(10)
        expect(b.catch_up).to eq(10)
        expect(b.catch_up).to eq(0)
        x = a.sample(10)
        y = b.sample(10)
        expect(x).to equal(y) # still in lockstep
        expect(y).to eq(Numo::SFloat.new(10).seq + 10)
      end

      it 'skips to the furthest-ahead branch while buffered, and returns to lockstep' do
        a, b, c = source.tee(3)
        3.times { a.sample(10) }
        c.sample(10)
        expect(b.catch_up).to eq(30)
        expect(c.catch_up).to eq(20)
        expect(b.catch_up).to eq(0)
        x = a.sample(10)
        expect(x).to eq(Numo::SFloat.new(10).seq + 30)
        expect(b.sample(10)).to equal(x)
        expect(c.sample(10)).to equal(x)
      end

      it 'gives the frames the leader reads next even when the caught-up branch reads first' do
        a, b = source.tee
        3.times { a.sample(10) }
        b.catch_up
        expect(b.sample(15)).to eq(Numo::SFloat.new(15).seq + 30)
        expect(a.sample(15)).to eq(Numo::SFloat.new(15).seq + 30)
      end

      it 'does not move a branch that is ahead' do
        a, b = source.tee
        3.times { a.sample(10) }
        b.sample(10)
        expect(a.catch_up).to eq(0)
        expect(a.sample(10)).to eq(Numo::SFloat.new(10).seq + 30)
      end

      it 'recovers a branch that overflowed, at the leader' do
        a, b = source.tee
        100.times { a.sample(800) }
        expect { b.sample(10) }.to raise_error(MB::Sound::GraphNode::Tee::BranchBufferOverflow)
        expect(b.catch_up).to be_nil
        expect(b.sample(800)).to eq(Numo::SFloat.new(800).seq + 80000)
        x = a.sample(800)
        expect(x).to eq(Numo::SFloat.new(800).seq + 80000)
        expect(b.sample(800)).to equal(a.sample(800)) # lockstep again
      end

      it 'raises for a destroyed branch' do
        _a, b = source.tee
        b.destroy
        expect { b.catch_up }.to raise_error(MB::Sound::GraphNode::Tee::BranchDestroyedError)
      end
    end
  end

  describe 'shared buffers' do
    let(:source) { MB::Sound::ArrayInput.new(data: [Numo::SFloat.new(4000).seq]) }

    it 'raises when a node writes to a shared buffer' do
      a, _b = source.tee
      writer = a.proc { |buf| buf[0] = 5; buf }
      expect { writer.sample(100) }.to raise_error(/frozen/)
    end

    it 'raises at the next buffer when in-place arithmetic changes a shared buffer', :check_shared do
      a, b = source.tee
      doubler = a.proc { |buf| buf.inplace * 2 }
      line = __LINE__ - 2
      doubler.sample(100)
      b.sample(100)
      expect { doubler.sample(100) }.to raise_error(MB::Sound::GraphNode::Tee::SharedBufferModified, /modified the buffer shared.*tee_spec\.rb:#{line}\b/m)
    end

    it 'warns and copies for each branch from then on with :warn' do
      MB::Sound::GraphNode::Tee.shared_check = :warn
      a, b = source.tee
      doubler = a.proc { |buf| buf.inplace * 2 }
      doubler.sample(100)
      b.sample(100)
      expect { doubler.sample(100) }.to output(/Copying the buffer for each branch/).to_stderr
      expect(b.sample(100)).to eq(Numo::SFloat.new(100).seq + 100) # not doubled by the other branch
    ensure
      MB::Sound::GraphNode::Tee.shared_check = nil
    end

    it 'passes a well-behaved graph with checks on', :check_shared do
      a, b, c = source.tee(3)
      sum = (a * 2 + b.softclip + c.abs.filter(:lowpass, cutoff: 1000)).delay(0.001)
      expect { 20.times { sum.sample(100) } }.not_to raise_error
    end

    it 'falls back to copies when branches read out of step, and shares again once caught up' do
      a, b = source.tee
      a1 = a.sample(10).dup
      a2 = a.sample(10).dup # b hasn't read yet: buffered
      expect(b.sample(10)).to eq(a1)
      expect(b.sample(10)).to eq(a2)
      x = a.sample(10)
      y = b.sample(10)
      expect(x).to equal(y)
      expect(x).to eq(Numo::SFloat.new(10).seq + 20)
    end
  end

  # (a branch inside `.oversample` of a node also read outside it; its
  # resampler reads ahead for its filter)
  describe 'a branch at another rate than its source' do
    # A slow ramp, so a value says where a branch is: 1 is 1000 frames.
    def ramp
      n = 0
      MB::Sound::GraphNode::ProcNode.new(0.constant, sample_rate: 48000) { |buf| (Numo::SFloat.new(buf.length).seq + n).tap { n += buf.length } / 1000 }
    end

    def at_96k(tee, branch)
      described_class.pin_rates([branch]) { branch.sample_rate = 96_000 }
      branch
    end

    # Where +branch+ is, in frames of the source, over its next 64.
    def place(branch)
      (branch.sample(128)[64..].mean * 1000).round
    end

    # As Session::Strip#catch_up_graph skips the frames of a buffer before a
    # graph's start.  Counted as given to the resampler, they put the next
    # new branch behind by as many (or raised, with no resampler made yet).
    [[0, 'before its resampler is made'], [4, 'once it has one']].each do |blocks, label|
      it "leaves a new branch at its rate where it is after skipping frames #{label}" do
        tee = described_class.new(ramp, 2)
        outside, inside = tee.branches
        at_96k(tee, inside)
        blocks.times do
          outside.sample(256)
          inside.sample(512)
        end
        outside.sample(256)
        inside.internal_raw_sample(100)
        inside.sample(312)
        4.times do
          outside.sample(256)
          inside.sample(512)
        end
        expect(inside.lag).to be_between(100, 300)

        added = at_96k(tee, tee.add_branch)
        outside.sample(256)
        expect(place(added)).to be_within(1).of(place(inside))
      end
    end
  end

  # A reader with sizes of its own makes the Tee sample its source again
  # inside a block, into the buffer the other reader was given and may still
  # hold: `x + x.oversample(2)` read parts of the next piece.
  describe 'a sound read at two sizes' do
    source = -> { (220.hz.saw * 0.5).lp4(900) }
    {
      'with_buffer' => ->(a, b) { a * b.with_buffer(200) },
      'with_buffer behind a gain' => ->(a, b) { a + (b * 0.5).with_buffer(200) },
      'with_buffer, a filter in between' => ->(a, b) { 110.hz.saw.lp4(a * 300 + 900) * b.with_buffer(200) },
      'until, cut inside a block' => ->(a, b) { a.until(0.0201) + b * 0.5 },
      'oversample' => ->(a, b) { a + b.oversample(2) },
      'oversample, a filter in between' => ->(a, b) { 110.hz.saw.lp4(a * 300 + 900) + b.oversample(4) },
      'resample' => ->(a, b) { a + b.resample(96000).resample(48000) },
    }.each do |name, graph|
      it "gives each reader what a sound of its own would (#{name})" do
        old = MB::Sound::Plan.enabled
        [false, true].each do |planned|
          MB::Sound::Plan.enabled = planned
          [128, 333].each do |size|
            shared, separate = [true, false].map { |one|
              a = source.()
              # (a second branch keeps the separate one at its own rate too)
              b = one ? a : source.().tee(2)[0]
              g = graph.(a, b)
              MB::Sound::Plan.install(g)
              Array.new(12) { g.sample(size).to_a }
            }
            expect(shared == separate).to eq(true), "blocks of #{size}, plans #{planned}"
          end
        end
      ensure
        MB::Sound::Plan.enabled = old
      end
    end
  end
end

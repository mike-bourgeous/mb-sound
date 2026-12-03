RSpec.describe('MB::Sound::Sequence::Chop (drummer chops)', :aggregate_failures) do
  let(:t) { MB::Sound::Tie }
  let(:r) { MB::Sound::Rest }
  let(:drummer) {
    MB::Sound.grid(16, kick: 'X.....x...X..x..', snare: '....X..3.2..X..3', hat: 'x.x.x.x.x.x.x.x.')
  }
  let(:beat) { drummer.to_clip }

  # [note, step] pairs of +clip+'s events
  def hits(clip)
    clip.events.map { |e| [e.value, e.start * 16] }.sort
  end

  it 'plays source steps in the order given, keeping each hit\'s velocity and place' do
    c = beat.chop(4, 0, 0, 7)
    expect(c).to be_a(MB::Sound::Sequence::Clip)
    expect(c.length).to eq(1/4r)
    expect(hits(c)).to eq([[36, 1], [36, 2], [38, 0], [38, 3], [42, 0], [42, 1], [42, 2]])
    ghost = c.events.find { |e| e.value == 38 && e.start == 3/16r }
    expect(ghost.velocity).to be_within(1e-9).of(MB::Sound::Sequence::Grid::DIGIT_VELOCITY.(3))
    expect(c.values).to match_array(beat.values)
    # Steps past the end wrap, like slice indices
    expect(hits(beat.chop(16, 20))).to eq(hits(beat.chop(0, 4)))
  end

  it 'holds the last hits through ties and leaves rests silent' do
    c = beat.chop(0, t, t, r, 4, nil)
    kick = c.events.find { |e| e.value == 36 }
    expect(kick.length).to eq(3/16r)
    expect(c.events.map { |e| e.start }.uniq).to eq([0r, 1/4r])
    # A tie after a rest holds nothing
    expect(beat.chop(r, t, 0).events.map(&:start).uniq).to eq([1/8r])
  end

  it 'marks every hit with its pitch by default, so sampler kits pitch it and transpose moves the marks' do
    c = beat.chop(4, [4, 2], [4, 7.st])
    snares = c.events.select { |e| e.value == 38 }
    expect(snares.map(&:pitch)).to eq([0.0, 2.0, 7.0])
    expect(beat.chop(0).events.map(&:pitch).uniq).to eq([0.0])
    # (the hats of a pitched step are pitched with it, as in a slice)
    expect(c.events.select { |e| e.value == 42 }.map(&:pitch)).to eq([0.0, 2.0, 7.0])
    up = c.transpose(3)
    expect(up.events.map(&:value)).to eq(c.events.map(&:value))
    expect(up.events.select { |e| e.value == 38 }.map(&:pitch)).to eq([3.0, 5.0, 10.0])
  end

  it 'plays pitched steps as louder hits or as toms where pitch marks would be ignored' do
    climb = beat.chop(4, [4, 2], [4, 4], [4, 7], 0, pitch: :velocity)
    snares = climb.events.select { |e| e.value == 38 }
    expect(snares.map(&:velocity)).to eq([-7, -5, -3, 0].map { |st| 2.0**(st / 12.0) })
    expect(snares.map(&:pitch).uniq).to eq([nil])
    # (the whole step climbs, its hat too, as a slice would); steps the
    # chop doesn't pitch keep their velocities
    expect(climb.events.select { |e| e.value == 42 }.map(&:velocity).first(4)).to eq([-7, -5, -3, 0].map { |st| 0.75 * 2.0**(st / 12.0) })
    expect(climb.events.select { |e| e.start == 1/4r }.map(&:velocity)).to eq(beat.chop(0).events.map(&:velocity))
    expect(beat.chop([7, 12], pitch: :velocity).events.map(&:velocity)).to eq(beat.chop(7).events.map(&:velocity))
    toms = beat.chop(4, [4, 2], [4, 4], [4, 5], [4, 7], [0, 7], pitch: :toms)
    expect(toms.events.select { |e| e.value != 42 }.map(&:value)).to eq([38, 45, 47, 48, 50, 36])
    expect(toms.values).to include(45, 47, 48, 50)
    expect(beat.chop([4, 5], pitch: false).events.map(&:pitch).uniq).to eq([nil])
  end

  it 'marks a reversed step\'s hits by default, or swells it into the next, skips it, or plays it forwards' do
    marked = beat.chop([4, 0, rev: true], 0)
    expect(marked.events.select { |e| e.start == 0 }.map(&:reverse).uniq).to eq([true])
    expect(marked.events.reject { |e| e.start == 0 }.map(&:reverse).uniq).to eq([nil])
    expect(marked.events.map { |e| [e.value, e.start, e.velocity] }).to eq(beat.chop(4, 0).events.map { |e| [e.value, e.start, e.velocity] })
    swell = beat.chop([4, 0, rev: true], 0, reverse: :swell)
    s = swell.events.select { |e| e.value == 38 }
    expect(s.map(&:start)).to eq([0r, 1/48r, 1/24r])
    expect(s.map(&:velocity)).to eq([0.25, 0.45, 0.7].map { |g| (1.0 * g).clamp(0, 1) })
    expect(s.map(&:accented).uniq).to eq([nil])
    expect(beat.chop([4, 0, rev: true], 0, reverse: :skip).events.map(&:start).uniq).to eq([1/16r])
    expect(hits(beat.chop([4, 0, rev: true], reverse: :hit))).to eq(hits(beat.chop(4)))
  end

  it 'chops every row of a grid alike, keeping the rows, and through the console\'s chop' do
    k = drummer.chop(4, 0, t, 7)
    expect(k).to be_a(MB::Sound::Sequence::Kit)
    expect(k.rows.keys).to eq(%i[kick snare hat])
    expect(hits(k.to_clip)).to eq(hits(beat.chop(4, 0, t, 7)))
    expect(hits(MB::Sound.chop(drummer, 4, 0).to_clip)).to eq(hits(beat.chop(4, 0)))
    expect(hits(MB::Sound.chop(beat, [4, 3], pitch: :toms))).to eq([[42, 0], [47, 0]])
    expect(MB::Sound.tr909(k.loop)).to be_a(MB::Sound::GraphNode)
  end

  it 'reads the same Array steps as slice chops, rev: included' do
    brk = MB::Sound::Sample[Numo::SFloat.new(3200).rand(-0.5, 0.5), sample_rate: 48000].slices(8)
    expect(brk.chop([3, 0, rev: true]).events.map(&:value)).to eq(brk.chop(brk[3].rev).events.map(&:value))
    steps = [0, t, 2, [5, 3], r, [1, 0, rev: true], [6, -2, vel: 0.5], nil, 4]
    expect(brk.chop_events(steps).map(&:to_h)).to eq(brk.chop(*steps).events.map(&:to_h))
  end

  it 'explains mistakes' do
    expect { beat.chop([4, 2, revers: true]) }.to raise_error(ArgumentError, /did you mean :reverse/)
    expect { beat.chop([4]) }.to raise_error(ArgumentError, /\[slice, semitones\]/)
    expect { beat.chop(:k) }.to raise_error(ArgumentError, /step numbers/)
    expect { beat.chop(0, reverse: :back) }.to raise_error(ArgumentError, /reverse: is :mark, :swell/)
    expect { beat.chop(0, pitch: :bend) }.to raise_error(ArgumentError, /pitch: is :mark/)
    expect { beat.chop(0, per: 3/40r) }.to raise_error(ArgumentError, /whole number/)
    brk = MB::Sound::Sample[Numo::SFloat.zeros(800), sample_rate: 48000].slices(4)
    expect { MB::Sound.chop(brk, 0, pitch: :toms) }.to raise_error(ArgumentError, /for drummer chops/)
    expect { MB::Sound.chop(42, 0) }.to raise_error(ArgumentError, /slices .* or a drummer/)
  end
end

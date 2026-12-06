# Clip#to_grid and Kit#to_grid (drum-grid-1): played drum notes written
# back as one grid per bar, rows by drum map, velocities as digits, swing
# found and printed, early/late nudge marks, finer steps suggested; the
# text is Ruby that builds the kit it describes.
require_relative '../../../../support/midi_writer'

RSpec.describe(MB::Sound::Sequence::DrumGrid) do
  let(:s) { MB::Sound }
  let(:dm) { MB::Sound::Sequence::DrumMap }
  let(:unit) { MB::Sound::Sequence::Grid::NUDGE }
  let(:ev) { MB::Sound::Sequence::Event }

  # [start, note, velocity] of a kit's or clip's notes in cycle 0
  def notes(x)
    clip = x.is_a?(MB::Sound::Sequence::Kit) ? x.to_clip : x
    (clip.looping? ? clip.events_for(0) : clip.events).map { |e| [e.start, e.value, e.velocity.round(6)] }.sort
  end

  # A performed clip (as a capture records it) of [start in 16ths, note, MIDI velocity]
  def played(hits, length: 1r, loop: true)
    events = hits.map { |t, n, v| ev.new(start: Rational(t) / 16, length: 1/32r, value: n, velocity: v / 127.0) }
    MB::Sound::Sequence::Clip.new(events, length: length, loop: loop, performed: true)
  end

  # The kit the text builds when run as Ruby (as pasted in the console)
  def run(text)
    MB::Sound.instance_eval(text)
  end

  it 'writes one grid per bar in seq(...), rows by GM name, velocities as digits' do
    beat = s.seq(
      s.grid(16, kick: 'X.....x...x.....', snare: '....x.......x..5', hat: 'x.x.x.x.x.x.x.x?'),
      s.grid(16, kick: 'x...x...x...x...', snare: '....f.......F...', hat: 'x.x.x.x.x.x.xxxx'),
    ).loop
    g = beat.to_grid
    expect(g.bars.length).to eq(2)
    expect(g.text).to eq(<<~RUBY.chomp)
      seq(
        grid(16,
          kick:       'X.....x...x.....',
          snare:      '....x.......x..5',
          closed_hat: 'x.x.x.x.x.x.x.x?',
        ),
        grid(16,
          kick:       'x...x...x...x...',
          snare:      '....f.......F...',
          closed_hat: 'x.x.x.x.x.x.xxxx',
        ),
      ).loop
    RUBY
    expect(g.swing).to be_nil
    expect(notes(run(g.text))).to eq(notes(beat))
    expect(notes(g.kit)).to eq(notes(beat))
    expect(g.kit.to_ruby).to start_with('seq(grid(16, kick: "X.....x...x.....", snare:')
    expect(g.inspect).to eq('#<MB::Sound::Sequence::DrumGrid 2 bars of 1/16 steps, 3 rows, map :gm>')

    one = s.grid(16, kick: 'x...x...x...x...').to_grid
    expect(one.text).to eq("grid(16,\n  kick: 'x...x...x...x...',\n)")
  end

  it 'reads MIDI velocities as the nearest digit' do
    g = played([[0, 36, 127], [4, 36, 42], [8, 36, 90], [12, 36, 20]]).to_grid
    digits = [127, 42, 90, 20].map { |v| MB::Sound::Sequence::Grid::DIGIT_OF.(v / 127.0) }
    expect(digits).to eq([9, 1, 5, 1])
    expect(g.bars[0][:kick]).to eq('X...1...5...1...')
  end

  describe 'swing' do
    it 'finds a swing, prints it, and reads the notes against the swung grid' do
      beat = s.grid(16, kick: 'x...x...x...x...', hat: 'xxxxxxxxxxxxxxxx', snare: '....x..x....x.x.').swing(0.62).loop
      g = beat.to_grid
      expect(g.swing).to eq(0.62)
      expect(g.text).to end_with(').swing(0.62).loop').or end_with("\n).swing(0.62).loop")
      expect(g.bars[0][:closed_hat]).to eq('x' * 16)
      expect(notes(run(g.text))).to eq(notes(beat))
    end

    it 'reads a played, swung, loose beat: the swing, then marks for what is left' do
      rng = Random.new(5)
      warp = ->(t) { MB::Sound::Sequence::Feel.swing_warp(Rational(t), 57/100r, 1r) }
      hits = (0...32).flat_map { |i|
        jitter = Rational((rng.rand * 0.08 - 0.04).round(3)) # (up to 0.04 of a step, ~3.4 ms at 174 BPM)
        list = [[warp.(i) + jitter, 42, 60 + rng.rand(30)]]
        list << [warp.(i) + jitter, 36, 120] if [0, 10, 16, 26].include?(i)
        list << [warp.(i) + jitter, 38, 127] if i % 8 == 4
        list
      }
      clip = played(hits, length: 2r)
      g = clip.to_grid
      expect(g.swing).to eq(0.57)
      expect(g.bars.length).to eq(2)
      expect(g.bars.map { |b| b[:kick].delete('<> ') }).to eq(['8.........8.....'] * 2)
      got = notes(run(g.text)).sort_by { |t, n, _| [n, t] }
      want = notes(clip).sort_by { |t, n, _| [n, t] }
      expect(got.map { |_, n, _| n }).to eq(want.map { |_, n, _| n })
      got.zip(want).each { |(a, *), (b, *)| expect((a - b).abs * 16).to be <= 0.08 }
    end

    it 'keeps straight beats straight and swings other step sizes with their grid' do
      expect(s.grid(16, hat: 'x.x.x.xxx.x.xxx.').to_grid.swing).to be_nil
      g = s.grid(32, hat: 'x' * 32).swing(0.6, 32).loop.to_grid(32)
      expect(g.swing).to eq(0.6)
      expect(g.text).to end_with('.swing(0.6, 32).loop')
      expect(notes(run(g.text))).to eq(notes(s.grid(32, hat: 'x' * 32).swing(0.6, 32).loop))
    end

    it 'takes a swing given or none, marking the offbeats instead' do
      beat = s.grid(16, hat: 'x' * 16).swing(0.6).loop
      expect(beat.to_grid(swing: 0.6).bars[0][:closed_hat]).to eq('x' * 16)
      plain = beat.to_grid(swing: nil)
      expect(plain.swing).to be_nil
      expect(plain.bars[0][:closed_hat]).to eq('x>>x' * 8) # 0.6 swings each offbeat 0.2 of a step: two marks
    end
  end

  describe 'nudge marks' do
    let(:hits) { [[0, 36, 100], [4 + 1/8r, 38, 100], [8 - 2/8r, 36, 100], [12 + 1/40r, 38, 100], [6, 42, 100]] }

    it 'marks hits early or late by the nearest number of marks, lined up across rows with spaces' do
      g = played(hits).to_grid
      expect(g.bars[0]).to eq(
        kick: '6... ....<<6.......',
        snare: '....>6...  ....6...',
        closed_hat: '.... ..6.  ........',
      )
      expect(played(hits).to_grid(nudges: false).bars[0][:kick]).to eq('6.......6.......')
    end

    it 'plays the nudged notes back within half a mark of where they were played' do
      clip = played(hits)
      got = notes(run(clip.to_grid.text))
      want = notes(clip)
      expect(got.map { |_, n, _| n }.sort).to eq(want.map { |_, n, _| n }.sort)
      got.sort_by { |t, n, _| [n, t] }.zip(want.sort_by { |t, n, _| [n, t] }).each do |(a, *), (b, *)|
        expect((a - b).abs).to be <= unit / 2 / 16
      end
    end

    it 'puts a loop\'s last hit played early of the next downbeat on the first step, marked early' do
      g = played([[16 - 1/8r, 36, 127], [8, 38, 127]]).to_grid
      expect(g.bars[0][:kick]).to eq('<X...............')
      expect(run(g.text)[:kick].edges(0r, 2r).select { |_, t| t == :on }.map(&:first)).to eq([0r, 1r - unit / 16, 2r - unit / 16])
    end
  end

  describe 'drum maps' do
    let(:dir) {
      d = File.dirname(tmp_path('maps/x'))
      FileUtils.mkdir_p(d)
      File.write(File.join(d, 'studio.rb'), "{ drums: { kick: [48, 36], snare: [50, 52], closed_hat: 54, open_hat: 58 }, labels: { 36 => 'kick, tight' } }\n")
      dm.only = [d]
      d
    }

    it 'names rows by the map, numbers notes it lacks, prints labels, and plays back the same notes' do
      dir
      clip = played([[0, 48, 127], [2, 36, 90], [4, 50, 127], [6, 54, 64], [12, 52, 127], [14, 61, 50]])
      g = clip.to_grid(16, map: :studio)
      expect(g.text).to eq(<<~RUBY.chomp)
        grid(16, map: :studio,
          kick:       'X...............',
          kick2:      '..5.............',  # kick, tight
          snare:      '....X...........',
          snare2:     '............X...',
          closed_hat: '......2.........',
          61 =>       '..............1.',  # note 61: not on the :studio map
        ).loop
      RUBY
      kit = run(g.text)
      expect(notes(kit).map { |t, n, _| [t, n] }).to eq(notes(clip).map { |t, n, _| [t, n] })
      expect(kit.to_grid(16, map: :studio).text).to eq(g.text)
      expect(g.kit.to_ruby).to include('map: :studio')
    end

    it 'names a MIDI file kit by the map (midi_kit map:) and writes it as grids' do
      dir
      path = tmp_path('beat.mid')
      MidiWriter.write(path, ppqn: 96, tempos: [[0, 174]], tracks: [{ name: 'Drums', channel: 9, notes: [
        [0, 12, 48, 120], [24, 36, 54, 70], [48, 60, 50, 127], [72, 84, 54, 70], [168, 180, 48, 110], [264, 276, 36, 90], [336, 348, 50, 127],
      ] }])
      kit = s.midi_kit(path, map: :studio)
      expect(kit.rows.keys).to eq([:kick, :closed_hat, :snare, :kick2])
      g = kit.to_grid(16, map: :studio)
      expect(g.bars.length).to eq(1)
      d = ->(v) { MB::Sound::Sequence::Grid::DIGIT_OF.(v / 127.0) }
      expect(g.bars[0][:kick]).to eq("#{d.(120)}......#{d.(110)}........")
      expect(g.bars[0][:kick2]).to eq("...........#{d.(90)}....")
      expect(s.midi_kit(path).to_grid.bars[0].keys).to eq([:kick, :high_mid_tom, :high_tom, :tambourine]) # (GM names: the wrong drums)
    end
  end

  it 'suggests a finer step when many hits fall between steps' do
    trip = played((0...12).map { |i| [i * 4/3r, 42, 100] })
    g = trip.to_grid
    expect(g.suggestion).to eq(24)
    expect(g.text).to start_with("# 8 of 12 hits fall between 1/16 steps; to_grid(24) puts more of them on steps\n")
    expect(trip.to_grid(24).suggestion).to be_nil
    expect(trip.to_grid(24).bars[0][:closed_hat]).to eq('6.' * 12)
  end

  it 'keeps the louder of two hits of one drum on one step, and says so' do
    g = played([[0, 36, 60], [1/8r, 36, 120], [8, 38, 100]]).to_grid
    expect(g.merged).to eq(1)
    expect(g.text).to start_with("# 1 hit on a step another hit of the same drum had (the louder kept)\n")
    expect(g.bars[0][:kick]).to start_with(">#{MB::Sound::Sequence::Grid::DIGIT_OF.(120 / 127.0)}.") # (the louder one, nudged)
  end

  it 'adds a bar for a one-shot clip\'s last hit played late past its end' do
    g = played([[0, 36, 100], [16 - 1/16r, 36, 100]], length: 15/16r, loop: false).to_grid
    expect(g.bars.length).to eq(2)
    expect(g.text).not_to include('.loop')
  end

  it 'counts steps in the bar it is given, ending a loop at its length' do
    clip = played([[0, 36, 127], [4, 38, 127], [8, 38, 127], [12, 36, 127]], length: 1r)
    g = described_class.new(clip.events_for(0), length: 1r, loop: true, bar: 3/4r)
    expect(g.bars).to eq([{ kick: 'X...........', snare: '....X...X...' }, { kick: 'X...', snare: '....' }])
    expect(run(g.text)[:kick].length).to eq(1r)
    expect(notes(run(g.text))).to eq(notes(clip).map { |t, n, _| [t, n, 1.0] })
  end

  it 'writes an empty grid for a clip without drum notes' do
    g = MB::Sound::Sequence::Clip.new([], length: 1r).to_grid
    expect(g.text).to eq("# (no drum notes)\ngrid(16, kick: '................')")
    expect(run(g.text)[:kick].events).to eq([])
  end
end

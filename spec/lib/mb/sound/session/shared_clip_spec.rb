# Tracks that play one clip's notes (`$l = clip.notes.env(...)` in two of
# them): the clip stays on the timeline whatever starts beside it.  Each start
# used to place the clip's position where its source had been read to, which is
# a buffer past the timeline once another track has played this one, so every
# note came a buffer late from then on (17 ms at 800 frames), and the note on
# the start struck twice.
RSpec.describe('a clip that several tracks play', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after do
    @sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  clips = {
    'loop' => ->(c) { c.loop },
    'swung loop' => ->(c) { c.swing(0.6).loop },
    'humanized loop' => ->(c) { c.humanize(0.01, seed: 3).loop },
    'clocked loop' => ->(c) { c.loop.clocked(clock(:shared_clip, 97.bpm)) },
  }

  # What others do ([seconds, code]) beside track a, which plays the clip.
  beside = {
    'starts at a bar' => [[0.7, -> { bg :b, $shared_clip * 0 }]],
    'starts now' => [[0.7, -> { bg :b, $shared_clip * 0, at: :now }]],
    'starts now with .oversample' => [[0.7, -> { bg :b, ($shared_clip * 0).oversample(2), at: :now }]],
    'is muted and back' => [[0, -> { bg :b, $shared_clip * 0, at: :now }], [0.7, -> { mute :b, fade: 0 }], [1.9, -> { unmute :b, fade: 0 }], [2.33, -> { mute :b }], [2.71, -> { unmute :b }]],
    'is run again' => [[0, -> { bg :b, $shared_clip * 0, at: :now }], [0.7, -> { bg :b, $shared_clip * 0 }], [2.3, -> { bg :b, $shared_clip * 0, at: :now }]],
    'is stopped and resumed' => [[0, -> { bg :b, $shared_clip * 0, at: :now }], [0.7, -> { stop :b, fade: 0 }], [2.33, -> { resume :b, on: :now, fade: 0 }]],
  }

  # Track a's samples (the only audible one) with +acts+.
  # With +first+, what the acts start comes before track a.
  def play(clip, acts, size, seconds: 3.5, first: false)
    MB::Sound.rewind
    MB::Sound.bpm(120)
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    @sessions << s
    run = ->(code) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&code) } }
    run.(-> {
      notes = instance_exec(MB::Sound.events(*(0...4).map { |i| [i * 1/8r, i == 3 ? 1/8r : 1/16r, 60 + i, 1.0] }, length: 1/2r), &clip).notes
      $shared_clip = notes.env(0.002, 0.05, 0.4, 0.01) * (notes.number / 100)
    })
    start = [0, -> { bg :a, $shared_clip * 1, at: :now }]
    acts = (first ? [acts[0], start, *acts.drop(1)] : [start, *acts]).sort_by.with_index { |(t, _), i| [t, i] }
    out = []
    (seconds * 48_000 / size).ceil.times do |i|
      run.(acts.shift[1]) while acts[0] && acts[0][0] * 48_000 <= i * size
      out << s.process_buffer(size)[0].dup
    end
    Numo::SFloat.concatenate(out)
  end

  clips.each do |kind, clip|
    beside.each do |what, acts|
      it "plays a #{kind} on in time when another track #{what}", **(kind.start_with?('swung', 'human') ? { slow: true } : {}) do
        [256, 367].each do |size|
          [[], [[1.4, -> { seek 1 }]], [[1.4, -> { bpm 97 }]]].each do |moves|
            next if !moves.empty? && what.include?('oversample') # (below)

            alone = play(clip, moves, size)
            expect(alone.abs.max).to be > 0.3
            expect((play(clip, acts + moves, size) - alone).abs.max).to be < 1e-4, "size #{size}, #{moves.length} moves"
          end
        end
      end
    end
  end

  # (the track that reads the clip first each buffer finds nothing read past the
  # start, as if it were alone)
  it "keeps another track's held note when the one started before it is unmuted or resumes" do
    pad = ->(c) { MB::Sound.events([0r, 1r, 60, 1.0], [1r, 1r, 64, 1.0], length: 2r).loop }
    first = [[0, -> { bg :b, $shared_clip * 0, at: :now }]]
    alone = play(pad, [], 256)
    [[[0.7, -> { mute :b, fade: 0 }], [1, -> { unmute :b, fade: 0 }]], [[0.7, -> { stop :b, fade: 0 }], [1, -> { resume :b, on: :now, fade: 0 }]]].each do |acts|
      got = play(pad, first + acts, 256, first: true)
      expect((got - alone).abs.max).to be < 1e-4
    end
  end

  # Tracks a (left) and b (right) of synths on $n, with +acts+.
  def synths(notes, acts, size: 800, seconds: 6, b: true, options: {})
    MB::Sound.rewind
    MB::Sound.bpm(120)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    @sessions << s
    run = ->(code) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&code) } }
    n = run.(notes)
    line = ->(side) { n.synth(voices: 4, seed: 4) { |v| v.number * v.gate * 0.005 }.pan(side) }
    run.(-> { track :a, line.(-1); bg :a, in: 1.beat })
    run.(-> { track :b, line.(1), **options; bg :b, in: 1.beat }) if b
    acts = acts.dup
    out = (seconds * 48_000 / size).to_i.times.map { |i|
      run.(acts.shift[1]) while acts[0] && acts[0][0] * 48_000 <= i * size
      s.process_buffer(size).map(&:dup)
    }
    out.transpose.map { |x| Numo::SFloat.concatenate(x) }
  end

  # (undo has the notes in progress sound in the track it brings back; the clip
  # sent them to the other one as well, and nothing ended the second)
  loops = {
    'a loop' => -> { bpm 123; seq(60, 64, 67, 71).n8.loop.notes },
    'a pad' => -> { bpm 123; events([0r, 3/2r, 48, 1.0], [3/2r, 1/2r, 50, 1.0], length: 2r).loop.notes }
  }
  loops.each do |kind, notes|
    it "leaves no note of #{kind} on when an undo brings a track back in the middle of a block" do
      alone, = synths(notes, [], b: false, seconds: 7)
      acts = [[-> { stop :b }, -> { undo }], [-> { stop :b, at: :now }, -> { undo at: :now }], [-> { mute :b }, -> { undo at: :now }]]
      acts.each do |away, back|
        a, b = synths(notes, [[2.6, away], [4.1, back]], seconds: 7)
        expect((a - alone).abs.max).to be < 1e-5
        next if kind == 'a pad' && back == acts[2][1] # (a note that began in a mute waits for the next)
        expect(b[-24_000..].abs.max).to be > 0.1
        expect((b[-24_000..] - a[-24_000..]).abs.max).to be < 1e-5
      end
    end
  end

  # (it began in the rest)
  it 'has a note in progress sound at once in the track an undo brings back' do
    a, b = synths(loops['a pad'], [[3.6, -> { stop :b, at: :now }], [4.5, -> { undo at: :now }]])
    expect(a[(4.6 * 48_000).to_i]).to be > 0.1
    expect(b[(4.6 * 48_000).to_i]).to eq(a[(4.6 * 48_000).to_i])
  end

  it 'keeps both in place through rests when one is nudged or leads' do
    notes = -> { events([0r, 1/8r, 60, 1.0], [1/4r, 1/8r, 64, 1.0], length: 1/2r).loop.notes }
    alone, = synths(notes, [], b: false)
    [[{ nudge: 0.02.seconds }, 960], [{ lead: 0.03.seconds }, -1440]].each do |options, late|
      %i[a b].each do |who|
        a, b = synths(notes, [[1.6, -> { mute who }], [2.1, -> { unmute who }], [2.6, -> { mute who }], [3.1, -> { unmute who }]], options: options)
        at = (4 * 48_000)...(5.5 * 48_000).to_i
        moved = b[(at.begin + late)...(at.end + late)]
        # (a sample's rounding at the edges of the notes)
        expect((a[at] - alone[at]).abs.gt(1e-3).count).to be < 20, "#{options}, #{who} rests: a moved"
        expect((moved - alone[at]).abs.gt(1e-3).count).to be < 20, "#{options}, #{who} rests: b moved"
      end
    end
  end

  # (a clip's source has one distance from the timeline, and each synth its own:
  # it used to come from how far apart the tracks' readers happened to be)
  { 'nudge: 20.ms' => 0.02, 'nudge: -20.ms' => -0.02, 'lead: 50.ms' => -0.05 }.each do |option, late|
    it "plays a synth track with #{option} beside another that shares its notes" do
      [%i[a b], %i[b a]].each do |order|
        MB::Sound.rewind
        MB::Sound.bpm(120)
        s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true, master_gain: 1)
        @sessions << s
        run = ->(code) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&code) } }
        key, value = option.split(': ')
        value = value.to_i.ms
        run.(-> {
          n = MB::Sound.events([0r, 1/8r, 60, 1.0], [1/4r, 1/8r, 64, 1.0], length: 1/2r).loop.notes
          order.each { |name| track(name, n.synth(voices: 2, seed: 1) { |v| v.gate * 0.5 }.pan(name == :a ? -1 : 1), **(name == :a ? { key.to_sym => value } : {})) }
          order.each { |name| bg name, in: 1.beat }
        })
        l, r = 600.times.map { s.process_buffer(256).map(&:dup) }.transpose.map { |x| Numo::SFloat.concatenate(x) }
        starts = [l, r].map { |x| (((x[0...-1] <= 0.25) & (x[1..] > 0.25)).where + 1).to_a.map { |i| i / 48_000.0 }.select { |at| at > 1.6 }.first(3) }
        expect(starts[1].length).to eq(3)
        starts[0].zip(starts[1]).each { |a, b| expect(a - b).to be_within(0.0001).of(late) }
      end
    end
  end

  # (what a resampler has read ahead can't be taken back: 3 ms)
  it 'is back in time after the first note when a seek lands beside a track with .oversample' do
    moves = [[1.4, -> { seek 1 }]]
    alone = play(clips['loop'], moves, 800)
    got = play(clips['loop'], beside['starts now with .oversample'] + moves, 800)
    late = (got - alone).abs.gt(1e-4).where
    seek = (1.4 * 48_000 / 800).ceil * 800
    expect(late.min).to be >= seek
    expect(late.max).to be < seek + 6000 # (the first note)
    expect(got[(seek + 400)...(seek + 2400)].abs.max).to be > 0.2 # (which plays)
  end

  # A track whose patch block plays them beside notes of its own (`$n.synth` in
  # `{ |c| ... }`): its line typed again is a carrying rebuild (Session::Carry),
  # and both graphs read one source.
  describe 'in a patch block' do
    voices = 'synth(voices: 6, spares: 0) { |v| v.number * v.gate }'
    line = ->(name, notes) { "track(:#{name}, seq(R).n1.loop) { |c| (#{notes}.#{voices}).pan(#{name == :x ? -1 : 1}) }" }
    sources = {
      'a clip' => 'seq(C4, E4, G4, B4).n8.loop.notes', 'an arpeggio' => 'seq([C4, E4, G4]).n1.stretch(4).loop.stream.arp(:up, 16)', 'chords' => 'seq(C3, F3).n2.loop.stream.chord(:maj)',
    }

    # What tracks x and y play, block by block (the sum of their note numbers).
    def heard(source, steps, size)
      MB::Sound.rewind
      MB::Sound.bpm(120)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, realtime: false, buffer_size: size, raise_errors: true, master_gain: 1, fade_in: 0, fade_out: 0)
      @sessions << s
      steps.each_with_index.flat_map { |(code, bars), i|
        expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval("#{"$shared_notes = #{source}; " if i == 0}#{code}") } }.to output(/.*/).to_stdout
        # (up to where the bars so far end)
        upto = (steps.first(i + 1).sum(&:last) * 96_000 / size).round
        Array.new(upto - s.frame / size) { s.process_buffer.map { |c| c[size / 2].abs.round } }
      }.transpose
    end

    # (its own clip, a note at a time: C2 D2 E2)
    own = "track(:y, seq(C2, D2, E2).n8.loop) { |c| (c.#{voices}).pan(1) }"

    sources.each do |what, source|
      it "leaves the track that plays #{what} alone where another's line goes from a clip of its own to them, and back" do
        x = "#{line.(:x, '$shared_notes')}; bg :x"
        shared = heard(source, [["#{x}; #{line.(:y, '$shared_notes')}; bg :y", 6]], 800)
        alone = heard(source, [["#{x}; #{own}; bg :y", 6]], 800)
        [[line.(:y, '$shared_notes'), own], [line.(:y, '$shared_notes'), 'undo']].each do |to, back|
          got = heard(source, [["#{x}; #{own}; bg :y", 1.3], [to, 2.5], [back, 2.2]], 800)
          expect(got[0]).to eq(shared[0]), "x, #{back}"
          expect(got[1][250...460]).to eq(shared[1][250...460]), "y on them: #{got[1][250...460].uniq}"
          expect(got[1].last(230)).to eq(alone[1].last(230)), "y, #{back}: #{got[1].last(230).uniq}"
        end
      end

      [800, 367].each do |size|
        it "ends and starts every note of #{what} once where one track's line is typed again (#{size} frames)" do
          both = "#{line.(:x, '$shared_notes')}; #{line.(:y, '$shared_notes')}; bg :x; bg :y"
          want = heard(source, [[both, 6]], size)
          again = line.(:y, '$shared_notes')
          [[[again, 4.7]], [[again, 0.3], [again, 4.4]], [[again, 1.2], [again, 3.5]]].each do |steps|
            got = heard(source, [[both, 1.3], *steps], size)
            2.times { |c| expect(got[c].last(300)).to eq(want[c].last(300)), "#{%w[x y][c]}, #{steps.length} times: #{got[c].last(300).chunk_while { |a, b| a == b }.map(&:first)}" }
          end
          # (with a transform of its own from then on, and without again)
          up = line.(:y, '$shared_notes.transpose(12)')
          got = heard(source, [[both, 1.3], [up, 1.4], [again, 3.3]], size)
          2.times { |c| expect(got[c].last(300)).to eq(want[c].last(300)), "#{%w[x y][c]}, transposed and back: #{got[c].last(300).chunk_while { |a, b| a == b }.map(&:first)}" }
        end
      end
    end
  end
end

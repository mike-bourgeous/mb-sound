# render(from:, to:, preroll:) (MB::Sound::RenderWindow): one part of a song
# on the song's own timeline.
RSpec.describe(MB::Sound::RenderWindow) do
  after { MB::Sound.rewind }

  include RenderWindowSong

  def render(path, **opts)
    MB::Sound.render(path, overwrite: true, gain: 1, **opts) { song(**opts.slice(:bpm)) }
  ensure
    MB::Sound.rewind
  end


  # The whole song, rendered once for the examples that compare with it
  before(:all) do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'full.flac')
      MB::Sound.render(path, overwrite: true, gain: 1, bars: 6) { song }
      MB::Sound.rewind
      @full = MB::Sound.read(path)
    end
  end

  let(:full) { @full }

  it 'renders a section with the song\'s own samples from the frame where it starts (a pre-roll)' do
    win = tmp_path('drop.flac')
    MB::Sound.render(win, overwrite: true, gain: 1, from: :drop, bars: 2) { song }
    data = MB::Sound.read(win)

    # intro 2 bars, gap a 2/4 bar: the drop starts at 2.5 whole notes
    start = frame_of(5/2r)
    # From the frame holding the drop's start to the last frame before
    # its end
    expect(data[0].length).to eq(((5/2r + 2) * 240 / 168r * 48000).ceil - start)
    data.each_with_index do |c, i|
      expect(c).to eq(full[i][start...(start + c.length)])
    end
    expect(data[0].abs.max).to be > 0.01
  end

  [367].each do |size|
    it "is exact at #{size}-sample buffers too, against a whole render at that size" do
      ref = tmp_path('ref.flac')
      MB::Sound.render(ref, overwrite: true, gain: 1, bars: 4, buffer_size: size) { song }
      MB::Sound.rewind
      win = tmp_path('win.flac')
      MB::Sound.render(win, overwrite: true, gain: 1, from: 4, bars: 0.5, buffer_size: size) { song }
      MB::Sound.rewind
      a = MB::Sound.read(ref)
      b = MB::Sound.read(win)
      start = frame_of(5/2r) # bar 4: after intro (2) and the 2/4 bar
      expect(b[0]).to eq(a[0][start...(start + b[0].length)])
    end
  end

  it 'counts bars: from the window\'s start, through the meter map' do
    win = tmp_path('gap.flac')
    MB::Sound.render(win, overwrite: true, gain: 1, from: :gap, bars: 2) { song }
    MB::Sound.rewind
    # bar 3 is the 2/4 gap (half a whole note), bar 4 a 4/4 bar
    expect(MB::Sound.read(win)[0].length).to eq(((2 + 3/2r) * 240 / 168r * 48000).ceil - frame_of(2))
  end

  it 'ends where to: starts (a section, or a bar number), the form\'s pick included' do
    a = tmp_path('a.flac')
    MB::Sound.render(a, overwrite: true, gain: 1, from: :drop, to: :outro) { song }
    MB::Sound.rewind
    b = tmp_path('b.flac')
    MB::Sound.render(b, overwrite: true, gain: 1, from: :drop, to: 5) { song }
    MB::Sound.rewind
    # drop 2 + the pick (drop or intro, 2 bars) = 4 bars, outro at bar 8
    expect(MB::Sound.read(a)[0].length).to eq(((5/2r + 4) * 240 / 168r * 48000).ceil - frame_of(5/2r))
    # Bar 5 starts a bar after the drop (bar 4)
    expect(MB::Sound.read(b)[0].length).to eq(((5/2r + 1) * 240 / 168r * 48000).ceil - frame_of(5/2r))
  end

  it 'renders to: from the start without from:' do
    a = tmp_path('a.flac')
    MB::Sound.render(a, overwrite: true, gain: 1, to: :drop) { song }
    MB::Sound.rewind
    expect(MB::Sound.read(a)[0].length).to eq((5/2r * 240 / 168r * 48000).ceil)
  end

  it 'seeks there with preroll: false (fresh state: no tail from before)' do
    win = tmp_path('seek.flac')
    MB::Sound.render(win, overwrite: true, gain: 1, from: :drop, bars: 1, preroll: false) { song }
    MB::Sound.rewind
    data = MB::Sound.read(win)
    expect(data[0].length).to eq((240 / 168r * 48000).ceil)
    start = frame_of(5/2r)
    # The pre-roll render carries the gap's echoes; the seek doesn't
    expect(data[0][0...14400]).not_to eq(full[0][start...(start + 14400)])
    expect(data[0].abs.max).to be > 0.01
  end

  it 'writes stems from the window\'s first frame, summing to the mix' do
    dir = tmp_path('stems')
    win = tmp_path('drop.flac')
    MB::Sound.render(win, overwrite: true, gain: 1, from: :drop, bars: 1, stems: dir, stem_format: 'wav') { song }
    MB::Sound.rewind
    mix = MB::Sound.read(win)
    stems = Dir[File.join(dir, '*.wav')].sort.map { |f| MB::Sound.read(f) }
    expect(stems.map { |s| s[0].length }.uniq).to eq([mix[0].length])
    sum = stems.map { |s| s[0] }.reduce(:+)
    expect((sum - mix[0]).abs.max).to be < 1e-4
  end

  it 'says what is wrong with a misspelled or missing target' do
    expect { render(tmp_path('x.flac'), from: :dorp, bars: 1) }.to raise_error(ArgumentError, /from: no section.*:dorp.*Did you mean\?\s+:drop/m)
    expect { render(tmp_path('x.flac'), from: 0, bars: 1) }.to raise_error(ArgumentError, /from: is a section.*bar number from 1/)
    expect { render(tmp_path('x.flac'), from: :drop, to: :drop, bars: 1) }.to raise_error(ArgumentError, /to: or bars:/)
    expect { render(tmp_path('x.flac'), from: 40, bars: 1) }.to raise_error(ArgumentError, /from: 40.*ended/)
  end

  # A song written with bg and at_bar, no form: +part+ (a block making a
  # sound at 0.1) from bar +at+, then a quiet one from bar +late+; +also+ runs
  # with them.
  def scheduled(name, at:, late: 8, also: nil, **opts, &part)
    path = tmp_path("#{name}.wav")
    MB::Sound.render(path, overwrite: true, gain: 1, bpm: 240, **opts) do
      start = -> { MB::Sound.bg(:part, part.call) }
      at == 1 ? start.call : MB::Sound.at_bar(at, &start)
      also&.call
      MB::Sound.at_bar(late) { MB::Sound.bg(:late, 300.hz.sine.at(0.01).for(2.bars)) }
    end
    MB::Sound.read(path)[0]
  ensure
    MB::Sound.rewind
  end

  # The level of each bar of +data+ (48000 frames at 240 BPM).
  def bar_levels(data)
    (0...(data.length / 48000)).map { |i| Math.sqrt((data[(i * 48000)...((i + 1) * 48000)]**2).mean) }
  end

  describe 'a silent gap before from:' do
    let(:tone) { -> { 200.hz.sine.at(0.1).for(1.bars) } }

    it 'is played through like the rest of the song' do
      whole = scheduled('whole', at: 1, bars: 9, &tone)
      win = scheduled('win', at: 1, from: 8, bars: 2, &tone)
      expect(win).to eq(whole[(7 * 48000)..])
      expect(win.abs.max).to be > 0.005
    end

    it 'counts what an every still has to start, in a render with an end' do
      path = tmp_path('every.wav')
      MB::Sound.render(path, overwrite: true, gain: 1, bpm: 240, from: 5, bars: 1) do
        MB::Sound.every(4) { MB::Sound.bg(:hit, 200.hz.sine.at(0.1).for(1.bars)) }
      end
      expect(MB::Sound.read(path)[0].abs.max).to be > 0.05
    end

    it 'still says when the song ended before from:' do
      expect { scheduled('ended', at: 1, from: 30, bars: 1, &tone) }.to raise_error(ArgumentError, /from: 30.*the song ended/)
    end
  end

  describe 'preroll: false (--seek) and parts from before' do
    voice = ->(v, release = 0.01) { v.hz.sine * v.env(0.01, 0.1, 1, release) * 0.1 }
    long = ->(s) { MB::Sound::Sample[Numo::SFloat.new((s * 48000).to_i).fill(0.1)] }

    # Over long before bar 20 (19 s in), but not at 1.25 bars
    {
      'cut at a length' => -> { 200.hz.sine.at(0.1).for(2.bars) },
      'cut at a length in seconds' => -> { 200.hz.sine.at(0.1).for(2) },
      'cut before an effect with an LFO' => -> { 200.hz.sine.at(0.1).for(2.bars).lp4(3.hz.lfo.sine.at(300..900)) },
      'cut, then panned' => -> { 200.hz.sine.at(0.1).for(2.bars).pan(0.3) },
      'cut, then into a chorus and an echo' => -> { 200.hz.sine.at(0.1).for(2.bars).chorus.ping_pong(0.1) },
      'a sum' => -> { 200.hz.sine.at(0.1).for(1.bars) + 300.hz.sine.at(0.1).for(2.bars) },
      'a sequence' => -> { MB::Sound.silence(1).and_then(200.hz.sine.at(0.1).for(1)) },
      'a one-shot envelope' => -> { 200.hz.sine.adsr(0.01, 0.1, 0.5, 0.1) * 0.2 },
      'a synth on a clip that ends' => -> { MB::Sound.seq(60, 64).n1.synth(&voice) },
      'a panned synth' => -> { MB::Sound.seq(60, 64).n1.synth(&voice).pan(-0.2) },
      'a sample' => -> { long.(2) },
    }.each do |what, part|
      it "leaves out #{what}, over by then, and keeps it where it would still play" do
        [1, 2].each do |at|
          levels = bar_levels(scheduled('over', at: at, from: 20, bars: 2, late: 20, preroll: false, &part))
          expect(levels).to all(be_between(0.004, 0.008)), "from bar #{at}: #{levels}"
        end
        expect(scheduled('on', at: 1, from: 1.25r, bars: 2, preroll: false, &part).abs.max).to be > 0.05
      end
    end

    # What a whole render still plays there (carols-fixes-1's review: each
    # was left out by the first version, or raised)
    {
      'an oscillator' => -> { 200.hz.sine.at(0.1) },
      'a loop' => -> { MB::Sound.seq(60, 64).n1.loop.synth(&voice) },
      'a loop, panned' => -> { MB::Sound.seq(60, 64).n1.loop.synth(&voice).pan(0.3) },
      'a widened oscillator' => -> { 200.hz.sine.at(0.1).stereo.width(0.5) },
      'an ended part under one that goes on' => -> { 200.hz.sine.at(0.1).for(1.bars) + 300.hz.sine.at(0.1) },
      "an oscillator holding a clip's last pitch" => -> { MB::Sound.seq(60, 64).n1.tone.saw.at(0.1).lp4(800) },
      "a sound at a clip's last velocity" => -> { 200.hz.saw.at(0.1) * MB::Sound.seq(60, 64).n1.notes.velocity },
      'a long sample on a short clip' => -> { MB::Sound.seq(60).n1.sampler(long.(12)) },
      'a sample played slower' => -> { long.(5).to_instrument.node(transpose: -12) },
      'a note longer than its clip' => -> { MB::Sound.seq(60).n1.legato(12).synth(&voice) },
      'a long release' => -> { MB::Sound.seq(60).n1.synth { |v| voice.(v, 20) } },
      "a voice's level that never falls silent" => -> { MB::Sound.seq(60).n1.synth { |v| v.hz.sine * (v.env(0.01, 0.1, 1, 0.01) + 0.5) * 0.1 } },
      "a voice's level put in a range" => -> { MB::Sound.seq(60).n1.synth { |v| v.hz.sine * v.env(0.01, 0.1, 1, 0.01).at(0.05..0.1) } },
      "a stream's echoes" => -> { MB::Sound.seq(60).n1.stream.echo(3.bars, 3).synth(&voice) },
      'an echo of a cut sound' => -> { 200.hz.sine.at(0.1).for(1.bars).ringdown.delay(7.bars, dry: 1) },
    }.each do |what, part|
      it "plays #{what} from bar 1" do
        whole = scheduled('whole', at: 1, from: 8, bars: 1, late: 8, &part)
        expect(whole.abs.max).to be > 0.011 # (more than the late part)
        expect(scheduled('on', at: 1, from: 8, bars: 1, preroll: false, &part).abs.max).to be > 0.02
      end
    end

    it 'keeps a part whose clip was swapped' do
      part = -> { MB::Sound.seq(60, 60, 60, 60).n1.synth(&voice) }
      swap = -> { MB::Sound.at_bar(4) { MB::Sound.swap(:part, MB::Sound.seq(62, 62, 62, 62).n1) } }
      expect(scheduled('swap', at: 1, from: 6, bars: 1, preroll: false, also: swap, &part).abs.max).to be > 0.05
    end

    it 'keeps a length in seconds after a tempo change' do
      part = -> { 200.hz.sine.at(0.1).for(8) }
      [-> { MB::Sound.at_bar(4) { MB::Sound.tempo 60 } }, -> { MB::Sound.at_bar(4) { MB::Sound.bpm 60 } }].each do |slower|
        expect(scheduled('slower', at: 1, from: 11, bars: 1, preroll: false, also: slower, &part).abs.max).to be > 0.05
      end
    end
  end
end

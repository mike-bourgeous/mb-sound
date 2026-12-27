require_relative '../../../../support/midi_list_source'
require_relative '../../../../support/history_fuzz'

# `compare :lead, :before`: a sound as it was before its line was typed last (or
# its effects changed), and as it is after (Session::Versions).
RSpec.describe(MB::Sound::Session::Versions, :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound).to receive(:attach_session_midi)
  end

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(size: 800)
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    @s = MB::Sound::Session.new(output: @out, realtime: false, buffer_size: size, master_gain: 1, raise_errors: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    @sessions << @s
    @s
  end

  # Types +line+ and plays +bars+; returns what the line gave and printed.
  def type(line, bars = 0.25)
    said = +''
    v = nil
    expect {
      expect { v = MB::Sound::Session.with_context(session: @s) { MB::Sound.module_eval(line) } }.to output(satisfy { |t| said << t }).to_stdout
    }.to output(satisfy { |t| said << t }).to_stderr
    (bars * 96_000 / @s.buffer_size).round.times { @s.process_buffer }
    "#{v}\n#{said}"
  end

  def x = Numo::DFloat.cast(@out.captured[0])
  def rms(y) = Math.sqrt((y**2).mean)
  # The level of the last +bars+ (dB).
  def level(bars = 0.1) = 20 * Math.log10(rms(x[-(bars * 96_000).round..]) + 1e-9)
  # How bright the last +bars+ are: the RMS of the steps over that of the sound.
  def bright(bars = 0.1) = x[-(bars * 96_000).round..].then { |y| rms(y.diff) / rms(y) }
  def steps = @s.undo_steps.map { |st| st.to_s.sub(/ lands.*/, '') }
  def cutoff(name = :"lead/lp4/cutoff") = @s.knob_named(name).value.to_f.round

  held = 'seq([C3, E3, G3]).n1.loop'
  voice = 'c.synth(voices: 4) { |v| v.hz.saw.lp4(%s) * v.amp_env(0.02, 0.1, 0.7, 0.05) }'
  dark = format(voice, 300)
  light = format(voice, 6000)

  # Track :lead, playing +first+ and then +second+ (each a line).
  def two(first, second)
    session
    type(first, 0)
    type('bg :lead', 1)
    type(second, 1.3)
  end

  changes = {
    'a block typed again' => "track(:lead) { |c| #{light} }",
    'an effect put on' => 'fx :lead, ->(s) { s.decimate(2000) }',
    'an instrument' => 'track :lead, L.inst.supersaw',
  }

  changes.each do |what, second|
    it "plays the version before and the one after #{what}, at once, and one undo step at most" do
      two("track(:lead, #{held}) { |c| #{dark} }", second)
      after = bright
      list = steps
      expect(type('compare :lead, :before')).to include('BEFORE is heard')
      expect(bright(0.2)).to be < after / 2
      expect(steps).to eq([*list, 'compare :lead, :before'])
      expect(@s.version_flip(:lead).side).to eq(:before)

      expect(type('compare :lead, :before')).to include('AFTER is heard')
      expect(bright(0.2)).to be_within(after * 0.3).of(after)
      expect(steps).to eq(list)

      # (kept: the undo of it is the other version)
      type('compare :lead')
      expect(bright(0.2)).to be < after / 2
      type('undo on: :now')
      expect(bright(0.2)).to be_within(after * 0.3).of(after)
      expect(steps).to eq(list)
      type('redo! on: :now')
      expect(bright(0.2)).to be < after / 2
      expect(@s.version_flip(:lead).side).to eq(:before)
      type('undo on: :now; undo on: :now')
      expect(bright(0.2)).to be < after / 2
      expect(steps).to eq(['bg :lead'])
    end
  end

  it 'plays both of a track whose line was typed again while it was stopped' do
    session
    type("track(:lead, #{held}) { |c| #{dark} }", 0)
    type("track(:lead) { |c| #{light} }", 0)
    expect(type('compare :lead, :before', 0)).to include('BEFORE is heard', 'from its next start')
    type('bg :lead', 0.3)
    was = bright
    type('compare :lead, :before', 0.3)
    expect(bright).to be > was * 2
    type('compare :lead, :before', 0.3)
    expect(bright).to be_within(was * 0.2).of(was)
  end

  it 'does the same for a named player' do
    session
    type('bg :wah, 110.hz.saw.lp4(300).at(-12.db)', 1)
    type('bg :wah, 110.hz.saw.lp4(6000).at(-12.db)', 1.3)
    after = bright
    type('compare :wah, :before')
    expect(bright).to be < after / 2
    type('compare :wah, :before')
    expect(bright).to be_within(after * 0.2).of(after)
  end

  it 'keeps the turns made on each, and a turn is never what a flip takes back' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('turn :"lead/lp4/cutoff", 2000')
    type('compare :lead, :before')
    expect(cutoff).to eq(300)
    type('turn :"lead/lp4/cutoff", 500')
    type('compare :lead, :before')
    expect(cutoff).to eq(2000)
    type('turn :"lead/lp4/cutoff", 3000')
    type('compare :lead, :before')
    expect(cutoff).to eq(500)
    type('turn :"lead/lp4/cutoff", 700')
    type('undo')
    expect(cutoff).to eq(500)
    # (its first turn too, though the other one was heard since)
    type('undo')
    expect(cutoff).to eq(300)
    type('undo on: :now')
    expect(cutoff).to eq(3000)
    [2000, 6000].each { |v| type('undo'); expect(cutoff).to eq(v) }
    type('undo on: :now')
    expect(cutoff).to eq(300)
  end

  it 'keeps a cable wired on one off the other' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('wire :"lead/lp4/cutoff", 5.hz.lfo, 1.oct')
    cables = -> { @s.knob_named(:"lead/lp4/cutoff").cables.select(&:on?).length }
    expect(cables.()).to eq(1)
    type('compare :lead, :before')
    expect(cables.()).to eq(0)
    type('compare :lead, :before')
    expect(cables.()).to eq(1)
  end

  it "keeps each instrument's turns" do
    two("track :lead, #{held}, L.inst.acid", 'track :lead, L.inst.house_bass')
    type('turn :"lead/cutoff", 900')
    type('compare :lead, :before')
    type('turn :"lead/cutoff", 500')
    type('compare :lead, :before')
    expect(cutoff(:"lead/cutoff")).to eq(900)
    type('compare :lead, :before')
    expect(cutoff(:"lead/cutoff")).to eq(500)
  end

  it 'leaves other tracks, and what was done to them since, alone' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('track(:bass, seq(C2).n1.loop) { |c| c.tone.sine }; bg :bass', 1)
    type('track(:bass) { |c| c.tone.square }', 1)
    square = @s.arrangement.tracks[:bass].build_rev
    type('compare :lead, :before')
    expect(@s.arrangement.tracks[:bass].build_rev).to eq(square)
    # (a line for another track notes the whole set, this version in it: going
    # back is a step after it, and each undo has the set as it was)
    type('track(:bass) { |c| c.tone.triangle }', 1)
    revs = [@s.arrangement.tracks[:lead].build_rev]
    type('compare :lead, :before')
    revs << @s.arrangement.tracks[:lead].build_rev
    expect(steps.last(3)).to eq(['compare :lead, :before', 'track :bass redefined', 'compare :lead, :before'])
    type('undo on: :now')
    expect(@s.arrangement.tracks[:lead].build_rev).to eq(revs[0])
    type('undo on: :now')
    expect(@s.arrangement.tracks[:bass].build_rev).to eq(square)
    expect(@s.arrangement.tracks[:lead].build_rev).to eq(revs[0])
    type('undo on: :now')
    expect(@s.arrangement.tracks[:lead].build_rev).to eq(revs[1])
    expect(bright(0.2)).to be > 0.05
  end

  it 'plays the clip launched since in both' do
    two("track(:lead, #{held}) { |c| c.synth { |v| v.hz.sine * v.amp_env } }", 'track(:lead) { |c| c.synth { |v| v.hz.sine * v.amp_env * 0.5 } }')
    type('launch :lead, seq(C6).n1.loop', 1.5)
    pitch = -> { x[-4800..].then { |y| (y[0...-1] * y[1..] < 0).count_true * 5 } } # (Hz, by zero crossings)
    expect(pitch.()).to be_within(30).of(1046)
    2.times { type('compare :lead, :before', 1.2); expect(pitch.()).to be_within(30).of(1046) }
  end

  it 'goes on in the held notes without striking them again, or a click' do
    slow = 'c.synth(voices: 4) { |v| v.hz.sine.%s * v.amp_env(0.9, 0.1, 1, 0.1) }'
    two("track(:lead, #{held}) { |c| #{format(slow, 'at(0.3)')} }", "track(:lead) { |c| #{format(slow, 'at(0.3).softclip(0.1, 0.2)')} }")
    type('nil', 0.25) # (clear of the bar line, where the notes change)
    4.times do
      n = x.length
      own = x[(n - 4800)...n].diff.abs.max
      type('compare :lead, :before', 0.1)
      # (its attack takes 0.9 s: struck again, it would start from nothing)
      expect(rms(x[(n + 480)...(n + 2400)])).to be > 0.08
      expect(x[(n - 1)..(n + 2400)].diff.abs.max).to be < own * 3
    end
  end

  it 'strikes held notes again where only one version has an effect, an echo too' do
    two("track(:lead, #{held}) { |c| #{dark} }", 'fx :lead, ->(s) { s.delay(0.2, feedback: 0.6, dry: 1) }')
    was = level
    6.times { type('compare :lead, :before', 0.2); expect(level(0.05)).to be > was - 9 }
  end

  it 'plays both for a key held down' do
    session
    ev = MB::Sound::MIDI::Event
    @s.midi_in('K').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0x90, 60, 100], time: 0.5r), ev.parse([0x80, 60, 0], time: 6r), realtime: true))
    type('bg :clock, 0.constant, on: :now', 0)
    type("track(:lead) { |c| #{dark} }", 0)
    type("arm :lead, input: 'K'", 0.5)
    type("track(:lead) { |c| #{light} }", 0.5)
    after = [level, bright]
    3.times do |i|
      type('compare :lead, :before', 0.3)
      expect(level).to be > after[0] - 12
      expect(bright).to(i.even? ? be < after[1] / 2 : be_within(after[1] * 0.3).of(after[1]))
    end
    type('nil', 2)
    expect(level).to be < -80
  end

  it 'says which is louder once both were heard, and matches them on request' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| (#{dark}) * 0.25 }")
    expect(type('compare :lead, :before', 1)).to include('shows once each has played a second')
    loud = level(0.5)
    type('compare :lead, :before', 1)
    quiet = level(0.5)
    expect(type('compare :lead, :before', 1)).to match(/before is 1[12]\.\d dB louder; match: true/)
    expect(type('compare :lead, :before, match: true', 1)).to include('turned down to match')
    expect(level(0.5)).to be_within(0.5).of(quiet)
    type('compare :lead, :before', 1)
    expect(level(0.5)).to be_within(1).of(quiet)
    type('compare :lead, :before, match: false', 1)
    type('compare :lead, :before', 1)
    expect(level(0.5)).to be_within(0.5).of(loud)
  end

  it 'ends with the next line, matching too' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| (#{dark}) * 0.25 }")
    3.times { type('compare :lead, :before, match: true', 1) }
    type("track(:lead) { |c| (#{dark}) * 0.5 }", 1.5)
    half = level(0.5)
    expect(@s.version_flip(:lead)).to be_nil
    expect(@s.version_shown(:lead)).to be_nil
    # (from the version heard, the one before)
    type('compare :lead, :before', 1)
    expect(level(0.5)).to be_within(0.6).of(half + 6.02)
  end

  it 'flips edits as ever where there are some, and versions where there are none' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('turn :"lead/lp4/cutoff", 2000')
    expect(type('compare :lead')).to include('1 edit at the definition', 'compare :lead, :before')
    expect(cutoff).to eq(6000)
    type('compare :lead, :before')
    expect(cutoff).to eq(300)
    expect(type('compare :lead')).to include('AFTER is heard')
    expect(cutoff).to eq(2000)
  end

  it 'says why there is nothing to flip' do
    session
    type("track(:lead, #{held}) { |c| #{dark} }", 0)
    type('bg :lead', 0.3)
    expect(type('compare :lead, :before')).to include("nothing to compare (its line wasn't typed again")
    expect(type('compare :lead')).to include('nothing to compare (it plays as defined)')
    type("track(:lead) { |c| #{light} }", 0)
    expect(type('compare :lead, :before', 0)).to include('nothing to compare yet')
    expect { type('compare :"lead/lp4", :before') }.to raise_error(ArgumentError, /whole/)
    expect { type('compare :lead, :befor') }.to raise_error(ArgumentError)
  end

  it 'has ruby and a save be about the version heard, and the save say so' do
    presets = tmp_path('versions_presets')
    FileUtils.mkdir_p(presets)
    allow(MB::Sound::GraphIO).to receive(:presets_dir).and_return(presets)
    MB::Sound::Library.reload!
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('compare :lead, :before')
    expect(type('save :v_before, set')).to include('It has what you hear of :lead: the version before')
    type('compare :lead, :before')
    expect(type('save :v_after, set')).not_to include('what you hear')
    texts = %w[v_before v_after].map { |n| File.read(Dir.glob("#{presets}/**/#{n}.mbg.rb").first) }
    expect(texts[0]).to include('lp4(300').and(satisfy { |t| !t.include?('6000') })
    expect(texts[1]).to include('lp4(6000')
  ensure
    RSpec::Mocks.space.proxy_for(MB::Sound::GraphIO).reset
    MB::Sound::Library.reload!
  end

  it 'replays in a take as it was heard, matched and turned' do
    session
    b = MB::Sound::Take.console_binding
    take = MB::Sound::Take.new(session: @s)
    lines = { 0 => ["track(:lead, #{held}) { |c| #{dark} }", 'bg :lead'], 130 => ["track(:lead) { |c| (#{light}) * 0.3 }"], 300 => ['compare :lead, :before'], 371 => ['turn :"lead/lp4/cutoff", 900'],
              420 => ['compare :lead, :before'], 533 => ['compare :lead, :before, match: true'], 641 => ['compare :lead, :before'], 700 => ['undo on: :now'], 733 => ['fx :lead, ->(s) { s.hp1(900) }'],
              911 => ['compare :lead'], 950 => ['compare :lead'] }
    expect {
      1000.times { |i|
        lines.fetch(i, []).each { |l| MB::Sound::Session.with_context(session: @s) { take.line(l, b) } }
        @s.process_buffer
      }
    }.to output(/.*/).to_stdout
    live = x
    [800, 367].each do |size|
      got = []
      expect {
        MB::Sound.seed(1)
        take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [size], tail: 0) { |mix| got << mix[0].dup }
      }.to output(/.*/m).to_stdout
      y = SpecBuffers.join(got)
      n = [y.length, live.length].min
      expect(n).to be > 760_000
      expect((y[0...n] - live[0...n]).abs.max).to be < 1e-5
    end
  end

  # (what the review of before-1 found)

  it 'has nothing to redo after a flip back, and goes on flipping' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('track(:bass, seq(C2).n1.loop) { |c| c.tone.sine }; bg :bass', 1)
    type('compare :lead, :before')
    type('track(:bass) { |c| c.tone.square }', 1)
    type('undo')
    type('compare :lead, :before')
    expect(type('redo!')).to start_with("\n")
    expect(MB::Sound::RecipeMethods::Named.text(:lead, @s)).to include('lp4(6000)')
    expect(type('compare :lead, :before')).to include('BEFORE is heard')
  end

  it 'plays an effect on and off for a key held down, until it is let go' do
    session
    ev = MB::Sound::MIDI::Event
    @s.midi_in('K').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0x90, 60, 100], time: 0.5r), ev.parse([0x80, 60, 0], time: 6r), realtime: true))
    type('bg :clock, 0.constant, on: :now', 0)
    type("track(:lead) { |c| #{light} }", 0)
    type("arm :lead, input: 'K'", 0.5)
    type('fx :lead, ->(s) { s.hp1(500) }, on: :now', 0.5)
    was = level
    4.times { type('compare :lead, :before', 0.3); expect(level).to be_within(8).of(was) }
    2.times { type('undo on: :now', 0.1); type('redo! on: :now', 0.1); expect(level).to be_within(8).of(was) }
    type('nil', 2)
    expect(level).to be < -80
  end

  it 'sounds in the note in which an undo, a redo, or a line came too' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('undo on: :now', 0.05)
    type('redo! on: :now', 0.05)
    2.times { type('compare :lead, :before', 0.07); expect(level(0.04)).to be > -20 }
    type('undo on: :now', 0.05)
    type("track(:lead, on: :now) { |c| #{format(voice, 900)} }", 0.07)
    expect(level(0.04)).to be > -20
  end

  it 'stays matched through a stop, and until the next line' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| (#{dark}) * 0.25 }")
    3.times { type('compare :lead, :before, match: true', 1) }
    quiet = level(0.5)
    ['stop :lead', 'resume :lead', 'stop :lead', 'bg :lead'].each { |l| type(l, 1) }
    expect(level(0.5)).to be_within(3).of(quiet) # (another part of the bar)
    type("track(:lead) { |c| #{dark} }", 1.5)
    expect(level(0.5)).to be > quiet + 9
  end

  it 'leaves the quieter version as it is where a flip while it was stopped is for the other' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| (#{dark}) * 0.25 }")
    4.times { type('compare :lead, :before, match: true', 1) }
    quiet = level(0.5)
    type('stop :lead', 1)
    expect(type('compare :lead, :before', 1)).to include('BEFORE is heard')
    type('resume :lead', 1)
    expect(level(0.5)).to be_within(3).of(quiet)
    type('bg :lead', 1)
    expect(level(0.5)).to be_within(3).of(quiet)
  end

  it "doesn't take what had the name before for this sound" do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('compare :lead, :before')
    expect(@s.version_saved).to include(':lead')
    type('untrack :lead', 0.5)
    expect(@s.version_saved).to be_nil
    type("track(:lead, #{held}) { |c| #{format(voice, 900)} }; bg :lead", 1)
    expect(type('compare :lead, :before')).to include('nothing to compare')
    ['bg :wah, 110.hz.saw', 'bg :wah, 220.hz.saw', 'stop :wah'].each { |l| type(l, 1) }
    expect(type('compare :wah, :before')).to include('nothing to compare')
    type('bg :wah, 330.hz.saw', 1)
    expect(type('compare :wah, :before')).to include('nothing to compare')
  end

  it 'keeps the definition of each through update!' do
    two("track(:lead, #{held}) { |c| #{dark} }", "track(:lead) { |c| #{light} }")
    type('turn :"lead/lp4/cutoff", 3000')
    type('update! :lead')
    type('compare :lead, :before')
    type('revert :lead')
    expect(cutoff).to eq(300)
    type('undo; compare :lead, :before')
    type('revert :lead')
    expect(cutoff).to eq(3000)
  end

  it "plays each with its line's sends" do
    session
    type('bus(:rev) { |b| b * 0.5 }', 0)
    type("track(:lead, #{held}) { |c| #{dark} }", 0)
    type('bg :lead', 1)
    type("track(:lead, send: { rev: 0.5 }) { |c| #{light} }", 1.3)
    sends = -> { @s.routes[:lead][:send].to_h.keys }
    expect(sends.()).to eq([:rev])
    type('compare :lead, :before')
    expect(sends.()).to eq([])
    type('compare :lead, :before')
    expect(sends.()).to eq([:rev])
  end

  # Random lines on one track, and flips between them.  Wherever it is typed, a
  # flip and the one after it change nothing: the knobs, cables, patch, and undo
  # list are what they were.
  def walk(seed)
    rng = Random.new(seed)
    session(size: 256)
    sounds = HistoryFuzz::SOUNDS.keys - HistoryFuzz::KITS - [:scan_pad] # (no cutoff)
    line = -> { HistoryFuzz::SOUNDS.fetch(sounds.sample(random: rng)) }
    now = -> { HistoryFuzz.state(@s) }
    list = [line.(), 'bg :x']
    list.each { |l| type(l, 1.1) }
    10.times do
      cut = @s.knobs.keys.grep(/cutoff\z/).min_by { |n| [n.length, n] }
      l = case rng.rand(6)
          when 0, 1 then line.()
          when 2 then "fx :x, #{[':hall', ':off', '->(s) { s.lp1(900) }'].sample(random: rng)}"
          when 3 then "turn #{cut.inspect}, #{rng.rand(200..900)}"
          when 4 then "wire #{cut.inspect}, 3.hz.lfo, 1.oct"
          else 'compare :x, :before'
          end
      list << l
      type(l, 1.1)
      state = now.()
      undos = @s.undo_steps.map(&:label)
      said = 2.times.map { type('compare :x, :before', 0.05) }
      expect(said).to all(include('is heard').or(include('nothing to compare')))
      expect(HistoryFuzz.differences(state, now.())).to eq([]), "seed #{seed}: two flips after\n  #{list.join("\n  ")}\n#{said.join("\n")}\n#{HistoryFuzz.differences(state, now.())}"
      # (another graph to keep may have cost the list its oldest: RETIRED_GRAPH_LIMIT;
      # the turns of an instrument that left may come after this one's, and `undo`
      # sinks them)
      left = @s.undo_steps.map(&:label)
      expect(left.tally).to eq(undos.last(left.length).tally), "seed #{seed}: #{list.join("\n")}\n#{undos}\n#{left}"
    end
  end

  SlowTier.slow_tier((1..60).to_a, keep: 2).each { |seed| it("changes nothing by two flips in a random history (seed #{seed})") { walk(seed) } }

  describe '.differences' do
    def diff(a, b) = described_class.differences(a, b)

    it 'names what differs, a number with its call' do
      expect(diff("track(:a) {\n  v.saw.lp4(300) * v.env(0.1, 2)\n}", "track(:a) {\n  v.saw.lp4(6000) * v.env(0.1, 2)\n}")).to eq(['lp4(300)', 'lp4(6000)'])
      expect(diff('v.saw.lp4(300) * v.env(1)', 'v.saw.diode(2500) * v.env(1)')).to eq(['lp4(300)', 'diode(2500)'])
      expect(diff('track(:a, x) { |c| c.y }', 'track(:a, x, fx: :hall) { |c| c.y }')).to eq(['nothing more', 'fx: :hall'])
      expect(diff('track :a, x, :acid', 'track :a, x, :house_bass')).to eq(%w[acid house_bass])
      expect(diff("a.lp4(1)\nturn :b, 2", "a.lp4(3)\nturn :b, 4")).to eq(['lp4(1); turn :b, 2', 'lp4(3); turn :b, 4'])
      expect(diff('v.x(0.1, 0.2)', 'v.x(0.1, 0.3)')).to eq(['x(0.1, 0.2)', 'x(0.1, 0.3)'])
      expect(diff('a', 'a')).to eq(['nothing more', 'nothing more'])
    end
  end
end

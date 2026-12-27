# What a track says of its clip is what sounds (Session#rest_after_queue), and
# `design` starts no clip on a track with a keyboard armed (the maintainer,
# 2026-12-26: "clip started playing again even though I have the kronos").
RSpec.describe('a track whose clip was stopped', :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:b) { MB::Sound::Take.console_binding }

  before do
    allow(MB::Sound::UI).to receive_messages(show: nil, off: nil)
    allow(MB::Sound).to receive(:attach_session_midi)
  end

  after do
    forget_design
    @session&.close
    MB::Sound.rewind
  end

  def forget_design
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
  end

  # Tracks whose voices put out their note's number: what is heard says which
  # clip, or key, plays (:bass's times 1000).
  ARMED_LEAD = 'track(:lead, seq(C3, E3).n8.loop) { |c| c.synth(voices: 1) { |v| v.number * v.gate } }'.freeze
  ARMED_BASS = 'track(:bass, seq(C1).n8.loop) { |c| c.synth(voices: 1) { |v| v.number * v.gate * 1000 } }'
  ARM_LEAD = "arm :lead, input: 'K'"

  def start(*lines, key: nil, bpm: 120)
    @session&.close
    forget_design
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_size: 800, realtime: false, raise_errors: true,
                                      transport: MB::Sound::Sequence::Transport.new(bpm: bpm), master_gain: 1)
    @take = MB::Sound::Take.new(session: @session)
    @heard = []
    keys = key ? [ev.parse([0x90, 60, 90], time: key.to_r), ev.parse([0x80, 60, 0], time: key.to_r + 1/2r)] : [ev.parse([0x90, 60, 90], time: 10_000r)]
    @session.midi_in('K').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*keys, realtime: true))
    lines.each { |l| line(l) }
  end

  def line(code)
    was = $stderr
    $stderr = StringIO.new # (stop and undo say what they did)
    MB::Sound::Session.with_context(session: @session) { @take.line(code, b) }
  ensure
    $stderr = was
  end

  # The notes of +track+ heard over the next +seconds+.
  def notes(seconds = 2.5, track: :lead)
    out = Array.new((seconds * 60).ceil) { @session.process_buffer[0].dup.tap { |x| @heard << x } }
    split(out, track)
  end

  def split(out, track) = out.map { |x| x[400].round.divmod(1000)[track == :bass ? 0 : 1] }.uniq - [0]

  # What the track says of its clip, against what sounds.
  def expect_true_to_ear(label = nil, seconds = 2.5)
    says = @session.arrangement.clip_playing?(:lead)
    heard = notes(seconds)
    expect(says).to eq(heard.any?), "#{label}: says #{says ? 'its clip plays' : 'its clip is silent'}, heard #{heard}"
  end

  it 'is left silent by design with a keyboard armed, the line saying so, and played by the keys; bg starts it' do
    start(ARMED_LEAD, 'bg :lead, on: :now', ARM_LEAD, 'stop :lead', key: 6)
    expect(notes).to eq([])
    expect(line('design :lead').to_s).to include('its clip is silent, the keys play it (bg :lead starts it)', 'K plays :lead')
    expect(notes(3)).to eq([])
    expect(notes(2)).to eq([60])
    line('bg :lead')
    expect(notes(3)).to contain_exactly(48, 52)
    expect(line('design :lead').to_s).to include(', playing;')
    expect_true_to_ear
  end

  it "is left silent in every order of stop, arm, and retyping, by a scene's :off, and once another track had the keys" do
    [
      ['stop :lead, fade: 0', ARM_LEAD],
      [ARM_LEAD, 'stop :lead', ARMED_LEAD.sub('v.gate', 'v.gate * 1.0')],
      [ARM_LEAD, 'stop :all, fade: 0'],
      [ARM_LEAD, 'stop :lead', 'undo on: :now', 'redo! on: :now'],
      ['stop :lead, fade: 0', 'undo on: :now', 'redo! on: :now', ARM_LEAD],
      ['scene :quiet, lead: :off', 'go :quiet, on: :now', ARM_LEAD],
      [ARM_LEAD, 'stop :lead', 'track(:pad, seq(R).n1.loop) { |c| c.synth(voices: 1) { |v| v.gate } }', 'design :pad'],
    ].each do |lines|
      start(ARMED_LEAD, 'bg :lead, on: :now')
      lines.each { |l| line(l); notes(0.6) }
      expect(line('design :lead').to_s).to include('its clip is silent'), lines.inspect
      expect_true_to_ear(lines)
      line('bg :lead')
      expect_true_to_ear(lines)
    end
  end

  # (lines with a bar to come decide where they land: Session::LaterLines)
  it 'stops and comes back at the bars given, the keys playing between' do
    ['resume :lead, at: bar(5)', 'bg :lead, at: bar(5)'].each do |back|
      start(ARMED_LEAD, 'bg :lead, on: :now', ARM_LEAD, 'stop :lead, at: bar(2)', back, key: 5)
      expect(notes(2)).to contain_exactly(48, 52)
      notes(0.1)
      expect(notes(1.5)).to eq([])
      expect(@session.arrangement.clip_playing?(:lead)).to eq(back.start_with?('bg')) # (what waits in the queue counts; a line that decides at its bar doesn't yet)
      expect(notes(2)).to eq([60]), back
      notes(2.5)
      expect(notes(1.5)).to contain_exactly(48, 52), back
      expect_true_to_ear(back)
    end
  end

  it 'has a synth for its keys after stop :all where design moves another keyboard, or none' do
    ['design :lead', 'design :lead, keys: false'].each do |design|
      start(ARMED_LEAD, 'track(:pad, seq(R).n1.loop) { |c| c.synth(voices: 1) { |v| v.gate } }', "arm :pad, input: 'N'", 'bg :lead, on: :now', ARM_LEAD, key: 4)
      notes(1)
      line('stop :all, fade: 0')
      notes(1)
      line(design)
      expect(@session.arrangement.arm_problems).to eq([])
      expect(notes(1.5)).to eq([])
      expect(notes(2)).to eq([60]), design
    end
  end

  it 'plays with design where a clip is given, where no keyboard is armed, and where the keys are a wire' do
    start(ARMED_LEAD, ARM_LEAD)
    expect(line('design :lead, seq(G3).n8.loop').to_s).to include('plays its clip on MAIN')
    expect(notes(3)).to eq([55])
    line('stop :lead')
    line('design :off')
    line("arm :lead, input: 'K', monitor: false") # (for recording alone)
    notes(1)
    expect(line('design :lead').to_s).to include('plays its clip on MAIN')
    line('design :off')
    line('disarm :lead')
    line('stop :lead, fade: 0')
    notes(1)
    expect(line('design :lead').to_s).to include('plays its clip on MAIN')
    expect_true_to_ear
    line('wire :lead, seq(R).n1.loop.stream')
    line('stop :lead')
    notes(1)
    expect(line('design :lead').to_s).to include('plays its clip on MAIN')
    expect_true_to_ear
  end

  # (the arrangement kept its own list of the tracks that rest, which an undo
  # didn't know of where the synth had started for keys outside its steps)
  it 'can be stopped after undo brings its clip back, whatever brought its keys' do
    screen = 'MB::Sound::Session.current.arrangement.screen_keys(:lead)'
    [
      ['stop :lead, fade: 0', screen, 'undo on: :now'],
      [ARM_LEAD, 'design :lead', 'stop :all, fade: 0', 'level :lead, 1', 'undo on: :now', 'undo on: :now'],
      [ARM_LEAD, 'stop :all, fade: 0', 'design :lead', 'undo on: :now'],
      ['stop :lead, fade: 0', ARM_LEAD, 'design :lead', 'undo on: :now', 'undo on: :now'],
    ].each do |lines|
      start(ARMED_LEAD, 'bg :lead, on: :now')
      notes(1)
      lines.each { |l| line(l); notes(0.6) }
      expect(notes).to contain_exactly(48, 52), lines.inspect
      line('stop :lead, fade: 0')
      expect(notes).to eq([]), lines.inspect
      expect(@session.arrangement.arm_problems).to eq([])
    end
  end

  it 'finds nothing to resume on a track without a clip, whose kept synth only waited for keys' do
    start('track(:lead) { |c| c.synth(voices: 1) { |v| v.number * v.gate } }', ARM_LEAD)
    notes(1)
    line('disarm :lead')
    notes(1)
    line('resume :lead')
    expect(@session.playing_after_queue?(:lead)).to eq(false)
  end

  # (a synth that undo left without keys is what redo starts the clip on)
  it "starts the clip again with redo! where undo took back design's start, its keys back on their own track" do
    [['undo on: :now', 'redo! on: :now'], ['undo', 'redo!'], ['undo', 'redo!', 'undo', 'redo!']].each do |lines|
      start(ARMED_LEAD, 'track(:pad, seq(R).n1.loop) { |c| c.synth(voices: 1) { |v| v.gate } }', "arm :pad, input: 'K'", 'design :lead')
      notes(1)
      line('design off')
      expect(notes(1)).to contain_exactly(48, 52)
      lines.each_slice(2) do |undo, redo_line|
        line(undo)
        notes(2.1)
        expect(notes(0.6)).to eq([]), lines.inspect
        line(redo_line)
        notes(2.1)
        expect([notes(0.6), @session.arrangement.clip_playing?(:lead)]).to contain_exactly(contain_exactly(48, 52), true), lines.inspect
      end
    end
  end

  it 'leaves the other tracks and the scene alone when a stop with the keys on is undone in the next section' do
    start(ARMED_LEAD, ARMED_BASS, "arm :bass, input: 'K'", 'bg :bass, on: :now', 'scene :a, lead: seq(G3).n8.loop, others: :keep', 'scene :b, lead: seq(A3).n8.loop, others: :keep',
          'flow { a 2; b 8 }', 'start')
    notes(1)
    line('stop :bass')
    notes(3.5)
    line('undo on: :now')
    expect(@session.arrangement.undo_state.then { |s| [s[:scene], s[:tracks][:lead].clip.events.map(&:value)] }).to eq([:b, [57]])
    expect(notes(1, track: :bass)).to eq([24])
  end

  it 'replays: the clip stays silent, and a take from before this starts it, as it did' do
    start(ARMED_LEAD, 'bg :lead, on: :now', ARM_LEAD)
    notes(1)
    line('stop :lead')
    notes
    line('design :lead')
    notes
    code = @take.to_ruby
    expect(code).to include('[:clip, :lead, :silent]')
    live = SpecBuffers.join(@heard)
    now = replayed(code)
    n = [now.length, live.length].min
    expect((now[0...n] - live[0...n]).abs.max).to be < 1e-6
    # (it landed the clip's start, on the next bar)
    design = code[/^  r\.line .*:silent.*$/]
    before = replayed(code.sub(design, design.sub(/(, )?\[:clip, :lead, :silent\](, )?/, '').sub('], <<', ', 2r], <<')))
    expect(before[(4.5 * 48_000).to_i..].abs.max).to be > 40
  end

  def replayed(code)
    out = []
    r = b.eval(code[/^MB::Sound::Take::Replay\.new.*^end/m])
    was = $stderr
    $stderr = StringIO.new
    r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0) { |m| out << m[0].dup }
    SpecBuffers.join(out)
  ensure
    $stderr = was
  end

  it 'says what will sound while the last lines wait for their bar' do
    code = ARMED_LEAD.sub('v.gate', 'v.gate * 1.0')
    [
      [[], ['stop :lead, on: :bar'], false],
      [[], ['stop :lead, on: :bar', 'undo'], true],
      [[], ['stop :lead, on: :bar', 'undo', 'redo!'], false],
      [[], [code, 'stop :lead'], false],
      [[], ['stop :lead, on: :bar', code], false],
      [[], ['go :quiet'], false],
      [['stop :lead'], ['bg :lead'], true],
      [['stop :lead'], ['bg :lead', 'undo'], false],
      [['stop :lead'], ['bg :lead', 'undo', 'redo!'], true],
      [['stop :lead'], ['swap :lead, seq(G3).n8.loop'], true],
      [['stop :lead'], ['undo'], true],
      [['stop :lead', 'undo on: :now'], ['redo!'], false],
      [['stop :all, fade: 0', 'bg :lead, on: :now'], ['undo'], false],
    ].each do |landed, waiting, plays|
      start(ARMED_LEAD, 'scene :quiet, lead: :off', ARM_LEAD, 'bg :lead, on: :now')
      notes(0.6)
      landed.each { |l| line(l); notes(0.6) }
      waiting.each { |l| line(l) }
      expect(@session.arrangement.clip_playing?(:lead)).to eq(plays), [landed, waiting].inspect
      notes(2.1)
      expect([@session.arrangement.clip_playing?(:lead), notes(0.6).any?]).to eq([plays, plays]), [landed, waiting].inspect
    end
  end

  # (its drums that only the keys play, and rows a shorter kit dropped, are
  # silent on clips of their own)
  it 'knows that a stopped drum kit is silent, and brings it back' do
    beat = ->(rows) { "track :lead, grid(#{rows}).loop, L.kit.tr909" }
    [
      [beat.("kick: 'x...', clap: '..x.'"), 'bg :lead, on: :now', ARM_LEAD, beat.("kick: 'x.x.', clap: '..x.'")],
      [beat.("kick: 'x...', clap: '..x.'"), ARM_LEAD, 'bg :lead, on: :now', "bg :lead, grid(kick: 'x.x.').loop, on: :now"],
      [ARM_LEAD.sub('arm', beat.("kick: 'x...'") + '; arm'), 'bg :lead, on: :now'],
    ].each do |lines|
      start(*lines)
      expect([loud?, @session.arrangement.clip_playing?(:lead)]).to eq([true, true]), lines.inspect
      2.times do
        line('stop :lead')
        loud?(2)
        expect(line('design :lead').to_s).to include('its clip is silent')
        expect([loud?, @session.arrangement.clip_playing?(:lead), @session.keys_on?(:lead)]).to eq([false, false, true]), lines.inspect
        line('bg :lead, on: :now')
        expect([loud?, @session.arrangement.clip_playing?(:lead)]).to eq([true, true]), lines.inspect
      end
    end
  end

  # True if anything is heard over the next +seconds+.
  def loud?(seconds = 1.5)
    Array.new((seconds * 60).ceil) { @session.process_buffer[0].dup.tap { |x| @heard << x }.abs.max }.max > 0.01 # (an 808 rings a while)
  end

  it 'replays a stop in a scheduled block, and does nothing for a stop or a bg that changed nothing in a take' do
    start(ARMED_LEAD, 'bg :lead, on: :now', ARM_LEAD, 'at_bar(2) { stop :lead }')
    expect { expect(notes(3)).to contain_exactly(48, 52) }.to output(/its clip stops/).to_stderr
    expect(notes(1)).to eq([])
    out = replayed(@take.to_ruby)
    expect(split(out[-48_000..].to_a.each_slice(800).select { |x| x.length == 800 }, :lead)).to eq([])

    # (a take from before this branch, where the track counted as resting)
    start(ARMED_LEAD, 'bg :lead, on: :now', ARM_LEAD)
    notes(1)
    line('stop :lead')
    notes(2)
    code = @take.to_ruby
    stop = code[/^  r\.line .*\n    stop :lead\n/]
    out = replayed(code.sub(stop, stop.sub(/, \[.*?\], <</, ', [], <<')))
    expect(split(out[-48_000..].to_a.each_slice(800).select { |x| x.length == 800 }, :lead)).to contain_exactly(48, 52)

    start(ARMED_LEAD, 'bg :lead, on: :now', ARM_LEAD)
    notes(1)
    line('stop :lead')
    notes(1)
    line('bg :lead, on: :now')
    notes(2)
    code = @take.to_ruby
    bg = code.scan(/^  r\.line .*\n    bg :lead, on: :now\n/).last
    out = replayed(code.sub(bg, bg.sub(/, \[.*?\], <</, ', [], <<')))
    expect(split(out[-48_000..].to_a.each_slice(800).select { |x| x.length == 800 }, :lead)).to eq([])
  end

  # The lines a walk draws from, for a track whose line is +lead+, with what
  # else it may be typed as and other clips.
  walk_lines = ->(lead, retyped, other, clips) {
    [
      'bg :lead, on: :now', 'bg :lead', 'stop :lead', 'stop :lead, fade: 0', 'stop :lead, on: :bar', 'stop :all, fade: 0', 'undo', 'undo on: :now', 'redo!', 'redo! on: :now',
      'design :lead', 'design :lead, keys: false', 'design :pad', 'design :off', ARM_LEAD, "arm :pad, input: 'K'", 'disarm :lead', 'disarm', lead, retyped, other,
      'go :on', 'go :quiet, on: :now', 'go :other', 'resume :lead', 'level :lead, 1', 'cue :lead', 'launch :lead', "swap :lead, #{clips[1]}",
      'MB::Sound::Session.current.arrangement.screen_keys(:lead)', 'MB::Sound::Session.current.arrangement.screen_keys(nil)',
    ]
  }
  MELODY_WALK = [ARMED_LEAD, ['seq(D3).n8.loop', 'seq(A3).n8.loop'], 0.6, walk_lines.(ARMED_LEAD, ARMED_LEAD.sub('v.gate', 'v.gate * 1.0'), ARMED_LEAD.sub('C3, E3', 'G3'), ['seq(D3).n8.loop', 'seq(A3).n8.loop'])].freeze
  KIT_LINE = "track :lead, grid(8, kick: 'x...x...', clap: '..x...x.').loop, L.kit.tr909"
  KIT_CLIPS = ["grid(8, kick: 'x.x.x.x.').loop", "grid(8, kick: 'x...x...', clap: 'x...x...', rim: '.x.x.x.x').loop"].freeze
  KIT_WALK = [KIT_LINE, KIT_CLIPS, 2, walk_lines.(KIT_LINE, KIT_LINE.sub('L.kit.tr909', 'L.kit.tr808'), KIT_LINE.sub("'x...x...', clap", "'x.x.x.x.', snare"), KIT_CLIPS)].freeze

  # +steps+ times: up to three lines, some before the last has landed, then what
  # the track says against what sounds.  +settle+: seconds until all has landed
  # and rung out.
  def walk(seed, steps, kind = MELODY_WALK)
    lead, clips, settle, lines = kind
    rng = Random.new(seed)
    start(lead, 'track(:pad, seq(R).n1.loop) { |c| c.synth(voices: 1) { |v| v.gate * 0 } }', 'scene :on, lead: :on', 'scene :quiet, lead: :off', "scene :other, lead: #{clips[0]}", bpm: 480)
    log = []
    steps.times do
      rng.rand(1..3).times do
        log << lines.sample(random: rng)
        begin
          line(log.last)
        rescue ArgumentError => e
          log[-1] = "#{log.last} (#{e.message[0, 50]})"
        end
        notes(rng.rand * 0.2) if rng.rand < 0.4
      end
      notes(settle)
      says = @session.arrangement.clip_playing?(:lead)
      heard = loud?(0.6)
      expect(says).to eq(heard), "seed #{seed}, #{log.last(12).inspect}: says #{says ? 'its clip plays' : 'its clip is silent'}, which #{heard ? 'sounds' : "doesn't sound"}"
    end
  end

  # The notes heard in +out+, one after another, without how long they rest (a
  # replay doesn't wait where the timeline stood still).
  def melody(out)
    (0...out.length / 800).map { |i| out[i * 800 + 400].round }.chunk_while { |x, y| x == y }.select { |c| c.length > 2 && c[0] != 0 }.map(&:first).chunk_while { |x, y| x == y }.map(&:first)
  end

  ([RSpec.configuration.seed] + [1, 2]).each_with_index do |seed, i|
    name = i.zero? ? 'from RSpec' : seed
    it "says what sounds through a random walk (seed #{name})" do
      walk(seed, 12)
    end

    it "says what sounds through a random walk of a drum kit (seed #{name})" do
      walk(seed, 6, KIT_WALK)
    end
  end

  # (1024: a retyped line waited for its bar as `stop :all` took its graph, and
  # the replay, where it still waits, asked the queue for it)
  it 'replays a random walk' do
    walk(1024, 16)
    expect(melody(replayed(@take.to_ruby))).to eq(melody(SpecBuffers.join(@heard)))
  end

  it 'says what sounds through more random walks', :slow, render_budget: { seconds: 3000, reason: '60 walks of about 20 s and 20 of about 35 s' } do
    (100...160).each { |seed| walk(seed, 20) }
    (100...120).each { |seed| walk(seed, 10, KIT_WALK) }
  end
end

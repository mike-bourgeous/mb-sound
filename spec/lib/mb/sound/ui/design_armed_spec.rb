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
  ARMED_LEAD = 'track(:lead, seq(C3, E3).n8.loop) { |c| c.synth(voices: 1) { |v| v.number * v.gate } }'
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

  it 'has a synth for its keys after stop :all where design moves another keyboard, or none' do
    ['design :lead', 'design :lead, keys: false'].each do |design|
      start(ARMED_LEAD, 'track(:pad, seq(R).n1.loop) { |c| c.synth(voices: 1) { |v| v.gate } }', "arm :pad, input: 'N'", 'bg :lead, on: :now', ARM_LEAD, key: 4)
      notes(1)
      line('stop :all, fade: 0')
      notes(1)
      line(design)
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
    line('disarm :lead')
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
    before = replayed(code.sub(/(, )?\[:clip, :lead, :silent\](, )?/, ''))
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

  WALK_LINES = [
    'bg :lead, on: :now', 'bg :lead', 'stop :lead', 'stop :lead, fade: 0', 'stop :lead, on: :bar', 'stop :all, fade: 0', 'undo', 'undo on: :now', 'redo!', 'redo! on: :now',
    'design :lead', 'design :lead, keys: false', 'design :pad', 'design :off', ARM_LEAD, "arm :pad, input: 'K'", 'disarm :lead', 'disarm', ARMED_LEAD,
    ARMED_LEAD.sub('v.gate', 'v.gate * 1.0'), ARMED_LEAD.sub('C3, E3', 'G3'), 'go :on', 'go :quiet, on: :now', 'go :other', 'resume :lead', 'level :lead, 1',
    'MB::Sound::Session.current.arrangement.screen_keys(:lead)', 'MB::Sound::Session.current.arrangement.screen_keys(nil)', 'cue :lead', 'launch :lead', 'swap :lead, seq(A3).n8.loop',
  ].freeze

  def walk(seed, steps)
    rng = Random.new(seed)
    start(ARMED_LEAD, 'track(:pad, seq(R).n1.loop) { |c| c.synth(voices: 1) { |v| v.gate * 0 } }', 'scene :on, lead: :on', 'scene :quiet, lead: :off', 'scene :other, lead: seq(D3).n8.loop', bpm: 480)
    log = []
    steps.times do
      rng.rand(1..3).times do
        log << WALK_LINES.sample(random: rng)
        begin
          line(log.last)
        rescue ArgumentError => e
          log[-1] = "#{log.last} (#{e.message[0, 50]})"
        end
        notes(rng.rand * 0.2) if rng.rand < 0.5
      end
      notes(0.6) # (all that waits has landed)
      expect_true_to_ear("seed #{seed}, #{log.last(12).inspect}", 0.3)
    end
  end

  ([RSpec.configuration.seed] + [1, 2, 3]).each_with_index do |seed, i|
    it "says what sounds through a random walk (seed #{i.zero? ? 'from RSpec' : seed})" do
      walk(seed, 14)
    end
  end

  it 'says what sounds through more random walks', :slow, render_budget: { seconds: 1600, reason: '60 walks of about 20 s' } do
    (100...160).each { |seed| walk(seed, 20) }
  end
end

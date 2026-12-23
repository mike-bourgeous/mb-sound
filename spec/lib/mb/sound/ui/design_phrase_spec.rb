# What `design` plays on a track with no clip while nothing else sounds: a
# phrase for its sound, in the session's key, until the first note from
# anywhere else (UI::Design::Phrase).
RSpec.describe(MB::Sound::UI::Design::Phrase, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }

  before do
    allow(MB::Sound::UI).to receive_messages(show: nil, off: nil)
    allow(MB::Sound).to receive(:attach_session_midi)
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_size: 800, realtime: false, raise_errors: true,
                                      transport: MB::Sound::Sequence::Transport.new(bpm: 120))
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @session.close
    MB::Sound.rewind
  end

  def run(code) = MB::Sound::Session.with_context(session: @session) { MB::Sound::Take.console_binding.eval(code) }

  SYNTH = '{ |c| c.synth(voices: 4) { |v| v.hz.saw * v.env(0.005, 0.1, 0.6, 0.1) * 0.2 } }'

  # A key pressed at +seconds+ on input 'K'.
  def key_at(seconds)
    @session.midi_in('K').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0x90, 60, 90], time: seconds.to_r), ev.parse([0x80, 60, 0], time: seconds.to_r + 1/2r), realtime: true))
  end

  it 'makes each style in the session key, the same every time, without drawing from the session\'s seeds' do
    [%i[c major], %i[fs minor], %i[d dorian]].each do |root, mode|
      MB::Sound::Session.with_context(session: @session) do
        MB::Sound.key(root, mode)
        seed = MB::Sound.keeping_random_state { MB::Sound.next_seed }
        scale = MB::Sound.scale
        described_class::STYLES.each_key do |style|
          made = described_class.make(style)
          notes = made.clip.events.map(&:value)
          expect(notes.length).to be_between(5, 64), style.to_s
          expect(made.clip.length).to be <= 8
          expect(made.clip.looping?).to eq(true)
          expect(made.clip.events.map(&:start).min).to eq(0), "#{style} starts late" # (heard at once)
          expect(described_class.make(style).clip.events).to eq(made.clip.events)
          next if %i[kick hits beat].include?(style)
          expect(notes.all? { |n| scale.include?(n) }).to eq(true), "#{style} leaves #{root} #{mode}: #{notes.uniq}"
          range = { chords: 40..72, line: 28..52, figure: 57..81, tune: 60..79 }.fetch(style)
          expect(notes.minmax.all? { |n| range.cover?(n) }).to eq(true), "#{style} plays #{notes.minmax}"
        end
        expect(MB::Sound.keeping_random_state { MB::Sound.next_seed }).to eq(seed)
      end
    end
  end

  it 'picks the style by name, else by how the envelope opens and holds' do
    style = ->(name, env) {
      run("track(:#{name}) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.env(#{env}) } }")
      described_class.style_of(name, nil, graph: -> { @session.arrangement.idle_graph(name) })
    }
    expect(style.(:bass, '1, 0.1, 1, 1')).to eq(:line)
    expect(style.(:slow, '0.8, 0.1, 1, 1')).to eq(:chords)
    expect(style.(:short, '0.002, 0.3, 0, 0.1')).to eq(:figure)
    expect(style.(:thing, '0.01, 0.1, 0.7, 0.1')).to eq(:tune)
    expect(described_class.style_of(:x, MB::Sound::L.kit.tr909)).to eq(:beat)
  end

  it 'plays until the first key anywhere, which ends it on its frame, outside the undo steps' do
    key_at(1.51)
    run("track(:bass) #{SYNTH}")
    r = run('design :bass')
    expect(r.to_s).to include('plays a bass line in C major on MAIN')
    steps = @session.undo_steps.length
    120.times { @session.process_buffer }
    stop = @session.journal.changes.find { |e| e.kind == :stop }
    expect([stop.subject, stop.lands.frame]).to eq([:bass, 72480])
    expect(@session.sounding_names).to eq([]) # (it rings out)
    expect(@session.undo_steps.length).to eq(steps)
    expect(@session.phrase_watched).to be_nil

    20.times { @session.process_buffer } # (the key is let go)
    # A phrase is no clip of the track's: designed again, it plays again
    expect(run('design :bass').to_s).to include('plays a bass line')
    expect(run('design :bass').to_s).to include('playing')
  end

  # (one synth: the phrase is its clip, and the key that ends it plays there)
  it 'leaves the synth to the keyboard that came along: the key that ends the phrase is heard' do
    key_at(1.51)
    run('track(:pad) { |c| c.synth(voices: 4) { |v| v.gate * v.number } }')
    run('track(:bass) { |c| c.synth(voices: 1) { |v| v.gate * v.number } }')
    run("arm :pad, input: 'K'")
    @session.process_buffer
    expect(run('design :bass').to_s).to include('plays a bass line', 'K plays :bass until design off')
    out = Array.new(130) { @session.process_buffer[0].dup }
    expect(out[0...80].map(&:max).max).to be > 0.01
    expect(out[95].minmax).to all(be_within(1e-4).of(60 * @session.master_gain))
    expect(out[-1].abs.max).to eq(0)
    expect(@session.arrangement.resting?(:bass)).to eq(true)
    expect(@session.arrangement.arm_problems).to eq([])

    # Everything stopped: designed again, the keys play it again
    run('stop :all, on: :now, fade: 0')
    @session.process_buffer
    run('design :bass')
    expect(@session.playing_after_queue?(:bass)).to eq(true)
    run('design off')
    @session.process_buffer
    expect(@session.keys_on?(:bass)).to eq(false)
    expect(@session.arrangement.lent_keys).to eq({})
  end

  it 'makes way for another player\'s start and for the next design\'s phrase' do
    run("track(:bass) #{SYNTH}")
    run("track(:lead) #{SYNTH}")
    run('design :bass')
    10.times { @session.process_buffer }
    expect(run('design :lead').to_s).to include('plays a tune')
    10.times { @session.process_buffer }
    expect(@session.sounding_names).to eq([:lead])
    run('bg :drums, seq(C2).n4.loop.tone.saw * 0.1, on: :beat')
    60.times { @session.process_buffer }
    expect(@session.sounding_names).to eq([:drums])
    start = @session.journal.changes.find { |e| e.subject == :drums }.lands.frame
    expect(@session.journal.changes.reverse.find { |e| e.subject == :lead && e.kind == :stop }.lands.frame).to eq(start)
  end

  it 'starts nothing while something else plays or a key is down, or on a track with a clip' do
    run("track(:bass) #{SYNTH}")
    run('bg :hum, 100.hz.sine * 0.1, on: :now')
    @session.process_buffer
    r = run('design :bass')
    expect(r.to_s).to include('plays nothing yet: the keys play it, or bg :bass, clip')
    expect(@session.sounding_names).to eq([:hum])

    run('stop :hum, on: :now, fade: 0')
    key_at(0.05)
    8.times { @session.process_buffer }
    expect(@session.held_notes.length).to eq(1)
    expect(run('design :bass').to_s).to include('nothing yet')

    40.times { @session.process_buffer }
    expect(run('design :bass, seq(E1).n4.loop').to_s).to include('plays its clip')
    expect(@session.phrase_watched).to be_nil
  end

  it 'replays: the phrase, and its end at the key that ended it' do
    key_at(1.51)
    take = MB::Sound::Take.new(session: @session)
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound::Session.with_context(session: @session) { ["track(:bass) #{SYNTH}", 'design :bass'].each { |l| take.line(l, b) } }
    130.times { out << @session.process_buffer[0].dup }
    live = SpecBuffers.join(out)
    expect(live[0...70000].abs.max).to be > 0.01
    expect(take.to_ruby).to include('[:phrase, :bass, :line]')
    [[800], [367, 368]].each do |sizes|
      got = []
      take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: sizes, tail: 0) { |m| got << m[0].dup }
      got = SpecBuffers.join(got)
      n = [got.length, live.length].min
      expect((got[0...n] - live[0...n]).abs.max).to be < (sizes == [800] ? 1e-9 : 1e-4)
    end
  end
end

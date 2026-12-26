require 'open3'

# A take replayed in a process of its own against what was heard live: a
# replay in the process that recorded finds its seed, its loaded files, and
# its counters already there, so it agrees with itself whatever the take
# forgot (takes-keep-1).
RSpec.describe(MB::Sound::Take, 'replayed in a fresh process') do
  root = File.expand_path('../../../../..', __dir__)

  # Types each of +lines+ into a console's take in a new process (a realtime
  # Session on a virtual clock, so `play` waits as it does for him), +gap+
  # seconds of sound apart, and writes the take and the mix.
  let(:performer) {
    <<~'PERFORM'
      require 'json'
      require 'mb-sound'
      require './spec/support/midi_list_source'
      take_path, mix_path, lines, gap = ARGV[0], ARGV[1], JSON.parse(ARGV[2]), ARGV[3].to_f
      MB::Sound.live = true
      session = MB::Sound::Session.use_output(MB::Sound::NullOutput.new(channels: 2, buffer_size: 800, sleep: :virtual)) && MB::Sound::Session.default
      session.master_gain = 0.5
      notes = JSON.parse(ARGV[4])
      unless notes.empty? # ([number, on, off] in whole notes: nobody's keyboard is opened)
        events = notes.flat_map { |n, on, off| [MB::Sound::MIDI::Event.parse([0x90, n, 90], time: on.to_r), MB::Sound::MIDI::Event.parse([0x80, n, 64], time: off.to_r)] }
        session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
      end
      take = MB::Sound::Take.current
      out = {} # (run frame each buffer ended on => left channel; the timeline stands still while nothing plays)
      session.add_tap { |mix| out[session.run_frame] ||= mix[0].to_a }
      b = MB::Sound::Take.console_binding
      lines.each do |line|
        code, stop = line.is_a?(Hash) ? line.values_at('code', 'stop') : line
        begin
          # (Ctrl-C after +stop+ seconds of sound)
          frames = 0
          tap = session.add_tap { |mix| (frames += mix[0].length) >= stop * 48000 && (stop = Float::INFINITY) && Thread.main.raise(Interrupt) } if stop
          take.line(code, b)
        rescue StandardError, ScriptError, Interrupt => e
          puts "live: #{e.class}: #{e.message}"
        ensure
          session.remove_tap(tap) if tap
        end
        MB::Sound::Internal.wait_audio(session, gap)
      end
      take.save(take_path)
      take.wait_for_saves
      session.close
      File.binwrite(mix_path, Marshal.dump(out))
    PERFORM
  }

  # Loads the take in another new process and renders it.
  let(:replayer) {
    <<~'REPLAY'
      load ARGV[0]
      at = 0
      out = {}
      MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| out[at += mix[0].length] = mix[0].to_a }
      File.binwrite(ARGV[1], Marshal.dump(out))
    REPLAY
  }

  def ruby(root, script, *args, seed: nil)
    path = tmp_path("#{SecureRandom.hex(4)}.rb")
    File.write(path, script)
    text, status = Open3.capture2e({ 'RANDOM_SEED' => seed }, RbConfig.ruby, '-r', 'bundler/setup', "-I#{root}/lib", path, *args, chdir: root)
    raise "#{status}: #{text}" unless status.success?
    text
  end

  # [live buffers, replayed buffers, the take's text, what the replay said]
  define_method(:both) do |lines, gap: 1.0, notes: [], seed: nil|
    take = tmp_path('take.rb')
    live = tmp_path('live.raw')
    again = tmp_path('again.raw')
    ruby(root, performer, take, live, JSON.generate(lines), gap.to_s, JSON.generate(notes), seed: seed)
    said = ruby(root, replayer, take, again)
    [Marshal.load(File.binread(live)), Marshal.load(File.binread(again)), File.read(take), said]
  end

  # The largest difference over the buffers both have.
  def difference(live, again, least: 100)
    both = live.keys & again.keys
    raise "#{both.length} buffers of #{live.length} and #{again.length} in common" if both.length < least
    raise 'nothing was heard' unless both.any? { |k| live[k].max > 0.01 }
    both.map { |k| live[k].zip(again[k]).map { |a, b| (a - b).abs }.max }.max
  end

  it "starts an armed track's resting synth from the seed it had" do
    live, again, = both(['track(:keys) { |c| c.hz.saw.rnd.lp4(900) * 0.2 }', 'arm :keys', 'bg :a, 110.hz.saw.rnd.at(-30.db), fade: 0'], notes: [[48, '1/2', '3/4'], [55, '1', '3/2']], seed: '7')
    expect(difference(live, again)).to be < 1e-6
  end

  it 'has the voices of a turned count join and leave on the frames they did (Synth::Growth)' do
    live, again, = both([
      'track(:lead) { |c| c.synth(voices: 4) { |v, i| v.hz.saw.lp4(per_voice(300.0..4000.0)) * v.amp_env }.at(-20.db) }; ' \
      'bg :lead, (seq([A3, E4]).n2 | seq([C3, E3, G3, B3, D4, F4]).n4).loop, on: :now',
      'turn :"lead/voices", 9', 'turn :"lead/voices", 3', 'undo', 'turn :"lead/voices", 12, on: :bar',
    ], gap: 0.7)
    expect(difference(live, again)).to eq(0)
  end

  # (a review's find, read-voices: the sound built again had 9 voices at once
  # live, and grew them late in the replay, whose lines run on the thread that
  # renders)
  it 'has them where the sound is built again as the count moves, by a line or at a bar, and with an LFO on it' do
    live, again, = both([
      'track(:lead, seq([C3, E3, G3], [D3, F3, A3]).n2.loop) { |c| c.synth(voices: 4) { |v, i| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.2, 0.6, 0.5) }.at(-20.db) }; bg :lead, on: :now',
      'turn :"lead/voices", 9', 'fx :lead, ->(s) { s.delay(0.1, feedback: 0.3) }', 'at_bar(3) { fx :lead, ->(s) { s.delay(0.2, feedback: 0.3) } }',
      'turn :"lead/voices", 0.7.hz.lfo.at(2..14)', '1', 'mute :lead', 'turn :"lead/voices", 6; unmute :lead', 'snap :a; turn :"lead/voices", 13',
      'recall :a, over: 1.n2', 'fx :lead, ->(s) { s.delay(0.1, feedback: 0.5) }',
    ], gap: 0.6)
    expect(difference(live, again)).to eq(0)
  end

  it 'draws the seeds a random audition drew, so what comes after it sounds as it did' do
    live, again, text, = both([
      'play 110.hz.saw.rnd.at(-180.db).until(1.beat)',
      'bg :a, 110.hz.saw.rnd.at(-12.db), fade: 0',
      "play 330.hz.saw.rnd.at(-180.db).until(1.beat); bg :b, 220.hz.triangle.rnd.at(-12.db), fade: 0",
      "play(lead = 660.hz.saw.rnd.at(-180.db).until(1.beat))\nbg :c, 440.hz.triangle.rnd.at(-12.db), fade: 0\nlevel :a, -6.db",
      'plot 110.hz.saw.rnd, samples: 80',
      'bg :d, 550.hz.saw.rnd.at(-20.db), fade: 0',
    ])
    expect(text).to include('play 110.hz.saw.rnd.at(-180.db)', 'level :a, -6.db')
    expect(difference(live, again)).to be < 1e-6
  end

  it 'takes back the same steps with undo after an audition, one that ended and one Ctrl-C stopped' do
    live, again, _, said = both([
      'bg :a, 110.hz.saw.at(-12.db), fade: 0',
      'bg :b, 220.hz.saw.at(-12.db), fade: 0',
      'play 330.hz.saw.at(-180.db).until(1.beat)',
      'undo on: :now',
      { code: 'play 330.hz.saw.at(-180.db)', stop: 0.3 },
      'undo 3, on: :now',
      'redo! on: :now',
    ])
    expect(said).not_to include("wasn't in the take")
    expect(difference(live, again)).to be < 1e-6
  end

  it 'plays only what played: not an audition stopped while it was built or refused, but a play in a render' do
    file = tmp_path('e.wav')
    live, again, _, said = both([
      'bg :a, 110.hz.saw.at(-12.db), fade: 0',
      'bg :b, 220.hz.saw.at(-12.db), fade: 0',
      "play 330.hz.saw.at(-20.db), fade: 'x'",
      'undo on: :now',
      'slow = -> { $slow && !Session.context.replaying? ? raise(Interrupt) : ($slow = 1; 330.hz.saw.at(-20.db)) }',
      { code: 'loop { play slow.() }', stop: 0.3 },
      "render('#{file}', seconds: 0.25, overwrite: true) { play 330.hz.saw.at(-20.db) }\nplay '#{file}'; bg :c, 440.hz.saw.at(-12.db), fade: 0",
    ])
    expect(said).not_to include("wasn't in the take")
    expect(said).not_to match(/rendered 0\.0/i)
    expect(MB::Sound.read(file)[0].length).to eq(12000)
    after = live.select { |k, _| k > live.keys.max - 40000 } # (the auditions here are heard, before this)
    expect(difference(after, again, least: 40)).to be < 1e-6
  end

  it 'plays a genre template as it was played, up to the Ctrl-C that stopped it, and what comes after', :slow do
    expect_script_warnings(/panic: stopped/)
    # (the first line has the output's queue full before the template's buses
    # are there.  A bus runs on while nothing plays, and a take doesn't say
    # how long that was, so :ambient's hiss began a few blocks further on in
    # its dice than in the replay wherever the render thread was quicker than
    # the setup: known, not play's)
    live, again, text, said = both(['play 0.constant.until(0.05), quiet: true', { code: 'play :ambient', stop: 5 }, 'bg :a, 110.hz.saw.rnd.at(-12.db), fade: 0', 'undo on: :now',
                                    { code: "play :ambient\nbg :b, 110.hz.saw.at(-12.db), fade: 0", stop: 3 }])
    expect(text).to match(/panic\n  RUBY\n  # from: Ctrl-C/)
    expect(said).not_to include("wasn't in the take")
    expect(difference(live, again)).to be < 1e-6
  end
end

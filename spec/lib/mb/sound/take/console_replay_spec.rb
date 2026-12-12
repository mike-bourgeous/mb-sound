require 'json'

# A take typed into real consoles (take-replay-1): the lines and times
# read from a saved take (Prism, never run) or a live take, the arms and
# their alternation, the typing pace, and the runs against a stand-in
# console (a small Ruby program printing the console's prompt and logging
# each line with its arrival time), plus one run of bin/sound.rb itself.
RSpec.describe(MB::Sound::Take::ConsoleReplay) do
  # A synthetic take as take.save_debug writes one: a tempo change, a
  # foreground ui line between two printed positions, a ui note, a play,
  # a line whose library write a replay skips
  let(:take_text) do
    <<~'TAKE'
      #!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 ruby
      # Replay of a live mb-sound take started 2026-12-11 10:00:00: 8 console lines.
      require 'mb-sound'

      MB::Sound::Take::Replay.new(
        bpm: 120,
        bar_length: 1r,
        ends: 6r,
        seconds: 12.0,
      ) do |r|
        r.line 0r, [], <<~'RUBY'
          latency :low
        RUBY
        # took 12 ms
        r.line 1/4r, [1/4r], <<~'RUBY'
          bg :a, 220.hz.triangle.at(-20.db).for(1.bar)
        RUBY
        # took 1.25 s
        # printed at 1r: Audio dropout on :low
        # skipped (foreground): ui :tiles
        # took 300 ms
        # printed at 2r: No audio dropouts for 10 s
        r.line 5/2r, [[11/4r, 5/2r]], <<~'RUBY'
          bpm 240
        RUBY
        # took <1 ms
        # skipped (foreground): ui.note 'hello'
        # skipped (foreground): play 440.hz
        # save skipped in replay (a replay does not write to your library): save :x, 1.constant
        r.line 3r, [], <<~'RUBY'
          save :x, 1.constant
        RUBY
        r.line 7/2r, [], <<~'RUBY'
          6 * 7
        RUBY
      end.main(ARGV, __FILE__)
    TAKE
  end

  let(:take_path) do
    tmp_path('take_synthetic.rb').tap { |p| File.write(p, take_text) }
  end

  describe '.entries' do
    it 'reads a saved take with Prism: its lines, times from positions at its tempo, and what is left out' do
      e = described_class.entries(take_path)
      expect(e.map(&:code).map(&:strip)).to eq(['latency :low', 'bg :a, 220.hz.triangle.at(-20.db).for(1.bar)', 'ui :tiles', 'bpm 240', "ui.note 'hello'", 'play 440.hz', 'save :x, 1.constant', '6 * 7'])
      expect(e.map(&:typed)).to eq([true, true, true, true, false, false, false, true])
      expect(e.map(&:reason)).to eq([nil, nil, nil, nil, 'a ui note', 'foreground', 'a library write', nil])
      # 120 BPM (2 s a whole note) until bpm 240 lands at 11/4 (1 s a whole
      # note after): 5/2 -> 5 s, 3 -> 5.5 + 0.25 = 5.75 s, 7/2 -> 6.25 s.
      # Foreground lines go halfway between the printed positions around
      # them (the ui line: 1r and 2r, 2 s and 4 s), or the lines around
      # them (the note: 5 s and 5.75 s; the play: the note and 5.75 s)
      expect(e.map(&:at)).to eq([0.0, 0.5, 3.0, 5.0, 5.375, 5.5625, 5.75, 6.25])
      expect(e.map(&:took)).to eq([0.012, 1.25, 0.3, 0.0005, nil, nil, nil, nil])
    end

    it 'types foreground lines and ui notes when asked' do
      e = described_class.entries(take_path, foreground: true, notes: true)
      expect(e.map(&:typed)).to eq([true, true, true, true, true, true, false, true])
    end

    it 'refuses what is not a take' do
      path = tmp_path('not_a_take.rb')
      File.write(path, "puts 1\n")
      expect { described_class.entries(path) }.to raise_error(ArgumentError, /not a take script/)
      expect { described_class.entries(tmp_path('missing.rb')) }.to raise_error(ArgumentError, /no take at/)
    end

    it 'times a live take by when each line began' do
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false)
      take = MB::Sound::Take.new(session: session)
      b = binding
      take.line('1 + 1', b)
      l = take.begin_line('ui :tiles')
      take.end_line
      take.finish_line(l)
      l = take.begin_line("ui.note 'x'")
      take.end_line
      take.finish_line(l)
      take.line('2 + 2', b)
      take.lines.zip([100.0, 101.5, 102.0, 104.25]).each { |line, t| line.started = t }
      e = described_class.entries(take)
      expect(e.map(&:code)).to eq(['1 + 1', 'ui :tiles', "ui.note 'x'", '2 + 2'])
      expect(e.map(&:at)).to eq([0.0, 1.5, 2.0, 4.25])
      expect(e.map(&:typed)).to eq([true, true, false, true])
    ensure
      session&.close
    end

    # take-typed-at-1: a saved take's positions can't say when lines were
    # typed while the timeline stood still (576 s of 612 s in a first
    # latency take), so save_debug writes `# typed at` and the reader uses it
    it 'reads `# typed at` when every line has one, idle time included' do
      text = take_text.gsub(/^  # took .*\n/) { |l| "  # typed at #{format('%.2f', 7.5 + $`.scan(/^  # took /).length * 100)} s\n#{l}" }
      text = text.sub("    6 * 7\n  RUBY\n", "    6 * 7\n  RUBY\n  # typed at 900.25 s\n")
      %w[ui.note play].each { |w| text = text.sub(/^(  # skipped \(foreground\): #{Regexp.escape(w)}.*\n)/) { "#{$1}  # typed at #{w == 'play' ? 410 : 400}.00 s\n" } }
      text = text.sub("    save :x, 1.constant\n  RUBY\n", "    save :x, 1.constant\n  RUBY\n  # typed at 500.00 s\n")
      path = tmp_path('take_typed.rb')
      File.write(path, text)
      e = described_class.entries(path)
      expect(e.map(&:code).map(&:strip)).to eq(['latency :low', 'bg :a, 220.hz.triangle.at(-20.db).for(1.bar)', 'ui :tiles', 'bpm 240', "ui.note 'hello'", 'play 440.hz', 'save :x, 1.constant', '6 * 7'])
      expect(e.map(&:at)).to eq([0.0, 100.0, 200.0, 300.0, 392.5, 402.5, 492.5, 892.75])
      expect(e.map(&:took)).to eq([0.012, 1.25, 0.3, 0.0005, nil, nil, nil, nil])
      expect(e.map(&:reason)).to eq([nil, nil, nil, nil, 'a ui note', 'foreground', 'a library write', nil])

      # One line without it: the positions for all, as before
      File.write(path, text.sub("  # typed at 900.25 s\n", ''))
      expect(described_class.entries(path).map(&:at)).to eq([0.0, 0.5, 3.0, 5.0, 5.375, 5.5625, 5.75, 6.25])
    end

    it 'round-trips the times of a live take with the timeline stopped through take.save_debug' do
      clock = [1000.0]
      allow(MB::U).to receive(:clock_now) { clock[0] }
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false)
      take = MB::Sound::Take.new(session: session)
      b = binding
      clock[0] += 3.217
      take.line('1 + 1', b)
      [[41.5, 'ui :tiles'], [120.004, "ui.note 'x'"]].each do |dt, code|
        clock[0] += dt # (idle: nothing plays, the timeline stands still)
        l = take.begin_line(code)
        clock[0] += 0.02
        take.end_line
        take.finish_line(l)
      end
      clock[0] += 0.333
      take.line('2 + 2', b)
      live = described_class.entries(take)
      expect(live.map(&:at)).to match([0.0, be_within(1e-9).of(41.5), be_within(1e-9).of(161.524), be_within(1e-9).of(161.877)])

      path = tmp_path('take_debug.rb')
      File.write(path, take.to_ruby(printed: true))
      expect(File.read(path).scan(/^  # typed at (.*)$/).flatten).to eq(['3.22 s', '44.72 s', '164.74 s', '165.09 s'])
      saved = described_class.entries(path)
      expect(saved.map { _1.code.strip }).to eq(live.map(&:code)) # (heredocs end with a newline)
      expect(saved.map(&:typed)).to eq(live.map(&:typed))
      saved.zip(live).each { |s, l| expect(s.at).to be_within(0.011).of(l.at) }

      # Without the comments (take.save), the stopped timeline puts every
      # line at its start
      File.write(path, take.to_ruby)
      expect(described_class.entries(path).map(&:at)).to eq([0.0, 0.0, 0.0, 0.0])
    ensure
      session&.close
    end
  end

  describe '.arms' do
    it 'reads MB_SOUND_CONSOLE_YIELD values, NAME=VALUE settings, and both joined by +' do
      a = described_class.arms('0,on,all')
      expect(a.map(&:label)).to eq(%w[0 on all])
      expect(a.map(&:env)).to eq([{ 'MB_SOUND_CONSOLE_YIELD' => '0' }, { 'MB_SOUND_CONSOLE_YIELD' => nil }, { 'MB_SOUND_CONSOLE_YIELD' => 'all' }])
      expect(described_class.arms([0, :on, 'all+RUBY_THREAD_TIMESLICE=4', 'MB_SOUND_YJIT=0']).map(&:env).last(2)).to eq(
        [{ 'MB_SOUND_CONSOLE_YIELD' => 'all', 'RUBY_THREAD_TIMESLICE' => '4' }, { 'MB_SOUND_YJIT' => '0' }])
      expect(described_class.arms(slow: { RUBY_THREAD_TIMESLICE: 4 }).first).to eq(described_class::Arm.new(label: 'slow', env: { 'RUBY_THREAD_TIMESLICE' => '4' }))
    end

    it 'names what it could not read' do
      expect { described_class.arms('0,0') }.to raise_error(ArgumentError, /0 given twice/)
      expect { described_class.arms('a b') }.to raise_error(ArgumentError, /NAME=VALUE/)
      expect { described_class.arms('1X=2') }.to raise_error(ArgumentError, /variable names/)
      expect { described_class.arms('') }.to raise_error(ArgumentError, /none given/)
      expect { described_class.new(take_path, rounds: 0) }.to raise_error(ArgumentError, /rounds/)
      expect { described_class.new(take_path, output: :speakers) }.to raise_error(ArgumentError, /null_device/)
      expect { described_class.new(take_path, arm: '0') }.to raise_error(ArgumentError, /Unknown console replay options: arm/)
    end
  end

  it 'types at the seeded pace: the same keys and intervals for a seed, near 1 / cps' do
    r = described_class.new(take_path, cps: 10, jitter: 0.25, seed: 3)
    e = r.entries[1]
    keys, iv = r.keys_for(e)
    expect(keys).to eq("bg :a, 220.hz.triangle.at(-20.db).for(1.bar)\r")
    expect(iv.length).to eq(keys.length)
    expect(iv).to all(be_between(0.075, 0.125))
    expect((iv.sum / iv.length)).to be_within(0.01).of(0.1)
    expect(described_class.new(take_path, cps: 10, jitter: 0.25, seed: 3).keys_for(e)[1]).to eq(iv)
    expect(described_class.new(take_path, cps: 10, jitter: 0.25, seed: 4).keys_for(e)[1]).not_to eq(iv)
    # (a line of several lines: Enter between them; tabs as spaces, which
    # would complete)
    multi = e.with(code: "x = [\n\t1,\n]\n")
    expect(r.keys_for(multi)[0]).to eq("x = [\r  1,\r]\r")
  end

  it 'caps long pauses with max_gap' do
    r = described_class.new(take_path, max_gap: 1.0)
    expect(r.entries.map(&:at)).to eq([0.0, 0.5, 1.5, 2.5, 2.875, 3.0625, 3.25, 3.75])
  end

  # A stand-in console: the prompt bin/sound.rb prints, each line logged
  # with its arrival time; `dropouts :stop` writes a probe report where the
  # real probe would, `take.save_debug` the take, `exit` ends it
  def fake_console(log)
    path = tmp_path('fake_console.rb')
    File.write(path, <<~'RUBY')
      require 'json'
      require 'fileutils'
      log = File.open(ENV.fetch('FAKE_LOG'), 'a')
      log.sync = true
      log.puts JSON.dump(start: true, yield: ENV['MB_SOUND_CONSOLE_YIELD'], other: ENV['FAKE_ARM'], pwd: Dir.pwd, tmp: ENV['MB_SOUND_CHECKOUT_TMP'], level: ENV['MB_SOUND_LEVEL_CHECK'], output: ENV['OUTPUT_TYPE'])
      $stdout.sync = true
      n = 1
      loop do
        print "fake.rb [#{n}] :verse MB::Sound(0) > "
        line = $stdin.gets or break
        log.puts JSON.dump(t: Process.clock_gettime(Process::CLOCK_MONOTONIC), line: line.chomp)
        n += 1
        case line.chomp
        when 'dropouts :stop'
          dir = File.join(ENV.fetch('MB_SOUND_CHECKOUT_TMP'), 'dropout_probe')
          FileUtils.mkdir_p(dir)
          File.write(File.join(dir, 'console-1.json'), JSON.dump(meta: { output: 'fake', profile: 'low', seconds: 3.0 },
            summary: { dropouts: 2, underruns_traced: 2, causes: { gc: 1, gvl: 1 }, render_ms: { max: 3.5, p99: 2.0 },
                       gvl_waits: { count: 3, by: { main: 1.5, ui: 0.5 }, longest: [{ ms: 1.25, t_s: 1.0, holder: 'main' }] },
                       gc: { collections: 4, majors: 1, ms: 20.0, longest_ms: 9.0 }, yjit_ms: 12.5 }))
        when /\Atake\.save_debug "(.*)"\z/
          File.write($1, "# a take\n")
        when 'exit'
          break
        end
        puts '=> ok'
      end
    RUBY
    [RbConfig.ruby, '--disable-gems', path]
  end

  # [[first row (the console's start), its line rows], ...] per console
  def fake_runs(log)
    rows = File.readlines(log).map { |l| JSON.parse(l) }
    starts = rows.each_index.select { |i| rows[i]['start'] }
    starts.zip(starts.drop(1) + [rows.length]).map { |a, b| [rows[a], rows[(a + 1)...b]] }
  end

  it 'types each line at its time, in order, and tables what the probe saw' do
    log = tmp_path('fake.log')
    out = tmp_path('out')
    printed = StringIO.new
    result = described_class.new(take_path, out: out, cps: 200, max_gap: 0.6, output: :null, command: fake_console(log), env: { 'FAKE_LOG' => log },
                                 tail: 0.2, io: printed).run
    expect(result.runs.map { |x| x[:error] }).to eq([nil])
    (start, rows), = fake_runs(log)
    dir = File.join(out, 'run01-on')
    expect(File.realpath(start['pwd'])).to eq(File.realpath(dir))
    expect(start.values_at('tmp', 'level', 'output')).to eq([File.join(dir, 'checkout_tmp'), '0', 'null'])
    expect(File.exist?(File.join(dir, 'take.rb'))).to eq(true)
    expect(File.exist?(File.join(dir, 'screen.txt'))).to eq(true)
    expect(Dir.children(out).sort).to eq(%w[console_replay.json run01-on])

    # The lines in order: the probe, the take's typed lines, then the
    # probe's stop, the console's own take, exit
    expect(rows.map { |l| l['line'] }).to eq(['dropouts stacks: 0.005', 'latency :low', 'bg :a, 220.hz.triangle.at(-20.db).for(1.bar)', 'ui :tiles', 'bpm 240', '6 * 7',
                                              'dropouts :stop', "take.save_debug #{File.join(dir, 'take.rb').inspect}", 'exit'])
    # Each at its time (gaps capped at 0.6 s: 0, 0.5, 1.1, 1.7, 2.95; 200
    # keys a second, so each line's keys fit before its time), measured
    # from the first line's arrival
    t = rows[1..5].map { |l| l['t'] }
    expect(t.map { |v| v - t[0] }).to match([0.0, be_within(0.1).of(0.5), be_within(0.1).of(1.1), be_within(0.1).of(1.7), be_within(0.1).of(2.95)])
    expect(result.runs[0][:lines].map { |l| l[:late] }).to all(be < 0.1)

    # The table and the JSON
    p = result.runs[0][:probe]
    expect(p.slice(:dropouts, :gvl_waits, :gvl_ms, :gvl_longest_ms, :gvl_longest_holder, :render_max_ms, :gc_collections, :gc_ms, :yjit_ms)).to eq(
      dropouts: 2, gvl_waits: 3, gvl_ms: 2.0, gvl_longest_ms: 1.25, gvl_longest_holder: 'main', render_max_ms: 3.5, gc_collections: 4, gc_ms: 20.0, yjit_ms: 12.5)
    text = result.to_s
    expect(text).to include('dropouts', 'causes: gc 1, gvl 1', 'Dropout causes and GVL holders', 'GVL: main 1.5, ui 0.5', 'Still varies')
    expect(text.lines.grep(/\A1 /).length).to eq(1)
    json = JSON.parse(File.read(result.json))
    expect(json['summary'].map { |x| [x['arm'], x['dropouts']] }).to eq([['on', [2]]])
    expect(json['options']).to include('rounds' => 1, 'lines' => 8, 'typed' => 5, 'seed' => 1)
    expect(printed.string).to include('Console replay: 5 of 8 lines typed', 'run 1/1: on (round 1)')
  end

  it 'starts a console per arm and round, arms alternating, each with its settings and folder' do
    log = tmp_path('fake.log')
    out = tmp_path('out')
    result = described_class.new(take_path, arms: 'off+FAKE_ARM=1,all', rounds: 2, out: out, cps: 400, max_gap: 0.02, command: fake_console(log),
                                 env: { 'FAKE_LOG' => log }, tail: 0, quiet: true).run
    expect(result.runs.map { |x| x[:arm] }).to eq(%w[off+FAKE_ARM=1 all off+FAKE_ARM=1 all])
    expect(result.runs.map { |x| x[:error] }).to all(be_nil)
    runs = fake_runs(log)
    expect(runs.map { |st, _| st.values_at('yield', 'other') }).to eq([['off', '1'], ['all', nil], ['off', '1'], ['all', nil]])
    expect(runs.map { |st, _| File.basename(st['pwd']) }).to eq(%w[run01-off_FAKE_ARM_1 run02-all run03-off_FAKE_ARM_1 run04-all])
    expect(runs.map { |_, rows| rows.length }).to all(eq(9))
    expect(Dir.children(out).sort).to eq(%w[console_replay.json run01-off_FAKE_ARM_1 run02-all run03-off_FAKE_ARM_1 run04-all])
    json = JSON.parse(File.read(result.json))
    expect(json['summary'].map { |x| [x['arm'], x['dropouts']] }).to eq([['off+FAKE_ARM=1', [2, 2]], ['all', [2, 2]]])
  end

  it 'keeps the runs done before a Ctrl-C' do
    r = described_class.new(take_path, arms: '0,all', out: tmp_path('out'), quiet: true)
    done = { arm: '0', round: 1, lines: [], late_max_s: nil, probe: { dropouts: 1, causes: {}, gvl_waits: 0, gvl_ms: 0.0, gvl_by: {}, render_max_ms: 2.0, gc_collections: 0, gc_majors: 0, gc_ms: 0.0 }, error: nil }
    calls = 0
    allow(r).to receive(:run_one) { (calls += 1) == 1 ? done : raise(Interrupt) }
    result = r.run
    expect(result.runs).to eq([done])
    expect(result.to_s).to include('Stopped by Ctrl-C during run 2 of 2: the table has the 1 before it.')
    expect(JSON.parse(File.read(result.json))['runs'].length).to eq(1)
  end

  it 'reports a console that never prompts and goes on' do
    path = tmp_path('silent.rb')
    File.write(path, "$stdin.gets\n")
    r = described_class.new(take_path, command: [RbConfig.ruby, '--disable-gems', path], start_timeout: 0.5, out: tmp_path('out'), quiet: true)
    result = r.run
    expect(result.runs.map { |x| x[:error] }).to eq(['no prompt within 0.5 s'])
    expect(result.to_s).to include('failed: no prompt within 0.5 s')
  end

  it 'replays a live take from take.replay(console: true), a saved one with a path' do
    log = tmp_path('fake.log')
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false)
    take = MB::Sound::Take.new(session: session)
    take.line('1 + 1', binding)
    take.line('2 + 2', binding)
    take.lines.zip([10.0, 10.5]).each { |line, t| line.started = t }
    result = take.replay(console: true, command: fake_console(log), env: { 'FAKE_LOG' => log }, cps: 40, tail: 0, out: tmp_path('live'), quiet: true)
    expect(result.runs.map { |x| x[:lines].map { |l| l[:code] } }).to eq([['1 + 1', '2 + 2']])
    result = take.replay(take_path, console: true, command: fake_console(log), env: { 'FAKE_LOG' => log }, cps: 400, tail: 0, max_gap: 0.05, out: tmp_path('saved'), quiet: true)
    expect(result.runs[0][:lines].length).to eq(5)
    expect { take.replay(take_path) }.to raise_error(ArgumentError, /console: true/)
    expect { take.replay(rounds: 2) }.to raise_error(ArgumentError, /only with console: true/)
  ensure
    session&.close
  end

  # The real console: bin/sound.rb on a pty, its prompt found in the plain
  # console and in the tiles' REPL pane
  it 'types a take into bin/sound.rb and reads its dropout probe' do
    out = tmp_path('real')
    result = described_class.new(take_path, out: out, output: :null, cps: 40, max_gap: 0.5, tail: 0.5, quiet: true).run
    run = result.runs[0]
    expect(run[:error]).to be_nil, File.read(File.join(run[:dir], 'screen.txt'))
    expect(run[:lines].map { |l| l[:code] }).to eq(['latency :low', 'bg :a, 220.hz.triangle.at(-20.db).for(1.bar)', 'ui :tiles', 'bpm 240', '6 * 7'])
    expect(run[:exit]).to include('exit 0')
    expect(run[:probe][:json]).to start_with(File.join(run[:dir], 'checkout_tmp', 'dropout_probe'))
    expect(run[:probe]).to include(:dropouts, :gvl_waits, :render_max_ms, :gc_collections)
    # The console's own take, autosave, and history stay in the run's folder
    expect(File.read(File.join(run[:dir], 'take.rb'))).to include('6 * 7', '# skipped (foreground): ui :tiles')
    expect(Dir.glob(File.join(run[:dir], 'checkout_tmp', 'takes', 'autosave_*.rb'))).not_to be_empty
    expect(File.read(File.join(run[:dir], 'checkout_tmp', 'pry_history'))).to include('6 * 7')
  end
end

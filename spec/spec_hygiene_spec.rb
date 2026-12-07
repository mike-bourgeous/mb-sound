# Patterns that made specs slow without testing anything more, kept out of
# the code (test-speed-2; see the Testing paragraph of CLAUDE.md).
RSpec.describe('spec hygiene') do
  root = File.expand_path('..', __dir__)
  files = Dir.chdir(root) { Dir['{lib,bin,spec}/**/*.rb'] - Dir['spec/test_data/**/*.rb'] }

  # [pattern, why, what to write instead]
  rules = [
    [
      /\.(reduce|inject)\(\s*:concatenate\s*\)/,
      'joins buffers in quadratic time (each step copies the growing result: 12000 64-sample buffers took 2.2 s)',
      'SpecBuffers.join(list) in specs, first.concatenate(*rest) in lib',
    ],
    [
      # (fixes-16: library/drum_beats_spec compared a set saved twice as
      # text, a flake whenever the two saves fell in different seconds)
      /expect\((?:MB::Sound::)?(?:io|GraphIO)\.dump\([^()]*(?:\([^()]*\)[^()]*)*\)\)\.to eq\(/,
      'compares a document saved now with another as text, saved: stamps included (they differ when the saves fall in different seconds)',
      "compare both without the stamp: text.sub(/saved: \"[^\"]*\"/, '') (see rack_documents_spec's without_saved)",
    ],
  ]

  rules.each do |pattern, why, instead|
    it "has no #{pattern.source} (#{why})" do
      hits = files.flat_map { |f|
        File.foreach(File.join(root, f)).with_index(1).filter_map { |line, n| "#{f}:#{n}" if !line.lstrip.start_with?('#') && line.match?(pattern) }
      }
      expect(hits).to eq([]), "#{hits.join("\n")}\n#{why}; write #{instead}"
    end
  end

  # (fixes-17: perf_spec's `wait_until { acks >= 3 }` ran out its 5 s on
  # every run, silently, and under load the next wait did too, leaving a
  # nil that failed far from the cause.)
  it 'has no bare wait_until statement (a timeout that goes unnoticed)' do
    hits = files.flat_map { |f|
      next [] if f == 'spec/support/ui_helpers.rb' # (its wait helpers return the wait's value to their callers)

      File.read(File.join(root, f)).each_line.with_index(1).filter_map { |line, n| "#{f}:#{n}" if line.match?(/^\s*wait_until\s*(\(|\{|do\b)/) }
    }
    expect(hits).to eq([]), "#{hits.join("\n")}\na wait whose result nobody reads times out silently; " \
                            'write wait_until!(what) { } (WaitHelpers: raises on timeout) or expect(wait_until { }).to eq(true), why'
  end

  # (fixes-18: seven device and JACK spec files had a wait_until of their
  # own, each returning silently on timeout and out of the rule above.)
  it 'has no wait_until of its own outside WaitHelpers' do
    hits = files.flat_map { |f|
      next [] if f == 'spec/support/wait_helpers.rb'

      File.read(File.join(root, f)).each_line.with_index(1).filter_map { |line, n| "#{f}:#{n}" if line.match?(/^\s*def\s+(self\.)?wait_until!?\b/) }
    }
    expect(hits).to eq([]), "#{hits.join("\n")}\na copy of wait_until goes around the rule for bare waits; use WaitHelpers' wait_until!(what, timeout:, poll:) { }"
  end

  # (fixes-25: a pty spec's Process.wait after typing `exit` into a child
  # that never exits hangs its example until the run's outer timeout,
  # which reads as "0 failures".)
  it 'has no wait for a pty child without a timeout' do
    hits = files.flat_map { |f|
      text = File.read(File.join(root, f))
      next [] unless f.start_with?('spec/') && text.include?('PTY.')

      lines = text.lines
      lines.each_with_index.filter_map { |line, i|
        next if line.lstrip.start_with?('#') || line.include?('WNOHANG')
        next unless line.match?(/\bProcess\.wait2?\b/)
        # (after a KILL, in an ensure: it returns at once)
        next if line.match?(/\brescue nil\b/) || (i > 0 && lines[i - 1].include?('Process.kill(:KILL'))

        "#{f}:#{i + 1}"
      }
    }
    expect(hits).to eq([]), "#{hits.join("\n")}\na child that never exits hangs the example with no failure; " \
                            "write wait_for_exit(pid, 'what') (WaitHelpers: kills it and raises after a timeout)"
  end

  # A constant assigned in a spec file's describe block is a top-level
  # constant: two files using one name warn "already initialized
  # constant" whenever both load (wire-1's SIZES, editability-1's ENTRIES,
  # 2026-11-02).  Give spec constants names unique to their file.
  it 'has no constant name assigned in two spec files' do
    defs = Hash.new { |h, k| h[k] = [] }
    Dir.chdir(root) { Dir['spec/**/*_spec.rb'] }.each do |f|
      top = nil # the top-level construct the line is in (a module's constants are its own)
      File.foreach(File.join(root, f)) do |line|
        top = Regexp.last_match(1) if line.match(/\A(module|class|RSpec\.describe|describe)\b/)
        (m = line.match(/\A {2}([A-Z][A-Z0-9_]*)\s*=[^=~]/)) && top != 'module' && top != 'class' && defs[m[1]] << f
      end
    end
    dupes = defs.select { |_, fs| fs.uniq.length > 1 }.map { |c, fs| "#{c}: #{fs.uniq.join(', ')}" }
    expect(dupes).to eq([]), dupes.join("\n")
  end

  # fork_script runs bin/ scripts inside a fork of the spec process, so a
  # script's top-level constant meets every spec constant already loaded:
  # omnibus19's mastering_chain_effect_spec RATE made bin/phase_synth.rb's
  # RATE warn in the batch 30 smoke run (2026-11-11).
  it 'has no spec constant named like a bin/ script constant' do
    bin = Hash.new { |h, k| h[k] = [] }
    Dir.chdir(root) { Dir['bin/**/*.rb'] }.each do |f|
      File.foreach(File.join(root, f)) { |line| (m = line.match(/\A([A-Z][A-Z0-9_]*)\s*=[^=~]/)) && bin[m[1]] << f }
    end
    hits = []
    Dir.chdir(root) { Dir['spec/**/*_spec.rb'] }.each do |f|
      top = nil
      File.foreach(File.join(root, f)) do |line|
        top = Regexp.last_match(1) if line.match(/\A(module|class|RSpec\.describe|describe)\b/)
        m = line.match(/\A {0,2}([A-Z][A-Z0-9_]*)\s*=[^=~]/)
        hits << "#{m[1]}: #{f} and #{bin[m[1]].uniq.join(', ')}" if m && top != 'module' && top != 'class' && bin.key?(m[1])
      end
    end
    expect(hits).to eq([]), "#{hits.join("\n")}\nGive the spec's constant a name unique to its file"
  end

  # fixes-24: outputs on miniaudio's null sound card, JACK, or PipeWire
  # pull on the wall clock, so a loaded machine makes them drop out, and
  # their queue rule says so in a warning (output_open_guard_spec's :low
  # startup dropout and pipewire_period_spec's children failed a merge
  # gate).  A spec file playing on one keeps the notices out (adaptive:
  # false, AUDIO_ADAPTIVE=0) or lets its children print them
  # (allow_queue_notices), or says here why it needs neither.
  it 'keeps the output queue\'s dropout notices out of specs that play on a wall-clock device' do
    plays = /AUDIO_BACKEND'\]\s*=\s*'null'|'AUDIO_BACKEND'\s*=>\s*'null'|AUDIO_BACKEND=null|backends: \[:(null|jack)\]|PipeWireDummy\.(run|start)_ruby/
    handled = /adaptive: false|AUDIO_ADAPTIVE|allow_queue_notices|expect_script_warnings\(.*output queue/
    exempt = {
      'spec/bin/audio_load_check_spec.rb' => 'plays at :safe and a 200 ms queue, already the most an adaptive queue grows to',
      'spec/bin/midi_check_spec.rb' => 'lists the audio backends; opens no output',
      'spec/bin/record_spec.rb' => 'records from the null capture device into a file; opens no output',
      'spec/lib/mb/sound/device_input_spec.rb' => 'inputs only',
      'spec/lib/mb/sound/device_report_spec.rb' => 'never writes: the queue rule runs only in DeviceOutput#write',
    }
    missing = Dir.chdir(root) { Dir['spec/**/*_spec.rb'] }.sort.filter_map { |f|
      text = File.read(File.join(root, f))
      f if text.match?(plays) && !text.match?(handled) && !exempt.key?(f)
    }
    expect(missing).to eq([]), "#{missing.join("\n")}\nplays on a wall-clock device: pass adaptive: false or set AUDIO_ADAPTIVE=0 " \
                               '(in process), call allow_queue_notices (children), or list the file here with a reason'
    stale = exempt.keys.reject { |f| File.exist?(File.join(root, f)) && File.read(File.join(root, f)).match?(plays) }
    expect(stale).to eq([]), "no longer plays on a device: #{stale.join(', ')}"
  end

  # omnibus12: set state left in the default Session reached later
  # examples (support/session_guard.rb; spec_helper closes such a Session
  # before every example)
  it 'names set state a Session holds, for the default Session guard' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: :virtual), realtime: false)
    expect(SessionGuard.leftovers(s)).to be_nil
    s.arrangement.track(:lead) { |c| c.tone.triangle * c.amp_env }
    s.arrangement.scene(:intro, lead: MB::Sound.seq(MB::Sound::C4).n4)
    expect(SessionGuard.leftovers(s)).to eq('tracks :lead; scenes :intro; names :lead (track)')
    # (as the default Session: its output opened too)
    expect(SessionGuard.leftovers(s, state: true)).to eq('tracks :lead; scenes :intro; names :lead (track); its output opened (MB::Sound::NullOutput)')
    s.close
    expect(SessionGuard.leftovers(s)).to be_nil
  end

  # fixes-16: a screen's Space paused the default Session's transport, and
  # a later example's at_bar block in that Session never ran
  it 'names a paused transport and an opened output, for the default Session guard' do
    s = MB::Sound::Session.new(realtime: false)
    expect(SessionGuard.leftovers(s, state: true)).to be_nil # (not opened by making it)
    s.pause_transport
    s.process_buffer(16)
    expect(SessionGuard.leftovers(s, state: true)).to eq("the transport paused; its output opened (#{s.output.class})")
    expect(SessionGuard.leftovers(s)).to be_nil # (not the default Session)
  ensure
    s&.close
  end
end

require 'json'
require 'fileutils'
require 'shellwords'
require_relative '../support/module_writer'

# Runs every script converted to the script runner (see
# MB::Sound::ScriptRunner) with --help and with a short render, checking that
# each one starts, parses its options, and writes a file.  Renders run as
# real processes; --help runs in a fork of the spec process (see ForkScript)
# for scripts that also render here, saving ~0.7 s of startup each.
RSpec.describe('script runner scripts', :smoke) do
  # The real-process renders run a few at a time (see SmokeRuns), started
  # before the examples, each checked by its own example
  runs = SmokeRuns.new(File.join(SpecTmp::ROOT, 'smoke_runs'))
  out_dir = File.join(SpecTmp::ROOT, 'smoke_out')
  infile = File.join(out_dir, 'smoke_effect_input.flac')
  play_mod = File.join(out_dir, 'smoke_play.mod') # (bin/play.rb's module, written below)
  replay_take = File.join(out_dir, 'smoke_take.rb') # (bin/ui_bench.rb --take's synthetic take, written below)
  shared_env = { 'MB_SOUND_CHECK_SHARED' => '1' } # (as the around hook below sets for the forks)

  before(:context) do
    FileUtils.mkdir_p(out_dir)
    # (-12 dB: effect scripts play at 0 dB, and dry + wet (flanger, ping
    # pong) went over full scale with 0.5, which renders warn about)
    MB::Sound.write(infile, [220.hz.saw.at(0.25).sample(4800), 330.hz.saw.at(0.25).sample(4800)], sample_rate: 48000, overwrite: true)
    w = ModuleWriter
    w.mod(play_mod, samples: [{ name: 'saw', data: w.saw(2000), loop: [1000, 2000] }],
                    patterns: [w.pattern(4, { [0, 0] => { note: 60, sample: 1 }, [8, 1] => { note: 67, sample: 1 } })], orders: [0])
    File.write(replay_take, <<~'TAKE')
      require 'mb-sound'
      MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, ends: 2r, seconds: 4.0) do |r|
        r.line 0r, [0r], <<~'RUBY'
          bg :a, 220.hz.triangle.at(-20.db).for(1.bar)
        RUBY
        # skipped (foreground): ui :tiles
        r.line 1r, [], <<~'RUBY'
          6 * 7
        RUBY
      end.main(ARGV, __FILE__)
    TAKE
    # Longest first (the full drums_808 render, the granular song)
    keys = SmokeRuns.selected_keys
    first = keys.select { |k| k.include?('full') || k.include?('granular') }
    runs.start(first + (keys - first))
  end

  after(:context) { runs.stop }

  # Scripts here check that no node modifies a buffer a Tee shares among
  # its branches (see GraphNode::Tee.shared_check), raising if one does
  around(:each) do |example|
    old_env = ENV['MB_SOUND_CHECK_SHARED']
    old_check = MB::Sound::GraphNode::Tee.shared_check
    ENV['MB_SOUND_CHECK_SHARED'] = '1'
    MB::Sound::GraphNode::Tee.shared_check = :raise
    example.run
  ensure
    ENV['MB_SOUND_CHECK_SHARED'] = old_env
    MB::Sound::GraphNode::Tee.shared_check = old_check
  end

  # Script => extra arguments for a short render
  songs = {
    'bin/songs/acid_song.rb' => ['--bars', '0.5', '-F', 'lp4'],
    'bin/songs/antialias_song.rb' => ['--bars', '0.5'],
    'bin/songs/bouncing_ball.rb' => ['--bars', '0.5'],
    'bin/songs/critters.rb' => ['--bars', '0.5', '--binaural', '-s', '2'],
    'bin/songs/drums_808.rb' => ['--bars', '0.5', '-c', '12'],
    'bin/songs/drums_909.rb' => ['--bars', '0.5', '-s', '4'],
    'bin/songs/even_more_cowbell.rb' => ['--bars', '0.5', '-F', '2'],
    'bin/songs/feedback_song.rb' => ['--bars', '0.5', '-e', '0.7'],
    'bin/songs/generative_blur.rb' => ['--bars', '0.5', '-m', 'both', '-u', '0.4', '-t', 'slow', '-C', '0.5'],
    'bin/songs/generative_demo.rb' => ['--bars', '0.5', '-s', '3', '-u', '0.3'],
    'bin/songs/generative_steer.rb' => ['--bars', '0.5', '-s', '3'],
    'bin/songs/endless.rb' => ['--bars', '0.5', '-s', '3', '--plan', '4'],
    # (a generated jungle song: the short-form path plays in the golden set's ambient, techno, and house pieces)
    'bin/songs/genre_demo.rb' => ['--bars', '0.5', '-G', 'jungle', '-E', 'song', '-S', '2', '-A', '3'],
    'bin/songs/granular_song.rb' => ['--bars', '0.5', '-d', '0.5'],
    'bin/songs/kit_builder.rb' => ['--bars', '0.5', '-s', '0'],
    'bin/songs/loop_church.rb' => ['--bars', '0.5', '-S', '0.6'],
    'bin/songs/memory_card.rb' => ['--bars', '0.5', '-C', '-2'],
    'bin/songs/midi_transforms_song.rb' => ['--bars', '0.5', '-s'],
    'bin/songs/node_graph_benchmark.rb' => ['--bars', '0.5'],
    'bin/songs/node_graph_grit.rb' => ['--bars', '0.5'],
    'bin/songs/night_bus_set.rb' => ['--bars', '0.5', '-c', '900'],
    'bin/songs/night_bus_flow.rb' => ['--bars', '0.5', '--seed', '2'],
    'bin/songs/night_bus_capture.rb' => ['--bars', '0.5', '-Q', '0.5'],
    'bin/songs/n109.rb' => ['--bars', '0.5'], # (version 2; version 1 below)
    'bin/songs/press_and_chop.rb' => ['--bars', '0.5', '-l', 'sp1200'],
    'bin/songs/rack_demo.rb' => ['--bars', '0.5', '--show'],
    'bin/songs/random_drum_pentatonic.rb' => ['--bars', '0.5'],
    'bin/songs/scheduled_song.rb' => ['--bars', '0.5'],
    'bin/songs/small_talk.rb' => ['--bars', '0.5', '--seed', '2', '-m', '0.6'],
    'bin/songs/sequence_demo.rb' => ['--bars', '0.5', '--bpm', '100'],
    'bin/songs/stereo_drone.rb' => ['--bars', '0.5'],
    'bin/songs/stereo_song.rb' => ['--bars', '0.5'],
    'bin/songs/swap_song.rb' => ['--bars', '0.5'],
    'bin/songs/swarm_song.rb' => ['--bars', '0.5', '-c', '8'],
    'bin/songs/tempo_song.rb' => ['--bars', '0.5'],
    'bin/songs/tin_roof.rb' => ['--bars', '0.5', '-s', '2'],
    'bin/songs/tunnel_vision.rb' => ['--bars', '0.5', '-D', '8'],
    'bin/songs/tween_song.rb' => ['--bars', '0.5', '-c', '4'],
    'bin/songs/unison_song.rb' => ['--bars', '0.5', '-l', 'even'],
    'bin/songs/vocal_lead_song.rb' => ['--bars', '0.5', '-S', 'pulse', '-t', '1'],
    'bin/songs/wind_chimes.rb' => ['--bars', '0.5', '-G', '2', '-s', '3'],
    'bin/songs/wavetable_song.rb' => ['--bars', '0.5'],
    'bin/stereo_graph_example.rb' => ['--bars', '0.5'],
    'bin/midi/moving_params.rb' => ['--bars', '0.5', '-e', 'knob_arp'],
    'bin/midi/key_lock.rb' => ['--bars', '0.5', '-s', 'chord', '-k', 'a,minor'],
    'bin/synths/fifth_pad.rb' => ['--bars', '0.5'],
  }.freeze

  # Effect script => extra arguments; each processes a short test file
  effects = {
    'bin/effects/flanger.rb' => ['--oversample', '1'],
    'bin/effects/grain_repeater.rb' => ['--delay', '0.05', '-n', '4'],
    'bin/effects/juno_chorus.rb' => ['--mode', 'lush', '--bbd', '--mix', '0.6'],
    'bin/effects/ping_pong_delay.rb' => ['--delay', '0.05', '--feedback', '0.3'],
    'bin/effects/reverb.rb' => ['--preset', 'room', '-w', '-6', '--mod', 'lush', '--drive', '2', '--shimmer', '0.3'],
    'bin/effects/reverse_delay.rb' => ['--delay', '0.1', '--oversample', '1'],
    'bin/effects/tape_delay.rb' => ['--feedback', '0.3', '--oversample', '1'],
    'bin/effects/multitap_delay.rb' => ['--delay', '0.05', '--oversample', '1'],
  }.freeze

  effects.each do |script, args|
    describe script do
      outfile = File.join(out_dir, "smoke_#{File.basename(script, '.rb')}.flac")
      key = "#{script} render"
      runs.add(key, "#{script.shellescape} -q -f #{args.shelljoin} #{infile.shellescape} #{outfile.shellescape}", env: shared_env)

      it 'prints its header and options with --help' do
        # Forked (see ForkScript); the render below is a real process run
        text, status = fork_script(script, '--help')
        expect(status).to be_success, text
        header = File.readlines(script)[1].delete_prefix('#').strip
        expect(text).to include(header, '--output', '--input-channels', '--repeat')
      end

      it 'processes a short file, ringing out after it ends', smoke_run: key do
        text, status = runs.take(key)
        expect(status).to be_success, text
        expect(text).to include("to #{outfile}")

        data = MB::Sound.read(outfile)
        expect(data.length).to be >= 2
        expect(data[0].length).to be > 4800 # longer than the input
        expect(data.map { |c| c.abs.max }.max).to be > 0.01
      end
    end
  end

  # Synth script => extra arguments; each plays a short MIDI file
  synths = {
    'bin/synths/acid.rb' => [],
    'bin/synths/ambient_voices.rb' => ['-p', 'tongue_drum', '--wood', '0.8'],
    'bin/synths/ambient.rb' => ['-p', 'koto', '-w', '0.5'], # (bowls and the gong ring past the 10 s check)
    'bin/synths/dnb.rb' => ['-p', 'neuro', '-G', '0.5'],
    'bin/synths/club_voices.rb' => ['-p', 'garage_bass', '--warp', '1'],
    'bin/synths/drop_voices.rb' => ['-p', 'growl_bass', '--growl', '6'],
    'bin/synths/studio_voices.rb' => ['-p', 'chip_lead', '--duty', '0.5'],
    'bin/synths/drums_808.rb' => ['-c', '6'],
    'bin/synths/drums_909.rb' => ['-k', '0.8', '-d', '2'], # (a long kick: the kit ends when its voices go quiet)
    'bin/synths/electric_pianos.rb' => ['-p', 'reed', '-b', '1.5'],
    'bin/synths/ep2_syn.rb' => [],
    'bin/synths/filter_ping.rb' => [],
    'bin/synths/fm_bass.rb' => [],
    'bin/synths/fm_bell.rb' => [],
    'bin/synths/fm_bellpad.rb' => [],
    'bin/synths/fm_brass.rb' => [],
    'bin/synths/fm_chain.rb' => ['--no-table'],
    'bin/synths/fm_drumbass.rb' => [],
    'bin/synths/fm_epiano.rb' => [],
    'bin/synths/fm_experimental_bell.rb' => [],
    'bin/synths/fm_kick.rb' => [],
    'bin/synths/fm_synth.rb' => [],
    'bin/synths/funk.rb' => ['-p', 'choir', '-d', '1'],
    'bin/synths/halftime.rb' => ['-p', 'ghost_voice', '--variant', '0.5'],
    'bin/synths/init_voice.rb' => ['--sync', '1', '--tune2', '12', '--fm', '0.5', '--am', '0.5'],
    'bin/synths/jungle.rb' => ['-p', 'breaks', '-c', '4000'],
    'bin/synths/library_voices.rb' => ['-p', 'sync_lead', '--sweep', '5'],
    'bin/synths/pluck.rb' => ['--stretch', '1', '--damping', '4'],
    'bin/synths/sinewave.rb' => [],
    'bin/synths/jungle_voices.rb' => ['-p', 'dawn_pad', '--cutoff', '900'],
    'bin/synths/song_voices.rb' => ['-p', 'clean_reese', '--cutoff', '200'],
    'bin/synths/house_organ.rb' => ['-a', 'growl', '--drive', '1.5'],
    'bin/synths/sq80_voice.rb' => ['-p', 'flutter_pad', '--cutoff', '700'],
    'bin/synths/stereo_graph_synth_example.rb' => [],
    'bin/synths/vocal_lead.rb' => ['-V', 'i,a,u', '-j', '0.2'],
    'bin/synths/wave_voices.rb' => ['-p', 'square_bass', '--grit', '1'],
    'bin/synths/wavetable_bass.rb' => [],
    'bin/wavetable_pr_example.rb' => [],
  }.freeze

  synths.each do |script, args|
    describe script do
      outfile = File.join(out_dir, "smoke_#{File.basename(script, '.rb')}.flac")
      key = "#{script} render"
      runs.add(key, "#{script.shellescape} -q -f #{args.shelljoin} spec/test_data/c2_sustain.mid #{outfile.shellescape}", env: shared_env)

      it 'prints its header and options with --help' do
        # Forked (see ForkScript); the render below is a real process run
        text, status = fork_script(script, '--help')
        expect(status).to be_success, text
        header = File.readlines(script)[1].delete_prefix('#').strip
        expect(text).to include(header, '--output', '--input MIDI')
      end

      it 'plays a MIDI file into an audio file', smoke_run: key do
        text, status = runs.take(key)
        expect(status).to be_success, text
        expect(text).to include("to #{outfile}")

        # Notes ring out after the last MIDI event, then the runner stops after
        # a second of quiet (counted in whole buffers, so allow a little less),
        # or fades out after at most 10 s of tail
        music_end = MB::Sound::MIDI::MIDIFile.new('spec/test_data/c2_sustain.mid').music_end
        data = MB::Sound.read(outfile)
        expect(data[0].length).to be_between(48000 * (music_end + 0.9), 48000 * (music_end + 11))
        expect(data.map { |c| c.abs.max }.max).to be > 0.001
      end
    end
  end

  # Every general script (MB::Sound.script) prints its header and options
  general = Dir['bin/**/*.rb'].select { |f| File.read(f).match?(/MB::Sound\.script\b/) }.sort

  # True if the script's own spec (spec/bin/.../NAME_spec.rb) runs it as a
  # real process (backticks, IO.popen, or run_script(real: true)), so the
  # smoke --help may fork without losing a real-process run.
  real_run_elsewhere = ->(script) {
    rel = script.delete_prefix('bin/').delete_suffix('.rb')
    spec = "spec/bin/#{rel}_spec.rb"
    File.exist?(spec) && File.read(spec).match?(/`[^`]*#{Regexp.escape(script)}|IO\.popen|real: true/)
  }

  general.each do |script|
    describe script do
      real = !real_run_elsewhere.(script)
      key = "#{script} --help"
      runs.add(key, "#{script.shellescape} --help", env: shared_env) if real

      it 'prints its header and options with --help', smoke_run: (key if real) do
        if real
          # A real process run: this is the only run of the script in specs
          text, status = runs.take(key)
        else
          # Forked (see ForkScript); the script's own spec runs it as a
          # real process
          text, status = fork_script(script, '--help')
        end
        expect(status).to be_success, text
        header = File.readlines(script)[1].delete_prefix('#').strip
        expect(text).to include(header, "Options for #{File.basename(script)}", '--help')
      end
    end
  end

  songs.each do |script, args|
    describe script do
      outfile = File.join(out_dir, "smoke_#{File.basename(script, '.rb')}.flac")
      key = "#{script} render"
      # (Loop Church records the master bus with rec_audio)
      env = script == 'bin/songs/loop_church.rb' ? { 'LOOP_CHURCH_AUDIO' => File.join(out_dir, 'rec_audio.flac') } : {}
      runs.add(key, "#{script.shellescape} -q -f #{args.shelljoin} #{outfile.shellescape}", env: shared_env.merge(env))

      it 'prints its header and options with --help' do
        # Forked (see ForkScript); the render below is a real process run
        text, status = fork_script(script, '--help')
        expect(status).to be_success, text
        header = File.readlines(script)[1].delete_prefix('#').strip
        expect(text).to include(header, '--output', '--bars')
      end

      it 'renders a short file', smoke_run: key do
        text, status = runs.take(key)
        expect(status).to be_success, text
        expect(text).to include("to #{outfile}")

        data = MB::Sound.read(outfile)
        expect(data.length).to eq(2)
        expect(data[0].length).to be >= 48000 * 0.5 # at least half a bar at up to 240 BPM
      end
    end
  end

  # bin/play.rb plays every kind of file to its end (play-ui-1): a sound
  # file, a MIDI file, and a synthetic module, as plain lines (the screens:
  # spec/bin/play_spec.rb), about 12 s on the wall-clock NullOutput
  describe 'bin/play.rb (plain lines)' do
    runs.add('play.rb plain', "bin/play.rb --no-ui spec/test_data/arp_a7.flac spec/test_data/c_major.mid #{play_mod.shellescape}", env: shared_env)

    it 'plays a sound file, a MIDI file, and a module to their ends', smoke_run: 'play.rb plain' do
      text, status = runs.take('play.rb plain')
      expect(status).to be_success, text
      expect(MB::U.remove_ansi(text)).to include('Playing arp_a7.flac', 'Playing c_major.mid', 'Playing smoke_play.mod')
    end
  end

  # bin/midi's charts read a MIDI file in real time to its end as plain
  # lines, then print the chart (midi-charts-1; the screens:
  # spec/bin/midi/midi_cc_chart_spec.rb and midi_note_chart_spec.rb), about
  # 3 s each on the wall clock
  describe 'bin/midi charts (plain lines)' do
    runs.add('midi_cc_chart plain', 'bin/midi/midi_cc_chart.rb --no-ui spec/test_data/mod_wheel.mid', env: shared_env)
    runs.add('midi_note_chart plain', 'bin/midi/midi_note_chart.rb --no-ui spec/test_data/fast_note_velocity.mid', env: shared_env)

    it 'reads a file with controllers to its end and prints the CC chart', smoke_run: 'midi_cc_chart plain' do
      text, status = runs.take('midi_cc_chart plain')
      expect(status).to be_success, text
      expect(MB::U.remove_ansi(text)).to include('Reading MIDI from spec/test_data/mod_wheel.mid', 'cc 1 Mod Wheel = ', 'CCs │')
    end

    it 'reads a file with notes to its end and prints the note chart', smoke_run: 'midi_note_chart plain' do
      text, status = runs.take('midi_note_chart plain')
      expect(status).to be_success, text
      expect(MB::U.remove_ansi(text)).to include('Reading MIDI from spec/test_data/fast_note_velocity.mid', ' off ch2', '### │')
    end
  end

  # bin/midi/midi_events.rb prints a line per event through a pipe (every
  # column, no colors) and ends with the file (midi-events-1; the terminal
  # and forwarding: spec/bin/midi/midi_events_spec.rb), about 3 s
  describe 'bin/midi/midi_events.rb (a pipe)' do
    runs.add('midi_events plain', 'bin/midi/midi_events.rb spec/test_data/mod_wheel.mid', env: shared_env)

    it 'prints a line per event with the time since the one before, then the end of the file', smoke_run: 'midi_events plain' do
      text, status = runs.take('midi_events plain')
      expect(status).to be_success, text
      expect(text).not_to include("\e[")
      expect(text).to include('Reading MIDI from spec/test_data/mod_wheel.mid', 'Mod Wheel', '-- end of mod_wheel.mid: ')
      expect(text).to match(/ch1  cc {14}1 +\d+ Mod Wheel /)
      expect(text).to match(/^ +\d+\.\d{3} +\+\d\.\d{3} ch1  cc /)
    end

    # (midi-port-list-1: --save writes a MIDI event log as it prints)
    save_log = File.join(out_dir, 'smoke_midi_events.jsonl')
    runs.add('midi_events save', "bin/midi/midi_events.rb --save #{save_log.shellescape} --no-names spec/test_data/mod_wheel.mid", env: shared_env)

    it 'writes a MIDI event log with --save', smoke_run: 'midi_events save' do
      text, status = runs.take('midi_events save')
      expect(status).to be_success, text
      expect(text).to include('-- saving events to ')
      path = text[/-- saving events to (\S+\.jsonl)/, 1]
      lines = File.readlines(path).map { |l| JSON.parse(l) }
      expect(lines[0]).to include('type' => 'header', 'timing' => 'file', 'names' => false, 'sources' => nil)
      expect(lines.count { |h| h['bytes'] }).to eq(text.scan(/ B0 01 /).length)
      expect(lines.last['notice']).to start_with('end of mod_wheel.mid')
    end
  end

  # bin/midi/sysex.rb shows a synthetic control surface preset as dump lines,
  # its BCL text, and hex, then exits (sysex-tools-1; captures and sends
  # through JACK: spec/bin/midi/sysex_spec.rb), about 1 s
  describe 'bin/midi/sysex.rb (plain lines)' do
    runs.add('sysex show', 'bin/midi/sysex.rb show --text --hex spec/test_data/bcf_preset.syx', env: shared_env)

    it 'shows a preset dump file and exits', smoke_run: 'sysex show' do
      text, status = runs.take('sysex show')
      expect(status).to be_success, text
      expect(text).to include('BCF2000 preset "synthetic spec preset" (7 elements), 46 lines', '$fader 2', '0000  F0 00 20 32 00 14 20 00')
    end
  end

  # bin/midi/midi_bridge.rb --hub reads a synthetic link on stdin
  # (spec/test_data/bridge_link.jsonl: a host's header, two controller
  # messages and an identity answer from a pretend surface, the host's bye),
  # offers the device here, keeps the link with --save, and ends with the
  # host (midi-bridge-1; both halves with a device through JACK:
  # spec/bin/midi/midi_bridge_spec.rb), about 1 s
  describe 'bin/midi/midi_bridge.rb --hub (a synthetic link)' do
    link_log = File.join(out_dir, 'smoke_bridge_link.jsonl')
    runs.add('midi_bridge hub', "bin/midi/midi_bridge.rb --hub --save #{link_log.shellescape} < spec/test_data/bridge_link.jsonl", env: shared_env)

    it 'offers the device, keeps the link as an event log, and ends with the host', smoke_run: 'midi_bridge hub' do
      text, status = runs.take('midi_bridge hub')
      expect(status).to be_success, text
      expect(text).to include('midi bridge hub: offering bridge:synthetic:surface out', 'ended (the host ended: the host stopped (a synthetic link))')
      events = MB::Sound::MIDI::EventLogSource.new(link_log).read(0, 1)
      expect(events.map { |e| e.bytes.bytes.first(3) }).to eq([[0xB0, 0x51, 0x40], [0xB0, 0x51, 0x41], [0xF0, 0x7E, 0x00]])
      expect(events.map(&:time)).to eq([1/10r, 1/8r, 1/5r])
    end
  end

  # The dropout probe plays live (it refuses renders): a few seconds on
  # miniaudio's null device with stalls injected, about 10 s
  describe 'bin/dropout_probe.rb' do
    json = File.join(out_dir, 'smoke_dropouts.json')
    runs.add('dropout_probe live', "bin/dropout_probe.rb -q --song tempo_song --seconds 4.5 --inject render,lock,gvl --every 1 --stall 150 --no-system -J #{json.shellescape}",
      env: shared_env.merge('OUTPUT_TYPE' => 'device', 'AUDIO_BACKEND' => 'null'))

    it 'prints its header and options with --help' do
      text, status = fork_script('bin/dropout_probe.rb', '--help')
      expect(status).to be_success, text
      expect(text).to include(File.readlines('bin/dropout_probe.rb')[1].delete_prefix('#').strip, '--inject', '--seconds', '--ui')
    end

    it 'plays live, finds the injected dropouts, and writes its log', smoke_run: 'dropout_probe live' do
      text, status = runs.take('dropout_probe live')
      expect(status).to be_success, text
      # (the adaptive queue's notes about the dropouts it was made to have)
      expect_script_warnings(/Audio dropouts?: raising the output queue/, /No audio dropouts for [\d.]+ s: lowering/)
      expect(text).to include('Likely causes:', 'Marks (things done on purpose)', "Dropout log: #{json}")
      data = JSON.parse(File.read(json))
      marks = data['marks']
      expect(marks.length).to be >= 3
      # (the 150 ms stalls outlast the largest queue, 85 ms)
      expect(marks.count { |m| m['cause'] == m['label'] }).to be >= 2
      expect(File.exist?(json.sub(/\.json\z/, '.csv'))).to eq(true)
    end

    # (spawner-1: ffmpeg decodes while playing through the process starter,
    # the native-Mac measurement's command)
    spawn_json = File.join(out_dir, 'smoke_dropouts_spawn.json')
    runs.add('dropout_probe spawns', "bin/dropout_probe.rb -q --song tempo_song --seconds 4.5 --inject spawn --every 1 --no-system -J #{spawn_json.shellescape}",
      env: shared_env.merge('OUTPUT_TYPE' => 'device', 'AUDIO_BACKEND' => 'null'))

    it 'starts processes through the process starter while playing (--inject spawn)', smoke_run: 'dropout_probe spawns' do
      text, status = runs.take('dropout_probe spawns')
      expect(status).to be_success, text
      expect_script_warnings(/No audio dropouts for [\d.]+ s: lowering/, /Audio dropouts?: raising the output queue/)
      data = JSON.parse(File.read(spawn_json))
      expect(data['marks'].map { |m| m['label'] }.uniq).to eq(['spawn'])
      expect(data['marks'].length).to be >= 3
    end
  end

  # A take typed into a real console (take-replay-1): bin/sound.rb on a pty,
  # its lines at their times, the dropout probe's table; about 12 s
  describe 'bin/ui_bench.rb --take' do
    replay_out = File.join(out_dir, 'smoke_console_replay')
    replay_json = File.join(out_dir, 'smoke_console_replay.json')
    runs.add('ui_bench take', "bin/ui_bench.rb --take #{replay_take.shellescape} --arms on --output null --cps 40 --max-gap 0.5 --out #{replay_out.shellescape} -j #{replay_json.shellescape}",
      env: shared_env)

    it 'types a take into a console and tables what its dropout probe saw', smoke_run: 'ui_bench take' do
      text, status = runs.take('ui_bench take')
      expect(status).to be_success, text
      expect(text).to include('Console replay: 3 of 3 lines typed', 'GVL waits', 'Still varies', "JSON: #{replay_json}")
      run = JSON.parse(File.read(replay_json))['runs'][0]
      expect(run['error']).to be_nil, text
      expect(run['lines'].map { |l| l['code'] }).to eq(['bg :a, 220.hz.triangle.at(-20.db).for(1.bar)', 'ui :tiles', '6 * 7'])
      expect(run['probe']).to include('dropouts', 'gvl_waits', 'render_max_ms')
    end
  end

  # One song rendered to its end: half-bar renders never reach end-of-song
  # cases like one-shot clips ending inside a buffer (fixes-14: drums_808's
  # crash clip at bar 13 crashed every full render, "trigger has 685
  # samples, not 800").  About 10 s.
  describe 'bin/songs/drums_808.rb (full length)' do
    outfile = File.join(out_dir, 'smoke_drums_808_full.flac')
    runs.add('drums_808 full render', "bin/songs/drums_808.rb -q -f #{outfile.shellescape}", env: shared_env)

    it 'renders to its end and tail', smoke_run: 'drums_808 full render' do
      text, status = runs.take('drums_808 full render')
      expect(status).to be_success, text

      data = MB::Sound.read(outfile)
      expect(data[0].length).to be >= (48000 * 60 * 4 * 16 / 112.0).floor # 16 bars at 112 BPM
    end
  end

  # N109's first version (n109-1: the maintainer allowed the song only an
  # "it doesn't crash" test): the other half of --version, half a bar
  describe 'bin/songs/n109.rb --version 1' do
    outfile = File.join(out_dir, 'smoke_n109_v1.flac')
    runs.add('n109 version 1 render', "bin/songs/n109.rb -q -f --bars 0.5 --version 1 #{outfile.shellescape}", env: shared_env)

    it 'renders a short file', smoke_run: 'n109 version 1 render' do
      text, status = runs.take('n109 version 1 render')
      expect(status).to be_success, text
      expect(MB::Sound.read(outfile)[0].length).to be >= 48000 * 0.5
    end
  end

  # The YJIT on/off bench's quick run on a song and the synth piece: render
  # children with YJIT on and off and the YJIT-off profile (about 35 s;
  # its spec covers the startup children and the tables)
  describe 'bin/jit_bench.rb (a quick run)' do
    outfile = File.join(out_dir, 'smoke_jit_bench.json')
    runs.add('jit_bench quick run', "bin/jit_bench.rb --quick --pieces night_bus_flow,dense --buffers 512 --bars 2 --seconds 1 -S render,profile -o #{outfile.shellescape}", env: shared_env)

    it 'measures render cost, scene changes, and the YJIT-off profile', smoke_run: 'jit_bench quick run' do
      text, status = runs.take('jit_bench quick run')
      expect(status).to be_success, text
      expect(text).not_to include('FAILED')

      expect(text).to match(/^\| night_bus_flow \| 512 \| [\d.]+% \| [\d.]+% \| [\d.]+x \|/)
      expect(text).to match(/^\| dense \| 512 \| [\d.]+% \| [\d.]+% \| [\d.]+x \|/)
      expect(text).to match(/^\| night_bus_flow \| 512 \| 10\.67 \| \d+ \|/)
      expect(text).to match(/^#### night_bus_flow at 128 frames: [\d.]+% of realtime, \d+ samples on the render path/)
      expect(text).to match(/^#### dense at 128 frames: /)

      r = JSON.parse(File.read(outfile))
      expect(r['render'].map { |x| "#{x['piece']} #{x['yjit'] ? 'on' : 'off'}" }.sort).to eq(['dense off', 'dense on', 'night_bus_flow off', 'night_bus_flow on'])
      expect(r['profile'].map { |x| x['profile']['render']['samples'] }).to all(be > 0)
    end
  end
end

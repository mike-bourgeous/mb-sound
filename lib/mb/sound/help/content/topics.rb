# Help topics for the bin/sound.rb console (`help :knobs`, `help.topics`).
#
# Written in `module MB::Sound` (not Help) so notes like A1 in examples
# resolve through MB::Sound.const_missing, as they do in the console.  Only
# the names, a blurb, and the examples are hand-written: each name's line
# comes from its doc comment.  The guard spec (spec/lib/mb/sound/help_spec.rb)
# checks every name, plays every example, and checks its level: peaks at
# most Help::Level::EXAMPLE_PEAK_OVER_TONE_DB over the tone, loudness within
# Help::Level::EXAMPLE_LOUDNESS_WINDOW of the level check tone (a triangle
# peaking at -30 dBFS, about -35 LUFS).  Tones at about -20 dB before the
# master bus land there; the monitor trim (help.level) brings them to the
# listening level.
# Player names start with `try` so an example never replaces your players.
module MB
  module Sound
    Help.topic :play, 'Playing things', group: :start do
      about <<~TEXT
        Everything plays through one background Session that mixes every
        player on a shared timeline; `play` is the foreground version
        (waits until the sound ends; Ctrl-C to stop).  `play` is a listen
        beside the mix: on CUE when the output has it (`help :cue`), else
        straight to the output, past the master gain and effects, and no
        recording hears it.  `preview_gain -6.db` sets how loud it is, so
        you can pull the mix down and still listen to something new.  At
        0 dB a sound file, or a Sample read from one, is as loud as it was
        recorded, and anything else as loud as on a track at the master
        gain's starting -10 dB.  `monitor_gain` turns down what you play
        and the mix together.  `bg x` plays in the mix.  Commands return
        journal entries that say where they land.  Sounds end through
        envelopes, clips, `until` (alias `for`: `.for(2.bars)`), or `stop`
        (`fadeout :pad` fades one track out over 4 bars and `fadein :pad`
        brings it back; `outro` ends everything).  `play`, `bg`, and `render`
        take graphs and more: files, audio arrays, Samples (once), Slices
        (one by one), clips (on their instrument, e.g. a chop's slices, or
        a soft saw), grids (a TR-909, or a TR-808 for its own voices like
        cowbell), envelopes (on a triangle with noise), instruments and SF2/SFZ files (a
        demo phrase), wavetables (one note), and presets by name.  A plain
        Ruby file gets every console command and note name at its top level
        with `require 'mb/sound/dsl'` (run it with `ruby song.rb`; at its end
        it waits for what plays in the background, like `wait`).  For a
        live set, `gc :quiet` holds Ruby's major garbage collections off
        (no 45-80 ms stalls; memory grows about 1-2 MB/s and minor
        collections slow until `gc :normal`; `now` shows it), and `gc
        :lines` holds them off only while each console line runs.
      TEXT
      commands :bg, :stop, :outro, :fadeout, :fadein, :panic, :players, :stopped, :resume, :forget, :play, :wait, :master_gain, :monitor_gain, :preview_gain, :warm_up, :gc
      dsl :at, :until, :for, :and_then
      note :method_modules, :scripts
      see :sets, :now, :files
      example 'a quiet triangle that stops itself' do
        bg :try, 220.hz.triangle.at(-20.db).until(2.bars)
      end
      example 'a pattern on the next bar' do
        bass = seq(A1, A1, rest, A2, A1, rest, G1, E1).n8.loop
        bg :try, bass.tone.saw.at(-12.db).lp4(600, resonance: 0.4) * bass.amp_env
      end
      example 'play a clip on the default patch' do
        play seq(A3, C4, E4, A4, E4, C4, A3.n4).n8, gain: -14.db
      end
      example 'play two seconds of a break as a Sample', bars: 1 do
        play breakbeat(:jungle).trim(...2.seconds), gain: -10.db
      end
      example 'play a grid on a TR-909' do
        play grid(16, kick: 'X...x...', snare: '....x...', hat: 'x.x.x.x.'), gain: -13.5.db
      end
    end

    Help.topic :files, 'Files, inputs, and outputs', group: :start do
      about <<~TEXT
        Read and write sound files (anything ffmpeg knows), play files and
        live input through graphs, and choose the output and its latency.
        `read` gives Numo arrays, one per channel; to sample a file (play it
        backward, slice it, put it on a track's keys) read it as a Sample:
        `Sample['take.flac']` (`help :sampler`).  `latency :low` and
        `use_output` change the output while the set plays, keeping its
        tracks, knobs, scenes, and players (the sound fades out and in for
        a few milliseconds); only an output with another channel count or
        sample rate starts a new session, and says why and what it
        dropped.  When the audio server or sound card goes
        away (PipeWire restarted, an interface unplugged), mb-sound
        reconnects by itself for a minute and plays on with the set;
        `reconnect` tries again by hand.  Under JACK or PipeWire the set
        waits until the sound card's ports are back, and an output that
        plays into nothing is connected to the playback ports when they
        appear (the same ones if they come back, else others by the rule
        it opened with); `latency` shows where its ports are connected, and
        `reconnect` connects an unconnected output now.
      TEXT
      commands :read, :write, :list, :file_input, :file_output, :input, :output, :use_output, :latency, :reconnect, :loopback, :close_outputs
      note :audio_io
      see :record
      section do |d|
        d.heading('Recording inputs')
        d.para('`bin/record.rb -d NAME` (from a shell) shows every input of the sound card whose name contains NAME, ' \
               'with its waveform and level.  Arm inputs with the arrows and Enter (p for a pair); Space records, ' \
               'pauses, and resumes into the same file; s finishes it; k keeps the last 20 seconds of the armed ' \
               'inputs, recorded or not; n names the next file; a splits by level, a file for each sound (`bin/split.rb` does that to a file).  A .flac holds up to 8 channels, a .wav or .w64 any number.')
        d.heading('Latency and PipeWire')
        d.para('`latency :low` keeps its 11 ms queue through occasional dropouts (xruns on the status row; ' \
               '`dropouts` explains them); three within 10 s raise it, at most to 21 ms, and it comes back ' \
               'after 10 s without dropouts.  The other profiles raise their queue after each dropout.')
        d.para("Under PipeWire's JACK, every profile asks for its buffer as the period (quantum) of " \
               'mb-sound\'s own client while it plays, so after `latency :low` `latency` says "pulls 256 ' \
               'frames" (AUDIO_ASK_PERIOD=0 asks nothing).  When another program keeps the quantum smaller, ' \
               '`latency` says which; that is fine.  ' \
               'A PIPEWIRE_QUANTUM or PIPEWIRE_LATENCY in the environment naming the same or fewer frames wins; ' \
               'one naming more is asked over, with a line saying so.  A real jackd is never asked ' \
               '(it would change every client): set its period yourself (jackd -p 256).')
        d.para('For a setting that lasts past a reboot (pw-metadata changes only the running PipeWire), ' \
               'put this in ~/.config/pipewire/jack.conf.d/mb-sound.conf (the client is named "sound" ' \
               'when bin/sound.rb runs):')
        d.code_block(<<~CONF)
          jack.rules = [
            { matches = [ { client.name = "sound" } ]
              actions = { update-props = { node.force-quantum = 256 } } }
          ]
        CONF
        d.note('(node.latency = 256/48000 instead only asks, and PipeWire ignores it while another JACK ' \
               'program runs; the default quantum for everything is default.clock.quantum under ' \
               'context.properties in ~/.config/pipewire/pipewire.conf.d/.)')
        d.heading('When PipeWire still pulls more')
        d.para('`latency` then says why: this process\'s PIPEWIRE_QUANTUM, a global force, or other programs\' ' \
               'forces.  PIPEWIRE_QUANTUM=1024/48000 in a program\'s environment forces its quantum ' \
               '(node.force-quantum) while it runs, and the last program started with one wins.  Some ' \
               'systems export it for every program from /etc/profile.d.  Programs keep what they had at ' \
               'login until you log out and in, and `unset PIPEWIRE_QUANTUM` in .bashrc reaches only ' \
               'terminals, not programs started from menus.  Per program:')
        d.code_block(<<~SH)
          env -u PIPEWIRE_QUANTUM jack-keyboard     # without the forced quantum
          pw-jack -p 256 jack-keyboard              # with 256 frames (PIPEWIRE_QUANTUM=256/48000)
          Exec=env -u PIPEWIRE_QUANTUM jack-keyboard   # in a launcher (~/.local/share/applications/*.desktop)
        SH
        d.para('A global force (clock.force-quantum, PipeWire\'s settings) outranks every program\'s own, ' \
               'mb-sound\'s too; it lasts until PipeWire restarts.')
        d.para('Ubuntu Studio does both: its Audio Configuration writes /etc/profile.d/ubuntustudio-pwjack.sh ' \
               '(PIPEWIRE_QUANTUM="1024/48000" by default, and back to 1024 after each upgrade of its ' \
               'ubuntustudio-pipewire-config package), and ubuntustudio-pwconfig-start.service sets the global ' \
               'force from it at every PipeWire start.  Either set the buffer size in the Audio Configuration ' \
               '(both follow it), or let mb-sound\'s `latency` decide: mask the service (it is enabled for every user, so a user\'s disable is not enough), clear the force, ' \
               'comment out the line in the profile.d file (as root), log out and in, and check the line again ' \
               'after upgrades:')
        d.code_block(<<~SH)
          systemctl --user status ubuntustudio-pwconfig-start.service   # is it there and enabled?
          systemctl --user mask ubuntustudio-pwconfig-start.service     # for you (unmask undoes it)
          sudo systemctl --global disable ubuntustudio-pwconfig-start.service   # or for every user
          pw-metadata -n settings 0 clock.force-quantum 0
          sudoedit /etc/profile.d/ubuntustudio-pwjack.sh                # put # before the export
        SH
        d.para('To look:')
        d.code_block(<<~SH)
          pw-metadata -n settings                       # clock.force-quantum, min-, max-quantum
          pw-metadata -n settings 0 clock.force-quantum 0   # clear the global force
          pw-top -bn2                                   # each program's QUANT: read the second block
          pw-top -bn1                                   # only lists the programs (QUANT reads 0 there)
          pw-dump | grep -n force-quantum               # which nodes force one
          tr '\\0' '\\n' < /proc/PID/environ | grep PIPEWIRE   # what a program inherited
        SH
        d.heading('A realtime render thread')
        d.para('On macOS the thread that renders the set joins the time-constraint policy, macOS\'s realtime ' \
               'band (no setup needed): it asks for half of each buffer\'s time and gets the CPU on time when ' \
               'the machine is busy, and the system demotes it for a while if it ever runs far past that.  ' \
               '`latency` says what it got ("Render thread: time-constraint (period 5.33 ms, computation ' \
               '2.67 ms, constraint 5.33 ms)").  AUDIO_RENDER_PRIORITY=0 turns it off (the user-interactive ' \
               'QoS class instead, as before), as does `use_output DeviceOutput.new(render_priority: false)`.')
        d.para('On Linux the thread that renders the set runs realtime (SCHED_FIFO) when the sound ' \
               'server\'s own thread does (JACK, PipeWire\'s JACK), at a priority below that thread\'s and at ' \
               'most 40 (under the interrupt threads), so it keeps up while the machine is busy and never ' \
               'delays the sound server.  `latency` says what it got ("Render thread: SCHED_FIFO 40, below ' \
               'the audio thread\'s SCHED_FIFO 83").  AUDIO_RENDER_PRIORITY=0 turns it off, as does ' \
               '`use_output DeviceOutput.new(render_priority: false)`.')
        d.para('It needs a realtime limit: your user in the audio group, and a line like the first one below ' \
               'in a file under /etc/security/limits.d/ (audio distributions and JACK\'s packages usually add ' \
               'it; log out and in after a change).  `ulimit -r` shows your limit; without one the thread asks ' \
               'for nice -10 instead, else stays at normal priority: the console says so once, dimmed, when ' \
               'the sound card first opens, and `latency` says so too.')
        d.code_block(<<~CONF)
          @audio   -  rtprio   95
          @audio   -  memlock  unlimited
        CONF
        d.code_block(<<~SH)
          ulimit -r                      # your realtime limit: 0 means none
          groups                         # is audio one of them?
          sudo usermod -aG audio $USER   # if not; then log out and in
        SH
      end
      example 'render a beat to a file, then play the file' do
        path = File.join(Dir.tmpdir, 'try_beat.flac')
        render path, tr909(grid(16, kick: 'x...x...x...x...', hat: '..x...x...x...x.').loop), bars: 2, overwrite: true
        bg :try, file_input(path).until(2.bars)
      end
    end

    Help.topic :guide, 'The user guide', group: :start do
      about <<~TEXT
        The guide is a short book for musicians who write a little code:
        first sounds, playing and stopping, a song as a script, clips and
        drums, instruments and the library, effects and buses, a live set,
        recording and rendering, the screens, sound design, and knobs you
        can turn.  Every example in it runs as written.  `guide` lists the chapters (and
        the folder of their Markdown files, to read in an editor), `guide
        :drums` (or `guide 4`) shows one here.
      TEXT
      commands :guide, :lesson, :help
      see :play, :sets, :library
      section do |d|
        d.heading('Chapters')
        d.rows(Help::Guide.chapters.map { |c| ["guide #{c.name.inspect}", c.title] }, max_label: 24)
      end
      example 'the chapters', sound: false do
        guide
      end
    end
    Help::TOPIC_ALIASES.merge!(book: :guide, manual: :guide, tutorial: :guide, docs: :guide)

    Help.topic :tones, 'Oscillators and pitches', group: :sound do
      about <<~TEXT
        `440.hz` is a Pitch; oscillator methods make a Tone (antialiased by
        default, `a*` twins are naive).  Phases are in cycles.  Lengths
        (`250.ms`, `1.n8`) and intervals (`7.semitones`) work everywhere.
        LFOs (`0.2.hz.lfo`, `1.bar.lfo`) start where their shape starts: a
        sine or triangle in the middle, rising; a square at its top; a saw
        in the middle, jumping to the bottom halfway (beat 3 of
        `1.bar.lfo.saw`).  `1.bar.lfo.drumramp` (a saw with
        `with_phase(0.5)`) starts at the bottom and jumps on the downbeat;
        `with_phase` moves any shape's start (`help :lfo` has the table).
      TEXT
      commands :silence, :impulse
      dsl :ramp, :square, :triangle, :sine, :pulse, :pwm, :fm, :log_fm, :pm, :fm_feedback, :sync, :unison, :swarm,
        :wavetable, :harmonics, :noise, :lfo, :transpose, :glide
      note :oscillators, :numbers_lengths_phases
      see :envelopes, :filters, :random
      example 'detuned unison saws' do
        bg :try, 110.hz.unison(5, detune: 0.2) { |p| p.saw }.lp4(1200).at(-24.db).until(2.bars)
      end
      example 'FM bell' do
        bg :try, 440.hz.fm(660.hz.at(400) * env([[1, 0], [0, 1.5, 60]])).at(-16.db) * env([[1, 0.005], [0, 2, 40]])
      end
      example 'FM with an index envelope: bright at the strike, mellow as it rings' do
        bg :try, 220.hz.fm(550.hz, fm_env(0.002, 1.5) * 900).at(-16.db) * adsr(0.002, 2, 0, 0.5)
      end
      example 'a linear pitch drop with fm: 400 Hz down to 100 Hz' do
        bg :try, 100.hz.fm(env(0.001, 0.25, 0, 0.1), 300).at(-12.db) * adsr(0.002, 0.5, 0, 0.2)
      end
      example 'a pitch drop in semitones with log_fm: two octaves down to 100 Hz' do
        bg :try, 100.hz.log_fm(env(0.001, 0.25, 0, 0.1), 24).at(-12.db) * adsr(0.002, 0.5, 0, 0.2)
      end
      example 'a filter sweep that rises each bar and jumps back on the downbeat' do
        bg :try, 110.hz.saw.at(-16.db).lp4(1.bar.lfo.drumramp.at(150..2000)).until(2.bars)
      end
    end

    # (omnibus15: "No help for pitch?" from the maintainer's take)
    Help.topic :pitch, 'Pitches, notes, and tuning', group: :sound do
      about <<~TEXT
        `440.hz` is a Pitch: used as a signal it plays a sine, and
        oscillator methods make a Tone (`440.hz.saw`).  `C4` (60, middle C;
        C3 is 48) is a Note, a Pitch that follows the session's `tuning`
        (`tuning b4: 480`).  Change pitches by name, not arithmetic:
        `pitch.transpose(7)` (semitones, or `7.semitones`, `1.octaves`,
        `50.cents`), `up`/`dn`/`oct` for octaves, `(f * 2).hz` from a
        number; `440.hz * 2` doubles the sine's amplitude, and `v.hz +
        150` adds 150 to the sine (it warns: in a voice, `v.freq + 150` is
        150 Hz above the note, a node of Hz for `cutoff:`; two Pitches
        added raise).  `pitch.period` is a length (one cycle),
        `pitch.frequency` the number in Hz, `40.constant` a fixed value for
        arithmetic.  `within(E1..E2)` moves a note, clip, stream, or node
        of Hz into a range by octaves, keeping its pitch class
        (`A4.within(E1..E2)` is A1; `notes.freq.within(2.hz..8.hz)` is a
        rate that follows the melody; `E1...E2` leaves out E2).
      TEXT
      commands :tuning
      dsl :transpose, :up, :dn, :oct, :within, :period, :frequency
      note :numbers_lengths_phases
      see :tones, :tempo, :key
      example 'a fifth above, by name' do
        bg :try, (220.hz.triangle + 220.hz.transpose(7).triangle).at(-24.db).until(1.bar)
      end
      example 'an octave below a note' do
        bg :try, A4.dn.saw.lp4(800).at(-24.db).until(1.bar)
      end
      example 'a phaser whose rate follows the melody, octaves down' do
        riff = seq(A2, C3, E3, G3).n4.loop
        bg :try, (riff.tone.saw.at(-18.db) * riff.amp_env).phaser(rate: riff.freq.within(2.hz..8.hz)).until(2.bars)
      end
    end
    Help::TOPIC_ALIASES.merge!(pitches: :pitch, note: :pitch, hz: :pitch, tuning_and_notes: :pitch)

    Help.topic :wavetables, 'Wavetables and shape morphs', group: :sound do
      about <<~TEXT
        `pitch.wavetable(t, scan: x)` plays a table, morphing through its
        frames as `scan` moves 0..1 (a number, an LFO, a knob).  Library
        tables: `Wavetable[:basic]` (sine, triangle, saw, square),
        `:organ`, `:pulses`, ... (`Wavetable.names`).  `wavetable_of`
        builds a scan table from a list of frames: table names, harmonic
        amplitudes (`[1, 0.5, 0.33]`), functions of the phase in cycles
        (`->(p) { ... }`), tables, and sample arrays (`normalize: :peak`
        by default, `:loudness` for even levels); it saves and prints as
        the call.  Turn a knob to change the shape while it plays:
        `110.hz.wavetable(t, scan: knob(:shape))`.
      TEXT
      commands :wavetable_of
      dsl :wavetable, :harmonics
      note :oscillators
      see :tones, :knobs
      example 'a shape morph on a knob' do
        knob :try_shape, 0.0, range: 0.0..1.0
        t = wavetable_of(:sine, [1, 0.5, 0.33, 0.25], :saw, ->(p) { Math.sin(2 * Math::PI * p)**3 }, normalize: :loudness)
        bg :try, 110.hz.wavetable(t, scan: knob(:try_shape)).at(-22.db).until(2.bars)
        turn :try_shape, 1, over: 2.bars
      end
    end

    Help.topic :unison, 'Unison and supersaws', group: :sound do
      about <<~TEXT
        Three spellings, the same sound bit for bit:
        `110.hz.unison(5, spread: 0.5) { |p| p.saw }` (the block form, any
        oscillator per copy), `110.hz.unison(5, spread: 0.5).saw` (shape
        methods on a blockless unison; used as a signal it is saws), and
        `110.hz.saw.unison(5, spread: 0.5)` (a tone made again on every
        copy).  In synth voices: `v.hz.saw.unison(5) * v.amp_env`.
        `detune:`, `spread:` (0..1, stereo above 0), `mix:` (side copies),
        `swarm` for gliding copies.
      TEXT
      dsl :unison, :swarm
      note :oscillators
      see :tones
      example 'three spellings, one supersaw' do
        bg :try, 110.hz.saw.unison(5, detune: 0.2, spread: 0.5).lp4(1200).at(-24.db).until(2.bars)
      end
    end

    Help.topic :envelopes, 'Envelopes and curves', group: :sound do
      about <<~TEXT
        Envelopes land exactly on their targets at whole samples; curves
        are signed dB (+60 falls like a 60 dB exponential).  Without a gate
        they are one-shots.

        How notes meet in one voice, by the gap alone: after a gap, however
        small, a note is struck; one that touches or overlaps the last, or
        is slid to (`~`), is legato.  A clip's notes sound for 0.99 of
        their lengths, so they are struck; `clip.legato(1)` or the track's
        knob (`turn :"bass/legato", 1`) joins them.  At a legato note
        envelopes, waves, and LFOs go on and a glide slides
        (`legato: false` on a part: there it is struck too).  At a struck
        one an envelope starts from where it is, lower the slower its
        attack (`retrigger:` from 0, where it is, to 1, zero), a wave
        starts over only from silence (`.saw.retrigger`: at every one, with
        the click of it), an LFO on the keys (`v.lfo(5)`) starts
        over at every one (`retrigger: false`: only from silence), and a
        glide jumps (`retrigger: 0`: it slides).  Each is a knob: `turn :"bass/env/retrigger", 1`.
        So a joined line on an envelope that decays to zero (sustain 0) is
        one note that dies away: give it some sustain, or `.legato(false)`
        to strike every note.  One whose strikes add (`retrigger: :add`, a
        synth's `:string` or `:ring`) always strikes.  `synth(voices: 1, legato: false)` says it
        for all of a voice's envelopes, and is one knob: `turn
        :"bass/synth/legato", true` joins a house bass.

        `tween(values, step)` moves through keyframes
        once, with `step` between each two (not the whole length), and
        holds the last: `tween([300.hz, 3000.hz], 2.bars)` rises over two
        bars and stays open; `tween([100.hz, 5000.hz, 100.hz], 2.bars)`
        takes 4 bars to come back down.  It starts at its first keyframe
        when it launches.  What you write is what plays, and `loop:` says
        when it starts over: `loop: true` right after the last value (a
        ramp that jumps back), or after a length, the time left being the
        way back to the first: `tween([100.hz, 5000.hz], 2.bars, loop:
        4.bars)` is up and down every 4 bars, `loop: 2.5.bars` is a quick
        return.  `over:` is the time to the last value instead of a step:
        `tween([300.hz, 3000.hz], over: 8.bars)`.  Or give each value its
        time, as in `turn`: `tween(0 => 300.hz, 8 => 3000.hz, 12 =>
        800.hz)` in bars (or lengths) from the start, or the song's bar
        numbers, `tween(bar(1) => 300.hz, bar(33) => 3000.hz)`.  A value
        may have the shape of the way from it, `8 => [3000.hz, :hold]`, and
        `4.bars.before => 5000.hz, 4.bars => 200.hz` jumps at bar 4:
        it arrives at 5000 and goes on from 200.  In bars it
        follows the song, also when you seek; in seconds (`tween([0, 1],
        10.seconds)`) it runs by the time played.  A curve
        drawn in bars is one too: `tween(Curve[0 => 200.hz, 8 => 4000.hz])`.
        `.clocked(x)` puts it on a clock instead, as it does a clip
        (`help :clocks`): `tween([0, 1], 8.bars, loop: 16.bars).clocked(:tide)`.
        `curve:` may be a list, one per step, cycling like the steps
        (breakpoint automation, each segment with its own shape: `:hold
        :linear :fast :slow :smooth :sharp`), and so may a glide's `shape:`, one
        per note in turn: `v.hz.glide(150.ms, shape: [:fast, :hold])`.

        `derivative` (aliases `slope`, `differentiate`) is how fast a
        signal moves, per second (`per: :sample` for the plain difference);
        `integral` (`integrate`, `accumulate`) is its running sum, a true
        sum by default, with `leak:` (a time constant) to let it fall back,
        `reset:` triggers, and a `range:` clamp.  An LFO's slope opens a
        filter only while it rises; a summed LFO drifts.
      TEXT
      commands :adsr, :env, :amp_env, :filter_env, :fm_env, :sq80_env, :tween, :bounce_hits
      dsl :smooth, :ease, :derivative, :integral
      note :envelopes, :curves
      see :curves
      example 'a plucked note' do
        bg :try, 220.hz.saw.at(-12.db).lp4(300 + env([[3000, 0.002], [0, 0.4, 40]])) * env([[1, 0.002], [0, 0.8, 60]])
      end
      example 'a line where only the slid note has no attack' do
        bg :try, seq(D2, D2, ~F2, A1).n8.loop.synth(voices: 1) { |v| v.hz.glide(60.ms).saw.at(-10.db).lp4(900) * v.env(0.002, 0.3, 0, 0.02) }.until(2.bars)
      end
      example 'the same line joined: one long note that slides' do
        bg :try, seq(D2, D2, F2, A1).n8.legato(1).loop.synth(voices: 1) { |v| v.hz.glide(60.ms).saw.at(-10.db).lp4(900) * v.env(0.002, 0.3, 0.6, 0.02) }.until(2.bars)
      end
      example 'a sweep on its own clock: up and down every 1.7 seconds, whatever the tempo' do
        bg :try, 55.hz.saw.at(-16.db).lp4(tween([200.hz, 3000.hz], 1.bar, loop: 2.bars).clocked(1.7.seconds)).until(2.bars)
      end
      example 'a filter that opens over a bar and stays open (a one-shot tween)' do
        bg :try, 55.hz.saw.at(-16.db).lp4(tween([200.hz, 3000.hz], 1.bar)).until(2.bars)
      end
      example 'values at their own times: open for a bar, half shut by the next beat' do
        bg :try, 55.hz.saw.at(-16.db).lp4(tween(0 => 200.hz, 1 => 3000.hz, 5.beats => 700.hz)).until(2.bars)
      end
      example 'a ramp, over again each bar: loop: true starts over at the last value' do
        bg :try, 55.hz.saw.at(-16.db).lp4(tween([200.hz, 3000.hz], 1.bar, loop: true)).until(2.bars)
      end
      example 'a jump in the middle: up to 4000 Hz, on from 300, and back by the end of the loop' do
        bg :try, 55.hz.saw.at(-16.db).lp4(tween(0 => 200.hz, 2.beats.before => 4000.hz, 2.beats => 300.hz, 3.beats => 1500.hz, loop: 1.bar)).until(2.bars)
      end
      example 'a curve per step: up fast, hold and drop, then back along :sharp (looping)' do
        bg :try, 55.hz.saw.at(-16.db).lp4(tween([200.hz, 3000.hz, 600.hz], 2.beats, curve: [:fast, :hold, :sharp], loop: 6.beats)).until(2.bars)
      end
      example 'a glide shape per note: :fast, then :hold, in turn' do
        bg :try, seq(A2, E3, C3, G3).n4.loop.synth(voices: 1) { |v| v.hz.glide(150.ms, shape: [:fast, :hold], retrigger: 0).saw.at(-18.db) * v.amp_env }.until(2.bars)
      end
      example 'a filter that opens only while an LFO rises (its slope)' do
        bg :try, 110.hz.saw.at(-16.db).lp4(400 + 0.5.hz.lfo.derivative.aclip(0, 3.2) * 800).until(2.bars)
      end
      example 'a drifting pitch: a slow LFO summed, with a leak' do
        bg :try, (220 + 0.5.hz.lfo.integral(leak: 1) * 30).tone.triangle.at(-22.db).until(2.bars)
      end
    end

    Help.topic :curves, 'Curves', group: :sound do
      about <<~TEXT
        A curve is a way from one place to another.  Named ones go from 0
        to 1: `Curve[:smooth]`, `Curve[:elastic, overshoot: 0.4]`,
        `Curve[:bounce]`, `Curve[:hold]`, and more (`Curve.names`), with
        `_in`, `_out`, and `_in_out`.  They shape tweens, glides, fades,
        knob moves, and signals.

        Draw your own by its points, x to value: `Curve[0 => 0, 0.2 => 1,
        0.6 => 0.3, 1 => 0]`.  It runs in straight lines from point to
        point, both numbers read as you typed them, and holds its ends.
        `curve: :smooth` rounds every stretch, `curve: :through` goes
        smoothly through your points and never past them, and a shape in a
        point is for the way from it to the next: `0.2 => [1, :fast]`,
        `0.6 => [0.3, :hold]`.  Two values make a jump, `0.5 => [1, -1]`
        (it arrives at 1 and leaves from -1; `[1, -1, :hold]` with a
        shape); in lengths also `4.bars.before => 1, 4.bars => -1`.
        Values may be frequencies (even in pitch between points),
        levels (`-6.db`, even in dB), or octaves.

        `Curve.join(0.3)` is a joint as one number: 0 is held, 0.5 straight,
        1 smooth through the points.  It goes where a shape goes.

        While a curve plays, each of its points is a knob, counted from 1:
        `turn :"bass/wave/3", -0.5` its height, `:"bass/wave/3/x"` its place,
        `:"bass/wave/3/joint"` how it goes on to the next.  In an LFO, `ease`,
        and `around` the word is `curve`: `:"bass/lfo/curve/2"`.  (Not yet in
        `tween`: type the line again.)  They save, undo, and take an LFO
        (`wire`) as any knob.  Points that would pass
        each other meet halfway.  On a control surface each curve has a page:
        its heights on the faders, the joints on the encoders above
        (help :surface).

        What reads a curve says what its x are:

        `tween(way)` plays it once along the song: x are bars, or the
        lengths or seconds you drew it in.  `loop: true` goes round,
        `loop: 8.bars` too, back to its first value by then.

        `wob.lfo` goes round again and again: x are seconds, or lengths
        that follow the song (`Curve[0 => 200.hz, 1.beat => 3000.hz, 1.bar
        => 200.hz].lfo`).  `wob.lfo(1.bar)` or `wob.lfo(2.hz)` gives it a
        rate, x from 0 to 1.

        `110.hz.wavetable(wave)` is an oscillator, x one cycle from 0 to 1.
        It takes out the DC and levels it; one that ends before 1 goes back
        to its first point, by the last point's shape.
        `Wavetable[:saw].points(8)` is a wave of the library as a curve of
        eight points.

        `sig.ease(fold)` puts a signal through one, `aease` where it is a
        control (an LFO, a knob): exact, not antialiased.  x are the
        signal's own numbers, and it holds its ends.

        `v.keytrack.around(800.hz, 1.oct, curve: Curve[C2 => -1, C4 => 0,
        C6 => 0.5])` is key scaling: x are notes, Hz, or octaves from C4.

        `tremolo(1.n8, shape: Curve[...])` draws the level over a cycle, 1
        full and -1 all the way down.

        `compand(squash)` and `shape_db(squash)` read levels, in dB both
        ways: `Curve[-60.db => -60.db, -20.db => -16.db, 0.db => -10.db]`.

        A curve in units that its reader has no use for is an error, unless
        you add `.fit`: `knob(:scrub).aease(Curve[0 => 200.hz, 8.bars =>
        6000.hz].fit)` plays the sweep by hand, over all of the knob.  In a
        wave `.fit` stretches the values too, to -1 to 1.

        `curve.at(2.bars)` is its value at a place.  `plot Curve[...]`
        shows one, and `overlay` several.
      TEXT
      dsl :ease, :aease, :around, :tremolo, :wavetable, :compand, :shape_db, :smooth
      note :curves
      see :envelopes, :effects, :plots
      example 'a filter LFO drawn by its points: up fast, down in two steps' do
        wob = Curve[0 => 200.hz, 0.2 => [3000.hz, :fast], 0.6 => [600.hz, :hold], 1 => 200.hz]
        bg :try, 55.hz.saw.at(-16.db).lp4(wob.lfo(1.bar), resonance: 0.4).until(2.bars)
      end
      example 'a wave drawn by its points, straight, then through them' do
        points = { 0 => 0, 0.1 => 1, 0.4 => -0.4, 0.6 => 0.7, 0.8 => -1 }
        bg :try, 55.hz.wavetable(Curve[points]).at(-16.db).until(1.bar).and_then(55.hz.wavetable(Curve[points, curve: :through]).at(-16.db).until(1.bar))
      end
      example 'eight points under a hand: design it, or turn them by name' do
        wave = Curve[0 => 0.1, 0.125 => 0.9, 0.25 => 0.5, 0.375 => 0.7, 0.5 => -0.6, 0.625 => -0.2, 0.75 => -0.9, 0.875 => -0.4]
        track(:try, seq(A1, A1, A2, A1).n8.loop) { |c| c.synth(voices: 2) { |v| v.hz.wavetable(wave).at(-16.db) * v.amp_env } }
        bg :try, on: :now
        turn :"try/wave/3", 0 => 0.5, 1.bar => -0.9
        turn :"try/wave/2/joint", 0 => 0.5, 1.bar => 1
      end
      example 'key scaling: bass notes dark, the top only a little brighter' do
        keys = seq(A1, A2, A3, A4, A5, A4, A3, A2).n8.loop
        bg :try, keys.synth(voices: 2) { |v| v.hz.saw.at(-15.db).lp4(v.keytrack.around(1200.hz, 2.oct, curve: Curve[C2 => -1, C4 => 0, C6 => 0.2])) * v.amp_env }.until(2.bars)
      end
      example 'a tremolo with a jump in it: a chop, then a swell' do
        bg :try, 110.hz.saw.at(-16.db).lp4(1500).tremolo(1.n4, depth: 0, law: :linear, shape: Curve[0 => 1, 0.25 => [0.6, -1], 0.5 => -1, 1 => 1], smooth: 3.ms).until(2.bars)
      end
      example 'a wavefolder drawn by its points' do
        bg :try, 110.hz.sine.at(0.3.hz.lfo.at(0.2..1)).ease(Curve[-1 => 0.1, -0.5 => -0.1, 0 => 0.1, 0.5 => -0.1, 1 => 0.1]).until(2.bars)
      end
    end

    Help.topic :filters, 'Filters', group: :sound do
      about <<~TEXT
        Cookbook filters (`filter(:lowpass, cutoff:, quality:)`) build SVFs
        whose parameters can move every sample; `lp1`/`hp1` (`:lowpass1p`,
        `:highpass1p`), `:lowshelf1p`, and `:highshelf1p` are 6 dB/octave
        one-poles, and `response: :matched` keeps the analog shape up to
        20 kHz (`:bilinear` is the default).  `lp4` is a
        CEM3379-style four-pole, `diode` a 303-style ladder with the same
        knobs.  Filter banks (`filter_bank`, `bandpass_series`,
        `peq_series`, `peq`, `formant`) run many SVF bands in one node:
        widths are `30.cents` (musical), `40.hz` (Hz), or a number (Q),
        and any band setting takes `per_harmonic(a..b, curve:)`, a Range,
        or a list.  `per_harmonic(0.2.hz.lfo, phase: 0...1, rate: 1..2)`
        gives each band its own copy of an LFO (phases spread around the
        cycle, rates spread), so pans move per band.

        `hilbert` (`hilbert_iir`) makes a complex signal whose `.abs` is
        the sound's envelope and `.arg` its phase; for a level to move
        other things by, see `envelope` (`help :dynamics`).
      TEXT
      commands :per_harmonic
      dsl :filter, :lp1, :hp1, :lp4, :diode, :filter_bank, :bandpass_series, :peq_series, :peq, :formant, :smooth, :hilbert_iir
      note :filters
      note :filter_bank
      see :knobs
      example 'a harmonic bandpass bank, wider up the series and spread across the stereo field' do
        bg :try, 0.5.hz.saw.at(6).bandpass_series(110, count: 16, width: per_harmonic(15.cents..90.cents, curve: :exp), pan: -1..1, normalize: true).softclip(0.9).at(-14.db).until(2.bars)
      end
      example 'each band panned by its own LFO: phases spread around the cycle, rates from 0.15 to 0.3 Hz' do
        bg :try, noise.at(0.3).bandpass_series(110, count: 24, width: 20.cents, pan: per_harmonic(0.15.hz.lfo, phase: 0...1, rate: 1..2), normalize: true).at(-12.db).until(4.bars)
      end
      example 'a swept four-pole (one bar up, one bar down: the length is per step)' do
        bg :try, 55.hz.saw.at(-16.db).lp4(tween([200.hz, 4000.hz], 1.bar, loop: 2.bars), resonance: 0.6).until(2.bars)
      end
      example 'a gentle 6 dB/octave treble shelf on a one-pole lowpass' do
        bg :try, 110.hz.saw.at(-16.db).lp1(2000).filter(:highshelf1p, cutoff: 4000, gain: 6.db).until(2.bars)
      end
    end

    Help.topic :effects, 'Effects', group: :sound do
      about <<~TEXT
        Sums ring until their last input ends (a gong past its click, a
        dry part plus its reverb); `(drone + hit).ring(:first)` (or
        `render(..., ring: :first)`) ends with the first.
        Delays (sinc-interpolated, tempo-synced lengths; regenerating
        multitaps, ping-pong, dual delays with cuts in the loop, Haas), tape
        echoes with presets (`L.fx.delay`: :reel, :slapback, :ping_pong,
        :dub), and feedback loops that run one sample at a time in C.

        An echo plays the note and its repeats: `delay(1.n8.dotted,
        feedback: 0.4)`, like `ping_pong`, `dual_delay`, and `tape_echo`.
        `wet: 0.5` makes the repeats quieter, `mix: 0.3` crossfades, and
        `dry: 0` leaves the note out, for an echo on a bus that parts send
        to.  A `delay(20.ms)` without `feedback:` or `mix:` is no echo but
        the sound itself, later: `x + x.delay(5.ms)` is a comb, and
        `multitap` gives its taps alone.

        The FDN reverb with presets.  `mix:` goes from dry (0) to all
        reverb (1), which is as loud as the dry sound from every preset;
        `reverb(:hall)` alone plays the dry sound too, with a reverb as
        loud: wet.  `mix: 0.2` is a light one, and on a bus `mix: 1` (or
        `dry: 0`) leaves the dry sound out.  Frequency
        shifters in its lines: a small room that rings metallic: `shift: 2` is the cure.  `shift:
        2` sends the lines both ways in +/- pairs; a Range spreads them
        evenly (`15..25` climbs forever, `-25..-15` sinks; `-2..2` leaves
        lines near 0 Hz that still ring, so it isn't `2`: a small room's
        tail measures 0.40 flat against 0.46, with 0.01 unshifted and
        0.56 for noise); an Array gives each feedback line (not output
        channel) its own amount, repeating: `[2, -2]`.
        `diffusion_shift:` takes the same.
        `shift_low_cut: true` cuts the bass while shifting (100 Hz); frozen
        shifted tails hold; presets :spin, :rise, :fall.  `low_cut: true`
        (80 Hz) stops a modulated reverb's lows swelling; `mod: :lush`,
        `:chorus`, and `:seasick` have it built in (`low_cut: false`
        takes it out).  Drums into a reverb: `input_low_cut: true` keeps
        the bass under 150 Hz out of it (add `low_cut: true` with a shift).
        Convolution
        with impulse responses (`sig.ir('hall.wav')`, alias of `convolve`, zero
        latency, wet -10 dB; `reverb_match('hall.wav')` fits the FDN to one).

        Modulation: the Juno chorus and phasers with presets (`L.fx.phaser`:
        :vintage, :swirl, :ripple, :deep12, :jet, :barberpole, :circle;
        tempo-synced rates like `phaser(1.bar)`, stereo `spread:`, `above:
        150` to keep a kick dry, `amount:` from light to extreme,
        `direction: :up` for notches that climb forever (a number or knob:
        its sign the way, its size the speed), `lean: -1` for feedback only
        on the way down, `lanes: 4` for LFOs spread around the circle,
        `rate: notes.freq / 4` to lock a sweep to the note's subharmonics).

        Phaser whistles: `oscillate: 0, feedback: -1.05` self-oscillates,
        `pitch:` tunes it (a note node sings a melody), `level:` sets its
        loudness (`level: notes.amp_env`: a gate plays it), and a list of
        modes whistles several at once.

        Antialiased shapers, among them
        `shape_db`: transfer curves drawn in dB, per sample, with presets
        (`L.fx.shape_db`: :soft_knee, :fuzz, :fold_back, :gate, :asymmetric),
        and `inertia`, an acceleration-limited follower whose limit cycles
        chirp.

        A flanger (`flanger`, presets in `L.fx.flanger`) mixes the sound
        with a copy a few milliseconds late: the two cancel in a comb of
        notches, and an LFO sweeping the delay moves the whole comb.
        Feedback sharpens it (negative feedback sounds hollow and
        metallic); rates take Hz or bars, `spread:` makes it stereo, and
        `noise: 0.05` breathes hiss through the loop while the sound plays.  A
        rotary speaker (`rotary`, `L.fx.rotary`) spins a treble horn and a
        bass drum past two microphones: the pitch wavers as each comes
        closer and recedes, the level as it turns toward and away, and a
        knob on `speed:` spins them up and down with their inertia.

        A frequency shifter (`freq_shift(hz)`) adds the same number of Hz
        to every frequency, so harmonics go out of tune: a few Hz beat
        like a slow chorus (`mix: 0.5` makes a barber-pole phaser),
        hundreds turn tones metallic and bell-like; a negative hz shifts
        down, a node sweeps through zero, `output: channels(:up, :down)`
        (or `channels(4, -4)`) puts up and down on the two sides.  With a
        block, `freq_shift(hz) { |s| effect }` runs an effect between a
        shift up and the same shift back down, so its notches and
        resonances land hz lower on the sound and moving hz slides them;
        `back: 250` shifts back by another amount, `channels(300, 310)`
        shifts each side by its own, and `mix: 0.5` crossfades the sound
        with the whole round trip.

        Inside a feedback loop the shifter shifts every repeat once more:
        `delay(0.25, feedback: 0.6) { |d| d.freq_shift(30) }`
        spirals each echo 30 Hz higher than the one before.  A DC offset
        comes out of a shifter as a tone at hz (and around a spiral at
        hz, 2 hz, ...): `freq_shift(30, dc_block: true)` highpasses the
        sound at 5 Hz first (`dc_block: 20` at 20 Hz).

        A pitch shifter (`pitch_shift(semitones)`) keeps the harmonics in
        tune instead: 7 is a fifth up, -12 an octave down, `-0.1` ten cents.
        It works on any sound, chords and drums included; hits play once,
        12 ms late (a roll of one sample faster than 42 ms changes speed).  A node or a knob moves it (`5.hz.lfo.at(-0.3..0.3)`
        is vibrato on anything), `mix:` crossfades with the sound itself,
        and `lead + lead.pitch_shift(7)` keeps the lead on time.  A longer
        `window:` (0.05 s, up to 0.1) smooths low chords; a shorter one
        follows closer.  For pads and chords `mode: :spectral` moves each
        partial on its own (51 ms late), and `mode: :voice` also keeps
        the vowel, so a singer sings another note instead of shrinking.

        `tremolo` swings the level along an LFO shape or a drawn cycle
        (`shape: Curve[0 => 1, 0.25 => -1, 1 => -1]`, help :curves), tempo-synced or in Hz,
        with its depth in dB; `stereo_phase: 0.5` makes it an auto-pan.
        `law: 0.3` blends its linear (0) and dB (1) laws, `law: :sqrt` (any
        curve) shapes the gain, `shape: :random` steps to random levels
        (gliding over 3 ms; `smooth: 0` for hard steps), `shape:
        :smooth_random` glides between them, and `seam: true` softens a
        drawn shape's wrap over about 3 ms (or `seam: 5.ms`).
        `chebyshev` draws a waveshaper by the harmonics a full-scale sine
        should get (`chebyshev(h2: 0.5, h3: 0.2)`, `L.fx.chebyshev`).
        `crush` is a bitcrusher, 8 bits at 8000 Hz by default
        (`crush(bits: 4, rate: 6000, mix: 0.5)`, alias `bitcrush`; its
        halves are `aquantize(4.bits)` and `decimate(6000)`).

        `dither:` (0..1, a number, node, or knob) on `crush`, `quantize`,
        and `aquantize` is triangular noise added before the rounding,
        peaking at that many steps: 1, a full step, is the least that turns
        every aliased tone of the rounding into hiss, and 0.5 leaves some
        of the aliasing (`crush(bits: 8, dither: 0.5)`).  The hiss
        stops with the sound.
      TEXT
      dsl :delay, :multitap, :ping_pong, :dual_delay, :haas, :tape_echo, :feedback, :reverb, :convolve, :chorus, :phaser, :flanger, :rotary, :tremolo, :freq_shift, :pitch_shift, :softclip, :clip, :shape_db, :chebyshev, :inertia, :decimate, :crush, :quantize, :ease, :oversample, :ring
      note :delays, :feedback_loops, :reverbs, :chorus, :phaser, :modulation
      see :dynamics, :mixing
      example 'a dotted-eighth echo' do
        blip = seq(E5, rest, rest, rest, B4, rest, rest, rest).n8.loop
        bg :try, (blip.tone.triangle.at(-14.db) * blip.amp_env).delay(1.n8.dotted, feedback: 0.5)
      end
      example 'a dual delay: 3/16 left, 5/16 right, repeats darkening' do
        blip = seq(E5, rest, rest, rest, B4, rest, rest, rest).n8.loop
        bg :try, (blip.tone.triangle.at(-14.db) * blip.amp_env).dual_delay(3.n16, 5.n16, feedback: 0.45, low_cut: 150, high_cut: 4000)
      end
      example 'a dub tape echo' do
        blip = seq(E5, rest, rest, rest, B4, rest, rest, rest).n8.loop
        bg :try, (blip.tone.triangle.at(-14.db) * blip.amp_env).tape_echo(:dub)
      end
      example 'a crushed arpeggio: 5 bits at 6000 Hz, half mixed in' do
        blip = seq(E4, B4, E5, G5).n16.loop
        bg :try, (blip.tone.saw.at(-14.db) * blip.amp_env).crush(bits: 5, rate: 6000, mix: 0.5)
      end
      example 'an 8-bit kick, half dithered: some aliasing, some hiss' do
        bg :try, tr808(grid(16, kick: 'x.......').loop).at(-6.db).crush(bits: 8, dither: 0.5)
      end
      example 'a jet flanger on a pad' do
        bg :try, 110.hz.saw.at(-26.db).lp4(2000).flanger(:jet)
      end
      example 'an organ through a fast rotary speaker' do
        organ = seq(A3, C4, E4).n2.loop
        tones = (organ.tone.sine + organ.tone.transpose(12).sine.at(0.5) + organ.tone.transpose(19).sine.at(0.3)) * organ.amp_env
        bg :try, tones.at(-18.db).rotary(:whirl)
      end
      example 'a phaser swirl on a drone' do
        bg :try, (110.hz.saw + 165.hz.saw).at(-20.db).phaser(:swirl)
      end
      example 'a pad shifted down 150 Hz: metallic' do
        bg :try, (110.hz.saw + 165.hz.saw).at(-20.db).freq_shift(-150)
      end
      example 'a lead with a fifth above it' do
        lead = seq(A3, C4, E4, D4, G4, E4, D4, B3).n8.loop
        sound = lead.tone.saw.at(-20.db).lp4(2500) * lead.amp_env
        bg :try, sound + sound.pitch_shift(7).at(-3.db)
      end
      example 'a chord diving an octave and coming back' do
        bg :try, (A2.saw + C3.saw + E3.saw).at(-26.db).lp4(1800).pitch_shift(4.bars.lfo.at(-12..0))
      end
      example 'chords with their octave floating over them' do
        pad = (A2.saw + E3.saw + C4.saw).at(-26.db).lp4(1500)
        bg :try, pad.pitch_shift(12, mode: :spectral, mix: 0.4)
      end
      example 'a barber-pole phaser between two frequency shifters, the shift sweeping' do
        bg :try, (110.hz.saw + 165.hz.saw).at(-20.db).freq_shift(0.05.hz.lfo.at(100..600)) { |s| s.phaser(:barberpole) }
      end
      example 'a spiral: each echo shifted 40 Hz lower than the last' do
        clip = seq(E4, rest, rest, B4, rest, rest, rest, rest).n8.loop
        notes = clip.tone.triangle.at(-14.db) * clip.amp_env
        bg :try, notes.delay(0.3, feedback: 0.65) { |d| d.freq_shift(-40) }
      end
      example 'a fuzz drawn in dB' do
        bass = seq(A1, A1, C2, G1).n8.loop
        bg :try, (bass.tone.saw.lp4(900) * bass.env).at(-6.db).shape_db(-84.db => -60.db, -48.db => -18.db, 0.db => -6.db).at(-12.db)
      end
      example 'a plate' do
        clip = seq(E4, rest, B4, rest).n8.loop
        notes = clip.tone.saw.at(-16.db) * clip.amp_env
        bg :try, stereo(notes, notes).reverb(:plate)
      end
      example 'a small metallic room and its cure: a 2 Hz shift in every pass (try shift: 0)' do
        bg :try, tr808(grid(16, kick: 'x...x...', snare: '....x...').loop).reverb(room_size: 0.1, decay: 2.5, damping: 0.05, mod: false, shift: 2, mix: 0.4).at(-10.db).until(2.bars)
      end
    end

    Help.topic :dynamics, 'Dynamics', group: :sound do
      about <<~TEXT
        One compander core: compress, expand, gates, ducking, compand
        curves, a true-peak limiter, crossover bands, and squeeze.  Levels
        and gains in dB are written `-12.db` (`threshold: -18.db`,
        `makeup: 3.db`, `compand(-60.db => -80.db, 0.db => -12.db)`);
        bare numbers are linear gains.  `swell` is `duck` mirrored: a
        sidechain's level turns the signal up instead of down.

        A transient shaper (`transients(attack: 6.db, sustain: -6.db)`)
        compares envelope followers of different speeds: a fast one
        running ahead of a slow one marks an attack, a slow one staying
        above a fast one marks a decaying tail.  Each is turned up or down
        by its amount, at any level.

        `envelope` gives the level itself, as a signal for anything to
        follow: `noise * keys.envelope(release: 0.3)` is noise as loud as
        the keys.  It rises over `attack:` and falls over `release:`, and
        measures peaks, `detector: :rms` (power: steadier on low notes), or
        `detector: :hilbert` (a pure tone's exact level).  Stereo gives one
        level unless `link: false`; `db: true` gives dB.

        `auto_makeup: true` on compress, compand, or squeeze gives back
        the gain change at -18 dBFS, so moving the threshold or ratio
        keeps a steady level where it was (off by default).  `room_smash`
        is a whole drum chain in one call: a fully wet room, a
        compressor at -50 dB with a 5 ms attack, makeup that follows it,
        and a clipper that catches the attacks; knobs `room:`, `smash:`,
        `punch:`, `drive:`, `blend:` (0.5 for parallel compression), and
        `clip:` (:firm, :soft for full-scale attacks, :hard or :crush for
        lower ones).
      TEXT
      dsl :compress, :expand, :noise_gate, :duck, :swell, :transients, :envelope, :compand, :limit, :bands, :squeeze, :room_smash, :loudness_meter
      note :dynamics
      see :mixing
      example 'punchier drums, shorter tails' do
        beat = tr808(grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', hat: 'x.x.x.x.x.x.x.x.').loop)
        bg :try, beat.transients(attack: 6.db, sustain: -6.db).at(-12.db)
      end
      example 'hiss that breathes with the chords' do
        clip = seq([C4, Eb4, G4], rest, [Ab3, C4, F4], rest).n4.loop
        keys = (clip.tone.triangle * clip.amp_env(0.003, 0.5, 0.2, 0.4)).at(-13.db)
        bg :try, keys + noise.hp1(3000) * keys.envelope(release: 0.3) * 0.3
      end
      example 'a drone whose filter the drums open' do
        beat = tr808(grid(16, kick: 'x...x...x...x...', snare: '....x.......x...').loop).at(-17.db)
        bg :try, beat + (55.hz.saw + 110.hz.saw).at(-22.db).lp4(150 + beat.envelope(release: 0.15) * 10_000)
      end
      example 'a drum room smash, half parallel' do
        beat = tr909(grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', hat: 'x.x.x.x.x.x.x.x.').loop)
        bg :try, beat.room_smash(blend: 0.5).at(-15.db)
      end
      example 'ducking a pad under a kick' do
        kick = tr808(grid(16, kick: 'x...x...x...x...').loop)
        bg :try, 110.hz.saw.at(-16.db).lp4(900).duck(kick.at(-12.db)) + kick.at(-12.db)
      end
    end

    Help.topic :blend, 'Mixing an effect in (wet and dry)', group: :sound do
      about <<~TEXT
        `sig.blend(0.3) { |s| s.resonate(:plate) }` mixes the effect the
        block makes from `sig` with `sig` itself: 0 is all dry, 1 all wet,
        the same law as the effects' own `mix:` (dry * (1 - mix) + wet *
        mix).  The mix can be a number, a knob's name (`blend(:wet)`, turned
        with `turn :wet, 0.8`), or any node (an LFO, an envelope).
        `curve: :power` keeps the loudness of effects that don't correlate
        with the dry sound (reverb tails); effects with lookahead
        (compressors, limiters) get their dry path delayed to match.  A
        stereo bundle goes to the block whole.

        The same by hand: `sig * 0.7 + sig.resonate(:plate) * 0.3` (using
        `sig` twice is fine: the graph branches it).  Some effects mix
        themselves: `reverb(mix: 0.3)`, `chorus(mix:)`, `delay(0.3,
        feedback: 0.4, mix: 0.3)` or its `dry:` and `wet:` (delays, `ping_pong`, and `tape_echo` crossfade at
        equal power), and the dynamics' `mix:` (parallel compression).  For one effect
        shared by several tracks, send them to a bus (`bus(:verb) { |s|
        s.reverb(:hall, mix: 1) }`, then `track(:keys, send: { verb: -12.db
        })` or `feed :keys, :verb, -6.db`): the bus is all wet, and each
        send sets how much goes in: at -12 dB the reverb is about 12 dB
        under the part, whichever preset.
      TEXT
      commands :bus, :feed, :knob
      dsl :blend, :resonate, :reverb, :chorus, :delay
      see :effects, :buses, :knobs
      example 'drums into a swept resonator, mixed in' do
        beat = tr808(grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', hat: 'x.x.x.x.x.x.x.x.').loop)
        # (the resonator rings far louder than its strikes)
        bg :try, beat.blend(0.4) { |s| s.resonate(:plate, 0.25.hz.lfo.at(110..440), decay: 1.5).at(-22.db) }.at(-11.db)
      end
    end
    Help::TOPIC_ALIASES.merge!(wet: :blend, dry: :blend, mix: :blend, wetdry: :blend, dry_wet: :blend)

    Help.topic :stereo, 'Stereo and channels', group: :sound do
      about <<~TEXT
        Bundles (`stereo(l, r)`) broadcast DSL calls per channel; per-channel
        arguments come from bundles or `per_channel`.
      TEXT
      commands :stereo, :channels, :per_channel, :spread
      dsl :pan, :balance, :width, :mono, :mid_side, :matrix, :place, :left, :right
      note :multichannel
      example 'two detuned channels, narrowed' do
        bg :try, stereo(220.hz.saw, 220.5.hz.saw).lp4(1500).at(-20.db).width(0.6).until(2.bars)
      end
    end

    Help.topic :drums, 'Drums', group: :sound do
      about <<~TEXT
        Drum machines driven by a grid (Sequence::Kit) or MIDI (GM notes):
        `tr808`, `tr909` (analog kick, snare, toms, clap; 6-bit sampled hats
        and cymbals; `shuffle:` 0..6, flams as note marks: 'f' in a grid or
        `D1.flam`), and kits of your own:
        `kit { voice :kick, tune: 50 do |h| h.body(h.tune, sweep: 3) +
        h.click end; choke :open_hat, by: :closed_hat }` with layers
        (body, noise, click, metal, sample, fm, bursts, repeats, env, sweep) and
        voices borrowed from the machines (`tr909 :clap`, `tr808 :cowbell`).

        Shipped designs lend voices too: `borrow :fit909_kick` (the 909
        kick fitted to a recorded house beat, `L.kit.fit909_kick` on its
        own), with `tr909 except: :kick` leaving the 909's kick out.

        `borrow :dnb_kick` (`L.kit.dnb_kick`) is a drum-and-bass kick with
        five macro knobs, -1 to 1, that keep it one: `drop` (a short knock
        to a long pitch drop), `sustain` (a short body and room to held
        ones), `bite` (a soft transient to a snap), `dust` (a clean tail to
        a noisy one), and `lofi` (clean to an old sampler).  They take
        nodes too: `kick: { sustain: tween([-1.0, 1.0], 4.bars, curve:
        :linear) }`.  The raw knobs sit underneath (`kick: { drop: 0.5,
        tune: 60, room: 0 }`); on a track the macros come first
        (`turn :"drums/kick/drop", 0.5`).  `L.kit.dnb` lists it with a few
        more kicks of its kind; the same five knobs change them too, though
        not always the same way.

        `L.kit.modeled` is a kit of acoustic drums made of measured tones
        and noise, no samples: a deep `snare`, a brighter `steel_snare` (a
        grid's `electric_snare`), hats, a crash, and a deep kick, with the
        909's rim, clap, toms, and ride.  The snares' `tune` is their pitch
        in Hz, `wash` their noise, and `vary` how much equal hits differ, 0
        steady to 1 a looser player: `steel_snare: { tune: 309, wash: 0.8,
        vary: 0.5 }`.  The hats' `full` goes from thin and clicky (-1) to
        full and soft (1), and on to half as long (-2) and a swell (3):
        `closed_hat: { full: -1 }`.  `borrow :modeled, :snare` lends one
        drum.

        Grids join two ways: bars with `|` in one grid (`bd: 'x...x... |
        x.x.x...'`), or whole grids in turn with `seq(verse, fill)`.
        Grid characters: `x` a hit, `X` an accent, `1` (softest) to `9`
        (as loud as `X`; `5` is about `x`): velocity is the square root of
        the digit / 9, and kits answer velocity steeply (on the acoustic
        kits a `3` is about 5 dB under `x`, a `1` about 20 dB).  `<` before
        a hit plays it an eighth of a step early, `>` late (`'x..<x'`; up
        to three marks).

        Played drums back as grids: `captures[:drums_1].to_grid` (any
        clip, kit, or `midi_kit(...)`) prints one `grid` per bar to paste
        and edit: velocities as digits, a swing it finds as `.swing(...)`,
        what is still off the step as `<`/`>` marks, and a comment when a
        finer step (`to_grid(32)`, `to_grid(24)` for triplets) fits
        better.  Kits whose drums sit on other keys than GM's play through
        drum maps: files named `name.rb` in `$MB_SOUND_DRUM_MAPS` (or the
        user data folder's `drum_maps`), each a Ruby Hash like `{ drums: {
        kick: [48, 36], snare: 50, closed_hat: 54 } }` (36 is `kick2`).
        `grid(16, kick: 'x...', map: :studio)` plays that kit's notes,
        `beat.remap(:studio)` moves a GM beat onto it, and
        `take.to_grid(16, map: :studio)` names a take's rows by it.

        Kits by kind: `kit(:acoustic)` (also `:jazz`, `:hand_percussion`,
        `:gm`) is the first installed SoundFont kit of its list, else a
        drum machine (one line names the package: avldrums.lv2-soundfont;
        another names rows a font has no sound for).  Every kit plays drum roles: GM names
        plus `half_open_hat`, `hat_swish`, `ride_shank`, `crash3`, chokes,
        and tom rims, each kit playing what it has for them (a 909's open
        hat for a half-open one; the acoustic kits' rack tom for GM's high
        tom).

        Tune any kit on the line that makes it: `track :drums,
        L.kit.tr909.tune(-6)` (semitones; every drum lower, each key still
        the same drum; also `kit(:jazz, tune: -3)`, `tr808(clip, tune:
        -6)`), a drum's own settings without a clip: `L.kit.tr909.(kick: {
        tune: 45, decay: 0.8 })`; they chain (`.tune(-6).(kick: { decay:
        0.8 })`).  `.transpose(2)` moves the notes instead, so each rhythm
        plays the drum 2 keys away (as `grid(...).transpose(2)` does).  On
        a track these are where its knobs start: `turn :"drums/tune", -3`
        for the whole kit, `turn :"drums/kick/decay", 1.2` for one drum
        (every voice's settings: tune, decay, tone, level, ...).
      TEXT
      commands :tr808, :tr909, :kit, :drum_kit, :grid, :euclid
      note :drums
      example 'four on the floor' do
        bg :try, tr808(grid(16, kick: 'x...x...x...x...', hat: 'x.x.x.x.x.x.x.x.').loop).at(-14.db)
      end
      example 'a 909 with shuffle' do
        bg :try, tr909(grid(16, kick: 'X...x...x...x...', clap: '....X.......X...', hat: 'x.xxx.xxx.xxx.xx', oh: '..x...x...x...x.').loop, shuffle: 2).at(-16.db)
      end
      example 'a kit of your own' do
        bg :try, kit(grid(16, kick: 'X..x..x...x..x..', snare: '....X.......X...', hat: 'x.x.x.x.x.x.x.x.').loop) {
          voice(:kick, tune: 45) { |h| h.body(h.tune, decay: 0.4, sweep: 4).softclip(0.6) + h.click(0.3) }
          voice(:snare) { |h| h.fm(240, ratio: 2.3, index: 1, decay: 0.12, index_decay: 0.03) * 0.5 + h.noise(decay: 0.15, highpass: 2000) * 0.4 }
          tr909 :closed_hat
        }.at(-14.db)
      end
      example 'a swung beat back as grids (print the to_grid alone to see them)' do
        bg :try, tr808(grid(16, kick: 'x.....x...x.....', snare: '....x..x....x.x.', hat: 'x' * 16).swing(0.6).loop.to_grid.kit).at(-14.db)
      end
      example 'a 909 tuned down, its kick longer, on a track with knobs per drum' do
        track :try_drums, L.kit.tr909.tune(-6).(kick: { decay: 0.9 }), q: 1
        level :try_drums, -16.db
        bg :try_drums, grid(16, kick: 'X...x...x...x...', clap: '....X.......X...', hat: 'x.x.x.x.x.x.x.x.').loop
        turn :"try_drums/kick/decay", 0.3, over: 4.bars
      end
      example 'the 909 with the fitted kick' do
        bg :try, kit(grid(16, kick: 'X...X...X...X...', clap: '....X.......X...', hat: '..x...x...x...x.').loop) { borrow :fit909_kick; tr909 except: :kick }.at(-16.db)
      end
      example 'a two-step with the DnB kick, its drop a little longer' do
        bg :try, kit(grid(16, kick: 'X.........X.....', snare: '....X.......X...', hat: 'x.x.x.x.x.x.x.x.').loop) { borrow :dnb_kick, kick: { drop: 0.3 }; tr909 :snare, :closed_hat }.at(-16.db)
      end
      example 'a break on the modeled kit, with ghost notes' do
        bg :try, L.kit.modeled.(grid(16, kick: 'X.x.......X.....', snare: '....X..3.3..X..3', hat: 'x.3.x.3.x.33x.3.').loop, closed_hat: { full: 0.5 }).softclip(0.4).at(-10.db)
      end
    end

    Help.topic :booms, 'Booms and impacts', group: :sound do
      about <<~TEXT
        `boom` is a cinematic boom (trailer libraries' "booms" or
        "impacts"): each note strikes a body that falls from a punchy tone
        onto the note's pitch and rings on as a sub, with a click on the
        strike, an optional noise burst, sine sub, and noise rumble, soft
        clipping, and a reverb tail (a library reverb preset: :space by
        default) whose highs die sooner than its lows, so it darkens as it
        decays.  Note lengths don't matter (one hit per note);
        velocity sets the level and, by vel_depth and vel_bright, the
        depth of the fall and the click and drive.  It takes a clip (or
        any MIDI source; none: live `midi`), a pitch for one hit
        (`boom(G1)`), a preset, and settings: `boom(clip, :trailer, decay:
        6)`.  Presets: :cinematic (the default), :sub_drop (a slow falling
        sub that fades out under 30 Hz, no hit), :impact (short and tight,
        a low thud in a small room), :trailer (long and wide;
        `Boom.preset_names`).  Settings
        (Params, so they are knobs on a track): note, drop (octaves),
        sweep and sweep_curve (the fall), below (octaves the fall goes on
        under the note) and floor (Hz the body fades out under), shape
        (sine to triangle), punch and punch_time, decay and curve, sub and
        sub_decay, click, click_tone, noise, noise_tone, noise_decay,
        rumble, rumble_tone, rumble_decay, rumble_fall (octaves the
        rumble's lowpass falls as it fades), drive, vel_depth, vel_bright,
        tail, tail_length, reverb (:space, :hall, :default, :room, or
        :room_size with room), tail_cut (Hz), damping (0..1, how much
        sooner the highs die), tail_tone (Hz, a lowpass inside the reverb
        instead of damping), width, level, voices.  A slower sub drop that
        creeps toward 20 Hz as it fades: `boom(E1, :sub_drop, sweep: 4.5,
        sweep_curve: 30, below: 1.04, floor: 40)` (sweep_curve shapes the
        fall: 0 even in octaves, higher dives sooner and settles).

        The presets are library entries: `L.inst.boom.trailer.ping` hits
        once (`.ping(E1)` at a note), `play L.inst.boom.impact` plays a
        hit, `track :fx, seq(G1, R, R, R).n1.loop, L.inst.boom.cinematic`
        plays one on a track with its settings as knobs (`:"fx/decay"`).
        In a kit, `h.boom(:impact)` is the voice without its reverb
        (`voice(:boom, gm: 49) { |h| h.boom(:impact) }` plays on the crash's
        row and note).
      TEXT
      commands :boom, :cinematic_boom
      note :library
      see :drums, :library
      example 'a boom every bar' do
        bg :try, boom(seq(G1).n1.loop).at(-13.db)
      end
      example 'impacts on the half notes' do
        bg :try, boom(seq(A1).n2.loop, :impact).at(-10.5.db)
      end
      example 'a sub drop every bar' do
        bg :try, boom(seq(E1).n1.loop, :sub_drop).at(-8.db)
      end
      example 'a boom in a kit' do
        bg :try, kit(grid(16, kick: 'x...x...x...x...', crash: 'x...............').loop) {
          tr909 :kick
          voice(:boom, gm: 49) { |h| h.boom(:impact) }
        }.at(-15.5.db)
      end
    end

    Help.topic :bass808, 'Melodic 808 bass', group: :sound do
      about <<~TEXT
        `bass808` is a melodic 808: the TR-808 kick's body played on notes
        as a bass.  Each note strikes the kick's resonator at the note's
        pitch, starting punch above it and falling onto it over sweep, so
        it lands in tune; the ring falls 60 dB over decay while the note
        is held and over release after it.  It is mono: a slide
        (`~A1`) glides there over glide without a new strike (legato: true
        does so for notes that touch or overlap too, one long ring; false
        strikes every note, still gliding).  A strike while the last note rings plays on
        a second ring and chokes the first, so it starts clean.  Then the
        kick's click (click, its brightness tone) and a drive stage (drive:
        up to 30 dB into the shaper; shaper: :fuzz, a dB-curve fuzz, the
        default, :soft, the kick's soft clipper, :triode, a Chebyshev tube
        curve with a strong second harmonic, :fold, a wavefolder; cutoff, a
        gentle lowpass after it) for the harmonics that carry an 808 on
        small speakers.  It takes a clip (or any MIDI
        source; none: live `midi`), a pitch for one half note
        (`bass808(E1)`), a preset, and settings: `bass808(clip, :dirty_808,
        decay: 1.5)`.  Presets: :trap_808 (the default: a long ring,
        some fuzz under a lowpass), :dirty_808 (fuzz driven hard, a
        bigger punch), which strike slid and joined notes as they glide,
        :jungle_808 (melodic jungle: a short fall, then a ring held as
        long as the note, a touch of drive), :clean_808 (a gentle fall,
        then a held sine), which only glide there.  `legato: true` or false
        says it for any of them.  Settings (Params, so they are knobs on a
        track): decay, release, glide, punch (a share of the note's
        frequency: 0.45 is the 808 kick's pitch sigh, 1 an octave, 20 a
        zap; or an Interval: 12.st, 50.cents, 1.oct), sweep (how long that
        fall takes), settle, settle_time, and settle_curve (a slow pitch
        envelope after the fall: cents sharp, seconds to land on the note,
        its shape in dB; off at settle 0), drive, drive_track (dB per octave of drive from
        E2: negative drives high notes less), shaper, cutoff, tone, click,
        keytrack (dB per octave from E2: -3 evens out a line spanning
        octaves), legato, level.

        The presets are library entries: `play L.inst.trap_808` plays an
        808 line, `track :bass, seq(E1.n2, (~G1).n4, A1.n4).loop,
        L.inst.trap_808` plays one on a track with its settings as knobs
        (`turn :"bass/drive", 0.8`; hand-tune the settle the same way:
        `turn :"bass/settle", 80`, `turn :"bass/settle_time", 0.9`,
        `turn :"bass/settle_curve", 15`).  Slides are note marks:
        `(~G1).n4` slides from G1 into the next note.
      TEXT
      commands :bass808, :melodic808
      note :library
      see :drums, :sequences, :library
      example 'an 808 line with slides' do
        bg :try, bass808(seq(E1.n4, E1.n8, (~G1).n8, A1.n4, R.n8, E1.n8).loop).at(-6.5.db)
      end
      example 'a distorted 808, every note struck' do
        bg :try, bass808(seq(E1.n8, E1.n8, (~G1).n8, A1.n8, R.n4, D2.n8, C2.n8).loop, :dirty_808, legato: false).at(-6.db)
      end
      example 'a slow pitch settle after each strike' do
        bg :try, bass808(seq(E1.n1, A1.n2, G1.n2).loop, :jungle_808, settle: 80, settle_time: 0.9, settle_curve: 15).at(-7.db)
      end
      example 'a long held 808' do
        bg :try, bass808(seq(E1.n1, (~E1).n2, G1.n2).loop, :clean_808).at(-7.db)
      end
    end

    Help.topic :sq80, 'SQ-80 voice and patches', group: :sound do
      about <<~TEXT
        `sq80` is an Ensoniq SQ-80-flavored synth built from the library's
        pieces (original wave tables, nothing from the SQ-80's ROM): OSC1
        a formant wave whose vowel stays put across the keyboard, OSC2 a
        SYNTH 3-style table, OSC3 a PRIME-style table an octave down
        blipped by ENV1, into a driven four-pole (lp4); SQ-80 panel units
        on the envelopes (`sq80_env`: times 0..63, levels -63..+63), a
        delayed vibrato, and two oddities: chop (octaves; a looping
        32nd-note filter envelope) and flutter (octaves; each key's poly
        pressure sets its own sample-and-hold filter flutter).  It takes
        any MIDI source (none: live `midi`), a patch, and settings, as in
        `sq80(clip, :chop)` or `sq80(:glass, cutoff: 900)`.  Patches:
        :classic (the defaults, an octave down), :flutter_pad, :chop, :vox_lead,
        :prime_bass, :glass (`sq80_patches` lists them).  Settings:
        voices, cutoff (Hz), reso (0..1), drive_mode (:feedback or
        :input), drive, chop, flutter, second_release, osc1..osc3 (wave,
        semitones, level, vibrato, env1), env1, env2, env4 (sq80_env panel
        values), lfo1 (rate in Hz, depth in semitones, delay, wheel,
        pressure), filter (env2, key, velocity, aftertouch, in octaves),
        transpose (semitones, every oscillator), level; Hash settings change only the keys given
        (`env4: { t4: 50 }`).  Each patch is a preset too
        (`preset :sq80_glass, midi: midi`), and the shell plays them with
        bin/synths/sq80_voice.rb -p glass.
      TEXT
      commands :sq80, :sq80_patches, :sq80_env
      note :sq80, :envelopes
      see :midi, :presets, :envelopes
      example 'the chop patch on a chord' do
        bg :try, sq80(seq(A3, F3).n2 & seq(C4, A3).n2 & seq(E4, C4).n2, :chop).at(-16.db)
      end
      example 'a vowel lead, darker, with a longer release' do
        bg :try, sq80(seq(A4, C5, E5.n4, D5, C5, B4.n4).n8, :vox_lead, cutoff: 900, env4: { t4: 40 }).at(-16.db)
      end
    end

    Help.topic :sampler, 'Sampler: bounce, slice, chop', group: :sound do
      about <<~TEXT
        Samples are sounds in memory: `Sample['kick.flac']`, `bounce(graph,
        2.bars, bpm:)` (any graph, offline, at its own tempo, as wide as
        the graph: a stereo graph gives a stereo Sample, and
        `channels: 1` mixes it down),
        `capture_audio(4.bars)` (the master bus or a node, live), or
        `breakbeat(:jungle)` (a synthesized break that ships with mb-sound,
        two bars at 138.75 BPM).  `play rec` plays one, `play
        rec.reverse` backward; `track :keys, rec.instrument` (or
        `sampler(rec)`, or `sampler('take.flac')`) puts it on a track's
        keys from its root, to `arm :keys` or play clips on: a note ends
        at its key's release, fading over 50 ms (`release: 0.3` for
        longer; `one_shot: true` plays each note to the end).  Cut them
        with `rec.slices(16)` (or `slices(:onsets)`), name runs of slices
        (`brk.name(k: 0..1, s: 4..5)`), and edit them as values: `.rev`,
        `.at(7.n16)` (a tracker's 9xx offset), `.looped`, `.bits(12)`,
        `.lofi(:s950)`, `.stretch(1.25)`.  `brk.chop(:k, T, :s, [:s, 2],
        brk[:s].rev)` writes a chop clip: keys of `brk.keymap` (slices from
        C2) with a pitch mark on each hit, so `amen.transpose(2)` pitches
        every hit and a keyboard plays the same slices; `[:s, 0, rev:
        true]` is the same as `brk[:s].rev`.  `chop` works on a drummer
        too, in the same steps counted in sixteenths: `drummer.chop(0, T, 2,
        7, 4, T, [4, 2], 7)` (a grid or drum clip) plays on any kit or over
        MIDI.  Every kit plays the pitch: SoundFont and sample kits pitch
        the sample, drum machines their tonal voices (bodies; noise and
        metal keep theirs; `pitch: :velocity` or `:toms` instead).  A
        reversed step plays the hit's first sixteenth backwards where the
        hit is a sample (SoundFont kits, the 909's cymbals) and swells into
        the next step on synthesized drums; MIDI out sends it as CC 89
        around the note (`reverse: :swell` writes the swell as notes,
        `:skip`, `:hit`; a live keyboard holding CC 89 plays reversed into
        `sampler(midi, reverse: true)`).  `chops(brk)` generates chop
        phrases (`help :generative`).  `brk.keymap(split:
        C4)` plays the last slice chromatically above C4.  Play with
        `clip.sampler(brk)` (one truncating voice), `sample.play(v)` in a
        synth, `sfz(path)` and `sf2(path, preset)` instruments (`help
        :soundfonts`), or `sample.node`.  A synth that runs out of voices
        steals one, fading it over 3 ms from the steal (`steal_fade: 10.ms`
        for longer; `sample.play(v, steal_fade: false)` or `.sampler(brk,
        voices: 3, steal_fade: false)` lets it ring on under the new notes).
        A seek (or `render(from:, preroll: false)`) landing inside a
        one-shot's note starts its sample where the song would be
        (`resume: false` for the old silence there).

        Audio on the timeline: `regions([vox, 0r, 2r, { offset: 1.5,
        fade_out: 1/4r, curve_out: :slow }], [vox, 7/4r, 2r, { fade_in:
        1/4r }])` is a lane of regions (sample, start and length in whole
        notes or Durations, `offset:` into the source in seconds, `gain:`,
        `transpose:`, fades shaped by the curves `:linear :fast :slow :smooth
        :sharp :hold`); overlaps add (a crossfade), and a seek inside a
        region plays it from the right source sample (`bg :vox, lane`).
        A sound at a second of the song: `regions([vox, 12.5.seconds])`
        (`Sample[array]` for samples you computed).

        Converters: `.lofi(:mpc60)` is the cleanest (40 kHz, filtered: grit
        that sits in a mix), `:s950` darker (31.25 kHz, the jungle
        classic), `:sp1200` the dirtiest (26 kHz, no filters: crunchy hats);
        a whole song often wants none.  `:mpc60` reads clean
        (band-limited, interpolated); `:s950` and `:sp1200` read
        drop-sample with no band-limited levels, aliasing as hits pitch up
        like the hardware (`read: :clean` / `read: :drop`, or
        `.read_as(...)`, says otherwise).  `.stretch(2, cycle: 30.ms)` is
        the S950's cyclic stretch with each cycle fitted to the sound
        (whole periods, matching splices), so tones keep their pitch;
        `fit: :fixed` is the plain version (a buzz at 1 / cycle, stutter
        on breaks, and basses that sound lower).  Both crossfade 3 ms
        between cycles (`crossfade: 0` for the raw splices).  `mode: :spectral` and
        `mode: :paul` stretch in the frequency domain, and `.grains` plays
        a sample as a grain cloud: see `help :granular`.
      TEXT
      commands :bounce, :capture_audio, :chop, :sampler, :sfz, :breakbeat, :regions
      dsl :bounce
      note :sampler
      see :drums, :sequences, :granular
      example 'a chopped break' do
        rec = bounce(2.bars, bpm: 138.75) {
          tr808(grid(16, kick: 'X.....x...X.....|X.x.......X..x..', snare: '....X..3.3..X..3|.3..X..3....X.3.', hat: 'x.x.x.x.x.xxx.x.|x.x.x.x.x.x.x.xx'))
        }
        brk = rec.slices(32).name(k: 0..1, h: 2..3, s: 4..5, g: 7)
        bg :try, brk.chop(:k, T, :h, :g, :s, T, [:g, 2], :k, T, :k, :h, T, :s, T, [:s, 3], brk[:s].rev).loop.transpose(3).sampler(brk).at(-14.db)
      end
      example 'a resampled bass, looped from 0.1 s to 0.4 s (loop points are seconds, samples, or lengths)' do
        bass = 55.hz.saw.lp4(700, resonance: 0.3).bounce(1.beat, root: A1).looped(0.1..0.4, mode: :ping_pong)
        bg :try, seq(A1, C2, E1, G1).n4.loop.sampler(bass).at(-12.db).until(2.bars)
      end
    end

    Help.topic :trackers, 'Tracker modules: MOD, 669, S3M, XM, IT', group: :sound do
      about <<~TEXT
        `song = mod_import('tune.mod')` reads a tracker module (.mod, .669,
        .s3m, .xm, .it) and turns it into a set: a track per channel
        (:ch1, :ch2, ...) playing the module's samples, a clip per pattern
        per channel, a scene per pattern as it played (:p03, and :p03_b
        when the song plays a pattern another way), and a flow through the
        order list.  `play song` (or `play 'tune.mod'`) plays it once
        through, and `bin/play.rb tune.mod` on a player screen of its
        pattern rows, as a tracker shows them, with a VU per channel
        (Up/Down a pattern, Left/Right a bar; `song.play(loop:
        true)` repeats like a tracker), `render 'tune.flac', song` renders
        it (with `stems:`, a file per channel), and `save :tune, song`
        writes a set document with the samples as assets.

        Play with it: `song.setup` puts the tracks, scenes, and flow on the
        session without playing, so `go :p03` loops one pattern, `fx :ch2,
        L.fx.reverb.hall` puts a reverb on a channel, `swap :ch1,
        song[:p03][:ch1].transpose(12)` moves a channel up an octave (notes
        carry their pitch as marks, the key picks the sample), and `tempo
        140` speeds the song up.  `mod_samples(path)` gives the samples
        alone (`play mod_samples('tune.mod')[2]`), named from the file's
        instrument and sample names, or the file's name and the slot
        (`tune 09`) where those hold the song's message, credits, or
        greetings, as they often do.

        Each tick of the module is 1/96 of a whole note, so the session
        tempo is the module's tempo and rows at speed 6 are sixteenths.
        Effects (slides, vibrato, arpeggio, volume slides, envelopes, ...)
        become bend, volume (CC 7), pan (CC 10), and start (CC 20) lanes
        that the sampler voice follows tick by tick (`clip.sampler(inst,
        lanes: true)`).  Both modes follow each format's period math tick
        by tick (Amiga periods with ProTracker's finetune rows, ST3
        periods, FT2 and IT linear slides).  `mode: :musical` (the default)
        reads samples with a cubic, keeps slides and vibrato unrounded,
        declicks lane steps over 1.5 ms, and narrows Amiga pans; `mode:
        :hardware` reads drop-sample (linear for XM and IT, which also
        ramp) with integer periods, steps on the tick, and keeps hard pans.
        `interpolation: :band_limited`, `:linear`, `:none`, or `:sinc`
        picks another read, `mix_rate: 22_050` mixes like an old PC mixer,
        and `bass_mono: 150` centers the bass (with `separation: 0.8` for
        wider pans).  `limits: :none` lifts the period
        limits: a MOD's notes stored below its lowest table note keep
        falling instead of bottoming out, and slides go on toward 0 Hz
        (`mod_import('tune.mod', limits: :none)`).  Effects it doesn't play
        are listed when the module loads.
      TEXT
      commands :mod_import, :tracker_import, :mod_samples
      note :trackers
      see :sampler, :sets, :flow
    end

    Help.topic :soundfonts, 'SoundFonts (.sf2)', group: :sound do
      about <<~TEXT
        `font = sf2('GM.sf2')` opens a SoundFont 2 file; `font.presets`
        lists its presets (bank:program name), and `font.presets('pad')`
        the ones whose names hold every word given (`presets('synth
        bass')`; none matching, it lists names close by word).  Choose one with
        `sf2('GM.sf2', 0)` (a GM program in bank 0: 0 is the piano),
        `sf2(path, preset: 'Strings')` (a name, or the one name containing
        it, saying once which it chose), `sf2(path, preset: [128, 0])`
        (bank 128: GM drum kits), or `font.preset('Pad')`, `font[48]`,
        `font['Pad']`, `font[128, 0]` (`track :x, font` plays its first
        preset).  Preset numbers are
        the file's own, counted from 0 as SoundFont editors show them (GM
        program 1, the piano, is preset 0), unlike MIDI channels and
        programs elsewhere, which count from 1.  Each is a sampler
        Instrument: `synth(midi) { |v| piano.play(v) }`,
        `beat.sampler(kit, voices: 8)`, or a track's patch.  Only the
        chosen preset's samples are read (a 30 MB GM font opens in a few
        hundredths of a second).  `transpose: -12` (semitones, or
        `-12.st`) pitches every note, `sf2(path, preset: 'Choir',
        transpose: -12)`; `instrument.transpose(-12)` is the same, and
        `tune:` another name for it.  A drum kit preset plays every drum
        in one sampler, so a sidechain `duck(:drums, only: :kick)` finds
        no kick in it: duck under the whole kit (`duck(:drums)`) or keep
        the kick on a drum machine.

        What carries over: key and velocity zones, root keys and tuning,
        loops, stereo pairs, pans, attenuation, the volume envelope,
        filters, the modulation envelope and LFOs (to pitch, filter, and
        volume), the mod wheel and aftertouch vibrato (`wheel: false`
        leaves it out), and per-zone settings (each note gets its own
        zone's envelope and filter; overlapping zones play as layers,
        each sleeping in synth voices while it has no zone for the note),
        and exclusive classes (a drum kit's closed and pedal hats cut its
        open hat over 3 ms in synth voices; `i.region(s, choke: :hat)`
        does the same in your own instruments, `group:`/`off_by:` like
        SFZ).  What doesn't (extra modulators, ROM samples) is listed once
        per preset when it loads.  Levels follow the attenuation scale
        most SoundFont players use (`attenuation: 1.0` for the
        specification's).
        Left and right zones whose stereo link the file lost play as one
        stereo sample too (the same sound with half the voices;
        `pairs: :linked` keeps them as two panned mono layers).

        Looped samples (a piano's) never end by themselves, so a voice
        ends once its volume envelope has finished (or a one-shot has
        ended under a long release): idle lanes sleep, and an armed piano
        costs almost nothing between notes.  `ends: :sample` keeps voices
        playing until their samples end, as before (lanes that played a
        looped sample then render silence for good):
        `track :piano, sf2('FluidR3_GM', preset: 0, ends: :sample)`.
        `mips: :default` reads smoother tables (more memory) than the
        `:octave` default.

        DC: many fonts' pads, leads, and synth strings carry an offset in
        their samples (FluidR3's Warm Pad sits about +0.1 off center),
        which takes headroom from a driven master.  A SoundFont
        instrument removes it with a 10 Hz one-pole highpass after its
        voices sum (one per channel, in `beat.sampler(...)` and tracks);
        `dc: :keep` plays the offset as the font has it:
        `track :pad, sf2('FluidR3_GM', preset: 'Warm Pad', dc: :keep)`.
        A voice block of your own (`synth(midi) { |v| pad.play(v) }`) has
        no filter: add `.hp1(10)` after the synth.

        Reads: samples play from band-limited tables built on first use,
        stored at twice their band and read by a 6-point interpolator
        (`interpolation: :optimal6`, the default; `interpolation:
        :optimal` is the earlier 4x read, which takes about twice as long
        to build and keeps twice the memory; the two differ by -110 dB or
        less).  `mips: :raw` builds nothing: the raw frames play through
        a sinc of `taps:` taps (44 by default), for when load time
        matters most: a kit loads almost at once and keeps a quarter to a
        third of the memory, but each voice reads about 3 times longer
        (54 taps: 3.5), whole renders take 10-30% longer, and the top
        rolls off from 18 kHz of the recording, so a sample pitched down
        gets darker (7 semitones down: from about 12 kHz).  Images stay
        under -55 / -65 / -80 dB with 38 / 44 / 54 taps on 44.1 kHz
        samples, 30 / 34 / 42 on 48 kHz ones:
        `sf2('Black_Pearl', mips: :raw, taps: 54)`.

        `soundfonts` lists the fonts installed here, with where each one
        is; `sf2` takes the name it gives.
        A name without a slash finds an installed font: `sf2('Black_Pearl')`
        (on $MB_SOUND_SOUNDFONTS, /usr/share/sounds/sf2 and the other
        SoundFont folders, ~/Library/Audio/Sounds/Banks on a Mac; Tab
        offers the names), saved as the name.  Drum kit presets map drum
        roles to their keys (`roles: false` plays the font's own keys).
      TEXT
      commands :soundfonts, :sf2, :soundfont
      see :sampler, :sequences
    end

    Help.topic :loops, 'Loop files and tempo-following loops', group: :sound do
      about <<~TEXT
        Loop libraries: `Sample['Funk/break_98bpm.wav']` reads a loop with
        its metadata: ACID chunks (tempo, beats, meter, root, one-shot,
        stretch markers), `smpl` (root, loop points), cue points
        (`sample.markers` are the stretch markers, else the cue points), FLAC
        tags, then tempo and key words in file and folder names ("98bpm",
        "98 BPM", "Am_120"; a name's tempo counts only when the file is a
        whole number of its beats).  Loops loop the whole file; one-shots
        (the ACID chunk's flag, words like kick or hit, short files, one hit
        decaying away) keep no name tempo.  `sample.bpm`, `.beats`,
        `.bars`, `.key`, `.provenance(:bpm)` and `.why(:bpm)` (where each
        came from, and why; `puts sample.summary` lists them); `Sample[path, detect:
        true]` (or `.detect_tempo`, `.detect_key`) finds a missing tempo
        and key (`sample.key_analysis` shows the key's scores).  `loops
        '~/Loops/Funk'` lists a folder (headers and names only, nothing
        decoded or written), filtered by `bpm: 90..100`, `key: :Am`,
        `beats: 8`; `detect: :key` decodes files without a key and
        detects it; `list[3].sample` reads one.

        `sample.follow` plays a loop in time with the session: its beats
        fill the same span at any tempo, lined up with bar 1 (`align:
        :launch` counts from the launch), restretched when `bpm` changes
        (live, on a worker thread: the loop plays its `interim:`
        meanwhile, `:hold` by default, the old stretch re-timed with its
        pitch kept, `:coarse` a quicker vocoder, `:slice` slices at the
        new tempo, or `:varispeed` the old stretch at the new speed, the
        pitch moving, then moves to the new stretch in phase).
        `follow` keeps the pitch: drums with the slice stretch, notes and
        pads with the phase vocoder (`sample.material` decides from name
        words or how noisy it sounds; `stretch: :slice` or `:spectral`
        to say; the vocoder keeps a tone's waveform, `stretch: { mode:
        :spectral, lock: :peaks }` for its plain phases, about half
        the time per restretch); `follow(:resample)` lets the pitch follow
        the tempo like a varispeed.  `.stretch(r, mode: :slice)` cuts at
        the hits (markers, else onsets, else the 16th grid; `slices:
        :transients` cuts only at attacks, the clear ones and the softer
        ones a marker stands for, so no hit is cut in two) and starts
        each slice at its stretched time, attacks copied exactly:
        slowing down leaves a gap after each hit (`fill: :stretch` draws
        each slice out to the next hit instead: evenly, so what is inside
        it stays in time, or, for a hit that dies down, the hit whole and
        its tail drawn out; `fill: :even` and `:decay` say which),
        speeding up truncates with a 4 ms fade.  `slot_fade: 2/3r,
        fade_law: :power` makes that a crossfade over two thirds of each
        cut slice's slot (its time until the next slice starts), at
        equal power, into what led up to the next hit, so a soft hit
        just before a cut keeps its place.  `fill: :repeat, slot_fade:
        1/2r, fade_law: :parabola` fills a slowed slice by playing it
        twice, crossfaded in the middle of its slot, instead of a gap
        (a noisy sound stays smooth).  `positions:` (one per cut)
        puts each slice at a place of its own: a groove.

        A file's own loop info counts: a loop with stretch markers is
        sliced at them, and a file that declares itself a one-shot
        (`sample.declared_one_shot?`) is never stretched by `follow`: it
        plays as recorded from each loop start
        (`stretch: :none`; give it a length to repeat at with
        `shot.with(bpm: 120)` or a clock, `shot.clocked(2.seconds)`).
        `stretch: { mode: :spectral, transients: :markers }` runs the
        phase vocoder with its attacks at the markers instead of at
        detected onsets; add `confirm: true` to keep only the markers
        that have an attack, each on its attack (for `stretch: :slice`
        too: no cut inside a hit's decay).
      TEXT
      commands :loops
      dsl :follow
      note :loops
      see :sampler, :granular, :tempo
      example 'a break that follows the tempo' do
        brk = bounce(2.bars, bpm: 100) { tr909(grid(16, kick: 'X...x...x..xx...', clap: '....X.......X...', hat: 'x.x.x.x.x.x.x.x.', oh: '..x...x...x...x.')) }
        bg :try, brk.follow.at(-16.db).until(2.bars)
      end
      example 'slice stretch vs varispeed' do
        brk = bounce(1.bar, bpm: 100) { tr909(grid(16, kick: 'X..x..X...X.....', snare: '....X.......X..x', hat: 'xxxxxxxxxxxxxxxx')) }
        bg :try, (brk.follow * 0.5 + brk.follow(:resample).pan(0.6) * 0.5).at(-14.db).until(2.bars)
      end
    end

    Help.topic :granular, 'Grains and spectral stretch', group: :sound do
      about <<~TEXT
        `sample.grains(...)` plays a Sample as a cloud of short windowed
        grains (a stereo bundle): `density:` grains per second, `size:`
        (100 ms), `position:` 0..1 (a number freezes, a node or knob
        scrubs), `scan:` (a moving playhead: 0.25 is a 4x granular
        stretch; 1 when no position is given), `spread:`, `pitch:`
        (semitones, or an Array to pick from: `[0, 12, 19]`),
        `pitch_spread:`, `pan_spread:`, `reverse:` (a chance), `window:`
        (:hann, :expodec for percussive grains, ...), `jitter:` (0 regular,
        1 Poisson), `seed:`, `read: :drop` for lofi reads.  Every option
        takes a number, a knob, or a node.  In a synth, `v.grains(pad,
        ...)` tracks the keys.  `max_grains:` caps the cost (32 for a
        cloud, 16 per synth voice): about 3% of realtime for a full mono
        cloud of 32, 6% stereo.

        Stretching keeps the pitch: `.stretch(4)` is the cyclic S950
        stretch (gritty; 3 ms `crossfade:` between cycles),
        `.stretch(4, mode: :spectral)` a phase vocoder with locked phases
        and sharp transients that land on the stretched beat (pads,
        chords, voices, bass, breaks), `.stretch(32, mode: :paul)`
        random phases in long windows (endless washes).  They are one
        algorithm: `randomize:` 0..1 goes from locked phases (0) to random
        ones (1) (`mode: :spectral, randomize: 1`: random phases in the
        vocoder's shorter 4096-sample window), with `window:`,
        `overlap:`, `shape: :paul` (a smooth window for washes), and `link:
        false` (random phases per channel) for both; for voices try
        `.stretch(8, mode: :paul, overlap: 2,
        shape: :paul, link: false)`.  At long ratios the vocoder's
        window would become a buzz (the stretch repeating itself 11.7
        times a second), so from 1.5x up (fully from 2x) everything that
        is not a clear partial gets random phases: noise stays noise
        while partials and hits stay as they are (`noise: 0` for the
        plain vocoder, `noise: 1` at any ratio).  `randomize: 0.3` to
        `0.6` loosens every phase
        (`randomize: 1` is a wash that keeps its hits), and `transients:
        0.5` (an amount, 0 to 1) keeps less of the sound around each hit
        unstretched.  A sample that loops (a loop file,
        `.looped`, anything `follow` plays) gets a spectral stretch
        that is a loop itself: read round and round, its end flowing
        into its start (`wrap: true` asks for it, `wrap: false` gives a
        stretch with its own ends).  A looped stretch keeps a tone's
        waveform as it stretches (its harmonics in step with each
        other: what a distortion after it hears; `lock: :shape`, the
        default for loops, about 3x the time to make; `lock: :peaks`
        for the plain vocoder's phases, also how unlooped stretches
        run unless they ask for `lock: :shape`); a loop's phases close
        over its last half second or so, or its last 50 ms where the
        loop point is an attack (`closure_length: :auto`, the
        default), or evenly over the loop with
        `lock: :peaks`, or over `closure_length: 0.5` before its end,
        or with a pitch change of a few cents (`closure: :shift`, with
        `lock: :peaks`).
        `follow(stretch: { mode: :spectral, live: true })` runs
        the vocoder as the loop plays: any tempo, nothing restretched.
        The vocoder finds the attacks it keeps sharp by itself
        (`transients: true`); `transients: :markers` takes the sample's
        markers instead (a loop file's stretch markers; detected
        onsets when it has none), and `transients: [0, 1.n8, 13230.samples]`
        any positions; `transients: false` is the plain vocoder.
        `confirm: true` keeps only the markers or positions with a
        detected attack within 15 ms (`confirm: 5.ms` for another
        reach), each moved onto its attack.
        They are offline edits: a new Sample, made once; results over 30
        s read with `mips: :octave` (smaller playback tables).
      TEXT
      dsl :grains, :stretch
      note :granular
      see :sampler, :random
      example 'a frozen pad' do
        pad = bounce(1.bar) { (220.hz.saw + 277.2.hz.saw + 330.hz.saw).lp4(1800) * 0.3 }
        bg :try, pad.grains(position: 0.5, size: 150.ms, density: 30, spread: 0.05, pitch: [0, 12], pan_spread: 0.8).at(-16.db)
      end
      example 'a 4x spectral stretch' do
        riff = bounce(1.bar) { seq(A3, C4, E4, G4).n8.loop.then { |c| c.tone.saw.lp4(1500) * c.amp_env } }
        bg :try, riff.stretch(4, mode: :spectral).node.at(-12.db)
      end
      example 'random phases in the vocoder (randomize: 1)' do
        riff = bounce(1.bar) { seq(A3, C4, E4, G4).n8.loop.then { |c| c.tone.saw.lp4(1500) * c.amp_env } }
        bg :try, riff.stretch(8, mode: :spectral, randomize: 1).node.at(-12.db)
      end
      example 'a voice washed out with long windows and random phases' do
        voice = bounce(1.bar) { seq(A3.n4, C4.n4, E4.n4, D4.n4).legato(1).then { |c| c.tone.saw.formant(:a, :o) * c.amp_env * 0.5 } }
        bg :try, voice.stretch(8, mode: :paul, overlap: 2, shape: :paul, link: false).node.at(-10.db)
      end
    end

    Help.topic :signal_events, 'Signal events: moments of a waveform', group: :sound do
      about <<~TEXT
        `ev = sig.detect` finds moments in a signal's shape and gives
        each kind as an output, all on one clock: `ev.up`, `ev.down`
        (zero crossings, at their exact fractional time), `ev.peak`,
        `ev.trough` (one per half-cycle, height = the peak), `ev.turns`
        (every change of direction), `ev.mid` (the fastest point of each
        swing), `ev.level(0.5)`, `ev.limit(0.8)` (past +-0.8, once per
        excursion), and `ev.onset(0.2)` (one per drum hit).

        Values that step at the moments: gates (`ev.gate`, `ev.above(x)`,
        `ev.past(x)`), `ev.flip` and `ev.divide(n)` (octave dividers, as
        a Boss OC-2), `ev.count(n)`, `ev.period`, `ev.hz`, `ev.pitch` (a
        follower for voices), `ev.amplitude`, `ev.phase` (a ramp locked
        to the input) and `ev.sync` (for Tone#sync).

        Every output is `lookahead:` late (50 ms by default, so even a
        20 Hz half-cycle's peak lands on its sample): mix with `ev.dry`,
        the input delayed as much, or give `lookahead: 0` live (then
        peaks land late).

        `hysteresis:` (-60.db) keeps noise from chattering around a
        level, `holdoff:` thins events of a kind, `detect:` finds them in
        another signal (a lowpassed copy keeps harmonics from adding
        crossings; a mono one links a stereo sound's channels), `impulse:
        :bandlimited` places each impulse between samples for clean fast
        trains, `heights:` picks what an impulse's height says.

        `ev.notes(:peak)` plays the moments as notes (General MIDI drums
        by default, so kits play them; `note: :pitch` at the detected
        pitch, `velocity:` from an attribute, `.clip(2)` captures them),
        and the stream transforms `divide`, `euclid` and `step` count
        them.

        `sig.on(:onset, level: 0.2) { |e| voice }` plays a voice at each
        moment over the delayed input (alias `on_event`): a sample on
        every kick of a drum loop, a bell struck by a bass's peaks.  For
        one event per kick use onsets, not a level with a holdoff (the
        holdoff runs out on a long kick's body).
      TEXT
      dsl :detect, :on, :zero_crossings, :peaks, :troughs, :midpoints, :level_crossings
      note :signal_events
      see :effects, :drums, :sampler
      example 'an octave below a bass (a flip-flop on its crossings)' do
        bass = seq(E2, E2, G2, E2, A2, E2, D3, B2).n8.loop.then { |c| c.tone.saw.lp4(1400) * c.amp_env * 0.7 }
        ev = bass.detect(detect: bass.filter(:lowpass, cutoff: 160, quality: 0.6), hysteresis: 0.02)
        bg :try, (ev.dry + ev.flip.lp4(700) * ev.dry.abs.lp1(25) * 1.3).at(-16.db)
      end
      example 'a bell struck by every peak of a kick' do
        kick = tr808(grid(16, kick: 'X...x...X..x.x..').loop)
        ev = kick.detect(hysteresis: 0.05)
        bg :try, (ev.dry + ev.peak.resonate(:bell, 330) * 0.6).at(-16.db)
      end
      example 'a sample on every kick, one per hit' do
        drums = tr808(grid(16, kick: 'X..x..X...X.....', snare: '....X.......X...').loop)
        boom = bounce(0.5.seconds) { 45.hz.sine * adsr(0.001, 0.45, 0, 0.02) }
        bg :try, drums.on(:onset, level: 0.3, detect: drums.filter(:lowpass, cutoff: 120)) { |e| boom.play(e) * 0.8 }.at(-16.db)
      end
      example 'an LFO as a clock, counted into a melody' do
        clock = 0.125.hz.triangle.at(3..12).tone.sine.detect(lookahead: 0).notes(:up).divide(2)
        bg :try, clock.step(A2, C3, E3, G3, A3, E3, D3, C3).synth(voices: 4) { |v| v.hz.saw.lp4(2400 * v.filter_env(0.002, 0.12, 0.1, 0.1) + 400) * v.amp_env(0.003, 0.15, 0.3, 0.08) }.at(-18.db)
      end
    end

    Help.topic :torn_woofer, 'Torn woofers and wavesets', group: :sound do
      about <<~TEXT
        `sig.torn_woofer(:torn_cone)` plays a sound through a damaged
        speaker (alias `blown_speaker`): a model of the cone's motion
        (it swings far on bass and barely on highs, compresses big
        swings, and hits its stop) whose turnarounds, speed, travel, and
        acceleration drive the damage: torn `flaps` slapping at every
        turnaround, a loose dust `cap`, `wind` through holes at
        mid-travel, `chuffs`, a `port`'s tonal chuff, a voice coil's
        metallic `rub` (stick-slip at the cone's speed over the winding
        pitch), torn edges' `screech` on every note, the surround's
        `pops` at the end of every big swing, and `stop` clacks.  The
        bass's motion also bends the highs (`intermod:`: the force factor
        and a Doppler shift).

        Presets: :healthy, :loose_dust_cap, :pinholes, :loose, :torn,
        :torn_cone (the default), :rubbing_coil, :blown, :shredded,
        :wrecked, :kicked_in; drivers (`driver:`) :woofer_12, :woofer_15,
        :woofer_8, :guitar_12, :sub_18.  Every part's level is live: a
        number, dB, a node, or a knob (`rub: knob(:rub, 0.5)`), and
        `damage:` scales them all; `drive:` pushes the cone harder (a
        node moves it); `only: :rub` plays one part alone.

        `sig.wavesets(...)` cuts a sound at its upward zero crossings and
        treats each cycle as a unit (Trevor Wishart's waveset
        distortion): `repeat: 3`, `substitute: :sine`, `divide: 2`,
        `multiply: 2`, `average: 4`, `shuffle: 4` (local), and fractions
        as keywords: `omit_every: 3` (one of every 3), `omit_every: [2,
        5]`, `omit_chance: 0.3`, `reverse_every:`, `reverse_chance:`.
        After the Composers Desktop Project's descriptions: `replace: 4`
        (the loudest of each 4 fills them), `harmonics: [1, 0.5]`,
        `band: 80..400` (cycles outside go silent), `quirk: 2` (a power
        curve per cycle), `envelope: :rise`, `interpolate: true`
        (repeats morph into the next cycle).  `group: 2` makes units of
        two cycles (with `substitute: :square`, an octave down); the
        output keeps the input's timeline, `latency` samples late, unless
        `stretch: true`.
      TEXT
      dsl :torn_woofer, :wavesets
      note :signal_events
      see :signal_events, :effects
      example 'a bass line through a torn 15" woofer with a scraping coil' do
        bass = seq(E1, R, E1, G1, R, E1, A1, D1).n8.loop.then { |c| c.tone.saw.lp4(500) * c.amp_env * 0.6 }
        bg :try, bass.torn_woofer(:torn_cone, driver: :woofer_15, rub: 0.8, misalign: 0.6).at(-7.db)
      end
      example 'a broken speaker or leaky car sub: wavesets averaged into a torn cone' do
        bass = seq(A1, R, A1, C2, R, A1, G1, R).n8.loop.then { |c| c.tone.saw.lp4(400) * c.amp_env * 0.5 }
        bg :try, bass.wavesets(average: 4).torn_woofer(:torn_cone).at(-5.db)
      end
      example 'an octave-down square from a bass, cycle by cycle' do
        bass = seq(E2, E2, G2, E2, A2, E2, D3, B2).n8.loop.then { |c| c.tone.saw.lp4(1400) * c.amp_env * 0.6 }
        bg :try, (bass + bass.wavesets(substitute: :square, group: 2, hysteresis: 0.02).lp4(900) * 0.4).at(-10.db)
      end
    end

    Help.topic :random, 'Randomness and seeds', group: :sound do
      about <<~TEXT
        Everything random (phases, noise, unison layouts, synth lanes) draws
        from one root generator, so the same seed makes the same sounds.
      TEXT
      commands :seed, :with_seed, :next_seed, :random_seed
      dsl :rnd, :noise, :humanize, :chance
      see :tones
      example 'noise that repeats' do
        seed 42
        bg :try, 1000.hz.noise.lp4(3000).at(-12.db).until(1.bar)
      end
    end

    Help.topic :sequences, 'Clips and sequences', group: :time do
      about <<~TEXT
        Immutable clips in exact whole notes: `seq(C4, E4, G4).n8`,
        `seq([C3, E3, G3], chord(:min7, root: :d)).n2` (chord steps;
        one chord with its own length in a phrase: `seq(G4.n8,
        seq([C5, Eb5]).n2, A4.n4)`; a length after a phrase fills only
        steps without one), `grid('x...')` (sixteenths; `grid(8, 'x.x.')`); a clip is a MIDI source (`clip.tone`, `clip.env`,
        `clip.synth`, voices for its most notes at once, 2 to 8, and 8
        for an armed track's live input, unless `voices:` says) and has
        transforms (transpose, swing, chance, ...).
        `rotate(1.n8)` wraps notes around the clip, `shift(1.n8)` moves
        them without wrapping (notes that leave drop out; live streams only
        shift later).  Grid kits take the same transforms, row by row
        (`beat.reverse`, `beat.swing(0.6)`, `beat.humanize`).
        `clip.echo(3.n16, 3, pitch: 7.st)` bakes echoes into the clip
        (a generator keeps generating, echoed cycle by cycle); an Array of
        gaps is cycled like `pitch:` (`echo([3.n32, 5.n32], 4)`).
        `clip.strum(30.ms)`, `clip.arp(:up, 16)`, and `clip.chord(:min7)`
        bake the same way (a strum's spread may move:
        `clip.strum(3.bars.lfo.at(0.01..1))`, seconds read once per
        chord); `clip.stream.strum(30.ms)` is the live stream.
        `clip.show` prints a clip as text: `:grid` (grid characters, so a
        kit's `show.rows` parse back), `:roll` (a piano roll), or
        `:degrees` (scale degrees in the session key).
        `clip.legato(0.85)` is the notes' gate time: how much of its
        length each one sounds (0.99 unless said: a small gap, so each is
        struck; staccato 0.5; 1 joins them, more overlaps).  On a track it
        is a knob, `turn :"bass/legato", 1`, up to 8, which reaches an
        `arp` after the clip too: past 1 a line plays its own chords.
        `lead.within(E1..E2)` moves every note into a register by octaves
        (same degrees; generators keep generating, streams too).
        `clip.edit(move: 1/16r, notes: 3)` changes single notes (picked
        by index; also lengthen:, transpose:, velocity:, accent:, slide:,
        flam:, `add: [1/4r, 1/16r, E4]`, `:delete`, duplicate:,
        quantize:, `shift: 1/16r, from: 1/2r`; a kit's `row: :sd`), and
        the result prints as `seq(...)` when its notes fit one (else
        `events(...)` with note names) to edit by hand (the clip editor's
        lines, `ui.edit :bass`).
        A seq of notes is written in the session key's root when made
        and plays moved by the nearest interval when the key changes
        (`key :d` plays a riff written in F 3 semitones down); `seq(...,
        key: :f)` or `riff.key(:f)` says its key, `riff.key(:f, :major)`
        also maps its degrees into the session mode, `riff.key(nil)` makes
        it atonal (never moved), and bare `riff.key` reads it (`help :key`).
      TEXT
      commands :seq, :grid, :events, :rest, :euclid, :melody, :acid, :chord, :arp, :strum, :echo, :scale
      dsl :loop, :n8, :n16, :transpose, :within, :swing, :humanize, :chance, :every, :reverse, :rotate, :shift, :halftime, :doubletime, :synth, :tone, :amp_env, :swap, :key
      note :sequences
      see :tempo, :sets
      example 'a looping arpeggio' do
        clip = seq(A3, C4, E4, G4).n16.loop
        bg :try, clip.tone.triangle.at(-12.db) * clip.amp_env
      end
      example "a lead's notes in the bass register" do
        bass = seq(E4, G4, B4, D5).n8.loop.within(E1..E2)
        bg :try, bass.tone.saw.lp4(500).at(-16.db) * bass.amp_env
      end
      example 'a beat turned around, swung, and printed as a grid', sound: false do
        beat = grid(16, kick: 'X...x...x..x....', snare: '....X.......X..?', hat: 'x.x.x.x.x.x.x.x.')
        puts beat.rotate(1.n8).swing(0.6).show
      end
      example 'a riff as scale degrees in A minor', sound: false do
        puts seq(A3, C4, E4, G4, A4.n4, E4.n4).n8.show(:degrees, scale: scale(:minor, :a))
      end
    end

    Help.topic :generative, 'Generative music', group: :time do
      about <<~TEXT
        Probability scales and generator clips.  `scale(:dorian, :d).weights`
        is a probability scale: layer it with `+` and `*`
        (`+ tones(D3, F3, A3) * 2`, or a named chord:
        `+ chord(:min7, root: :d).weights * 2`), `blur(0.2)` it so wrong
        notes sometimes hit, `blend` it toward another key, change it over
        time with `harmony(0 => a, 8.bars => b)` (keys are lengths), and
        spread it over notes with
        `over(A3..A5, around: E5)`.  `melody`, `strikes`, and
        `generate(1.bar) { |cycle, dice| rows }` make looping clips whose
        every cycle is a pure function of the seed and the cycle
        (counter-based `dice`), so they seek, replay in takes, and save.
        `motifs(h, 8, form: %i[a a b a], answer: { b: :a })` remembers its
        phrases: motifs come back (through key changes), `b` answers `a`
        and lands home, repeats vary a little, and every `evolve:` passes
        the motifs mutate a step here and there; `range:`/`around:` set
        the register.  `beats(16) { kick [1, 0, 0, 0] * 4; hat euclid(10, 16),
        mutate: 0.5 }` is an evolving rhythm for any drum kit: rows drift,
        Euclidean rows mutate, `energy:` thins or fills (raising it only
        adds hits), `hold: 2` repeats each random bar, `fill every: 8`
        fills phrase ends (`energy: true` grows the fill with the
        energy); `rhythm(field, [1, 0, 0.5, 0] * 4)` is one
        melodic row.  `chops(drummer)` chops a drummer (a grid or drum
        clip, for any kit or MIDI out) or a break's slices
        (`chops(breakbeat(:jungle).slices(32))`) a bar at a time, jungle
        style: each bar a plain chop of the source's bar, with edits by
        `energy:` (a snare reversed into the next big hit, a snare a
        sixteenth early, a double kick, a stutter, snares climbing in the
        key's scale, ghosts moved) and a pitched snare roll ending every
        `phrase:` (8 bars; the rising roll at higher energy); `edits:
        %i[stutter climb]` picks the edits, `fill: :rise` the fill.  Pitched
        hits play pitched on every kit, and reversed hits backwards where
        the hit is a sample, as a swell on synthesized drums (`help
        :sampler` for `chop` of a drummer).  Steer them live: options like `density:`, `mutate:`,
        `energy:`, `chance:` take knobs (`knob(:busy)`, `cc(1)`, tempo LFOs,
        `knob(:reg).choose(A2..A4, A3..A5)` for `range:`), read for the
        start of what they steer.  `beats` reads every beat (`decide:
        :step`, `:bar`, `:cycle`, or a length), so a turn lands on the next
        beat and `turn :energy, 2.bars.lfo.square.at(0.1..1)` plays a busy
        bar, then a sparse one.  The melodic generators read once a cycle,
        a `lead:` (one beat) before it starts: a turn steers the next cycle,
        an LFO or a ramp gives its value at the cycle's start.  Takes replay
        it all; `generate(1.bar, busy: knob(:busy)) { |cycle, dice, busy:|
        }` hands them to your block.  They follow
        the session key live: `motifs(scale(:phrygian), 8)` (a scale
        without a root) plays phrygian on whatever root `key` sets, cycle by
        cycle; no source at all (`motifs(8)`, `melody(8, vary: true)`,
        `strikes`) is the key's own scale; `progression(:i, :VI, :III,
        :VII)` is a chord a bar on degrees of the key, so the lines re-voice
        into each chord and move when the key does.  The demo
        songs' and genre templates' generators are in the library:
        `L.gen` (`L.gen.koto_motif(seed: 3)`, `play L.gen.beat.techno`)
        and `L.flow` for their section chains (`help :library`);
        `lesson :generative` puts them on tracks step by step.  Drum beats
        are the family `L.gen.beat`: `rock`, `pop`, `halftime`, `funk`,
        `house`, `dnb`, `techno` (`L.gen.rock` finds `L.gen.beat.rock`),
        each with the knobs energy and swing on its track:
        `track :drums, kit(:acoustic); bg :drums, L.gen.beat.rock;
        turn :"drums/energy", 2.bars.lfo.square.at(0.2..1)` (a busy bar, then
        a sparse one, counted from where the turn lands: add `on: :bar`
        when the song is already playing).  `.morph` blends one generator
        into another, slot by slot: `bg :drums,
        L.gen.beat.dnb.morph(L.gen.beat.house)` (or `.morph(:house)`, a
        name in the same family) plays dnb at 0 and house at 1 of the
        track knob `:"drums/morph"` (`morph: 0.3` is where it starts;
        `turn :"drums/morph", 1, over: 8.bars`, an LFO, or a scene's
        `drums: { morph: 1 }`).  Each drum step (a beat of a melodic line)
        switches once on the way, notes both play stay, the anchors switch
        halfway, and the sides keep their own seeds and share knobs of one
        name.  Two of one kind only: a drum beat doesn't morph into a
        pitched line.
      TEXT
      commands :tones, :chord, :weights, :harmony, :progression, :generate, :strikes, :dice, :melody, :motifs, :beats, :rhythm, :chops
      note :generative
      see :sequences, :random, :long_form
      example 'a melody that blurs and changes key' do
        h = harmony(0 => scale(:dorian, :d), 1.bar => scale(:major, :f), loop: 2.bars).blur(0.2)
        line = melody(h, 8, range: A3..A5, vary: true).loop
        bg :try, line.synth(voices: 2) { |v| v.hz.triangle * v.env(0.005, 0.2, 0.3, 0.2) }.at(-14.db)
      end
      example 'a tune with phrase memory: a a b a, b answering a' do
        h = scale(:dorian, :d).weights + chord(:min7, root: :d).weights * 1.5
        tune = motifs(h, 8, form: %i[a a b a], answer: { b: :a }, range: A3..A5, around: D4)
        bg :try, tune.synth(voices: 2) { |v| v.hz.triangle * v.env(0.005, 0.2, 0.3, 0.2) }.at(-14.db)
      end
      example 'motifs over a chord progression, following the key' do
        key :a, :minor
        tune = motifs(progression(:i, :VI, :III, :VII), 8, range: A3..A5)
        bg :try, tune.synth(voices: 2) { |v| v.hz.triangle * v.env(0.005, 0.2, 0.3, 0.2) }.at(-14.db)
        key :d, at: bar(3)
      end
      example 'an evolving beat steered by a knob' do
        knob :energy, 0.3
        groove = beats(16, hold: 2, energy: knob(:energy)) do
          kick [1, 0, 0, 0] * 4, keep: [0, 4, 8, 12]
          clap [0, 0, 0, 0, 1, 0, 0, 0] * 2, keep: [4, 12]
          hat euclid(10, 16), mutate: 0.5, drift: 0.15, level: 0.7
          fill every: 4, snare: 0.7
        end
        bg :try, tr909(groove).at(-18.db)
        turn :energy, 0.9, over: 4
      end
      example 'a beat that alternates busy and sparse bars (a square LFO on its energy)' do
        knob :energy, 0.5
        bg :try, tr909(beats(16, energy: knob(:energy)) { kick [1, 0, 0, 0] * 4, keep: [0, 8]; hat [0.8] * 16 }).at(-18.db)
        turn :energy, 2.bars.lfo.square.at(0.05..1)
      end
      example 'break-chop phrases of a drummer, busier as the energy rises' do
        knob :energy, 0.4
        drummer = grid(16, kick: 'X.....x...X..x..|X.....x..xX.....', snare: '....X..3.2..X..3|.2..X..3.2..X.32',
                           hat: 'x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.')
        bg :try, kit(:acoustic).(chops(drummer, energy: knob(:energy), seed: 4)).at(-18.db)
        turn :energy, 0.9, over: 8
      end
      example 'one beat morphing into another (dnb at 0, house at 1 of the knob drums/morph)' do
        track :try_drums, :tr909, q: 1
        level :try_drums, -18.db
        bg :try_drums, L.gen.beat.dnb.morph(L.gen.beat.house)
        turn :"try_drums/morph", 1, over: 8.bars
      end
      example 'sparse bells over a drone' do
        bells = strikes(scale(:minor_pentatonic, :a).weights.over(A4..A6), every: 1.n8, chance: 0.5, gap: 2)
        bg :try, bells.synth(voices: 4) { |v| v.hz.sine * v.env(0.002, 0.8, 0, 0.8) }.at(-12.db) + 110.hz.triangle.at(-26.db)
      end
    end

    Help.topic :tempo, 'Tempo, tuning, and the timeline', group: :time do
      about <<~TEXT
        One transport for everything: tempo, a meter map, and bar numbers
        that stay stable.  `bpm 174` sets the song's base tempo, from bar 1
        on (later changes stay); `tempo 174` changes the tempo from here
        on.  Durations (`1.n8.dotted`, `2.bars`) follow the tempo;
        `1.beat.hz` locks a tone to the beat; `tuning` moves every Note.

        Tempo moves too: `tempo 140, over: 4.bars` ramps from where the
        tempo is (`accel`/`rit` say the same; `curve: :smooth`; `over:
        10.seconds`), with launch points (`tempo 90, over: 2, on: :bar`).
        `tempo :pace` follows a knob (`knob :pace, (90.bpm..180.bpm)
        .at(140.bpm)`), `tempo 4.bars.lfo.at(150..180)` a tempo LFO, read
        every 800 frames.  Scenes and sections take `tempo: [160, over:
        4]`.  Every tempo change, and `bpm`, is journaled and undoable,
        lands on its exact frame, and replays exactly from takes; a new
        tempo ends a ramp from where it is, and a new base moves a ramp
        that started from it.  A seek reads the tempo there: into a ramp,
        the ramp plays on from that point.  Bars, launches, clips, delays,
        and LFOs all follow.  `tap_tempo` on each beat sets the tempo from
        the fourth tap (the average of the last eight; a two-second pause
        starts again).
      TEXT
      commands :bpm, :tempo, :tap_tempo, :accel, :rit, :meter, :rewind, :seek, :bar, :transport, :tuning
      note :tempo_sync, :numbers_lengths_phases
      see :schedule, :clocks, :knobs
      example 'a tempo-locked wobble' do
        bg :try, 55.hz.saw.at(-16.db).lp4(400 + 1.beat.hz.lfo.triangle * 300 + 300).until(2.bars)
      end
      example 'an arpeggio speeding up' do
        bg :try, seq(C4, E4, G4, C5).n16.loop.tone.triangle.at(-24.db).until(4.bars)
        tempo 180, over: 3.bars
      end
      example 'a new base under the ramp' do
        bg :try, seq(C4, E4, G4, C5).n16.loop.tone.triangle.at(-24.db).until(4.bars)
        tempo 180, over: 3.bars
        bpm 90 # (the song's base: the ramp now starts from 90)
      end
    end

    Help.topic :schedule, 'Scheduling', group: :time do
      about <<~TEXT
        Most commands take a time of their own: `bg :fill, roll, at:
        bar(8, beat: 4)` is that beat exactly, `in: 2.bars` that long from
        now, `on: :beat` the next beat.  Without one, a new part starts at
        the next bar.  A line that acts on what plays (`resume`, `outro`,
        `swap :x, old => new`, `untrack`) looks at it when it lands, not
        when you type it; until then it waits in the queue.  A line whose
        bar has passed is left out.  `undo` and `redo!` take no bar:
        `at_bar(9) { undo }`.  An `outro` you type also cancels all that
        waits (blocks, and lines with `at:` or `in:`) where it lands; one
        in a song or a block doesn't.

        Blocks on the timeline are for several changes at one bar, repeats,
        and code that looks at that moment.  `at_bar`, `after`, `every`, and
        `at_marker` print how to stop them: `cancel 2`, by number
        (`scheduled` lists them), or `undo` right after you typed one.
        `cancel` alone cancels every scheduled block (`undo` puts back what
        is still to come), and in code a handle does it (`ticks = every(1)
        { ... }; ticks.cancel`).  A repeating block that raises three times
        in a row stops.
        `reset_scheduler` (or `panic`, which also stops the players)
        cancels everything, stops a song form, and replaces a stuck
        scheduler.  `cancel queued: :bass, kind: :stop` takes back a change
        still waiting to land (the queue pane's x; one undo step).
        Commands inside a block land exactly at its time, and each block is
        one undo step.  `at_bar`, `after`, and `every` take launch points
        too (`at_bar in: 2.beats`, `every 1.n4, on: :beat`).
      TEXT
      commands :at_bar, :after, :every, :scheduled, :cancel, :reset_scheduler, :marker, :at_marker
      note :method_modules
      example 'parts that come and go at their bars' do
        bg :try, 330.hz.triangle.at(-20.db)
        bg :try2, 440.hz.triangle.at(-22.db), in: 1.bar
        outro fade: 1, in: 2.bars
      end
      example 'a note that answers itself' do
        bg :try, 330.hz.triangle.at(-20.db).until(1.bar)
        after(1) { bg :try2, 440.hz.triangle.at(-22.db).until(1.bar) }
      end
      example 'ticks you can cancel' do
        bg :try, 330.hz.triangle.at(-20.db).until(2.bars)
        ticks = every(1.n4, on: :beat) { bg :tick, 880.hz.triangle.at(-26.db).until(1.n16) }
        after(1) { ticks.cancel }
      end
    end

    Help.topic :sets, 'Tracks, scenes, and undo', group: :arrange do
      about <<~TEXT
        The Set layer: tracks remember a patch and a clip, scenes are the
        state of every track, `go` launches one at its launch point
        (`on:`, `in:`, `at: bar(n)`).  Every command is one undo step,
        and `undo` takes back one at a time (at the next bar; `undo on:
        :now` at once; an undo of a turn lands at once anyway), also a
        redefinition that never got to play: three
        quick `track :bass` lines before the bar, then `undo`, plays the
        second; `redo!` steps forward again.
        Each track keeps the clips it has played as numbered slots (the
        clip matrix): `launch :bass, :bass_b` (or a slot number) plays one,
        and `tweak :bass, transpose: 2` (legato:, swing:, quantize:,
        :reverse, :halftime, :doubletime, :double, :half) plays a changed
        copy as a new slot, named with a version mark (`:bass_b_v2`, then
        `_v3`; `launch :bass, :bass_b_v2` plays it again); the clip pane
        shows what made it.  Note edits change single notes, picked by
        index (`tweak :bass, move: 1/16r, notes: 3`; lengthen:, velocity:,
        accent:, slide:, flam:, `add: [1/4r, 1/16r, E2]`, `:delete`,
        duplicate:, `shift: 1/16r, from: 1/2r`; a kit's `row: :sd`), and
        write the version as `seq(...)` or `events(...)` to edit by hand:
        what the clip editor (`ui.edit :bass`) runs for its keys.  A
        stopped track's tweak sets the clip its next launch plays.

        A library instrument is a patch too: `track :bass, L.inst.dnb.dnb_reese`
        (or `track :bass, :dnb_reese`, or with its clip: `track :bass, riff,
        :dnb_reese`).  A preset's params become the track's knobs
        (`turn :"bass/cutoff", 900.hz`; scenes take `"bass/cutoff": 3000`),
        `bind :bass, cutoff: :cut` makes one follow another knob, and
        `track :bass, L.inst.jungle_reese` again changes the instrument at
        its launch point (one undo step).  Track knobs take their params'
        full names (`:"bass/resonance"`); a short one (`:"bass/reso"`,
        `/freq`, `/q`) finds it too, with a note.  Genre patches' settings
        become knobs the same way (`track :bass, L.inst.acid`:
        `:"bass/cutoff"`), and so do a preset's params on a named player
        (`bg :pad, preset(:dnb_pad, midi: riff)`: `:"pad/cutoff"`).

        A track's effect insert follows its instrument: `track :keys,
        :tine_piano, fx: L.fx.reverb.hall` (or a chain, `fx: [:juno1,
        :hall]`).  `fx :keys, L.fx.dub` swaps it at the launch point, the
        notes playing on and the old effect's tail ringing out (one undo
        step); `fx :keys, :off` takes it out, `fx :keys` prints it as Ruby
        (`[:juno1, ->(sig) { sig.lp4(900) }]`), and `tracks` lists it.
        A library effect's params are the track's knobs, starting where
        the preset plays: `fx :pad, [L.fx.vintage, L.fx.sweep]` makes
        `:"pad/fx/rate"`, `:"pad/fx/mix"`, and `:"pad/fx/mix2"` for the
        second effect's mix (`turn :"pad/fx/mix", 0.8`; `knobs` lists
        them).  Some turn live; the rest rebuild the track where they
        land (a hall's room_size, a phaser's stages, a choice like its
        shape, by number).
        `track :pad, :tape_pad, level: -11.6.db, pan: -0.3` sets its fader
        and pan as it is defined (saved sets write them there).  Defined
        again (`track :pad, :tine_piano`), a track keeps its q:, fade:,
        nudge:, clock:, and lead: (give one, or nil for the default).
        `untrack :clap` removes a track from the set (it stops on the next
        beat, no long fade; its knobs and their bindings go with it, its
        level stays; undo brings it all back; d twice in the tracks
        pane).  `untrack`, `unplay`, and `unbus` each take out whatever
        has the name: a track, a player, or a bus.
        `track(:bass)` alone is the track, so `track(:bass).clip` is its
        clip, and `tweak(:bass) { it.legato(1) }` changes that clip with
        any clip method.  A clip played on a name nothing has is refused,
        with the near names (`bg :light, riff` for `:lights`).  `clear_set` stops
        everything and takes out the whole set (tracks, scenes, flow,
        knobs, buses, master chain; tempo and key stay), one undo step;
        a `demo` does it first.
        A track's insert is its `master { }`: a Proc takes the track's signal,
        `fx :drums, -> { it.softclip(0.1, 0.9).limiter(ceiling: -6.db) }`;
        saved sets keep it as written, and its numbers bind like a
        patch's: with `fx :pad, ->(sig) { sig.lp4(900) }`, `bind :pad, lp4:
        :cutoff` makes the knob `:"pad/fx/cutoff"` (`nth:` counts the
        patch's own calls of that name first).  A knob in it turns too
        (`mix: knob(:cross)`): at once, or, where the effect reads it only
        as it is built, at the next bar.  Mono and stereo convert (a stereo
        graph into a mono mix mixes down); a graph wider than stereo (four
        channels) is refused: `.mono` or `.matrix(rows)` first.
        In `ui :sound` the library picker's Enter on an effect does this
        for the inspected track.

        A scene sets a track's knobs with a track hash, one key saying
        everything about the track: `scene :intro, drums: { clip: beat,
        energy: 0.2 }`, `scene :build, drums: { energy: [0.8, over:
        :section], fill: 0.7 }`, `scene :drop, drums: { energy:
        2.bars.lfo.square.at(0.2..1) }`.  Values are what `turn` takes (a
        number, `[value, over:, curve:, from:]`, an LFO or knob name);
        `level:` is the track's automation level, which multiplies the
        level set by hand (`level :drums, -6.db`), so `level: 1` is "at
        the level" and a scene never undoes your fader.  Without `clip:` the track plays on
        what it plays, even in a full scene (`clip: :off` stops it).  It is
        the same as the quoted keys (`drums: beat, "drums/energy": 0.2`),
        which still work; saved sets print the hash.  `over: :section`
        ramps to the end of the form section playing where the scene
        lands (`help :flow`).
      TEXT
      commands :track, :tracks, :untrack, :unplay, :clear_set, :fx, :scene, :scenes, :go, :launch, :tweak, :quant, :undo, :redo!, :changes, :swap
      note :arrangement
      see :flow, :knobs, :now, :library
      example 'two scenes' do
        track(:try_bass, q: 1) { |c| c.tone.saw.at(-10.db).lp4(500, resonance: 0.3) * c.amp_env }
        scene :try_a, try_bass: seq(A1, rest, A1, A2).n8.loop
        scene :try_b, try_bass: seq(F1, rest, F1, F2).n8.loop
        go :try_a
        go :try_b, in: 1.bar
      end
      example 'a library instrument on a track, its cutoff a knob (at the library\'s level: loud)', sound: false do
        track :try_bass, :dnb_sub, q: 1
        bg :try_bass, seq(A1, rest, A1, A2).n8.loop
        turn :"try_bass/cutoff", 80.0, over: 2
      end
      example 'a track hash: the clip and a knob in one key, then a ramp (at the library\'s level: loud)', sound: false do
        track :try_bass, :dnb_sub, q: 1
        bg :try_bass, seq(A1, rest, A1, A2).n8.loop
        scene :try_low, try_bass: { clip: seq(A1, rest, A1, A2).n8.loop, cutoff: 60.0 }
        scene :try_open, try_bass: { cutoff: [120.0, over: 2] }
        go :try_low
        go :try_open, in: 1.bar
      end
      example 'an effect insert on a library instrument, swapped at the next bar', sound: false do
        track :try_keys, :funk_keys, q: 1, fx: L.fx.hall
        bg :try_keys, seq(A3, C4, E4, G4).n8.loop
        fx :try_keys, L.fx.dub
      end
      example 'launch and tweak a clip' do
        track(:try_bass, q: 1) { |c| c.tone.saw.at(-10.db).lp4(500, resonance: 0.3) * c.amp_env }
        bg :try_bass, seq(A1, rest, A1, A2).n8.loop.named(:try_riff)
        tweak :try_bass, transpose: 12
        launch :try_bass, :try_riff, in: 1.bar
      end
    end

    Help.topic :flow, 'Song forms', group: :arrange do
      about <<~TEXT
        `flow do intro 4; verse 8; ... end` plays sections (scenes of the
        same name) with labels, gotos, and picks decided at commit points;
        perform it with loop!, onward, goto, skip, finish, practice, seek.
        Sections as data: `flow [[:intro, 4], [:verse, 8, { times: 2 }]]`
        or `flow({ intro: 4, verse: 8 })`, and in a block `send(name,
        bars)` plays a section whose name is in a variable.
        `flow` alone shows it (where it is, what comes next, how to end
        it), `sections` lists its sections like `players` (the one playing,
        the next), `section` alone names the one playing; `start` (or
        `play`, `go` with nothing) plays the loaded flow (its first
        section's tracks start together, first notes included, once the
        last is built: "starting: building 4 tracks ...") and `pause` (NAV
        Space) toggles: the bar stops, sounding notes
        release, loops and drones fade out and hold their place, and
        echoes and reverbs ring out; playing on (`pause` again, `start`,
        `unpause`, or a bare `resume`) doesn't retrigger notes (`start resync: true`
        puts tempo-synced LFOs back on the grid).
        `suspend` is the old freeze (silence, nothing renders).  `outro
        in: 4.bars` and `stop :all` end the flow too; `go :scene` during
        it seeks the flow to the next section playing that scene (else the
        nearest behind;
        `go :drop, section: :drop2` picks one; a scene no section plays
        ends the flow: you're driving).

        Sections turn knobs as each pass starts: `drop 8, cut: 8000`, and a
        track's knobs as its track hash, `build 16, drums: { energy: [0.8,
        over: :section], fill: 0.7 }` (clips come from the section's
        scene).  `over: :section` ramps from where the change lands to the
        end of that section pass: a whole 16-bar build, the rest of the
        section for a `turn` or `go` while the flow plays.  Each pass turns
        again from where the knob is, so a `times: 2` or `loop!` section
        ramps on its first pass and holds the value after (`from:` starts
        each pass over).  With no flow playing it says so; write `over: 4`.
      TEXT
      commands :flow, :start, :pause, :unpause, :play_form, :section, :sections, :loop!, :onward, :unloop!, :goto, :skip, :finish, :practice, :seek, :marker, :meter, :suspend
      note :arrangement
      see :sets, :long_form
      example 'a tiny song form' do
        track(:try_lead, q: 1) { |c| c.tone.triangle.at(-12.db) * c.amp_env }
        scene :try_intro, try_lead: seq(A4, E4).n4.loop
        scene :try_verse, try_lead: seq(A4, C5, E5, C5).n8.loop
        scene :try_outro, try_lead: seq(A4).n2.loop
        flow do
          try_intro 1
          label :top
          try_verse 2
          goto :top, times: 1
          try_outro 1
        end
      end
    end

    Help.topic :long_form, 'Long forms: markov, lsystem, generate', group: :arrange do
      about <<~TEXT
        Forms that write themselves.  `markov(still: { drift: 3, hush: 1 },
        drift: { bloom: 3, still: 1 }, ...)` is a chain of section names
        (weights pick what follows; `outro: {}` ends it and the next draw
        starts over; `[a, b] => { ... }` rules make it second order;
        weights may be knobs, read where the flow decides).  `lsystem(%i[intro
        body outro], body: { %i[build drop body] => 2, %i[build drop] => 1 })`
        rewrites a word a few `generations:`, so the song grows self-similar.
        Both are pure functions of their seed.  `chain.flow(still: 6, drift:
        4..8)` plays forever (`sections: 12` writes the first 12 out);
        `lsys.flow(...)` writes the word out.  Inside a flow, `generate
        chain, still: 6, drift: 4..8` plays one drawn section per pass,
        decided at each commit point (Ranges and Arrays draw lengths per
        occurrence; `sections: 4` per visit; `goto :hush` forces a state;
        `length: 128` bounds a run: past 128 bars the chain heads for its
        end the shortest way, as `genre(:techno).endless(length:
        600.seconds)` does).  A section may play for different lengths (`chorus 16` ... `chorus
        8`).  `seek 1000` in a generated flow plays what an uninterrupted
        run plays there (`form.plan(seed: 1).at(999)` shows it).  The
        genre templates' chains are in the library: `L.flow.techno_chain`
        (`flow L.flow.techno_chain` plays it with its section lengths;
        `generate L.flow.dnb_chain(seed: 3)` inside a flow).
      TEXT
      commands :markov, :lsystem
      note :generative
      see :flow, :generative, :genres
      example 'a chain and a growing word', sound: false do
        moods = markov(still: { drift: 3, hush: 1 }, drift: { bloom: 3, still: 1 }, bloom: { hush: 2, drift: 1 }, hush: { still: 1 }, seed: 7)
        song = lsystem(%i[intro body outro], body: { %i[verse chorus body] => 2, %i[bridge chorus] => 1 }, generations: 3, seed: 2)
        [moods.take(8), song.word]
      end
      example 'a form that decides itself as it plays' do
        track(:try_lead, q: 1) { |c| c.tone.triangle.at(-12.db) * c.amp_env }
        scene :try_low, try_lead: seq(A3, E4).n4.loop
        scene :try_high, try_lead: seq(A4, C5, E5, C5).n8.loop
        scene :try_end, try_lead: seq(A4).n2.loop
        ways = markov(try_low: { try_high: 2, try_low: 1 }, try_high: { try_low: 1, try_end: 1 }, try_end: {}, seed: 4)
        flow do
          generate ways, try_low: 1, try_high: 1..2, try_end: 1
        end
      end
    end

    Help.topic :demo, 'A demo set to explore', group: :arrange do
      about <<~TEXT
        `demo` loads a whole set into the session, paused at bar 1: Night
        Bus (bin/songs/night_bus_flow.rb), tech house at 126 BPM with 12
        tracks, 12 scenes, 5 knobs, a master chain, and its song form;
        `demo :tunnel_vision`, `demo :n109`, and `demo :memory_card` load
        the others (the list is below; in N109, `turn :variant, 0, over:
        8.bars` moves the whole song from its second version to its
        first).
        Nothing plays until you do something: `go :groove` launches a
        scene, `turn :cut, 3000, over: 2` opens the hook's filter, `play_form
        demo.form` plays the whole song (steer it with `loop!`, `onward`,
        `finish`), and `tracks`, `scenes`, `knobs`, `ui :tiles` show what
        is there.  A demo replaces the set before
        it, another demo or your own: it stops everything and clears the
        set first (`clear_set`), and `undo` puts that set back.  The set is a set document in
        mb-sound's presets/ (saved by bin/save_presets.rb), so `save :mine,
        set` keeps your changes.
      TEXT
      section do |d|
        # (fixes-15: the maintainer's note asked for the list here, not a
        # pointer to it)
        d.heading('The demos  (demos prints this list)')
        d.rows(DemoMethods::DEMOS.map { |name, about| ["demo #{name.inspect}", about] }, max_label: 22, wrap: true)
      end
      commands :demo, :demos
      note :arrangement
      see :sets, :flow, :knobs, :presets
      example 'the demo sets', sound: false do
        demos
      end
    end
    Help::TOPIC_ALIASES.merge!(demos: :demo)

    Help.topic :genres, 'Genre templates', group: :arrange do
      about <<~TEXT
        `genre :dnb` is a template of a genre: tempo, form, drum grids and
        fills, track roles with suggested presets, scenes, mix targets, and
        tips.  `genre(:dnb).short.play` plays it, `.setup` sets its key and
        makes its tracks, buses, and scenes to play by hand (its seqs are
        written in its key, so `key :g` later moves them), `.to_ruby` prints it, and a block
        or keywords change any part (:dnb, :jungle, :ambient, :funk, :house,
        :techno).  Templates route roles into buses (`bus :hall, [:reverb,
        :hall, { mix: 1 }]`, `role :pad, ..., send: { hall: -12.db }`, `to:`)
        and duck from the drums' own kick (`sidechain :drums, only: :kick`;
        `duck: -8.db` on a role); jungle chops `breakbeat(:jungle)` with
        `brk.chop`, ambient's bowls loop on clocks in seconds and its
        weather (rain, wind) runs through a hiss bus.  `save :x, set` after
        `.setup` keeps the buses and routes.
      TEXT
      commands :genre, :genres
      note :genres
      see :flow, :sets, :presets
      example 'a genre in numbers', sound: false do
        t = genre(:jungle)
        [t.tempo, t.form.steps.first(3), t.roles.keys, t.mix.summary]
      end
      example 'the techno template, its routing', sound: false do
        t = genre(:techno)
        [t.sidechain, t.buses.keys, t.roles[:stab].sends, t.form.bars]
      end
    end

    Help.topic :knobs, 'Knobs and snapshots', group: :perform do
      about <<~TEXT
        Named values that graphs read (`knob(:cut)`) and you turn, with
        ramps, launch points, MIDI learn, snapshots, and crossfades.

        Tab completes knob names, a section at a time: `turn :lead/` and
        Tab puts in the quotes, `turn :"lead/env/` lists what is in it.

        MIDI learn: `learn :cut` (or a parameter, `learn
        :"pad/filter/cutoff"`) binds the next panel control moved on any
        device (a keyboard's knob or slider, a BCF2000 fader, a controller
        on the default input) and says what it caught (`learned :cut:
        KRONOS knob 3 (cc 79)`, and the knob that control moved until
        then), or a play control it passed by; `unlearn :cut` forgets it.
        It is the set's
        binding, saved with the set as an `assign` line naming what was
        learned (`assign :"pad/filter/cutoff", cc: 24, input: "KRONOS"`;
        type one to name a controller outright, channels counting from 1:
        `assign :cut, nrpn: 129, channel: 16`), and it wins over the
        sound's own controller (`cc:` in its code, `knob :cut, cc: 74`) and
        over a device's columns (`help :surface`) on every page until
        `unlearn`.  One move turns one
        thing.  A control without a motor picks the value up (it moves
        nothing until it passes where the value is); a motor fader jumps
        and is moved when another hand turns its value.  A switch learned
        is on while held, or `button: :toggle` on its `assign` line
        (`button: :unit_toggle` for a switch that sends on and off at
        alternate presses by itself, as the KRONOS's panel switches do).
        Keys, pitch bend, and aftertouch are never learned, nor the
        wheels, joystick, and pedals of a device with a profile
        (`surface`); any other keyboard's mod wheel or pedal is.  `ui.show :midi_cc_history` lists controllers as
        they move, named.  An NRPN or RPN moved is learned as itself at full
        14-bit resolution, by its 14-bit number as a BCF2000 shows it
        (`nrpn: 151`; a knob's own `cc: { nrpn: 151 }`, `cc: { rpn: 0 }`; its MSB and LSB, `{ nrpn:
        [1, 23] }`, work too and print as the number).  A controller sending 14-bit pairs (1
        with 33) is learned as itself, `cc: 1`, and follows the pair's
        14 bits once the input shows they belong together (`knobs` says
        "following 14-bit pairs"); `learn :cut, bits: 14` asks for the
        pair at once (`cc: [1, 33]`), `bits: 7` pins 7 bits.  An encoder
        that steps a parameter (Data Increment/Decrement) moves its knob
        1/128 of the range per step (`step: 1/64r` on the knob for more).
        Turns
        are journaled and undoable.  Read a knob before defining it and it
        starts at 0.5 of 0..1 (with a note); `knob :cut,
        (100.hz..8000.hz).at(800.hz)` later sets it up, and whatever reads
        it keeps reading.

        Values bring their units: `knob :cut, (150.hz..8000.hz).at(2400.hz)`
        (or `2400.hz.in(150.hz..8000.hz)`) is in Hz and turns in octaves,
        and `turn :cut, 3000.hz` works; -12.db knobs turn in dB.  Common
        names bring a range: `knob :pan, 0.0` is -1..1, `knob :mix, 0.3`
        0..1, `knob :cutoff, 800.hz` 20 Hz..20 kHz.  A turn past the
        range is limited to it, with a warning; `clamp: false` lets a knob
        go out of bounds (the range still scales MIDI and the screen).
        Float ranges are continuous, Integer ranges with Integer values
        (1..8) click in steps.

        Keyframes move a knob through values over time: `turn :space, 0 =>
        0.3, 1.n8 => 0.5, 1.n4 => 0.62` (a monotone cubic through them in
        the knob's scale; `curve: :linear`, `:step`, or a Curve name).  A
        held key in the racks pane prints its gesture this way, fitted to
        the fewest keys within 1/1000 of the knob's range (knobs read with
        `choose` keep their steps).  Takes keep the raw steps, so a replay
        sounds as you played it; `smooth_gesture` makes the last gesture the
        fitted curve on purpose (undoable).

        A number written in a line needs no knob to try values: recall the
        line (Up), put the cursor on the number (Alt-Shift-Left/Right jump
        between numbers), and Alt-Up/Alt-Down step it and run the line
        again, landing where the line lands (`help :ui` has the keys).

        Every track has a knob for every number its code gives a filter
        or an envelope, by path, designed or not (`knobs :wah, :all` lists
        them; `knobs :wah` its panel, `knobs :all` everything; `knobs
        /voices/` or `knobs :cutoff` finds them by part of a name, `knobs
        :wah, /attack|release/` among one track's), and
        arithmetic with numbers is cables around them (its
        operands turn): with `e = v.env(0.002, 0.3, 0, 0.2)`,
        `v.hz.saw.lp4(e * 1500 + 250)` is the cutoff knob at 250, `turn
        :"wah/lp4/cutoff", 400`, and the envelope's amount,
        `turn :"wah/lp4/cutoff/env.amount", 1800`; `lfo.at(0.1..0.6)` is
        the knob at the center, 0.35, and the amount half the span, 0.25.
        `ruby :wah` prints them back as written (`e * 1800 + 400`), and
        `compare :wah` and `revert :wah` go back to the code's numbers, or
        to what `update! :wah` wrote; a saved set keeps both, the
        definition in its code and the edit on a knob line.
        How many notes a synth plays at once is a knob too: `turn
        :"wah/voices", 12` while a chord sounds (whole numbers, 1 to 32).
        What sounds goes on; with fewer voices than notes held, the oldest
        stop.  A sound that plays one note at a time has none: type its
        line again with the `voices:` you want.

        Longer arithmetic is one knob plus one cable per source: in
        `lp4(e * 1500 + lfo * 200 + 400)` the knob is at 400, `env.amount`
        1500, `lfo.amount` 200; `2000 - e * 1500` is the knob at 2000 and
        `env.amount` -1500; `(e * 1500 + 250) * 2` the knob at 500 and
        `env.amount` 3000.  Every wire into a sum or into a filter's input
        has a level, at 1 where none was written (`turn
        :"wah/lp4/input/saw.level", 0.5`).  An amount reaches over the
        whole range of what it moves.  A graph typed at the console gets
        the same knobs: `bg :wah, 220.hz.saw.lp4(0.5.hz.lfo * 1500 + 250)`
        has `:"wah/lp4/cutoff"` and `:"wah/lp4/cutoff/lfo.amount"`.

        Each instrument has knobs of its own.  Give a track another one
        and it waits for its bar: a line you type then (`turn
        :"lead/cutoff", 900`) is for the new one and is heard when it
        lands, while your faders, controllers, and screens stay on the
        one you hear and move over with the sound.  `undo` brings the old
        one back as you left it, its live cables with it.

        One hand can move several: `link :bright, "pad/cutoff" =>
        400.hz..8000.hz, "pad/release" => 0.2..1.5` makes a knob of 0 to 1
        that takes each across its own range (a macro), and `link
        :"keys/dub/space", :"pad/dub/space"` has the second play what the
        first one is at.  Two sections link every parameter both have
        (`link :"pad/filter", :"keys/filter"`).  Turning one that follows
        takes it out of the link; `undo`, or the `link` line again, puts
        it back.

        `turn :cut, 0.2.hz.lfo.at(400..2000)` has an LFO (or any node, or
        another knob by its name) move the knob itself; `turn :cut, 800`, a
        number again, takes it off, and so does `undo`.

        Any knob takes a cable, one of the set's too: `wire :cut,
        0.2.hz.lfo, 1.oct` for everything that reads `:cut`, `wire :cut,
        :velocity, 1.oct` for each voice by its own note, `wire
        :"pad/level", 4.hz.lfo, 0.3`.  `unwire :cut` takes them off
        (`help :wire`).

        `snap :"pad/filter", :dark` remembers one section (or a track, or
        a parameter), so `recall :dark` leaves the rest as it is; `snap
        :dark` remembers every knob, and what moves it: one that was on an
        LFO goes back to it.  Knobs that follow a link stay with
        it.  A saved set keeps its snapshots (a moving knob as the number it
        was at), each as a line you can type
        too: `snap :dark, "pad/cutoff" => 400.hz` remembers that value
        and turns nothing.

        A track's knobs turn together by their short names: `turn :drums,
        energy: 0.8, fill: 0.3` (one undo step), and `over:`, `curve:`,
        `from:` apply to each (`turn :drums, energy: 1, fill: 1, over:
        :section` ramps to the end of the playing section).  Scenes and
        sections write the same as track hashes: `scene :build, drums: {
        energy: [0.8, over: 4] }`.  A name the track doesn't have suggests
        its knobs.
      TEXT
      commands :knob, :knobs, :turn, :link, :links, :snap, :snaps, :recall, :xfade, :learn, :unlearn, :assign, :unassign, :smooth_gesture
      note :arrangement
      see :sets, :now
      example 'a filter knob' do
        knob :try_cut, (100.hz..8000.hz).at(400.hz)
        bg :try, 55.hz.saw.at(-14.db).lp4(knob(:try_cut), resonance: 0.5)
        turn :try_cut, 4000, over: 2.bars
      end
      example 'a macro: one knob for the cutoff and the resonance' do
        track(:try, seq(A2, C3, E3, G3).n8.loop) { |clip| clip.tone.saw.at(-14.db).lp4(600, resonance: 0.3) }
        bg :try
        link :try_bright, 'try/lp4/cutoff' => 300.hz..6000.hz, 'try/lp4/resonance' => 0.6..0.1
        turn :try_bright, 1, over: 1
      end
      example 'a gesture in keyframes' do
        knob :try_cut, (100.hz..8000.hz).at(400.hz)
        bg :try, 55.hz.saw.at(-14.db).lp4(knob(:try_cut), resonance: 0.5)
        turn :try_cut, 0 => 400, 1.n4 => 3000, 1.n2 => 900, 1.bar => 2400
      end
    end

    Help.topic :mixing, 'Levels, mute, solo, master', group: :perform do
      about <<~TEXT
        A track is a channel strip: its instrument, its effect insert
        (`fx`), then its fader and pan, then out and its sends.  The level
        is its fader: `level :bass, -6.db` (now, at a launch point, or
        `over: 4`; `track :bass, ..., level: -6.db` as it is defined),
        unity until set, after its fades and before its mute; `turn :bass,
        0.5` works too (the knob :"bass/level").  Scenes and sections set
        an automation level on top (`bass: -6.db`, `bass: { level: 0.5 }`;
        the knob :"bass/auto", shown as "auto" in `tracks`), which
        multiplies it, so a scene's `level: 1` is your level and a launch
        never undoes it.  `pan :hats, 0.3` places it
        (-1 left, 0 the center, 1 right; the knob :"hats/pan", scenes take
        `hats: { pan: 0.3 }`); post-fader sends follow it.  Level, pan,
        `fx`, and sends stay through a new instrument (`track :pad,
        other`).  Sidechain readers and pre-fader sends hear tracks before
        the fader and pan; `key_level :kick, -6.db` sets how hard a track
        drives readers (the knob :"kick/key").  Mute and solo
        with a 5 ms declick or synced fades (muted players sleep); master
        effects run on the whole mix and swap at launch points.  The
        master gain comes before the master chain (a limiter keeps its
        ceiling); `master_gain 2.db, post: true` moves it after.  The
        master trim is a knob always right before the chain, at 0 dB until
        turned: `turn :"master/trim", -6.db` (also `over: 4`, launch
        points, `learn :"master/trim"`, scenes) rides how hard the mix
        drives a chain that saturates, while the master gain stays the
        bus level (-10 dB of headroom, before or after the chain).  `master
        { it }` and `master_gain 0.db` play the mix as it is (no safety
        limiter, no -10 dB master gain); the monitor trim (`help.level`,
        `monitor_gain`) only turns down.  `preview_gain` is for what `play`
        plays beside the mix, which the master gain never touches: pull the
        mix down and still listen to something new.
      TEXT
      commands :level, :pan, :key_level, :mute, :unmute, :solo, :unsolo, :mutes, :master, :master_gain, :monitor_gain, :preview_gain
      note :arrangement, :master_effects
      see :buses, :dynamics, :mastering
      example 'a level down over a bar' do
        bg :try, 110.hz.saw.at(-20.db).until(2.bars)
        level :try, -12.db, over: 1
      end
      example 'a pan across over two bars' do
        bg :try, 220.hz.triangle.at(-20.db).until(3.bars)
        pan :try, -1
        pan :try, 1, over: 2
      end
      example 'a quick master chain' do
        bg :try, 110.hz.saw.at(-20.db).until(2.bars)
        master { |mix| mix.softclip.limit(ceiling: -1.db) }
        after(3) { master nil }
      end
    end

    Help.topic :mastering, 'Mastering presets and loudness targets', group: :perform do
      about <<~TEXT
        `master :club` (also :streaming, :quiet, :vinyl, :hot) ends the master
        chain with a mastering preset: mono lows, glue, limiter, and a
        loudness target.  Renders reach the target exactly (two passes);
        live, `ride: true` rides the gain toward it.  `masters` lists them,
        `master(:club) { |mix| fx }` puts your effects first, and
        `render 'x.flac', master: :streaming { song }` or a song's
        `--master club` masters any song.  `:club` reaches its target with
        the loudest 16 bars (`loudest_bars:`; windows on bar lines) instead
        of the whole song, so breakdowns stay under the drops; `measure:
        :integrated` targets the whole song, and `measure: :bars` (`:hot`'s
        default) the level the quieter quarter of the bars sit at
        (`percentile: 0.25`), so a clipping chain closes the gap from the
        drops to the breakdown.  `measure: :sections` gives each section of
        the song form its own trim: the loudest reaches the target, the
        others keep `energy:` (0..1) of their distance under it in the mix.
        `master :vinyl, clip: true` rounds off peaks so a kick-led mix can
        reach its target; options a preset would ignore raise.  `master
        :match, reference: 'their_track.flac'` masters like a reference:
        its loudness and true peak, and renders turn the mix's spectral
        tilt toward the reference's (scripts: `--reference FILE`;
        `Mastering.reference(path)` shows what it measured).  Its
        `measure:` reads the song and the reference alike: `:integrated`
        (the default), `:loudest` (the loudest `loudest_bars:` bars), or
        `:histogram` (the center of the bars' loudness distribution).
        The master gain (-10 dB by default: `master_gain`, `render(gain:)`)
        applies with or without a preset, so `master: nil` (no preset, the
        default) is not unity gain, and render reports and warnings measure
        after it.  Without a master chain the live output (not renders or recordings)
        ends in a transparent safety limiter at -1 dBFS; `master` says so,
        and any chain or preset replaces it (then a line says so when the
        live output goes over full scale).  The phones of a `cue` have a
        limiter of their own, always on.  For the mix unprocessed up
        to full scale (a test tone straight to the sound card): `master {
        it }` and `master_gain 0.db`, with the monitor trim at 0 dB (it
        only turns down; raise the system volume for more).

        The master chain keeps as an effect rack: `master.save_rack :glue`
        writes the chain `master` shows as a rack document (a preset at its
        end as `.master(:club)`; knobs it reads become rack knobs at their
        current values, `:"glue/cut"`) and defines rack `:glue`;
        `master.save_rack! :glue` replaces it.  `master :glue`, `master
        rack(:glue)`, or `master arack { |sig| ... }` plays a rack as the
        chain, and `fx :drums, :glue` puts it on a track.  A preset's name
        (`:club`) always plays the preset, so racks can't be saved under
        one.
      TEXT
      commands :masters, :master, :render
      dsl :master, :ride
      note :master_effects, :dynamics
      see :mixing, :loudness
      example 'a preset at the listening level (drive: keeps the level fixed)' do
        bg :try, 110.hz.saw.at(-20.db).until(2.bars)
        master :quiet, lufs: -35, drive: 0.db
        after(3) { master nil }
      end
    end

    Help.topic :buses, 'Buses, sends, sidechains', group: :perform do
      about <<~TEXT
        Named buses with their own effects: tracks send a level to them
        (`send:`, `feed`) or play all of their sound into them (`to:`): one
        kind of bus for reverbs, groups, and returns alike.  A track that
        sends is still heard itself, so an effect on a send plays only its
        own sound: `reverb(:hall, mix: 1)` (or `dry: 0`), since a plain
        `reverb(:hall)` passes the dry sound too, and an echo takes `dry:
        0` (`s.delay(3.n16, feedback: 0.4, dry: 0)`).  `send:` is
        post-fader; `pre_send: { verb: -6.db }` is pre-fader (after fades,
        before the level), so `level :lead, 0` silences the dry sound while
        the reverb still gets it, though a muted track sends nothing;
        `pre_mute_send:` keeps sending while muted too.  `feed :lead, :verb,
        -6.db, pre: true` (`pre: :mute`, `pre: false`) switches live.
        A send is named :"keys>verb": `turn :"keys>verb", -6.db`,
        `mute :"keys>verb"` (its level kept); `unfeed :keys, :verb` takes it
        out, `unfeed :keys` all of them, and `unbus :verb` the bus with
        everything that feeds it, each one `undo`.  Every number in a bus's
        effects is a knob, as in a track: `turn :"verb/reverb/decay", 4`,
        `knobs :verb, :all` (the master's: :"master/compress/threshold").  A bus can feed another too: `feed :echo, :verb, -12.db`.  `to:` and `send:`
        given with a playing track land with its new sound.  Buses ring out on their own,
        sleeping when quiet.  `duck(:drums, only: :kick)` and `bus(:drums)`
        read a bus or track by name on the exact sample, pre-fader (a
        track's `level` doesn't move the duck; `key_level :kick, -6.db`
        does, and same-named players crossfading add up).  Buses mute and
        solo like tracks (a solo keeps the buses it feeds).  A trigger track
        (`sidechain :pump, grid(16, 'x...x...').loop`) is a sidechain line
        nobody hears: `duck(:pump)` reads it, scenes and `launch` play it
        like any track, and it never reaches the mix, stems, or CUE
        (`shape: env(0, 0.08)`, or a block: closed hats as the key; also
        `pump`).  `level :pump, 0` turns the pump off (a trigger track's
        level is its only fader; scenes and sections take `pump: 0`,
        `pump: 1`, an automation level times yours), or `stop
        :pump`.  In a kit,
        `voice :trigger, silent: true` plays a row only for
        `duck(:drums, only: :trigger)`.
      TEXT
      commands :bus, :unbus, :buses, :feed, :unfeed, :routes, :sidechain, :sidechains
      dsl :duck, :compress
      note :buses
      see :mixing, :dynamics, :knobs
      example 'a shared reverb send' do
        bus(:try_verb) { |sig| sig.reverb(:room, mix: 1) }
        bg :try, seq(A3, C4, E4, rest).n8.loop.tone.triangle.at(-20.db).until(1.bar), send: { try_verb: -6.db }
      end
      example "turn a number in a bus's effects" do
        bus(:try_verb) { |sig| sig.reverb(:hall, mix: 1) }
        bg :try, seq(A3, rest, rest, rest).n4.loop.tone.triangle.at(-20.db).until(2.bars), send: { try_verb: -6.db }
        turn :'try_verb/reverb/decay', 1.5
      end
      example 'turn, mute, and take out a send by its name' do
        bus(:try_verb) { |sig| sig.reverb(:room, mix: 1) }
        bg :try, seq(A3, C4, E4, rest).n8.loop.tone.triangle.at(-20.db).until(1.bar), send: { try_verb: -6.db }
        turn :'try>try_verb', -12.db
        mute :'try>try_verb'
        unmute :'try>try_verb'
        unwire :'try>try_verb'
      end
      example 'a pre-fader send: only the reverb, no dry sound' do
        bus(:try_wash) { |sig| sig.reverb(:hall, mix: 1) }
        bg :try_lead, seq(E4, G4, B4, rest).n8.loop.tone.saw.at(-24.db).until(1.bar), pre_send: { try_wash: 1 }
        level :try_lead, 0
      end
      example 'duck a pad by the kick of a drum track' do
        track(:try_drums) { |k| tr808(k).at(-14.db) }
        bg :try_drums, grid(16, kick: 'x...x...x...x...').loop
        bg :try, 110.hz.saw.at(-24.db).lp4(900).duck(:try_drums, only: :kick).until(1.bar)
      end
      example 'duck a pad by a trigger track nobody hears' do
        sidechain :try_pump, grid(16, 'x...x...x...x.x.').loop
        bg :try, 110.hz.saw.at(-14.db).lp4(900).duck(:try_pump, amount: -12.db).until(1.bar)
      end
    end

    Help.topic :cue, 'CUE: audition in the phones, then launch', group: :perform do
      about <<~TEXT
        `cue :acid, sound` plays a part in the headphones only, in time with
        the set (player :"acid/cue"); `launch :acid` brings that same graph
        to MAIN at the launch point (a track's `q:`, else the next bar),
        crossfading over `fade:` and replacing what played as :acid.  `cue
        :bass, clip` cues a track's patch on another clip; `cue :drums`
        pre-listens a playing part without touching MAIN.  `uncue` ends
        them, `cues` lists them.  The phones mix: `turn :phones, -6.db`,
        `cue_mix 0.5` (0 CUE only, 1 MAIN only; `save: true` keeps it).
        `cue :drop` cues a scene's changed tracks, `launch :drop` launches
        the scene with them.  A 4-channel output (`CUE_OUTPUT=ports`, JACK
        ports cue_1/cue_2) gives CUE its own channels; on 2 channels CUE
        splits them (MAIN mono left, phones right) from the first cue, or
        `cue_output :phones` / `:off`.  The phones have a safety limiter
        of their own at -1 dBFS, under a master chain too, so a loud cue
        never turns MAIN down.  Renders never include CUE.  `play x` goes
        to the phones too once CUE has channels of its own (it never splits
        a 2-channel output by itself).
      TEXT
      commands :cue, :launch, :uncue, :cues, :cue_output, :cue_mix
      note :cue
      see :sets, :knobs, :mixing
      example 'pre-listen a part, then launch a cued one' do
        bg :try, 110.hz.saw.at(-20.db).lp4(900).until(2.bars)
        cue :try
        cue :try_hi, 330.hz.triangle.at(-26.db).until(2.bars)
        launch :try_hi, on: :beat
      end
    end

    Help.topic :racks, 'Racks: reusable graphs with typed ports', group: :perform do
      about <<~TEXT
        A rack is a piece of graph you can reuse, like a Proc: `mrack` takes
        notes, `irack` notes and makes audio, `arack` audio, `lrack` audio
        and makes notes or control, `modrack` control (`rack(in:)` is the
        general form).  Apply it with `then`, `.()`, or `through`; each use
        builds a fresh copy.  Extra ports are keywords (`arack :dub, side:
        :audio do |sig, side:|`), bound with `with` (bus, track, and knob
        names work as values).  `>>` chains racks; note streams merge with
        `+`.  Named racks list in `racks` and print with `rack(:x).to_ruby`.
        `knob :space, 0.3` inside a rack block is a knob scoped to the rack
        (`turn :"dub/space", 0.6`; per player, `:"bass/dub/space"`, when the
        rack plays in several, and `:"dub/space"` turns them all); `share: true` joins the session knob
        `:space`, `follow: :space` maps it onto this knob's range, and
        `0.2.hz.lfo.around(knob(:cut), 1.oct)` swings around one, or
        `wire :"dub/cut", 0.2.hz.lfo, 1.oct` while it plays (`unwire
        :"dub/cut"`).  `rack(:dub).snap :wide`
        and `recall :"dub/wide", only: [:space]` keep variations.
        `sig.slot(:color) { |s| s.softclip }` inside a rack block is a hole
        you swap while it plays: `swap :"dub/color", arack { |s|
        s.diode(800) }` lands on the next bar, the old content ringing out
        (`fade: 1.n8` crossfades, `fade: 0` cuts; undo and takes too).
        `midi.slot(:keys) { |n| n.synth { |v| ... } }` swaps instruments:
        notes still sounding stay on the old one for a second (`ring:
        4.bars` for longer).  A named rack defined with `slot: true`
        (`arack :dub, slot: true do ... end`) swaps its instances, stopped
        ones too, when you define it again (`swap :dub, arack { ... }, fade:
        0` picks the launch point and handover); without it they keep
        playing as they were built.  `help rack(:dub)` shows ports, knobs,
        slots, and latency; `rack(:dub).draw` draws its inside by rank (its
        ports at the left), and the rack pane (under the racks in `ui
        :session`, or `ui.show :rack`) shows the instance the racks pane
        picked, its knobs, and that drawing.  `save :dub,
        rack(:dub)` writes a rack document: `preset :dub` gives the rack
        back, `preset :dub, sig: mic` plays it on an input (try the library
        rack `preset :dub_echo`); a saved rack that differs from the
        session's asks, or takes `racks: :session`, `:saved`, or `:rename`.
        Effect racks play on the master (`master :dub`, `master
        arack { |sig| ... }`) and on tracks (`fx :keys, :dub`), and
        `master.save_rack :glue` keeps the master chain as one.
      TEXT
      commands :rack, :racks, :mrack, :irack, :arack, :lrack, :modrack
      note :racks
      see :buses, :midi, :presets
      example 'a note rack: an anonymous value' do
        wobble = mrack { it.arp(:up, 16).echo(3.n16, 2, pitch: 7) }
        bg :try, seq(A3, C4, E4, G4).n4.loop.then(&wobble).synth { |v| v.hz.triangle.at(-17.db) * v.amp_env(0.005, 0.1, 0.3, 0.1) }.until(1.bar)
      end
      example 'a slot: swap part of a rack while it plays' do
        arack(:try_color) { |sig| sig.slot(:color) { |s| s.softclip(0.2, 0.5) }.lp4(1800) }
        bg :try, 55.hz.saw.at(-20.db).then(&rack(:try_color)).until(2.bars)
        swap :"try_color/color", arack { |s| s.diode(600, resonance: 0.7) }, on: :bar
      end
      example 'an effect rack with a sidechain port' do
        arack(:try_pump, side: :audio) { |sig, side:| sig.duck(side, amount: 12.db, threshold: -24.db).softclip }
        track(:try_kick) { |k| tr808(k).at(-14.db) }
        bg :try_kick, grid(16, kick: 'x...x...x...x...').loop
        bg :try, 55.hz.saw.at(-24.db).lp4(700).then(&rack(:try_pump).with(side: :try_kick)).until(1.bar)
      end
    end

    Help.topic :midi, 'MIDI', group: :perform do
      about <<~TEXT
        `midi` is a Notes on live input; opening it (`midi`, `arm`, the
        midi_ports pane's Enter) switches to the :low latency profile
        (about 18 ms from key to sound, instead of about 63 ms), keeping
        the set and the players (the sound fades out and in for a few
        milliseconds); `latency :default` first, or AUDIO_PROFILE, keeps
        another profile.  `synth` allocates voices from any
        MIDI source; transforms (echo, arp, chord, strum, ...) work on
        Streams, Notes, and Clips; `around` routes modulation
        (`v.keytrack.around(800.hz, 0.5.oct)`).
        Stuck note on live input (a keyboard dropped a note-off)?  Press
        the key again and let go: live input restrikes held keys
        (`same_key: :restrike`; files and clips count overlaps,
        `same_key: :count`).  Channels and programs count from 1, as on
        synths: `midi.channel(10)` keeps the drums, `cc(1, channel: 2)`
        listens to channel 2, `C4.to_midi(channel: 1)` (channel 0 raises).
        `sysex.capture` saves patch dumps from hardware to .syx files in
        the background (`sysex.load` reads them; help :sysex for dumps,
        hex views, and sending them back).  `midi('name')` opens a
        keyboard or program by name as its own input; `wire
        midi('name')` (no track) plays it into the keyboard's input
        instead, as the terminal keyboard does (help :wire).  What comes
        in: `ui.show :midi` lists the latest events with the note's name
        and number (C4 = 60, so D2 is 38), velocity, channel, and the port
        it came from ("jack-keyboard", "keys" for the terminal keyboard);
        the keys pane shows the last one (`in D2 38 v64 ch1 ...`);
        `ui.show :midi_events` is a MIDI monitor (every event with its time
        to the millisecond, the time since the one before, names, and
        bytes; Enter on it, then Space pauses and the arrows scroll
        back).  MIDI input is read once a track is armed or `midi` is
        opened.  Clock, active sensing, and MIDI time code are dropped
        as they arrive (nothing follows an outside clock), so takes never
        hold them; bin/midi/midi_events.rb shows them.  A port sending
        more than a MIDI cable can (a MIDI loop) gets one line naming it
        and its rate, and the console saves what was going on (pw-dump,
        debug_dump, its history) to tmp/flood/ once.  Words naming the
        same port (`arm :pad, input: 'Launchkey'` and `surface
        'Launchkey MK3'`) share one input.

        RPNs and NRPNs (controllers 101/100 and 99/98 choosing a
        parameter, 6 and 38 its 14-bit value) are decoded into one value
        each: the MIDI pane, the controller history, and bin/midi's lines
        show `nrpn 151 (1:23) = 8192 ch1` instead of four controllers, and knobs
        learn them whole (help :knobs).  Controllers 0..31 sent with their
        LSB (32..63) count as one 14-bit value once the decoder sees
        evidence that they belong together (or once a knob follows them as
        `cc: [1, 33]`); a knob on `cc: 1` then follows the 14 bits too.
        In a graph, `midi.nrpn(129, range: 100..8000, curve: :exp)` reads
        an NRPN at full resolution (`midi.rpn(0)`, `midi.cc([1, 33])` for
        a pair), and `midi.learn(range: 0..2)` takes whichever control
        moves first (`.param` says which).
      TEXT
      commands :midi, :midi_file, :midi_stream, :synth, :per_voice, :close_midi, :sysex
      dsl :gate, :trigger, :velocity, :amp_env, :hz, :cutoff, :reso, :arp, :echo, :chord, :within
      note :midi
      see :record, :midi_files, :wire, :midi_out, :sysex
    end

    Help.topic :sysex, 'SysEx dumps', group: :perform do
      about <<~TEXT
        Start here: `sysex.ports` lists the MIDI sources (any part of a
        name works, any case); `sysex.dump 'BCF'` waits for what a device
        sends when you start its dump (its dump button or menu; Ctrl-C
        stops) and returns it, saved to tmp/sysex/; `bcf =
        sysex.device('BCF')` keeps the name: `bcf.dump`,
        `bcf.request(:preset)`, `bcf.transmit x`.
        `sysex.capture` listens in the background instead (`sysex` shows
        its status, `sysex.stop` ends it); `sysex.request :preset, to:
        'BCF'` asks a device that answers requests.
        Looking: a dump prints one line per patch; `.hex` shows every
        byte with ASCII, `a.diff(b)` marks the bytes that differ,
        `.preset` (or `.programs`) decodes what a reader knows: SQ-80
        programs, Behringer BCF2000/BCR2000 presets.
        Editing a BCF2000 preset: `p = bcf.request(:preset).preset`;
        `p.fader(2).nrpn = [1, 23]`; `p.fader(2).bits = 14` (absolute/14,
        0..16383); `p.fader(3).cc = 74`; `p.fader(1).range = 0..16383`;
        every 14-bit range at once: `p.elements.select { _1.bits == 14
        }.each { _1.range = 0..16383 }`; `puts p.to_bcl` shows the text.
        Sending: `bcf.transmit p` (`store: 3` keeps it in memory slot 3)
        waits for the unit's reply to each line and stops at an error,
        naming the line; `sysex.transmit 'bank.syx', to: 'USB', gap: 0.1,
        rate: 3125` paces an old instrument (seconds between messages,
        bytes per second).  Long sends run in the background.
        No reply from a device?  `sysex.probe to: 'BCF'` asks it who it
        is; on Linux try the ALSA route (`api: :alsa`, `--api alsa`).
        From a shell: bin/midi/sysex.rb capture, send, show, diff, ports,
        probe.
      TEXT
      commands :sysex
      note :midi
      see :midi, :midi_out
    end

    Help.topic :surface, 'Control surface', group: :perform do
      about <<~TEXT
        `surface 'BCF2000'` connects a control surface by part of its MIDI
        port name (`api: :bridge` for one bridged in from another
        machine) and sets it up: for a Behringer BCF2000 it reads the
        unit's global setup (dead time, interval: never written),
        uploads mb-sound's base preset into the unit's working memory
        (never a memory slot), and reads its values.  `surface` shows the
        status; `ui.show :surface` shows every control's value, light,
        and the latest events; `surface.reload` sends the base preset
        again (after an accidental LEARN or EDIT on the unit);
        `surface.off` disconnects.  Behind PipeWire's JACK on Linux use
        `api: :alsa` (its JACK route loses SysEx).  Any other controller:
        `surface 'nano', profile: :generic`, then `surface.learn` (move or
        press each control as asked; `surface.learn :skip` for one it
        lacks, `:done` to stop), `surface.save_learned :nano`, and next
        time `surface 'nano', profile: :generic, learned: :nano`: no
        motors (faders jump the value to where the hand puts them), no
        lights.
        A keyboard is a hand on the same panel: `surface 'KRONOS',
        profile: :kronos` gives each of its controls a role.  Its keys,
        pitch bend, aftertouch, pedals (sustain cc 64, sostenuto 66, soft
        67, expression 4), and whatever else it sends (joysticks change per
        program) play the track armed on it (`arm :lead,
        input: 'KRONOS'`), as sources (`v.mod`, `midi.cc(1)`); its knobs and
        sliders 1-8 turn the eight columns of a page of that track, the one
        the surface's DESIGN shows for it, else the last one shown or
        picked in the inspector, else ENV (the filter envelope's attack,
        decay, sustain, release on 1-4, the amp's on 5-8), picking a
        value up (no motors: nothing moves until the control passes the
        value); a drum played on it brings that drum's page.  `surface 'KRONOS'` and the :surface
        pane say what each one holds.  Its sixteen switches are learned (`learn`).  `surface
        'KRONOS', follow: :design` turns DESIGN's track instead (or a
        track's name); `roles: { ribbon: :panel }` re-roles a control.  A
        set binding (`learn`, `assign`) wins over the sound's own `cc:`,
        which wins over a device's columns: one move turns one thing.  On
        the BCF2000 `learn :x` then a fader or encoder (in PERFORM and MIX columns 1-7)
        binds it, and that column shows and turns :x from then on.  The
        KRONOS profile is his External Setup 126, made for mb-sound (not
        yet seen in a take): knobs 1-8 send cc 22-29; sliders 1-8 cc 14,
        15, 30, 31, 85, 86, 87, 89, the master slider cc 90 (for `learn`);
        switches cc 102-117.  `profile: :kronos_127` is the earlier
        Setup 127, checked on the unit; `surface` lists its controls that
        turn nothing, with why.  Pedals merged in by a MIDI interface:
        name its port and the profile (`surface 'mioXL', profile: :kronos`,
        `arm :lead, input: 'mioXL'`).
        DESIGN, the first focus: the track `design :bass` shows (or
        `surface.focus :design, track: :bass`) on the controls, one
        inspector section a page key (1-4: SOURCE FILTER AMP MOD, SHIFT + 4
        FX), eight settings a page.  Tap the lit key for the section's next
        page; hold a page key and the two rows of keys are its pages (lit:
        there is one, blinking: showing; under key 4 the upper row is MOD's,
        the lower FX's): press one to jump.  Column N: the fader coarse,
        the encoder fine on one param; the upper key turns it back to the
        saved value (lit: it differs).  A setting has the same column on
        every sound, the one the inspector shows beside it: AMP's first
        page, ENV, has the amp envelope's attack, decay, sustain, release
        on 5-8, a pitch's or a modulator's on 1-4; FILTER has cutoff and
        resonance on 1-2 and the filter envelope's four on 5-8; an empty
        column stays empty.  A kit has a page a drum, each on the
        same key in every kit (kick, snare, clap, rimshot, closed hat, open
        hat, cymbal, cowbell or ride; lower row: toms, congas, claves,
        maracas), tune, decay, and level first; its own settings are on AMP.
        The front pages have the panel's knobs and the main settings of
        what is inside; every other number is on the pages after them (a
        drum's: hold page 1 and press its key again).
        A drawn curve in the sound (help :curves) has pages of its own, after
        its section's front page: WAVE on SOURCE, LFO CURVE on MOD.  The
        faders are its points' heights; the encoder above one is the way
        from it to the next point, one turn from held over a straight line
        to smooth (the last one's goes back to the first).  SHIFT + an
        encoder turns them all.  The next page (WAVE X) has the points'
        places on the faders.  Eight points a page; fewer leave the rest
        dark.
        Lower row: previous and next preset of the shelf, compare (held),
        audition, revert all, A/B (SHIFT: before and after its last line), hold 1 s to save as a new preset
        (SHIFT: over the loaded one), DIM (SHIFT: motors on or off, in
        every focus).  SHIFT + fader 8 moves the listening level by as much
        as it moves, without its motor; let go of SHIFT and the fader goes
        back to its setting.  A move is one console line (one undo step)
        when the control stops.  The other settings of a section follow,
        most used first (phases last); key 4 goes on into TRACK FX.  Settings
        fixed in the patch's code stay off the controls, named on the
        pane's "fixed:" line; a page with nothing that turns is skipped.
        Marks: `*` no knob yet (the first touch makes one), `~` each turn
        rebuilds the track (it lands when the control stops).  Finding
        settings: `surface.only :decay` (or
        /tune|pitch/; nothing clears) narrows the pages, shared with the
        inspector's /; `surface.across :decay` puts one setting of every
        drum voice on the columns; on a kit, a note you play shows its
        voice's page (`surface.follow_notes = false` keeps the page).
        MOD (SHIFT + page 3 in DESIGN; again: the next seven, then off):
        the track's live cables on the encoders, each turning its amount
        (`wire`), the faders staying on their page; push N mutes or
        unmutes cable N (upper key N lit while it plays, a press toggles
        it too), SHIFT + push N unwires it; hold a source key on the lower
        row (1 velocity, 2 key, 3 LFO 1, 4 LFO 2) and move a fader to
        patch that source into its setting.
        PERFORM and MIX/CUE (the FOCUS keys, user top-left and top-right, cycle DESIGN,
        PERFORM, MIX; both held: PERFORM; their lights on/off, off/on,
        on/on): the bank's seven tracks on the columns, faders their
        levels, encoders the page's (PERFORM: two macros, send A, pan;
        MIX: pan, send A, send B, key level), upper keys select (hold:
        cue; again: launch; MIX: cue), lower keys mute (SHIFT: solo), SHIFT
        + upper the bank's scenes, SHIFT + page keys the banks.  Every
        focus: PLAY (user bottom-left) starts, pauses, unpauses (SHIFT: panic), SHIFT +
        FOCUS keys undo and redo; in PERFORM and MIX fader 8 is the listening
        level, encoder 8 the phones (MIX page 2: the cue mix, 3:
        `preview_gain`, 4: `master_gain`), and upper row 8 watches (faders show what is heard;
        moving one by hand takes it out of watch), SHIFT + lower row 8 motors on or
        off, SHIFT + encoder 8 the tempo (its push: `tap_tempo`).  The
        surface comes back by itself when its port does.
        `surface.map` draws the controls by group and position with what
        each does in the focus showing (rows 1-8 left to right; the page
        and user keys as their 2x2 groups); `surface.mapping` prints the mapping as Ruby; `surface.focus
        :design, mapping: text` uses another, `surface.save_mapping :mine`
        keeps the one in use beside the UI layouts and
        `surface.load_mapping :mine` uses it again; `surface.follow_ui = true`
        shows each focus's layout (:sound, :studio, :mixer) with the
        :surface pane while the tiled screen is up.  Encoder rings follow
        their params (Pan for pans, Bar for levels and low-pass cutoffs, Cut
        for high-pass, Sprd for widths, Qual for Q): `surface.ring_styles`
        is :design (on DESIGN page changes and focus changes, when the
        faders move anyway), :pages (every page change), or :static; each
        change is a partial upload (the ring blanks a moment and the motors
        engage; `surface` counts them).  `surface.rings` shows each
        encoder's style and where it came from; a song gives its own after
        its tracks, `surface.rings bass: { cutoff: :highpass }` (kept with
        its set and in saved mappings), and `surface.ring 3, :pan` sets the
        one under encoder 3.  Faders glide to values the session changes
        by itself (arrow keys in the inspector, `turn`, undo, WATCH),
        positions sent at 50 Hz: `surface.motor_follow = 25` for another
        rate, `:stepped` for one move every 0.25 s; a fader a hand moved
        in the last 1.5 s is never moved.  The unit's own keys
        (STORE, LEARN, EDIT, EXIT, PRESET) stay its own (EDIT + PRESET >
        sends its values: taken as a sync); user bottom-right is SHIFT,
        and holding it stops the motors.
      TEXT
      commands :surface
      note :control_surface
      see :midi_out, :sysex, :ui
    end

    Help.topic :midi_out, 'MIDI out: tracks on synths and programs', group: :perform do
      about <<~TEXT
        `midi_ports` lists the MIDI ports: synths bridged by JACK or
        PipeWire, other programs' inputs, keyboards.  `track :kronos,
        midi_out('KRONOS', channel: 1, program: 12)` makes a track whose
        sound is the synth: `bg :kronos, riff`, scenes, flows, generators,
        swaps, stops, mutes, `pause` and `panic` all play or end its notes.
        A port is named by part of its name, its words in any order
        (`midi_out('kronos sound')`), or a Regexp on the full name
        (`midi_out(/KORG.*KRONOS/)`, kept as a name that finds it); when
        several match, the error shows a name for each, and the track is
        left as it was.
        Notes leave so the synth sounds with mb-sound's own audio at the
        speakers (on JACK to the sample: the output queue's latency is
        added); `offset: 4.ms` moves one synth later for its own response
        (`midi_out(...).offset = 6.ms` while it plays).  `level :kronos,
        -6.db` sends CC 7.  Channels and programs count from 1, as on the
        synths (channel 0 or program 0 raises).  `midi_out('SQ-80').test` plays a test note; `midi_out(port:
        'to_surge')` makes a port another program connects to.  A device
        plugged into another machine shows as `bridge:NAME` while its
        owner runs bin/midi/midi_bridge.rb there, and works like any port;
        that machine decides what may be sent to it (SysEx only as
        allowed, firmware never).  `ui.show
        :midi_ports` (alias `:midi_devices`) shows them in a pane: Enter
        on a destination puts a track line on the console, a plays a test
        note; Enter on a source runs `wire midi("name")`, which plays it
        into the keyboard's input (again: `unwire`), marked `→ keys`.
      TEXT
      commands :midi_out, :midi_ports
      note :midi
      see :midi, :sets, :mixing
    end

    Help.topic :midi_files, 'MIDI files in and out', group: :perform do
      about <<~TEXT
        `midi_tracks 'song.mid'` lists a file's tracks (notes, range, mono
        legato or chords, controller lanes).  `midi_clip 'song.mid',
        track: 'Bass'` is that track as a looping clip in exact note
        positions from the file's ticks (files without a tempo play at the
        session tempo), over whole bars of the file's meter: `from: 16,
        bars: 8` cuts a phrase.  A mono legato line keeps its overlaps as
        slides (`~`); chords and ringing arpeggios stay notes.  The track's
        CCs, bend (with its RPN range), and pressure come along as lanes
        that voices read (`v.mod`, `v.cc(74)`, `v.bend`): `cc: :fit` turns
        dense recorded steps into a few smooth keys, `cc: false` drops
        them; a lane turns a knob too (`turn :vol,
        clip.control(7).keyframes(0.0..1.0)`).  `timing: :performed`
        keeps a rubato file's tempo map.
        `midi_kit 'beat.mid'` makes the drum tracks a grid-like Kit for
        tr808/tr909 (`map: :studio` names the rows by a drum map, for a
        file made on a kit with its own layout; see help :drums), and
        `midi_kit('beat.mid').to_grid` writes it as grids to edit, one per
        bar.  Saved graph documents keep the notes and lanes as
        `events(...)`, not the file.  Channels count from 1, as the
        listing shows them: `midi_clip 'song.mid', channel: 10`.

        Export (to fix or tweak timing in a DAW, then read it back):
        `riff.save_midi 'riff.mid'` writes a clip as it plays (one loop;
        `cycles: 4` or `bars: 8` for more, generators making each cycle
        anew), `beat.save_midi 'beat.mid'` a grid on channel 10, and
        `riff.stream.echo(1.n8, 3).save_midi 'echo.mid'` a stream's
        transforms.  `save_midi 'song.mid'` plays the set's flow in an
        offline render (no audio) and writes what each track played, one
        MIDI track per set track with its own channel (drums on 10), the
        tempo map, meters, and a marker per section; a looping flow stops
        where it first goes back (`bars: 64` plays on), `save_midi
        'drop.mid', :drop` is one pass of a section, `from: :drop, to:
        :outro` a window, and a block plays a song as `render` does.
        Tracks without notes (audio, samples) are listed as skipped.
        `take.save_midi 'played.mid'` writes what the keyboards played
        during a take.  Velocities are MIDI's 1-127 (accents come back as
        loud notes), slides are the overlap into the next note, pitch
        marks a bend at a range of 24 (set by RPN), flams a grace note
        before the hit; an existing file stays unless `overwrite: true`.
      TEXT
      commands :midi_tracks, :midi_clip, :midi_kit, :midi_file, :save_midi
      note :midi
      see :midi, :sequences
    end

    Help.topic :wire, 'Wiring streams into tracks', group: :perform do
      about <<~TEXT
        `wire :lead, stream` plays a MIDI stream through a track's
        instrument exactly as a keyboard would: the track is armed on it,
        the stream plays from the track's launch point (`on: :bar`, `in:`,
        `at:` too), and `rec`/`capture` record it.  Any
        stream works: live input through transforms (`midi.arp(:up, 16)`,
        `midi.chord(:min7).strum(20.ms)`), a clip as a live stream
        (`riff.stream.echo(1.n8, 3)`, its echoes ringing past the loop
        point), a MIDI file (`midi_file('x.mid')`).  Wiring again swaps the
        stream on its exact frame (held notes end there); the track's own
        clip plays on beside it (`stop :lead` stops the clip, `unwire :lead`
        the stream).  `wires` lists them, and the live cables; set documents save the ones that
        print as Ruby; takes replay them all.  A clip on a track's
        instrument is `swap :lead, clip`; `arm :lead, input: stream` wires
        it now.  Channels count from 1 here as everywhere:
        `riff.stream(channel: 2)`, `midi.channel(10)`, `.rechannel(3)`.
        With no track, `wire midi('jack-keyboard')` (also `connect`, or
        the source's name) plays a device into the keyboard's input, as
        the terminal keyboard does: the armed tracks, else the keyboard's
        default patch.  On JACK it connects the device to mb-sound's
        existing MIDI input port.  `wire midi('jack-keyboard').arp(:up,
        16)` (or a MIDI file) merges the stream in instead, one wire per
        device; `unwire midi('jack-keyboard')` takes it out.  A stream of
        the keyboard's input itself (`midi.arp`) can't go back into it:
        `arm :lead, input: midi.arp(:up)` plays it on a track.

        A parameter path and a node make a live cable instead, on any
        track or named console player: `wire
        :"lead/cutoff", 0.3.hz.lfo, 1.oct` moves the cutoff an octave each
        way around its knob, in every voice, from the next block.  By its
        ends, `wire :"lead/cutoff", 0.3.hz.lfo.at(400.hz..1600.hz)` turns
        the knob to the middle and the amount to half the span.  The units
        pick the curve: `1.oct` in pitch, `3.db` in dB, plain numbers
        linearly.  A second cable on the same knob is `lfo[1]`
        (:"lead/cutoff/lfo[1]"); a cable's amount is a knob too (`turn
        :"lead/cutoff/lfo.amount", 2.oct`).  `unwire :"lead/cutoff/lfo"`
        takes it out, `unwire :"lead/cutoff"` every cable on that knob, and
        `mute :"lead/cutoff/lfo"` rests it; `compare :lead` switches live
        cables off for a listen (help :inspector).

        What you play is a source too, by name: `wire :"pad/cutoff",
        :velocity, 2.oct`, `:keytrack`, `:aftertouch`, `:modwheel`,
        `:breath`, `:foot`, `:expression`, `:sustain`, `:bend`, or any
        controller by number, `cc(74)`.  `:gate` is 1 while a
        key is down.  A setting each voice has for itself moves by that
        voice's own note.  One that all the notes share (a filter after the
        voices) moves by the newest note's velocity, key, or key pressure,
        and stays there as keys are let go; the highest note of a chord
        counts.  A drum kit, a bus, and a recording have no notes a cable can
        follow: an LFO, or a fader you `learn`, reaches those.

        A rhythm is a source as well: `wire :"pad/cutoff", euclid(5,
        16).loop.env(0, 0.12, 0, 0.05), 3.oct` opens the filter on each
        hit (any clip's `.env`, louder notes further), and `fx :pad, ->(s)
        { s * euclid(3, 8).loop.env(0, 0.2, 0, 0.05) }` gates the sound.

        A cable belongs to the instrument it
        was wired on: another one leaves it behind (`undo` has it back),
        the same one with other settings keeps it.  A saved
        set keeps it as its `wire` line, a muted one muted.
      TEXT
      commands :wire, :unwire, :wires
      note :arrangement
      see :midi, :record, :sets, :knobs
      example 'a clip echoing into a track as a live stream' do
        track(:try_lead, q: 1) { |c| c.synth(voices: 6) { |v| v.hz.triangle.at(-17.db) * v.env(0.003, 0.2, 0.3, 0.15) } }
        riff = seq(A3, C4, E4, nil).n8.loop
        wire :try_lead, riff.stream.echo(1.n16, 2, pitch: 7.st, velocity: 0.6)
        after(3) { unwire :try_lead }
      end
      example 'an arp wired in, then swapped for another on the next bar' do
        track(:try_lead, q: 1) { |c| c.synth(voices: 4) { |v| v.hz.saw.at(-16.db).lp4(1400) * v.env(0.002, 0.1, 0.4, 0.08) } }
        chords = (seq(A3, F3).n1 & seq(C4, A3).n1 & seq(E4, C4).n1).loop
        wire :try_lead, chords.stream.arp(:up, 16, octaves: 2)
        after(1) { wire :try_lead, chords.stream.arp(:down, 8) }
        after(3) { unwire :try_lead }
      end
    end

    Help.topic :templates, 'Rhythm and feel templates', group: :perform do
      about <<~TEXT
        Any clip lends its rhythm or its feel.  `clip.rhythm` is which
        steps play, how long and how loud, with accents and slides:
        `.notes(C1, F1, [A1, E2], nil)` pours pitches in, cycling (Arrays
        are chords, nil rests a hit), `.pitches(0, 2, 4, scale:
        scale(:minor))` scale degrees, `.to_clip(36)` one note.
        `take.groove` measures a played clip against a 16th grid (`grid:
        8`, `triplets: true`): each step's mean timing offset and level;
        `beat.groove(feel, amount: 0.6)` moves another clip or kit onto
        those positions and levels (the quantize core; `velocity: 0` for
        timing only), and `midi.groove(feel)` delays live notes the same
        way.  Printed grooves and rhythms read back as `groove_template`
        and `rhythm` calls.
      TEXT
      commands :rhythm_template, :groove_template, :midi_clip
      dsl :rhythm, :groove, :quantize
      note :sequences
      see :midi_files, :sequences
    end

    Help.topic :key, 'The session key and modes', group: :time do
      about <<~TEXT
        The session has a key: `key :ab` sets the root (also 'F#', a Note
        like Ab2, or 0..11), `mode :phrygian` the scale (any scale name),
        `key :d, :dorian` both, and bare `key` / `mode` read them back.
        Changes take launch points (`mode :lydian, on: :bar`), work in
        scheduled blocks, scenes (`scene :drop, key: [:a, :minor]`), and
        sections (`drop 8, key: :d, mode: :dorian`), and are undoable.
        `scale(:dorian)` without a root uses the key's root; bare `scale`
        is the key's scale; `degrees`, `snap`, and `lock` follow the key
        as it changes, and so do generators made from a scale without a
        root, from no scale at all, or from a `progression(1, 6, 4, 5)`
        (`motifs(scale(:phrygian), 8)` moves to the new root on the
        cycle a `key :a, at: bar(9)` lands on; `help :generative`).  `mode knob(:dark)` walks the modes from Lydian to
        Locrian, one note at a time (`modes(:dorian..:phrygian, by:
        knob(:dark))` for part of the walk).
        Clips follow too: a seq of notes is written in the key's root
        when made (`riff.key` reads it) and plays moved by the nearest
        interval into the key in effect at each note-on (F to D is 3
        down, F to A 4 up), so `key :d` moves a riff written in F.
        `seq(..., key: :f)` or `riff.key(:f)` says the key it is written
        in; `riff.key(:f, :major)` (or `key: [:f, :major]`) also maps its
        degrees into the session's mode; `riff.key(nil)` keeps it as
        written (drum lines, offsets).  Notes held across a change keep
        their pitch.  Grids, kit clips, chops, events(...), imported MIDI,
        and generators stay as written; a clip through `lock`, `degrees`,
        or `snap` gives the lock its keys as written.  Genre templates'
        seqs are written in the template's key, which `.setup` sets.
        Printed and saved seqs say their key (`seq(C4, E4, key: :c)`).
      TEXT
      commands :key, :mode, :modes, :scale
      dsl :degrees, :snap, :lock, :key
      note :midi
      see :lock, :params, :sequences
      example 'a riff that follows the key' do
        key :d, :dorian
        riff = seq(C4, D4, E4, G4, A4, G4, E4, D4).n8.loop
        bg :try, riff.stream.lock(:play).synth(voices: 4) { |v| v.hz.triangle * v.env(0.005, 0.2, 0.3, 0.2) }.at(-14.db)
        mode :lydian, on: 2
      end
      example 'a riff written in F, moved by key changes' do
        riff = seq(F3, A3, C4, A3, key: :f).n8.loop
        bg :try, riff.synth { |v| v.hz.saw.lp4(1200) * v.env(0.005, 0.2, 0.3, 0.2) }.at(-16.db)
        key :d, on: 2
        key :a, on: 4
      end
    end

    Help.topic :lock, 'Keyboard locks: play in key', group: :perform do
      about <<~TEXT
        `lock :play` maps live MIDI and the virtual keyboard into the
        session key: the root on every C, black keys passing notes between
        their neighbors.  `lock :mash` makes every white key the next
        scale degree and silences black keys (mash anything), `lock
        :along` snaps each key to the nearest scale note, `lock :chord`
        plays the current chord's tones (`from:` a clip of chords or
        degrees like [1, 6, 4, 5]; `extend: :above` stacks 7ths and 9ths
        above the chord, `bass: :root_fifth` below it), `lock :off` (or
        `unlock`).
        Keywords override one option (`lock :chord, extend: true`), and
        streams take the same styles: `riff.stream.lock(:mash)`,
        `midi.degrees(:minor_pentatonic, layout: :fit)`, `midi.snap(:chord,
        from: chords)`.  A knob can pick the style: `lock
        knob(:style).choose(:mash, :play, :chord)`.  The virtual keyboard's
        own scale lock (`ui.keyboard.scale = ...`) is :mash unless
        `ui.keyboard.scale_mode` says otherwise.  Cents scales give whole
        notes with pitch marks (`micro: :mark`, sent as MIDI bends); `v.hz`
        and samplers play the marks, so they sound in tune everywhere
        (`v.freq(marks: false)` leaves them out); `micro: :note` gives
        fractional note numbers instead (no MIDI bytes).
      TEXT
      commands :lock, :unlock, :key
      dsl :degrees, :snap
      note :midi
      see :key, :midi, :ui
      example 'the same keys in three locks' do
        key :a, :minor
        keys = seq(48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59).n16.loop
        voice = proc { |v| v.hz.triangle * v.env(0.003, 0.15, 0.2, 0.1) }
        bg :try, keys.stream.lock(:mash).synth(voices: 4, &voice).at(-14.db)
        bg :try2, keys.stream.lock(:chord, from: [1, 6]).transpose(12).synth(voices: 4, &voice).at(-20.db)
      end
    end

    Help.topic :params, 'Parameters that move', group: :perform do
      about <<~TEXT
        MIDI transforms read moving parameters at each decision (each
        note-on, arp step, or bar): `cc(1, 0.5..0.7)` (a controller on the
        transform's own input, else the session's MIDI input), knobs
        (`knob(:swing)`, `knob(:rate).choose(8, 16, 32)`), tempo LFOs
        (`4.bars.lfo.at(0.5..0.66)`), clips (`transpose(seq(0, 5, -2,
        3).n1.loop)`: a step per bar), and arithmetic on them (`0.5 +
        cc(1) * 0.2`), all printing back as Ruby.  humanize, quantize,
        swing, chance, transpose, every, arp rates, and ratchets take them,
        on streams and clips.  A knob read ahead (a generator's next cycle)
        answers what is known when it is asked, including turns queued with
        launch points; takes record those answers so replays match.
      TEXT
      commands :cc, :knob, :modes
      dsl :swing, :humanize, :chance, :transpose, :arp, :ratchet, :every, :quantize
      note :midi
      see :knobs, :key, :sequences
      example 'swing that breathes and a transpose by a clip' do
        riff = seq(A3, C4, E4, G4, A4, G4, E4, C4).n16.loop
        steps = seq(0, 5, -2, 3).n1.loop
        bg :try, riff.stream.swing(4.bars.lfo.triangle.at(0.5..0.68)).transpose(steps).synth(voices: 4) { |v| v.hz.triangle * v.env(0.003, 0.2, 0.2, 0.1) }.at(-14.db)
      end
      example 'an arp whose rate a knob picks' do
        knob :try_rate, 0
        chords = (seq(A3, F3).n1 & seq(C4, A3).n1 & seq(E4, C4).n1).loop
        bg :try, chords.stream.arp(:up, knob(:try_rate).choose(8, 16, 32)).synth(voices: 4) { |v| v.hz.triangle * v.env(0.003, 0.1, 0.2, 0.05) }.at(-14.db)
        turn :try_rate, 1, over: 2
      end
    end

    Help.topic :record, 'Recording and takes', group: :keep do
      about <<~TEXT
        The take logs every line and where each change landed (`take.save`
        replays it exactly; `take.save :tmp, 'a note'` keeps a note in it;
        `take.save_debug :tmp, 'a note'` also keeps what the console
        printed, when each line was typed (`# typed at 12.34 s` into the
        take), how long it took (`# took 1.84 s`), the error a line
        raised (`# raised: ...`), and each dropout's likely cause
        (`# dropout at 139.21 s: gc ...`), as comments, for debugging;
        a replay never writes to your library: its `save` lines keep the
        graph in memory for later `preset` lines).  `take.replay(console:
        true)` types the take into a new console on a terminal of its own
        instead, a key at a time, each line at the time it was typed, with
        `dropouts` on, and prints a table of what the probe saw;
        `take.replay('take.rb', console: true, arms: [0, :on, :all],
        rounds: 2)` compares console settings in alternating runs
        (`bin/ui_bench.rb --take take.rb --arms 0,on,all`).  `rec`/`capture` record MIDI into armed tracks
        (loops follow the timeline's phase; `align: :launch` starts from
        what you played first; `cc: true` keeps the mod wheel, other CCs,
        bend, and pressure in the clip, `cc: :split` in a clip of their own,
        `captures[:lead_1_cc]`).  An armed track's clip and keys play one
        synth: on a one-voice sound your hands win while a key is down, and
        the clip is back at its next note.  `stop :name` stops the clip and
        leaves the keys; `disarm` (or `unarm`) takes them off, and what you
        hold rings on where it began (after a capture you stay armed over the loop:
        the console says so; arming switches to the :low latency, keeping
        the set; see `help :midi`).
        A wired device (`wire midi('x')`, no track) records like the
        keyboard.  `rec_audio` records the master bus to a file until
        `stop_rec_audio` (`stop` stops players, not recordings), or for a
        length (`rec_audio 'take.flac', 8.bars`); `capture_audio(8.bars)`
        records into a Sample to play, reverse, or put on the keys;
        `render` bounces graphs offline (`render 'drop.flac', from: :drop,
        bars: 8 { song }` renders one section, exactly as in the whole
        song; scripts take `--from drop --to breakdown`, and `--take
        take.rb` saves a run as a replay script; a render is a fresh song
        in C major unless `key: :d` or `key: [:d, :dorian]` says otherwise).  No MIDI keyboard?  The tiles'
        virtual keyboard (`ui.keys`, see `help :ui`) plays into the same
        input, and Enter there captures; on the sound-design screen, KEYS
        arms the inspected track and `hold`s it (its clip, cue, and wired
        stream go quiet while the keyboard plays it; `unhold` brings the
        clip back in time) until KEYS ends.
      TEXT
      commands :take, :arm, :disarm, :unarm, :armed, :hold, :unhold, :rec, :capture, :captures, :rec_audio, :stop_rec_audio, :recordings, :render, :write
      note :arrangement
      see :midi, :presets
    end

    Help.topic :presets, 'Saving graphs and sets', group: :keep do
      about <<~TEXT
        Every graph prints itself back as Ruby (`ruby node`; aliases print
        as their official names: `saw` as `ramp`), and `ruby :bass` prints
        what a name plays: a player's graph, a track's line as `ruby set`
        has it (a bus's, a knob's, a rack's too); `save` writes a
        graph document (or the whole set: `save :gig, set`, or `set.save
        :gig` as `take.save` saves a take) and never replaces one (`save!`
        does; `bump: true` saves `:name_v2`; `tags:` and `about:` describe
        it for `find`), `preset` loads one with new inputs and params.
        `save :warm_reese, :bass` keeps the library instrument track :bass
        plays as tuned (its knobs as the new preset's values; the track
        plays it from then on), `save! :clean_reese, :bass` saves over the
        one it plays (on your shelf: the shipped one stays).
        `master.save_rack :glue` saves the master chain as a rack document
        (`master :glue` or `fx :drums, :glue` plays it again).
        A set with a track that can't be written as code (a block reading an
        object from outside it) saves without that track and says so, at
        the console and at the top of the file; it never replaces a set
        that has the track (`save! :gig, set, without: :lead` does, and
        leaves out any track you name).
        A saved set keeps what was playing, the clips `capture` made
        (`captures`), and knobs following an LFO (as their `turn` lines);
        `preset :gig` loads it stopped and says what starts it: `play`
        starts the tracks that were playing (`playing` lists them;
        `playing :drums` makes the next `play` start only :drums).  Cables,
        links, sends, snapshots (`snap`), and learned controllers come back
        too, and their MIDI inputs open (one that isn't plugged in yet
        joins when it is); undo and a track's own mute don't, nor does a
        change still waiting for its bar.

        mb-sound comes with presets too (`presets`
        lists them): drum & bass, jungle, ambient, and funk instruments,
        like `preset :dnb_reese, midi: midi` or `preset :ambient_tape, input: mic`,
        and electric pianos: `:tine_piano` clean, `:tine_crunch` with its amp
        pushed (`amp: 1..8`), `:reed_piano`, the SQ-80 voice's patches
        (`:sq80_glass` and friends; see `help :sq80`), and three wavetable
        voices: `:square_bass`, `:organ_reso`, `:digibrass` (`grit: 1` holds
        their oscillators at 38.46 kHz, aliasing on purpose).
      TEXT
      commands :ruby, :save, :preset, :presets, :set, :playing, :named_proc
      note :graph_io
      example 'print a graph back as Ruby', sound: false do
        ruby 110.hz.saw.at(-20.db).lp4(800, resonance: 0.3).softclip
      end
    end

    Help.topic :meta, 'Metadata: where things came from', group: :keep do
      about <<~TEXT
        A set made from another program's file (an ACID project, a tracker
        module, a MIDI file) keeps what that file said even where mb-sound
        has no use for it yet: `meta :bass, source: { ... }` gives a track,
        bus, mute group, knob, or rack plain facts to carry, and `meta
        source: { ... }` (no name) the set itself.  Metadata never changes
        the sound, and nothing reads it to build or find anything: it
        describes, it never decides.  `meta :bass` reads it back (a frozen
        Meta::Value, read like a Hash), `metas`
        lists a line per name, `meta :bass, notes: 'x'` merges by key
        (`:source` stays), `meta :bass, nil` forgets.

        The name needs no piece yet, so a song file can list its metadata
        last, and it stays with the name through swaps, scenes, undo, and
        `untrack`.  `save :gig, set` writes it as `meta` lines at the end
        of the set document (`ruby set` prints the same text); takes replay
        it.  Values are plain Ruby: numbers, Strings, Symbols, true, false,
        nil, Arrays, and Hashes of those.

        Importers put provenance under `:source`, with the same keys
        everywhere: `format:`, `file:`, `version:`, `kind:` (what it was
        there), `id:`, `name:` (its own name), `at:` (byte offset),
        `bytes:`, `records:`, `unread:` (bytes not understood, or a
        fraction), and `fields:` (understood values mb-sound doesn't use
        yet, by name).

        Objects without a name carry it themselves: `node.with_meta(source:
        { ... })` and `node.note('why it sounds like this')` (printed by
        `ruby node`, saved in graph documents), clips, takes
        (`take.note('the good one')`), and `sample.with_meta(...)`;
        `node.meta.notes` reads the notes.  Comments in a graph document
        become notes on what each line builds, and saves print them back
        as comments.

        Files keep it too: `sample.save('x.wav')` writes the name, notes,
        author, license, and tags as the file's own tags (any player shows
        them) and the whole metadata as Ruby text that `Sample['x.wav']`
        reads back; MIDI files' track names, text, and copyright, and a
        SoundFont's INFO, read as metadata.  For other files, a sidecar
        `x.aiff.meta.rb` holds one `meta` line.  Text from foreign files is
        shown in quotes, as data.
      TEXT
      commands :meta, :metas
      note :metadata
      see :presets, :sets, :sampler
      example 'a track that remembers the file it came from', sound: false do
        track(:try_a3) { |c| c.synth(voices: 2) { |v| v.hz.triangle.at(-20.db) * v.env(0.005, 0.2, 0.3, 0.1) } }
        meta :try_a3, source: { format: :acd, kind: :track, id: 3, at: 0x12340, bytes: 5678, fields: { color: 3, height: 80 } }
        meta source: { format: :acd, file: 'project.acd', bytes: 1_234_567, unread: 0.19 }
        metas
      end
      example 'a node that carries its source, printed back as Ruby', sound: false do
        ruby 110.hz.saw.lp4(600).with_meta(source: { format: :xm, kind: :instrument, id: 2 })
      end
      example 'notes on a patch', sound: false do
        pad = 220.hz.saw.note('a little detuned on purpose').lp4(900).note('darker for the verse')
        pad.meta.notes
      end
    end

    Help.topic :library, 'The library: find, heads, shelves', group: :keep do
      about <<~TEXT
        Every named thing (reverb and chorus presets, resonator banks,
        envelope curves, mastering chains, instruments, effect chains,
        drum machines, graph documents, clips) is an entry in one library.
        `find 'dark bass'` lists the best matches with why each matched;
        `L.fx.reverb.hall` reaches one by words, each narrowing the last
        (`L.inst.reese` lists the Reeses, Tab shows what is left), and
        `.(sig)` uses it: `sig.then(&L.fx.hall)`.  Heads: `L.inst`,
        `L.fx`, `L.kit`, `L.seq`, `L.gen` (clip generators), `L.flow`
        (section chains), `L.master`, `L.set`, `L.env`, `L.edit`, `L.mfx`
        (note effects), `L.analyze` (audio to notes or control), `L.mod`,
        `L.all`.

        `ruby L.inst.acid` prints a sound's code: a `track :mine` that
        plays by itself, with the sound's settings as `param` lines (the
        track's knobs) and its voice written out.  Paste it, change two
        numbers, run it again, and `save :my_acid, :mine` keeps it as an
        instrument of your own.  `ruby L.fx.hall` prints an effect as the
        `fx :mine` it is, every setting spelled out, `ruby
        L.kit.tr909` a kit with each drum's.  A comment says what stays
        inside (a recording, a voice that is one word).

        From a preset on a track to a sound of your own: `ruby :pad,
        expand: true` prints track `:pad` with its instrument written out,
        your clip, effects, and level on its line and the values you turned
        in its code.  Paste it while it plays: a held note goes on, the
        knobs and cables stay, and every number is yours to change (`undo`
        brings the preset back).

        Generators are entries too: `L.gen.beat.techno(seed: 3, energy:
        knob(:energy))` is the demo songs' evolving beat as a clip (a word
        given keywords builds; `L.gen.beat.techno.()` at the defaults,
        printed back with its seed: `L.gen.beat.techno(seed: 5)`),
        `track :drums, L.gen.beat.techno` plays it on its kit, `track :lead,
        L.gen.phrygian_motif, :tine_piano` on another instrument.  On a
        track, the params the call leaves out that steer it (energy,
        density, mutate, ...) are the track's knobs: `turn :"drums/energy",
        0.9, over: 4.bars`, read once a bar (scenes, MIDI learn, and the
        inspector's notes row too); `L.gen.beat.techno(energy: 0.8)` keeps
        its number.  `L.gen.beat` is a family (the drum beats): its entries
        print with it, and under `L.gen` alone their names narrow like
        tags (`L.gen.rock` is `L.gen.beat.rock`).  A generator entry
        morphs into another: `bg :drums,
        L.gen.beat.dnb.morph(L.gen.beat.house)` (the knob :"drums/morph",
        0 dnb, 1 house; `.morph(:house)` names one in the family;
        `L.gen.morph(:dnb, :house)` is the same; help :generative).
        `L.flow.techno_chain(seed: 4)` is a genre template's section chain;
        `flow L.flow.techno_chain` plays it over the session's scenes, and
        the templates read theirs from here.  Saved graphs print them back
        as the call.  A library file holds your own: `generator :mine,
        instrument: :tr909 do |seed: 1| param :energy, (0.0..1.0).at(0.5);
        beats(16, energy: energy, seed: seed) { kick [1, 0, 0, 0] * 4 } end`,
        `flow :arc, bars: { intro: 8, drop: [16, 32] } do |seed: 1|
        markov(...) end`; `save :mine, clip` writes one.

        Entries come from shelves, searched in order: the session's racks,
        the project's presets/ (your song), the user shelf (a git
        repository every save commits to), gems, then mb-sound's own
        (`shelves` lists them).  A library file on a shelf holds entries as
        lines: `reverb :big_plate, decay: 3.5, tags: %i[bright big]`,
        `instrument :keys do |midi| ... end`, `chain :dub do |sig| ...
        end`, `clip :walk, seq(A2, C3).n8.loop`.  `collect` copies the
        presets a song used into its presets/ and pins the built-ins it
        used (presets/pins.rb: the mb-sound version and a fingerprint of
        each, so loading the song warns when one changed; `builtin: true`
        copies them instead), `promote :x, to: :user` a song's preset onto
        your shelf.

        Instruments play on tracks (`track :bass, L.inst.dnb.dnb_reese`;
        `help :sets`) and from `play L.inst.x` (a demo phrase).  `with`
        gives an entry settings without touching it: `track :bass, riff,
        L.inst.house_bass.with(cutoff: 300.hz)` (its knobs start there),
        `L.inst.init.with(filter: { drive: 6.db })` (a node its code
        names), `L.kit.tr909.with(tune: -2, kick: { decay: 0.4 })`; a set
        saves a track whose sound you wrote with `update!` the same way.  Effects
        go after a sound: `sig.then(&L.fx.hall)`, or on a bus (a reverb
        there without its dry sound: `L.fx.hall.with(mix: 1)`); `play
        L.fx.hall` plays a demo phrase through one.  Node methods on an
        effect make a new effect, saved as written: `fx :drums,
        L.fx.room_smash.limit`, `master L.fx.hall.lp4(3000)`.  `audition L.inst.x`
        plays an entry as the player :audition from the next beat: on CUE
        when the output has it, else on MAIN 6 dB down; another replaces
        it, `audition off` stops it.  In `ui :sound` the library picker (NAV l) does the same
        from the keys: / finds as you type, a auditions, Enter loads the
        entry into the inspected track at its launch point (knobs you
        turned carry), e puts the line on the console to edit.  The
        resonator effects are instruments too: `L.inst.bar` strikes the
        :bar resonator from notes (`struck(clip, :bar)`; every resonator
        preset has one, built from it), `L.fx.bar.ping(C5)` strikes it
        once (a clip, `L.fx.bar.ping(seq(C2, A2).n16.loop)`, plays as
        written), `play L.fx.bar` plays a strike, and a library file line
        `struck :my_bell, resonator: :bell, decay: 8` makes another.

        Judging presets by ear: `L.fx.reverb.bench` renders every reverb on
        the Listening Bench's material (the audition mix, a slow pluck arp, the
        jungle break, a saw pad; instruments on phrases for their role and their genre
        template's phrase), all matched to the loudest every render reaches
        with its true peak at most -1 dBTP, into a Bench set
        folder (`bin/preset_bench.rb reverb` from a shell; `--vs master-ai`
        for before/after, `--notes` reads the verdicts back).
        `play L.fx.reverb.hall.audition(:break)` plays one of them;
        `.auditions` lists an entry's materials, and `play L.fx.hall`
        plays an effect on the audition mix (four bars: beat and bass, a
        pluck arpeggio, a pad, then a silent bar for its tail).
      TEXT
      commands :find, :audition, :shelves, :save, :save!, :collect, :promote, :promote!, :struck
      note :library
      see :presets, :racks
      example 'find bright effects', sound: false do
        find :bright, kind: :effect
      end
      example 'walk the heads', sound: false do
        L.fx.reverb
      end
      example 'a sound\'s code, to paste and change', sound: false do
        ruby L.inst.acid
      end
      example 'a struck resonator from notes' do
        bg :try, struck(seq(C5, E5, G5, C6).n8.loop, :marimba).at(-12.db)
      end
      example 'a plate reverb on the audition mix' do
        bg :try, L.fx.reverb.plate.audition(:mix).at(-17.db)
      end
    end

    Help.topic :plots, 'Plots', group: :look do
      about <<~TEXT
        Pure-Ruby plots in the terminal (Braille, blocks, sparklines) or as
        images: waveforms, spectra, spectrograms, histograms, and chart
        builders; `vis` shows the live mix on a band of master meters and
        a big scope (`vis spectrum: true`: a spectrum; `graphical: true`:
        inline images).  With the tiled screen up, a plot shows in a plot
        pane beside the console, at the pane's size (the next plot
        replaces it; q in it, or `ui.plot false`, closes it).  There
        `plot :bass` (a track's sound) and `plot :"bass/wave"` (a drawn
        curve or wave in it) follow the track as its knobs turn.

        `node.draw` draws a graph by rank: boxes from the inputs on the left to the node
        on the right, typed wires (audio solid, control dotted, notes
        dashed, feedback double), constants on their inputs.

        `node.draw(waves: true)` draws it as modules that are plots: what
        each puts out over a few periods of the note, all at the same
        instants, a filter or shaper over what went in with its curve
        below.  `.near(:lp4)` on it shows one box with its neighbors
        (`.right` and `.left` step along the cables), `.lens(:lp4)` one
        box large, `.strips` every module one above the other (for a
        narrow terminal).  It listens to a second copy, never to what plays.  A
        wave in red goes over full scale at the output.
      TEXT
      commands :plot, :spectrum, :spectrogram, :time_freq, :hist, :density, :mag_phase, :overlay, :overlay_chart, :table, :chart, :figure, :vis
      note :plotting
      example 'one cycle of a pulse', sound: false do
        plot 100.hz.pulse, samples: 480
      end
      example 'a graph drawn by rank', sound: false do
        110.hz.saw.filter(:lowpass, cutoff: 3.hz.lfo.at(300..1200)).draw
      end
      example 'what goes into an FM and what comes out', sound: false do
        110.hz.fm(220.hz.sine.at(500)).draw(waves: true)
      end
      example 'a softclip, large: in, curve, and out', sound: false do
        110.hz.sine.at(4).softclip(0.25, 1).draw(waves: true).lens
      end
    end

    Help.topic :analysis, 'Analysis', group: :look do
      about <<~TEXT
        Pitch, peaks, and correlation of sounds and arrays, and the form of
        a render or a file: tempo, beats, bars, and sections with letter
        labels (`s = analyze_form('song.flac')`, `s.sections`, `puts
        s.flow_ruby`, `s.markers!` for `seek :"analysis/b_1"`, and
        `s.compare(take.form)` to check a render against the flow that
        played).  Keys: `Sample['pad.wav'].key_analysis`.  The spectrum of
        an array of samples: `real_fft(array).abs` (bin i of n at `i *
        48000.0 / array.length` Hz).

        Matching a sound by ear and by eye: `analyze 'orig.wav'` reports
        pitch and vibrato, the attack (onset, rise, clicks, flat tops,
        perceived pitch), amplitude modulation by band, top-octave
        movement, moving resonances and combs, and a bleed screen (a
        reason to look, not a verdict); `distance 'orig.wav', fit` gives
        the L3 distance term by term (`distance 'orig.wav', 'a' => a, 'b'
        => b` ranks them); `look 'orig.wav', fit, path: 'x.png'` writes
        waveform, first-50-ms, spectrogram, and top-octave images with
        labeled axes to read before changing a sound.

        Bar by bar: `r = bar_stats('song.flac', bpm: 140)` measures every
        beat, bar, and section (onset timing per band, LUFS, peaks, crest,
        tails, octave bands, width, chroma, key) with a broadcast loudness
        report (`puts r.broadcast`: integrated, LRA, true peak, PLR,
        pass/fail for EBU R 128, ATSC A/85, streaming); `render 'song.flac',
        bars: 64, bar_stats: true { song }` writes them beside the file on
        the render's exact grid.  `c = compare_bars('a.flac', 'b.flac', bpm:
        140)` ranks the bars that changed, names likely causes (a late bus,
        missing reverb, over-compression, a missing band, a transpose), and
        `c.check!(timing: 2)` fails naming the bars.

        Impulse responses: `m = reverb_match('hall.wav')` measures decay
        times per octave, predelay, build-up, tail tone, and width, and
        fits the algorithmic reverb to them (`m.apply(sig, mix: 0.3)`,
        `m.to_ruby`, `m.plot('match.png')`); `sig.convolve('hall.wav')`
        plays the impulse itself.
      TEXT
      commands :freq_estimate, :peaks, :autocorrelate, :crosscorrelate, :peak_correlation, :analyze_form, :loudness, :analyze, :distance, :look, :reverb_match, :bar_stats, :compare_bars
      note :structure, :analysis, :bar_stats
      see :loudness, :plots
    end

    Help.topic :loudness, 'Loudness', group: :look do
      about <<~TEXT
        BS.1770 loudness of files and graphs, live meters, and normalized
        renders.  `render 'mix.flac', bars: 64, report: :tracks { song }`
        (scripts: `--report`) prints LUFS, short-term max, true peak, and
        PLR per track and the mix, and each section pass's loudness.
        `bar_stats('song.flac').broadcast` is the broadcast report (as
        ffmpeg's ebur128 prints it) with pass/fail per delivery target, and
        loudness per beat, bar, and section.
      TEXT
      commands :loudness, :render, :bar_stats
      dsl :loudness_meter
      note :method_modules, :dynamics
      see :mastering
    end

    Help.topic :now, 'Help and what is going on', group: :look do
      about <<~TEXT
        `now` shows what plays, knobs, scenes, the flow, and queued changes
        with the commands that apply; `help node` explains a graph;
        `lesson` teaches the newer layers step by step; `ruby :bass` prints
        the chain a player or track plays.  When something
        goes wrong live, `debug_dump` writes the state (players, changes,
        graphs as Ruby, the screen, the take as `take.save_debug` writes it,
        recent MIDI, threads) to a folder to read or send along.  When the sound drops out,
        `dropouts` starts a probe that names each dropout's likely cause
        (`dropouts :report`, `dropouts :stop`; saved to tmp/dropout_probe/),
        and `latency` shows what the sound card gets: how many frames it
        pulls at a time, the queue, and the underruns so far.
      TEXT
      commands :help, :now, :lesson, :players, :knobs, :scenes, :tracks, :mutes, :changes, :markers, :ruby, :debug_dump, :dropouts, :latency
      see :sets, :knobs, :ui, :files
    end

    Help.topic :stage, 'Pictures: large letters, a thick scope, effects', group: :look do
      about <<~TEXT
        `ui :stage` puts pictures over the console: a line of letters that
        fills the width, or the sound as one thick line, for a title card, a
        video, or a room that has to read it from the back.  `ui.show
        :stage` puts them in the tiles you have; `ui.show :typed` is the
        console line you ran last in large letters, `ui.show :big_scope` the
        thick scope alone.

        A picture's place, size, and light are knobs under its name
        (`:"title/x"`, y, size, light, and chase, letters up and down one
        after another), so everything that moves a filter moves a title:
        turn, wire, learn, link, snap, undo, and a saved set.  Places are
        percents of the picture.  They move while nothing plays, too.

        `fx` gives a picture effects, each with a knob of its own from 0
        (nothing) to 1: fuzz (loose dots and a glow), tear (rows slip),
        crumble (to dust), echo (of what moves), and ring (the picture
        through a resonant filter, sideways).  They look the same again in
        a take: what they draw comes from their seed and the song's time.

        `slides :sample` shows a few slides on the whole terminal, sound and
        all: Space (or a clicker) goes forward, Left back, b blanks, Home
        is the first slide, q ends it.  A deck of your own is console lines
        in slides, each saying all it shows; `type { ... }` writes its lines
        large as if typed, then runs them.  Forward and back work whatever a
        slide's lines do, and their errors print when the show is over:

            slides :talk do
              slide(:title) { big :title, 'Sample title' }
              slide :code do
                type { bg :a, C2.saw.lp4(800).at(-18.db) }
                big_scope :wave, y: -25
              end
            end
            slides :talk
      TEXT
      commands :big, :big_scope, :fx, :slides, :wire, :turn, :ui
      note :stage
      see :knobs, :ui, :plots
      example 'a title that sways, its letters one after another', sound: false do
        big :title, 'Sample title'
        wire :"title/x", 4.bars.lfo, 20
        wire :"title/chase", 2.bars.lfo, 10
      end
      example 'fuzz that swells on every beat', sound: false do
        big :title, 'Sample title'
        fx :title, ->(pic) { pic.fuzz(0.1) }
        wire :"title/fuzz", seq(C2).n4.loop.env(0.03, 1.1, 0, 0.3), 0.8
      end
      example 'rows that slip, two beats long', sound: false do
        big :title, 'Sample title'
        fx :title, ->(pic) { pic.tear }
        turn :"title/tear", 0.8, over: 2.beats
      end
      example 'the sound under a title', sound: false do
        big :title, 'Sample title', y: 20
        big_scope :wave, y: -20
      end
      example 'the line you just ran, large', sound: false do
        big :line, :typed
      end
    end

    Help.topic :ui, 'Dashboard band and tiled screen', group: :look do
      about <<~TEXT
        `ui` puts a live dashboard band under the prompt (transport, form,
        tracks, queued changes, master meters, a scope); Pry keeps the rest
        of the screen, and scrolled lines stay in the terminal's scrollback.
        `ui :deck` adds knobs and CPU, `ui :mini` is one line, `ui off`
        hides it.

        Typing a library chain (`L.inst.ree`) shows the entries that match
        beside the prompt; it takes no keys until Tab or Down goes into it
        (then Up/Down/PgUp/PgDn move, Enter or Tab put the entry on the
        line, Esc goes back), so Enter runs the line as typed and Up is
        history.

        At the prompt (with or without a screen), Alt-Up/Alt-Down step the
        number at the cursor and run the line again, as Enter would (the
        take, the journal, undo; it lands where the line lands); the line
        stays with the cursor on the number for the next step.  A number
        steps by its last written digit (300 -> 301, 0.125 -> 0.126);
        Alt-Shift is a fine step (0.125 -> 0.1251), Ctrl-Alt a coarse one
        (10 steps); Alt-Shift-Left/Right jump between numbers, and Esc then
        Up/Down (within half a second) works where Alt-arrows don't arrive;
        off a number, the first press moves the cursor onto the nearest one.  Keys pressed together
        run the line once; history keeps one entry for the run.

        Alt-Enter starts a new line in the command (with or without a
        screen), and Enter runs all of it.  Shift-Enter does too if the
        terminal sends it as Alt-Enter: in Konsole, Settings > Edit Current
        Profile > Keyboard, edit the key bindings and set Return+Shift to
        `\\E\\r` (it is `\\EOM`).

        `ui :tiles` (or `:studio`, `:keys`, `:wall`) takes the whole screen:
        panes tiled around the console, which keeps a 10 000-line scrollback
        of its own.  Ctrl-] is NAV mode (`?` there lists its keys): numbers
        and arrows pick a pane, Enter goes into it (the REPL, KEYS on the
        keyboard, a pane's own keys until Esc), and a pane's letter beside
        its number jumps straight in (i the REPL, k the keyboard, a the
        clips).  Ctrl-W is NAV for one key: Ctrl-W z zooms and comes back,
        Ctrl-W a goes into the clips, Ctrl-W Ctrl-W swaps between the last
        two panes, Ctrl-W Ctrl-] stays in NAV.  NAV Alt-arrows swap the
        focused pane with the one that way (again: on across; u puts it
        back); `ui.swap :left` from the console, or `ui.swap :tracks,
        :knobs` by name.  F2 or
        `keys` is the keyboard, Ctrl-Z hides the tiles while the set plays
        on (`fg` brings them back, `jobs` lists what runs).

        `bin/play.rb` plays files on a screen of their own, chosen by type
        (`:player_audio`: the file's overview with the play head, scope,
        spectrum; `:player_module`: a module's pattern rows with a VU per
        channel; `:player_midi`: the notes as a piano roll; meters, the
        file's info, and the playlist beside): Space pauses, Left/Right
        seek, Up/Down jump (a module's sections), - and + the volume, n/p
        the next and previous file, ? the keys.

        Warnings go to a messages pane while a screen is up (NAV m shows
        it; `ui off` sums them up).  NAV f shows the frame rate and each
        pane's rate beside its number (`ui.fps` is what was drawn,
        `ui.target_fps` the painter's rate; meters and scopes run at it and
        everything slows in steps when the CPU is busy).  `ui.perf` records
        what that number can't see (frame lateness, the worst stall, each
        pane's update age, key-to-frame time, the terminal's answer time to
        a query after a frame, the render thread's wake delay):
        `ui.perf :report`, `:stop`, `:save`; `ui.perf :capture` records a
        minute of the tiles and the sound screen in your terminal and saves
        it under tmp/ui-perf/captures/ (`ui.perf :cancel` stops it early).
        Smooth frames are on by default (`ui.smooth :off` or
        MB_SOUND_UI_SMOOTH=0 turn them off; `ui.smooth` says which): the
        scope and meters change on every frame at any buffer size and typing
        shows at once: a snapshot after every buffer, frames timed to them,
        and the console's echo waking the screen.  A terminal may show
        fewer frames than are written: Konsole before 26.04 shows a frame
        only 10 ms after output stops, so frames written closer show
        together.  The screen paces for it by default (`ui.pace
        :terminal`, since 2026-11-21): writes stay 12 ms apart, at most
        about 83 a second whatever target is typed (whole frame periods
        where they fit: 120 runs at 60, 240 at 80), so each one shows;
        target 60 is the smoothest on a 120 Hz display (the report's Rates
        estimate what the terminal showed).  `ui.pace :exact` turns pacing
        off; other terminals pace the same either way.

        `ui.note 'the cutoff turns too slowly'` keeps a note for the next
        UI refinement round with the screen as text, the layout and focused
        pane, what plays, and your last console lines (one Markdown file a
        day, in tmp/ui-notes/ of the main checkout when mb-sound runs from
        one, else the user data directory, or $MB_SOUND_UI_NOTES; it
        prints the file's path; NAV # opens a prompt for one while the set
        plays); `ui.notes` lists today's.

        Your own panes: `pane :name do |c, s| ... end` (s a snapshot of the
        session, c the pane's canvas); arrange them with `layout`, keep a
        layout with `ui.save`.  `ui :blank` is just the console under the
        transport bar (`ui.close :transport` for the console alone).  Plot
        panes draw in Braille dots; `l` on a focused scope or spectrum
        steps through the other looks (`ui.look :quad`), and `ui.show
        :scope, look: :quad, rate: 30` sets a pane's options as it shows
        it.  `ui.split :v`, `ui.zoom`, `ui.show :cpu`,
        `ui.save :mine` change the tiles from the prompt; a pane grows
        with Shift and the arrows in NAV (Ctrl-Shift: 5 at a time; on the
        REPL, Shift-Up makes it taller upwards) or `ui.resize :up, 5,
        name: :repl`; `ui.on C1, :zoom`
        maps a pad; `ui.theme :mono`.  Themes, pane files, and layouts are
        data files in the ui folder, reloaded when they change;
        `bin/ui_check.rb` reports what your terminal supports.

        The keyboard plays notes into the session's MIDI input, so
        `arm :lead` plays the lead and Enter captures what you just played
        into it (with nothing armed a default patch plays).  Most terminals
        send no key-up, so notes are a fixed length there
        (`ui.keyboard.tap = 0.5`) and a key's autorepeats are skipped: a
        press after any other key always plays (arpeggios), a key struck
        again alone near the OS repeat delay may not
        (`ui.keyboard.repeat_delay = 0.25` sets it); with the kitty
        keyboard protocol (kitty, WezTerm, Ghostty, foot, iTerm2 with its
        setting) they end on key-up.  Tab is step entry: Enter puts the clip's Ruby
        (`seq(C3, E3, G3.n4).n8`) on the console line.  Notes from a MIDI
        keyboard light the piano too, in a second color.
        `ui.keyboard.scale = scale(:dorian, :d)` locks the keys in mash
        style (every white key the next degree, black keys silent: never a
        wrong note); `ui.keyboard.scale_mode = :play` fits the scale to the
        octave instead (see `help :lock`); PgUp/PgDn cycle scales and roots.

        `ui :session` shows the set: the clip matrix (`clips`: a row per
        track, a column per scene, then each track's other slots; ▶ plays
        (in one column: the current scene's, else the first giving it), a
        dim ▷ marks the other scenes that would keep it playing if launched,
        ◆ is queued with its countdown in beats), the clip under its cursor
        (`clip`: a piano roll and the Ruby that made it), racks with their
        knobs and the picked rack drawn below them, buses with meters.  Focus a pane in NAV (its number, or a
        for clips, r racks, o knobs, b buses) and press Enter for its keys: arrows
        move, Enter launches the cell (`launch :bass, 3`), g its scene (`go
        :drop`), x stops the track, Space plays or stops the cell, s m
        solo and mute its track, a auditions it in CUE (`cue :bass, 3`),
        + - > < transpose, L legato, S swing, Q
        quantize, D double, H half, R reverse (`tweak :bass, transpose: 1`),
        u undo; in racks and the knobs pane Up/Down pick a knob and
        Left/Right turn it (Shift: fine; 0 its default; Enter types a
        value; a held key is one `turn :x, 0 => 0.3, 1.n8 => 0.5` line
        when you let go: its fitted keyframes; the take keeps the raw
        steps).  In the tracks pane Left/Right set the level a dB a press
        (held: live, then one `level :bass, -6.0.db` line), Space plays a stopped track again
        (`resume :bass`) or stops a playing one (NAV Space is the
        transport), x stops, s solos, m mutes, = types a level, Enter shows
        the track's knobs in the knobs pane (t T other tracks, Esc back to
        the track; on `ui :sound` Enter designs it), i designs it (`design
        :bass` from any screen).  In the form pane Up/Down
        pick a section, Enter goes there next (`goto :drop`), r loops it
        (`loop!`, or `practice :drop`), n `onward`, > `skip`, f `finish`,
        Space the transport.  In the buses pane Up/Down pick a bus or a
        send, Left/Right the send's level (one `feed :pad, :verb, -9.0.db`
        line when you let go), 0 closes it, Enter types it, m mutes the
        bus.  In the messages pane Enter opens the bottom one in full
        (`ui.message 2`).  In those panes (and the matrix, knobs, racks,
        queue) e puts the picked row's line on the console unrun, to
        edit.  Every key that changes the set runs one console
        line: journaled, undoable, in your take (knob turns show on the
        pane's last row, other lines in the console).  `ui :mixer` shows
        buses beside the master.

        The clip editor (`ui.edit :bass`, `ui.edit :drums, view:
        :tracker`, o on a clip matrix cell, NAV j; `ui :edit` is a screen
        with it): the track's clip as a piano roll (time across, pitch
        down; i o zoom, notes ending inside a cell as half cells ▌ ▐) or
        a tracker (rows of steps down, a column per voice or drum, cells
        like `C-4 75!>2`: velocity, ! accent ~ slide f flam, and an
        off-grid note's offset in eighths of a step, < early > late); Tab
        switches.  Arrows move the cursor (landing on a note plays it), the
        lower row z..m , enters notes, Enter adds or deletes one, Del
        deletes, Ins and BkSp insert or remove a step, Shift-arrows move a
        note a step, [ ] nudge, + - > < transpose, { } shorter, longer,
        0-9 velocity, a (accent), backquote (slide), f (flam), D duplicate, Q quantize, Space selects
        (Esc clears), G grid finer, T triplets, N snap off (1/8 steps), u
        undo, q close.  Each edit is a `tweak :bass, move: 1/16r, notes:
        3, on: :now` line, heard at once in the loop, and the edited clip
        becomes a literal, `seq(...)` where its notes fit one, else
        `events(...)`, to edit by hand (a generated clip is baked to its
        first cycle).  While the editor is in its mode the track is armed,
        so auditions play its sound; a stopped track stays stopped, its
        edits setting the clip it plays next.  The clip matrix shows a
        clip's edit versions as one cell.
      TEXT
      section do |d|
        rows = UI.layout_table.map do |name, kind, desc, size, panes, current|
          label = "#{current ? '* ' : ''}#{kind == :script ? '--ui' : 'ui'} #{name.inspect}"
          what = "#{desc}#{size ? " (#{size})" : ''}. #{kind == :band ? 'Band' : kind == :script ? 'Script screen' : 'Tiles'}: #{panes.join(' ')}"
          [label, what]
        end
        d.heading('Layouts  (* on screen now)').rows(rows, max_label: 18, wrap: true)
      end
      section do |d|
        # (The pane catalog, ui.panes: ux-1 r3 item 40)
        d.heading('Panes  (ui.panes; ui.panes(/midi/) finds some; ui.list: what is on screen; ui.size)')
        d.rows(UI.pane_catalog.entries.map { |e| [e.name.inspect, "#{"(also #{e.aliases.map(&:inspect).join(', ')}) " unless e.aliases.empty?}#{e.description} (#{e.open})"] }, max_label: 12, wrap: true)
        d.heading('Sizes  (one decision per terminal size: UI::Density)')
        d.rows(UI::Density.table.map { |t| t.split(': ', 2) }, max_label: 20)
      end
      section do |d|
        UI::Tiles::KEY_HELP.each do |mode, groups|
          groups.each do |group, keys|
            d.heading("#{group} keys  #{Help::Text.c(:dim, { nav: '(NAV: Ctrl-])', grab: '(KEYS: F2, keys)', step: '(step entry: Tab in KEYS)' }[mode])}")
            d.rows(keys, max_label: 20)
          end
        end
      end
      commands :ui, :off, :pane, :layout, :keys, :fg, :jobs
      note :terminal_ui
      see :now, :plots
    end

    Help.topic :inspector, 'Sound design: the patch inspector', group: :look do
      about <<~TEXT
        `design :bass` opens a track for sound design: `ui :sound` with the
        inspector on the track's filter and its keys live, the track playing
        on MAIN (`design :bass, L.inst.dnb.dnb_reese, riff` makes the track
        first; `design :lead` alone starts a new track from the init voice:
        two morphing oscillators, FM, AM, and sync, a filter, every number a
        knob; `design off` puts the screen back).  The inspector shows the
        voice in sections, the way a synth's panel is laid out: SOURCE
        (oscillators, samples, glide), FILTER, AMP (drive, the amp
        envelope), MOD (LFOs), FX, each envelope in the section it shapes,
        then TRACK FX: the track's effect insert (`fx :bass, L.fx.hall`).
        s f a o x jump to a section (again: its next row), n/N step rows,
        Up/Down step every param in screen order (into the next row and
        section, wrapping at the ends), Left/Right turn the knob a
        param reads (Shift or H/L fine; a held key is a live sweep, one
        `turn` line when you let go), Enter types a value, 0 its default, m
        learns a MIDI controller.  P flips to the front panel (only the
        knobs and literals, side by side; the default at 80x24), p shows
        every node, plumbing too; a kit picks its voice with v/V.  A param
        this voice and clip can't make heard shows dim, `· not heard here`,
        the reason when picked (a filter envelope's release under a short
        amp release; a glide when no notes are joined).

        / finds: only the settings whose name has what you type (Esc
        clears it; a control surface's DESIGN pages follow the same find).

        A number no knob drives (`resonance: 0.25`, an envelope's attack, a
        point of `env([[1, 0.01], [0.6, 0.3]])`, a chained `.curve(release:
        30)`) shows dim with a dot: Enter offers `bind :bass, lp4:
        :resonance` (`env: :t2`, `curve: :release`), a knob at that value
        and the patch rebuilt reading it at the track's launch point (the
        same sound until you turn it; held notes play on with their phases
        and envelope levels; undo brings the number back), and Left/Right
        bind it right away and turn it: an envelope's points move under
        your arrows, the preview marking the picked one.  A preset's params are
        the track's knobs already; its other numbers bind the same way (F shows
        them as panel cells), and a setting the code didn't write or reads once
        while building (a filter's default quality, an lfo's rate from
        `4.8.hz.lfo`) binds as a build knob: each turn rebuilds the track.
        A drum kit voice's settings (`bind :drums, tr909: :kick_decay`) are
        live knobs: `turn :"drums/kick_decay", 1.5, over: 2.bars` sweeps
        the playing kit.  Every change is one
        console line: journaled, undoable, in your take.  The preview draws
        the picked row: a filter's response (lp4 and diode too, with their
        resonance and tuning), a shaper's curve, an envelope's note with a
        playhead.  The code pane (NAV c) shows the knob lines and the
        graph's Ruby; the render pane (NAV w) plays one note through a copy
        of the voice (a settled cycle, its spectrum, half a second of
        envelope) after the knobs stop moving; `ui.show :wiring` adds a
        pane with the voice as modules that are plots (its mode: arrows
        step from box to box, Enter opens one large).  Small screens get fewer
        panes: the voice, its preview, and the console at 80x24.

        A cutoff that an envelope moves (`cutoff  300 Hz  <- env  base
        lead/cutoff`) turns where it starts: the arrows, a typed value, and
        its encoder.

        `ui.waves :on` (a prototype, off by default; `ui.waves :off`
        goes back, `ui.waves` says which) draws the preview every frame
        from what the playing voice used in its latest buffer, the way a
        wavetable synth's display moves: an oscillator's cycle with its
        pulse width and wavetable scan, a filter's response at the cutoff
        an LFO or envelope moves it to, an LFO's shape with a marker at its
        phase, an envelope's playhead, a clip's or softclip's curve with a
        mark at how hard it is driven, the last seconds of a glide, a
        drift, or a sample and hold; an oscillator with no cheap cycle
        (FM, sync, noise) shows one period of the voice's output.

        A track `design` opens is live all the way in: every number its
        voice's filters, envelopes, wavetables, glides, and cables hold is
        a knob by its path, turned at the next block with nothing rebuilt.
        The panel is the instrument's params (`turn :"lead/cutoff",
        900.hz`), one zoom in the nodes the code names (`turn
        :"lead/filter/drive", 2`: the init voice's lp4 is
        `.named("filter")`), and every other node by where it sits: the
        nearest name on its way to the output and the parameters in
        between (`:"lead/filter/cutoff/env/attack"` is the envelope in the
        filter's cutoff, `:"drums/kick/mix/resonator.level"` inside a kit's
        kick; the second lp4 at one place is `lp4[1]`, counting from 0, and
        so is a second synth's lp4, `synth(c) { ... } + synth(c) { ... }`;
        one lp4 on a stereo signal is one path for both sides).  Type the end
        of a path while it is the only one (`:"lead/env/attack"`); two
        that end alike are named back to you.  A cable written in
        the code has its amount (`:"lead/filter/cutoff/env.amount"` is the
        init voice's fenv).  A console player is the same (`bg :wah,
        ...`, then `turn :"wah/lp4/resonance", 0.5`).  `wire
        :"lead/cutoff", 0.3.hz.lfo, 1.oct` patches an LFO around a knob
        (any knob: `wire :cut, ...`; the units pick the curve: octaves in
        pitch, dB in dB, plain numbers linearly; `unwire :"lead/cutoff/lfo"`
        takes it out; `mute :"lead/cutoff/lfo"` switches it off with its
        amount kept, and `unmute` on again).
        `compare :lead` puts your edits at the sound's definition and live
        cables off, and back again (`compare :"lead/filter"` one section,
        `except:` keeps some); `revert :"lead/fenv"` (or `revert :lead`)
        goes back to the definition; `update! :lead` makes your edits the
        definition (`ruby :lead, expand: true` prints it as code).  Saving
        while you compare keeps your edits.
        `compare :lead, :before` plays the sound as it was before you typed
        its line again, or put an effect on or took it off, in the same
        place of the clip; again, the one after (B in the inspector, SHIFT +
        A/B on the control surface).  Turns you make on each stay with it.  It
        says which one is louder once you have heard both, and `match: true`
        turns that one down while you compare.  You keep the one you hear:
        `save` has it, and `undo` brings the other one back.  A sound
        without edits does the same with a plain `compare :lead`.  Every
        track compares, reverts, and writes this way, designed or not: a kit's, a genre patch's, or a library
        instrument's knobs are its panel (`turn :"drums/kick/decay", 0.4`,
        then `compare :drums`), and its inner numbers are knobs too
        (`knobs :drums, :all`).  On
        the control surface: hold COMPARE, REVERT on a column, REV ALL,
        and hold SAVE to write.  `ruby :lead` prints the
        voice as code with every value in place (its panel as `param`
        lines); run it from your file and the track plays it, keeping your
        edits to the panel and named nodes (a number the new code changes
        is the code's; what it couldn't keep is listed with the line that
        puts it back).
      TEXT
      commands :design, :ui, :knob, :turn, :learn, :bind, :compare, :revert, :update!, :param, :wire, :unwire, :mute, :unmute
      note :sound_design_ui
      see :ui, :knobs, :cue, :presets
      example 'a live cable around a knob' do
        knob :try_cut, (100.hz..8000.hz).at(600.hz)
        bg :try, 55.hz.saw.at(-14.db).lp4(knob(:try_cut), resonance: 0.3)
        wire :try_cut, 0.3.hz.lfo, 1.oct
      end
    end

    Help.topic :hand_tune, 'Hand-tuning a fitted sound', group: :look do
      about <<~TEXT
        `tuner` (or NAV h on the tiles) walks you through it: pick a
        reference from a list (the hand-tune queue, a folder's sound files:
        `tuner 'refs/'`, d on the screen, remembered; Samples already read),
        each with its length and a summary (pitch, envelope); a listens
        (at -20 LUFS; then Up and Down play each reference they land on,
        a again stops), Enter picks.  Then a synth for it (the queue's fit,
        your fit documents, the init voice, a blank sine, the library's
        instruments and kits), with an L3 score against the reference for
        the one under the cursor; a listens on the reference's note, b A/Bs
        it with the reference, e puts its tune line on the console, Enter
        runs it.  That opens the tuning screen (ui :tuning): the sound
        screen with a strip naming the keys (in the inspector: b A/B, R
        refine, A apply, C clear the proposal, S save, Y saves, E reload
        the fit's file, G another clip or generator (the reference
        follows), # note, w W back to the tuner's synths, references; the
        RENDER pane draws the reference's envelope over the patch's, f
        hides it).  Esc goes a step back; `tuner off` closes it.  Your
        take keeps the tune line, not the tuner's steps.

        `tune :kick, code, ref: 'kick_ref.wav', tune: (30.0..110.0).at(51.3),
        ...` does it all in one line (the code may also be a library
        instrument to start from, `tune :kick, L.inst.init, ref: ...`, or a
        fit's document path): the fit patch, `design` on track
        :kick (`play:` a clip, else its role's note), and the reference
        for A/B (`as:` names the patch).  Then turn by ear, flip with b,
        note what you hear, and `take.save`.

        Save your knobs with S in the inspector (or `save_fit :kick`): they
        become the values of the fit's file (tmp/fits/kick_fit.mbg.rb),
        and numbers you bound in the code (Enter on a param) become new
        params.  The console says what it wrote where; the strip counts
        turns not saved yet, and w or W with unsaved turns asks for the key
        again.  Once saved, `tune` (and the tuner) starts from your values
        instead of writing the fit's numbers over them; `tune ..., fresh:
        true` starts from the fit's numbers again (your saved file stays in
        tmp/fits/versions/).  E only reloads the file after you edit it.
        With a typo in it, or saved by a newer mb-sound, the file is never
        written over: the command says what is wrong and stops.
        Every save is kept: `save_fit :kick, note: 'darker'` adds why,
        `fit_saves :kick` (Y) lists them newest first, and `restore_fit
        :kick, 2` plays save 2 again, knobs and all, as one undo step.

        A fit (an agent matching a sound) prints its voice as console Ruby
        with the fitted numbers as literals.  `fit_patch :kick_fit, code,
        tune: (30.0..110.0).at(51.3), decay: (0.1..2.0).at(0.47)` turns it
        into a patch whose fitted numbers are knobs with the fit's ranges
        (a graph document in tmp/fits/, its params the track's knobs:
        `:"kick/tune"`), so `design :kick, kick_fit, seq(C2).n4.loop`
        opens it with every fitted value turnable.  A number the code reads
        once while building (a softclip's threshold) is a build knob: each
        turn rebuilds the track.

        `ab :kick, 'kick_ref.wav'` puts the reference on its own track
        (:kick_ref) playing the kick's clip (a pitched voice's reference
        at its own pitch on the clip's first note and transposed from it
        on other notes, so a new clip or generator plays its melody; a
        kit's at its own pitch on every note), muted, its level matched to the patch's loudness (LUFS of one note
        at the knobs now); `ab` (or b in the inspector) flips what you hear
        between the patch and the reference, matching again when the knobs
        moved; `ab :kick, :off` stops it.  Each flip is one console line in
        your take, so a reader of the take sees when you compared.

        Notes while you listen: `ui.note 'the click comes late', at: 0.012,
        freq: 3000` (or NAV # on the screen) keeps your words with the
        sound they are about (the patch's knobs, its reference, the RENDER
        pane's view and what it drew, where in the take) as a JSON record
        an agent reads later (`UI::NoteLog.records`).  In the RENDER pane
        (NAV w), , and . move a time marker over the envelope, < and > a
        frequency marker over the spectrum (x clears them); a note
        without at:/freq: points at the markers.

        Missing a layer?  `retune :kick, code, noise_level: (0.0..1.0).at(0.2)`
        redefines the patch's graph while you tune: the code is the
        document's body (`retune :kick` alone prints it), its knobs by name,
        each new number given like tune's.  Or edit the fit's file
        (tmp/fits/kick_fit.mbg.rb: new param lines and the code) and
        `retune :kick`.  Turned knobs keep their values, the new numbers
        become knobs, removed ones are listed, the reference is matched
        again, and it is one undo step and one take line (the file's
        retune keeps what it read).

        Let an optimizer refine your settings: `refine :kick, seconds: 20,
        within: 0.15` searches (CMA-ES, in a worker process, so the audio
        plays on) from your knobs, each kept within 15% of its range of
        where you put it (or `tune: 40..60` per knob, `only: [:tune,
        :decay]`, `except:`, `evals: 300`), for values the comparison (L3)
        calls closer to the reference.  It shows the best loss so far
        (Ctrl-C stops it, keeping the best) and prints the proposal as one
        `turn :kick, tune: 47.9, decay: 0.41` line.  Nothing changes until
        you say: `refine.ab` (or b, once set up) cycles yours, the refined
        copy (loudness-matched), and the reference; `refine.apply` turns
        your knobs to it as one undo step; `refine.off` (C) clears the
        proposal and drops the copy.
        `staged: true` refines one block of knobs at a time (the body, the
        click, the noise).  Takes keep what it found, not the search.

        `take.turns` reads your take as knob rows (knob, from, to, when,
        turn or held-key gesture, A/B flips, undos, applied refines, and a
        structure row per retune), `take.turns.changed` the knobs that ended elsewhere, and
        `take.turns.renders(:kick, note: 36)` one note of the patch at the
        take's start and end (each from its own structure);
        `MB::Sound::Take.read('take.rb')` reads a saved take the same way
        (walked, never run).
      TEXT
      commands :tuner, :tune, :save_fit, :fit_saves, :restore_fit, :fit_patch, :ab, :retune, :refine, :audition
      note :hand_tune, :sound_design_ui
      see :inspector, :knobs, :ui
    end
  end
end

module MB
  module Sound
    # Warms up YJIT, Ruby's JIT compiler, before live playback.
    #
    # With YJIT on (bin/ scripts ask for it in their shebang; see
    # MB::Sound::JIT), a method is compiled after it has been called a number
    # of times.  Until then a
    # graph runs about 20% slower than without the JIT (fm_bass at 128-sample
    # buffers: ~5.5 ms per buffer for the first ~100 buffers, then ~3 ms
    # instead of ~4.5 ms without YJIT).  Those slow first buffers could make
    # a live output grow its queue (DeviceOutput never shrinks it), so live
    # playback first runs a throwaway graph of the common node types: YJIT
    # compiles per method, not per object, so this warms every graph that
    # uses them.  Renders don't need it.
    module WarmUpMethods
      # A fake MIDI input for #warm_up(midi: true), read through a
      # MIDI::LiveSource.
      class WarmUpMIDI
        NOTES = [40, 47, 52, 45].freeze

        def initialize
          @reads = 0
        end

        # For MIDI::LiveSource (RtMidi-style deltas in seconds): a note on or
        # off and a mod wheel move every other read.
        def read_raw
          @reads += 1
          return [] if @reads.odd?

          step = @reads / 2
          note = NOTES[(step / 2) % NOTES.length]
          status = step.even? ? 0x90 : 0x80
          [[0.01, [status, note, step.even? ? 100 : 0].pack('C*')], [0.001, [0xb0, 1, step % 128].pack('C*')]]
        end

        def frame_times?
          false
        end

        def frame_rate
          nil
        end

        def close
        end
      end

      # Ruby's garbage collector for a live set: `gc :quiet` holds major
      # (full) collections off until `gc :normal`, so none can stop the
      # render thread for 45-80 ms in the middle of a song (scene builds
      # already hold them off while they run; GCQuiet).  Off by default:
      # while quiet, nothing new is promoted, so memory grows (about 1-2 MB
      # a second while playing) and minor collections slow, until it is
      # turned back to normal.  Without an argument, prints and returns
      # the mode (:quiet, :lines, or :normal).  `gc :lines` holds majors
      # off only while each console line runs, as scene builds do (an arm
      # of jit-gc-1's GC study; GCQuiet.lines!).  MB_SOUND_GC=quiet or lines
      # sets the mode when the console starts (.gc_from_env).
      #
      #     gc :quiet       # for the set
      #     gc :normal      # after it (a major may follow)
      def gc(mode = nil)
        case mode
        when nil
          puts GCQuiet.status
          return GCQuiet.held? ? :quiet : GCQuiet.lines? ? :lines : :normal
        when :quiet, :lines
          raise ArgumentError, "gc #{mode.inspect} needs GC.config (Ruby 3.4+) and MB_SOUND_GC_QUIET not 0" unless GCQuiet::ENABLED
          mode == :quiet ? GCQuiet.hold : GCQuiet.lines!
        when :normal
          GCQuiet.release
          GCQuiet.lines!(false)
        else
          near = DidYouMean::SpellChecker.new(dictionary: %w[quiet lines normal]).correct(mode.to_s).first
          raise ArgumentError, "gc takes :quiet, :lines, or :normal (got #{mode.inspect})#{near ? " (did you mean :#{near}?)" : ''}"
        end
        puts GCQuiet.status
        mode
      end

      # Sets the console's #gc mode from MB_SOUND_GC (quiet, lines, or
      # normal; bin/sound.rb at its start, for console replays' arms).
      # Returns the mode, or nil when unset.
      def self.gc_from_env(env: ENV)
        mode = env['MB_SOUND_GC'].to_s.strip
        return nil if mode.empty?

        MB::Sound.gc(mode.to_sym)
      end

      # Runs a throwaway graph of common node types (band-limited and naive
      # oscillators, FM, pwm, arithmetic, Tees, filters, delay, envelopes,
      # shapers, procs, clip-driven voices) for +calls+ buffers of +buffer+
      # samples, so YJIT compiles their methods before live playback.  With
      # +midi: true+ (synth scripts), MIDI synth voices too: a
      # MIDI::LiveSource read through a Synth of Notes voices (envelopes,
      # cutoff, vibrato, glide, and an FM pair as in bin/synths/fm_bass.rb)
      # and a mono Notes voice.  Does
      # nothing (returns nil) without YJIT; otherwise returns the time taken
      # in seconds.
      #
      # With +cables: true+ (the console), live cables, undo, and arm too
      # (see #warm_up_cables; MB_SOUND_WARM_CABLES=0 leaves them out), and
      # rebuilds that carry a playing track's state (#warm_up_carries).
      #
      # With +tracks: true+, builds the current session's patch tracks
      # instead (Arrangement#warm_up, before anything plays; a form started
      # in a realtime session does this itself) and returns a Hash of track
      # name => milliseconds.
      #
      # Example (bin/sound.rb):
      #     warm_up
      #     warm_up(midi: true)
      #     warm_up(tracks: true)
      def warm_up(calls: 200, buffer: 128, midi: false, tracks: false, cables: false)
        return Session.current.arrangement.warm_up if tracks
        return nil unless JIT.compiling?

        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        lfo = 0.3.hz.lfo.at(0.2..0.8)
        osc = 110.hz.ramp.at(0.3) + 220.hz.pulse(lfo).at(0.2) + 330.hz.triangle.skew(0.3).at(0.2) +
          55.hz.sine.fm(110.hz.at(40)).at(0.3) + 165.hz.aramp.at(0.1) + 82.hz.sine.pm(164.hz.at(0.32)).at(0.2)
        env = osc * adsr(0.01, 0.1, 0.5, 0.2, hold: 1000)
        shaped = (env.softclip + env.clip(-0.5, 0.5) + env.abs * 0.1 + env.quantize(0.01)) * lfo
        # Clip-driven voices, as in songs
        notes = seq(Note.new(48), Note.new(55), nil, Note.new(60), key: nil).n16.loop
        voice = notes.tone.ramp.at(0.5).filter(:lowpass, cutoff: 150 + 1200 * notes.env(0.001, 0.1, 0.1, 0.05), quality: 4) *
          notes.env(0.003, 0.15, 0.6, 0.08)

        graph = (shaped + voice).filter(:lowpass, cutoff: 2000, quality: 0.7)
          .delay(0.005, feedback: -12.db, dry: 1, wet: 0.5)
          .proc { |buf| buf }

        Plan.install(graph)
        calls.times { graph.sample(buffer) }
        warm_up_plans(buffer)
        warm_up_slots(buffer)
        warm_up_live_output
        # (the first `lp4(quality:)` works out its table, 30,000 Complex numbers)
        Filter::FourPole.musical_quality_table(false) if cables
        warm_up_cables if cables && ENV['MB_SOUND_WARM_CABLES'] != '0'
        warm_up_carries if cables
        warm_up_changes(buffer) if cables

        if midi
          warm_up_notes(calls: [calls, 60].min, buffer: buffer)
          # The voices' own Ruby too, which planned lanes run only when
          # their plans change (a note stream's end runs every lane unfused:
          # cold, YJIT compiled it in that buffer, 50-120 ms for fm_bass)
          with_plans_off { warm_up_notes(calls: [calls, 60].min, buffer: buffer) } if Plan.enabled
        end

        Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
      end

      private

      # Buffer sizes of #warm_up_live_output's sessions (the :low and
      # :default latency profiles').
      LIVE_OUTPUT_BUFFERS = [256, 512].freeze

      # The output stages only a live Session runs (fixes-22): the safety
      # limiter (here limiting: a sine over its ceiling), the monitor trim,
      # and the players' fade-in, in short offline Sessions with those
      # stages on, so YJIT has compiled them before a live session's first
      # buffer.  Cold, a fresh console's first live buffer (the session
      # `arm` starts, before the monitor lands) took 18-26 ms on the render
      # thread, 17-25 ms of it YJIT compiling these and the session's mix,
      # against an 11 ms :low queue; with this, 8-9 ms (the Linux desktop,
      # load 2-6; what is left: the realtime-only branches of the session's
      # mix and the sound card's writes).  Costs 25-45 ms of warm_up.  The
      # underruns at an armed monitor's start come mostly from the
      # monitor's warm-up compiling beside the render thread (YJIT holds
      # the GVL while it compiles; design/notes/arrangement.md).  The sessions have their
      # own Transports (see #warm_up_slots).  (+_buffer+: the warm-up
      # steps' common argument; these run at the profiles' sizes.)
      def warm_up_live_output(_buffer = nil)
        LIVE_OUTPUT_BUFFERS.each do |n|
          s = Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false, buffer_size: n), channels: 2, buffer_size: n,
                          transport: Sequence::Transport.new, monitor: true, safety_limiter: true,
                          fade_in: Session::DEFAULT_FADE_IN, fade_out: Session::DEFAULT_FADE_OUT)
          GraphNode::Recipe.quietly { s.add(220.hz.sine.at(4.0), name: :warm_live) }
          20.times { s.process_buffer(n) }
        ensure
          s&.close
        end
      end

      # Builds and compiles a fused plan (see Plan) again and again, so
      # the planner's Ruby is compiled before a live graph's first block
      # plans its regions (cold, that took about 10 ms per Synth lane).
      def warm_up_plans(buffer)
        return unless Plan.enabled

        trig = Notes.new(seq(Note.new(48), Note.new(55), key: nil).n16.loop).trigger
        lfo = 0.2.hz.triangle.lfo.at(-20..-6)
        graph = (220.hz.complex_sine.pm(110.hz.sine.reset(trig) * 0.7.hz.lfo.at(0..0.32)).real * (10 ** (lfo / 20)) +
          330.hz.ramp.reset(trig).at(0.2) - 0.5.constant * 165.hz.square.pwm(0.3)) * 0.5
        inst = Plan.install(graph)
        return unless inst

        40.times do
          inst.rebuild
          graph.sample(buffer)
        end

        # A realtime render thread's side of rebuilds made elsewhere (see
        # Plan::Rebuild): held regions running unfused, then the new layout
        # landing at the next span (cold, an adopt took 5-14 ms in
        # tunnel_vision's first changes)
        deferral = Plan::Deferral.new(Monitor.new, mode: :next_span)
        member = inst.regions.first&.members&.last
        20.times do
          inst.note_change(member) if member
          Plan.with_deferral(deferral) { graph.sample(buffer) }
          deferral.apply
          member = inst.regions.first&.members&.last
        end
        inst.uninstall
      end

      # Rack slots (racks R3): swaps landing in a sandbox Session, by
      # spill-over, crossfade, and cut, on an effect slot and an instrument
      # slot (patch persist), so the handover, the slot's activation, and
      # the plan rebuild a swap makes are compiled before the first live
      # swap (cold, the first landing took 66-233 ms on the Mac container;
      # later ones 2-16 ms at 800-frame buffers).  Costs about 0.6 s of
      # warm_up (0.8 -> 1.4 s on the Mac container).  The sandbox has its
      # own Transport: on the shared one its buffers moved the timeline
      # before the song started (to 4/125 at 128-frame buffers), so a song
      # script's loops waited for bar 2 and a one-bar `--ui` run was
      # silent (fix-script-ui-meters).  The root random generator is left
      # as it was (its Synths draw seeds; see #warm_up_cables).
      def warm_up_slots(buffer)
        keeping_random_state { run_slot_warm_up(buffer) }
      end

      # (see #warm_up_slots)
      def run_slot_warm_up(buffer)
        s = Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false, buffer_size: buffer), channels: 2, buffer_size: buffer,
                        transport: Sequence::Transport.new)
        Session.with_context(session: s) do
          GraphNode::Recipe.quietly do
            notes = seq(Note.new(48), Note.new(55), nil, Note.new(60), key: nil).n16.loop
            voice = ->(shape) { ->(n) { n.synth(voices: 2) { |v| v.hz.send(shape) * v.amp_env(0.002, 0.05, 0.6, 0.05) * 0.2 } } }
            fx = [->(x) { x.lp4(900).delay(0.01, feedback: 0.3) }, ->(x) { x.softclip(0.3, 0.6) }]
            s.add(notes.synth(voices: 2) { |v| v.hz.ramp * v.amp_env(0.002, 0.05, 0.6, 0.05) * 0.2 }.slot(:fx, &fx[0]), name: :warm_fx, start_time: 0r)
            s.add(notes.notes.slot(:inst, &voice.(:square)), name: :warm_inst, start_time: 0r)
            per = s.transport.whole_notes_of(Rational(buffer, s.sample_rate))
            4.times do |i|
              fade = [nil, 1/64r, 0][i % 3]
              at = s.transport.position + per * 5 / 2
              s.swap_slot(:"warm_fx/fx", fx[(i + 1) % 2], start_time: at, fade: fade)
              s.swap_slot(:"warm_inst/inst", voice.(i.even? ? :ramp : :square), start_time: at, fade: fade)
              6.times { s.process_buffer }
            end
          end
        end
      ensure
        s&.close
      end

      # Commands that patch a playing voice (knobs fixes 3, his second
      # hardware test, cause Y): in a sandbox Session, the init voice on a
      # fake keyboard (WarmUpMIDI) is armed, given a velocity cable and two
      # aftertouch cables on one knob, muted, unmuted, unwired, undone and
      # redone, and the keys moved to a second track, which is patched
      # while the first sleeps (muted), rebuilds made by the plan worker
      # and landing through a Plan::Deferral as live, so YJIT has compiled
      # the cable landing, the follow and fuse, the undo steps, and arm
      # before his first `wire`.  Cold, with YJIT, the first `wire` landed
      # in a 28.7 ms block, drive's aftertouch in 36.3, and `undo` in 15.0
      # (4.7 / 8.5 / 4.5 ms warm), and a first `arm` in 6.1 ms (3.1 warm).
      # The commands' notices don't print (Internal.user_call?) and go to
      # no take, and the root random generator is left as it was (the
      # init voice's unseeded Synth draws a seed: before, every seed drawn
      # later in a console depended on YJIT; knobs fixes 3, the round's
      # second adversarial review, finding 15).  A velocity cable on the
      # decay, an envelope time that keeps its knob itself, is wired and
      # unwired too (its writer's own nodes; finding 13).  +buffer+: the
      # console's default (the :default latency profile's).
      def warm_up_cables(buffer = 256)
        keeping_random_state {
          run_cable_warm_up(buffer)
          run_keys_warm_up(buffer) if Arrangement::OneSynth::ONE_SYNTH
        }
      end

      # The keys moving between two playing tracks and one that rests, with
      # notes held through the moves, so YJIT has compiled arm, disarm, and
      # the merge of keys and clip (Session::Hands) before the first move:
      # cold, a second `arm` made a 28 ms gap at :low.
      def run_keys_warm_up(buffer)
        s = Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false, buffer_size: buffer), channels: 2, buffer_size: buffer,
                        transport: Sequence::Transport.new)
        vin = MIDI::VirtualInput.new
        s.midi_in.input = MIDI::Stream.new(MIDI::LiveSource.new(vin))
        quiet = ->(&b) { Take.active ? Take.discarding(&b) : b.call }
        quiet.call do
          Session.with_context(session: s) do
            GraphNode::Recipe.quietly do
              names = { warm_a: 2, warm_b: 1, warm_c: 2 }
              names.each { |n, v| track(n) { |c| c.synth(voices: v) { |x| x.gate * x.number } } }
              bg(:warm_a, seq(Note.new(60), Note.new(64), key: nil).n16.loop, on: :now)
              bg(:warm_b, seq(Note.new(36), Note.new(40), key: nil).n16.loop, on: :now)
              names = names.keys
              KEYS_WARM_UP_MOVES.times do |i|
                arm(names[i % 3])
                note = 60 + i % 5
                vin.note_on(note, 0.7)
                2.times { s.process_buffer(buffer) }
                disarm(names[i % 3])
                s.process_buffer(buffer)
                vin.note_off(note)
                2.times { s.process_buffer(buffer) }
              end
            end
          end
        end
        nil
      ensure
        s&.close
      end

      # Moves in #run_keys_warm_up: enough calls for YJIT to compile the path.
      KEYS_WARM_UP_MOVES = 40

      # (see #warm_up_cables)
      def run_cable_warm_up(buffer)
        s = Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false, buffer_size: buffer), channels: 2, buffer_size: buffer,
                        transport: Sequence::Transport.new)
        s.midi_in.input = MIDI::Stream.new(MIDI::LiveSource.new(WarmUpMIDI.new))
        # (rebuilds run on the plan worker and land between buffers through
        # a Plan::Deferral, as a live render thread's do: the short pauses
        # let the worker's builds finish)
        s.plan_rebuilds = :background
        play = ->(n) { n.times { s.process_buffer(buffer); sleep 0.003 } }
        # (a take only if one is running: Take.discarding would make the
        # default Session here, before the console sets it up)
        quiet = ->(&b) { Take.active ? Take.discarding(&b) : b.call }
        quiet.call do
          Session.with_context(session: s) do
            GraphNode::Recipe.quietly do
              track(:warm_lead, L.inst.init)
              arm(:warm_lead)
              play.(20)
              [
                -> { wire(:"warm_lead/cutoff", :velocity, 2.oct) },
                -> { wire(:"warm_lead/decay", :velocity, 0.5) },
                -> { unwire(:"warm_lead/decay/velocity") },
                -> { wire(:"warm_lead/filter/drive", :aftertouch, 4) },
                -> { wire(:"warm_lead/filter/drive", :aftertouch, 16) },
                -> { mute(:"warm_lead/cutoff/velocity") },
                -> { unmute(:"warm_lead/cutoff/velocity") },
                -> { unwire(:"warm_lead/cutoff/velocity") },
                -> { undo },
                -> { undo },
                -> { redo! },
                -> { track(:warm_bass, L.inst.init) },
                -> { arm(:warm_bass) },
                # (a landing while another graph sleeps: the Strip's reads)
                -> { mute(:warm_lead) },
                -> { wire(:"warm_bass/cutoff", :keytrack, 1.oct) },
                -> { unwire(:"warm_bass/cutoff/keytrack") },
                -> { unmute(:warm_lead) },
              ].each do |step|
                step.call
                play.(8)
              end
            end
          end
        end
        nil
      ensure
        s&.close
      end

      # Rebuilds of a playing graph (`fx :x, ...`, `bind`, a build knob's
      # turn): the handovers a carry has, in a sandbox
      # (Session::Warming#warm_carry_exercise), so the first one typed
      # doesn't compile them where it lands (typed-lines-1).  The root
      # random generator is left as it was.
      def warm_up_carries(buffer = 256)
        keeping_random_state do
          s = Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false, buffer_size: buffer), channels: 2, buffer_size: buffer,
                          transport: Sequence::Transport.new)
          s.send(:warm_carry_exercise)
        ensure
          s&.close
        end
        nil
      end

      # What an evening's first changes ran that the steps above don't
      # (dropouts-real-1, from the maintainer's 45 dropouts of 2026-12-22):
      # voices unfused, as they play while a new plan is made for them (the
      # first instrument put on an armed track compiled 730 blocks of the
      # voices' own Ruby in one buffer, 35 ms on the Mac container), new
      # clips on a playing track (a generator over a clip: 25 ms), and
      # cables to voices that sleep.  About 0.9 s of CPU there.  (+midi:+
      # runs its voices unfused itself.)
      def warm_up_changes(buffer = 256)
        with_plans_off { warm_up_notes(calls: 60, buffer: buffer) }
        keeping_random_state { run_change_warm_up(buffer) }
      end

      # Runs the block with plans off (before anything plays: the switch is
      # the process's).
      def with_plans_off
        was = Plan.enabled
        Plan.enabled = false
        yield
      ensure
        Plan.enabled = was
      end

      # (see #warm_up_changes)
      def run_change_warm_up(buffer)
        s = Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false, buffer_size: buffer), channels: 2, buffer_size: buffer,
                        transport: Sequence::Transport.new)
        quiet = ->(&b) { Take.active ? Take.discarding(&b) : b.call }
        quiet.call do
          Session.with_context(session: s) do
            GraphNode::Recipe.quietly do
              clip = seq(Note.new(48), Note.new(51), nil, Note.new(55), key: nil).n16.loop
              track(:warm_line, clip, L.inst.acid)
              bg(:warm_line, on: :now)
              play = ->(n) { n.times { s.process_buffer(buffer) } }
              play.(20)
              CHANGE_ROUNDS.times do
                [
                  -> { bg(:warm_line, L.gen.dorian_melody, on: :now) },
                  -> { wire(:"warm_line/drive", :aftertouch, 2) },
                  -> { wire(:"warm_line/drive", :velocity, 1) },
                  -> { bg(:warm_line, clip, on: :now) },
                  -> { unwire(:"warm_line/drive/aftertouch") },
                  -> { unwire(:"warm_line/drive/velocity") },
                ].each do |step|
                  step.call
                  play.(4)
                end
              end
            end
          end
        end
        nil
      ensure
        s&.close
      end

      # Rounds of #warm_up_changes' changes (two of each kind a round, past
      # MB::Sound::JIT's call threshold).
      CHANGE_ROUNDS = 3

      # The MIDI path: a LiveSource on a fake input (live MIDI timing), a
      # Synth whose Notes voices use the common helpers (key-synced tones,
      # envelopes with GM scaling, cutoff and quality, vibrato from the mod
      # wheel, glide, and FM operators as in the FM synth scripts), and a
      # mono Notes voice on the same stream.
      def warm_up_notes(calls:, buffer:)
        stream = MIDI::Stream.new(MIDI::LiveSource.new(WarmUpMIDI.new))
        synth = Synth.new(stream, voices: 2, spares: 1, seed: 1) { |v|
          pitch = v.hz.glide(50.ms)
          op = pitch.transpose(1.oct).tone.complex_sine.at(0.16) * v.fm_env(0, 0.2, 0, 0.1)
          fm = (pitch.tone.complex_sine.at(1).pm(op * v.mod) * v.amp_env(0, 0.3, 0.5, 0.1)).real * 0.1
          v.hz.vibrato.saw.filter(:lowpass, cutoff: v.cutoff(600), quality: v.quality(2)) * v.amp_env(0.005, 0.1, 0.6, 0.05) + fm
        }
        mono = Notes.new(stream)
        graph = synth + mono.hz.square.at(0.1) * mono.env(0.01, 0.1, 0.5, 0.05) * mono.mod

        calls.times { graph.sample(buffer) }
      end
    end
  end
end

module MB
  module Sound
    module Surface
      # Gestures run on a session of its own (a sandbox: never the one
      # playing) when a surface connects, so YJIT has compiled the
      # surface's paths before a hand first moves one (surface-6).
      #
      # Measured beside a playing song (Linux, the dropout probe at :low,
      # one fader or encoder moved every 10 s; YJIT's call threshold is 5,
      # JIT::CALL_THRESHOLD): with YJIT on, a code path compiles the first
      # few times it runs, holding the GVL while it does.  A gesture's end
      # (its journal line: the session's `level` or `turn` and everything
      # under it) compiled 10-13 ms at a time on the mapper's worker, at
      # the first gesture and again at the third, when the methods it
      # calls reached the threshold together; the first move compiled
      # 4-5 ms on the link's thread; render-thread waits of that size
      # followed, and with YJIT off none of the surface's passes held the
      # GVL over 1 ms.  Here the same paths run ROUNDS times at connect, on
      # the caller's thread with a pass between steps: through a model of
      # the profile's controls, a mapper in each default focus (moves,
      # steps, page keys, the track keys' commands, gesture ends with their
      # journal lines), and the sandbox's render (a moved knob's ramps).
      # Nothing reaches the device, the session playing, or a take.  Once
      # per process; nil without YJIT.  Returns seconds.
      module WarmUp
        # Rounds of every gesture (a few more than the call threshold:
        # branches compile when first taken).
        ROUNDS = 8

        # The controls the gestures use (each profile has the ones the
        # default mapping uses; missing ones are passed over).
        MOVES = %i[fader1 fader2 encoder1 encoder2].freeze
        # Keys pressed in each focus: pages, and in the track focuses a mute
        # and an unmute and a selection (DESIGN's lower keys step presets:
        # left out, they would load other library entries).
        KEYS = { design: %i[page2 page1 upper2], perform: %i[page2 page1 lower1 lower1 upper2], mix: %i[page2 page1 lower1 lower1] }.freeze

        # Keys held with another in DESIGN: a page key's menu and a jump in
        # it, and the listening level (SHIFT + fader 8).
        CHORDS = [%i[page1 upper1], %i[page3 upper1], %i[page4 lower1], %i[shift fader8]].freeze

        # The sandbox's side.  The listening level is the process's, not a
        # session's (Session.monitor_gain): its moves stay here, so a surface
        # connected while a song plays never changes what is heard.
        class Side < SessionSide
          def level_position=(pos)
            @warm_level = pos
          end

          def level_position = @warm_level || super
        end

        class << self
          # True once this process has warmed up.
          def warmed? = !!@warmed

          # Runs the warm-up for +profile+'s controls (see the module
          # comment).
          def run(profile, rounds: ROUNDS)
            return nil if @warmed || !JIT.compiling?

            @warmed = true
            t0 = MB::U.clock_now
            # (a transport of its own: the shared one is the song's)
            session = Session.new(output: NullOutput.new(channels: 2, sleep: false), realtime: false, transport: Sequence::Transport.new, buffer_size: 256)
            mapper = nil
            Take.discarding do
              Session.with_context(session: session) do
                %i[a b].each do |t|
                  MB::Sound.track(t, MB::Sound::L.inst.clean_reese)
                  MB::Sound.bg(t, MB::Sound.seq(MB::Sound::F1.n4, key: nil).loop)
                end
                4.times { session.process_buffer }
                now = [0.0]
                model = Model.new(profile.controls, shift: profile.shift, quiet: profile.quiet, guard: 0.0, clock: -> { now[0] })
                # (a keyboard on the same track: its columns follow the pages)
                session.controls.device('warm-up keyboard', profile: :kronos, follow: :a)
                mapper = Mapper.new(model, Side.new(session), track: :a, worker: false, clock: -> { now[0] }, out: ->(_) {})
                rounds.times { |r| round(session, model, mapper, now, r) }
              end
            end
            mapper.close
            session.close
            mapper = session = nil
            # (its garbage, ~260 000 objects, collected now when nothing
            # plays: left for later, it brought minor and major collections
            # beside the song, measured; while a song plays, left to Ruby)
            live = Session.existing
            GC.start if live.nil? || live.idle?
            MB::U.clock_now - t0
          ensure
            mapper&.close
            session&.close
          end

          private

          def round(session, model, mapper, now, r)
            have = model.controls
            %i[design perform mix].each do |f|
              mapper.focus = f if mapper.focuses.any? { |x| x.name == f }
              MOVES.each do |id|
                next unless have.key?(id)

                12.times do |i|
                  step(session, model, mapper, now, 0.01)
                  model.input(id, :value, (0.2 + 0.03 * i + 0.01 * r).clamp(0.0, 1.0), time: now[0])
                end
                model.input(id, :step, r.even? ? 2 : -2, time: now[0]) if id.start_with?('encoder')
              end
              step(session, model, mapper, now, Mapper::GAP + 0.05) # (the gestures end: their lines)
              KEYS.fetch(f).each do |id|
                next unless have.key?(id)

                model.input(id, :press, time: now[0])
                step(session, model, mapper, now, 0.05)
                model.input(id, :release, time: now[0])
                step(session, model, mapper, now, 0.3)
              end
              next unless f == :design

              CHORDS.each { |held, id| chord(session, model, mapper, now, held == :shift ? model.shift_id : held, id, r) }
              session.controls.column_lines
            end
          end

          # Control +id+ pressed (a fader: moved) while key +held+ is down.
          def chord(session, model, mapper, now, held, id, r)
            return unless model.controls.key?(held) && (c = model.controls[id])

            model.input(held, :press, time: now[0])
            step(session, model, mapper, now, 0.05)
            if c.button?
              model.input(id, :press, time: now[0])
              model.input(id, :release, time: now[0])
            else
              4.times { |i| model.input(id, :value, 0.3 + 0.02 * i + 0.01 * r, time: now[0]); step(session, model, mapper, now, 0.02) }
            end
            model.input(held, :release, time: now[0])
            step(session, model, mapper, now, 2.5) # (the fader goes back to its setting)
          end

          def step(session, model, mapper, now, dt)
            now[0] += dt
            model.tick(now[0])
            mapper.tick(now[0])
            session.process_buffer
            Thread.pass
          end
        end
      end
    end
  end
end

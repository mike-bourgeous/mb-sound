require 'pty'
require 'json'
require 'time'
require 'fileutils'
require 'prism'

module MB
  module Sound
    class Take
      # Types a take's lines into a real console, for latency A/B tests
      # (take-replay-1, 2026-12-11; the maintainer: "For the latency A/B
      # test, is it possible to replay the first take under the different
      # YIELD settings so I don't have to repeat the work, and so that the
      # info is more repeatable?").
      #
      # A take's offline replay (Take::Replay, `ruby take.rb`) runs each
      # line as a script, not through Pry or a line editor, so nothing that
      # typing costs a console shows in it.  A console replay starts
      # bin/sound.rb on a terminal of its own (a pty, through
      # MB::Sound::Starter, so a live console never forks), waits for its
      # prompt, turns the dropout probe on (`dropouts stacks: 0.005`), and
      # types each line of the take at the time it was typed, a key at a
      # time at a human pace (+cps+ keys a second, with seeded jitter),
      # then Enter.  Each arm is a set of environment variables for the
      # console (MB_SOUND_CONSOLE_YIELD=0, unset, or all; any others, such
      # as MB_SOUND_YJIT=0 or RUBY_THREAD_TIMESLICE=4), and arms alternate
      # round by round (A B C A B C), so drift of the machine spreads over
      # all of them.  Each run's probe report (dropouts and their causes,
      # who held the GVL while the render thread waited, the render
      # thread's longest buffer, GC and YJIT time) goes into one table and
      # a JSON file.
      #
      # What is typed: the take's lines (`r.line` in a saved take; not those
      # that begin with `play` or another foreground word, which a console
      # would wait in), the
      # `ui` lines a take keeps as comments (`# skipped (foreground): ui
      # :tiles`: screens are part of the load), never `ui.note` lines,
      # other foreground lines, or lines whose library writes a replay
      # skips (`foreground: true` and `notes: true` type those first two
      # kinds too).  When: a live take (Take.current) knows when each line
      # was typed (Take::Line#started), and so does a take saved with
      # take.save_debug (`# typed at 12.34 s`: seconds since the take
      # began; take-typed-at-1).  Other saved takes know only the timeline
      # position each line was issued at, so those times are positions
      # turned into seconds at the take's tempo (its `bpm` lines
      # included), and a foreground line without a position goes between
      # the positions of what other threads printed around it (`# printed
      # at`, in debug takes from before `# typed at`).  Time the timeline
      # stood still (nothing playing) isn't in those: their lines follow
      # each other as soon as the console is ready.
      #
      # Files: everything a run writes goes under +out+ (a folder per run:
      # MB_SOUND_CHECKOUT_TMP points there, so the probe's files, the
      # console's autosaved take, its Pry history, and ui notes stay there;
      # the console's working directory is the run's folder); the take
      # file itself is only read (with Prism, never run).
      #
      # Repeatable: the same take, seed, and options type the same keys at
      # the same times.  What still varies: the operating system's
      # scheduling, other load on the machine, the sound card's timing,
      # and when GC and YJIT happen to run.
      #
      #     take.replay(console: true)                             # the current take, one run
      #     take.replay('take.rb', console: true, arms: [0, :on, :all], rounds: 2)
      #     MB::Sound::Take::ConsoleReplay.new('take.rb', arms: '0,on,all', rounds: 2).run
      class ConsoleReplay
        # A line of the take: +index+ (its order), +code+, +at+ (seconds
        # from the first line, when Enter was pressed), +typed+ (false for
        # lines left out), +reason+ (why a line is left out, or nil),
        # +took+ (seconds the line took live, when the take says).
        Entry = Data.define(:index, :code, :at, :typed, :reason, :took)

        # One arm: a +label+ and the +env+ it gives the console (a value
        # of nil removes a variable).
        Arm = Data.define(:label, :env)

        # The console variable the short arm names set (UI::ConsoleYield).
        YIELD_VAR = 'MB_SOUND_CONSOLE_YIELD'

        # The console's prompt: `sound.rb [12] MB::Sound(0) > ` (12 is
        # Pry's input count; the prompt's state, such as a section, may come
        # before MB::Sound; continuation lines have no count: UI::Prompt).
        PROMPT = /\[(\d+)\] [^\[\]\n│]*?MB::Sound\(\d+\) >/

        # Output kinds (+output:+): the console's usual output, a NullOutput,
        # or the real DeviceOutput on miniaudio's timer-driven null sound
        # card (a container's model of a sound card: its queue, pulls, and
        # underruns).
        OUTPUTS = {
          default: {},
          null: { 'OUTPUT_TYPE' => 'null' },
          null_device: { 'OUTPUT_TYPE' => 'device', 'AUDIO_BACKEND' => 'null' },
        }.freeze

        # Default options (see #initialize).
        DEFAULTS = {
          arms: [:on],
          rounds: 1,
          out: nil,
          seed: 1,
          cps: 10.0,
          jitter: 0.25,
          output: :default,
          latency: nil,
          size: [46, 166],
          foreground: false,
          notes: false,
          max_gap: nil,
          stacks: 0.005,
          tail: 2.0,
          line_timeout: 300.0,
          start_timeout: 240.0,
          command: nil,
          env: {},
          quiet: false,
          io: nil,
        }.freeze

        class << self
          # The Arms of +spec+: a String of comma-separated arms ("0,on,all";
          # see .arm), an Array of arm names, or a Hash of label => env Hash.
          def arms(spec)
            list = case spec
                   when Hash then spec.map { |label, env| Arm.new(label: label.to_s, env: check_env(env.to_h { |k, v| [k.to_s, v.nil? ? nil : v.to_s] })) }
                   when String then spec.split(',').map(&:strip).reject(&:empty?).map { |s| arm(s) }
                   when Array then spec.map { |s| s.is_a?(Arm) ? s : arm(s) }
                   when Symbol, Integer then [arm(spec)]
                   else raise ArgumentError, "arms: a String like \"0,on,all\", an Array like [0, :on, :all], or a Hash of label => env (got #{spec.inspect})"
                   end
            raise ArgumentError, 'arms: none given' if list.empty?
            labels = list.map(&:label)
            raise ArgumentError, "arms: #{labels.tally.select { _2 > 1 }.keys.join(', ')} given twice" if labels.uniq.length != labels.length
            list
          end

          # One arm from its name: a MB_SOUND_CONSOLE_YIELD value (`0`,
          # `all`; `on` leaves it unset, the default), NAME=VALUE settings,
          # or both joined by + (`all+RUBY_THREAD_TIMESLICE=4`).
          def arm(spec)
            label = spec.to_s.strip
            env = {}
            label.split('+').map(&:strip).each do |part|
              if part.include?('=')
                k, v = part.split('=', 2)
                env[k.strip] = v.strip
              elsif %w[on unset default].include?(part)
                env[YIELD_VAR] = nil
              elsif part.match?(/\A[a-z0-9_]+\z/i)
                env[YIELD_VAR] = part
              else
                raise ArgumentError, "arm #{part.inspect}: a #{YIELD_VAR} value (0, on, all) or NAME=VALUE, joined by + (e.g. all+RUBY_THREAD_TIMESLICE=4)"
              end
            end
            Arm.new(label: label, env: check_env(env))
          end

          # The lines of a take (+source+: a Take, or a saved take's path)
          # as Entries (see the class comment for which are typed).
          def entries(source, foreground: false, notes: false)
            source.is_a?(Take) ? from_take(source, foreground: foreground, notes: notes) : from_file(source.to_s, foreground: foreground, notes: notes)
          end

          # Whether a foreground line is typed: `ui` lines (not `ui.note`)
          # always, others with +foreground+, notes with +notes+.  Returns
          # the reason it isn't, or nil.
          def left_out(code, foreground:, notes:)
            c = code.to_s.lstrip
            note = c.match?(/\Aui\s*\.\s*note\b/)
            return(notes ? nil : 'a ui note') if note
            return nil if c.match?(/\Aui\b/) || foreground
            'foreground'
          end

          private

          def check_env(env)
            bad = env.keys.reject { |k| k.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) }
            raise ArgumentError, "arm settings need variable names (got #{bad.map(&:inspect).join(', ')})" unless bad.empty?
            env.freeze
          end

          # Entries of a live take: times from each line's clock.
          def from_take(take, foreground:, notes:)
            lines = take.lines
            t0 = lines.first&.started
            lines.each_with_index.map do |l, i|
              reason = Foreground.first_word?(l.code) ? left_out(l.code, foreground: foreground, notes: notes) : nil
              reason ||= 'a library write' if !l.skipped && !take.library_writes(l).empty?
              Entry.new(index: i, code: l.code.to_s, at: l.started && t0 ? (l.started - t0).to_f : 0.0, typed: reason.nil?, reason: reason, took: l.took)
            end
          end

          # Entries of a saved take, read with Prism (never run).
          def from_file(path, foreground:, notes:)
            FileRead.new(File.read(path), foreground: foreground, notes: notes).entries
          rescue Errno::ENOENT
            raise ArgumentError, "no take at #{path}"
          end
        end

        # Reads a saved take's lines and their times (see .entries).
        class FileRead
          SKIPPED = /\A#\s*skipped \(foreground\): (.*)\z/
          MORE = /\A# \.\.\. ?(.*)\z/ # (the other lines of one above)
          TOOK = /\A#\s*took (<1 ms|\d+ ms|[\d.]+ s)\z/
          TYPED = /\A#\s*typed at (-?\d+(?:\.\d+)?) s\z/
          PRINTED_AT = /\A#\s*printed at ([^,:]+?)(?:, epoch (\d+))?: /
          LIBRARY = /skipped in replay \(a replay does not write to your library\)/

          def initialize(text, foreground:, notes:)
            @text = text
            @foreground = foreground
            @notes = notes
            @bpm = 120.0
            @tempos = nil
          end

          def entries
            tree = Prism.parse(@text)
            raise ArgumentError, "not Ruby: #{tree.errors.first&.message}" unless tree.success?
            replay = find_replay(tree.value) or raise ArgumentError, 'not a take script (no MB::Sound::Take::Replay.new(...) do |r| ... end)'
            kw = keywords(replay)
            bpm = kw[:bpm] && literal(kw[:bpm])
            @bpm = bpm.to_f if bpm.is_a?(Numeric) && bpm > 0

            # Events in source order: lines, comments for foreground lines,
            # times, library writes, and printed positions
            events = []
            (replay.block.body&.body || []).each do |st|
              next unless st.is_a?(Prism::CallNode) && st.name == :line && st.receiver&.slice == 'r'
              args = (st.arguments&.arguments || []).reject { |a| a.is_a?(Prism::KeywordHashNode) }
              lkw = keywords(st)
              code = string_of(args[2])
              next unless code
              events << [st.location.start_line, :line, { pos: literal(args[0]), lands: literal(args[1]), code: code, epoch: lkw[:epoch] ? literal(lkw[:epoch]).to_i : 0 }]
            end
            tree.comments.each do |c|
              t = c.slice.strip
              line = c.location.start_line
              if (m = t.match(SKIPPED))
                events << [line, :skipped, { code: m[1] }]
              elsif (m = t.match(MORE)) && events.last&.[](1) == :skipped
                events.last[2][:code] += "\n#{m[1]}"
              elsif (m = t.match(TOOK))
                events << [line, :took, { seconds: took_seconds(m[1]) }]
              elsif (m = t.match(TYPED))
                events << [line, :typed, { seconds: m[1].to_f }]
              elsif (m = t.match(PRINTED_AT))
                pos = literal_text(m[1])
                events << [line, :printed, { pos: pos, epoch: m[2].to_i }] if pos.is_a?(Numeric)
              elsif t.match?(LIBRARY)
                events << [line, :library, {}]
              end
            end
            events.sort_by!(&:first)
            build(events)
          end

          private

          # Entries from the sorted events: positions to seconds, then the
          # foreground lines placed between the printed positions around
          # them.
          def build(events)
            @tempos = tempo_steps(events)
            rows = []
            library = false
            events.each do |_, kind, h|
              case kind
              when :line
                rows << { code: h[:code], pos: h[:pos].is_a?(Numeric) ? h[:pos] : nil, epoch: h[:epoch], library: library }
                library = false
              when :skipped
                rows << { code: h[:code], pos: nil, epoch: nil, skipped: true }
              when :took
                rows.last[:took] = h[:seconds] if rows.last
              when :typed
                # (after its line's heredoc or `# skipped` comment, as :took)
                rows.last[:typed] = h[:seconds] if rows.last && !rows.last.key?(:printed_at)
              when :library
                library = true
              when :printed
                # (between rows: a bound for the foreground rows around it)
                rows << { printed_at: h[:pos], epoch: h[:epoch] }
              end
            end
            place(rows)
          end

          # Times for the rows (seconds from the first line): when every
          # line says when it was typed (`# typed at`), those; else from
          # positions (#reconstruct).
          def place(rows)
            lines = rows.reject { |r| r.key?(:printed_at) }
            raise ArgumentError, 'the take has no lines' if lines.empty?
            return reconstruct(rows) unless lines.all? { |r| r[:typed] }

            t0 = lines.first[:typed]
            last_at = 0.0
            lines.each_with_index.map do |r, i|
              at = [r[:typed] - t0, last_at].max
              last_at = at
              entry(i, r, at)
            end
          end

          # An Entry for row +r+ at +at+ seconds.
          def entry(index, r, at)
            code = r[:code].to_s
            reason = r[:skipped] || Foreground.first_word?(code) ? ConsoleReplay.left_out(code, foreground: @foreground, notes: @notes) : nil
            reason ||= 'a library write' if r[:library]
            Entry.new(index: index, code: code, at: at, typed: reason.nil?, reason: reason, took: r[:took])
          end

          # Times from the rows' timeline positions at the take's tempo,
          # with foreground lines between the printed positions around
          # them (takes without `# typed at`).
          def reconstruct(rows)
            base = nil
            last_at = 0.0
            last_epoch = 0
            entries = []
            rows.each_with_index do |r, i|
              next if r.key?(:printed_at)
              if r[:skipped]
                lo = last_at
                prev_print = rows[0...i].reverse.take_while { |x| !x.key?(:code) || x[:skipped] }.find { |x| x.key?(:printed_at) && x[:epoch] == last_epoch }
                lo = [lo, seconds(prev_print[:printed_at]) - base.to_f].max if prev_print && base
                next_row = rows[(i + 1)..].find { |x| x.key?(:printed_at) || (x.key?(:code) && !x[:skipped]) }
                hi = nil
                if next_row&.key?(:printed_at) && next_row[:epoch] == last_epoch && base
                  hi = seconds(next_row[:printed_at]) - base
                elsif next_row && next_row[:pos] && next_row[:epoch] == last_epoch && base
                  hi = seconds(next_row[:pos]) - base
                end
                at = hi && hi > lo ? (lo + hi) / 2.0 : lo
              else
                base ||= r[:pos] ? seconds(r[:pos]) : 0.0
                at = r[:pos] && r[:epoch] == last_epoch ? seconds(r[:pos]) - base : last_at
                last_epoch = r[:epoch].to_i
              end
              at = [at.to_f, last_at].max
              last_at = at
              entries << entry(entries.length, r, at)
            end
            entries
          end

          # [[pos, bpm], ...]: the start tempo, then each `bpm N` line at
          # where it landed.
          def tempo_steps(events)
            steps = [[0r, @bpm]]
            events.each do |_, kind, h|
              next unless kind == :line
              tree = Prism.parse(h[:code])
              st = tree.success? ? tree.value.statements.body : []
              next unless st.length == 1 && st[0].is_a?(Prism::CallNode) && st[0].name == :bpm && st[0].receiver.nil?
              v = literal((st[0].arguments&.arguments || [])[0])
              next unless v.is_a?(Numeric) && v > 0
              land = Array(h[:lands]).first
              land = land.first if land.is_a?(Array)
              at = land.is_a?(Numeric) ? land : h[:pos]
              steps << [at.to_r, v.to_f] if at.is_a?(Numeric)
            end
            steps.sort_by(&:first)
          end

          # Seconds from position 0 to +pos+ (whole notes) through the
          # tempo steps.
          def seconds(pos)
            pos = pos.to_r
            total = 0.0
            @tempos.each_with_index do |(at, bpm), i|
              break if at >= pos
              to = [(@tempos[i + 1]&.first || pos), pos].min
              total += Sequence::TempoMap.seconds_at((to - at).to_f, bpm)
            end
            total
          end

          def took_seconds(text)
            return 0.0005 if text == '<1 ms'
            text.end_with?(' ms') ? text.to_f / 1000.0 : text.to_f
          end

          def find_replay(root)
            stack = [root]
            until stack.empty?
              n = stack.shift
              return n if n.is_a?(Prism::CallNode) && n.name == :new && n.receiver&.slice.to_s.end_with?('Replay') && n.block
              stack.concat(n.compact_child_nodes)
            end
            nil
          end

          def keywords(call)
            h = (call.arguments&.arguments || []).find { |a| a.is_a?(Prism::KeywordHashNode) }
            return {} unless h
            h.elements.each_with_object({}) do |e, out|
              out[e.key.unescaped.to_sym] = e.value if e.is_a?(Prism::AssocNode) && e.key.is_a?(Prism::SymbolNode)
            end
          end

          def string_of(node)
            return node.unescaped if node.respond_to?(:unescaped)
            return nil unless node.is_a?(Prism::InterpolatedStringNode) && node.parts.all? { |x| x.is_a?(Prism::StringNode) }
            node.parts.map(&:unescaped).join
          end

          # A numeric literal (Integers, Floats, Rationals, a/b, a
          # negation) or an Array of them; nil for anything else.
          def literal(node)
            case node
            when Prism::IntegerNode, Prism::FloatNode then node.value
            when Prism::RationalNode then node.value
            when Prism::ParenthesesNode then literal(node.body&.body&.first)
            when Prism::ArrayNode then node.elements.map { |e| literal(e) }
            when Prism::CallNode
              args = node.arguments&.arguments || []
              if node.name == :/ && args.length == 1
                a = literal(node.receiver)
                b = literal(args[0])
                a.is_a?(Numeric) && b.is_a?(Numeric) && b != 0 ? a.to_r / b : nil
              elsif node.name == :-@ && args.empty?
                a = literal(node.receiver)
                a.is_a?(Numeric) ? -a : nil
              end
            end
          end

          def literal_text(text)
            tree = Prism.parse(text)
            tree.success? && tree.value.statements.body.length == 1 ? literal(tree.value.statements.body[0]) : nil
          end
        end

        # A console on a pty of its own: bin/sound.rb (or +command+)
        # started through Starter, read by a MB::Term::VT that answers the
        # terminal queries the screens send.
        class Console
          attr_reader :child

          def initialize(command:, env:, chdir:, rows:, cols:, prompt: PROMPT)
            @command = command
            @env = env
            @chdir = chdir
            @rows = rows
            @cols = cols
            @prompt = prompt
            @master = nil
            @child = nil
            @vt = nil
            @lock = Mutex.new
            @reader = nil
            @bytes = 0
          end

          def start
            master, slave = PTY.open
            slave.winsize = [@rows, @cols]
            @master = master
            @vt = MB::Term::VT.new(@rows, @cols, scrollback: 500)
            @child = Starter.spawn(@env, *@command, in: slave, out: slave, err: slave, chdir: @chdir, pgroup: true)
            slave.close
            @reader = Thread.new do
              Thread.current.name = 'mb-sound console replay'
              loop do
                d = @master.readpartial(65_536)
                @lock.synchronize do
                  @bytes += d.bytesize
                  @vt.feed(d)
                  r = @vt.take_replies
                  @master.write(r) unless r.empty?
                end
              end
            rescue IOError, SystemCallError
              nil
            end
            self
          end

          # The highest input number of a prompt on the screen (Pry's, not
          # a continuation line's), or nil.
          def prompt
            best = nil
            screen.each do |l|
              l.scan(@prompt) { |(n)| best = n.to_i if best.nil? || n.to_i > best }
            end
            best
          end

          # Waits up to +timeout+ seconds for a prompt numbered above
          # +above+.  Returns its number, or nil (a timeout, or the console
          # ended).
          def wait_prompt(above, timeout)
            deadline = MB::U.clock_now + timeout
            loop do
              n = prompt
              return n if n && n > above.to_i
              return nil if MB::U.clock_now > deadline || @child.exited?
              sleep 0.02
            end
          end

          # Types +keys+, waiting until each key's time (+times+: absolute
          # MB::U.clock_now times, one per key; nil types them at once).
          def type(keys, times = nil)
            keys.each_char.with_index do |c, i|
              if times
                d = times[i] - MB::U.clock_now
                sleep d if d > 0
              end
              write(c)
            end
          end

          def write(text)
            @lock.synchronize { @master.write(text) }
          rescue IOError, SystemCallError
            nil
          end

          def screen = @lock.synchronize { @vt.lines }

          def text = @lock.synchronize { @vt.text }

          def bytes = @lock.synchronize { @bytes }

          # Waits up to +timeout+ seconds for the console to end, then ends
          # it (TERM, then KILL).  Returns its Status.
          def stop(timeout: 30.0)
            st = @child&.wait(timeout)
            if @child && st.nil?
              @child.kill(:TERM)
              st = @child.wait(5)
              @child.kill(:KILL) if st.nil?
              st ||= @child.wait(5)
            end
            st
          ensure
            begin
              @master&.close
            rescue IOError
              nil
            end
            @reader&.join(2)
          end
        end

        # The replay's result: +runs+ (a Hash per run), the arms, and where
        # the JSON went.  #to_s is the table.
        class Result
          attr_reader :runs, :arms, :json, :options

          def initialize(runs:, arms:, json:, options:, notes:)
            @runs = runs
            @arms = arms
            @json = json
            @options = options
            @notes = notes
          end

          def to_h
            { options: @options, notes: @notes, arms: @arms.map { |a| { label: a.label, env: a.env } }, summary: summary, runs: @runs }
          end

          # Per arm: medians over its runs (and the runs' sums for counts).
          def summary
            @arms.map do |a|
              rs = @runs.select { |r| r[:arm] == a.label && r[:probe] }
              {
                arm: a.label,
                runs: rs.length,
                dropouts: rs.map { |r| r[:probe][:dropouts] },
                causes: rs.map { |r| r[:probe][:causes] }.each_with_object(Hash.new(0)) { |h, sum| h.each { |k, v| sum[k] += v } },
                gvl_waits: rs.map { |r| r[:probe][:gvl_waits] },
                gvl_ms: rs.map { |r| r[:probe][:gvl_ms] },
                gvl_longest_ms: rs.map { |r| r[:probe][:gvl_longest_ms] },
                render_max_ms: rs.map { |r| r[:probe][:render_max_ms] },
                gc: rs.map { |r| r[:probe][:gc_collections] },
                gc_ms: rs.map { |r| r[:probe][:gc_ms] },
                gc_long: rs.map { |r| r[:probe][:gc_long] },
                gc_minor_max_ms: rs.map { |r| r[:probe][:gc_minor_max_ms] },
                gc_major_max_ms: rs.map { |r| r[:probe][:gc_major_max_ms] },
                yjit_ms: rs.map { |r| r[:probe][:yjit_ms] },
                late_max_s: rs.map { |r| r[:late_max_s] },
              }
            end
          end

          def to_s
            out = []
            out << format('%-4s %-10s %8s %10s %9s %10s %11s %8s %8s %7s',
              'run', 'arm', 'dropouts', 'GVL waits', 'GVL ms', 'longest ms', 'render max', 'GC', 'GC ms', 'YJIT ms')
            @runs.each_with_index do |r, i|
              p = r[:probe]
              if p.nil?
                out << format('%-4d %-10s %s', i + 1, r[:arm], "failed: #{r[:error]}")
                next
              end
              out << format('%-4d %-10s %8d %10d %9.1f %10s %11.1f %8s %8.1f %7s',
                i + 1, r[:arm], p[:dropouts], p[:gvl_waits], p[:gvl_ms],
                p[:gvl_longest_ms] ? format('%.1f', p[:gvl_longest_ms]) : '-', p[:render_max_ms].to_f,
                "#{p[:gc_collections]}/#{p[:gc_majors]}", p[:gc_ms].to_f, p[:yjit_ms] ? format('%.0f', p[:yjit_ms]) : '-')
            end
            out << ''
            summary.each do |s|
              next if s[:runs] == 0
              out << format('%-10s dropouts %s; GVL waits %s (%s ms); longest wait %s ms; render max %s ms; GC %s (%s ms); YJIT %s ms',
                s[:arm], s[:dropouts].join(' '), s[:gvl_waits].join(' '), s[:gvl_ms].map { |x| x.round(1) }.join(' '),
                s[:gvl_longest_ms].map { |x| x ? x.round(1) : '-' }.join(' '), s[:render_max_ms].map { |x| x.to_f.round(1) }.join(' '),
                s[:gc].join(' '), s[:gc_ms].map { |x| x.to_f.round }.join(' '), s[:yjit_ms].map { |x| x ? x.round : '-' }.join(' '))
              out << format('%-10s   causes: %s', '', causes_text(s[:causes]))
              unless s[:gc_long].compact.empty?
                ms = ->(xs) { xs.map { |x| x ? x.round(1) : '-' }.join(' ') }
                out << format('%-10s   GC collections with a step of 10 ms or more %s; longest minor step %s ms, major %s ms',
                  '', s[:gc_long].map { |x| x || '-' }.join(' '), ms.(s[:gc_minor_max_ms]), ms.(s[:gc_major_max_ms]))
              end
            end
            probed = @runs.each_with_index.select { |r, _| r[:probe] }
            unless probed.empty?
              out << ''
              out << 'Dropout causes and GVL holders while the render thread waited (ms), per run:'
              probed.each do |r, i|
                by = r[:probe][:gvl_by]
                out << format('  %-4d %-10s %s', i + 1, r[:arm], causes_text(r[:probe][:causes]))
                out << format('  %-4s %-10s %s', '', '', by.empty? ? 'GVL: -' : "GVL: #{by.sort_by { -_2 }.first(5).map { |k, v| "#{k} #{v.round(1)}" }.join(', ')}")
              end
            end
            out.concat(@notes.map { |n| n.to_s })
            out << "JSON: #{@json}" if @json
            out.join("\n")
          end

          def inspect = "#<#{self.class.name} #{@runs.length} runs, #{@arms.length} arms#{@json ? " -> #{@json}" : ''}>"

          def pretty_print(q) = q.text(to_s)

          private

          # "queue_shrink 71, device 28, gc 11" (most first).
          def causes_text(causes)
            return 'no dropouts' if causes.nil? || causes.empty?
            causes.sort_by { |k, v| [-v, k.to_s] }.map { |k, v| "#{k} #{v}" }.join(', ')
          end
        end

        attr_reader :entries, :arms, :options

        # Replays +source+ (a Take, or a saved take's path) in consoles.
        # Options:
        #
        # - +arms+: what differs between runs (see .arms; default [:on],
        #   the console as it starts).
        # - +rounds+: runs per arm, alternating (A B C A B C).
        # - +out+: the folder for every file (default: a dated folder in
        #   the checkout's tmp/console_replay/, or $MB_SOUND_CHECKOUT_TMP's).
        # - +seed+, +cps+, +jitter+: the typing pace: +cps+ keys a second,
        #   each key's interval varied by up to +jitter+ of it, drawn from
        #   +seed+ (Generative::Dice).
        # - +output+: :default (the console's usual output: natively the
        #   sound card), :null, or :null_device (see OUTPUTS).
        # - +latency+: a latency profile for the console (AUDIO_PROFILE),
        #   besides any `latency` line of the take.
        # - +size+: the terminal's [rows, columns].
        # - +foreground+, +notes+: also type foreground lines and ui notes.
        # - +max_gap+: at most this many seconds between two lines (nil: as
        #   recorded).
        # - +stacks+: the probe's stack threshold (seconds; nil: off).
        # - +tail+: seconds the console runs after the take's last line.
        # - +command+: the console command (default: this Ruby running
        #   bin/sound.rb with its shebang's variables), +env+: more
        #   variables for every run.
        # - +quiet+: no progress lines; +io+: where they go ($stdout).
        def initialize(source, **opts)
          unknown = opts.keys - DEFAULTS.keys
          raise ArgumentError, "Unknown console replay options: #{unknown.join(', ')} (known: #{DEFAULTS.keys.join(', ')})" unless unknown.empty?
          @options = DEFAULTS.merge(opts)
          raise ArgumentError, "output: #{OUTPUTS.keys.map(&:inspect).join(', ')} (got #{@options[:output].inspect})" unless OUTPUTS.key?(@options[:output].to_s.to_sym)
          raise ArgumentError, "rounds: a whole number of 1 or more (got #{@options[:rounds].inspect})" unless @options[:rounds].is_a?(Integer) && @options[:rounds] >= 1
          raise ArgumentError, "cps: keys per second above 0 (got #{@options[:cps].inspect})" unless @options[:cps].is_a?(Numeric) && @options[:cps] > 0
          @source = source
          @arms = ConsoleReplay.arms(@options[:arms])
          @entries = ConsoleReplay.entries(source, foreground: @options[:foreground], notes: @options[:notes])
          @entries = cap_gaps(@entries, @options[:max_gap]) if @options[:max_gap]
          @dice = Generative::Dice.new(@options[:seed].to_i)
          @io = @options[:io] || $stdout
        end

        # The runs in order: [[arm, round], ...] (arms alternate).
        def order
          (1..@options[:rounds]).flat_map { |round| @arms.map { |a| [a, round] } }
        end

        # The keys of entry +e+ (its lines joined by Enter, tabs as two
        # spaces, Enter last) and each key's interval in seconds.
        def keys_for(e)
          keys = e.code.gsub("\t", '  ').chomp.split("\n", -1).join("\r") + "\r"
          base = 1.0 / @options[:cps]
          j = @options[:jitter].to_f
          intervals = Array.new(keys.length) { |k| base * (1.0 + j * (2.0 * @dice.rand(:key, e.index, k) - 1.0)) }
          [keys, intervals]
        end

        # Seconds from the replay's start to the take's end (its last line,
        # typed or not).
        def length_seconds = @entries.map(&:at).max.to_f

        # Runs every arm's rounds and returns a Result (also saved as JSON
        # in +out+).  Ctrl-C stops after the run it interrupts (that run's
        # console ends) and returns the runs done so far.
        def run
          dir = out_dir
          FileUtils.mkdir_p(dir)
          typed = @entries.count(&:typed)
          say format('Console replay: %d of %d lines typed (%s), %.0f s each; %d runs (%s x %d rounds); seed %d, %.1f keys/s; files in %s',
            typed, @entries.length, timing_note, length_seconds, order.length, @arms.map(&:label).join(', '), @options[:rounds], @options[:seed], @options[:cps], dir)
          runs = []
          stopped = nil
          order.each_with_index do |(arm, round), i|
            say format('  run %d/%d: %s (round %d)', i + 1, order.length, arm.label, round)
            begin
              r = run_one(arm, round, File.join(dir, format('run%02d-%s', i + 1, safe(arm.label))))
            rescue Interrupt
              stopped = "Stopped by Ctrl-C during run #{i + 1} of #{order.length}: the table has the #{runs.length} before it."
              say "    #{stopped}"
              break
            end
            runs << r
            say("    #{r[:probe] ? "#{r[:probe][:dropouts]} dropouts, #{r[:probe][:gvl_waits]} GVL waits, render max #{r[:probe][:render_max_ms]} ms" : "failed: #{r[:error]}"}")
          end
          json = File.join(dir, 'console_replay.json')
          result = Result.new(runs: runs, arms: @arms, json: json, options: options_h, notes: stopped ? notes + [stopped] : notes)
          File.write(json, JSON.pretty_generate(result.to_h) + "\n")
          result
        end

        private

        def say(text)
          @io.puts(text) unless @options[:quiet]
        end

        def timing_note
          @source.is_a?(Take) ? 'at the times they were typed' : 'at their timeline positions'
        end

        def notes
          [
            '',
            "Same take, seed #{@options[:seed]}, and options: the same keys at the same times.  Still varies: the operating system's scheduling, other load, the sound card's timing, when GC and YJIT run.",
            (@source.is_a?(Take) ? nil : 'Times come from timeline positions: time the timeline stood still (nothing playing) is not in a saved take.'),
          ].compact
        end

        def options_h
          @options.except(:io, :command).merge(source: @source.is_a?(Take) ? 'the current take' : @source.to_s, output: @options[:output].to_s,
                                                command: command, lines: @entries.length, typed: @entries.count(&:typed), seconds: length_seconds.round(3))
        end

        def safe(label) = label.gsub(/[^A-Za-z0-9_.-]+/, '_')[0, 40]

        def out_dir
          return File.expand_path(@options[:out].to_s) if @options[:out]
          File.join(Internal.checkout_inbox('console_replay'), Time.now.strftime('%Y%m%d-%H%M%S'))
        end

        # Gaps between lines capped at +max+ seconds.
        def cap_gaps(entries, max)
          shift = 0.0
          prev = 0.0
          entries.map do |e|
            gap = e.at - prev
            shift += gap - max if gap > max
            prev = e.at
            e.with(at: e.at - shift)
          end
        end

        # The console command: this Ruby running bin/sound.rb.
        def command
          @options[:command] || [RbConfig.ruby, console_script]
        end

        def console_script = File.join(Internal::GEM_ROOT, 'bin', 'sound.rb')

        # The shebang's variables of bin/sound.rb (RUBY_THREAD_TIMESLICE,
        # MB_SOUND_YJIT): the console starts with them unless an arm sets
        # them.
        def shebang_env
          return {} if @options[:command]
          first = File.open(console_script, &:gets).to_s
          first.start_with?('#!') ? first.scan(/\b([A-Z_][A-Z0-9_]*)=(\S+)/).to_h : {}
        end

        def env_for(arm, dir)
          rows, cols = @options[:size]
          env = shebang_env
          env['MB_SOUND_CHECKOUT_TMP'] = File.join(dir, 'checkout_tmp')
          env['MB_SOUND_LEVEL_CHECK'] = '0' # (a replay never stops at the first-launch level check)
          env['PAGER'] = 'cat' # (nor in a pager)
          env['COLUMNS'] = cols.to_s
          env['LINES'] = rows.to_s
          env['TERM'] = 'xterm-256color' if ENV['TERM'].to_s.empty? || ENV['TERM'] == 'dumb'
          gemfile = File.join(Internal::GEM_ROOT, 'Gemfile')
          env['BUNDLE_GEMFILE'] = ENV['BUNDLE_GEMFILE'] || gemfile if File.exist?(gemfile) && !@options[:command]
          env['AUDIO_PROFILE'] = @options[:latency].to_s if @options[:latency]
          env.merge!(OUTPUTS.fetch(@options[:output].to_s.to_sym))
          env.merge!(@options[:env].to_h { |k, v| [k.to_s, v.nil? ? nil : v.to_s] })
          env.merge!(arm.env)
          env
        end

        def run_one(arm, round, dir)
          FileUtils.mkdir_p(dir)
          rows, cols = @options[:size]
          env = env_for(arm, dir)
          con = Console.new(command: command, env: env, chdir: dir, rows: rows, cols: cols)
          run = { arm: arm.label, round: round, env: arm.env, dir: dir, started: Time.now.iso8601(3), lines: [], late_max_s: nil, probe: nil, error: nil }
          t_start = MB::U.clock_now
          con.start
          p = con.wait_prompt(0, @options[:start_timeout])
          raise Failed, "no prompt within #{@options[:start_timeout]} s" unless p
          run[:startup_s] = (MB::U.clock_now - t_start).round(3)

          if @options[:stacks]
            con.type("dropouts stacks: #{@options[:stacks]}\r")
          else
            con.type("dropouts\r")
          end
          p = con.wait_prompt(p, 60) or raise Failed, 'the dropout probe did not start'

          first = @entries.find(&:typed)
          lead = first ? keys_for(first)[1].sum + 0.5 : 0.5
          t0 = MB::U.clock_now + lead
          @entries.each do |e|
            next unless e.typed
            keys, intervals = keys_for(e)
            due = t0 + e.at
            start = [due - intervals.sum, MB::U.clock_now].max
            times = []
            acc = start
            intervals.each do |dt|
              acc += dt
              times << acc
            end
            con.type(keys, times)
            entered = MB::U.clock_now
            q = con.wait_prompt(p, @options[:line_timeout])
            raise Failed, "line #{e.index + 1} (#{e.code.lines.first.strip}) gave no prompt within #{@options[:line_timeout]} s" unless q
            p = q
            run[:lines] << { index: e.index, code: e.code.lines.first.to_s.strip, at: e.at.round(3), entered: (entered - t0).round(3),
                             late: (entered - due).round(3), took: (MB::U.clock_now - entered).round(3) }
          end
          finish = t0 + length_seconds + @options[:tail].to_f
          d = finish - MB::U.clock_now
          sleep d if d > 0
          run[:seconds] = (MB::U.clock_now - t0).round(3)
          run[:late_max_s] = run[:lines].map { |l| l[:late] }.max

          con.type("dropouts :stop\r")
          p = con.wait_prompt(p, 120) or raise Failed, 'dropouts :stop gave no prompt'
          take_path = File.join(dir, 'take.rb')
          con.type("take.save_debug #{take_path.inspect}\r")
          p = con.wait_prompt(p, 60)
          File.write(File.join(dir, 'screen.txt'), con.text)
          con.type("exit\r")
          st = con.stop(timeout: 60)
          run[:exit] = st&.to_s
          run[:probe] = probe_summary(dir)
          run[:error] = 'no dropout probe report' unless run[:probe]
          run
        rescue Failed => e
          run[:error] = e.message
          File.write(File.join(dir, 'screen.txt'), con.text) rescue nil
          run
        ensure
          con&.stop(timeout: 0.5) if con&.child&.alive?
        end

        # The run's probe report, cut to the table's numbers (the full
        # report stays in the run's folder).
        def probe_summary(dir)
          path = Dir.glob(File.join(dir, 'checkout_tmp', 'dropout_probe', '*.json')).max
          return nil unless path
          h = JSON.parse(File.read(path), symbolize_names: true)
          s = h[:summary]
          gvl = s[:gvl_waits] || {}
          longest = Array(gvl[:longest]).max_by { |x| x[:ms].to_f }
          {
            json: path,
            dropouts: s[:dropouts].to_i,
            underruns: s[:underruns_traced],
            causes: (s[:causes] || {}).transform_keys(&:to_s),
            gvl_waits: gvl[:count].to_i,
            gvl_ms: (gvl[:by] || {}).values.sum.to_f.round(3),
            gvl_by: (gvl[:by] || {}).transform_keys(&:to_s),
            gvl_longest_ms: longest && longest[:ms],
            gvl_longest_holder: longest && longest[:holder],
            render_max_ms: s.dig(:render_ms, :max),
            render_p99_ms: s.dig(:render_ms, :p99),
            gc_collections: s.dig(:gc, :collections),
            gc_majors: s.dig(:gc, :majors),
            gc_ms: s.dig(:gc, :ms),
            gc_longest_ms: s.dig(:gc, :longest_ms),
            # (collections with a step of 10 ms or more, the longest minor
            # and major step: DropoutProbe::GCLog)
            gc_long: (k = s.dig(:gc, :kinds)) ? k.dig(:minor, :over_10ms).to_i + k.dig(:major, :over_10ms).to_i : nil,
            gc_minor_max_ms: s.dig(:gc, :kinds, :minor, :longest_ms, :max),
            gc_major_max_ms: s.dig(:gc, :kinds, :major, :longest_ms, :max),
            yjit_ms: s[:yjit_ms],
            output: h.dig(:meta, :output),
            profile: h.dig(:meta, :profile),
            seconds: h.dig(:meta, :seconds),
          }
        end

        # A run that could not go on (no prompt, a stuck line).
        class Failed < StandardError; end
      end
    end
  end
end

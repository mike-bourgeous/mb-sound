require 'json'
require 'rbconfig'

module MB
  module Sound
    module GraphIO
      # A saved set read back (save-reads-back-1): what the Session held as it
      # was saved (Session::Holdings) against what comes back when the file is
      # loaded, so that a line that doesn't load, or a knob, cable, or send that
      # comes back otherwise, is said at the save and not weeks later.
      #
      # The console's `save :gig, set` does it (.check, turned on by
      # bin/sound.rb with .console) in a process of its own at the lowest
      # priority: loading a set of 24 tracks is seconds of Ruby and garbage,
      # which in the console's process stopped the sound (measured; graph_io.md,
      # Read back).  The console's part is a few milliseconds.  The file is
      # written before, whatever comes of it, and nothing is said of a set that
      # comes back whole.  A later save of the same set ends a check still
      # running; one of another set is checked after it.  Never in a
      # render, a script, or a take's replay.  Its process opens no device
      # (NoDevices): the set's synths and surfaces are the console's.
      module ReadBack
        # Seconds a check may take before it is given up.
        TIMEOUT = 120

        # Bytes a check's process may take, and those it leaves the machine: a
        # set that needs more is played on unread.
        MEMORY = 2 * 1024**3
        SPARE = 768 * 1024**2

        # What is said then.
        TOO_BIG = 'there is too little memory to load it a second time'

        # Findings said at the prompt; the rest are counted.
        SHOWN = 8

        # What a finding about the whole load is about.
        LOAD = 'the load'

        # What a load tells of a track whose patch raised: the track, and why.
        PATCH = /\APatchError: track (:\S+): the patch raised [\w:]+: (.*)\z/

        # What it tells of a track with an effect that isn't there: the track and
        # the effect, a rack only the console has.
        EFFECT = /\A\S*Fx::Error: fx (:.+?): no effect (:\S+?)(?:[;,.]? |\z)/

        # What it tells of a wire that nobody hears, as it told when the line was
        # typed: the wire comes back as it was.
        UNHEARD = /\bwire :\S+ can't hear /

        # A name as a file and a finding write it: :bass, :"bass/cutoff".
        NAME = /:"(?:[^"\\]|\\.)*"|:[^\s"',;:()]+/

        # What a file says of itself in its first lines (what a set has no
        # words for, tracks left out), and how a finding about that starts.
        TOLD = {
          /\A# LEFT OUT: (track #{NAME}) is not/o => '%s',
          /\A# WARNING\(graph-io\): track (#{NAME})'s wire /o => 'wire %s',
          /\A# WARNING\(graph-io\): (scene #{NAME}'s block) /o => '%s',
          /\A# WARNING\(graph-io\): (#{NAME})(?:'s follow:| follows | is linked | is a knob )/o => '%s',
        }.freeze

        # One thing that comes back otherwise: +about+ is the name it is
        # known by (a track, a knob, ...), +text+ says what, and +line+ is what
        # to type after loading, or nil.
        Finding = Data.define(:about, :text, :line) do
          def initialize(about:, text:, line: nil) = super

          def to_s = line ? "#{text} (after loading: #{line})" : text
        end

        # In a check's process, where nothing plays: a sample's playback table
        # is its frames as they are, without the levels it plays high notes
        # from (Sample::Audio) and the emphasis its interpolation asks for
        # (Wavetable), which took 50 times the memory of the sample.
        module OneLevel
          def table(c, _mips = nil) = super(c, false)
          def table?(c, _mips = nil) = super(c, false)
        end

        # See OneLevel.
        module AsRecorded
          def kernel_spec(sample_rate, interpolation = nil, **) = super(sample_rate, @mode == :sample ? :none : interpolation, **)
        end

        @console = false
        @running = {}
        @told = {}
        @lock = Mutex.new

        class << self
          # True in the console (bin/sound.rb; MB_SOUND_READ_BACK=0 turns it
          # off): a set saved while it is live is read back.
          attr_accessor :console

          # Reads back the set document at +path+, saved as +name+ from
          # +session+ without the tracks +without+, and says what differs.
          # Returns the Check, or nil where none is made.
          def check(name, path, session, without: [])
            return nil unless console && MB::Sound.live? && session.realtime?
            # (starting a process here would hold the sound up)
            return nil if Starter.current.nil? && session.render_thread&.alive?

            raise TOO_BIG unless room?

            held = Internal.yielding_to_render(session) { Session::Holdings.of(session, without: without) }
            check = Check.new(name, path, held, channels: session.channels)
            @lock.synchronize {
              @running.delete_if { |_, c| c.done? }
              @running[path].tap { @running[path] = check }
            }&.close
            check.start
          rescue StandardError => e
            warn "#{name} is saved, but wasn't read back to check it: #{e.message.lines.first&.chomp}"
            nil
          end

          # The findings of the set document at +path+ against +held+ (see
          # Session::Holdings), loaded into a silent Session here.  What the
          # file says of itself (its warnings, tracks left out) isn't said again.
          def findings(path, held, channels: 2)
            said = told_in(path)
            session = Session.new(output: NullOutput.new(channels: channels, sleep: false), transport: Sequence::Transport.new, tuning: Tuning.new,
                                  channels: channels, realtime: false)
            begin
              told = []
              NoDevices.unsaid { loading(told) { GraphIO.load(path, session: session) } }
              told = plainly(told)
              gone = told.filter_map { |f| "track #{f.about} doesn't come back" if f.about.start_with?(':') }
              list = Compare.new(held, Session::Holdings.of(session)).findings
              # (what the load says is why the rest is gone)
              told + list.reject { |f| said.any? { |s| f.text.match?(/\A#{Regexp.escape(s)}(?![\w\/])/) } || gone.include?(f.text) }
            rescue StandardError, ScriptError => e
              told = plainly(told)
              [unloadable(path, e.message.strip, told.map(&:about)), *told]
            ensure
              session.close
            end
          end

          # What a check's process does: reads { "path", "held", "channels" }
          # as JSON from +input+ and writes { "findings": [[about, text, line],
          # ...] }, or { "error": message }, to +output+: by default this
          # process's stdout, which nothing else writes from here on (a knob
          # bound to a synth that isn't there says so, on a thread of its own,
          # and its line landed in the answer).
          def serve(input = $stdin, output = answers_only)
            NoDevices.shut!
            Sample::Audio.prepend(OneLevel)
            Wavetable.prepend(AsRecorded)
            MB::Sound.live = true
            job = JSON.parse(input.read)
            within(job['memory'] || MEMORY, output)
            list = findings(job['path'], job['held'], channels: job['channels'])
            output.puts(JSON.generate('findings' => list.map { |f| [f.about, f.text, f.line] }))
          rescue StandardError, ScriptError => e
            output.puts(JSON.generate('error' => "#{e.class}: #{e.message.lines.first&.chomp}"))
          end

          # True where a check has the memory it may take, as far as the
          # machine says.
          def room? = (ProcessStats.memory_available || Float::INFINITY) > SPARE * 2

          # Those of +findings+ about the set at +path+ that its last check didn't
          # say (each is said once).
          def news(path, findings)
            @lock.synchronize do
              before = @told[path] || []
              @told[path] = findings.map { |f| told_as(f) }
              findings.reject { |f| before.include?(told_as(f)) }
            end
          end

          private

          # The process's stdout for the caller alone: whatever is printed goes
          # nowhere.
          def answers_only
            $stdout.dup.tap { |out| out.sync = true; $stdout.reopen(File::NULL, 'w') }
          end

          # What makes +finding+ the same one at the next save: not the number a
          # ramp has come to by then.
          def told_as(finding) = finding.text.sub(/( was on its way to \S+), and comes back .*/, '\1')

          # Ends this process (a check's) once it holds more than +bytes+, or
          # the machine has little left; short of that the system ends it
          # before the console.
          def within(bytes, output)
            ProcessStats.end_first!
            Thread.new {
              sleep 0.05 until ProcessStats.rss.to_i > bytes || (ProcessStats.memory_available || Float::INFINITY) < SPARE
              output.puts(JSON.generate('error' => TOO_BIG))
              output.flush
              exit!(1)
            }
          end

          # What the document at +path+ says of itself, as findings about it start
          # (see TOLD).
          def told_in(path)
            File.foreach(path).flat_map { |l| TOLD.filter_map { |said, starts| format(starts, $1) if l.match(said) } }
          end

          # What to say of the document at +path+, whose load raised +message+,
          # the tracks +lost+ (as :"names" inspected) being the reason if it
          # says one of them isn't there.
          def unloadable(path, message, lost)
            what = message.sub(/\A(\(graph document\)|#{Regexp.escape(path)}):(\d+): /) { "line #{$2}: " }
            if (track = lost.find { |t| what.end_with?("(no track #{t})") })
              return Finding.new(about: LOAD, text: "it doesn't load at all, for want of track #{track}", line: nil)
            end

            rack = what[/\brack (:\S+) isn't defined here/, 1]
            Finding.new(about: LOAD, text: "it doesn't load: #{what}#{"; #{beside(rack)}" if rack}")
          end

          def beside(rack) = "`save #{rack}, rack(#{rack})` saves that rack beside it, and it loads"

          # What a load told (+told+), for one who saved and didn't load: a track
          # whose sound can't be made again by its name and why, and not the
          # errors of the scenes that miss it or of the numbers it had.
          def plainly(told)
            lost = []
            list = told.map { |f|
              if (track, rack = f.text.match(EFFECT)&.captures)
                lost << track
                next Finding.new(about: track, text: "track #{track} plays through #{rack}, a rack only this console has: #{beside(rack)}")
              end

              track, why = f.text.match(PATCH)&.captures
              next f if track.nil?

              lost << track
              why = why.delete_prefix("#{track.delete_prefix(':')}: ").sub(/ \((?:a node named in its code|built from) .*/, '')
              Finding.new(about: track, text: "track #{track} is lost: its sound can't be made again from what was saved (#{why})")
            }
            list.reject { |f| lost.any? { |t| f.text.include?(" names #{t}, which isn't a track") || f.text.match?(/\A#{Regexp.escape(t)} \S+: .*not applied/) } }
          end

          # Runs the block (a load), adding the mistakes it tells to +told+: a
          # live load goes on past them.
          def loading(told)
            out, err = $stdout, $stderr
            $stdout = shown = StringIO.new
            $stderr = warned = StringIO.new
            yield
          ensure
            $stdout = out
            $stderr = err
            # (a line that found no place, and a patch that raised, go to $stdout)
            lines = shown.string.lines.grep(/not applied|Error: /) + warned.string.lines
            lines.reject { |l| l.match?(UNHEARD) }.map { |l| l.gsub(/\e\[[\d;]*m/, '').chomp }.reject(&:empty?).each { |l| told << Finding.new(about: l, text: l.sub(' (live mode: ignored)', '')) }
          end
        end

        # A saved set being read back in a process of its own, one after another.
        class Check
          TURN = Mutex.new
          private_constant :TURN

          attr_reader :name, :findings

          def initialize(name, path, held, channels: 2, memory: MEMORY)
            @name = name
            @job = { path: path, held: held, channels: channels, memory: memory }
            @findings = nil
            @closed = false
            @saved = stamp
          end

          def start
            @thread = Thread.new { TURN.synchronize { run unless over? } }
            @thread.name = 'MB::Sound::GraphIO::ReadBack'
            @thread.priority = -1
            ExitClose.register(self)
            self
          end

          def done? = !@thread&.alive?

          # Waits for its end (specs).
          def wait(seconds = TIMEOUT) = @thread&.join(seconds)

          # Ends it: nothing more is said.
          def close
            @closed = true
            @child&.kill(:KILL)
            ExitClose.unregister(self)
          end

          private

          # The file as it was saved: a save since then has a check of its own.
          def stamp
            st = File.stat(@job[:path])
            [st.ino, st.mtime, st.size]
          rescue SystemCallError
            nil
          end

          def over? = @closed || stamp != @saved

          def run
            lib = File.expand_path('../../..', __dir__)
            checkout = Internal.checkout_dir
            code = "#{"require 'bundler/setup'; " if checkout}require 'mb-sound'; MB::Sound::GraphIO::ReadBack.serve"
            env = { 'MB_SOUND_YJIT' => '0', 'RUBYOPT' => ENV['RUBYOPT'].to_s }
            env['BUNDLE_GEMFILE'] = File.join(checkout, 'Gemfile') if checkout
            r_in, w_in = IO.pipe
            r_out, w_out = IO.pipe
            begin
              # (at the lowest priority from the start: loading mb-sound is a
              # second of its own)
              @child = Starter.spawn(env, 'nice', '-n', '19', RbConfig.ruby, '-I', lib, '-e', code, in: r_in, out: w_out, err: :null)
            ensure
              r_in.close
              w_out.close
            end
            return @child.kill(:KILL) if @closed

            w_in.write(JSON.generate(@job))
            w_in.close
            text = r_out.wait_readable(TIMEOUT) && r_out.read
            return if over?

            raise 'it took too long' unless text
            raise 'its process ended early' if text.empty?

            back = JSON.parse(text)
            raise back['error'] if back['error']

            @findings = back['findings'].map { |about, what, line| Finding.new(about: about, text: what, line: line) }
            say
          rescue StandardError => e
            warn "#{@name} is saved, but wasn't read back to check it: #{e.message}" unless over?
          ensure
            [w_in, r_out].compact.each { |io| io.close unless io.closed? }
            @child&.kill(:KILL)
            ExitClose.unregister(self)
          end

          def say
            news = ReadBack.news(@job[:path], @findings)
            if news.empty?
              warn "#{@name} is saved, but the file still won't load, as said at an earlier save" if @findings.any? { |f| f.about == LOAD }
              return
            end
            lines = news.first(SHOWN).map { |f| "  #{f}" }
            more = news.length - lines.length
            lines << "  and #{more} more" if more > 0
            lost = @findings.filter_map { |f| f.about if f.text.include?(' is lost: ') }.uniq
            but = @findings.any? { |f| f.about == LOAD } ? "the file won't load" : "loading it won't bring everything back"
            rest = "  `save! #{@name.inspect}, set, without: #{lost.length == 1 ? lost[0] : "[#{lost.join(', ')}]"}` saves the rest #{@findings.any? { |f| f.about == LOAD } ? 'so that it loads' : "without #{lost.length == 1 ? 'it' : 'them'}"}.\n" unless lost.empty?
            warn "#{@name} is saved, but #{but}:\n#{lines.join("\n")}\n#{rest}" \
                 '  It all plays on here, and `take.save` keeps a script that makes it again.'
          end
        end

        # What of one Session's Holdings another's hasn't, or has otherwise.
        class Compare
          # What isn't said when only the loaded Session has it.
          QUIET_EXTRAS = %w[knob sound metadata].freeze

          # Where a track's own knobs start.
          NEUTRAL = { 'level' => 1.0, 'auto' => 1.0, 'key' => 1.0, 'pan' => 0.0 }.freeze

          def initialize(held, back)
            @held = held
            @back = back
          end

          def findings
            @held.flat_map { |kind, names|
              have = @back[kind] || {}
              gone, there = names.partition { |name, fields| !have.key?(name) || loose?(fields, have[name]) }
              there.flat_map { |name, fields| differing(kind, name, fields, have[name]) } + gone_knobs(kind, gone) +
                (QUIET_EXTRAS.include?(kind) ? [] : (have.keys - names.keys).map { |n| found(kind, n, "#{label(kind, n)} comes back, though the set has none now") })
            }.compact
          end

          private

          def same?(a, b)
            return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)

            (a - b).abs <= 1e-5 * [a.abs, b.abs, 1e-6].max
          end

          def missing(kind, name, fields)
            return [] if kind == 'sound' || gone_with_track?(kind, name) || (kind == 'knob' && neutral?(name, fields))
            return [found(kind, name, "#{name.to_sym.inspect} plays, but is no track, and a set saves its tracks")] if kind == 'player'

            what = fields['value'] || fields['source'] || fields['level']
            [found(kind, name, "#{label(kind, name)}#{" (#{what})" if what} doesn't come back")]
          end

          # A track's strip knobs are made as they are first turned: one that
          # stands where a track starts is as good as none.
          def neutral?(name, fields)
            at = NEUTRAL[Session::Name[name.to_sym].leaf.to_s]
            !at.nil? && fields['value'] == at && fields['controller'].nil?
          end

          # True for an inner number that comes back as a knob no sound reads.
          def loose?(was, now) = !was['definition'].nil? && now['definition'].nil?

          # What of +kind+ doesn't come back at all, the numbers of one track in
          # a line.
          def gone_knobs(kind, gone)
            gone.group_by { |name, _| kind == 'knob' && Session::Name.path?(name) && Session::Name.split(name).first }.flat_map { |owner, list|
              next list.flat_map { |name, fields| missing(kind, name, fields) } if !owner || list.length < 3
              next [] if gone_with_track?(kind, list.first[0])

              names = list.map { |name, _| Session::Name.below(name, owner) }
              found('track', owner, "#{list.length} numbers of #{owner.to_sym.inspect} don't come back: #{names.first(4).join(', ')}#{', ...' if names.length > 4}")
            }
          end

          # (said of the track)
          def gone_with_track?(kind, name)
            owner = Session::Name[name.to_sym].whose.to_s
            %w[knob cable send].include?(kind) && @held['track'].key?(owner) && !@back['track'].key?(owner)
          end

          def differing(kind, name, was, now)
            return paths(name, was, now) if kind == 'sound'

            (was.keys | now.keys).filter_map { |f|
              a, b = was[f], now[f]
              next if same?(a, b)
              next if f == 'by rule' || (was['by rule'] && %w[value definition].include?(f)) # (nobody's number)
              next if kind == 'knob' && f == 'value' && (was['follows'] || now['follows']) # (said as what it follows)
              next if f == 'definition' && a.nil? # (a voice the live kit hasn't built)
              next if f == 'on its way' || f == 'moves' || (was['moves'] && f == 'value')
              next found(kind, name, "#{label(kind, name)} was on its way to #{a}, and comes back #{shown(b, now)}", line(kind, name, f, a)) if was['on its way'] && f == 'value'

              next chains(kind, name, a, b) if f == 'chain'

              found(kind, name, "#{label(kind, name)}#{field(f)} comes back #{shown(b, now)}, not #{shown(a, was)}", line(kind, name, f, a))
            }
          end

          # The nodes of a bus's or the master's chain: the first that differs.
          # (One that waits for its bar has none yet.)
          def chains(kind, name, was, now)
            return nil if was.nil? || now.nil?

            was, now = [was, now].map { |x| x.split('; ') }
            # (a node with its numbers says more than a number)
            lost, new = [was - now, now - was].map { |list| list.find { |x| x.include?(' (') } || list.first }
            return nil if lost.nil? && new.nil? # (a channel's copy more or less)

            found(kind, name, "#{label(kind, name)}'s chain comes back with #{new || 'nothing'} for #{lost || 'nothing'}")
          end

          # A track's inner numbers: the ones another knob turns, and nodes
          # another call made.
          def paths(name, was, now)
            was.filter_map { |f, a|
              b = now[f]
              kind, path = f.split(' ', 2)
              case kind
              when 'node' then next if b.nil? || a.intersect?(b) # (nil: nothing holds the node any more)
              when 'path' then next if a == b || (b.nil? && a == "#{name}/#{path}") # (said as a knob)
              else next if a == b
              end

              found('track', name, "#{(path ? "#{name}/#{path}" : name).to_sym.inspect} comes back as #{Array(b).join(' or ').then { |t| t.empty? ? 'nothing' : t }}, not #{Array(a).join(' or ')}")
            }
          end

          def shown(v, of) = v.nil? ? 'without one' : "#{'at ' if v.is_a?(Numeric)}#{v}#{" #{of['unit']}" if of['unit'] && v.is_a?(Numeric)}"

          def field(f) = f == 'value' || f == 'there' ? '' : "'s #{f.delete_suffix(':')}"

          def label(kind, name)
            case kind
            when 'knob' then name.to_sym.inspect
            when 'cable' then "the cable on #{name.sub(/ \d+\z/, '').to_sym.inspect}"
            when 'setting', 'master' then "the #{kind == 'master' ? 'master' : name}"
            when 'controller' then name
            else "#{kind} #{name.to_sym.inspect}"
            end
          end

          def line(kind, name, f, value)
            return nil if value.nil?

            case [kind, f]
            when %w[knob value], %w[knob follows] then "turn #{name.to_sym.inspect}, #{value.is_a?(String) && f == 'value' ? value.to_sym.inspect : value.to_s.sub(/\Aknob (.*)\z/) { $1.to_sym.inspect }}"
            when %w[send level] then "turn #{name.to_sym.inspect}, #{value}"
            when %w[setting value] then "tuning a4: #{value}" if name == 'tuning'
            when %w[send muted] then "#{value ? 'mute' : 'unmute'} #{name.to_sym.inspect}"
            end
          end

          def found(kind, name, text, line = nil)
            Finding.new(about: %w[setting master controller].include?(kind) ? name : name.sub(/ \d+\z/, '').to_sym.inspect, text: text, line: line)
          end
        end
      end
    end
  end
end

require 'stringio'

# Undo fuzz: `undo` puts everything back, and `redo!` everything on again
# (spec/lib/mb/sound/undo_fuzz_spec.rb).  A song of two tracks, two buses, and
# two scenes is typed at random, with undo and redo! among the lines, several
# steps deep.  Nothing here knows what a line should do: after each line all
# there is to see of the session is noted (.look), and undo has to bring back
# what was noted before it, redo! what was noted after it.
#
# What is noted is the set's code (as saved), and what sounds:
#
# - :code     the saved set
# - :tracks   what a track's line says that no code shows, and its clip playing
#             or not
# - :sound    each player: how many there are of it, the clip it plays, the
#             notes on now, its output's level over the last bar
# - :mix      levels, pans, mutes, solos, holds, arms, routes, sends, cables
#
# and beside those:
#
# - :raised   undo, or redo!, raises or warns
# - :clip     an instrument typed without a clip plays the one the track had,
#             through a plain sound typed between too
# - :step     a line that changes what is noted makes a step (but one that
#             defines something new: DEFINES), and one that is refused
#             changes nothing
#
# Each line plays to the same place in a bar, so notes and levels compare.
# Some lines are typed right before the next, inside the bar they wait for:
# nothing is noted between.
#
# Some lines have a bar to come (.timed): `resume`, `untrack`, `unbus`, `outro`,
# and one that is canceled, put back, and taken back; and blocks wait for bars
# far off, which `cancel` and `outro` take out.
#
# KNOWN lists what isn't a fault, or is one that is written down.
module UndoFuzz
  BPM = 480
  RATE = 48_000
  BUFFER = 800
  BAR = RATE * 60 * 4 / BPM
  # Where in a bar each look is taken, between two of the clips' edges.
  AT = 4/10r
  # The bars played after each line: a launch's bar, a fade, and a whole one heard.
  BARS = 3
  # The words a history starts with, before any undo.
  SETUP = 8
  # Marks a line typed right before the next one, in a failure's lines.
  QUICK = ' # (quick)'
  # Ends a line with a bar to come.
  TIMED = ' in: 1'.freeze
  # The part of a level that may differ (free oscillators beat).
  LEVEL_TOLERANCE = 0.25

  Failure = Struct.new(:seed, :relation, :word, :step, :line, :detail, :lines) do
    def to_s
      "seed #{seed}: #{relation} after #{word} of `#{line}` (line #{step}):\n  #{detail}\n  lines:\n    #{lines.join("\n    ")}\n  (FUZZ_SEED=#{seed} repeats it)"
    end
  end

  # (no note in common: two tracks on one pitch cancel by turns)
  RIFFS = {
    x: ['seq(A2, R, C3, E3).n8.loop', 'seq(E2, G2, A2, D3).n4.loop', 'seq(C3).n1.loop'],
    y: ['seq(As2, R, Cs3, Fs3).n8.loop', 'seq(Fs2, Gs2, As2, Ds3).n4.loop', 'seq(Cs3).n1.loop'],
  }.freeze
  SOUNDS = [
    ->(n, r, o) { "track :#{n}, #{r}, L.inst.acid#{o}" },
    ->(n, r, o) { "track :#{n}, #{r}, L.inst.house_bass#{o}" },
    ->(n, r, o) { "track(:#{n}, #{r}#{o}) { |c| c.synth { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.8, 0.02) } * 0.2 }" },
    ->(n, r, o) { "track(:#{n}, #{r}#{o}) { |c| c.tone.saw.lp4(700) * 0.1 }" },
    # (notes that both tracks play: a clip, an arpeggio; :y higher, as two
    # synths on the same notes are as loud as their phases have it)
    ->(n, r, o) { "track(:#{n}, #{r}#{o}) { |_| $undo_fuzz_clip#{'.transpose(7)' if n.to_s == 'y'}.synth { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.8, 0.02) } * 0.2 }" },
    ->(n, r, o) { "track(:#{n}, #{r}#{o}) { |_| $undo_fuzz_arp#{'.transpose(7)' if n.to_s == 'y'}.synth { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.8, 0.02) } * 0.2 }" },
    ->(n, _r, o) { "track :#{n}, #{n.to_s == "y" ? 277 : 220}.hz.saw.lp4(900).at(0.1)#{o}" },
  ].freeze
  OPTIONS = {
    'level' => ['-6.db', '-12.db', '0.db'], 'pan' => %w[-0.5 0.3 0], 'lead' => %w[1.n8 nil], 'nudge' => %w[5.ms nil],
    'fade' => %w[0.5 0], 'q' => %w[1 2], 'clock' => %w[3/2r nil], 'to' => [':dub', ':master'],
    'send' => ['{ verb: -6.db }', '{ dub: -9.db }', '{ verb: -3.db, dub: -12.db }', '{}'], 'pre_send' => ['{ verb: -8.db }'],
    'trigger' => %w[true false], 'fx' => ['->(s) { s.lp4(1500) }', '->(s) { s * 0.5 }', ':off'],
  }.freeze
  KNOBS = %w[level level pan cutoff cutoff lp4/cutoff fx/lp4/cutoff].freeze

  # Tempos that a line sets while moves in bars go on (near BPM: #settle counts
  # its bars).
  TEMPOS = [BPM * 9 / 10, BPM * 11 / 10, BPM].freeze

  # { kind of line => ->(rng, name) a line } (+name+ :x or :y)
  LINES = {
    # (tried in an instrument's place: the next `sound` has its clip again)
    plain: ->(_r, n) { SOUNDS.last.call(n, nil, '') },
    track: ->(r, n) { SOUNDS.sample(random: r).call(n, RIFFS[n.to_sym].sample(random: r), UndoFuzz.options(r)) },
    sound: ->(r, n) { "track :#{n}, #{['L.inst.acid', 'L.inst.house_bass', 'L.inst.sine_sub'].sample(random: r)}" },
    bg: ->(r, n) { ["bg :#{n}", "bg :#{n}, #{RIFFS[n.to_sym].sample(random: r)}", "bg :#{n}, #{RIFFS[n.to_sym].sample(random: r)}, on: :now"].sample(random: r) },
    stop: ->(r, n) { ["stop :#{n}, fade: 0", "stop :#{n}, fade: 0.25", "stop :#{n}, fade: 1", "stop :#{n}, ring: true"].sample(random: r) },
    fx: ->(r, n) { "fx :#{n}, #{['->(s) { s.lp4(1200) }', '->(s) { s.delay(0.05, feedback: 0.2, wet: 0.4) }', '->(s) { s * 0.6 }', ':off'].sample(random: r)}" },
    bus: ->(r, _) { ['bus(:verb) { |b| b.lp4(2000) }', 'bus(:verb) { |b| b * 0.5 }', 'bus(:dub) { |b| b.delay(0.05, wet: 0.5) }', 'bus(:dub, to: :verb) { |b| b * 0.8 }', 'bus :verb, to: :master'].sample(random: r) },
    unbus: ->(r, _) { "unbus :#{%w[verb dub].sample(random: r)}" },
    feed: ->(r, n) { ["feed :#{n}, :verb, #{['-6.db', '-14.db', 'false'].sample(random: r)}", "feed :#{n}, :dub, -8.db", 'feed :dub, :verb, -10.db', "unfeed :#{n}, :verb"].sample(random: r) },
    wire: ->(r, n) { "wire :\"#{n}/#{KNOBS.sample(random: r)}\", #{['1.bars.lfo', '0.5.bars.lfo.at(0..1)', ':velocity', ':gate'].sample(random: r)}, #{%w[0.2 0.4].sample(random: r)}" },
    unwire: ->(r, n) { "unwire :\"#{n}/#{KNOBS.sample(random: r)}\"" },
    cable: ->(r, n) { "#{%w[mute unmute unwire].sample(random: r)} :\"#{n}/#{%w[level pan cutoff].sample(random: r)}/lfo\"" },
    send_name: ->(r, n) { ["mute :\"#{n}>verb\"", "unmute :\"#{n}>verb\"", "unwire :\"#{n}>verb\"", "turn :\"#{n}>verb\", 0.3"].sample(random: r) },
    turn: ->(r, n) {
      v = ['0.7', '900.hz', '0.2', '1.bars.lfo.at(0.2..0.9)', '0.5, over: 0.5', '0.3, over: 1'].sample(random: r)
      "turn :\"#{n}/#{KNOBS.sample(random: r)}\", #{v}"
    },
    tempo: ->(r, _) { ["tempo #{TEMPOS.sample(random: r)}", "tempo #{TEMPOS.sample(random: r)}, over: 0.5"].sample(random: r) },
    voices: ->(r, n) { "turn :\"#{n}/voices\", #{['1', '2', '6', '12', '1.bars.lfo.at(2..5)'].sample(random: r)}" },
    level: ->(r, n) { ["level :#{n}, -9.db", "pan :#{n}, 0.4", "level :#{n}, 1.bars.lfo.at(0.2..0.9)"].sample(random: r) },
    link: ->(r, _) { ['link :"x/level", :"y/level"', 'link :"x/cutoff", :"y/cutoff"', 'turn :"y/level", 0.6'].sample(random: r) },
    scene: ->(r, _) { ["scene :a, x: :on, y: :off", "scene :a, x: #{RIFFS[:x].sample(random: r)}, y: :on", 'scene :b, x: :off, y: :on', "scene :b, y: #{RIFFS[:y].sample(random: r)}, others: :keep", 'scene :b, x: :on, "x/level": 0.4'].sample(random: r) },
    go: ->(r, _) { "go :#{%w[a b].sample(random: r)}" },
    mute: ->(r, n) { "#{%w[mute unmute solo unsolo].sample(random: r)} :#{n}" },
    hold: ->(r, n) { "#{%w[hold unhold].sample(random: r)} :#{n}" },
    untrack: ->(_r, n) { "untrack :#{n}" },
    snap: ->(r, _) { ['snap :one', 'recall :one'].sample(random: r) },
    master: ->(r, _) { ['master { |m| m.lp4(6000) }', 'master { |m| m * 0.7 }', 'master :quiet'].sample(random: r) },
    knob: ->(r, _) { ['knob :own, 0.5', 'turn :own, 0.8'].sample(random: r) },
  }.freeze
  WEIGHTS = { track: 5, sound: 3, plain: 2, bg: 3, fx: 2, turn: 2, wire: 2, feed: 2, go: 2, scene: 2 }.freeze

  # Kinds of line whose first word of a thing (a new track, scene, bus, knob, or
  # snapshot) is no step: `untrack` and its like take that back.
  DEFINES = %i[track sound plain bus scene knob snap master block].freeze

  # (the lines whose name says that only the rest of the session is odd after)
  Known = Data.define(:why, :relation, :applies) do
    def match?(f) = (relation.nil? || relation == f.relation) && applies.call(f)
  end
  KNOWN = [
    # (known-bugs.md, "Line 1201 waits for its bar, turn the cutoff to 1500 ...";
    # one waiting line would replace it)
    Known.new('a turn on a track whose new line waits', :code, ->(f) {
      f.lines.each_cons(2).any? { |a, b| a.end_with?(QUICK) && a.start_with?('track') && b.match?(/\A(turn|link) /) } && f.detail.match?(/knob :"[xy]|link/)
    }),
    # (known-bugs.md, "mute on a send while a line that drops it waits")
    Known.new('a send muted while its line waits', :code, ->(f) { f.detail.match?(/mute :"[xy]>/) && f.lines.any? { |l| l.end_with?(QUICK) } }),
    # (known-bugs.md, "`redo!` of a line that makes a trigger track plain")
    Known.new("redo! without a trigger track's sends", nil, ->(f) { f.word == 'redo!' && f.detail.match?(/send|routes/) && f.lines.any?(/trigger: true/) }),
    # (known-bugs.md, "a line that gives a track lead: while its `bg` waits")
    Known.new('a lead: given while a start waits', nil, ->(f) {
      f.lines.each_cons(2).any? { |a, b| a.end_with?(QUICK) && a.match?(/\A(bg|go) /) && b.match?(/\Atrack.*, lead: 1/) }
    }),
    # (known-bugs.md, "A linked number ends at another line's"; a follower's
    # cutoff is heard before it is seen)
    Known.new('a linked cutoff after several steps', nil, ->(f) {
      f.lines.any?(%r{\Alink :"x/cutoff"}) && f.lines.count { |l| l.match?(/\A(undo|redo)/) } > 1 && f.detail.match?(%r{cutoff|\Achannel \d: level})
    }),
    # (known-bugs.md, "a knob's curve is gone after two undos over a waiting line")
    Known.new('a curve lost under a waiting line of the same instrument', :code, ->(f) {
      f.detail.match?(/\Agone: knob [^|]*curve: :exp/) && f.lines.each_cons(2).any? { |a, b| a.end_with?(QUICK) && a.match?(/\Atrack .*L\.inst\./) && b.start_with?('bg ') }
    }),
  ].freeze

  module_function

  def options(rng)
    OPTIONS.to_a.sample(rng.rand(0..2), random: rng).map { |k, v| ", #{k}: #{v.sample(random: rng)}" }.join
  end

  # The words of history +seed+: lines, and :undo and :redo.
  def words(seed, length: 12)
    rng = Random.new(seed)
    kinds = LINES.keys.flat_map { |k| [k] * (WEIGHTS[k] || 1) }
    start = %w[x y].map { |n| [:track, SOUNDS.sample(random: rng).call(n, RIFFS[n.to_sym].sample(random: rng), options(rng))] }
    start.unshift([:bus, 'bus(:verb) { |b| b * 0.5 }'], [:bus, 'bus(:dub) { |b| b * 0.5 }'])
    start += rng.rand < 0.4 ? [] : ["scene :a, x: :on, y: #{RIFFS[:y].sample(random: rng)}", 'scene :b, x: :off, y: :on, "x/level": 0.4'].map { |l| [:scene, l] }
    start += %w[x y].select { rng.rand < 0.6 }.map { |n| [:bg, "bg :#{n}"] }
    start + Array.new(length) {
      k = kinds.sample(random: rng)
      [k, LINES[k].call(rng, %w[x x y].sample(random: rng))]
    }
  end

  # +words+ with a bar to come here and there, drawn apart: without them history
  # +seed+ is what it was before.
  def timed(words, seed)
    rng = Random.new(seed + 7)
    words.each_with_index.flat_map { |(kind, line), i|
      line = "#{line}, in: 1" if %i[untrack unbus].include?(kind) && rng.rand < 0.6
      more = []
      if i >= SETUP && rng.rand < 0.4
        n = %w[x y].sample(random: rng)
        more = [[:resume, "resume :#{n}, fade: 0, in: 1"], [:outro, 'outro fade: 0, in: 1'], [:cancel, OUTRO_AND_BACK], *BLOCKS.map { |b| [:block, b] }, [:cancel, 'cancel']].sample(random: rng).then { |x| [x] }
      end
      more << [kind, line]
    }
  end

  BLOCKS = ['at_bar(900) { nil }', 'every(700) { nil }', 'at_marker(:later) { nil }'].freeze

  # An outro that waits, canceled, waiting again, and taken back: nothing.
  OUTRO_AND_BACK = 'outro at: bar(999); cancel queued: :all, kind: :outro; undo; undo'.freeze

  # Runs history +seed+; returns its first Failure in a list, or none.
  def run_seed(seed, counts: Hash.new(0), known: false)
    f = Run.new(timed(words(seed), seed), seed, counts: counts).failure
    return [] if f.nil?
    return [f] if known || (k = KNOWN.find { |x| x.match?(f) }).nil?

    counts[:"known (#{k.why})"] += 1
    []
  end

  # The failure of the lines +typed+ (a Failure's), or nil.
  def try(typed, seed) = Run.new(typed.map { |l| [l.split(/\W/).first.to_sym, l] }, seed, typed: true).failure

  # Failure +f+ with the lines taken out that it doesn't need.
  def shrink(f)
    lines = f.lines
    [8, 4, 2, 1, 1].each do |size|
      i = lines.length - size
      while i >= 0
        less = lines[0...i] + lines[(i + size)..]
        g = try(less, f.seed) rescue nil
        lines, f = g.lines, g if g && [g.relation, g.word.split.first] == [f.relation, f.word.split.first]
        i -= size
        i = [i, lines.length - size].min
      end
    end
    f
  end

  # One session, typed at and looked at.
  class Run
    attr_reader :session, :failure, :typed

    def initialize(words, seed, counts: Hash.new(0), typed: false)
      @seed = seed
      @as_typed = typed
      @counts = counts
      @typed = []
      @rng = Random.new(seed + 1)
      default = MB::Sound::Session.instance_variable_get(:@default)
      live = MB::Sound.live?
      MB::Sound.live = true # (as at the console: a script makes a stopped sound's knobs later)
      MB::Sound.rewind
      MB::Sound.seed(seed)
      @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: BUFFER)
      @session = MB::Sound::Session.new(output: @out, realtime: false, buffer_size: BUFFER, master_gain: 1, raise_errors: true, fade_in: 0, fade_out: 0)
      @was_bpm = @session.transport.bpm
      @session.transport.bpm = BPM # (the one that `1.bars` reads)
      MB::Sound::Session.instance_variable_set(:@default, @session)
      @looks = [] # ([undo depth => look], by the number of steps there are)
      @lines = {} # (the line that made step n)
      say('$undo_fuzz_clip = seq(C3, E3, G3, B3).n8.loop.notes; $undo_fuzz_arp = seq([C4, E4, G4]).n1.loop.notes.arp(:up, 16)')
      @clips = {} # ({ track => the clip its instrument had last, as Ruby })
      catch(:failed) { walk(words) }
    ensure
      @session&.close
      MB::Sound::Session.instance_variable_set(:@default, default)
      MB::Sound.live = live
      @session&.transport&.reset_tempo(@was_bpm) if @was_bpm
      MB::Sound.rewind
    end

    private

    def walk(words)
      settle
      note_look
      words.each_with_index do |(kind, line), i|
        next(step(line)) if %i[undo redo].include?(kind)

        next(line(kind, line.delete_suffix(QUICK), quick: line.end_with?(QUICK))) if @as_typed

        # (one with a bar to come is a step where it lands)
        quick = i >= SETUP && @rng.rand < 0.2
        line(kind, line, quick: quick && !line.end_with?(TIMED))
        next if i < SETUP

        back(1 + @rng.rand(3)) if @rng.rand < 0.35
      end
      back(@session.undo_steps.length) unless @as_typed
    end

    # Goes back +count+ steps, and on again (all of them, or some).
    def back(count)
      count = [count, @session.undo_steps.length].min
      count.times { step('undo') }
      ahead = [@rng.rand(0..count + 1), @session.redo_steps.length].min
      ahead.times { step('redo!') }
    end

    # Types +line+; a +quick+ one has the next typed before its bar.
    def line(kind, line, quick: false)
      before = @session.undo_steps.length
      was = @looks[before]
      @typed << "#{line}#{QUICK if quick}"
      error = say(line)
      settle unless quick
      take_back_lines!
      depth = @session.undo_steps.length
      now = look unless quick
      keeps_clip!(line) unless error
      if depth <= before
        # (a line that is refused, or says that there is nothing to do)
        seen = was && now
        d = seen ? differs(was, now) : DEFINES.include?(kind)
        fail!(:step, 'a refusal', "#{line}` (`#{error.message.lines.first.to_s.chomp[0, 200]}", d) if d && error && seen
        fail!(:step, 'no step', line, d) if d && seen && !DEFINES.include?(kind)
        @counts[error ? :refused : (d ? :defined : :nothing)] += 1
        # (what was there before can't be told from what is to come back)
        (@looks, @defined = Array.new(before) << now, before) if d && !(error && !seen)
        return
      end
      @counts[kind] += 1
      @looks = @looks.first(before + 1)
      (before + 1...depth).each { |k| @looks[k] = nil }
      @looks[depth] = now
      (before + 1..depth).each { |k| @lines[k] = line }
    end

    # An outro waits on where nothing plays, since the clock stands: `undo` takes
    # it back, and is no step.  Neither is a redo of one.
    def take_back_lines!
      depth = @session.undo_steps.length
      until @session.later_lines.empty?
        say('undo')
        fail!(:step, 'undo', 'a line that waits', "#{depth} steps, then #{@session.undo_steps.length}") unless @session.undo_steps.length == depth
      end
      @session.instance_variable_get(:@redo_stack).reject! { |st| st.waited || st.label.include?('queued: :all') }
    end

    # A block typed last (`every`, `at_bar`, `at_marker`) is what `undo` takes back
    # first, and is no step either; `redo!` has it wait again.
    def take_back_blocks!
      while @session.send(:last_typed_line)
        depth = @session.undo_steps.length
        was = waiting
        %w[undo redo! undo].each do |w|
          say(w)
          fail!(:step, w, 'a block typed last', "#{depth} steps, then #{@session.undo_steps.length}; #{was} waited, now #{waiting}") unless
            @session.undo_steps.length == depth && waiting.length == was.length - (w == 'undo' ? 1 : 0)
        end
        @counts[:block_back] += 1
        @looks[depth] = nil
        @session.instance_variable_get(:@redo_stack).reject!(&:waited)
      end
    end

    def waiting = @session.scheduled.map(&:to_s) + @session.markers.waits.map(&:to_s)

    def step(word)
      take_back_blocks! if word == 'undo'
      from = @session.undo_steps.length
      return if (word == 'undo' ? @session.undo_steps : @session.redo_steps).empty?

      line = word == 'undo' ? @lines[from] : @lines[from + 1]
      @typed << word
      error = say(word)
      fail!(:raised, word, line, "#{error.class}: #{error.message.lines.first(3).join}") if error
      settle
      depth = @session.undo_steps.length
      fail!(:step, word, line, "#{from} steps, then #{depth}") unless depth == from + (word == 'undo' ? -1 : 1)
      @counts[word.to_sym] += 1
      note_clips(anew: true)
      # (what was defined since goes with an undo to before it, and no step has it)
      if @defined && depth < @defined
        @looks.fill(nil, @defined..)
        @defined = depth
      end
      return if @looks[depth].nil?

      now = look
      if (d = differs(@looks[depth], now))
        fail!(d[0], word, line, d)
      end
    end

    def fail!(relation, word, line, detail)
      relation, detail = detail if detail.is_a?(Array)
      @failure = Failure.new(seed: @seed, relation: relation, word: word, step: @typed.length, line: line, detail: detail, lines: @typed.dup)
      throw :failed
    end

    # An instrument typed without a clip (`track :x, L.inst.acid`): the track
    # has the clip it had.
    def keeps_clip!(line)
      name = line[/\Atrack :(\w), L\.inst\.\w+\z/, 1]&.to_sym
      has = name && @session.arrangement.tracks[name].clip&.to_ruby
      fail!(:clip, 'a line', line, "had #{@clips[name]}, now #{has.inspect}") if name && @clips[name] && has != @clips[name]
      note_clips
    end

    # (a plain sound has none, which says nothing of the one before, but where
    # undo brought it back: +anew+)
    def note_clips(anew: false)
      list = @session.arrangement.tracks
      @clips.keep_if { |n, _| list.key?(n) && !(anew && list[n].clip.nil?) }
      list.each { |n, t| @clips[n] = t.clip.to_ruby if t.clip }
    end

    def note_look = @looks[@session.undo_steps.length] = look

    # Types +line+; returns the error it raised, or nil.
    def say(line)
      said = quiet { MB::Sound::Session.with_context(session: @session) { MB::Sound::Take.console_binding.eval(line) } }
      # (refused at the console: said, not raised)
      said[/^.*\(live mode: ignored\)/]&.then { |t| ArgumentError.new(t.gsub(/\e\[[0-9;]*m/, '')) }
    rescue StandardError => e
      e
    end

    def quiet
      out, err = $stdout, $stderr
      $stdout = $stderr = said = StringIO.new
      yield
      said.string
    ensure
      $stdout, $stderr = out, err
    end

    # Plays until all has landed and faded, to AT in a bar.
    def settle
      quiet do
        (BARS * BAR / BUFFER).times { @session.process_buffer }
        # (the timeline stands still while nothing plays: it never gets there, and
        # two of five waits were such, two bars each)
        (2 * BAR / BUFFER).times {
          break if (@session.now % 1 - AT).between?(0, @session.transport.whole_notes_per_frame(RATE) * BUFFER)
          was = @session.now
          @session.process_buffer
          break if @session.now == was
        }
      end
    end

    def differs(was, now)
      was.each do |relation, a|
        b = now[relation]
        next if a == b

        if relation == :levels
          next if a.empty? || b.empty?

          name, x = a.find { |k, v| (v - (b[k] || 0)).abs > [LEVEL_TOLERANCE * [v, b[k] || 0].max, 1e-3].max }
          name, x = b.reject { |k, _| a.key?(k) }.find { |_, v| v > 1e-3 }&.then { |k, _| [k, 0.0] } if name.nil?
          next if name.nil?
          return [:sound, "#{name}: level #{x.round(4)}, now #{(b[name] || 0).round(4)}"]
        end
        return [relation, a.is_a?(Array) ? lines_differ(a, b) : hash_differs(a, b)]
      end
      nil
    end

    def lines_differ(a, b)
      "gone: #{(a - b).first(4).join(' | ')[0, 500]}\n  new:  #{(b - a).first(4).join(' | ')[0, 500]}"
    end

    def hash_differs(a, b)
      (a.keys | b.keys).reject { |k| a[k] == b[k] }.first(4).map { |k| "#{k}: #{a[k].inspect[0, 250]}, now #{b[k].inspect[0, 250]}" }.join("\n  ")
    end

    # All there is to see of the session.
    def look
      { code: code, tracks: tracks, mix: mix, sound: sound, levels: levels }
    end

    # Lines that say nothing: a new bus that was undone stays, with nothing in
    # it, and a fader made since stands where it would without a line.
    PLAIN = [/\Abus :\w+, to: :master\z/, %r{\Aknob :"\w+/(level|auto)", .*\.at\(1\.0\)\z}, %r{\Aknob :"\w+/pan", .*\.at\(0\.0\)\z}].freeze

    def code
      text = nil
      quiet { text = MB::Sound::GraphIO.dump(@session.arrangement, name: 'fuzz') }
      text.lines.map(&:chomp)
          .reject { |l| l.empty? || l.start_with?('#', 'graph ') || PLAIN.any? { |x| x.match?(l) } }
          .map { |l| in_any_order(l) }.sort
    rescue StandardError => e
      ["not saved: #{e.class}: #{e.message.lines.first}"]
    end

    # (tracks playing and a line's sends are listed as they came; and a glide's
    # last thousandth is on its way)
    def in_any_order(line)
      line = line.gsub(/\d+\.\d{6,}/) { |v| v.to_f.round(v.to_f > 10 ? 0 : 3).to_s }
      return line.split(/,? /).sort.join(' ') if line.start_with?('playing ')

      line.gsub(/end: \{ (.*?) \}/) { "end: #{$1.split(', ').sort}" }
    end

    def tracks
      arr = @session.arrangement
      arr.tracks.to_h { |n, t|
        [n, { lead: t.lead, nudge: t.nudge, fade: t.fade, q: t.q, clock: t.clock&.to_s, clip: arr.clip_playing?(n), clip_text: (t.clip.to_ruby rescue nil), sound: !t.patch.nil?, fx: !t.fx.nil? }]
      }
    end

    def mix
      s = @session
      strip = s.strip_info
      # (a knob is made as it is first asked for, and one of a graph that has yet
      # to play isn't there: only one that says something is noted)
      knobs = s.knobs.reject { |n, k| (k.cables.empty? && k.mode != :follow) && at_rest?(n, k) }.to_h { |n, k| [n, [value_of(k), k.cables.map { |c| [c.name, c.muted?, c.amount_text] }]] }
      { muted: strip[:muted].sort, soloed: strip[:soloed].sort, held: s.held_tracks.sort, routes: s.routes.reject { |_, x| x == { to: :master, send: {} } }, bus_sends: s.bus_sends, buses: s.bus_definitions.select { |_, (block, to)| block || to != :master }.keys.sort,
        links: s.links, waits: s.scheduled.map(&:to_s) + s.markers.waits.map(&:to_s), scene: s.arrangement.current_scene, scenes: s.arrangement.scenes.keys }.merge(knobs)
    end

    def at_rest?(name, k)
      word = name.to_s[%r{\A[^/]+/(level|pan)\z}, 1]
      v = k.latest_value.to_f
      return v == 1 if word == 'level'
      return v == 0 if word == 'pan'

      was = MB::Sound::Arrangement::TrackKnobs.written_value(k)
      (v - (was || k.spec.default).to_f).abs < 1e-6
    end

    def value_of(k)
      k.mode == :follow ? 'follows' : k.latest_value.to_f.round(5)
    end

    def current
      @session.instance_variable_get(:@players).values.select(&:current?)
    end

    # (a clip launched on a muted track waits in its source until that is read)
    def sound
      current.group_by(&:name).to_h { |n, list|
        [n, list.map { |p|
          p.timeline_nodes.grep(MB::Sound::MIDI::ClipSource).map { |c| [(c.pending_clip || c.clip).to_s, c.clip.clocking || quiet?(n) ? nil : (c.instance_variable_get(:@sounding) || {}).to_a.sort] }.sort_by(&:to_s)
        }]
      }
    end

    # (what isn't heard sleeps, its last notes noted as on)
    def quiet?(name)
      strip = @session.strip_info
      strip[:muted].include?(name) || @session.held_tracks.include?(name) || (strip[:soloed].any? && !strip[:soloed].include?(name))
    end

    # The level of the whole mix over the last bar; none where a clip on a clock
    # of its own is elsewhere in its loop each time.
    def levels
      return {} if @session.instance_variable_get(:@players).size > current.size # (a tail: a drone's ends when it does)
      return {} if current.any? { |p| p.timeline_nodes.grep(MB::Sound::MIDI::ClipSource).any? { |c| c.clip.clocking } }

      @out.captured.first(2).each_with_index.to_h { |c, i|
        a = Numo::DFloat.cast(c)[-BAR..]
        ["channel #{i}", Math.sqrt((a**2).mean)]
      }
    end
  end
end

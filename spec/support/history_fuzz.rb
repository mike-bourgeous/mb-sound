# History fuzz: random sessions on one track, compared as state, never as
# sound (spec/lib/mb/sound/history_fuzz_spec.rb).  A history is a list of
# console lines (a new instrument, kit, or patch block, the same line
# again, turns typed and by hand, live cables, `update!`, `revert`, refused
# lines, `undo`, `redo!`, `untrack`, stops and starts, turns in bars and
# tempos), some typed inside
# the bar another line waits for.
#
# What should be there afterward comes from a small model (Model) rather
# than from the library: each sound keeps what was done to it (its edits,
# its definition, its cables), a line acts on the sound the lines before it
# made, a hand on the one heard, and undo goes back one line.  What a line
# alone makes (every knob, its value, kind, range, and path) is read from a
# Session that ran nothing else (.fresh).  So the relations are:
#
# - :state    once everything has landed, the track's knobs, their values,
#             kinds, ranges, written and defined numbers, paths, and cables
#             are the model's; nothing of an earlier sound is left
# - :refused  a line that raises changes nothing, a live cable's voices
#             included
# - :voices   a live cable is wired to the voices of graphs that play or
#             that undo holds, no others
# - :heard    while a new sound waits for its bar, the one playing keeps its
#             numbers, and its knobs take what they took; once nothing waits,
#             the newest is the one that plays
# - :reach    and each of them is still there to turn
# - :saved    the set saved then, loaded in another Session, is the same
# - :replayed the take's lines, replayed, end the same
# - :raised   a line that should work does
#
# Some stops are an `outro` with a bar to come (TIMED), and one line more is
# typed before it lands: it does at its bar what the model says then.
#
# What is known not to hold is in KNOWN.
#
# A failure is shrunk (steps dropped while the same relation still fails)
# and printed as the lines to type.
#
#   FUZZ_SEED=12 bundle exec rspec spec/lib/mb/sound/history_fuzz_spec.rb
#   FUZZ=200 bundle exec rspec spec/lib/mb/sound/history_fuzz_spec.rb
#
# A new way to change a track's sound appends to OPS and Model.
module HistoryFuzz
  RIFF = 'seq(A2, C3, E3).n8.loop'.freeze
  BEAT = "grid(16, kick: 'x...x...', snare: '..x.').loop".freeze

  # The lines that give the track a sound.  Between them: times in seconds
  # and as tempo lengths under one path, panels that share names with
  # different ranges, envelopes in different places, build knobs, kits.
  SOUNDS = {
    init: "track :x, #{RIFF}, L.inst.init",
    acid: "track :x, #{RIFF}, L.inst.acid",
    house_bass: "track :x, #{RIFF}, L.inst.house_bass",
    jungle_keys: "track :x, #{RIFF}, L.inst.jungle_keys",
    ladder_lead: "track :x, #{RIFF}, L.inst.ladder_lead",
    scan_pad: "track :x, #{RIFF}, L.inst.scan_pad",
    pulse_bass: "track :x, #{RIFF}, L.inst.pulse_bass",
    acid_with: "track :x, #{RIFF}, L.inst.acid.with(cutoff: 500, env: { decay: 2.0 })",
    tr909: "track :x, #{BEAT}, L.kit.tr909",
    tr808: "track :x, #{BEAT}, L.kit.tr808",
    block_inst: "track(:x, #{RIFF}) { |c| L.inst.pulse_bass.(c) }",
    block_a: "track(:x, #{RIFF}) { |c| c.synth { |v| v.hz.saw.lp4(800).named('filter') * v.env(0.01, 0.2, 0.7, 0.2) } }",
    block_b: "track(:x, #{RIFF}) { |c| c.synth { |v| v.hz.saw.lp4(v.env(0.02, 1.n8, 0.5, 0.2) * 900 + 300).named('filter') * v.amp_env(0.01, 0.2, 0.7, 0.2) } }",
  }.freeze

  KITS = %i[tr909 tr808].freeze

  # Pairs of SOUNDS that are one instrument with other settings: its numbers
  # start again, its cables stay.
  SETTINGS = [%i[acid acid_with], %i[acid_with acid]].freeze

  # Lines that are refused, for a track that has any sound: before the build
  # is over, after it, by the effect insert, and by the routing, once all of
  # it is built.
  REFUSED = {
    with: "track :x, #{RIFF}, L.inst.%s.with(env: { attack: 0.3 }, nothing: { here: 1 })",
    after: "track(:x, #{RIFF}) { |c| c.synth { |v| v.hz.saw.lp4(700) * v.env(0.3, 1.n4, 0.7, 0.2) }.no_such_method }",
    bus: "track :x, #{RIFF}, L.inst.%s, to: :no_such_bus",
    insert: "track(:x, #{RIFF}, fx: ->(s) { s.no_such_effect }) { |c| c.synth { |v| v.hz.saw * v.env(0.3, 1.n4, 0.7, 0.2) } }",
  }.freeze

  # One thing done: +op+ (see OPS), its argument +arg+ (random numbers it
  # draws from: what they name depends on what is there), and the buffers
  # played after it (+gap+; BAR for past the next bar line).
  Step = Struct.new(:op, :arg, :gap)

  # The knobs of SOUNDS that rebuild their track.
  BUILD_KNOBS = %i[x/sync x/tune].freeze

  # How often each is drawn.
  OPS = { swap: 7, again: 2, turn: 5, hand: 3, undo: 6, redo: 4, wire: 3, unwire: 1, mute: 1, update: 1, revert: 1, refuse: 2, untrack: 1, stop: 2, send: 2, arm: 4, tempo: 2 }.freeze

  # A bar is 30 buffers of 800 frames at BPM.
  BPM = 480
  BAR = 36

  # A failed relation: +what+ says what differs, +lines+ the history as
  # typed.
  Failure = Struct.new(:seed, :relation, :what, :lines, :steps, keyword_init: true) do
    def to_s
      "relation #{relation} fails for seed #{seed} (FUZZ_SEED=#{seed}):\n\n#{lines.map { |l| "  #{l}\n" }.join}\n#{what.map { |w| "  #{w}\n" }.join}"
    end
  end

  # A sound the track has or had: the SOUNDS key that made it, and what was
  # done to it since: +values+ and +defined+ ({ knob name => value }), and
  # +cables+ ({ :"x/cutoff/velocity" => [amount, muted, defined] }).  +kin+
  # is the same object for a sound and the same code run again, which keeps
  # its knobs: a turn reaches both.  +knobs+ are the knobs it had when last
  # alone ({ name => knob }).  A redefined block has the sound it was typed
  # over as +base+ and the knob names whose edits it +keeps+: a hand on one of
  # them before the block lands is kept like a hand before the line.
  Sound = Struct.new(:key, :values, :defined, :cables, :kin, :knobs, :base, :keeps) do
    def self.of(key, kin = Object.new) = new(key, {}, {}, {}, kin)
    def kin?(other) = !other.nil? && kin.equal?(other.kin)
    def keeps?(other, name) = !base.nil? && keeps.include?(name) && (base.equal?(other) || base.kin?(other) || base.keeps?(other, name))
  end

  # What the track should be after each line.  +sound+ is the one the lines
  # typed so far made (nil for no track), +heard+ the one playing (by the
  # graph that plays: #note_graphs).  Each
  # undo step is [what takes it back, what does it again], on the very Sound
  # it changed: a turn of a sound that is gone changes only that sound.
  class Model
    # +send+ is the track's send to the bus ([level, muted?], nil for none), and
    # +armed+ true while the keys play it: neither is the sound's, so both
    # stay over another instrument.
    attr_accessor :sound, :heard, :playing, :send, :armed

    # True once the keys have played the track.
    attr_reader :keyed
    attr_reader :undos, :redos

    def initialize
      @undos = []
      @redos = []
      @graphs = {}.compare_by_identity
    end

    # Notes the graphs the last line made in +s+ as the newest sound's, and
    # which one plays.
    def note_graphs(s)
      now = HistoryFuzz.players(s).select { |p| p.name == :x && p.current? }.last&.input
      waiting = s.instance_variable_get(:@changes).select { |c| c.subject == :x }.filter_map(&:graph)
      [*waiting, now].compact.each { |g| @graphs[g] ||= @sound }
      @heard = now && @graphs[now] || @sound
      @heard.knobs = s.knobs if @heard.equal?(@sound) && @heard && s.queued.empty?
    end

    # True while another sound than the newest is heard.
    def waiting? = !@heard.nil? && !@sound.nil? && !@heard.kin?(@sound)

    # (+hand+ is the sound a hand's turn was on, +took+ the one that a new
    # instrument replaced: see #undo)
    def step(back, again, hand: nil, took: nil)
      again.call
      @undos << [back, again, hand, took]
      @redos.clear
    end

    # Goes back one line.  A hand's turn on a sound that has left since comes
    # after the line that replaced it.
    def undo
      left = @undos.reverse_each.take_while { |x| x[2] && !x[2].kin?(@heard) && !x[2].kin?(@sound) }.reverse
      left.each do |x|
        i = @undos.rindex { |y| y[3]&.kin?(x[2]) } or next
        at = @undos.index { |y| y.equal?(x) }
        @undos.insert(i, @undos.delete_at(at)) if i < at
      end
      (s = @undos.pop) && (s[0].call; @redos << s)
    end
    def redo = (s = @redos.pop) && (s[1].call; @undos << s)

    # The track's sound is +new+ from here.  A track's first line is no undo
    # step (undo of `untrack` past one mixes the two sounds: another bug,
    # workbench projects/bug-themes.md).
    def become(new, own: true)
      old = @sound
      if old.nil?
        @sound = new
        @undos.clear
        @redos.clear
        return
      end
      step(-> { @sound = old }, -> { @sound = new }, took: (old if own))
    end

    def play(on)
      was = @playing
      step(-> { @playing = was }, -> { @playing = on })
    end

    def route(to)
      was = @send
      step(-> { @send = was }, -> { @send = to })
    end

    def arm(on)
      was = @armed
      @keyed = true
      step(-> { @armed = was }, -> { @armed = on })
    end

    # Changes key +k+ of +hashes+ (a Sound's, or several's) to +v+ (nil takes
    # it out).
    def set(hashes, k, v, hand: nil)
      list = Array.try_convert(hashes) || [hashes]
      was = list.map { |h| [h, h.key?(k), h[k]] }
      step(-> { was.each { |h, had, old| had ? h[k] = old : h.delete(k) } }, -> { list.each { |h| v.nil? ? h.delete(k) : h[k] = v } }, hand: hand)
    end

    # Replaces what was done to +sound+ whole.
    def replace(sound, values, defined, cables)
      was = [sound.values, sound.defined, sound.cables]
      put = ->(l) { sound.values, sound.defined, sound.cables = l }
      step(-> { put.(was) }, -> { put.([values, defined, cables]) })
    end

    # The same code again, or a block after any sound: named nodes' edits
    # stay where the new code writes the same number, the panel's where its
    # range holds them, unnamed nodes start fresh, and live cables stay on the
    # knobs still there.
    def rerun(key)
      was = HistoryFuzz.fresh(@sound.key)
      now = HistoryFuzz.fresh(key)
      s = Sound.of(key, key == @sound.key ? @sound.kin : Object.new)
      same = ->(n) { (k = now[:knobs][n]) && (o = was[:knobs][n]) && k[:kind] != :role && HistoryFuzz.same?(k[:written], o[:written]) && k[:type] == o[:type] }
      s.values = @sound.values.select { |n, v|
        k = now[:knobs][n]
        next same.(n) unless k && k[:kind] == :panel && was[:knobs][n]&.fetch(:kind) == :panel
        (k[:from]..k[:to]).cover?(v) && !HistoryFuzz.same?(v, was[:knobs][n][:written])
      }
      s.defined = @sound.defined.select { |n, _| same.(n) }
      s.cables = kept_cables(key)
      s.base = @sound
      s.keeps = now[:knobs].keys.select(&same)
      become(s, own: false)
    end

    # The live cables of the newest sound on knobs that SOUNDS +key+ has too.
    def kept_cables(key)
      now = HistoryFuzz.fresh(key)[:knobs]
      @sound.cables.select { |n, _| now.key?(HistoryFuzz.knob_of(n)) }.transform_values(&:dup)
    end

    # The state +sound+ should have (see HistoryFuzz.state), or the state of
    # no track.
    def self.state(sound)
      return EMPTY if sound.nil?

      f = HistoryFuzz.fresh(sound.key)
      knobs = f[:knobs].to_h { |n, k|
        d = sound.defined.fetch(n, k[:defined])
        [n, k.merge(defined: d, value: sound.values.fetch(n, sound.defined.fetch(n, k[:value])))]
      }
      { knobs: knobs, paths: f[:paths], cables: sound.cables, readers: f[:readers] }
    end
  end

  EMPTY = { knobs: {}, paths: {}, cables: {}, readers: {} }.freeze

  module_function

  # --- a Session -------------------------------------------------------

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2,
                               transport: MB::Sound::Sequence::Transport.new(bpm: BPM), raise_errors: true)
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def quiet
    out, err = $stdout, $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    yield
  ensure
    $stdout = out
    $stderr = err
  end

  # Runs console line +code+ in +s+, noted in +take+: typed, or by a hand
  # (UI.run_line).
  def type(s, code, take = nil, hand: false)
    b = @binding ||= MB::Sound::Take.console_binding
    MB::Sound::Session.with_context(session: s) {
      MB::Sound::Session.with_context_fields(hand: (:heard if hand)) { quiet { take ? take.line(code, b, hand: hand) : b.eval(code) } }
    }
  end

  def play(s, buffers) = quiet { buffers.times { s.process_buffer } }

  # Plays until nothing of the track waits for its bar.
  def settle(s)
    play(s, BAR)
    4.times { s.queued.empty? ? break : play(s, BAR) }
    play(s, 2)
  end

  # --- state -----------------------------------------------------------

  def number(v) = v.is_a?(Numeric) && !v.is_a?(Integer) ? (v == 0 ? 0.0 : v.to_f.round(6 - Math.log10(v.abs).ceil)) : v

  def same?(a, b)
    return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)
    (a - b).abs <= 1e-5 * [a.abs, b.abs, 1e-6].max
  end

  # The knob a cable's path rides on.
  def knob_of(cable) = cable.to_s.rpartition('/').first.to_sym

  # Track :x as it is now, once everything has landed: { knobs: { name =>
  # its value, kind of number, range, and what its cell holds }, paths: {
  # path => the knob it turns }, cables: { path => [amount, muted?,
  # defined?] }, readers: which paths a node reads }.
  def state(s)
    own = s.knobs.select { |n, _| n.to_s.start_with?('x/') && !s.track_strip_knob?(n) }
    cables = own.values.flat_map { |k| k.cables.map { |cb| [k, cb] } }
    amounts = cables.map { |_, cb| cb.amount }.grep(MB::Sound::GraphNode::Knob)
    c = s.container?(:x)
    {
      knobs: own.reject { |_, k| amounts.any? { |a| a.equal?(k) } }.to_h { |n, k| [n, knob_state(k)] },
      paths: c ? c.entries.to_h { |p, e| [p, e.knob && (s.knob_named(e.knob.name).equal?(e.knob) ? e.knob.name : :"#{e.knob.name} (gone)")] } : {},
      cables: cables.to_h { |k, cb| [:"#{k.name}/#{cb.name}", [number(cb.amount_value), cb.muted?, !!cb.defined]] },
      readers: {},
    }
  end

  def knob_state(k)
    r = k.range
    c = k.cell
    { value: number(k.latest_value), steps: k.steps?, type: k.spec.param&.type, curve: k.spec.curve,
      from: k.spec.choices? ? r.first : number(r.begin), to: k.spec.choices? ? r.last : number(r.end),
      kind: c&.kind, written: number(c&.written), defined: number(c&.defined) }
  end

  # The state SOUNDS line +key+ makes in a Session of its own.
  def fresh(key)
    (@fresh ||= {})[key] ||= begin
      was = MB::Sound::Session.instance_variable_get(:@default)
      s = session
      type(s, SOUNDS.fetch(key))
      type(s, 'bg :x')
      settle(s)
      state(s)
    ensure
      s&.close
      MB::Sound::Session.instance_variable_set(:@default, was)
    end
  end

  # What differs between states +want+ and +got+, a line each ([] if
  # nothing).
  def differences(want, got, only: %i[knobs paths cables])
    only.flat_map do |part|
      a, b = want[part], got[part]
      (a.keys | b.keys).filter_map do |n|
        next "#{n}: missing (#{part})" unless b.key?(n)
        next "#{n}: left over (#{part}#{part == :paths ? ", turns #{b[n].inspect}" : ''})" unless a.key?(n)

        if part == :knobs
          bad = a[n].keys.reject { |f| same?(a[n][f], b[n][f]) }
          "#{n}: #{bad.map { |f| "#{f} #{b[n][f].inspect}, not #{a[n][f].inspect}" }.join('; ')}" unless bad.empty?
        elsif part == :cables
          "#{n}: #{b[n].inspect}, not #{a[n].inspect}" unless a[n].zip(b[n]).all? { |x, y| same?(x, y) }
        else
          "#{n}: turns #{b[n].inspect}, not #{a[n].inspect}" unless a[n] == b[n]
        end
      end
    end
  end

  # --- histories -------------------------------------------------------

  # The steps of seed +seed+: +quick+ is how often a line is typed inside
  # the last one's bar.
  def steps(seed, length: 8, quick: 0.5, ops: OPS)
    r = Random.new(seed)
    pool = ops.flat_map { |op, n| [op] * n }
    [Step.new(:swap, [r.rand, r.rand], BAR), Step.new(:start, [], BAR)] +
      Array.new(length) { Step.new(pool[r.rand(pool.length)], [r.rand, r.rand, r.rand], r.rand < quick ? r.rand(3) : BAR) }
  end

  # Draws item of +list+ by +x+ (0...1).
  def pick(list, x) = list[(x * list.length).floor]

  # A number for a turn of a knob that is as +k+ (#knob_state): its value
  # and the text typed.
  def turn_value(k, x)
    return nil if k[:type] == :name || k[:type] == :boolean || !k[:from].is_a?(Numeric)
    if k[:type] == :duration
      n = pick([1, 3, 5, 7], x)
      return [n / 16.0, "#{n}.n16"]
    end
    x = 0.2 + 0.6 * x
    v = k[:curve] == :exp ? k[:from] * (k[:to] / k[:from].to_f)**x : k[:from] + (k[:to] - k[:from]) * x
    v = k[:steps] ? v.round.to_f : Float(MB::Sound::GraphNode::Knob.number(MB::M.sigfigs(v, 4)))
    [v, v.inspect]
  end

  # Runs +steps+, checking +relations+ as it goes.  Returns [the lines typed,
  # the failures ([[relation, what], ...])]; stops at the first of
  # +until_+ (a relation) if given.
  #
  # Without +gaps+, where a block typed again shares its knobs with the sound
  # heard (.in_place?), a line that changes the newest sound (EDITS) waits for
  # it to land, one that makes a sound for an undo, and the sound heard isn't
  # looked at.
  def run(steps, relations: RELATIONS, counts: Hash.new(0), until_: nil, gaps: false)
    s = session
    @seen_graphs = nil
    take = MB::Sound::Take.new(session: s)
    m = Model.new
    lines = ['bus(:room) { |b| b * 0.5 }']
    type(s, lines[0], take)
    bad = []
    failed = ->(rel, what) { bad << [rel, what] unless what.empty? }
    blocks = false # (a block was typed since nothing waited)
    timed = nil # (what the line that waits for its bar does to the model there)
    settle = ->(s) { HistoryFuzz.settle(s); timed&.call; timed = nil }

    steps.each do |st|
      if timed
        # (one line in the bar it waits, and that no undo, which would take it back)
        st = st.dup.tap { |x| x.gap = BAR }
        settle.(s) if %i[undo redo stop start untrack].include?(st.op)
      end
      m.note_graphs(s)
      blocks = false unless m.waiting? || !s.queued.empty?
      undoing = s.queued(:x).any? { |e| e.kind == :restore }
      if !gaps && (in_place?(m, s, blocks) && (EDITS.include?(st.op) || SOUNDS_OPS.include?(st.op) && undoing) || %i[again stop untrack].include?(st.op) && undoing ||
                    st.op == :undo && undoing && s.redo_steps.last&.label.to_s.include?('stop') ||
                    %i[update revert stop].include?(st.op) && m.heard && !m.heard.equal?(m.sound) && m.heard.kin?(m.sound))
        lines << '# (to the next bar)'
        settle.(s)
        m.note_graphs(s)
      end
      if st.op == :hand && lands_soon?(s)
        # (a hand's three steps stay on one side of a landing: one that a
        # landing cuts in two is in session/sounds_spec.rb)
        play(s, 6)
        m.note_graphs(s)
      end
      line, act = line_for(st, m, s)
      next if line.nil?
      if TIMED.key?(line) && st.arg[2] < 0.4
        line = TIMED[line]
        counts[:timed] += 1
        timed = act
        act = nil
      end
      next if !gaps && line == 'bg :x' && (s.queued(:x).any? { |e| e.kind == :bg } || !players(s).empty?)
      if !gaps && known_lost?(line, s)
        lines << '# (to the next bar)'
        settle.(s)
        m.note_graphs(s)
        line, act = line_for(st, m, s) # (a hand's: what it is on may have gone)
        next if line.nil?
      end

      next if st.op == :hand && !gaps && in_place?(m, s, blocks)
      if st.op == :hand && m.waiting? && lost?(m, s, line)
        # (the sound heard doesn't have its knob under its name any more)
        failed.(:reach, ["#{line}: #{LOST}"]) if relations.include?(:reach)
        next
      end
      before = nil
      if relations.include?(:refused) && st.op == :refuse
        play(s, 1)
        before = [state(s), voices(s)]
      end
      lines << (st.gap < BAR ? "#{line}   # then #{st.gap} buffer#{'s' unless st.gap == 1}" : line)
      begin
        st.op == :hand ? hand(s, take, line, st) : type(s, line, take)
        raised = nil
      rescue StandardError, ScriptError => e
        raised = e
      end
      if st.op == :refuse
        failed.(:raised, ['the line was not refused']) if raised.nil?
        queue = s.queued.length
        play(s, 1) if before
        # (nothing before it landed in that buffer)
        if before && s.queued.length == queue
          counts[:refused] += 1
          failed.(:refused, differences(before[0], state(s)) + (voices(s) == before[1] ? [] : ["live cables' voices #{before[1]}, then #{voices(s)}"]))
        end
      elsif raised
        counts[:raised] += 1
        failed.(:raised, ["#{raised.class}: #{raised.message.lines.first(2).join.strip}"])
        break
      else
        act&.call
        m.note_graphs(s)
        blocks ||= m.playing && line.start_with?('track(:x')
      end
      @seen_graphs = players(s).map(&:input) + s.instance_variable_get(:@changes).filter_map(&:graph) if SOUNDS_OPS.include?(st.op)

      if relations.include?(:heard) && st.gap > 0 && m.playing && m.heard && !m.heard.equal?(m.sound)
        play(s, 1)
        m.note_graphs(s)
      end
      if relations.include?(:heard) && st.gap > 0 && m.playing && m.heard && !m.heard.equal?(m.sound)
        counts[:heard] += 1
        lost, off = !gaps && in_place?(m, s, blocks) ? [[], []] : heard(m, s).partition { |w| w.end_with?(LOST) }
        lost = [] if !gaps && m.heard.kin?(m.sound) && m.heard.key == m.sound.key # (the same line again: KNOWN)
        failed.(:heard, off)
        failed.(:reach, lost) if relations.include?(:reach)
      end
      if st.gap >= BAR
        settle.(s)
        settled(s, m, relations, counts, failed)
      else
        play(s, st.gap)
      end
      break if until_ && bad.any? { |r, _| r == until_ }
    end

    settle.(s)
    settled(s, m, relations, counts, failed)
    saved(s, m, counts, failed) if relations.include?(:saved) && m.sound
    replayed(s, take, counts, failed) if relations.include?(:replayed)
    [lines, bad]
  ensure
    s&.close
  end

  # Lines that change the newest sound (or stop it, or take it out), and those that make
  # one: see .run's +gaps+.
  EDITS = %i[turn wire unwire mute update revert stop untrack].freeze
  SOUNDS_OPS = %i[swap again refuse].freeze

  RELATIONS = %i[state refused voices heard reach saved replayed raised].freeze

  LOST = 'out of reach while it plays'.freeze

  # Lines and the same with a bar to come (Session::LaterLines).
  TIMED = { 'stop :x, at: :now' => 'outro in: 1, fade: 0' }.freeze

  # Knobs of a voice that a switch read as it builds has on one side only: the
  # track keeps both sides' (turning it back finds them), a fresh one has the
  # side it is on.
  def side_knobs?(m, difference)
    sides = m.sound && m.sound.key.to_s.include?('init') ? %w[osc2/phase osc2/soft_sync] : []
    sides.any? { |x| difference.start_with?("x/#{x}:", "#{x}:") }
  end

  # What isn't built yet, with why.  Another instrument has knobs of its own
  # (Session::Sounds); a patch block typed over a sound that plays, and the
  # same line again, still change that sound in place, so until it lands the
  # two share them.
  # Checked with HISTORY_KNOWN=1 (.run's +gaps+).
  KNOWN = {
    gaps: 'while a block typed over the sound heard waits: a knob only the sound heard has is out of reach; a line that edits the ' \
          'newest sound changes the knob both read; a new sound typed while an undo waits is dropped with the graph it carried from; ' \
          'the same line again typed while an undo waits loses a turn typed since, while it waits itself it loses a turn of a build knob ' \
          'and any knob only a turned switch had made, a new sound that waits starts though `stop` was typed since, so `bg` typed then does nothing and is no undo step, and `update!` or `revert` before it lands acts on both, `stop` keeps numbers a replay lets go; `stop` or `untrack` while an undo brings the ' \
          'track back does nothing to it, and is no undo step; an instrument that waits when its track is untracked plays all the same; ' \
          'a `wire` after undo of a block typed twice reaches voices in no graph until the next line; a turn of `tune` on the 808 names its snare\'s knobs anew; ' \
          'undo of a `stop` and, in the same bar, of the line before it brings back the sound before both',
  }.freeze

  # True while a block typed again and the sound heard share their knobs in
  # model +m+ of session +s+ (KNOWN): +blocks+, one was typed since nothing
  # waited, or the two the model has are one to the Session (an undo or a redo
  # of one waits).  An instrument over a block isn't: it has its own.
  def in_place?(m, s, blocks)
    return false unless m.waiting? || !s.queued.empty?
    blocks || m.waiting? && s.heard_sound(:x).equal?(s.container?(:x)) && [m.heard, m.sound].compact.any? { |x| x.key.to_s.start_with?('block') }
  end

  # True for a turn +line+ of a build knob that the same line typed again starts
  # over at its bar, which session +s+ waits for (KNOWN).
  def known_lost?(line, s)
    name = line[/\Aturn :"([^"]+)"/, 1] and s.queued.any? { |e| e.kind == :turn && e.subject == name.to_sym }
  end

  # The line +st+ types in +s+, and what it does to model +m+ (a Proc run
  # once the line has); nil when there is nothing to do it to.
  def line_for(st, m, s)
    x, y, z = st.arg
    case st.op
    when :start then m.playing || !m.sound ? nil : ['bg :x', -> { m.play(true) }]
    when :send
      return nil if m.sound.nil? || !m.playing
      return ["feed :x, :room, #{pick([0.25, 0.5], x)}", -> { m.route([pick([0.25, 0.5], x), false]) }] if m.send.nil?
      level, muted = m.send
      case pick(%i[turn mute out], x)
      when :turn then ["turn :\"x>room\", #{v = pick([0.125, 0.75], y)}", -> { m.route([v, muted]) }]
      when :mute then ["#{muted ? 'unmute' : 'mute'} :\"x>room\"", -> { m.route([level, !muted]) }]
      else ['unwire :"x>room"', -> { m.route(nil) }]
      end
    when :arm then m.sound && m.playing ? ["#{m.armed ? 'disarm' : 'arm'} :x", -> { m.arm(!m.armed) }] : nil
    when :stop then m.armed ? nil : m.sound ? (m.playing ? ['stop :x, at: :now', -> { m.play(false) }] : ['bg :x', -> { m.play(true) }]) : nil
    when :swap
      key = pick(SOUNDS.keys - [m.sound&.key], x)
      [SOUNDS[key], -> {
        next m.rerun(key) if key.start_with?('block') && m.sound
        s = Sound.of(key)
        s.cables = m.kept_cables(key) if m.sound && SETTINGS.include?([m.sound.key, key])
        m.become(s)
      }]
    when :again then m.sound && [SOUNDS[m.sound.key], -> { m.rerun(m.sound.key) }]
    when :refuse then m.sound && [REFUSED.values[(x * REFUSED.length).floor].then { |l| l.include?('%s') ? format(l, pick(%w[init acid house_bass jungle_keys], y)) : l }, nil]
    when :undo then m.undos.length > 1 ? ['undo', -> { m.undo }] : nil
    when :redo then m.redos.empty? ? nil : ['redo!', -> { m.redo }]
    when :untrack then m.sound && !m.armed && z < 0.5 ? ['untrack :x', -> { untrack(m) }] : nil
    when :update then m.sound && ['update! :x', -> { m.replace(m.sound, {}, m.sound.defined.merge(m.sound.values), m.sound.cables.transform_values { |a, mu, _| [a, mu, true] }) }]
    when :revert
      # (nothing to revert is no undo step)
      return nil if m.sound.nil? || (m.sound.cables.none? { |_, l| !l[2] } && m.sound.values.all? { |n, v| same?(v, m.sound.defined.fetch(n) { fresh(m.sound.key)[:knobs][n][:value] }) })
      ['revert :x', -> { m.replace(m.sound, {}, m.sound.defined, m.sound.cables.select { |_, l| l[2] }) }]
    when :turn, :hand
      # (a hand only while it plays: a take replays a gesture and a line
      # typed after it at one standing position on the same frame, another
      # bug, workbench projects/bug-themes.md)
      on = st.op == :hand ? (m.heard if m.playing) : m.sound
      on or return nil
      names = fresh(on.key)[:knobs].select { |_, k| turn_value(k, 0) }.keys
      # (a build knob rebuilds its tracks: a hand's gesture on one is no turn)
      names -= BUILD_KNOBS if st.op == :hand
      names -= [:'x/tune'] if on.key == :tr808 # (it names the snare's knobs anew: KNOWN)
      # (the panel half of the time: the knobs under the hands)
      panel = names.select { |n| fresh(on.key)[:knobs][n][:kind] == :panel }
      names = panel if z < 0.5 && !panel.empty?
      n = pick(names, x) or return nil
      v, text = turn_value(fresh(on.key)[:knobs][n], y)
      # (the same code run again shares its knobs with the sound heard, but for
      # a number that a waiting undo brings back)
      back = s.queued.any? { |e| e.kind == :restore && e.subject == n }
      both = [on, *([m.sound, m.heard] unless back)].uniq(&:__id__).select { |x| on.kin?(x) || x.keeps?(on, n) }.map(&:values)
      # (a turn in bars, where it has time to arrive)
      text += ', over: 1/2r' if st.op == :turn && st.gap >= BAR && z > 0.6 && !BUILD_KNOBS.include?(n)
      ["turn #{n.inspect}, #{text}", -> { m.set(both, n, v, hand: (on if st.op == :hand)) }]
    when :tempo then ["tempo #{pick([440, 470, 500, 520], x)}#{', over: 1/2r' if y < 0.5}", -> { m.step(-> {}, -> {}) }]
    when :wire
      m.sound or return nil
      names = fresh(m.sound.key)[:knobs].select { |_, k| k[:type] == :number && k[:from].is_a?(Float) && k[:kind] != :panel || k[:kind] == :panel && k[:to].is_a?(Float) }.keys
      names = names.reject { |n| m.sound.cables.keys.any? { |c| knob_of(c) == n } }
      n = pick(names, x) or return nil
      word = y < 0.6 ? 'velocity' : 'lfo'
      return nil if word == 'velocity' && !wireable?(s, n)
      ["wire #{n.inspect}, #{word == 'lfo' ? '0.5.hz.lfo' : ':velocity'}, 0.3", -> { m.set(m.sound.cables, :"#{n}/#{word}", [0.3, false, false]) }]
    when :unwire, :mute
      return nil if m.sound.nil? || m.sound.cables.empty?
      n = pick(m.sound.cables.keys, x)
      a, mu, d = m.sound.cables[n]
      return ["unwire #{n.inspect}", -> { m.set(m.sound.cables, n, nil) }] if st.op == :unwire
      ["#{mu ? 'unmute' : 'mute'} #{n.inspect}", -> { m.set(m.sound.cables, n, [a, !mu, d]) }]
    end
  end

  # `untrack` stops the track and takes everything named under it out, one
  # step.
  def untrack(m)
    old, was, send = m.sound, m.playing, m.send
    m.step(-> { m.sound = old; m.playing = was; m.send = send }, -> { m.sound = nil; m.playing = false; m.send = nil })
  end

  # True if a voice of the sound the last line made reads knob +n+ itself.
  def wireable?(s, n)
    k = s.knob_named(n) or return false
    !s.member_lanes(k).call.empty?
  end

  # True if a change is due within the buffers a hand's turn takes (#hand).
  def lands_soon?(s)
    s.instance_variable_get(:@changes).any? { |c| c.time && c.time <= s.now + s.transport.whole_notes_of(5 * 800 / 48000r) }
  end

  # The knob a hand finds at +n+: the sound heard's.
  def heard_knob(s, n) = s.heard_view { s.knob_named(n) }

  # True if turn line +line+ names a knob that isn't the one the sound heard
  # reads.
  def lost?(m, s, line)
    n = eval(line[/\Aturn (:"[^"]+"|:\w+),/, 1]) # rubocop:disable Security/Eval (a Symbol this file printed)
    k = heard_knob(s, n)
    k.nil? || !(m.heard.knobs.nil? || k.equal?(m.heard.knobs[n]))
  end

  # A hand on the control of `turn` line +line+: three steps a buffer apart,
  # then the line the screen types for them (Session::Knobs#gesture_line).
  def hand(s, take, line, _st)
    name, value = line.match(/\Aturn (:"[^"]+"|:\w+), (.+)\z/).captures
    k = MB::Sound::GraphNode::Knob
    name = eval(name) # rubocop:disable Security/Eval (a Symbol this file printed)
    v = value.end_with?('.n16') ? value.to_f / 16 : value.to_f
    from = heard_knob(s, name).latest_value.to_f
    3.times { |i|
      quiet { MB::Sound::Session.with_context(session: s) { s.preview_turn(name, i == 2 ? v : k.number(from + (v - from) * (i + 1) / 3.0).to_f) } }
      play(s, 1)
    }
    type(s, s.gesture_line(name), take, hand: true)
  end

  # What is wrong with the sound heard in +s+ while another waits: its knobs
  # should be as model +m+ has them.
  def heard(m, s)
    want = Model.state(m.heard)
    want[:knobs].filter_map do |n, k|
      kn = heard_knob(s, n) or next "#{n}: #{LOST}"
      next "#{n}: #{LOST}" unless m.heard.knobs.nil? || kn.equal?(m.heard.knobs[n])
      now = knob_state(kn)
      bad = %i[type from to].reject { |f| same?(k[f], now[f]) }
      # (a build knob's turn lands with its rebuild)
      bad << :value unless same?(k[:value], number(kn.value)) || kn.mode == :ramp || BUILD_KNOBS.include?(n)
      "#{n} (heard): #{bad.map { |f| "#{f} #{(f == :value ? number(kn.value) : now[f]).inspect}, not #{k[f].inspect}" }.join('; ')}" unless bad.empty?
    end
  end

  # The Session's own list of what plays (#players is a listing).
  def players(s) = s.instance_variable_get(:@players).values

  # { cable path => how many voices it is wired to } of member cables.
  # (Voices in no graph held aren't counted: a `wire` after a block's undo finds
  # some, which the next line lets go of, KNOWN.)
  def voices(s)
    own = s.knobs.select { |n, _| n.to_s.start_with?('x/') }
    held = s.send(:held_synths)
    own.values.flat_map { |k| k.cables.select(&:member?).map { |cb| [:"#{k.name}/#{cb.name}", cb.lanes.count { |l| held.key?(l.synth) }] } }.to_h
  end

  # The track's send to the bus: [level, muted?], or nil.
  def send_of(s)
    name = :'x>room'
    [number(s.knob_named(name).latest_value), s.send_names(muted: true).include?(name)] if s.send_names.include?(name)
  end

  def same_send?(a, b) = a.nil? || b.nil? ? a == b : same?(a[0], b[0]) && a[1] == b[1]

  # The checks once everything has landed.
  def settled(s, m, relations, counts, failed)
    if relations.include?(:state)
      counts[:state] += 1
      got = state(s)
      # (a kit put on over a riff builds the voices of the riff's keys too,
      # Sampler::Reach)
      if m.sound && KITS.include?(m.sound.key)
        got[:knobs] = got[:knobs].reject { |n, k| k[:kind] == :role && !n.to_s.match?(%r{\Ax/(kick|snare|tr808|tr909)/}) }
        # (a path no knob answers, a pitch the kit's tune moves: by its voice)
        got[:paths] = got[:paths].select { |q, n| n.nil? ? q.to_s.match?(%r{\A(kick|snare)/}) : got[:knobs].key?(n) }
        # (and the keys' drums are built with it once they play it: OneSynth)
        got[:paths] = got[:paths].select { |q, _| q.to_s.match?(%r{\A(kick|snare)/}) || fresh(m.sound.key)[:paths].key?(q) } if m.keyed
      end
      failed.(:state, differences(Model.state(m.sound), got).reject { |d| side_knobs?(m, d) })
      failed.(:state, ["the send to :room: #{send_of(s).inspect}, not #{m.send.inspect}"]) unless same_send?(send_of(s), m.send)
      failed.(:state, ["the track is #{s.arrangement.arms.key?(:x) ? '' : 'not '}armed"]) unless s.arrangement.arms.key?(:x) == !!m.armed
      failed.(:state, s.arrangement.arm_problems)
      counts[:sent] += 1 if m.send
      counts[:armed] += 1 if m.armed
      # (with nothing waiting, what plays is what a line typed means)
      failed.(:heard, ["#{m.sound&.key.inspect} is the newest, and another sound plays"]) if relations.include?(:heard) && m.sound && s.sound_waiting?(:x)
    end
    return unless relations.include?(:voices) && m.playing

    counts[:voices] += 1
    s.prune_cable_voices(:x) if m.sound&.key.to_s.start_with?('block') # (KNOWN)
    held = s.send(:held_inputs, s.undo_steps + s.redo_steps) + players(s).map(&:input)
    # (and what the last line that made a sound found playing: it lets go of
    # the rest, Session#prune_cable_voices)
    held += @seen_graphs || []
    held = nil if held.empty?
    synths = held && held.flat_map { |g| graph_synths(g) }.to_h { |x| [x.__id__, true] }
    s.knobs.each_value do |k|
      k.cables.select(&:member?).each do |cb|
        lost = synths ? cb.lanes.count { |l| l.synth && !synths.key?(l.synth.__id__) } : 0
        failed.(:voices, ["#{k.name}/#{cb.name}: #{lost} of its #{cb.lanes.length} voices are in no graph that plays or that undo holds"]) if lost > 0
      end
    end
  end

  def graph_synths(input)
    nodes = input.respond_to?(:graph) ? [input] : (input.respond_to?(:nodes) ? input.nodes : Array(input))
    nodes.flat_map { |n| n.respond_to?(:graph) ? [n, *n.graph(include_tees: true)] : [] }.grep(MB::Sound::Synth).uniq(&:__id__)
  end

  # The set saved now, loaded in another Session.
  def saved(s, m, counts, failed)
    counts[:saved] += 1
    text = quiet { MB::Sound::GraphIO.dump(s.arrangement, name: 'history') }
    l = session
    begin
      quiet { MB::Sound::Session.with_context(session: l) { MB::Sound::GraphIO.load(text, session: l) } }
      type(l, 'bg :x')
      settle(l)
      want, got = Model.state(m.sound), state(l)
      # (what the saved code writes is the definition: compared as such)
      # (a saved block's panel knobs have no route besides their own names)
      # (and one `update!` wrote loads as a cable of its own)
      strip = ->(st) { st.merge(cables: st[:cables].transform_values { |a, mu, _| [a, mu] }, knobs: st[:knobs].transform_values { |k| k.slice(:value, :type) }, paths: st[:paths].reject { |q, n| n == :"x/#{q}" }) }
      # (a switch read as the voice builds: the set's voice has the knobs of
      # the side it is on, the live one keeps both sides', so turning it back
      # finds them)
      failed.(:saved, differences(strip.(want), strip.(got)).reject { |d| side_knobs?(m, d) })
      failed.(:saved, ["the send to :room: #{send_of(l).inspect}, not #{m.send.inspect}"]) unless same_send?(send_of(l), m.send)
    rescue StandardError, ScriptError => e
      failed.(:saved, ["the set doesn't load: #{e.class}: #{e.message.lines.first(2).join.strip}"])
    ensure
      l.close
    end
  end

  # The take of the history, replayed.
  def replayed(s, take, counts, failed)
    counts[:replayed] += 1
    want = state(s)
    r = session
    live = MB::Sound.live?
    quiet do
      # (as Take::Replay#render plays it, the Session kept to look at)
      MB::Sound.live = true
      play = take.replay
      play.schedule(r)
      5000.times do
        left = play.instance_variable_get(:@lines_left)
        break if left == 0
        r.advance_idle = true
        r.process_buffer
      end
      settle(r)
    end
    failed.(:replayed, differences(want, state(r)))
    failed.(:replayed, ["the send to :room: #{send_of(r).inspect}, not #{send_of(s).inspect}"]) unless same_send?(send_of(r), send_of(s))
  ensure
    MB::Sound.live = live
    r&.close
  end

  # --- failures --------------------------------------------------------

  # The failures of seed +seed+ (see Failure), each relation's first, shrunk
  # unless +shrink+ is false.
  def run_seed(seed, length: 8, quick: 0.5, relations: RELATIONS, counts: Hash.new(0), shrink: true, gaps: false)
    list = steps(seed, length: length, quick: quick)
    lines, bad = run(list, relations: relations, counts: counts, gaps: gaps)
    bad.uniq(&:first).map { |rel, what|
      st = list
      st, lines, what = shrink_steps(list, rel, gaps: gaps) || [list, lines, what] if shrink
      Failure.new(seed: seed, relation: rel, what: what.first(6), lines: lines, steps: st)
    }
  end

  # The fewest of +steps+ for which +relation+ still fails: [steps, lines,
  # what], or nil if it doesn't fail again.
  def shrink_steps(steps, relation, gaps: false)
    try = ->(l) { lines, bad = run(l, relations: [relation, relation == :reach ? :heard : :raised].uniq, until_: relation, gaps: gaps); (b = bad.find { |r, _| r == relation }) && [l, lines, b[1]] }
    best = try.(steps) or return nil
    i = best[0].length - 1
    while i > 0
      cut = best[0].dup.tap { |l| l.delete_at(i) }
      best = try.(cut) || best
      i = [i - 1, best[0].length - 1].min
    end
    best
  end
end

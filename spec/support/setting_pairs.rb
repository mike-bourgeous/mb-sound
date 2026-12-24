require_relative 'setting_ends'

# Settings that depend on each other (live knobs M5): a pair of an example's
# settings turned one after the other, each to an end of its range or a
# choice, drawn with a seed.  Whatever the pair: the player goes on, every
# sample is finite, planned and unplanned agree, nothing is refused, and the
# set saves and loads to the same sound, as the printed Ruby does.  (One
# setting at a time never met an envelope's dB scale beside a peak of 0, or a
# learned range from 0 beside an :exp curve.)
module SettingPairs
  LOOP = SettingStates::LOOP

  # Why +e+ can't be saved, or nil: its code holds a Ruby object (an
  # in-memory Sample) no document writes.
  def self.unsaved(e)
    return 'a Sample made in memory' if %w[MB::Sound::GraphNode::Grains MB::Sound::GraphNode::SamplerVoice].include?(e.holder)
    return 'its method takes the voice, not a call the code records' if %w[MB::Sound::Bass808 MB::Sound::Boom].include?(e.holder)
    return 'an impulse made in memory' if e.holder == 'MB::Sound::GraphNode::ConvolveSettings'
  end

  # +n+ draws of [[path, value], [path, value]] among +cells+ ([[path, knob],
  # ...]), a value being a number or a choice.
  def self.draw(cells, n, random)
    return [] if cells.length < 2
    Array.new(n) { cells.sample(2, random: random).map { |path, k| [path, SettingEnds.values(k).compact.select { |v| k.spec.choices? || k.spec.range.cover?(v) }.sample(random: random)] } }
  end

  # Why the printed Ruby of +e+ with +turns+ plays otherwise, or nil: a
  # number that is another sound in the code than on the knob
  # (SettingEnds::APART), or a knob that leaves something behind where the
  # code starts there.
  def self.apart(e, turns)
    turns.filter_map { |path, v| SettingEnds.noted(SettingEnds::APART, path, v.is_a?(Numeric) ? v.to_f : v) || e.leaves[path] }.first
  end

  # Why the saved set of +e+ with +turns+ isn't compared by its samples, or
  # nil.
  def self.loads_otherwise(e, turns)
    return 'its noise is drawn: a loaded one draws other samples, turned or not (open)' if e.holder == 'MB::Sound::GraphNode::Flanger'
    'a saw of no width is only the clicks of its restarts' if turns.any? { |path, v| path == 'saw/width' && v == 0 }
  end

  Played = Data.define(:samples, :alive, :said, :set, :ruby)

  # Plays +code+ with +turns+ made before its first block, or while it plays
  # (+live+: a quarter note between them).
  def self.play(code, turns, planned: true, live: false, save: false)
    said = $stderr
    $stderr = StringIO.new
    set = ruby = nil
    turn = ->(s, (path, v)) { MB::Sound.turn(:"x/#{path}", v, smooth: 0) }
    steps = if live then [[LOOP, nil], [LOOP, ->(s) { turn.(s, turns[0]) }], [LOOP * 2, ->(s) { turn.(s, turns[1]) }]]
            else [[LOOP * 2, ->(s) { turns.each { |t| turn.(s, t) } }]]
            end
    if save
      steps << [1, ->(s) {
        set = MB::Sound::GraphIO.dump(s.arrangement, name: 'pair')
        ruby = s.container?(:x).to_ruby
      }]
    end
    parts, _, alive = SettingStates.play(code, steps, planned: planned)
    parts.pop if save
    Played.new(parts.reduce { |a, b| a.concatenate(b) }, alive, $stderr.string.lines.grep_v(/\APlan: folded/).join, set, ruby)
  ensure
    $stderr = said
  end

  # Settings a sweep leaves alone, with why.
  ENDING = { 'env/hold' => 'a one-shot envelope with no gate is over once its hold is, and its sound with it' }.freeze

  # Choices of one setting that meet another's in a sweep.
  MOST_CHOICES = 5

  # Turns every pair of +code+'s settings whose path +prefix+ takes (at most
  # +most+ pairs of values, drawn with +random+) to each of their ends and choices and back, one after the other
  # in one Session, a new note starting under each; the first that is
  # refused, stops the player, or leaves a sample that isn't finite, or nil.
  # Quick, a millisecond or two a pair, and blind to what only sounds wrong.
  def self.sweep(code, random, most: nil, planned: true, prefix:)
    said = $stderr
    $stderr = StringIO.new
    was = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = planned
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: SettingStates::BLOCK)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: SettingStates::BLOCK)
    MB::Sound::Session.with_context(session: s) {
      riff = MB::Sound.seq(MB::Sound::A3, MB::Sound::E4).n32.loop
      MB::Sound.track(:x, riff, &code)
      MB::Sound.bg(:x, riff)
      2.times { s.process_buffer }
      cells = s.container?(:x).entries.filter_map { |p, e| [p.to_s, e.knob] if e.knob&.cell && prefix.(p.to_s) && !ENDING.key?(p.to_s) }.uniq { |_, k| k.__id__ }
      values = cells.to_h { |p, k|
        v = SettingEnds.values(k).compact.select { |x| k.spec.choices? || k.spec.range.cover?(x) }.uniq
        [p, v.length > MOST_CHOICES ? v.sample(MOST_CHOICES, random: random) : v]
      }
      rest = cells.to_h { |p, k| [p, k.cell.written] }
      pairs = cells.map(&:first).permutation(2).flat_map { |a, b| values[a].product(values[b]).map { |x, y| [[a, x], [b, y]] } }
      pairs = pairs.sample(most, random: random) if most && pairs.length > most
      pairs.each do |turns|
        turns.each { |p, v| MB::Sound.turn(:"x/#{p}", v, smooth: 0) }
        2.times { s.process_buffer }
        why = if !$stderr.string.lines.grep_v(/\APlan: folded/).empty? then $stderr.string.strip
              elsif !s.players.key?(:x) then 'the player stopped'
              elsif !Numo::DFloat.cast(out.captured[0])[-1600..].isfinite.all? then 'not finite'
              end
        return [turns, why] if why
        turns.each { |p, _| MB::Sound.turn(:"x/#{p}", rest[p], smooth: 0) }
      end
    }
    nil
  ensure
    $stderr = said
    MB::Sound::Plan.enabled = was
    s&.close
  end

  # The same two rounds of the riff from saved +set+, or from printed
  # +ruby+; [samples, what it said].
  def self.again(set: nil, ruby: nil)
    said = $stderr
    $stderr = StringIO.new
    console = $stdout
    $stdout = StringIO.new
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: SettingStates::BLOCK)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: SettingStates::BLOCK)
    MB::Sound::Session.with_context(session: s) {
      if set then MB::Sound::GraphIO.load(set, session: s)
      else
        MB::Sound.track(:x, SettingStates::RIFF.call) { |c| c.synth { |v| v.hz.sine } }
        # (at once, as the turns were: a glide would leave a free tone elsewhere)
        MB::Sound.module_eval(ruby.gsub(/^turn .*/) { |l| "#{l}, smooth: 0" })
      end
      MB::Sound.bg(:x)
    }
    (LOOP * 2).times { s.process_buffer }
    [Numo::DFloat.cast(out.captured[0]), $stderr.string.lines.grep_v(/\APlan: folded/).join + $stdout.string]
  ensure
    $stdout = console
    $stderr = said
    s&.close
  end
end

require_relative 'setting_states'

# Every declared setting at its ends: 0, false, nil, and the ends of its
# range, as a number in the code against a knob that holds it there and
# against one turned to it.  "A number in the code and a resting knob at the
# same value sound the same" (live knobs M5) broke where 0 means "none": a
# cutoff of 0 left an 808's lowpass out as a number, and closed it as a knob
# (44 dB down on every track).
#
# The number is written where the code takes it: the example runs with the
# knob turned, the printer (`ruby :x`) says which call's argument that is,
# and the example runs again with the argument given (Recipe.substituting).
# Where `ruby :x` prints a line of its own (`turn :"x/glide/time", 0`), the
# example's `written:` gives the patch with the number in it.
module SettingEnds
  Recipe = MB::Sound::GraphNode::Recipe

  # The ends where a knob turned there sounds otherwise than the number in
  # the code, with why, and by how many dB the level may differ (0.1 where
  # not said): { path, or its end => { value => [why, dB] } }.
  APART = {
    'resonate/beat' => { 0.0 => ['the number builds no doublets; at 0 on the knob each mode and its partner ring together (open: a decision)', 5] },
    'torn_woofer/flaps' => { 0.0 => ["the number builds no flaps, and the cone's other random draws go another way"] },
    'chebyshev/h2' => { 0.0 => ['the filter that takes out the DC of even harmonics stays'] },
    'rotary/doppler' => { 0.0 => ["the rotors' delay stays, and combs with the dry signal (open: the effects family)", 3] },
    'tape_echo/drive' => { 0.0 => ['the clipper stays, nearly linear (its antialiasing takes a little treble each pass)'] },
    'lp4/drive_mode' => { input: ["a mode that saturates starts its drive at 1, and the drive's knob stays there", 20] },
    'lp4/self_oscillate' => { false => ["a filter that sings starts its drive at 1, and the drive's knob stays there", 20] },
    'drift/walk' => { 0.0 => ['the walk goes on from where its first draws left it', 1], 1.0 => ['as at 0', 1] },
    'bass808/cutoff' => { 0.0 => ['the number leaves the lowpass out, a knob turned to 0 closes it (the presets are open at 20 kHz)', 120] },
    'delay/delay' => { 4.0 => ['the time glides there', 20] },
    'compress/ratio' => { 100.0 => ['where the code wrote Infinity, the top of the knob is that'] },
    # (a voice that falls asleep with noise on plays its hiss a little longer,
    # and a knob's last step off it is in the first 30 samples of the next note)
    'quantize/dither' => { 0.0 => ['the first samples of a note have the last of the noise'] },
    'aquantize/dither' => { 0.0 => ['the first samples of a note have the last of the noise'] },
    'crush/dither' => { 0.0 => ['the number draws no noise, so its voices sleep sooner and its holds stop with them'] },
    'crush/jitter' => [0.0, 0.95].to_h { |v| [v, ['its holds go on from where the turn left them']] },
    **{ 'learn/low' => [0.0, 2.0], 'learn/high' => [0.0, 2.0], 'learn/curve' => MB::Sound::Param::CURVES.values.uniq }.transform_values { |ends|
      ends.to_h { |v| [v, ['the controller stays where it is as its range and curve change; a default in the code is a value on the new ones', 20]] }
    },
  }.freeze

  # The ends a knob goes to and the code refuses, with why.
  REFUSED = {}.freeze

  # What +table+ says of +path+ at +to+, or nil.
  def self.noted(table, path, to)
    table.each { |end_, at| return at[to] if (path == end_ || path.end_with?("/#{end_}")) && at.key?(to) }
    nil
  end

  # One call's arguments given again (a rule of Recipe.substituting): what
  # differs between recorded call +was+ and the +now+ printed.
  class Rule
    # Nil if the call prints under another name, or around another node.
    def self.for(was, now)
      return nil if now.name != was.name
      args = now.args.each_with_index.reject { |v, i| i < was.args.length && v.equal?(was.args[i]) }.to_h { |v, i| [i, v] }
      kwargs = now.kwargs.reject { |k, v| was.kwargs.key?(k) && v.equal?(was.kwargs[k]) }
      gone = was.kwargs.keys - now.kwargs.keys
      left = now.receiver unless now.receiver.equal?(was.receiver)
      return nil unless left.nil? || left.is_a?(MB::Sound::GraphNode::Constant)
      return nil if args.empty? && kwargs.empty? && gone.empty? && left.nil?
      new(args, kwargs, gone, left&.constant)
    end

    def initialize(args, kwargs, gone, left)
      @args = args
      @kwargs = kwargs
      @gone = gone
      @left = left
    end

    def call(args, kwargs)
      args = args.dup
      @args.each { |i, v| args[i] = v }
      [args, kwargs.except(*@gone).merge(@kwargs)]
    end

    # (`250 + env`: the number on the left)
    def receiver(r)
      return r if @left.nil?
      MB::Sound::GraphNode::Constant.new(@left, sample_rate: r.sample_rate).tap { |c| c.instance_variable_set(:@coerced_number, true) }
    end

    # This rule with +to+ where it writes the number +from+.
    def with(from, to)
      swap = ->(v) {
        case v
        when Array then v.map(&swap)
        when Range then v
        else (from.is_a?(Numeric) ? same?(v, from) : v == from) ? to : v
        end
      }
      Rule.new(@args.transform_values(&swap), @kwargs.transform_values(&swap), @gone, @left && swap.(@left))
    end

    def same?(v, x)
      n = v.respond_to?(:sample) || !v.respond_to?(:to_f) ? nil : MB::Sound::Param.magnitude(v)
      n.is_a?(Numeric) && (n - x).abs <= 1e-6 * [x.abs, 1e-3].max
    end

    def inspect = "#{@args} #{@kwargs} #{@left}"
  end

  # { call's key => Rule } that write what the knobs of track +:x+ of
  # Session +s+ hold now into its code.
  def self.rules(s)
    c = s.container?(:x)
    rules = {}
    hook = ->(o, call, config: false) {
      c.send(:print_values, o, call, config: config).tap { |now|
        next if now.equal?(call)
        rule = Rule.for(call, now)
        key = Recipe.key_of(call)
        rules[key] = rule if rule && key
      }
    }
    nodes = Array(s.player_graph(:x))
    Recipe::RubyWriter.new(nodes.length == 1 ? nodes[0] : nodes, values: hook).to_s
    rules
  end

  # The code of +code+ (a track's block) with +to+ written for the knob
  # +k+ at +path+, or nil where the printer writes it another way.  +how+
  # goes to SettingStates.play.
  def self.written(code, path, k, to, **how)
    if k.spec.choices?
      # (a choice the code has already prints as the code: another's place)
      list = choices(k)
      at = list.index(to)
      from = at && at != k.cell.written ? at : (k.cell.written == 0 ? 1 : 0)
      inside = list[from]
    else
      from = inside = to.is_a?(Numeric) && k.spec.range.cover?(to) ? to : k.spec.value(0.7703)
    end
    rules = nil
    SettingStates.play(code, [[1, ->(s) { s.turn(:"x/#{path}", from, smooth: 0) }], [1, ->(s) { rules = rules(s) }]], **how)
    rules = rules.transform_values { |r| r.with(inside, to) } unless to.eql?(inside)
    with_rules(code, rules)
  end

  # +code+ with +to+ given by keyword to the call that made the node at
  # +path+ (`v.env(..., retrigger: :zero)`, which prints as a line of its
  # own), or nil.
  def self.by_keyword(code, path, to)
    rules = {}
    SettingStates.play(code, [[1, ->(s) {
      node, name = s.container?(:x).entry(path)&.nodes&.first
      call = node.is_a?(MB::Sound::GraphNode) && Recipe.record_of(node)&.call
      key = call && name && Recipe.key_of(call)
      rules[key] = Rule.new({}, { name => to }, [], nil) if key
    }]])
    with_rules(code, rules)
  end

  def self.with_rules(code, rules)
    ->(c) { Recipe.substituting(rules) { code.call(c) } } unless rules.empty?
  end

  # The choices of option knob +k+, by number.
  def self.choices(k) = k.spec.param.range.to_a

  # The ends of knob +k+: 0 (and nil), its range's ends; every choice of an
  # option.
  def self.values(k)
    return choices(k) if k.spec.choices?
    r = k.spec.range
    [0.0, r.begin, r.end, nil].map { |v| v&.to_f }.uniq
  end

  STEPS = [[SettingStates::LOOP, nil], [SettingStates::LOOP, nil]].freeze

  Result = Data.define(:kind, :level, :rest, :turned, :why, :db) do
    def initialize(level: nil, rest: nil, turned: nil, why: nil, db: nil, **o) = super
  end

  # What the number +to+ does in example +e+ against knob +k+ at +path+: a
  # Result whose kind is :unwritten (the code has no place for it that the
  # printer knows), :refused (the call raises), :stopped (it builds, and its
  # player stops with an error), :track_refused (only a track refuses it,
  # where the number is a knob), or :played, with the largest
  # difference of a knob at rest there from the number (over two rounds of
  # the riff), of a knob turned to it (in the second; nil where it can't
  # go; +db+ its level against the number's), and the number's peak level;
  # +why+ the refusal, or why no knob can turn there.
  def self.compare(e, path, k, to, planned: true)
    code = SettingStates.code(e)
    guess = false
    put = ->(v) {
      patch = e.written&.call(path, v)
      next SettingStates.code(e.with(patch: patch)) if patch
      written(code, path, k, v) || (guess = k.spec.choices?) && by_keyword(code, path, v)
    }
    number = k.spec.choices? ? choices(k).index(to) : to
    if k.spec.choices?
      lit = put.(to)
      code = put.(choices(k)[number == 0 ? 1 : 0]) if number == k.cell.written
    elsif to && to == k.cell.written
      # (the example has it there: the knob starts elsewhere)
      lit = code
      away = k.spec.value(0.6)
      code = put.(away == to ? k.spec.value(0.3) : away)
    else
      lit = put.(to)
    end
    return Result.new(kind: :unwritten) unless lit && code

    begin
      plain, _, alive = SettingStates.play(lit, STEPS, planned: planned, cells: false)
    rescue MB::Sound::Arrangement::PatchCheck::PatchError, ArgumentError, NoMethodError, TypeError => x
      return Result.new(kind: guess ? :unwritten : :refused, why: x.message)
    end
    return Result.new(kind: :stopped) unless alive
    begin
      held, c = SettingStates.play(lit, STEPS, planned: planned)
    rescue MB::Sound::Arrangement::PatchCheck::PatchError, ArgumentError, NoMethodError, TypeError => x
      return Result.new(kind: :track_refused, why: x.message)
    end
    cell = c.entries.find { |p, _| p.to_s == path }&.last&.knob&.cell
    # (it says something else than was written: a filter made elsewhere)
    return Result.new(kind: :unwritten) if cell && number && cell.written.is_a?(Numeric) && (cell.written - number).abs > 1e-6 * [number.abs, 1].max

    apart = ->(a, b) { (a - b).abs.max }
    goes = number && k.spec.range.cover?(number)
    if goes
      turn = ->(sess) {
        # (the code it turns from may say it in another word, asoftclip, or
        # give the knob a range that stops short of it)
        k0 = sess.container?(:x).entry(path)&.knob
        goes = k0&.cell && (k0.spec.choices? || k0.spec.range.cover?(number))
        sess.turn(:"x/#{path}", number, smooth: 0) if goes
      }
      begin
        turned = SettingStates.play(code, [[SettingStates::LOOP, turn], STEPS[1]], planned: planned)[0]
      rescue MB::Sound::Arrangement::PatchCheck::PatchError
        # (a guessed keyword the call doesn't take beside its others, a clip
        # without its feedback mode: no code to turn from)
        raise unless guess
        goes = false
      end
      turned = nil unless goes
    end
    Result.new(kind: :played, level: plain[1].abs.max, rest: held.zip(plain).map { |a, b| apart.(a, b) }.max,
               turned: turned && apart.(turned[1], plain[1]), db: turned && level(turned[1]) - level(plain[1]), why: cell ? nil : why(c, path))
  end

  # The level of samples +x+ in dB (silence: -120).
  def self.level(x) = 10 * Math.log10(MB::M.max((x**2).mean, 1e-12))

  # What a turn of +path+ in track container +c+ says where it has no knob,
  # or nil.
  def self.why(c, path)
    c.cell_at(path)
    nil
  rescue ArgumentError => x
    x.message
  end
end

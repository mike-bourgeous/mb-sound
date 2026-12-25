# Every declared setting through every state a live number has (live knobs
# M5): written in the code, a cell at rest, turned, moved over a length, on a
# cable, off it, in the graph a re-run built, and turned while the sound is
# asleep; planned and unplanned, plain and inside .oversample.  "A number
# became a knob" broke code that expected the number in eight ways in M1a to
# M5 (a view C refused, a float32 read, a rate not passed on), each in a
# state no spec had tried for that setting.
#
# A class or builder joins by one example of itself in a patch:
#
#     SettingStates.example('MB::Sound::GraphNode::FourPole', 'lp4') { |v| v.hz.saw.lp4(800, resonance: 0.4) }
#
# in a file of its family in spec/support/setting_examples/.
#
# +key+ is the node's path in the track; +after: true+ hands the block the
# synth's output instead of a voice (an effect), +after: :track+ the clip
# itself (a kit, an instrument that is its own synth).  +silent:+ names settings that
# make no difference in this example, with why; +fixed_rate:+ says why one
# doesn't play inside .oversample (an open bug, knobs or not).  +written:+
# (see SettingEnds) gives the patch with a setting's number written in it,
# ->(name, x) { patch }, where `ruby :x` prints a turned one as a line of its
# own.  setting_states_spec runs
# them, and fails for a declaring class or live builder without one.
module SettingStates
  Example = Data.define(:holder, :key, :patch, :after, :silent, :leaves, :fixed_rate, :written) do
    def initialize(holder: nil, key: nil, after: false, silent: {}, leaves: {}, fixed_rate: nil, written: nil, **rest) = super
  end
  EXAMPLES = []

  def self.example(holder, key, after: false, silent: {}, leaves: {}, fixed_rate: nil, written: nil, &patch)
    EXAMPLES << Example.new(holder: holder, key: key, patch: patch, after: after, silent: silent, leaves: leaves, fixed_rate: fixed_rate, written: written)
  end

  # { family => files its states run in } (spec/support/setting_examples/).
  PARTS = { contract: 1, effects: 2, filters: 2, sources: 2 }.freeze

  # Reads every family's examples (once), and returns { family => examples }:
  # by the file each is written in, whoever read that file first.
  def self.families
    @families ||= Dir[File.expand_path('setting_examples/*.rb', __dir__)].sort.to_h { |f|
      require f
      list = EXAMPLES.select { |e| File.identical?(e.patch.source_location[0], f) }
      raise "no examples in #{f}" if list.empty?
      [File.basename(f, '.rb').to_sym, list]
    }
  end

  # The examples of +family+ that its spec file +part+ runs.
  def self.part(family, part) = families.fetch(family).each_with_index.filter_map { |e, i| e if i % PARTS.fetch(family) == part }

  # Classes that inherit declarations but have no cells of their own, with
  # why, and an example that shows it.
  WITHOUT = {}

  def self.without(holder, key, why, &patch)
    WITHOUT[holder] = [Example.new(holder: holder, key: key, patch: patch, after: false, silent: {}, leaves: {}, fixed_rate: nil), why]
  end

  BLOCK = 800
  # (notes of two pitches, each with a rest long enough for its voice to fall asleep)
  RIFF = -> { MB::Sound.seq(MB::Sound::A3, nil, MB::Sound::E4, nil).n8.loop.named(:riff) }

  # The track's code for example +e+.
  def self.code(e, oversample: false)
    over = ->(x) { oversample ? x.oversample(2) : x }
    return ->(c) { over.(e.patch.call(c)) } if e.after == :track
    if e.after
      ->(c) { over.(e.patch.call(MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.05, 0.6, 0.05) })) }
    else
      ->(c) { MB::Sound.synth(c, voices: 2) { |v| over.(e.patch.call(v)) * v.amp_env(0.01, 0.05, 0.6, 0.05) } }
    end
  end

  # Plays +code+ (a track's block, or a library instrument) on +riff+ for the +steps+ ([[blocks, action or nil], ...], an action
  # called with the Session before its blocks); returns [each step's
  # samples, the Session's track container, the player still there?].
  def self.play(code, steps, planned: true, cells: true, riff: RIFF.call)
    was = MB::Sound::Plan.enabled
    console = $stdout
    $stdout = StringIO.new # (a re-run says what it dropped)
    MB::Sound::Plan.enabled = planned
    MB::Sound::Session::Containers.every_track = cells
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: BLOCK)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: BLOCK)
    MB::Sound::Session.with_context(session: s) { code.is_a?(Proc) ? MB::Sound.track(:x, riff, &code) : MB::Sound.track(:x, riff, code); MB::Sound.bg(:x, riff) }
    at = [0]
    steps.each do |blocks, act|
      MB::Sound::Session.with_context(session: s) { act.call(s) } if act
      blocks.times { s.process_buffer }
      at << at.last + blocks * BLOCK
    end
    all = Numo::DFloat.cast(out.captured[0])
    [at.each_cons(2).map { |a, b| all[a...b] }, s.container?(:x), s.players.key?(:x)]
  ensure
    $stdout = console
    s&.close
    MB::Sound::Session::Containers.every_track = true
    MB::Sound::Plan.enabled = was
  end

  # One note and its rest in blocks (a quarter note at 120).
  LOOP = 30

  # What the setting at +path+ is made of in session +s+ now: its number, whether
  # its knob rests (plans read the number in C, and the Session passes it by),
  # the cables that move it, one that fades out too, and the nodes of the track
  # that plays.  At rest it is what it was before anything touched it.
  def self.path_at_rest(s, path)
    k = s.knob_named(:"x/#{path}")
    input = s.send(:playing_graphs).each_slice(2).find { |name, _| name == :x }[1]
    graph = s.send(:graph_nodes, input.nodes) # (the voices' too)
    readers = graph.select { |n| n.instance_of?(MB::Sound::GraphNode::Knob::Reader) && n.knob.equal?(k) }.map { |r| [r.plan_param_state&.to_a, r.follow, r.reads_ahead?] }.uniq
    { number: k.value, rests: k.resting?, state: k.plan_param_state.to_a, cables: k.moving_cables.map(&:name), readers: readers, nodes: graph.map { |n| n.class.name }.tally }
  end

  # Settings whose path a notes' cable changes for good, though nothing is heard
  # (open bugs, older than the cables' fades): once one is mended, its example
  # says so.
  NOTE_CABLE_LEAVES = {
    %r{/segment\[\d+\]/curve\z} => 'each cable leaves a Tee more between the curve and its knob',
    %r{\Adelay/lp4/} => "in the insert of a delay after the voices the reader from before the cable is read on, so its knob never rests",
  }.freeze

  # Why a notes' cable on the setting at +path+ of example +e+ leaves something
  # (NOTE_CABLE_LEAVES), or nil.
  def self.note_cable_leaves(e, path)
    return nil if path.start_with?('delay/') && !e.after
    NOTE_CABLE_LEAVES.find { |name, _| name.match?(path) }&.last
  end

  # Settings where a notes' cable has the plan start over, and says so: what it
  # put in is read from outside the region it went into (an open bug, older than
  # the cables' fades; the sound is right).
  NOTE_CABLE_WARNS = %w[bass808/decay bass808/release tremolo/mix].freeze

  # True if a notes' cable on the setting at +path+ of example +e+ says so
  # (a tremolo only in a voice, not after them).
  def self.note_cable_warns?(e, path) = NOTE_CABLE_WARNS.include?(path) && !e.after

  # The path of the setting at +path+ before a cable of the notes' (:velocity)
  # and once it is off again, in +code+; nil where none can enter.
  def self.note_cable_paths(code, path)
    paths = []
    name = :"x/#{path}"
    wired = true
    play(code, [
      [LOOP, nil],
      [10, ->(s) {
        paths << path_at_rest(s, path)
        begin
          MB::Sound.wire(name, :velocity, 0.1)
        rescue ArgumentError
          wired = false
        end
      }],
      # (off as a note plays; 0.1 s in the voices and the plans' rebuilds after)
      [LOOP, ->(_) { MB::Sound.unwire(:"#{name}/velocity") if wired }],
      [1, ->(s) { paths << path_at_rest(s, path) }],
    ])
    paths if wired
  end

  # The steps for the cell at +path+, turned to +to+ and back to +from+
  # (Hash of step => [blocks, action]); +code+ runs again in the middle.
  def self.history(code, path, from, to, choices:)
    name = :"x/#{path}"
    list = {
      rest: [LOOP, nil],
      turned: [LOOP, ->(s) { s.turn(name, to) }],
      moving: [LOOP, ->(_) { choices ? MB::Sound.turn(name, from) : MB::Sound.turn(name, from, over: 1.n4) }],
    }
    unless choices
      list[:cable] = [LOOP, ->(_) { MB::Sound.wire(name, 3.hz.lfo.at(0.4..1), ((to - from) / 2.0).then { |a| a == 0 ? 0.1 : a }) }]
      list[:unwired] = [LOOP, ->(_) { MB::Sound.unwire(:"#{name}/lfo") }]
    end
    # (until the bar where the line typed again lands, 120 blocks a bar, so that
    # :asleep hears what it built: a choice has two steps less before it.  And by
    # then a voice that slept has played out what it had, as a ring from before
    # the turn: a tenth of it is left a note.)
    list[:rebuilt] = [(choices ? 1 : 3) * LOOP, ->(s) { s.turn(name, from, smooth: 0); MB::Sound.track(:x, RIFF.call, &code) }]
    # (20 blocks in, the note is over and its voice asleep)
    list[:asleep] = [LOOP - 10, nil]
    # (and the note after the next: inside .oversample a sample's start, turned
    # as its voice sleeps, waits for that one)
    list[:woken] = [10 + 2 * LOOP, ->(s) { s.turn(name, to) }]
    list
  end
end

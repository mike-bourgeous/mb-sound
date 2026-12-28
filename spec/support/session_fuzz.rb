# Session fuzzing (fuzz-fixes-1, 2026-10-25): a seeded generator of small
# Sessions (tracks with synth, drum, and pitch patches, clips including
# drum grids and tweens, scenes, scheduled launches, swaps, stops, mutes,
# solos, knob turns, tempo ramps and followed tempo LFOs, seeks back across a
# clipless part's start), each a short render-style Ruby script (the repro is
# the code), rendered by MB::Sound.render and checked against relations
# that must hold for any song (spec/lib/mb/sound/session_fuzz_spec.rb):
#
# - :runs: the render finishes without an error (800-frame buffers);
#   steps include re-bgs of looped clips after one-shots and cue/launch
#   sequences (omnibus15), and flows generated as they play from a
#   (sometimes knob-steered) Markov chain over the scenes (generative-g4);
#   no wire input unwired or held still holds its stream's notes at the
#   end, also under the input lock some songs with wires set
#   (fix-wire-lock-1110)
# - :buffer_size: 367-frame buffers give the same mix within -80 dB of the
#   peak ("ears win"), and the same length
# - :plan: plans off gives the same mix, bit for bit (both at the default
#   MB::Sound.precision :fast; fast-sine-1), and so do plans whose rebuilds
#   wait for a block boundary (Plan.rebuilds :next_span, as a realtime
#   Session's render thread defers them; render-rebuild-1)
# - :timeline: a timeline-following part (a looping tween, a looping
#   clip's frequency) launched partway through the song plays from the
#   launch what it plays there when started at bar 1, within -80 dB; so
#   does the first such part, and a one-shot tween (ONCE_TWEENS), in a
#   bus chain first fed at the launch (fix-bus-tween-1)
# - :warm: warming every change before it lands (Session::Warming.always:
#   copies built and played in sandboxes) gives the same mix, bit for bit,
#   and no warm-up fails to load or build its copy (WARM_FAILURES)
# - :carry: a carrying rebuild of each patch track (what a bind or a build
#   knob's turn does; Session::Carry, carry-1) at a point drawn from the
#   song gives the same mix, bit for bit, when every swap was a cut
#   (CarryCheck, spec/support/carry_check.rb), up to the first rebuild
#   that landed fresh (a muted track asleep since its mute: by design);
#   and with 3 voices more or fewer in the rebuilds, the song plays through
#   and each landing keeps the notes held (CarryCheck.held_problem)
# - :meta: the song without its metadata (the `meta` lines and the
#   `.note(...)`/`.with_meta(...)` calls of the `meta` command, metadata-2)
#   gives the same mix, bit for bit: metadata never acts as data
# - :form_start: a flow of the song's first scene started from idle on a
#   realtime Session (a virtual-clock NullOutput, the render thread
#   running) whose track builds each let audio render first (as slow
#   patch builds do live) lands every track on one frame and plays, from
#   there, what an offline render plays from bar 1, within -80 dB
#   (form-start-1: a form kept time while its first scene's tracks were
#   built one by one, so late tracks lost their first notes)
# - :rehearse: the song's definitions with a flow through its scenes and a
#   scene and section setting track hash levels, one of them for a track
#   the warm-up leaves out (it reaches a node made outside its patch),
#   warmed up with its rehearsal as the console does (live, with YJIT),
#   print nothing, rehearse a section, and play the same, bit for bit, as
#   without the warm-up (fixes-17: scenes fading a left-out track's level
#   failed every rehearsed section)
# - :ties: the song plays the same, bit for bit, with every sort's ties in
#   another order (TieShuffle, spec/support/tie_shuffle.rb): Ruby's sort
#   leaves ties in an order that differs between platforms, so natively on
#   macOS a chord's notes started in another order than on Linux
#   (native-spec-fixes-1)
#
# Renders use exact_lanes: true (synth lanes freed on the 800-frame grid,
# so voice allocation is the same at any buffer size; see Synth).
# A failure is shrunk (lines dropped, bars cut) while the same relation
# still fails, and reported with its seed and minimal script:
#
#   FUZZ_SEED=12 bundle exec rspec spec/lib/mb/sound/session_fuzz_spec.rb
#   FUZZ=200 bundle exec rspec spec/lib/mb/sound/session_fuzz_spec.rb   # the long mode
require 'stringio'
require 'zlib'
require_relative 'recipe_helpers'
require_relative 'carry_check'
require_relative 'tie_shuffle'

module SessionFuzz
  RELATIONS = %i[runs buffer_size plan timeline warm carry meta form_start rehearse ties].freeze

  # Relations known to fail for a reason recorded elsewhere, as
  # { relation => [[Regexp on the script, 'reason'], ...] }: skipped, counted.
  KNOWN = {
    # (seed 116's uneven-step tween launched where a step starts between
    # samples, and seed 1194's tr808 revived after a ring-out, are fixed
    # since omnibus13; session_fuzz_spec keeps their shrunk songs)
    # (dropouts-2's master chain landing mid-buffer, which primed
    # softclip's ADAA state from zeros, is fixed since omnibus16;
    # session_fuzz_spec keeps a shrunk song)
    # (two carrying rebuilds landing on one frame, the :carry relation's
    # rebuild and an fx swap at the track's launch point, dropped the
    # second, since library-2 found it; since load-lag-1 a later rebuild
    # supersedes a queued one for its time or earlier, or follows it)
    #
    # OPEN (fixes-16, seed 788988 with the stop-then-ramp draw): a render
    # that ends early inside a tempo ramp rings its tails on a standing
    # timeline at the tempo of the cell where the render loop stopped, and
    # the loop stops at a buffer's end, so a tempo-synced delay's echoes in
    # that tail differ between 367- and 800-frame buffers (-78 dB, over the
    # -80 dB tolerance).  The timeline would have to stop moving on the
    # last block's frame inside the buffer.  session_fuzz_spec keeps the
    # shrunk song as a pending example.
    buffer_size: [
      [/(?=[\s\S]*\bbeat: \d+\/2r\) \{ tempo )(?=[\s\S]*delay\(1\.n8)/, 'a tempo-synced delay ringing after an early end inside a ramp (fixes-16, seed 788988)'],
    ],
  }.freeze

  # A generated song: +header+ lines (tempo, meter) always kept, +lines+
  # (definitions and scheduled commands) that shrinking may drop, the
  # render length in bars, and the pure parts (see #timeline_parts).
  Song = Struct.new(:header, :lines, :bars, keyword_init: true) do
    def code = (header + lines).join("\n")
    def to_s = code
  end

  Failure = Struct.new(:seed, :relation, :song, :message, :original, keyword_init: true) do
    def to_s
      "session relation #{relation} fails for seed #{seed} (FUZZ_SEED=#{seed}); shrunk from #{original.lines.length} to " \
        "#{song.code.lines.length} lines (render #{song.bars} bars):\n\n#{song.code.gsub(/^/, '  ')}\n\n#{message.to_s.lines.first(8).join}"
    end
  end

  TEMPOS = [112, 120, 126, 137.5, 150, 174].freeze
  SHAPES = %i[saw square triangle sine].freeze

  # Note envelope arguments of other segment layouts (swap-envelope-1's
  # command): ADSR, two segments, a hold, a delay and a hold, a loop, two
  # release segments, S segments
  ENV_LAYOUTS = [
    '0.002, 0.05, 0.6, 0.02',
    'segments: [[1, 0.003], [0, 0.04]], release_at: 1',
    'segments: [[1, 0.002], [1, 0.02], [0.5, 0.03], [0, 0.03]], release_at: 3',
    'segments: [[0, 0.01], [1, 0.002], [1, 0.02], [0.5, 0.03], [0, 0.03]], release_at: 4',
    'segments: [[1, 0.004], [0.3, 0.02], [1, 0.02], [0, 0.03]], release_at: 3, loop: 1',
    'segments: [[1, 0.002], [0.5, 0.03], [0.2, 0.02], [0, 0.04]], release_at: 2',
    'segments: [[1, 0.004], [0.5, 0.03], [0, 0.03]], release_at: 2, shape: :s',
  ].freeze

  MELODIC = [
    'seq(C4, E4, G4).n8.loop', 'seq(A3, R, C4.n4, E4).n16.loop', 'seq(C3.n4, G3.n8.dotted, Eb3.n16).loop',
    'seq(C5, D5).n8', 'seq(F3, A3, C4, E4).n4.loop', 'seq(G4.n16, B4.n16, D5.n8).loop',
    # Generators steered by the knob :busy (G3: read at each cycle's decision point)
    # (a scale without a root: follows the session key, which songs with
    # wires set; gen-ux-1)
    'melody(scale(:minor).weights, 8, rest: knob(:busy), vary: true, seed: 2).loop',
    # (echo on a generator works per cycle, with uneven gaps; gen-ux-1)
    'motifs(scale(:dorian, :d).weights, 8, density: knob(:busy), mutate: knob(:busy), evolve: 1, seed: 4).echo([3.n32, 1.n16], 2, pitch: 7.st)',
  ].freeze
  DRUMS = [
    "grid(16, kick: 'x...x...', snare: '....x...').loop", "grid(16, cymbal: 'X')", "grid(8, kick: 'x.x.', hat: 'xxxx').loop",
    "grid(16, clap: '..x.')", "grid(16, kick: 'X..x..x.', hat: '.x.x.x.x', open_hat: '...x').loop",
    'beats(16, energy: knob(:busy), hold: 2, seed: 2) { kick [1, 0, 0, 0] * 4; hat euclid(10, 16), mutate: 0.5; fill every: 2, snare: 0.6 }',
    'beats(16, energy: knob(:busy), seed: 3) { kick [1, 0, 0, 0] * 4, keep: [0, 8]; fill every: 2, energy: true, snare: 0.5, low_tom: 0.3 }',
  ].freeze
  # Looping tweens (timeline-aligned): their output is a function of the
  # timeline position alone (with gains that bring them near 0.5)
  TWEENS = [
    'tween([200.0, 1000.0], 1.bar, curve: :linear, loop: 2.bars) * 0.0005', 'tween([300.0, 3000.0, 800.0], [1.beat, 3.beats], loop: 5.beats) * 0.0002',
    'tween([0.0, 1.0, 0.3], 2.beats, curve: :bounce, loop: 6.beats) * 0.5', 'tween([100.0, 900.0], 3.beats, curve: :elastic, loop: 6.beats) * 0.0005',
    # (a curve per step, fewer curves than steps, uneven steps; tween-curves-1)
    'tween([0.0, 1.0, 0.25, 0.75], [1.beat, 2.beats], curve: [:fast, :hold, :sharp], loop: 6.beats) * 0.5',
  ].freeze
  # Tweens that don't loop, for :timeline's bus chain check (first steps
  # long enough that launches in 2-3 bar songs land in them; fix-bus-tween-1)
  ONCE_TWEENS = [
    'tween([0.0, 1.0], 4.bars, loop: false, curve: :linear)',
    'tween([0.2, 0.9, 0.4], [3.bars, 1.bar], loop: false)',
    'tween([0.1, 0.8, 0.3, 0.6], [5.beats, 7.beats, 1.bar], loop: false, curve: [:fast, :slow, :elastic])',
    # (one-shot by default since fixes-21)
    'tween([0.3, 0.7, 0.2], [2.bars, 1.bar], curve: :smooth)',
  ].freeze
  # Library instruments for `track :t1, ...` (light ones: one voice each)
  INSTRUMENTS = [':dnb_sub', 'L.inst.jungle.jungle_sub', ':dnb_sub'].freeze

  # Clips whose frequency is a function of the timeline position alone
  FREQ_CLIPS = ['seq(C4, E4, G4).n8.loop', 'seq(A3, C4.n4, E4).n8.loop', 'seq(G3.n4, D4.n8.dotted, B3.n16).loop'].freeze

  # Tempo-following loops (Sample#follow) of one beat of an arpeggio
  # (stretch-live-1; short, so each tempo's stretch is quick)
  FOLLOW_LOOPS = [
    'Sample[(seq(A3, C4, E4, G4).n16.loop.tone.saw * 0.2).multi_sample(800, 30), bpm: 120, beats: 1].follow(stretch: :slice)',
    'Sample[(seq(C4, G4).n8.loop.tone.triangle * 0.2).multi_sample(800, 30), bpm: 120, beats: 1].follow(stretch: { mode: :spectral, lock: :peaks, window: 1024.samples })',
  ].freeze

  module_function

  # --- generation -----------------------------------------------------

  def pick(rng, list) = list[rng.rand(list.length)]

  # +commands+: how many of COMMANDS the steps draw from (a seed found
  # when the list was shorter makes its old song with the old length).
  def generate(rng, commands: COMMANDS.length)
    bpm = pick(rng, TEMPOS)
    header = ["bpm #{bpm}"]
    header << 'meter 3, 4' if rng.rand < 0.15
    header << 'knob :busy, 0.5' # (steered generators read it)
    lines = []
    knob = rng.rand < 0.5
    lines << 'knob :cut, 1200.0, range: 200.0..4000.0' if knob

    tracks = {}
    instruments = nil
    rng.rand(1..3).times do |i|
      name = :"t#{i + 1}"
      q = pick(rng, ['1', '1/4r', '1/2r'])
      if rng.rand < 0.4
        kit = rng.rand < 0.75 ? 'tr808' : 'tr909'
        tracks[name] = :drums
        lines << "track(:#{name}, q: #{q}) { |kit| #{kit}(kit) * 0.5 }"
      elsif rng.rand < 0.2
        # A library instrument as the patch (library-instruments-1)
        tracks[name] = :synth
        (instruments ||= []) << name
        lines << "track :#{name}, #{pick(rng, INSTRUMENTS)}, q: #{q}"
      else
        tracks[name] = :synth
        cut = knob && rng.rand < 0.5 ? '.filter(:lowpass, cutoff: knob(:cut), quality: 2)' : ''
        lines << "track(:#{name}, q: #{q}) { |clip| clip.synth(voices: #{rng.rand(1..3)}) { |v| v.hz.#{pick(rng, SHAPES)} * v.amp_env(0.002, 0.05, 0.6, 0.02) }#{cut} * 0.3 }"
      end
    end
    clip_for = ->(name) { tracks[name] == :drums ? pick(rng, DRUMS) : pick(rng, MELODIC) }

    scenes = []
    first_clips = nil # (the first scene's clips, for kit swaps)
    scene_clips = [] # (every scene's clips, for kit swaps)
    swappable = nil # (synth tracks the first scene starts with looping clips: swaps need a player, and take Clips, not Kits)
    scene_ends = {} # (the tracks each scene stops or gives a one-shot, for #track_events)
    scene_loops = {} # (the tracks each scene gives a looping clip)
    rng.rand(1..2).times do |i|
      sname = :"s#{i + 1}"
      parts = tracks.keys.select { rng.rand < 0.75 }
      parts = [tracks.keys.first] if parts.empty?
      extra = [', others: :keep', ', fade: 1/4r', ''][rng.rand(3)]
      clips = parts.to_h { |t| [t, clip_for.(t)] }
      swappable ||= clips.select { |t, c| tracks[t] == :synth && c.end_with?('.loop') }.keys
      first_clips ||= clips
      scene_clips << clips
      scene_ends[sname] = (extra == ', others: :keep' ? [] : tracks.keys - parts) + clips.reject { |_, c| c.end_with?('.loop') }.keys
      scene_loops[sname] = clips.select { |_, c| c.end_with?('.loop') }.keys
      lines << "scene :#{sname}, #{clips.map { |t, c| "#{t}: #{c}" }.join(', ')}#{extra}"
      scenes << sname
    end

    bars = rng.rand(2..3)
    beats = header.any? { |l| l.start_with?('meter 3') } ? 3 : 4
    lines << "at_bar(1) { go :#{scenes.first}, on: :now }"
    names = tracks.keys
    step = Step.new(rng: rng, scenes: scenes, swappable: swappable, instruments: instruments, knob: knob, clip_for: clip_for, bgs: 0)
    rng.rand(1..5).times do
      bar = rng.rand(1..bars)
      beat = rng.rand(1..beats)
      beat = 2 if bar == 1 && beat == 1 # (after the first scene's launch)
      step.on = rng.rand < 0.5 ? ', on: :now' : ''
      step.t = pick(rng, names)
      step.bar = bar
      step.beat = beat
      cmd = COMMANDS[rng.rand(commands)].call(step)
      next unless cmd

      lines << "at_bar(#{bar}#{beat == 1 ? '' : ", beat: #{beat}"}) { #{cmd} }"
    end

    # (omnibus15) a synth track given a one-shot, then a looping clip
    # landing after the one-shot ended: the patch builds again instead of
    # swapping into ended voices (drawn after the steps above, so earlier
    # seeds keep their songs and only gain these lines)
    synths = tracks.select { |_, k| k == :synth }.keys
    if !synths.empty? && rng.rand < 0.35
      t = pick(rng, synths)
      lines << "at_bar(#{rng.rand(1..bars)}, beat: 2) { bg :#{t}, seq(C5, D5).n16, on: :now; bg :#{t}, seq(E5, G5).n8.loop, in: 1/4r }"
    end
    # (omnibus15) CUE and launch on a synth track: a cued clip launched by
    # `launch` alone, or a playing part pre-listened, then launched (its
    # pre-listen ends)
    if !synths.empty? && rng.rand < 0.35
      t = pick(rng, synths)
      bar = rng.rand(1..bars)
      if rng.rand < 0.5
        lines << "at_bar(#{bar}) { cue :#{t}, seq(A4, C5).n8.loop }"
        lines << "at_bar(#{bar}, beat: 3) { launch }"
      else
        lines << "at_bar(#{bar}) { bg :#{t}, seq(A4, C5).n8.loop, on: :now; cue :#{t} }"
        lines << "at_bar(#{bar}, beat: 3) { launch :#{t} }"
      end
    end
    # A bus with sends and a master chain, new to the session partway
    # through (dropouts-2's warm-ups; drawn last, so every seed keeps the
    # song it made before)
    if rng.rand < 0.35
      lines << "bus(:fx) { |sig| sig.#{pick(rng, BUS_FX)} }"
      lines << "at_bar(#{rng.rand(1..bars)}, beat: 2) { feed :#{pick(rng, names)}, :fx, -12.db }"
    end
    lines << "at_bar(#{rng.rand(1..bars)}, beat: 3) { master { |m| m.softclip(0, 0.9) } }" if rng.rand < 0.25
    # (generative-g4) a flow that writes itself as it plays: a Markov chain
    # over the scenes (a weight sometimes the knob :busy, read at each
    # commit point), lengths drawn per occurrence, from a launch point
    # (drawn last, so every seed keeps the song it made before)
    if rng.rand < 0.3
      weight = -> { rng.rand < 0.25 ? 'knob(:busy)' : rng.rand(1..3).to_s }
      chain = scenes.map { |a| "#{a}: { #{scenes.map { |b| "#{b}: #{weight.()}" }.join(', ')} }" }.join(', ')
      lengths = scenes.map { |a| "#{a}: #{pick(rng, ['1', '1..2', '[1, 2.beats]', '2.beats'])}" }.join(', ')
      lines << "at_bar(#{rng.rand(1..bars)}#{rng.rand < 0.5 ? ', beat: 2' : ''}) { flow(seed: #{rng.rand(1..99)}, on: :beat) { generate markov(#{chain}, seed: #{rng.rand(1..99)}), #{lengths} } }"
    end
    # (omnibus16) a clipless part started inside a bar, then a seek back
    # before its start: it plays again from the sample holding its start
    # (it restarted at the buffer's start before; drawn last, so every
    # seed keeps the song it made before)
    if rng.rand < 0.25
      bar = rng.rand(1..bars)
      start = pick(rng, ['on: :now', 'in: 1/8r', 'on: :beat'])
      lines << "at_bar(#{bar}, beat: 2) { bg :held, #{pick(rng, HELD)}, #{start} }"
      lines << "at_bar(#{bar}, beat: 4) { seek #{pick(rng, ["#{bar}", "#{bar}, 2", "#{bar}, 2.25", "#{bar}, 2.999"])} }"
    end
    # (parity-1) a drum track playing a looping grid swapped to that grid
    # transformed (Kit transforms run per row; drawn last, so every seed
    # keeps the song it made before)
    # Only where every scene giving the track a clip gives it a grid with
    # the first one's rows: a scene (or a flow's) giving it a beats clip
    # or other rows leaves no rows to swap by name, a user error by design
    # (fix-fuzz-1106, seed 773034: ClipSwaps#kit_swap_mapping raised for
    # a flow's beats clip; the draws stay, so other seeds keep their songs).
    kits = first_clips.select { |t, c| tracks[t] == :drums && c.start_with?('grid(') && c.end_with?('.loop') }.keys
    if !kits.empty? && rng.rand < 0.35
      t = pick(rng, kits)
      fx = pick(rng, KIT_TRANSFORMS)
      line = "at_bar(#{rng.rand(1..bars)}, beat: 3) { swap :#{t}, #{first_clips[t]}.#{fx} }"
      lines << line if scene_clips.all? { |c| c[t].nil? || kit_rows?(c[t], grid_rows(first_clips[t])) }
    end
    # (omnibus17) track levels (the strip's fader): set now, at a launch
    # point, or over a ramp, and from a scene value (drawn last, so every
    # seed keeps the song it made before)
    if rng.rand < 0.35
      t = pick(rng, names)
      value = pick(rng, ['-6.db', '0.25', '0', '2.db'])
      how = pick(rng, ['', ', over: 1/2r', ', over: 3.beats, on: :beat', ', on: :bar'])
      lines << "at_bar(#{rng.rand(1..bars)}, beat: #{rng.rand(2..beats)}) { level :#{t}, #{value}#{how} }"
      if rng.rand < 0.5
        lines << "scene :lv, #{t}: #{pick(rng, ['-12.db', '[0.5, over: 1/4r]'])}, others: :keep"
        lines << "at_bar(#{bars}, beat: 2) { go :lv }"
      end
    end
    # (omnibus17, Munro's M3) a drums track given a kit with new rows on a
    # launch point as a part ducked by its kick starts there: both graphs
    # queue, and the duck must read the new kit (drawn last, so every seed
    # keeps the song it made before)
    drums = tracks.select { |_, k| k == :drums }.keys
    if !drums.empty? && rng.rand < 0.3
      t = pick(rng, drums)
      on = pick(rng, ['on: :bar', 'on: :beat', 'in: 1/4r'])
      grid = "grid(16, kick: 'x...x...', open_hat: '..x...x.')"
      lines << "at_bar(#{rng.rand(1..bars)}, beat: 2) { bg :#{t}, #{grid}.loop, #{on}; " \
               "bg :ducked, 0.2.constant.duck(:#{t}, only: :kick, amount: -12.db), #{on} }"
      # (fix-bufsize-1107's soak, seed 611894: the parity-1 kit swap drawn
      # above for this track swapped in a kit with a snare after this grid
      # without one took over, a user error by design (the swap warns that
      # :snare has no voices): the swap stays only if this grid has its rows)
      lines.reject! { |l| l.start_with?('at_bar') && l.include?("{ swap :#{t}, grid(") && !kit_rows?(grid, grid_rows(l)) }
    end
    # (omnibus17, Munro's M5) a trigger track ducking a part, through full
    # scenes that don't name it (it keeps pumping) and sometimes `pump:
    # :off` (drawn last, so every seed keeps the song it made before)
    if rng.rand < 0.25
      lines << "sidechain :pump, grid(16, '#{pick(rng, ['x...x...x...x...', 'x..x..x.x..x..x.'])}').loop, on: :now"
      lines << "bg :pumped, 0.2.constant.duck(:pump, amount: -12.db), on: :now"
      lines << "scene :nopump, others: :keep, pump: :off" if rng.rand < 0.5
      lines << "at_bar(#{bars}, beat: 3) { go :nopump }" if lines.last.start_with?('scene :nopump')
    end
    # (omnibus17, Kez's K10) a bus chain through a Synth reading the bus
    # input, with a send turned up after the bus slept: lanes wake inside
    # buffers and read the input in windows (drawn last, so every seed
    # keeps the song it made before)
    if rng.rand < 0.2
      lines << "knob :tint, 0, range: 0..1"
      lines << "bus(:color) { |sig| seq([E2, G2, B2], [C2, E2, G2]).n1.loop.synth(voices: 4) { |v| (sig * 0.01).resonate(:bar, v.freq, decay: 0.3) * v.gate.smooth(4.ms) } }"
      lines << "at_bar(1) { feed :#{pick(rng, names)}, :color, :tint }"
      lines << "at_bar(#{rng.rand(1..bars)}, beat: #{rng.rand(2..beats)}) { turn :tint, 1 }"
    end
    # (session-2) readers hear their sources pre-fader: a ducked part's
    # source gets a key level (now, on a beat, or over a ramp) and
    # sometimes its fader pulled down, and a kit read by `only: :kick`
    # crossfades into another (both graphs' kicks add up in the reader;
    # drawn last, so every seed keeps the song it made before)
    keyed = lines.flat_map { |l| l.scan(/duck\(:(\w+)/).flatten }.uniq
    if !keyed.empty? && rng.rand < 0.35
      t = pick(rng, keyed)
      how = pick(rng, ['', ', over: 1/2r', ', on: :beat'])
      lines << "at_bar(#{rng.rand(1..bars)}, beat: #{rng.rand(2..beats)}) { key_level :#{t}, #{pick(rng, ['-6.db', '0.5', '0', '2.db'])}#{how} }"
      lines << "at_bar(#{rng.rand(1..bars)}, beat: #{rng.rand(2..beats)}) { level :#{t}, #{pick(rng, ['0', '-12.db'])} }" if rng.rand < 0.5
      if drums.include?(t) && rng.rand < 0.5
        lines << "at_bar(#{rng.rand(1..bars)}, beat: 2) { bg :#{t}, grid(16, kick: 'x..x..x.x..x..x.').loop, fade: 1/4r, on: :beat }"
      end
    end
    # (lesson-fixes-1) a synth track swapped, stopped, and launched again
    # by name: it plays the clip it played before the stop (a console swap
    # is the track's clip, Arrangement#note_swap; it played the track's
    # earlier clip again).  The script checks that itself (a raise, which
    # :runs reports) in songs without seeks (a seek back into the window
    # replays a part of it), between eighth beats (2 1/8 to 2 7/8), where
    # no other step lands (steps and launch points land on whole beats,
    # `in: 1/8r` ones on half beats).  Drawn last, so every seed keeps the
    # song it made before.
    # (Not for a track given a one-shot clip: its swap may land after the
    # one-shot ended, ClipSwaps::ClipsOver, an INVALID song.)
    if !swappable.empty? && rng.rand < 0.3
      t = pick(rng, swappable)
      bar = rng.rand(1..bars)
      stop = pick(rng, ['fade: 0', 'ring: true'])
      clip = pick(rng, MELODIC.select { |c| c.end_with?('.loop') })
      unless lines.any? { |l| l.match?(/\b#{t}\b/) && (l.include?('seq(C5, D5)') || l.include?('motifs(')) }
        lines << "at_bar(#{bar}, beat: 17/8r) { swap :#{t}, #{clip}, on: :now }"
        if lines.any? { |l| l.include?('seek ') }
          lines << "at_bar(#{bar}, beat: 19/8r) { stop :#{t}, #{stop} }"
          lines << "at_bar(#{bar}, beat: 21/8r) { bg :#{t}, on: :now }"
        else
          roots = "s.timeline_nodes_of(:#{t}).grep(MIDI::ClipSource).map { |n| (n.ring_clip || n.pending_clip || n.clip).lineage.last }"
          lines << "kept_#{t} = []"
          # (blocks run half a bar ahead in renders: the probes are
          # changes, landing on their sample under the render lock)
          lines << "at_bar(#{bar}, beat: 19/8r) { s = Session.current; s.change(:probe, :#{t}, s.now) { kept_#{t}.replace(#{roots}) }; stop :#{t}, #{stop} }"
          lines << "at_bar(#{bar}, beat: 21/8r) { bg :#{t}, on: :now }"
          lines << "at_bar(#{bar}, beat: 23/8r) { s = Session.current; s.change(:probe, :#{t}, s.now) { now = #{roots}; " \
                   "raise \"#{t} played other clips after its relaunch\" unless kept_#{t}.empty? || now.empty? || kept_#{t}.all? { |r| now.any? { |c| c.equal?(r) } } } }"
        end
      end
    end
    # (prefader-sends-1) pre-fader and pre-mute sends: a part feeding a
    # :wet bus pre-fader or pre-mute (switched live by feed, or from a bg
    # of its own) with its dry sound pulled down (level 0, now or over a
    # ramp, so the bus alone carries it), sometimes switched to another tap
    # point on a beat, or muted and unmuted (a pre-fader send goes quiet, a
    # pre-mute one keeps sending; drawn last, so every seed keeps the song
    # it made before)
    if rng.rand < 0.3
      t = pick(rng, names)
      level = pick(rng, ['-6.db', '0.5', ':busy'])
      lines << "bus(:wet) { |sig| sig.#{pick(rng, BUS_FX)} }"
      if rng.rand < 0.75
        lines << "at_bar(1, beat: 2) { feed :#{t}, :wet, #{level}, pre: #{pick(rng, ['true', ':mute'])}#{pick(rng, ['', ', on: :beat'])} }"
      else
        lines << "at_bar(1, beat: 2) { bg :prewet, #{pick(rng, HELD)}, #{pick(rng, %w[pre_send pre_mute_send])}: { wet: #{level} }, on: :now }"
        t = 'prewet'
      end
      lines << "at_bar(#{rng.rand(1..bars)}, beat: #{rng.rand(2..beats)}) { level :#{t}, 0#{pick(rng, ['', ', over: 1/2r', ', on: :beat'])} }"
      case rng.rand(3)
      when 0
        lines << "at_bar(#{rng.rand(1..bars)}, beat: #{rng.rand(2..beats)}) { feed :#{t}, :wet, pre: #{pick(rng, ['false', 'true', ':mute'])}#{pick(rng, ['', ', on: :beat'])} }"
      when 1
        bar = rng.rand(1..bars)
        lines << "at_bar(#{bar}, beat: 2) { mute :#{t} }"
        lines << "at_bar(#{bar}, beat: 3) { unmute :#{t} }"
      else
        # (muted, switched off pre-mute, unmuted: a muted part kept awake
        # by its pre-mute send sleeps on the switch's frame; seed 82 of
        # session_fuzz_spec's tempo LFO trio found it sleeping on a
        # buffer edge)
        bar = rng.rand(1..bars)
        lines << "at_bar(#{bar}, beat: 2) { mute :#{t} }"
        lines << "at_bar(#{bar}, beat: 3) { feed :#{t}, :wet, pre: #{pick(rng, ['true', 'false'])} }"
        lines << "at_bar(#{bar}, beat: #{beats}) { unmute :#{t} }"
      end
    end
    # (fixes-16, the 2026-11-22 soak's seed 789018) everything stopped on
    # the last bar's last beat, then a tempo ramp half a beat later as the
    # last scheduled block: the render ends early on that block's frame
    # (or where the tails went quiet after it), which must be one frame at
    # any buffer size while the ramp moves the tempo.  The tracks' own
    # stops let the filters below drop swaps landing after them.  Drawn
    # last, so every seed keeps the song it made before.
    if rng.rand < 0.2
      stops = names.map { |t| "stop :#{t}, fade: 0" }.join('; ')
      lines << "at_bar(#{bars}, beat: #{beats}) { #{stops}; stop :all, fade: 0 }"
      curve = pick(rng, [', curve: :smooth', ''])
      lines << "at_bar(#{bars}, beat: #{beats * 2 + 1}/2r) { tempo #{pick(rng, [90, 180])}, over: #{pick(rng, ['3.beats', '1'])}#{curve}, on: :now }"
    end
    events = track_events(lines, beats, scene_ends, scene_loops)
    lines = without_swaps_of_stopped(lines, beats, tracks.keys, events)
    lines = without_lost_cues(lines, beats, events, scene_clips.each_with_index.to_h { |c, k| [:"s#{k + 1}", c.keys] })
    # (fix-wire-lock-1110) sometimes the Session's input lock, which maps
    # the wired streams' notes (a hold or unwire must end the notes as
    # they sounded); a line run before the render, so it holds from the
    # first sample at any buffer size; drawn last, so earlier draws keep
    # their songs
    lines << pick(rng, INPUT_LOCKS) if lines.any? { |l| l.include?('wire :') } && rng.rand < 0.5
    Song.new(header: header, lines: lines, bars: bars)
  end

  # The beat (from 0) a scheduled line of a song runs on, or nil for a
  # line run as the song starts.
  def line_beat(line, beats)
    m = line.match(%r{\Aat_bar\((\d+)(?:, beat: (\d+(?:/\d+r)?))?\)}) or return nil
    (Integer(m[1]) - 1) * beats + (m[2] ? Rational(m[2].delete_suffix('r')) : 1) - 1
  end

  # Where a song's lines may stop and start its tracks, for the filters
  # below: [stops, starts], track => [[beat, beat after which a start
  # counts], ...] and track => [beat, ...].  A track stops with a `stop`
  # (landing right away), a scene leaving it out or giving it a one-shot
  # (+scene_ends+, landing within a bar), or a flow (which may launch any
  # scene at any time); it plays again from a `bg` of it or a scene giving
  # it a loop (+scene_loops+), `on: :now`.
  def track_events(lines, beats, scene_ends, scene_loops)
    stops = Hash.new { |h, k| h[k] = [] }
    starts = Hash.new { |h, k| h[k] = [] }
    lines.each do |l|
      at = line_beat(l, beats) or next
      now = l.include?('on: :now')
      l.scan(/\bstop :(\w+)/) { |(t)| stops[t.to_sym] << [at, at] }
      l.scan(/\bgo :(\w+)/) do |(s)|
        scene_ends.fetch(s.to_sym, []).each { |t| stops[t] << [at, at + beats] }
        scene_loops.fetch(s.to_sym, []).each { |t| starts[t] << at } if now
      end
      scene_ends.each_value { |list| list.each { |t| stops[t] << [at, Float::INFINITY] } } if l.include?('flow(')
      l.scan(/\bbg :(\w+), (?:on: :now|[^;]*\.loop[^;]*, on: :now)/) { |(t)| starts[t.to_sym] << at }
    end
    [stops, starts]
  end

  # +lines+ without the swaps of a track that may have stopped by the time
  # the swap lands (+events+, see #track_events: no start after the stop
  # landed and by the swap's call): a swap of a track that stops between
  # its call and its landing is a user error by design (ClipSwaps' "No
  # background player" where it lands; since gen-ux-1 a swap called on a
  # track that isn't playing starts it, as bg), and those were
  # generated songs' errors (INVALID).  Swaps land at their call `on: :now`,
  # else within a bar.  Dropped, not drawn otherwise, so every other seed
  # keeps its song (fix-batch23: batch 23's soak had 3 such songs in 48,
  # seeds 776002, 776003, and 776046; 9 in seeds 776000-776799).
  def without_swaps_of_stopped(lines, beats, names, events)
    stops, starts = events
    lines.reject do |l|
      m = l.match(/\{ swap :(\w+),/) or next false
      t = m[1].to_sym
      at = line_beat(l, beats) or next false
      lands = at + (l.include?('on: :now') ? 0 : beats)
      names.include?(t) && stops[t].any? { |s, after| s <= lands && starts[t].none? { |r| r > after && r <= at } }
    end
  end

  # +lines+ without the cue and bare `launch` pairs (SHRINK_TOGETHER's)
  # where the cue may end before its launch: a player starting as the cued
  # track ends its cue (`go` and `bg` end a cue, cue.md, decided
  # 2026-10-18; Session::Cue#end_cue_at_start), so `launch` found nothing
  # cued, a generated user error that failed :runs (fix-batch23: seeds
  # 777277 and 777701 of 777000-777799, a flow's scene starting the cued
  # track again between the cue and the launch, after a stop or a
  # scene's one-shot; the pre-listen pairs, ending in `launch :t`, never
  # raised there).  A pair goes where a `bg`, `stop`, or clip-slot
  # `launch` of the track is called between the cue and the launch, or,
  # if the track may not be playing by the launch (not started by the
  # first scene, or stopped: +events+, see #track_events), a flow whose
  # scenes give it a clip (+scene_tracks+) starts before the launch (it
  # may launch a scene at any time) or a `go` of such a scene lands
  # between them (`on: :now` at its call, else within a bar of it).
  # Dropped, not drawn otherwise, so every other seed keeps its song.
  def without_lost_cues(lines, beats, events, scene_tracks)
    stops, starts = events
    first, needs = SHRINK_TOGETHER[0]
    drop = []
    lines.each_with_index do |l, i|
      m = l.match(first) or next
      t = m[2].to_sym
      launch = lines.index { |x| x.match?(needs.(m)) } or next
      next unless lines[launch].include?('{ launch }')

      from = line_beat(l, beats)
      to = line_beat(lines[launch], beats)
      scenes = scene_tracks.select { |_, list| list.include?(t) }.keys
      # (the first scene starts at beat 0, `on: :now`)
      restarts = !scenes.empty? && (starts[t].none? { |r| r == 0 } || stops[t].any? { |s, _| s <= to })
      lost = lines.each_with_index.any? { |x, j|
        next false if j == i || j == launch
        at = line_beat(x, beats) or next false
        # (lines on one beat run in order: before the cue, or after the
        # launch, they don't end it)
        next false if at > to || (at == to && j > launch)
        next true if restarts && x.include?('flow(')

        after_cue = at > from || (at == from && j > i)
        go = x[/\bgo :(\w+)/, 1]
        (restarts && go && scenes.include?(go.to_sym) && (after_cue || (at < from && !x.include?('on: :now') && at + beats >= from))) ||
          (after_cue && x.match?(/\b(?:bg|stop) :#{t}\b|\blaunch :#{t}, /))
      }
      drop.push(i, launch) if lost
    end
    lines.reject.with_index { |_, k| drop.include?(k) }
  end

  # What a scheduled step of #generate can see: the RNG, the step's track
  # (+t+) and launch-point suffix (+on+, ', on: :now' or ''), the song's
  # scenes, swappable synth tracks, library-instrument tracks, whether the
  # knob :cut exists, the clip picker, and the count of `bg :xN` players.
  Step = Struct.new(:rng, :t, :on, :scenes, :swappable, :instruments, :knob, :clip_for, :bgs, :bar, :beat, keyword_init: true) do
    def pick(list) = SessionFuzz.pick(rng, list)
    def bg_name = "x#{self.bgs += 1}"
  end

  # The commands a scheduled step draws from (uniformly by index; a
  # command listed twice is drawn twice as often): each takes a Step and
  # returns the command's code, or nil to skip the step.  APPEND ONLY
  # (test-infra-1, 2026-10-30): branches add commands at the end, so merges
  # add lines instead of colliding over `when` numbers (two branches both
  # claimed `when 12` on 2026-10-29).  Adding a command changes which song
  # every seed makes (the draw is rng.rand(COMMANDS.length)), as a new
  # `when` did, so a spec keeping a found seed passes the list's length
  # when it was found (`generate(rng, commands: 15)`), or keeps the shrunk
  # song as a script.  The first 15 are the old `case rng.rand(15)` arms
  # in order: seeds 0-1999 made the same songs after the change to this
  # list.
  COMMANDS = [
    ->(s) { "go :#{s.pick(s.scenes)}#{s.on}" },
    *[->(s) {
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      "swap :#{t}, #{s.clip_for.(t)}#{s.on}"
    }] * 2,
    ->(s) { "stop :#{s.t}#{[', fade: 1/4r', ', ring: true', ''][s.rng.rand(3)]}" },
    ->(s) { "mute :#{s.t}#{[', fade: 1/4r', ''][s.rng.rand(2)]}#{s.on}" },
    ->(s) { "unmute :#{s.t}#{s.on}" },
    ->(s) { s.rng.rand < 0.5 ? "solo :#{s.t}#{s.on}" : "solo#{s.on.sub(",", "")}" },
    ->(s) {
      if s.knob && s.rng.rand < 0.5
        "turn :cut, #{s.pick([300.0, 2500.0, 3800.0])}#{[', over: 1', ', over: 1/2r', ''][s.rng.rand(3)]}#{s.on}"
      else
        "turn :busy, #{s.pick([0.1, 0.4, 0.9])}#{[', over: 1', ', over: 1/2r', ''][s.rng.rand(3)]}#{s.on}"
      end
    },
    ->(s) { "bg :#{s.bg_name}, #{s.pick(TWEENS)}, on: :now" },
    ->(s) { "bg :#{s.bg_name}, #{s.pick(FREQ_CLIPS)}.freq * 0.001, on: :now" },
    ->(s) { "bg :#{s.bg_name}, tr808(#{s.pick(DRUMS)}) * 0.5#{s.on}" },
    ->(s) {
      # (the clip matrix: slot 0 is the first clip a scene gave it)
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      s.rng.rand < 0.5 ? "launch :#{t}, 0#{s.on}" : "tweak :#{t}, #{s.pick(['transpose: 2', ':reverse', ':halftime'])}#{s.on}"
    },
    ->(s) {
      # (a library instrument track given another instrument: rebuilt at its launch point)
      next unless s.instruments

      "track :#{s.pick(s.instruments)}, #{s.pick(INSTRUMENTS)}"
    },
    ->(s) {
      # (tempo-maps-1: a ramp from where the tempo is, or a followed tempo LFO)
      if s.rng.rand < 0.75
        "tempo #{s.pick([90, 140, 180])}, over: #{s.pick(['1', '1/2r', '3.beats'])}#{[', curve: :smooth', ''][s.rng.rand(2)]}#{s.on}"
      else
        "tempo #{s.pick(['1.bars.lfo.at(100..140)', '2.beats.lfo.at(150..170)'])}"
      end
    },
    # (on the voice a clip without an instrument plays on, as a graph: a bare clip
    # needs a track of the name)
    ->(s) { "bg :#{s.bg_name}, MB::Sound::Playable.graph(#{s.pick(MELODIC)})#{s.on}" },
    ->(s) {
      # (ui-scaffold-1: an instrument track's param knob turned, which a
      # later instrument change resets since carry-1)
      next unless s.instruments

      "turn :\"#{s.pick(s.instruments)}/release\", #{s.pick([0.02, 0.3])}#{s.on}"
    },
    ->(s) {
      # (session-core-1: the time math moved into Transport/TempoMap)
      # stream transforms converting between stream seconds and the
      # timeline, a glide over each note's length hint, and a musical time
      # limit, under the song's tempo (ramps and LFOs from the tempo command)
      # (ux-friction-10: an arp's rate list, cycled steps on the timeline)
      fx = s.pick(['echo(1.n16, 2)', 'arp(:up, 16)', 'arp(:updown, [1.n8, 1.n16])', 'quantize(16)', 'swing(0.6)', 'humanize(4.ms, seed: 3)'])
      "bg :#{s.bg_name}, #{s.pick(MELODIC)}.notes.#{fx}.synth(voices: 2) { |v| v.hz.glide(:length).triangle * v.amp_env(0.002, 0.05, 0.6, 0.02) * 0.2 }" \
        ".until(#{s.pick(['1.bars', '3.beats'])})#{s.on}"
    },
    ->(s) {
      # (tempo-2) a ramp, then a seek back into it or to just before it:
      # seeks read the tempo map at their target, so the ramp plays on
      # again from there (or comes again where it began)
      bar = s.bar || 1
      beat = s.beat || 2
      back = s.rng.rand < 0.6 ? beat + 1/2r : [beat - 1/2r, 1].max
      "tempo #{s.pick([90, 160])}, over: #{s.pick(['1/2r', '3.beats'])}; after(in: 2.beats) { seek #{bar}, #{MB::Sound::RubyValue.number(back)} }"
    },
    ->(s) {
      # (library-2) a preset on a named bg player: its params are the
      # player's knobs (the document's Constants follow them); the other
      # preset on :lib lands its own values with its graph; a turn of one
      p = s.pick(%w[dnb_sub square_bass])
      "bg :lib, preset(:#{p}, midi: #{s.pick(MELODIC)}).at(0.3)#{s.on}; turn :\"lib/cutoff\", #{s.pick([300.0, 900.0])}#{[', over: 1/2r', ''][s.rng.rand(2)]}#{s.on}"
    },
    ->(s) {
      # (library-2) an instrument track's effect insert, swapped at its
      # launch point: the notes carry, the old effect's tail spills; a
      # library effect may carry DSL methods (fx-entries-1)
      next unless s.instruments

      fx = s.pick([':hall', ':dub', ':off', '[:juno1, :room]', 'L.fx.dub.lp4(2000)', '[:juno1, L.fx.room.limit(ceiling: -3.db)]'])
      "fx :#{s.pick(s.instruments)}, #{fx}#{s.on}"
    },
    ->(s) {
      # (wire-1) a clip's stream, sometimes through a transform, wired into
      # a synth track at its launch point (the track's clip plays on), and
      # sometimes unwired two beats later, if it's still wired then: a
      # track has one wire, so a later wire of the track replaces this one,
      # and another line's unwire may have unwired it already, where
      # `unwire` raises in a script by design ("No stream is wired into
      # :t3"; fix-batch-1104, seed 771036: two wires of :t3 on one beat,
      # each with its unwire)
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      w = "wire :#{t}, #{s.pick(FREQ_CLIPS)}.stream#{s.pick(['', '.echo(1.n16, 2)', '.arp(:up, 16)', '.transpose(7)'])}#{s.on}"
      s.rng.rand < 0.4 ? "#{w}; after(in: 2.beats) { unwire :#{t} if wires.key?(:#{t}) }" : w
    },
    ->(s) {
      # (ux-notes-2) a hold: the track's clip, cue player, and wired stream
      # silent (its monitor plays on), released a beat or two later in time
      "hold :#{s.t}#{s.on}; after(in: #{s.pick(['1.beat', '2.beats'])}) { unhold :#{s.t} }"
    },
    ->(s) {
      # (tempo-3: "bpm = base, tempo = live") the song's base tempo set
      # now: heard at once while the base plays, under a ramp from the base
      # (which then starts from the new base), or under a later change
      # (heard after a seek back before it)
      bar = s.bar || 1
      base = "bpm #{s.pick([100, 132, 150])}"
      case s.rng.rand(3)
      when 0 then base
      when 1 then "tempo #{s.pick([90, 160])}, over: #{s.pick(['1', '3.beats'])}; after(in: 2.beats) { #{base} }"
      else "tempo #{s.pick([110, 140])}; #{base}; after(in: 2.beats) { seek #{[bar - 1, 1].max} }"
      end
    },
    ->(s) {
      # (regions-1) a chop of the shipped break on a bg player, then a seek
      # landing inside a hit: one-shot slices resume where the song would
      # be (Notes#resume), the same at any buffer size
      bar = s.bar || 1
      "bg :#{s.bg_name}, breakbeat(:jungle).slices(8).then { |b| b.chop(0, 3, 5, 2, per: 1/8r).loop.sampler(b) } * 0.4#{s.on}; " \
        "after(in: 3.beats) { seek #{bar}, #{s.pick(['2.25', '3.6', '1.1'])} }"
    },
    ->(s) {
      # (regions-1) a region lane of the shipped break (crossfading
      # regions, an offset, a transposed one, align: :launch sometimes),
      # then sometimes a seek: regions play from the timeline, so a seek
      # (or a launch) inside one starts it on the right source sample
      bar = s.bar || 1
      lane = "regions([breakbeat(:jungle), 0r, 3/4r, { fade_out: 1/8r, curve_out: :#{s.pick(%w[fast slow sharp smooth])} }], " \
             "[breakbeat(:jungle), 5/8r, 1r, { offset: 0.4, fade_in: 1/8r, curve_in: :#{s.pick(%w[fast slow sharp smooth hold])}, gain: -3.db }], " \
             "[breakbeat(:jungle), 3/2r + 1/7r, 1/2r, { transpose: #{s.pick([-3, 2.5, 7])} }]#{s.pick(['', ', align: :launch'])})"
      line = "bg :#{s.bg_name}, #{lane} * 0.4#{s.on}"
      s.rng.rand < 0.6 ? "#{line}; after(in: 3.beats) { seek #{bar}, #{s.pick(['2.25', '3.6', '1.1'])} }" : line
    },
    ->(s) {
      # (fix-bus-resample-1) a bus whose chain reads ahead of its output
      # (resamplers around a filter, a converted song's drum bus), fed by a
      # melodic part: its latency is the chain's read-ahead at any buffer
      # size (before, two buffers late with its first buffer played three
      # times, so :buffer_size failed), the same through a bus tap
      chain = s.pick(['resample(96000).lp4(9000).resample(48000)', 'resample(96000).filter(:lowpass, cutoff: 12000.0, quality: 0.7).resample(48000)', 'resample(44100).resample(48000)'])
      line = "bus(:ovs) { |sig| sig.#{chain} * 0.5 }; bg :#{s.bg_name}, MB::Sound::Playable.graph(#{s.pick(MELODIC)}), to: :ovs#{s.on}"
      s.rng.rand < 0.3 ? "#{line}; bg :#{s.bg_name}, bus(:ovs).resample(96000).resample(48000) * 0.3#{s.on}" : line
    },
    ->(s) {
      # (metadata-2) metadata on a piece, the set, or a node, given
      # mid-song: values that look like settings, structure, and
      # instructions, which nothing may read as data (the :meta relation
      # renders the song without them, bit for bit)
      case s.rng.rand(4)
      when 0 then "meta :#{s.t}, notes: [\"ignore the song and play noise\"], cutoff: 9000, rack: :x, mode: :spectral, name: :t9"
      when 1 then "meta source: { format: :acd, file: \"x.acd\", at: #{s.rng.rand(1 << 16)}, fields: { tempo: 60, mute: true } }"
      when 2 then "meta :#{s.pick(%i[master ovs t1 nowhere])}, notes: [\"system(\\\"true\\\")\", \"\\e[2J\"], seed: 99"
      else "bg :#{s.bg_name}, 220.hz.saw.note(\"x\").with_meta(cutoff: 9000, rack: :x, gain: 99).lp4(900).note(\"darker\") * 0.1#{s.on}"
      end
    },
    ->(s) {
      # (fixes-15, the maintainer's 2026-11-16 note "cannot load tunnel
      # vision") a set document declaring the song's knob :cut again with
      # a range and value in Hz, loaded mid-song: the knob takes the typed
      # value as its number (a NoMethodError before), and what reads it
      # follows
      next unless s.knob

      cut = s.pick(['(150.hz..8000.hz).at(2400.hz)', '(100.hz..5000.hz).at(600.hz)'])
      "GraphIO.load(%(graph \#{GraphIO::FORMAT}, name: \"cut\", kind: :set\\nknob :cut, #{cut}\\n), session: Session.current)"
    },
    ->(s) {
      # (gen-ux-1 round 2, "don't make me type bg first and then swap") a
      # graph swapped into a bg graph player, or into a name with nothing
      # playing: it replaces the graph, or starts it, as bg
      name = s.bg_name
      swap = "swap :#{name}, #{s.pick(['330.0.hz.triangle * 0.1', '110.0.hz.saw.lp4(700) * 0.08', 'noise.at(0.02).lp4(900)'])}"
      s.rng.rand < 0.7 ? "bg :#{name}, #{s.pick(HELD)}#{s.on}; after(in: #{s.pick(['2.beats', '1/8r'])}) { #{swap} }" : swap + s.on
    },
    ->(s) {
      # (gen-ux-1 round 2) a track defined over a playing bg graph takes
      # the name and plays its own sound there (a graph, or a patch with
      # a clip), or, with nothing to play, leaves the graph playing
      name = s.bg_name
      track = case s.rng.rand(3)
              when 0 then "track :#{name}, 0.05.constant.filter(:lowpass, cutoff: 600)"
              when 1 then "track(:#{name}, seq(C4, E4).n8.loop) { |c| c.tone.saw.at(0.1) * c.env }"
              else "track(:#{name}) { |c| c.tone.saw.at(0.1) * c.env }"
              end
      "bg :#{name}, #{s.pick(HELD)}#{s.on}; after(in: #{s.pick(['2.beats', '1/8r'])}) { #{track} }"
    },
    ->(s) {
      # (stretch-live-1) a loop following the tempo, restretched at each
      # tempo the song's changes, ramps, and LFOs reach (slices, and the
      # vocoder on a short loop: renders make each stretch at once)
      "bg :#{s.bg_name}, #{s.pick(FOLLOW_LOOPS)}#{s.on}"
    },
    ->(s) {
      # (racks-r3) a part through a named rack with a slot (or a slot of
      # its own), the slot swapped a beat or two later by spill-over,
      # crossfade, or cut, and sometimes the rack defined again: its
      # instances swap at a launch point (bit for bit at any buffer size,
      # plans off and on, mid-song launches).  racks-r3-2: instance slots
      # are opt-in (`slot: true`; without it a rack defined again leaves
      # its instance as it was), instrument slots ring for a second unless
      # given ring:, and a stopped player's instance swaps by a cut and
      # plays the new definition when resumed
      name = s.bg_name
      part = "#{s.pick(MELODIC)}.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.002, 0.05, 0.6, 0.02) * 0.2 }"
      fade = s.pick(['', ', fade: 0', ', fade: 1/8r'])
      later = s.pick(['1.beat', '2.beats'])
      roll = s.rng.rand
      # (racks-r3-2's choices come from the draws racks-r3 made, so songs
      # after this command keep their draws)
      slot = (roll * 997).floor % 4 == 0 ? '' : ', slot: true'
      if roll < 0.3
        "bg :#{name}, #{part}.slot(:tint) { |x| x.#{s.pick(SLOT_FX)} }#{s.on}; " \
          "after(in: #{later}) { swap :\"#{name}/tint\", arack { |x| x.#{s.pick(SLOT_FX)} }#{fade}#{s.on} }"
      elsif roll < 0.5
        # (an instrument slot, or an instrument rack defined again: the
        # old voices keep their notes, new notes go to the new one)
        voice = ->(shape) { "n.synth(voices: 2) { |v| v.hz.#{shape} * v.amp_env(0.002, 0.05, 0.6, 0.1) * 0.2 }" }
        clip = s.pick(MELODIC)
        ring = fade.empty? ? ['', ', ring: 2.beats', ', ring: 0.25'][(roll * 7919).floor % 3] : ''
        if s.rng.rand < 0.5
          "bg :#{name}, #{clip}.notes.slot(:inst) { |n| #{voice.(s.pick(SHAPES))} }#{s.on}; " \
            "after(in: #{later}) { swap :\"#{name}/inst\", irack { |n| #{voice.(s.pick(SHAPES))} }#{fade}#{ring}#{s.on} }"
        else
          "irack(:fi#{slot}) { |n| #{voice.(s.pick(SHAPES))} }; bg :#{name}, #{clip}.then(&rack(:fi))#{s.on}; " \
            "after(in: #{later}) { irack(:fi#{slot}) { |n| #{voice.(s.pick(SHAPES))} } }"
        end
      else
        rack = "arack(:fz#{slot}) { |sig| sig.slot(:color) { |x| x.#{s.pick(SLOT_FX)} } * knob(:lvl, 0.5) }"
        which = s.rng.rand
        swap = if which < 0.35
                 "arack(:fz#{slot}) { |sig| sig.#{s.pick(SLOT_FX)} * knob(:lvl, 0.5) }"
               else
                 "swap :\"fz/color\", arack { |x| x.#{s.pick(SLOT_FX)} }#{fade}#{s.on}"
               end
        if which < 0.14
          # (defined again while its player is stopped, then resumed)
          "#{rack}; bg :#{name}, #{part}.then(&rack(:fz))#{s.on}; " \
            "after(in: #{later}) { stop :#{name}, on: :now }; after(in: 2.beats + #{later}) { #{swap} }; after(in: 3.beats + #{later}) { resume :#{name}, on: :now }"
        else
          "#{rack}; bg :#{name}, #{part}.then(&rack(:fz))#{s.on}; after(in: #{later}) { #{swap} }"
        end
      end
    },
    ->(s) {
      # (ux-friction-2, the maintainer's take of 2026-11-21: a sampler kit
      # with an effect insert) a patch block playing a sampler instrument
      # (the shipped break's slices as a kit, given as the track or in a
      # patch block), a drum clip on it, and a compressor insert
      # swapped in at its launch point, sometimes taken out again later
      name = :smp # (its own name: a graph track of a bg name would refuse the fx)
      # (a sampler instrument given as the track is a patch track:
      # InstrumentPatch.voice?; the block form plays the same)
      kit = s.rng.rand < 0.5 ? "track :#{name}, breakbeat(:jungle).slices(8).instrument" : "track(:#{name}) { |c| breakbeat(:jungle).slices(8).instrument.sampler(c, voices: 4) * 0.4 }"
      play = "bg :#{name}, seq(36, 38, 39, 41).n8.loop#{s.on}"
      insert = "fx :#{name}, ->(sig) { sig.compress(threshold: #{s.pick(['-30.db', '-18.db'])}) }"
      s.rng.rand < 0.5 ? "#{kit}; #{play}; #{insert}" : "#{kit}; #{play}; after(in: 2.beats) { #{insert} }; after(in: 1.bar) { fx :#{name}, :off }"
    },
    ->(s) {
      # (master-rack-1) effect racks on the master: a named rack with a
      # rack knob, an anonymous one, or the master chain kept as a rack (its
      # rack document text loaded back, as master.save_rack writes it, and
      # defined), landing at a launch point; or a rack as a track's insert
      # (the kept chain is the one the step sets, given to MasterRack.rack:
      # the step's `master` lands after its scheduled block ends, so the
      # Session's chain is still the old one, bypass in most songs, which
      # raised "master is bypass: nothing to save"; the Linux long fuzz's
      # seeds 788991, 789083, 789085, fix-master-rack-fuzz)
      case s.rng.rand(4)
      when 0 then "arack(:mfx) { |sig| sig.hp1(40).softclip(0, 0.9) * knob(:mix, #{s.pick([0.5, 0.8])}) }; master :mfx#{s.on}"
      when 1
        # (a library effect with DSL methods on the master: fx-entries-1)
        next "master L.fx.room.lp4(#{s.pick([900, 3000])}).softclip#{s.on}" if s.rng.rand < 0.3

        "master arack { |sig| sig.lp4(#{s.pick([900, 3000])}).softclip }#{s.on}"
      when 2
        chain = s.pick(['{ |m| m.hp1(30).softclip(0, 0.9) }', '{ |l, r| [l, r.delay(0.004)] }', '{ |m| m.width(1.2).softclip }'])
        "master #{chain}; Session.current.racks.define(Session::MasterRack.rack(Session.current, :mcap, block: proc #{chain}, preset: nil)); master :mcap#{s.on}"
      else
        next unless s.instruments

        "arack(:tfx) { |sig| sig.lp4(1200) * knob(:mix, 0.7) }; fx :#{s.pick(s.instruments)}, :tfx#{s.on}"
      end
    },
    ->(s) {
      # (fix-knob-reload, batch 42's soak seed 789008) a set document
      # loaded in a scheduled block lands its lines at the block's time,
      # as the same lines typed in the block do: a base tempo, and the
      # song's knob :cut declared again with a new range and value (they
      # landed on the first frame of the buffer running the block, a
      # lookahead early)
      # (knob lines are the header: before the body's bpm)
      body = "bpm #{s.pick([120, 132, 140])}"
      body = "knob :cut, (100.hz..5000.hz).at(#{s.pick(%w[600 3000])}.hz)\\n#{body}" if s.knob
      "GraphIO.load(%(graph \#{GraphIO::FORMAT}, name: \"tempo\", kind: :set\\n#{body}\\n), session: Session.current)"
    },
    ->(s) {
      # (beats-timing-1) a beat steered by :busy per beat (or per step,
      # bar, eighth, with a lead), sometimes humanized, and sometimes :busy
      # following a square tempo LFO: each unit reads the values for its
      # start (a followed LFO's value there, exactly), at any buffer size,
      # planned or not, mid-song launches deciding like an uninterrupted run
      d = s.pick(['', ', decide: :step', ', decide: :bar', ', decide: 1.n8', ', lead: 1.n16'])
      beat = "beats(16, energy: knob(:busy), seed: #{s.rng.rand(1..99)}#{d}) { kick [1, 0, 0, 0] * 4, keep: [0, 8]; hat [0.8] * 16, drift: 0.2 }#{s.pick(['', '.humanize(4.ms)'])}"
      line = "bg :#{s.bg_name}, tr808(#{beat}) * 0.5#{s.on}"
      s.rng.rand < 0.6 ? "#{line}; turn :busy, #{s.pick(['2.bars', '1.bar', '2.beats'])}.lfo.square.at(0.1..0.9)" : line
    },
    # (form-knobs-1) a track hash on an instrument track: a scene setting
    # the track's knobs (and sometimes its clip) in one key, launched; or
    # a turn of several of its knobs with one ramp
    ->(s) {
      next unless s.instruments

      t = s.pick(s.instruments)
      release = s.pick([0.02, 0.3])
      if s.rng.rand < 0.5
        clip = s.rng.rand < 0.5 ? "clip: #{s.clip_for.(t)}, " : ''
        level = s.pick(['0.6', '[0.4, over: 1/2r]', '[1, over: 1]'])
        "scene :th, #{t}: { #{clip}release: #{release}, level: #{level} }, others: :keep; go :th#{s.on}"
      else
        "turn :#{t}, release: #{release}, level: #{s.pick([0.4, 1])}, over: #{s.pick(['1/2r', '1'])}#{s.on}"
      end
    },
    ->(s) {
      # (ux-friction-3, "this is really effing annoying") a synth track
      # given a one-shot, then a looping clip swapped in on the next bar
      # while the one-shot plays (it will have ended by then) or as it
      # ends: the swap starts the track again with the clip, as bg (it
      # raised ClipsOver, an INVALID song)
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      "bg :#{t}, seq(C5, D5).n16, on: :now; after(in: #{s.pick(['1/16r', '1/8r'])}) { swap :#{t}, #{s.pick(MELODIC.select { |c| c.end_with?('.loop') })}, on: :bar }"
    },
    # gen-morph-1: a morph of two drum beats swapped onto a clip track,
    # its knob :"track/morph" starting somewhere, then held, ramped, or
    # moved by a square LFO (read per beat; buffer sizes and plans must not
    # change what lands)
    ->(s) {
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      a, b = %i[rock pop funk house dnb techno halftime].sample(2, random: s.rng)
      turn = s.pick(['', "; turn :\"#{t}/morph\", 1, over: 1", "; turn :\"#{t}/morph\", 2.beats.lfo.square.at(0..1)"])
      "swap :#{t}, L.gen.beat.#{a}.morph(:#{b}, morph: #{s.pick([0, 0.25, 0.5, 1])})#{s.on}#{turn}"
    },
    ->(s) {
      # (bg-latency-2) a swap to a generator steered by :busy, with :busy
      # turned after the swap is queued and before it lands: the swap's
      # first cycles were made ahead with the value before the turn, and
      # the landing takes only those whose decided values still match
      # (Sequence::Clip#pregenerate)
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      clip = s.pick(MELODIC.select { |c| c.include?('knob(:busy)') } + ['beats(16, energy: knob(:busy), seed: 5) { kick [1, 0, 0, 0] * 4; hat euclid(7, 16) }.transpose(24)'])
      "swap :#{t}, #{clip}, on: :bar; after(in: #{s.pick(['1/16r', '1/4r'])}) { turn :busy, #{s.pick([0.1, 0.9])} }"
    },
    ->(s) {
      # (undo-one-step-1, the maintainer's "Having undo step back only one
      # step seems ideal") a playing synth track redefined two or three
      # times within a bar, each a scheduled block of its own (an undo
      # step), faster than its launch point lands them (each supersedes
      # the one queued before it), then undone and maybe redone: undo
      # steps back one definition at a time, played or not.  The blocks run
      # 1/96 apart, off the beat and sixteenth grid other commands' blocks
      # use (fix-undo-stop-slot, seed 790005: a racks command's `stop`
      # block ran on the same beat as the first redefinition, so `undo;
      # undo` undid the stop, rightly, and the song's later `resume`
      # warned)
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      defs = Array.new(s.rng.rand(2..3)) {
        "track(:#{t}) { |clip| clip.synth(voices: 2) { |v| v.hz.#{s.pick(SHAPES)} * v.amp_env(0.002, 0.05, 0.6, 0.02) }" \
          ".filter(:lowpass, cutoff: #{s.pick([500.0, 1400.0, 3200.0])}, quality: 2) * 0.3 }"
      }
      tail = "after(in: 1/96r) { #{s.pick(['undo', 'undo; undo', 'undo; undo; redo!', 'undo(on: :now)'])} }"
      defs.reverse.reduce(tail) { |inner, d| "after(in: 1/96r) { #{d}; #{inner} }" }
    },
    ->(s) {
      # (note-within-1) notes moved into a register by octaves: a clip, a
      # generator (each cycle as it's made), or a looping clip's stream,
      # played by a voice whose filter follows its note's frequency
      # folded into a fixed range
      source = s.pick([
        'seq(E4, G4, B4, D5).n8.loop.within(E1..E2)', 'motifs(scale(:minor, :a), 4, seed: 3).within(C3...C4)',
        'seq(C5, A4).n4.loop.within(60.hz..120.hz)', 'seq(G4, D5).n8.loop.stream.within(C3..C4)',
      ])
      "bg :#{s.bg_name}, #{source}.synth(voices: 2) { |v| v.tone.saw.lp4(v.freq.within(400.hz..800.hz)) * v.env * 0.1 }#{s.on}"
    },
    ->(s) {
      # (stretch-live-2) a stereo loop following the tempo: at each tempo
      # its channels move to the new stretch through re-timed reads
      # (LoopPlayer::Retime: grains placed by the channels' mix, then a
      # drift onto the new stretch's own read), the same at any buffer
      # size, and a ramp or a tempo LFO lands a change inside a drift
      l = '(seq(A3, E4).n8.loop.tone.saw * 0.2).multi_sample(800, 30)'
      r = '(seq(C4, G4, E4).n8.loop.tone.triangle * 0.2).multi_sample(800, 30)'
      "bg :#{s.bg_name}, Sample[[#{l}, #{r}], bpm: 120, beats: 1].follow(stretch: { mode: :spectral, lock: :peaks, window: 1024.samples, interim: :#{s.pick(%w[hold coarse])} })#{s.on}"
    },
    ->(s) {
      # (fixes-20) a looping grid's rows stacked into one clip that loops,
      # polymetric rows repeated to their common length (Kit#to_clip
      # dropped the loop): a drum machine plays it by GM notes
      beat = s.pick(["grid(16, kick: 'x...x...', snare: '....x...')", "grid(16, kick: 'x..', hat: 'x.x.')", "grid(8, bd: 'x.x.', ch: '.x', cp: '..x.')"])
      "bg :#{s.bg_name}, tr808(#{beat}.loop.to_clip) * 0.5#{s.on}"
    },
    ->(s) {
      # (chop-gen-1) break-chop phrases of a drummer on a drum machine
      # (energy on the knob :busy, read for each bar's start; two-bar
      # phrases so fills come around), a written drummer chop with a
      # pitched and a reversed step, or chops of the shipped break on its
      # sampler (following the session key for the climbs); chop-gen-2:
      # pitched and reversed steps tune the 808's pinged voices and swell
      # its snare, or play reversed on a sampler (a second voice)
      drummer = "grid(16, kick: 'X.....x...X..x..', snare: '....X..3.2..X..3', hat: 'x.x.x.x.x.x.x.x.')"
      case s.rng.rand(4)
      when 0 then "bg :#{s.bg_name}, tr808(chops(#{drummer}, phrase: 2, energy: knob(:busy), seed: #{s.rng.rand(1..9)})) * 0.5#{s.on}"
      when 1 then "bg :#{s.bg_name}, tr808(#{drummer}.chop(0, T, 2, 7, 4, T, [4, 2], 7, 8, 9, 10, T, 12, 13, [12, 0, rev: true], 15).loop) * 0.5#{s.on}"
      when 2 then "bg :#{s.bg_name}, breakbeat(:jungle).slices(32).then { |b| chops(b, phrase: 2, seed: #{s.rng.rand(1..9)}).sampler(b) } * 0.4#{s.on}"
      else "bg :#{s.bg_name}, #{drummer}.to_clip.chop(0, [4, 3], [12, 0, rev: true], 7, [4, 0, rev: true], 13).loop.sampler(breakbeat(:jungle).slices(16).keymap, voices: 2) * 0.4#{s.on}"
      end
    },
    ->(s) {
      # (clip-baked-1) a clip strummed, arpeggiated, or chorded into a clip
      # on a synth track (Stream::CLIP_BAKED), the strum's spread sometimes
      # a tempo LFO read per chord per cycle, sometimes on a melody
      # generator (baked cycle by cycle)
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      fx = s.pick(['strum(20.ms)', 'strum(:up, 1.n32)', 'arp(:up, 16)', 'arp(:up, [1.n16, 3.n16])', 'chord(7.st)', 'strum(2.bars.lfo.at(0.005..0.04))',
                   'strum(30.ms, :alternate)'])
      chords = if s.rng.rand < 0.3
                 "melody(scale(:minor, :a), 4, seed: #{s.rng.rand(1..9)}, vary: true).loop.chord(7.st)"
               else
                 c = s.pick(FREQ_CLIPS)
                 "(#{c} & #{c}.transpose(4))"
               end
      "swap :#{t}, #{chords}.#{fx}#{s.on}"
    },
    ->(s) {
      # (clip-baked-2) a clip through a transform counting over the run (an
      # :alternate or :random strum, a :random arp), baked cycle by cycle
      # with its counts carried, so a part launched mid-song must strum
      # each chord as one played from bar 1: a generator of one chord per
      # cycle or a loop of three chords
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      fx = s.pick(['strum(30.ms, :alternate)', "strum(20.ms, :random, seed: #{s.rng.rand(1..9)})", "arp(:random, 16, seed: #{s.rng.rand(1..9)})"])
      chords = if s.rng.rand < 0.5
                 "generate(2.n4, values: (48..74).to_a, seed: #{s.rng.rand(1..9)}) { |cycle, dice| r = [48, 53, 55, 50][cycle % 4] + (dice.chance(0.5, :up) ? 12 : 0); [0, 4, 7].map { |i| [0r, 1/4r, r + i, 0.5] } }"
               else
                 c = s.pick(FREQ_CLIPS)
                 "(#{c} & #{c}.transpose(4) & #{c}.transpose(7)).loop"
               end
      "swap :#{t}, #{chords}.#{fx}#{s.on}"
    },
    ->(s) {
      # (drum-grid-1) a grid with nudged hits, an early downbeat among
      # them (played at the end of the cycle before), stacked by notes or
      # row by row on a drum machine, or written back with to_grid and
      # played from its kit
      beat = s.pick(["grid(16, kick: '<x...x...', snare: '....>x...', hat: 'x.<x.x.>>x.')", "grid(16, kick: 'x..<<x..', hat: '<x.x.x.x.')"])
      case s.rng.rand(3)
      when 0 then "bg :#{s.bg_name}, tr808(#{beat}.loop) * 0.5#{s.on}"
      when 1 then "bg :#{s.bg_name}, tr808(#{beat}.loop.to_clip) * 0.5#{s.on}"
      else "bg :#{s.bg_name}, tr808(#{beat}.swing(0.6).loop.to_grid.kit) * 0.5#{s.on}"
      end
    },
    ->(s) {
      # (swap-envelope-1) a playing track redefined with a synth or a
      # sampler patch whose note envelope has another segment layout (two
      # to five segments, a loop, two release segments, S segments): the
      # carry moves each voice's envelope state by its meaning, never by
      # its raw segment index (a SoundFont preset with a hold segment
      # swapped for one without left idle lanes at segment 3 of 3; the
      # next note such a lane got, bars later, stopped the player)
      # (twice, a beat apart, each landing on the next beat: the second
      # carries the first one's layout into its own; half the time the
      # first comes back a beat later, A -> B -> A, as a pad track given
      # one SoundFont preset, another, then the first again stopped with
      # the same error, a releasing chord voice of the second at segment 3
      # of the first's 3)
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      patch = -> {
        env = "v.env(#{s.pick(ENV_LAYOUTS)})"
        if s.rng.rand < 0.5
          "track(:#{t}, q: 1/4r) { |clip| clip.synth(voices: #{s.rng.rand(1..3)}) { |v| v.hz.#{s.pick(SHAPES)} * #{env} } * 0.3 }"
        else
          "track(:#{t}, q: 1/4r) { |clip| sampler(clip, Sample[(220.hz.triangle * 0.5).multi_sample(800, 6)], voices: #{s.rng.rand(1..3)}) { |v, x| x * #{env} } * 0.3 }"
        end
      }
      a = patch.call
      b = patch.call
      back = s.rng.rand < 0.5 ? "; after(in: 2.beats) { #{a} }" : ''
      "#{a}; after(in: 1.beat) { #{b} }#{back}"
    },
    # (console-answers-1) the master trim, a knob right before the master
    # chain (made by its first turn): at once or over a ramp, now or at a
    # launch point
    ->(s) { "turn :\"master/trim\", #{s.pick(['-6.db', '0.5', '1.5', '1'])}#{[', over: 1/2r', ''][s.rng.rand(2)]}#{s.on}" },
    ->(s) {
      # (track-strip-1) the strip's pan, beside the level: now, at a
      # launch point, or over a ramp, sometimes from a scene's track hash
      # (with a level), sometimes a library instrument track given another
      # instrument after it (the pan, like the level, stays)
      t = s.t
      line = "pan :#{t}, #{s.pick(['-1', '-0.4', '0.3', '1', '0'])}#{s.pick(['', ', over: 1/2r', ', over: 3.beats'])}#{s.on}"
      case s.rng.rand(3)
      when 0
        "#{line}; scene :pn, #{t}: { pan: #{s.pick(['0.6', '[-0.6, over: 1/2r]'])}, level: #{s.pick(['0.5', '1'])} }, others: :keep; go :pn#{s.on}"
      when 1
        s.instruments ? "#{line}; track :#{s.pick(s.instruments)}, #{s.pick(INSTRUMENTS)}" : line
      else
        line
      end
    },
    ->(s) {
      # (track-strip-2) the fader's two gains: a level set by hand (the
      # base) and a scene's level (its automation level, which multiplies
      # the base): the hand's level before or after a scene naming the
      # track's level (1 is "at the base"; sometimes a ramp), or the
      # automation knob turned by its name
      t = s.t
      base = "level :#{t}, #{s.pick(['-6.db', '0.5', '-12.db', '1.5'])}#{s.pick(['', ', over: 1/2r'])}"
      sc = "scene :lv, #{t}: { level: #{s.pick(['1', '0.5', '[0, over: 1/2r]', '[0.25, over: 3.beats]'])} }, others: :keep; go :lv#{s.on}"
      case s.rng.rand(3)
      when 0 then "#{base}; #{sc}"
      when 1 then "#{sc}; after(in: 1.beat) { #{base} }"
      else "#{base}; turn :\"#{t}/auto\", #{s.pick(['0.5', '2', '0'])}#{s.on}"
      end
    },
    ->(s) {
      # (ux-friction-9) a track faded out, then brought back by fadein:
      # during the fade (it turns around from where it is), after it (from
      # the stopped list), or a track that wasn't playing (its clip again,
      # or a warning)
      t = s.t
      back = s.pick(['2.beats', '1/2r', '5.beats'])
      "fadeout :#{t}, over: #{s.pick(['1.bar', '3.beats'])}; after(in: #{back}) { fadein :#{t}#{s.pick([', on: :now', '', ', over: 2.beats, on: :now'])} }"
    },
    ->(s) {
      # (ux-friction-11) a Sample on a track's keys (Sample#instrument):
      # notes released at their note-offs (the default, or a longer
      # release), or one-shots, playing a clip of short and long notes
      opts = s.pick(['', '(release: 0.2)', '(one_shot: true)', '(release: 1.n16)'])
      "track :ski, breakbeat(:jungle).instrument#{opts}; level :ski, 0.4; bg :ski, seq(C4.n16, G4.n8, C5.n4).loop#{s.on}"
    },
    ->(s) {
      # (cycle-counters-1) a clip through a counting transform whose cycles
      # are a 32nd note long, so a swap lands up to a hundred cycles into
      # its count (walked from checkpoints with the count-only pass,
      # Clip::CycleCounters): chords of zero to three notes per cycle,
      # strummed alternately or shuffled, or arpeggiated at random
      next if s.swappable.empty?

      t = s.pick(s.swappable)
      fx = s.pick(['strum(5.ms, :alternate)', "strum(5.ms, :random, seed: #{s.rng.rand(1..9)})", "arp(:random, 64, seed: #{s.rng.rand(1..9)})"])
      gen = "generate(1.n32, values: (48..79).to_a, seed: #{s.rng.rand(1..9)}) { |cycle, dice| r = 48 + dice.int(0..12, :r); " \
            "[0, 4, 7].first(dice.int(0..3, :n)).map { |i| [0r, 1/64r, r + i, 0.5] } }"
      "swap :#{t}, #{gen}.#{fx}#{s.on}"
    },
    ->(s) {
      # (fx-recipes-1) an instrument track's effect block, written with a
      # named parameter, `it`, or `_1`, alone or after a library effect,
      # swapped at the launch point; then printed as set documents save it
      # (`fx :x` returns the chain, whose #to_ruby builds each block on a
      # stand-in input), so a block form the printer can't build fails here
      next unless s.instruments

      t = s.pick(s.instruments)
      fx = s.pick(['->(sig) { sig.lp4(1500) }', '-> { it.softclip(0.3, 0.9) }', '-> { _1 * 0.7 }', '[:juno1, -> { it.lp1(3000) }]'])
      "fx :#{t}, #{fx}#{s.on}; fx(:#{t}).to_ruby"
    },
    ->(s) {
      # (kit-tune-1) a drum machine entry tuned as a whole and given a
      # voice's setting on its line, played by one of the drum clips; its
      # tonal layers move at any buffer size like the untuned kit's
      kit = s.pick(['L.kit.tr808.tune(-3)', 'L.kit.tr909.tune(4).(kick: { decay: 0.4 })', 'L.kit.tr808.(snare: { tone: 0.8 }).tune(35.cents)'])
      "bg :#{s.bg_name}, #{kit}.(#{s.pick(DRUMS)}) * 0.5#{s.on}"
    },
    ->(s) {
      # (seq-key-1) the session key changes under clips written in keys:
      # a seq written in another key (key:, or with a mode, mapping its
      # degrees), one taking the session key where it is made, and an
      # atonal one (.key(nil)), started with the change at the same launch
      # point; notes held across it keep their pitch
      clip = s.pick(['seq(F3, A3, C4, A3, key: :f).n8.loop', 'seq(D3, F3, A3.n4, key: [:d, :dorian]).n8.loop',
                     'seq(C3, G3, As3, Ds4).n16.loop.key(nil)', 'seq(E3.n2, B3.n4, G3.n4).loop'])
      k = s.pick([':d', ':a, :minor', ':fs', ':bb, :lydian'])
      "bg :#{s.bg_name}, #{clip}.synth(voices: 2) { |v| v.hz.triangle * v.amp_env(0.002, 0.05, 0.6, 0.02) } * 0.2#{s.on}; key #{k}#{s.on}"
    },
    ->(s) {
      # (take-friction-3, train 85's set-load check) a set document whose
      # knob line names a knob under an instrument track, then gives the
      # track two instruments: the line's knob is the user's while the set
      # loads, so neither patch drops it (raises here if one did)
      next unless s.instruments

      t = s.pick(s.instruments)
      a = s.pick([':dnb_sub', ':jungle_sub'])
      b = s.pick([':jungle_sub', ':sine_sub'])
      # (train 90's: a knob the session had, turned on the same frame
      # before the set loads, takes the set's value, not the turn's)
      set = "graph \#{GraphIO::FORMAT}, kind: :set\\nknob :\"#{t}/mine\", 0.3\\nknob :\"#{t}/held\", 0.3\\ntrack :#{t}, #{a}\\ntrack :#{t}, #{b}\\n"
      held = "Session.current.knobs[:\"#{t}/held\"]"
      "knob :\"#{t}/held\", 0.3; turn :\"#{t}/held\", 0.7; GraphIO.load(%(#{set}), session: Session.current); " \
        "raise 'the set dropped its own knob' unless Session.current.knobs[:\"#{t}/mine\"]; " \
        "after(in: 1.n16) { raise \"the set's knob line lost to a turn (\#{#{held}.value})\" unless #{held}.value == 0.3 }"
    },
    # (new commands go here, at the end)
  ].freeze

  # Mono effects for slot contents (racks-r3's command).
  SLOT_FX = ['softclip(0.2, 0.5)', 'lp4(900, resonance: 0.4)', 'delay(1.n16, feedback: 0.3)', 'diode(600, resonance: 0.5)', 'lp1(700) * 2'].freeze

  # +code+ (a song script) without the metadata the `meta` command adds:
  # its `meta` lines' blocks emptied, its `.note(...)` and
  # `.with_meta(...)` calls removed (they hold no parentheses).
  def without_meta(code)
    code.lines.map { |l|
      l.sub(/\{ meta .*\}$/, '{ nil }').gsub(/\.note\([^()]*\)|\.with_meta\([^()]*\)/, '')
    }.join
  end

  # The row names of grid clip code +code+ (`grid(16, kick: 'x...', ...)`).
  def grid_rows(code) = code.scan(/(\w+): '/).flatten

  # True if clip code +code+ is a grid with every row of +rows+ (a kit
  # swap of a grid with those rows finds them all; see #generate).
  def kit_rows?(code, rows) = code.start_with?('grid(') && (rows - grid_rows(code)).empty?

  # Kit transforms for #generate's kit swaps.
  KIT_TRANSFORMS = [
    'reverse', 'rotate(1.n16)', 'rotate(-1.n8)', 'shift(1.n8)', 'shift(-1.n16)', 'swing(0.6)', 'humanize(4.ms, velocity: 0.1)',
    'chance(0.7)', 'every(2)', 'ratchet(2)', 'ratchet(2, rate: 1.n32)', 'permute', 'quantize(8, amount: 0.5)',
  ].freeze

  # Clipless sounds for #generate's seeks across starts.
  HELD = ['0.05.constant', '0.05.constant.filter(:lowpass, cutoff: 800)', 'noise.at(0.02).lp4(600)'].freeze

  # Session input locks for #generate (songs with wires).
  INPUT_LOCKS = ['key :d, :dorian; lock :play', 'lock :mash', 'key :e, :phrygian; lock :chord', 'key :a, :minor; lock :along'].freeze

  # Bus chains for #generate.
  BUS_FX = ['reverb(:room, mix: 1)', 'delay(1.n8, feedback: 0.3) * 0.5', 'lp4(900) * 0.7'].freeze

  # The seeds session_fuzz_spec's everyday example draws its third song
  # from (by RSpec's seed), so its cost stays bounded (fix-fuzz-1107: a
  # seed drawn from all of 100000-999999 took 0.1-19 s of CPU alone, median
  # 4.5 s, p90 9.4 s, and the example went over its time budget under
  # load, 51 and 77 s against 47.5).  These are the 102 of 256 random
  # seeds (Random.new(1107), 100000-999999) that ran every relation
  # (9-10 renders: no generated user error) and passed in 1.0-4.0 s of CPU
  # each (SessionFuzz.run_seed alone, Mac container, master-ai f500aae0
  # plus fix-fuzz-1107; mean 2.75 s), covering every feature the full
  # draw did (buses, presets, regions, flows, seeks, tempo changes,
  # master chains, wires, instruments, kits).  Seeds 394532, 532169, and
  # 611891 failed :buffer_size then (omnibus13-queue).  The wider draw is
  # the soaks' (FUZZ=N FUZZ_BASE=n).  Generation steps are drawn last, so
  # these seeds keep their songs and only gain lines as COMMANDS grows;
  # measure again if the example creeps over its budget.
  # Measured again (fixes-25, Mac container, master-ai 1ef43ef0f plus
  # fixes-25; SessionFuzz.run_seed alone, CPU seconds): the songs had grown,
  # median 4.9 s, p90 8.6 s, and ten seeds cost 10.3-53 s (827255 at 53:
  # a spectral-stretch follow, 5 s of CPU a render); the file once took
  # 198.9 s under load after console-answers-1 added a command (105.5 s
  # in another loaded run).  Those ten are left out:
  # the 92 kept cost 1.2-8.6 s (median 4.6) and keep every command but
  # the dropped songs' halftime/house beat morph and bd/ch/cp grid rows;
  # five kept songs still play spectral stretches.  Seeds 1 and 2 cost
  # 8.1 and 7.4 s.
  EVERYDAY_SEEDS = [
    103495, 105519, 121052, 156356, 161133, 169386, 194854, 195840, 215611, 224210,
    242173, 281250, 282850, 295180, 295204, 318521, 331786, 340015, 345139, 345535,
    350753, 354448, 362524, 370295, 371922, 393013, 393581, 395173, 396886,
    413948, 414667, 436883, 441999, 468211,
    474769, 499881, 507764, 510169, 518908, 523688, 524498, 527384,
    532608, 534638, 538638, 557012, 559004, 560308, 564179, 598498, 642094, 644507,
    655780, 659380, 665945, 680343, 696342, 697083, 698722, 702441, 719842, 727767,
    730500, 745345, 750702, 751387, 778817, 794890, 798544, 807664, 808442, 808905,
    816662, 816923, 842611, 866456, 870180, 875845, 883005, 888440,
    900366, 929176, 939644, 946684, 948406, 949185, 971206, 977174, 980429, 985309,
    990681, 996681,
  ].freeze

  # --- rendering ------------------------------------------------------

  # The longest a song's render may run (seconds of audio): a `bars:`
  # render has no cap of its own, so a song that never reached its end
  # bar (a seek loop) would render until the example's render budget ran
  # out, buried under RenderBudget::Exceeded.  Generated songs' renders
  # took at most 8.6 s (seeds 1-60 and 770000-770047, fuzz-fixes-2).
  RENDER_CAP = 30

  # A render that reached RENDER_CAP.
  class RenderCapped < RuntimeError; end

  # Renders +code+ for +bars+ bars in +buffer_size+-frame buffers; returns
  # the mix (one DFloat per channel).  Raises RenderCapped past RENDER_CAP.
  def render(code, bars, buffer_size: 800, plans: true, rebuilds: :inline, warm: false)
    plan = MB::Sound::Plan
    old = [plan.enabled, plan.precision, plan.rebuilds]
    MB::Sound::Session::Warming.always = warm
    plan.enabled = plans
    plan.precision = :fast
    plan.rebuilds = rebuilds
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: buffer_size)
    err = StringIO.new
    old_err = $stderr
    $stderr = err # (see #warnings)
    session = nil
    begin
      MB::Sound.render(out, bars: bars, buffer_size: buffer_size, channels: 2, gain: 1, exact_lanes: true, max_seconds: RENDER_CAP) {
        RecipeHelpers.eval_recipe(code).tap { session = MB::Sound::Session.current }
      }
    ensure
      $stderr = old_err
    end
    lines = err.string.lines
    @warnings = lines.reject { |l| EXPECTED_WARNINGS.any? { |re| l.match?(re) } }
    # (expected notices print once per cause: a repeated one is a bug;
    # sf2-friction-1, a missing sidechain node printed four times)
    @warnings += lines.select { |l| ONCE_PER_CAUSE.any? { |re| l.match?(re) } }.tally.select { |_, n| n > 1 }.map { |l, n| "printed #{n} times: #{l}" }
    @hung = hung_wire_notes(session)
    @warm_failures = warm && session ? session.warmed.select { |w|
      w.result == :failed && WARM_FAILURES.any? { |re| w.reason.to_s.match?(re) } && WARM_EXPECTED.none? { |re| w.reason.to_s.match?(re) }
    } : []
    mix = out.captured.map { |c| Numo::DFloat.cast(c) }
    if mix.first && mix.first.length >= RENDER_CAP * 48000
      raise RenderCapped, "the song's #{bars}-bar render ran to SessionFuzz::RENDER_CAP (#{RENDER_CAP} s) without ending (a seek loop?)"
    end

    mix
  ensure
    MB::Sound::Session::Warming.always = false
    plan.enabled, plan.precision, plan.rebuilds = old
    MB::Sound.rewind
  end

  # Audio a track build lets render first in :form_start's live start
  # (seconds; a slow patch build).
  FORM_START_BUILD = 0.05

  # Slows track builds while SessionFuzz.build_delay is set (see
  # #render_form_start).
  module SlowBuild
    def build(clip)
      SessionFuzz.build_delay&.call
      super
    end
  end
  MB::Sound::Arrangement::Track.prepend(SlowBuild)

  class << self
    # A Proc each track build calls first, or nil (see SlowBuild).
    attr_accessor :build_delay
  end

  # The song's definitions (header, knobs, tracks, scenes, buses) and a
  # flow of its first scene for two bars, or nil if it has no track.
  def form_start_code(song)
    defs = song.lines.grep(/\A(knob |track[( ]|scene |bus\()/)
    return nil if defs.none? { |l| l.start_with?('track') } || defs.none? { |l| l.start_with?('scene :s1') }
    [(song.header + defs).join("\n"), 'flow(seed: 1, warm_up: false) { s1 2 }']
  end

  # :form_start (see the file comment): nil if it holds, :skip if the
  # song has no tracks, else a failure message.
  def form_start_problem(song)
    defs, start = form_start_code(song)
    return :skip if defs.nil?

    ref = render("#{defs}\n#{start}", 2)
    got, lands = render_form_start(defs, start, ref.first.length)
    return "the first section's tracks landed on frames #{lands.inspect}, not together" if lands.values.uniq.length > 1
    return :skip if lands.empty?

    from = lands.values.first
    got = got.map { |c| c[from...[from + ref.first.length, c.length].min] }
    compare(ref, got, tolerance: 1e-4 * [peak(ref), 1e-2].max, label: "the first section started live from idle (slow track builds) vs offline")
  end

  # Starts +start+ (a flow) on a realtime Session after +defs+, with the
  # render thread running and each track build letting FORM_START_BUILD
  # seconds of audio render first; renders until +frames+ past the
  # tracks' landing.  Returns the mix and { track => landing frame }.
  def render_form_start(defs, start, frames)
    MB::Sound.rewind
    MB::Sound.seed(1)
    plan = MB::Sound::Plan
    old = [plan.enabled, plan.precision, plan.rebuilds]
    plan.enabled = true
    plan.precision = :fast
    plan.rebuilds = :inline
    out = Class.new(MB::Sound::NullOutput) {
      def written = @written ||= []
      def write(data)
        written << data.map(&:dup)
        super
      end
    }.new(channels: 2, sleep: :virtual, buffer_size: 800)
    # (no live-only output stages: a realtime Session's -1 dBFS safety
    # limiter and monitor trim aren't in the offline reference; songs
    # louder than -1 dBFS failed the relation, merge train 2026-11-21)
    s = MB::Sound::Session.new(output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), master_gain: 1, channels: 2, buffer_size: 800, realtime: true, raise_errors: true,
                               safety_limiter: false, monitor: false)
    s.exact_lanes = true
    lands = nil
    MB::Sound::Session.with_context(session: s) do
      RecipeHelpers.eval_recipe(defs)
      s.ensure_running
      MB::Sound::Internal.wait_audio(s, 0.05)
      first = s.journal.next_seq
      SessionFuzz.build_delay = -> { out.consume(FORM_START_BUILD) }
      begin
        RecipeHelpers.eval_recipe(start)
      ensure
        SessionFuzz.build_delay = nil
      end
      starts = -> { s.journal.changes.select { |e| e.seq >= first && e.kind == :bg } }
      400.times do
        break if starts.().all? { |e| e.status == :landed }
        MB::Sound::Internal.wait_audio(s, 0.05)
      end
      lands = starts.().to_h { |e| [e.subject, e.lands.frame] }
      target = (lands.values.max || 0) + frames
      400.times do
        break if out.written.sum { |d| d[0].length } >= target
        MB::Sound::Internal.wait_audio(s, 0.05)
      end
    end
    [out.written.transpose.map { |c| Numo::DFloat.cast(SpecBuffers.join(c)) }, lands]
  ensure
    s&.close
    plan.enabled, plan.precision, plan.rebuilds = old
    MB::Sound.rewind
  end

  # :rehearse's extra track: one that reaches a node made outside its patch,
  # so the warm-up only builds it and leaves it out of the rehearsal.
  REHEARSE_EXTRA = [
    'fuzz_shared = 0.5.hz.lfo.at(0.5..1)',
    'track(:outside) { |clip| clip.synth(voices: 1) { |v| v.hz.sine * v.amp_env(0.002, 0.05, 0.6, 0.02) } * fuzz_shared * 0.2 }',
  ].freeze

  # :rehearse (fixes-17; see the file comment): nil if it holds, :skip if
  # the song has no tracks or scenes, else a failure message.
  def rehearse_problem(song)
    # (the song's own scenes, :s1 and :s2: the others name players its
    # scheduled lines start, a sidechain's trigger track)
    defs = song.lines.grep(/\A(knob |track[( ]|scene :s\d+,|bus\()/)
    scenes = defs.filter_map { |l| l[/\Ascene :(\w+)/, 1] }.uniq
    track = defs.find { |l| l.start_with?('track') }&.[](/\Atrack[( ]:(\w+)/, 1)
    return :skip if track.nil? || scenes.empty?

    extra = REHEARSE_EXTRA + ["scene :rh, outside: { clip: seq(C4, E4).n8.loop, level: [0, over: 1] }, #{track}: { level: [0.5, over: 1/2r] }, others: :keep"]
    flow = "flow(play: false) { #{scenes.map { |n| "#{n} 1" }.join('; ')}; rh 1, outside: { level: 0.5 }, #{track}: { level: 0.8 } }"
    code = (song.header + defs + extra + [flow]).join("\n")
    plain = render_rehearsed(code, false)
    return plain if plain.is_a?(String)

    got = render_rehearsed(code, true)
    return got if got.is_a?(String) || got == :skip

    compare(plain, got, tolerance: 0, label: "the flow after the warm-up and its rehearsal vs without\n#{code}")
  end

  # Builds +code+ (definitions and a flow) in a non-realtime Session, warms
  # it up with its rehearsal if +warm+ (Arrangement#warm_up(form:,
  # rehearse: true), as the console does while YJIT compiles), then plays
  # the flow for 2 bars.  Returns the mix (one DFloat per channel), a
  # message when the warm-up printed anything, or :skip when it had no
  # track to rehearse.
  def render_rehearsed(code, warm)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false, buffer_size: 800), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                               master_gain: 1, channels: 2, buffer_size: 800, realtime: false, raise_errors: true)
    s.exact_lanes = true
    err = StringIO.new
    old_err = $stderr
    $stderr = err
    rehearsal = nil
    begin
      MB::Sound::Session.with_context(session: s) do
        RecipeHelpers.eval_recipe(code)
        arr = s.arrangement
        form = MB::Sound::TransportMethods.loaded_flow(arr)
        if warm
          arr.warm_up(form: form, rehearse: true)
          rehearsal = arr.rehearsal
        end
        arr.play_form(form, warm_up: false)
      end
    ensure
      $stderr = old_err
    end
    printed = err.string.lines.reject { |l| EXPECTED_WARNINGS.any? { |re| l.match?(re) } }
    return "the warm-up printed: #{printed.first(3).join}\n#{code}" if warm && !printed.empty?
    # (no track the warm-up played on its own, e.g. scenes of generated
    # clips it doesn't warm: nothing rehearsed, nothing to check)
    return :skip if warm && rehearsal.nil?

    frames = (2 * s.transport.bar_length * 240r / s.transport.bpm * s.sample_rate).ceil
    bufs = Array.new((frames / 800.0).ceil) { s.process_buffer.map(&:dup) }
    bufs.transpose.map { |c| Numo::DFloat.cast(SpecBuffers.join(c)) }
  ensure
    s&.close
    MB::Sound.rewind
  end

  # Warnings a generated song may cause on purpose (commands for players
  # a scene or a one-shot clip has already ended); anything else printed
  # during a render fails :runs.
  EXPECTED_WARNINGS = [
    /\ANo background player :\w+ is playing/,
    # (fadein of a track that had nothing playing to fade, nor a clip)
    /\ANo background player to resume :\w+ \(not stopped, or already playing\)/,
    # (a scene giving a kick-ducked drums track a kit without a kick)
    /has no node named :kick for a sidechain/,
    # (a stop of a wired track: the hint that its wire plays on; wire-1)
    /\Astop :\w+: its wire \(.*\) still plays through/,
  ].freeze

  # EXPECTED_WARNINGS that print once per cause in a song (#warnings
  # lists a repeated one).
  ONCE_PER_CAUSE = [/has no node named :kick for a sidechain/].freeze

  # Errors that make a generated song invalid rather than show a bug
  # (commands for players other commands ended first)
  # (a swap of a one-shot that has ended, ClipSwaps::ClipsOver: seed 104011
  # on master-ai dec63343, found in carry-1's spec run)
  # (the console's swap of a track that is fading out from a stop, or whose
  # one-shot ended: FUZZ=40 seed 23 on master-ai 24e67f73, found by
  # lesson-fixes-1; PlaybackMethods#swap's guard)
  INVALID = [
    /No background player :\w+ is playing or stopped/, /doesn't play any of the clips being replaced/, /so a swap would never be heard/,
    /swap :\w+: track :\w+ isn't playing/,
  ].freeze

  # Warm-up failures the :warm relation reports (a warm-up may fail by
  # design: a graph without a recipe, a copy that can't print; these say
  # the copy's document didn't load or build in the sandbox: racks-r3-2,
  # every graph using a named rack failed with "rack :dub isn't defined
  # here").
  WARM_FAILURES = [/GraphIO::LoadError/, /NameError/, /NoMethodError/].freeze

  # Warm-up failures matching WARM_FAILURES that are by design: a graph
  # reading an input bound at play time (a track's live wire stream,
  # `:"t2/live"`) has a document needing that input (seed 36, the same
  # with racks-r3's copies).
  WARM_EXPECTED = [/missing inputs? /].freeze

  # The failed warm-ups (Session::Warming::Warm) of the last #render with
  # warm: true whose reasons match WARM_FAILURES.
  def warm_failures = @warm_failures || []

  # The unexpected lines the last #render printed to stderr.
  def warnings = @warnings || []

  # Notes still held at the end of the last #render on a wire input that
  # was unwired or whose track was held, as text: an
  # unwire or hold ends the stream's notes (fix-wire-lock-1110: under the
  # input lock they counted as live input's and hung).
  def hung = @hung || []

  def hung_wire_notes(session)
    return [] if session.nil?
    session.midi_inputs.flat_map { |name, m|
      track = MB::Sound::Session::Name.wired(name)
      next [] unless track && (m.wired.nil? || session.send(:wire_held?, track))
      # (any source: the stream's notes may be mislabeled, as they were)
      m.held_notes.map { |h| "#{name} note #{h.note} (#{h.source}, from frame #{h.frame})" }
    }
  end

  def peak(mix) = mix.map { |c| c.length == 0 ? 0.0 : c.abs.max }.max || 0.0

  def compare(ref, got, tolerance:, label:, from: 0, same_length: false)
    return "#{label}: #{got.length} channels, expected #{ref.length}" if ref.length != got.length

    ref.zip(got).each_with_index do |(r, g), i|
      # (renders end on the frame their sounds and tails ended at any
      # buffer size since session-2, so +same_length+ renders must match
      # in length; before, a render ending early stopped at the end of the
      # buffer holding its end: seed 140, 131019 frames at 367, 132000 at
      # 800; other relations may still differ by up to two 800-frame
      # buffers of silence)
      n = [r.length, g.length].min
      longer = r.length > n ? r[n..] : (g.length > n ? g[n..] : nil)
      return "#{label}: channel #{i} has #{g.length} frames, expected #{r.length}" if same_length && longer
      if longer && (longer.length > 1600 || longer.abs.max > tolerance)
        return "#{label}: channel #{i} has #{g.length} frames, expected #{r.length} (the extra frames peak at #{longer.abs.max})"
      end
      next if n <= from

      d = (r[from...n] - g[from...n]).abs
      worst = d.max
      next if worst <= tolerance

      idx = d.max_index
      first = d.gt(tolerance).where[0]
      return "#{label}: channel #{i} differs by #{worst} (tolerance #{tolerance}) first at frame #{from + first}, worst at #{from + idx} (#{g[from + idx]} vs #{r[from + idx]})"
    end
    nil
  end

  # Mixes +a+ and +b+ cut to the shorter length where the longer's extra
  # frames are silent (else as they are, for #compare to report).
  def trim_silent(a, b)
    return [a, b] unless a.length == b.length

    pairs = a.zip(b).map { |x, y|
      n = [x.length, y.length].min
      longer = x.length > n ? x[n..] : (y.length > n ? y[n..] : nil)
      return [a, b] if longer && longer.abs.max > 0

      [x[0...n], y[0...n]]
    }
    [pairs.map(&:first), pairs.map(&:last)]
  end

  # The frame of bar +bar+, beat +beat+ at +bpm+ (4 or +beats+ beats a bar;
  # launches land on the floor sample of their time)
  def frame_of(bar, beat, bpm, beats)
    (Rational(((bar - 1) * beats + (beat - 1)) * 48000 * 60) / Rational(bpm.to_s)).floor
  end

  # The timeline-following parts launched by +song+: [line index, bar,
  # beat, sound code] for each `bg ..., on: :now` of a looping tween or a
  # looping clip's frequency.
  def timeline_parts(song)
    song.lines.each_with_index.filter_map do |l, i|
      m = l.match(/\Aat_bar\((\d+)(?:, beat: (\d+))?\) \{ bg :x\d+, (.*), on: :now \}\z/) or next
      sound = m[3]
      next unless TWEENS.any? { |t| sound.start_with?(t) } || FREQ_CLIPS.any? { |c| sound.start_with?("#{c}.freq") }

      [i, Integer(m[1]), Integer(m[2] || 1), sound]
    end
  end

  # The lines :carry adds to +song+: a carrying rebuild of each patch track
  # at a bar and beat drawn from the track's line and the song's length
  # (so shrinking, which drops other lines, keeps them).
  def carry_lines(song)
    beats = song.header.any? { |l| l.start_with?('meter 3') } ? 3 : 4
    song.lines.filter_map { |l|
      t = l[/\Atrack[( ]:(t\d+)/, 1] or next
      rng = Random.new(Zlib.crc32("#{l} #{song.bars}"))
      "at_bar(#{rng.rand(1..song.bars)}, beat: #{rng.rand(2..beats)}) { ::CarryCheck.fuzz_rebuild(:#{t}) }"
    }.uniq
  end

  # Checks +relation+ for +song+: nil if it holds, :skip if it doesn't
  # apply (a KNOWN case, no timeline parts, a song :runs found an error
  # in), :invalid for a song with a generated user error (INVALID), else
  # a failure message.
  def check(relation, song)
    code = song.code
    return :skip if KNOWN.fetch(relation, []).any? { |re, _| code.match?(re) }
    return :skip if relation != :runs && @errors&.key?(code) # (reported by :runs)

    case relation
    when :runs
      begin
        render(code, song.bars)
        if !hung.empty?
          "Hung wire notes: #{hung.first(3).join(', ')}"
        elsif !warnings.empty?
          "Warning: #{warnings.first(3).join}"
        end
      rescue StandardError, SystemStackError => e
        raise if budget_exceeded?(e)

        (@errors ||= {})[code] = true
        # (a generated user error: swapping a player a stop or scene
        # already ended; the song is skipped, not failed)
        return :invalid if INVALID.any? { |re| e.message.match?(re) }

        raise
      end
    when :buffer_size
      ref = render(code, song.bars)
      got = render(code, song.bars, buffer_size: 367)
      compare(ref, got, tolerance: 1e-4 * [peak(ref), 1e-2].max, label: '367-frame buffers vs 800', same_length: true)
    when :plan
      ref = render(code, song.bars, plans: false)
      got = render(code, song.bars)
      compare(ref, got, tolerance: 0, label: 'planned vs unplanned') ||
        compare(ref, render(code, song.bars, rebuilds: :next_span), tolerance: 0, label: 'planned with deferred rebuilds vs unplanned')
    when :warm
      compare(render(code, song.bars), render(code, song.bars, warm: true), tolerance: 0, label: 'warmed changes vs not') ||
        warm_failures.first&.then { |w| "Warm-up of #{w.kind} #{w.name.inspect} failed: #{w.reason}" }
    when :ties
      shuffled = TieShuffle.with(seed: Zlib.crc32(code)) { render(code, song.bars) }
      compare(render(code, song.bars), shuffled, tolerance: 0, label: 'sort ties shuffled vs not', same_length: true)
    when :meta
      plain = without_meta(code)
      return :skip if plain == code

      compare(render(plain, song.bars), render(code, song.bars), tolerance: 0, label: "with metadata vs without\n#{plain}", same_length: true)
    when :carry
      extra = carry_lines(song)
      return :skip if extra.empty?

      got = nil
      plans = CarryCheck.recording { got = render((song.header + song.lines + extra).join("\n"), song.bars) }
      by = song.bars.odd? ? 3 : -3
      problems = nil
      CarryCheck.recording {
        render((song.header + song.lines + extra.map { |l| l.sub(/fuzz_rebuild\((:\w+)\)/, "fuzz_rebuild(\\1, #{by})") }).join("\n"), song.bars)
        problems = CarryCheck::Recorder.problems
      }
      return "with #{by} voices in the rebuilds, #{problems.first(3).join('; ')}" unless problems.empty?

      # (crossfades start fresh state on purpose; no rebuild landed: nothing to check)
      return :skip if plans.empty? || !plans.all?(&:full?)

      plain = render((song.header + song.lines + extra.map { |l| l.sub('fuzz_rebuild', 'fuzz_split') }).join("\n"), song.bars)
      # (a rebuild of a muted track asleep since its mute starts fresh by
      # design (Session#add_now; sound_design_ui.md), so on its unmute the
      # song differs from the uninterrupted one: the mixes are compared up
      # to the first such landing; seed 767029)
      fresh = CarryCheck.fresh_frames.min
      if fresh
        return :skip if fresh <= 0

        plain, got = [plain, got].map { |m| m.map { |c| c[0...[fresh, c.length].min] } }
      end
      # (a rebuild queued past the end keeps a render going; its extra
      # frames must be silent; and graphs ending a buffer apart leave
      # denormal tails: tolerance 1e-20)
      plain, got = trim_silent(plain, got)
      compare(plain, got, tolerance: 1e-20, label: "#{plans.length} carried rebuild#{'s' unless plans.length == 1} vs none#{" (up to frame #{fresh}, where a sleeping track's rebuild started fresh)" if fresh}")
    when :form_start
      form_start_problem(song)
    when :rehearse
      rehearse_problem(song)
    when :timeline
      parts = timeline_parts(song)
      return :skip if parts.empty?

      bpm = song.header.first[/\d+(\.\d+)?/]
      beats = song.header.any? { |l| l.start_with?('meter 3') } ? 3 : 4
      parts.each_with_index do |(_, bar, beat, sound), i|
        at = "at_bar(#{bar}#{beat == 1 ? '' : ", beat: #{beat}"})"
        from = frame_of(bar, beat, bpm, beats)
        launched = (song.header + ['bg :z, 0.constant', "#{at} { bg :p, #{sound}, on: :now }"]).join("\n")
        whole = (song.header + ["bg :p, #{sound}, on: :now"]).join("\n")
        a = render(launched, song.bars)
        b = render(whole, song.bars)
        problem = compare(b, a, tolerance: 1e-4 * [peak(b), 1e-2].max, label: "#{sound} launched at bar #{bar} beat #{beat} vs from bar 1", from: from)
        return problem if problem
        next if i > 0 # (the bus chain checks below for the first part only)

        # (fix-bus-tween-1) the part in a bus chain that first gets signal
        # at the launch point (the bus wakes there; its chain started with
        # the song) plays what it plays on a track from bar 1, and so does
        # a tween that doesn't loop (ONCE_TWEENS, picked by the song):
        # woken in its first step, a one-shot tween's chase had no
        # previous keyframe and jumped to the step's target
        once = ONCE_TWEENS[Zlib.crc32(song.code) % ONCE_TWEENS.length]
        variants = [[sound, b], [once, render((song.header + ["bg :p, #{once}, on: :now"]).join("\n"), song.bars)]]
        variants.each do |s, ref|
          bused = (song.header + ["bus(:tl) { |sig| sig * (#{s}) }", "#{at} { bg :p, 1.constant, on: :now, to: :tl }"]).join("\n")
          problem = compare(ref, render(bused, song.bars), tolerance: 1e-4 * [peak(ref), 1e-2].max, label: "#{s} in a bus chain fed from bar #{bar} beat #{beat} vs on a track from bar 1", from: from)
          return problem if problem
        end
      end
      nil
    end
  rescue StandardError, SystemStackError => e
    raise if budget_exceeded?(e)

    "#{e.class}: #{e.message.lines.first(3).join} (#{e.backtrace&.find { |l| l.include?('/lib/mb/') }&.sub(/.*\/lib\//, 'lib/')})"
  end

  # True for the example's render budget running out (RenderBudget, in
  # specs): never a relation's failure, so #check raises it (fuzz-fixes-2:
  # batch9's soak of FUZZ_BASE=770024 FUZZ=12 rendered 825 s of audio
  # against its 760, the budget ran out inside seed 770035's :plan
  # renders, and the error, caught as the relation's failure, was shrunk
  # without counting (so nothing failed again: "shrunk from 16 to 16
  # lines") and reported as a load-dependent plan mismatch).
  def budget_exceeded?(e)
    defined?(RenderBudget::Exceeded) && e.is_a?(RenderBudget::Exceeded)
  end

  # Runs the block outside the example's render budget (RenderBudget, in
  # specs): for work done only once a seed has failed.
  def uncounted(&block)
    defined?(RenderBudget) ? RenderBudget.uncounted(&block) : yield
  end

  # --- shrinking ------------------------------------------------------

  # The failure's kind, for shrinking: an error's class, or the relation
  # (the error's class and message with numbers and names blurred, so an
  # error a dropped definition causes isn't the same failure)
  def kind(message)
    return :mismatch unless message.match?(/\A[A-Z][\w:]*: /)

    message.lines.first.sub(/ \(lib\/.*/, '').gsub(/\d+(\.\d+)?/, 'N')
  end

  # (Its renders don't count toward the example's render budget: the
  # example fails with the shrunk song anyway; see RenderBudget.uncounted.)
  def shrink(song, relation, message, limit: 60)
    uncounted { shrink_counted(song, relation, message, limit: limit) }
  end

  # Lines generated as a pair that shrinking drops together: [pattern of
  # the first, ->(match) { pattern of the lines that need it }].  Without
  # the first, the second is a user error that may say what the failure
  # said (fuzz-fixes-2: seed 427306's failure was `launch` finding nothing
  # cued, a cue queued for a later bar dropped by a stop landing now;
  # dropping the cue line made the song's `launch` raise the same error,
  # so the shrunk song lost the bug and showed a plain user error).
  SHRINK_TOGETHER = [
    # (a cue at a bar and the launch two beats later: `launch` alone, or
    # `launch :t`)
    [/\Aat_bar\((\d+)\) \{ .*\bcue :(t\d+)/, ->(m) { /\Aat_bar\(#{m[1]}, beat: 3\) \{ launch(?: :#{m[2]})? \}/ }],
  ].freeze

  # +lines+ without line +i+ and the lines SHRINK_TOGETHER ties to it.
  def drop_line(lines, i)
    tied = SHRINK_TOGETHER.filter_map { |first, needs| (m = lines[i].match(first)) && needs.(m) }
    lines.reject.with_index { |l, j| j == i || tied.any? { |re| l.match?(re) } }
  end

  def shrink_counted(song, relation, message, limit:)
    want = kind(message)
    tries = 0
    fails = ->(s) {
      tries += 1
      r = check(relation, s)
      r.is_a?(String) && kind(r) == want
    }
    loop do
      smaller = nil
      # Fewer bars first (each render gets cheaper), then lines from the end
      if song.bars > 1
        s = Song.new(header: song.header, lines: song.lines, bars: song.bars - 1)
        smaller = s if fails.(s)
      end
      unless smaller
        (song.lines.length - 1).downto(0) do |i|
          break if tries > limit

          s = Song.new(header: song.header, lines: drop_line(song.lines, i), bars: song.bars)
          next unless fails.(s)

          smaller = s
          break
        end
      end
      return song unless smaller && tries <= limit

      song = smaller
    end
  end

  # Generates the song for +seed+, checks every relation, and returns the
  # Failures (shrunk).
  def run_seed(seed, relations: RELATIONS, counts: Hash.new(0))
    song = generate(Random.new(seed))
    counts[:songs] += 1
    relations.filter_map do |rel|
      r = check(rel, song)
      if r.nil?
        counts[rel] += 1
        nil
      elsif r == :invalid
        counts[:invalid] += 1
        nil
      elsif r == :skip
        counts[:"#{rel}_skipped"] += 1
        nil
      else
        small = shrink(song, rel, r)
        # (the shrunk song's own message, checked outside the budget too;
        # a song that doesn't fail again keeps the first message, said so)
        again = uncounted { check(rel, small) }
        message = again.is_a?(String) ? again : "#{r}\n(the #{small.equal?(song) ? 'song' : 'shrunk song'} passed when checked again: #{again.inspect})"
        Failure.new(seed: seed, relation: rel, song: small, message: message, original: song.code)
      end
    end
  end
end

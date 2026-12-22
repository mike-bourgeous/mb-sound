require 'digest'
require_relative '../../../../support/ui_helpers'

# Live literals (envelope-view-1): a number in a track's patch (or a graph
# document's param) bound to a new knob by `bind`, the patch rebuilt with
# knob(...) in that argument's place and swapped in at the track's launch
# point; the same samples at the knob's starting value, turning moves
# them, undo brings the literal back, takes replay it.  Also the recipe
# keys (Recipe.counting, .key_of, .substituting) it names calls with, and
# the inspector's Enter on a literal param.
RSpec.describe(MB::Sound::Arrangement::LiteralBinding, :aggregate_failures, every_track: false) do
  LEAD = ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(1200.hz, resonance: 0.25) * v.amp_env(0.05, 0.2, 0.5, 0.3) } }

  after { MB::Sound.rewind }

  # A Session playing LEAD on track :lead (or +patch+ on +track+, from
  # +clip+), 4 buffers in, captured; +act+ runs then (in its context),
  # then +buffers+ more.
  def play(act = nil, track: :lead, patch: LEAD, clip: MB::Sound.seq(MB::Sound::E3, MB::Sound::G3).n4.loop, buffers: 200)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(track, &patch)
      MB::Sound.bg(track, clip)
    end
    4.times { s.process_buffer }
    result = act && MB::Sound::Session.with_context(session: s) { act.call(s) }
    buffers.times { s.process_buffer }
    [s, Numo::DFloat.cast(out.captured[0]), result]
  end

  # The same rebuild as a bind, without binding: the track's patch built
  # again at its launch point, carrying the running state (Session::Carry).
  REBUILD = ->(s) {
    arr = s.arrangement
    tr = arr.tracks.values.first
    s.command('rebuild') { arr.send(:start_track, tr, tr.clip, arr.send(:resolve, tr.q || arr.quant, tr, MB::Sound::LaunchPoint::NONE), nil, carry: true) }
  }

  # REBUILD on the next buffer, as `bind ..., on: :now` lands.
  REBUILD_NOW = ->(s) {
    arr = s.arrangement
    tr = arr.tracks.values.first
    s.command('rebuild') { arr.send(:start_track, tr, tr.clip, arr.send(:resolve, tr.q || arr.quant, tr, MB::Sound::LaunchPoint.on(:now)), nil, carry: true) }
  }

  def code_of(s, track = :lead)
    r = MB::Sound::UI::Inspect.roots(s.ui_graphs[track]).first
    (r.respond_to?(:to_ruby) ? r : MB::Sound::GraphNode::Recipe.bundle_of(r)).to_ruby # (a preset ending in .pan: its bundle)
  end

  before { @sessions = [] }
  after { @sessions.each(&:close) }

  it 'names recorded calls by where they were made, and builds the same code again with some arguments substituted' do
    rec = MB::Sound::GraphNode::Recipe
    g = rec.counting { LEAD.call(MB::Sound.seq(MB::Sound::C3).notes) }
    lp4 = g.graph.find { |n| n.is_a?(MB::Sound::GraphNode::FourPole) }
    call = lp4.instance_variable_get(:@graph_recipe).call
    expect(rec.key_of(call)).to eq([:top, :synth, 0, :lp4, 0])
    outside = LEAD.call(MB::Sound.seq(MB::Sound::C3).notes).graph.find { |n| n.is_a?(MB::Sound::GraphNode::FourPole) }
    # (a build block outside a counting block is the top level of its calls)
    expect(rec.key_of(outside.instance_variable_get(:@graph_recipe).call)).to eq([:top, :lp4, 0])
    expect(rec.key_of(MB::Sound::GraphNode::Recipe.record_of(220.hz.saw.lp4(800)).call)).to be_nil # (not counted: no key)

    seen = []
    sub = { [:top, :synth, 0, :lp4, 0] => ->(args, kwargs) { seen << kwargs[:resonance]; [args, kwargs.merge(resonance: 0.5)] } }
    g2 = rec.substituting(sub) { LEAD.call(MB::Sound.seq(MB::Sound::C3).notes) }
    expect(seen.length).to be >= 2 # (every lane: the voices and spares)
    expect(seen.uniq).to eq([0.25])
    expect(g2.to_ruby).to include('lp4(1200.hz, resonance: 0.5)')
  end

  # (surface-hands-on-2: the instrument sweep's first touch on a `.at(...)`
  # amplitude ran `bind :t, at: :frequency, nth: 1`, whose at: is bind's
  # launch point: "Unknown launch point :frequency")
  it 'writes a call named like one of bind\'s options in braces, and that line binds it' do
    patch = ->(c) { c.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.05, 0.2, 0.5, 0.3) }.at(0.5) }
    s, = play(->(_s) { MB::Sound.bind(:lead, { at: :amplitude }) }, patch: patch, buffers: 4)
    expect(s.knob_named(:"lead/amplitude")&.latest_value).to eq(0.5) # (no "Unknown launch point")
    roots = MB::Sound::UI::Inspect.roots(s.ui_graphs[:lead])
    t = described_class::Target.new(kind: :call, call_name: :at, nth: 0, key: nil, slot: nil, param: :amplitude, value: 0.5, document: nil, arg: :amplitude, mode: nil, range: nil)
    expect(described_class.line(:lead, t)).to eq('bind :lead, { at: :amplitude }')
    expect(described_class::BIND_OPTIONS).to eq(MB::Sound::ArrangementMethods.instance_method(:bind).parameters.filter_map { |k, n| n if k == :key })
    expect(roots).not_to be_empty
  end

  it 'binds a literal to a new knob: the same samples at its starting value, then turning moves them' do
    [
      [{ lp4: :resonance }, :"lead/resonance", 0.25, 'resonance: knob(:"lead/resonance")'],
      [{ lp4: :cutoff }, :"lead/cutoff", 1200.0, 'lp4(knob(:"lead/cutoff"), resonance: 0.25)'],
      [{ amp_env: :attack }, :"lead/attack", 0.05, 'amp_env(knob(:"lead/attack"), 0.2, 0.5, 0.3)'],
      [{ amp_env: :sustain }, :"lead/sustain", 0.5, 'amp_env(0.05, 0.2, knob(:"lead/sustain"), 0.3)'],
      [{ amp_env: :release }, :"lead/release", 0.3, 'amp_env(0.05, 0.2, 0.5, knob(:"lead/release"))'],
    ].each do |what, kname, value, code|
      s, bound, entry = play(->(_) { MB::Sound.bind(:lead, what) })
      _, ref, = play(REBUILD)
      expect(entry.to_s).to eq('bg :lead lands 2:1 (queued)'), what.inspect
      expect(s.knobs[kname].value).to be_within(1e-12).of(value)
      expect(code_of(s)).to include(code)
      expect(bound.length).to eq(ref.length)
      expect((bound - ref).abs.max).to eq(0.0), "#{what}: #{(bound - ref).abs.max}"
      expect(bound.abs.max).to be > 0.05
    end

    # The knob ranges come from the Param names table, holding the value
    s, = play(->(_) { MB::Sound.bind(:lead, amp_env: :attack) })
    expect(s.knobs[:"lead/attack"].spec.range).to eq(0.0001..10.0)
    expect(s.knobs[:"lead/cutoff"]).to be_nil

    # Turning moves it
    s, bound, = play(->(_) { MB::Sound.bind(:lead, lp4: :resonance) })
    _, ref, = play(REBUILD, buffers: 260)
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"lead/resonance", 0.9) }
    60.times { s.process_buffer }
    turned = Numo::DFloat.cast(s.output.captured[0])
    expect((turned[0...bound.length] - ref[0...bound.length]).abs.max).to eq(0.0)
    expect((turned[bound.length..] - ref[bound.length..]).abs.max).to be > 0.01
  end

  it 'binds a graph document\'s param like a preset keyword (already a knob on its track: TrackKnobs)' do
    reese = ->(c) { MB::Sound.preset(:dnb_reese, midi: c) }
    clip = MB::Sound.seq(MB::Sound::E1, MB::Sound::G1).n4.loop
    s, bound, kn = nil
    expect {
      s, bound, kn = play(->(_) { MB::Sound.bind(:bass, :cutoff) }, track: :bass, patch: reese, clip: clip)
    }.to output(/already knob :"bass\/cutoff"/).to_stdout
    _, ref, = play(nil, track: :bass, patch: reese, clip: clip) # (nothing to rebuild)
    expect(kn).to eq(:"bass/cutoff")
    expect(s.knobs[:"bass/cutoff"].value).to eq(2400.0)
    expect(code_of(s, :bass)).to include('filter(:lowpass, cutoff: knob(:"bass/cutoff") * lfo')
    expect((bound - ref).abs.max).to eq(0.0)

    # A preset's own numbers bind too, calls reached through its stereo
    # bundle included (editability-1; before, "quality is fixed in the
    # dnb_reese preset" while the inspector offered the document's other
    # calls' binds): the same samples at the knob's starting value
    roots = Array(s.arrangement.instance_variable_get(:@built)[:bass])
    wrapper = roots.flat_map { |r| MB::Sound::GraphNode.graph(r) }.grep(MB::Sound::Filter::SampleWrapper).first
    t = described_class.target(roots, wrapper, :quality)
    expect([t.kind, t.call_name, t.value]).to eq([:call, :filter, 0.7])
    s2, bound2, = play(->(_) { MB::Sound.bind(:bass, filter: :quality, nth: 1) }, track: :bass, patch: reese, clip: clip) # (the 2nd filter call: the 1st is the lowpass, reese-slope-1)
    _, ref2, = play(REBUILD, track: :bass, patch: reese, clip: clip)
    expect(s2.knobs[:"bass/quality"].value).to eq(0.7)
    expect((bound2 - ref2).abs.max).to eq(0.0)

    # Numbers made inside library code (no recorded call) say so in the
    # user's terms, naming the preset's params, never a node class
    expect(described_class.unrecorded(roots, :quality)).to eq('quality is fixed in the dnb_reese preset; bind its params instead: cutoff, lfo_depth, lfo_bars, resonance, slope, low_cut, drive, glide')
  end

  # (editability-1: tine_piano ends in a stereo `.pan(...)`, so its root
  # is the Pan, a ChannelMixer with no #graph, and its Document is on the
  # Channels bundle: bind found none of its calls, "env isn't in the
  # track's graph", and didn't know it was a preset)
  it 'binds the literals of a preset whose root is a ChannelMixer (tine_piano): the same samples at their values' do
    tine = ->(c) { MB::Sound.preset(:tine_piano, midi: c) }
    clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop
    _, ref, = play(REBUILD_NOW, track: :keys, patch: tine, clip: clip, buffers: 30)
    [
      [{ env: :attack }, 2, :"keys/attack", 0.001, 'v.env(knob(:"keys/attack"), 1.4, 0, 0.3, gm: false)'],
      [{ filter: :quality }, 0, :"keys/quality", 0.7, 'quality: knob(:"keys/quality")'],
      [{ at: :amplitude }, 0, :"keys/amplitude_at", 0.3, 'lfo.at(knob(:"keys/amplitude_at"))'],
    ].each do |what, nth, kname, value, code|
      s, bound, = play(->(_) { MB::Sound.bind(:keys, what, nth: nth, on: :now) }, track: :keys, patch: tine, clip: clip, buffers: 30)
      expect(s.knobs[kname]&.value).to be_within(1e-12).of(value), what.inspect
      expect(code_of(s, :keys)).to include(code)
      expect(bound.length).to eq(ref.length)
      expect((bound - ref).abs.max).to eq(0.0), "#{what}: #{(bound - ref).abs.max}"
      expect(bound.abs.max).to be > 0.01
      s.close
      @sessions.delete(s)
    end
  end

  it 'is one undo step: the old patch and graph come back' do
    s, = play(->(_) { MB::Sound.bind(:lead, lp4: :resonance) })
    expect(code_of(s)).to include('knob(:"lead/resonance")')
    expect(s.arrangement.tracks[:lead].patch).to respond_to(:literal_bindings)
    MB::Sound::Session.with_context(session: s) { MB::Sound.undo(on: :now) }
    4.times { s.process_buffer }
    expect(code_of(s)).to include('resonance: 0.25')
    expect(s.arrangement.tracks[:lead].patch).not_to respond_to(:literal_bindings)
    # Binding twice keeps both (the second wraps the first's patch)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.bind(:lead, lp4: :resonance, on: :now)
      MB::Sound.bind(:lead, amp_env: :release, on: :now)
    end
    4.times { s.process_buffer }
    expect(code_of(s)).to include('knob(:"lead/resonance")', 'knob(:"lead/release")')

    # A set document saves the patch reading the knobs (the user's block,
    # built with the bindings)
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'bound')
    # (with the clip the track holds, fix-batch-1102b)
    expect(text).to include('knob :"lead/resonance"', 'lp4(1200.hz, resonance: knob(:"lead/resonance"))', 'knob(:"lead/release")')
    expect(text).to match(/^lead = .*\ntrack\(:lead, lead\) \{ \|c\|$/)
    s2 = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    @sessions << s2
    doc = MB::Sound::GraphIO.load(text, session: s2)
    expect(MB::Sound::GraphIO.dump(doc.session.arrangement, name: 'bound').lines.reject { |l| l.include?('saved:') }).to eq(text.lines.reject { |l| l.include?('saved:') })
  end

  # arm-monitor-fx-1: an armed track's monitor (the keyboard through the
  # patch) kept the patch from before the bind.  (The monitor's build
  # doesn't read the knob yet: a LiveClip's `synth` isn't a recorded call,
  # so the bound call's key, [:top, :synth, 0, :lp4, 0], isn't the
  # monitor's [:top, :lp4, 0]; a question in the branch's report.)
  it "rebuilds an armed track's monitor from the bound patch, and undo puts the old monitor back" do
    old = nil
    s, = play(->(s) {
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
      MB::Sound.arm(:lead)
      s.process_buffer
      old = s.ui_graphs[:'lead/live']
      MB::Sound.bind(:lead, lp4: :resonance)
    }, buffers: 4)
    bound = s.ui_graphs[:'lead/live']
    expect(bound).not_to equal(old)
    expect(s.arrangement.copy_problems).to be_empty
    MB::Sound::Session.with_context(session: s) { MB::Sound.undo(on: :now) }
    4.times { s.process_buffer }
    expect(s.ui_graphs[:'lead/live']).not_to equal(bound)
    expect(s.arrangement.tracks[:lead].patch).not_to respond_to(:literal_bindings)
    expect(s.arrangement.copy_problems).to be_empty
    MB::Sound::Session.with_context(session: s) { MB::Sound.disarm(:lead) }
  end

  it "rebuilds a cued track's copy reading the new knob, at once, and undo puts the literal back" do
    reads = ->(s) { s.arrangement.send(:reads_knob?, MB::Sound::UI::Inspect.roots(s.ui_graphs[:'lead/cue']), :"lead/resonance") }
    s, = play(->(s) {
      MB::Sound.cue(:lead, MB::Sound.seq(MB::Sound::A3).n4.loop)
      s.process_buffer
      expect(reads.(s)).to eq(false)
      MB::Sound.bind(:lead, lp4: :resonance)
    }, buffers: 2)
    expect(reads.(s)).to eq(true)
    expect(s.arrangement.copy_problems).to be_empty
    MB::Sound::Session.with_context(session: s) { MB::Sound.undo(on: :now) }
    4.times { s.process_buffer }
    expect(reads.(s)).to eq(false)
    expect(s.arrangement.copy_problems).to be_empty
  end

  it 'shows a tone\'s width once, as the number its pwm, skew, or pulse gave, before and after its bind' do
    { pwm: ->(v) { v.hz.square.pwm(0.3) }, skew: ->(v) { v.hz.triangle.skew(0.3) }, pulse: ->(v) { v.hz.tone.saw.pulse(0.3) } }.each do |name, osc|
      s, = play(patch: ->(c) { c.synth(voices: 1) { |v| osc.(v) * v.amp_env(0.05, 0.2, 0.5, 0.3) } }, buffers: 1)
      g = MB::Sound::UI::Inspect::Gatherer.new
      widths = -> { g.call(s, { track: :lead }).nodes.flat_map(&:entries).select { |e| e.label.include?('width') } }
      before = widths.()
      expect(before.length).to eq(1), "#{name}: #{before.map(&:label)}"
      expect(before[0]).to have_attributes(value: 0.3, line: /\Abind :lead, #{name}: :width/)
      MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval("#{before[0].line}, on: :now") }
      8.times { s.process_buffer }
      expect(widths.().map(&:name)).to eq([:"lead/width_#{name}"]), name.to_s
    end
  end

  it 'says why a param can\'t be bound' do
    s, = play(nil, buffers: 2)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.bg(:pad, 220.hz.saw.lp4(800, resonance: 0.3))
      expect { MB::Sound.bind(:pad, lp4: :resonance) }.to raise_error(ArgumentError, /No track :pad/)
      MB::Sound.track(:pad2, 220.hz.saw.lp4(800, resonance: 0.3))
      expect { MB::Sound.bind(:pad2, lp4: :resonance) }.to raise_error(described_class::Error, /pad2 plays a graph, not a patch/)
      expect { MB::Sound.bind(:lead, synth: :voices) }.to raise_error(described_class::Error, /voices of synth is a count \(2; read once while the patch builds\): shown read-only/)
      expect(s.knobs).not_to have_key(:"lead/voices")
      expect { MB::Sound.bind(:lead, lp5: :resonance) }.to raise_error(described_class::Error, /no lp5 in the track's graph \(did you mean lp4\?\)/)
      expect { MB::Sound.bind(:lead, lp4: :drive) }.to raise_error(described_class::Error, /drive isn't an argument of lp4/)
      expect { MB::Sound.bind(:lead, :cutoff) }.to raise_error(described_class::Error, /no document param :cutoff/)
      MB::Sound.bind(:lead, lp4: :resonance, on: :now)
    end
    2.times { s.process_buffer }
    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.bind(:lead, lp4: :resonance) }.to raise_error(described_class::Error, /resonance of lp4 is not a number/)
    end
  end

  # A sweep (fixes-1030; settings from research-snapshot-mutability's
  # probe_live.rb): every effect setting binds, live (the rebuilt patch
  # reads the knob; effects returning bundles, ping_pong, multitap, chorus,
  # are found through their outputs) or, for one read once while the patch
  # builds, as a build knob (editability-1: each turn rebuilds; before,
  # refused with one line saying it is fixed when the patch builds).  A
  # new effect, or a setting that becomes live, goes in this table.
  BIND_SWEEP = {
    'reverb(:hall, ...)' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.reverb(:hall, **o) } }, :reverb,
      { lowpass: 8000, highpass: 100, drive: 0.5, crush: 0.2, shimmer: 0.3, stretch: 1.2, mix: 0.3, wet: 0.5, dry: 1, level: 1, predelay: 0.02 },
      {}],
    'reverb(room_size:, decay:)' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.reverb(**{ room_size: 0.5, decay: 2.0, damping: 0.4 }.merge(o)) } }, :reverb,
      {}, { room_size: 0.5, decay: 2.0, damping: 0.4 }],
    'delay' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.delay(0.3, **o) } }, :delay,
      { feedback: 0.5, wet: 0.5, dry: 1 }, {}],
    'ping_pong' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.ping_pong(0.25, **o) } }, :ping_pong,
      { feedback: 0.5, spread: 1, mix: 0.5 }, {}],
    'ping_pong into a reverb' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.ping_pong(0.25, **o).reverb(:room, mix: 0.2) } }, :ping_pong,
      { feedback: 0.5 }, {}],
    'multitap with feedback' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.multitap(0.2, 0.3, **o) } }, :multitap,
      { feedback: 0.3 }, {}],
    'tape_echo(:dub, ...)' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.tape_echo(:dub, **o) } }, :tape_echo,
      { time: 0.3, feedback: 0.6, mix: 0.5, tone: 2000, low_cut: 100, drive: 0.5, wow: 0.3, flutter: 0.3 }, {}],
    'chorus(:juno2, ...)' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.chorus(:juno2, **o) } }, :chorus,
      { rate: 0.5, depth: 0.5, mix: 0.5 }, {}],
    'formant(:a, :o, ...)' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.formant(:a, :o, **o) } }, :formant,
      { morph: 0.5, shift: 2, width: 1 }, {}],
    'lp4' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw.lp4(1000, **o) * v.amp_env(0.01, 0.1, 0.5, 0.1) } } }, :lp4,
      { resonance: 0.3, drive: 1.5 }, {}],
    'compress' => [->(o) { ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.compress(**o) } }, :compress,
      { attack: 0.01, release: 0.1, threshold: -20.db, ratio: 4, mix: 0.8 }, {}],
  }.freeze

  it 'binds every effect setting: live ones to a knob, fixed ones as build knobs (sweep)' do
    BIND_SWEEP.each do |label, (patch, method, live, fixed)|
      live.merge(fixed).each do |setting, value|
        s, _, result = play(->(_) {
          begin
            MB::Sound.bind(:fx, method => setting)
          rescue described_class::Error => e
            e
          end
        }, track: :fx, patch: patch.({ setting => value }), buffers: 2)
        what = "#{label} #{setting}"
        expect(result).not_to be_a(Exception), "#{what}: #{result.inspect}"
        knobs = s.knobs.keys.grep(/\Afx\//)
        expect(knobs).not_to be_empty, what
        expect(knobs.any? { |k| s.arrangement.build_knob?(k) }).to eq(!live.key?(setting)), what
        s.close
        @sessions.delete(s)
      end
    end
  end

  # The same settings in a track's effect block (fx-recipes-1): each bound
  # to :"fx/fx/<setting>", live ones as knobs, fixed ones as build knobs
  INSERT_SWEEP = {
    'reverb(:hall, ...)' => ->(o) { ->(sig) { sig.reverb(:hall, **o) } },
    'reverb(room_size:, decay:)' => ->(o) { ->(sig) { sig.reverb(**{ room_size: 0.5, decay: 2.0, damping: 0.4 }.merge(o)) } },
    'delay' => ->(o) { ->(sig) { sig.delay(0.3, **o) } },
    'ping_pong' => ->(o) { ->(sig) { sig.ping_pong(0.25, **o) } },
    'multitap with feedback' => ->(o) { ->(sig) { sig.multitap(0.2, 0.3, **o) } },
    'tape_echo(:dub, ...)' => ->(o) { ->(sig) { sig.tape_echo(:dub, **o) } },
    'chorus(:juno2, ...)' => ->(o) { ->(sig) { sig.chorus(:juno2, **o) } },
    'compress' => ->(o) { ->(sig) { sig.compress(**o) } },
    'lp4' => ->(o) { ->(sig) { sig.lp4(1000, **o) } },
  }.freeze

  it 'binds every effect setting inside a track\'s effect block the same way (sweep)' do
    plain = ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
    INSERT_SWEEP.each do |label, block|
      _, method, live, fixed = BIND_SWEEP.fetch(label)
      live.merge(fixed).each do |setting, value|
        insert = block.({ setting => value })
        s, _, result = play(->(_) {
          begin
            MB::Sound.fx(:fx, insert, on: :now)
            MB::Sound.bind(:fx, method => setting)
          rescue described_class::Error => e
            e
          end
        }, track: :fx, patch: plain, buffers: 2)
        what = "#{label} #{setting}"
        expect(result).not_to be_a(Exception), "#{what}: #{result.inspect}"
        knobs = s.knobs.keys.grep(%r{\Afx/fx/})
        expect(knobs).not_to be_empty, what
        expect(knobs.any? { |k| s.arrangement.build_knob?(k) }).to eq(!live.key?(setting)), what
        s.close
        @sessions.delete(s)
      end
    end
  end

  # (delays-2, 2026-10-31: the maintainer's "Mix should just be a gain
  # control that can be adjusted with a knob, no rebuild needed")
  it 'binds a reverb\'s mix: the same samples at its starting value, then turning moves them without a rebuild' do
    patch = ->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) }.reverb(:hall, mix: 0.25) }
    s, bound, = play(->(_) { MB::Sound.bind(:pad, reverb: :mix) }, track: :pad, patch: patch, buffers: 120)
    _, ref, = play(REBUILD, track: :pad, patch: patch, buffers: 180)
    expect(s.knobs[:"pad/mix"].value).to eq(0.25)
    expect(code_of(s, :pad)).to include('reverb(:hall, mix: knob(:"pad/mix"))')
    expect((bound - ref[0...bound.length]).abs.max).to eq(0.0)

    graph = s.ui_graphs[:pad]
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"pad/mix", 0.9) }
    60.times { s.process_buffer }
    expect(s.ui_graphs[:pad]).to equal(graph) # (no rebuild)
    turned = Numo::DFloat.cast(s.output.captured[0])
    expect((turned[0...bound.length] - ref[0...bound.length]).abs.max).to eq(0.0)
    expect((turned[bound.length..] - ref[bound.length..]).abs.max).to be > 0.01
  end

  # Note 15 (editability-1): settings the code didn't write (a keyword
  # left at its default, an lfo's frequency given by the Pitch it was
  # called on, a tone's starting phase) and settings read once while
  # building bind as build knobs: the patch is given the knob's value as
  # it builds, so the samples are the same by construction, and a turn
  # rebuilds the track.
  UNWRITTEN = ->(c) {
    c.synth(voices: 2) { |v| (v.hz.saw.filter(:lowpass, cutoff: 900) + v.hz.sine * 0.3) * v.amp_env(0.01, 0.1, 0.5, 0.1) }.softclip(0.4, 0.9) * (4.8.hz.lfo.at(0.2) + 0.8)
  }

  it 'binds settings the code didn\'t write, and ones read while building, as build knobs: the same samples, a turn rebuilds' do
    _, ref, = play(REBUILD, track: :pad, patch: UNWRITTEN)
    [
      [{ filter: :quality }, :"pad/quality", Math.sqrt(0.5), 'filter(:lowpass, cutoff: 900, quality: 0.7071067811865476)'],
      [{ softclip: :threshold }, :"pad/threshold", 0.4, 'softclip(0.4, 0.9)'],
      [{ lfo: :frequency }, :"pad/frequency", 4.8, '4.8.hz.lfo'],
      [{ sine: :phase }, :"pad/phase", 0.0, 'sig.sine'],
    ].each do |what, kname, value, code|
      s, bound, entry = play(->(_) { MB::Sound.bind(:pad, what) }, track: :pad, patch: UNWRITTEN)
      expect(entry.to_s).to eq('bg :pad lands 2:1 (queued)'), what.inspect
      expect(s.knobs[kname]&.value).to be_within(1e-9).of(value), what.inspect # (a dB-ranged knob holds 0.4 as 0.4000000000202974; the build gets 0.4)
      expect(s.arrangement.build_knob?(kname)).to eq(true), what.inspect
      expect(code_of(s, :pad)).to include(code), what.inspect
      expect((bound - ref).abs.max).to eq(0.0), "#{what}: #{(bound - ref).abs.max}"
      s.close
      @sessions.delete(s)
    end

    # A turn rebuilds the track with the new value (one undo step)
    s, bound, = play(->(_) { MB::Sound.bind(:pad, lfo: :frequency) }, track: :pad, patch: UNWRITTEN)
    graph = s.ui_graphs[:pad]
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"pad/frequency", 2, on: :now) }
    40.times { s.process_buffer }
    expect(s.ui_graphs[:pad]).not_to equal(graph)
    expect(code_of(s, :pad)).to include('2.hz.lfo')
    turned = Numo::DFloat.cast(s.output.captured[0])
    expect((turned[0...bound.length] - ref[0...bound.length]).abs.max).to eq(0.0)
    expect((turned[bound.length..] - (ref[bound.length..] rescue 0)).abs.max).to be > 0.001 if ref.length > bound.length
  end

  # Note 15 (editability-1): kits take their voices' settings as params.
  # Each voice's settings (tune, decay, tone, ...) bind as the track's
  # knobs (:"drums/kick_decay"), written or not, under the name the code
  # used for the voice.  Since kit-live-1 (the maintainer's "Yes, live kit
  # knobs", 2026-11-02) they are live knobs: the kit is given the knob and
  # reads it as a node, so a turn sweeps it without a rebuild, and at the
  # setting's value the kit plays the same samples (bit for bit here).
  it 'binds drum kit voice settings as live knobs: the same samples, a turn sweeps them' do
    beat = MB::Sound.grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', hat: 'x.x.x.x.x.x.x.x.').loop
    [
      [->(c) { MB::Sound.tr909(c) }, { tr909: :kick_decay }, :"drums/kick_decay", 0.55],
      [->(c) { MB::Sound.tr909(c, bd: { tune: 52 }) }, { tr909: :kick_tune }, :"drums/kick_tune", 52],
      [->(c) { MB::Sound.tr909(c) }, { tr909: :closed_hat_tune }, :"drums/closed_hat_tune", -3],
      [->(c) { MB::Sound.tr808(c, snare: { snappy: 0.5 }) }, { tr808: :snare_snappy }, :"drums/snare_snappy", 0.5],
      [->(c) { MB::Sound.tr808(c) }, { tr808: :kick_tone }, :"drums/kick_tone", nil],
      [->(c) { MB::Sound.kit(c) { voice(:kick, tune: 48) { |h| h.body(h.tune, decay: 0.4) }; tr909 :snare, :closed_hat } }, { kit: :kick_tune }, :"drums/kick_tune", 48],
      # (a borrowed design's ranged knob: the fitted 909 kick's drop binds
      # with the range it declared; kick-lib-1)
      [->(c) { MB::Sound.kit(c) { borrow :fit909_kick; tr909 except: :kick } }, { kit: :kick_drop }, :"drums/kick_drop", 0.283811, 0.0..0.8],
    ].each do |patch, what, kname, value, range|
      _, ref, = play(REBUILD, track: :drums, patch: patch, clip: beat, buffers: 150)
      s, bound, entry = play(->(_) { MB::Sound.bind(:drums, what) }, track: :drums, patch: patch, clip: beat, buffers: 150)
      expect(entry.to_s).to eq('bg :drums lands 2:1 (queued)'), what.inspect
      expect(s.knobs[kname]&.value).to be_within(1e-9).of(value), what.inspect if value
      expect(s.knobs[kname].range).to eq(range), what.inspect if range
      expect(s.arrangement.build_knob?(kname)).to eq(false), what.inspect
      expect(code_of(s, :drums)).to include("{ #{what.values.first.to_s.split('_').last}: knob(:\"#{kname}\") }"), what.inspect
      expect(Digest::MD5.hexdigest(bound.to_binary)).to eq(Digest::MD5.hexdigest(ref.to_binary)), "#{what}: #{(bound - ref).abs.max}"
      expect(bound.abs.max).to be > 0.01
      s.close
      @sessions.delete(s)
    end

    # The inspector shows each voice's settings as its row, and the bind
    # (Left/Right, Enter) for each
    s, = play(nil, track: :drums, patch: ->(c) { MB::Sound.tr909(c) }, clip: beat, buffers: 2)
    g = MB::Sound::UI::Inspect::Gatherer.new
    info = g.call(s, { track: :drums, voice: :kick })
    i = info.nodes.index { |n| n.what == 'voice' && n.voice == :kick }
    expect(i).not_to be_nil
    row = g.call(s, { track: :drums, voice: :kick, node: i }).nodes[i]
    expect(row.params.values.keys).to include(:tune, :decay, :attack, :punch, :drive, :level)
    expect(row.binds[:decay].line).to eq('bind :drums, tr909: :kick_decay')
    expect(row.binds[:decay].knob).to eq(:"drums/kick_decay")

    # A turn over two bars sweeps the decay in the playing graph (no
    # rebuild): each kick rings longer than the last
    MB::Sound::Session.with_context(session: s) { MB::Sound.bind(:drums, { tr909: :kick_decay }, on: :now) }
    4.times { s.process_buffer }
    graph = s.ui_graphs[:drums]
    kick = MB::Sound::UI::Inspect.roots(graph).first.voices[:kick]
    expect(kick.knobs[:decay]).to equal(s.knobs[:"drums/kick_decay"])
    start = s.output.captured[0].length
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"drums/kick_decay", 1.5, over: 2.bars, on: :now) }
    240.times { s.process_buffer } # (2 bars at 120 BPM: 192000 frames)
    expect(s.ui_graphs[:drums]).to equal(graph)
    expect(s.journal.changes.count { |c| c.kind == :start }).to be <= 2 # (the bind's rebuild only)
    out = Numo::DFloat.cast(s.output.captured[0])[start..]
    # The level just before each kick (the last one's ring) grows as the
    # decay sweeps up
    tails = (1..7).map { |k| out[(k * 24000 - 900)...(k * 24000 - 100)].abs.max }
    expect(tails.each_cons(2).all? { |a, b| b > a }).to eq(true), tails.inspect
    expect(tails.last).to be > tails.first * 2
    expect(s.knobs[:"drums/kick_decay"].value).to be_within(1e-9).of(1.5)

    # The inspector shows the setting as its knob, a live one
    info = g.call(s, { track: :drums, voice: :kick })
    i = info.nodes.index { |n| n.what == 'voice' && n.voice == :kick }
    row = g.call(s, { track: :drums, voice: :kick, node: i }).nodes[i]
    expect(row.knob_of(:decay)).to eq(:"drums/kick_decay")
    expect(info.build_knobs).not_to include(:"drums/kick_decay")
    expect(code_of(s, :drums)).to include('kick: { decay: knob(:"drums/kick_decay") }')
  end

  it 'replays from a take bit for bit' do
    lines = {
      0 => ['track(:lead) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(1200.hz, resonance: 0.25) * v.amp_env(0.05, 0.2, 0.5, 0.3) } }', 'bg :lead, seq(E3, G3).n4.loop'],
      30 => ['bind :lead, lp4: :resonance'],
      200 => ['turn :"lead/resonance", 0.8, over: 1'],
      300 => ['undo'],
    }
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true)
    @sessions << session
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    400.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.05
    MB::Sound.seed(5)
    data = []
    t.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| data << mix[0].dup }
    data = SpecBuffers.join(data)
    expect((data[0...live.length] - live).abs.max).to eq(0)
  end

  # sound-design-nav-1 (found by research-sound-design-nav): a unison's
  # call is recorded on the bundle it returns, and calls run per channel
  # on a stereo bundle on the bundle they return, so the mixer and the
  # per-channel lp4s had no call to bind (ChannelMixer::Unison#recipe_bundle,
  # ChannelGroup#bundle)
  STEREO = ->(c) { c.synth(voices: 2) { |v| v.hz.unison(4, detune: 0.3, spread: 0.5) { |p, _| p.saw }.lp4(1200.hz, resonance: 0.25) * v.amp_env(0.05, 0.2, 0.5, 0.3) } }

  it 'binds a unison\'s detune and a stereo lp4\'s resonance, the same samples at their starting values' do
    _, plain, = play(REBUILD, patch: STEREO)
    s, reso, = play(->(_) { MB::Sound.bind(:lead, lp4: :resonance) }, patch: STEREO)
    expect(code_of(s)).to include('knob(:"lead/resonance")')
    expect((reso - plain).abs.max).to eq(0)
    s, detune, = play(->(_) { MB::Sound.bind(:lead, unison: :detune) }, patch: STEREO)
    expect(code_of(s)).to include('knob(:"lead/detune")')
    # (bit for bit since gen-midi-2: a fixed detune runs the same Detune
    # node with a constant detune, "Same math both ways"; before, the
    # knob's moving-detune path was within -55 dB of the fixed offsets)
    expect((detune - plain).abs.max).to eq(0)
  end

  # (`v.hz.unison(3).saw`: the saw's call made the mixer, and the unison's
  # numbers are the call before it; the inspector offered `saw: :mix`, and
  # bind refused it)
  { 'mono' => {}, 'stereo' => { spread: 0.5 } }.each do |name, opts|
    it "binds the detune and mix of a #{name} unison that waited for its wave, by the unison's name" do
      patch = ->(c) { c.synth(voices: 2) { |v| v.hz.unison(3, detune: 0.3, **opts).saw.lp4(1200.hz) * v.amp_env } }
      _, plain, = play(REBUILD, patch: patch)
      s, detune, = play(->(_) { MB::Sound.bind(:lead, unison: :detune) }, patch: patch)
      expect(code_of(s)).to include('knob(:"lead/detune")')
      expect((detune - plain).abs.max).to eq(0)

      _, mix, = play(->(_) { MB::Sound.bind(:lead, unison: :mix) }, patch: patch)
      expect((mix - plain).abs.max).to eq(0)
      _, turned, = play(->(x) { MB::Sound.bind(:lead, unison: :mix); 4.times { x.process_buffer }; MB::Sound.turn(:'lead/mix', 0.2) }, patch: patch)
      expect((turned[0...plain.length] - plain).abs.max).to be > 0.01
    end
  end

  it "binds a waiting unison's numbers behind a whole chain of wave calls" do
    [->(v) { v.hz.unison(3, detune: 0.12).saw.at(0.5) }, ->(v) { v.hz.unison(3, detune: 0.12, spread: 1).square.pwm(0.3).at(0.5) }].each do |wave|
      s, = play(->(_) { MB::Sound.bind(:lead, unison: :mix) }, patch: ->(c) { c.synth(voices: 2) { |v| wave.(v) * v.amp_env } })
      expect(code_of(s)).to match(/unison\(3, .*mix: 1\)/) # (a build knob prints its number)
    end
  end

  # (an effect on a unison that plays as saws was taken for the unison: the
  # inspector's own `unison: :mix` moved the reverb's)
  it "tells an effect on a unison without a wave from the unison" do
    patch = ->(c) { c.synth(voices: 2) { |v| v.hz.unison(3, detune: 0.12, mix: 0.8).reverb(mix: 0.47) } }
    s, = play(->(_) { MB::Sound.bind(:lead, unison: :mix) }, patch: patch, buffers: 20)
    expect(s.knob_named(:"lead/mix").value).to eq(0.8)

    patch = ->(c) { c.synth(voices: 2) { |v| v.hz.unison(3, detune: 0.12, spread: 0.7).lp4(800, resonance: 0.2) * v.amp_env } }
    s, = play(->(_) { MB::Sound.bind(:lead, lp4: :resonance) }, patch: patch, buffers: 20)
    expect(s.knob_named(:"lead/resonance")).not_to be_nil

    patch = ->(c) { c.synth(voices: 2) { |v| v.hz.unison(3, detune: 0.12, mix: 0.8).phaser(0.3) * v.amp_env } }
    expect { play(->(_) { MB::Sound.bind(:lead, phaser: :mix) }, patch: patch, buffers: 20) }.to raise_error(described_class::Error, /mix isn't an argument of phaser/)

    # (with_phase's own 0.1 has no name to bind by; the unison's phase isn't it)
    patch = ->(c) { c.synth(voices: 2) { |v| v.hz.unison(3, detune: 0.1, phase: 0.25).with_phase(0.1) * v.amp_env } }
    expect { play(->(_) { MB::Sound.bind(:lead, with_phase: :phase) }, patch: patch, buffers: 20) }.to raise_error(described_class::Error, /the unison's is unison: :phase/)
  end

  it 'lets the inspector bind a picked literal param with Enter, naming what it rebuilds first' do
    ui = MB::Sound::UI
    s, = play(nil, buffers: 2)
    g = ui::Inspect::Gatherer.new
    info = g.call(s, { track: :lead, node: nil })
    i = info.nodes.index { |n| n.label == 'lp4' }
    info = g.call(s, { track: :lead, node: i })
    lp4 = info.selected
    expect(lp4.binds[:resonance]).to have_attributes(line: 'bind :lead, lp4: :resonance', knob: :"lead/resonance", reason: nil)
    expect(lp4.binds[:cutoff].line).to eq('bind :lead, lp4: :cutoff')
    synth = g.call(s, { track: :lead, node: info.nodes.index { |n| n.label == 'synth' } }).selected
    expect(synth.params.values[:voices].value).to eq(2) # (shown, read-only)
    expect(synth.binds[:voices]).to have_attributes(line: nil, reason: a_string_including('a count'))
    expect(Ractor.shareable?(info)).to eq(true)

    snap = ui_fake_snapshot
    snap = snap.with(slow: snap.slow.with(inspector: info), knobs: [].freeze)
    pane = ui.panes.fetch(:inspector)
    st = { title_in_rule: true, mode: true, snap: snap }
    st[:pick] = pane.send(:pick_list, st, info).index { |e| e[0] == :param && e[1] == :resonance && e[3] == i }
    grid = MB::Term::Cells.new(80, 16)
    pane.draw(ui::Canvas.new(grid, 0, 0, 80, 16), snap, st)
    expect(grid.to_text(:none)).to include('Enter: knob :"lead/resonance"')
    expect(pane.enter_hint(st)).to eq('make resonance knob :"lead/resonance": rebuilds lead at its launch point (notes play on; delays and reverbs start fresh; Left/Right bind it now and turn)')
    ask = pane.key_action(:ask, st).last
    expect(ask).to eq(ui::PaneKeys::Ask['', 'bind :lead, lp4: :resonance', :bind])
    run = pane.key_action(:bind, st, ask.text)
    expect(run.code).to eq('bind :lead, lp4: :resonance')
    ui.run_line(run.code, s)
    300.times { s.process_buffer }
    expect(code_of(s)).to include('knob(:"lead/resonance")')

    # A param a knob drives turns its knob; a graph track's literal says why not
    info = g.call(s, { track: :lead, node: i })
    expect(info.selected.binds).not_to have_key(:resonance)
    MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:pad, 220.hz.saw.lp4(800, resonance: 0.3), on: :now) }
    2.times { s.process_buffer }
    pad = g.call(s, { track: :pad, node: nil })
    expect(pad.track).to eq(:pad), pad.tracks.inspect
    pad = g.call(s, { track: :pad, node: pad.nodes.index { |n| n.label == 'lp4' } })
    expect(pad.selected.binds[:resonance].reason).to include('pad plays a graph, not a patch')
  end

  # sound-design-2, the envelope editor: literals inside a segment list
  # (`env([[level, time, curve], ...])`: :t2, :t2_level, :t1_curve) and a
  # chained setter's (`.curve(release: 30)`: :release_curve) bind like
  # any literal, carried across the rebuild (Session::Carry), and the
  # inspector's arrows on one bind it now and turn it
  POINTS = ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(1200.hz) * v.env([[1.0, 0.01, 20], [0.6, 0.3], [0.0, 0.25]], release_at: 2).curve(release: 30) } }

  it 'binds an envelope\'s list points and chained setters, the same samples at their starting values' do
    _, plain, = play(REBUILD, patch: POINTS)
    [
      [{ env: :t2 }, :"lead/t2", 0.3, '[knob(:"lead/t2_level"), 0.3]'],
      [{ env: :t2_level }, :"lead/t2_level", 0.6, '[knob(:"lead/t2_level"), 0.3]'],
      [{ env: :t1_curve }, :"lead/t1_curve", 20.0, '[1.0, 0.01, knob(:"lead/t1_curve")]'],
      [{ curve: :release }, :"lead/release_curve", 30.0, '.curve(release: knob(:"lead/release_curve"))'],
    ].each do |what, kname, value, code|
      s, bound, = play(->(_) { MB::Sound.bind(:lead, what) }, patch: POINTS)
      expect(s.knobs[kname].value).to be_within(1e-12).of(value), what.inspect
      expect(code_of(s)).to include(code.sub('knob(:"lead/t2_level")', what[:env] == :t2_level ? 'knob(:"lead/t2_level")' : '0.6').sub(', 0.3]', what[:env] == :t2 ? ', knob(:"lead/t2")]' : ', 0.3]')), what.inspect
      expect((bound - plain).abs.max).to be < 1e-6, "#{what}: #{(bound - plain).abs.max}"
      expect(s.last_carry.matched).to eq(s.last_carry.stateful)
    end
    s, = play(->(_) { MB::Sound.bind(:lead, env: :t2) }, patch: POINTS)
    expect(s.knobs[:"lead/t2"].spec.range).to eq(0.0001..10.0) # (an attack's range)
    s, = play(->(_) { MB::Sound.bind(:lead, curve: :release) }, patch: POINTS)
    expect(s.knobs[:"lead/release_curve"].spec.range).to eq(-60.0..60.0)
    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.bind(:lead, env: :t9) }.to raise_error(described_class::Error, /t9 isn't an argument of env/)
    end
  end

  # take-friction-3 (the maintainer's "tempo values should be knobs that
  # quantize to tempo values", then "Stepped musical values"): a tempo
  # length (house_bass's dotted eighth decay) binds as a build knob of
  # musical lengths, each turn rebuilding the track, and the inspector's
  # arrows step one length a press
  it 'binds a tempo length to a knob of musical lengths that rebuilds on each turn, the arrows stepping one length a press' do
    house = ->(c) { MB::Sound::L.inst.house_bass(c) }
    clip = MB::Sound.seq(MB::Sound::D2, MB::Sound::R, MB::Sound::R, MB::Sound::D3).n16.loop
    _, plain, = play(nil, track: :bass, patch: house, clip: clip, buffers: 240)
    s, bound, = play(->(_) { MB::Sound.bind(:bass, env: :decay, nth: 1, on: :now) }, track: :bass, patch: house, clip: clip, buffers: 240)
    k = s.knobs[:"bass/decay"]
    expect(k.spec.to_ruby).to eq('knob :"bass/decay", (1.n64..1.n1).at(3.n16)')
    expect(s.arrangement.build_knobs_of(:bass)).to include(:"bass/decay")
    expect((bound - plain).abs.max).to be < 1e-6 # (the dotted eighth it was given)

    s, turned, = play(->(_) { MB::Sound.bind(:bass, env: :decay, nth: 1, on: :now); MB::Sound.turn(:"bass/decay", 1.n2, on: :now) },
                      track: :bass, patch: house, clip: clip, buffers: 240)
    expect(s.knobs[:"bass/decay"].value).to eq(0.5)
    expect((turned[120_000..] - plain[120_000..]).abs.max).to be > 0.01 # (a half note's decay: the notes ring longer)

    # One musical length a press, either way and fine alike, written as a length
    ui = MB::Sound::UI
    spec = k.spec
    expect(ui::KnobTurns.turned(spec, 0.1875, ui::KnobTurns::STEP)).to eq(0.25)
    expect(ui::KnobTurns.turned(spec, 0.1875, -ui::KnobTurns::FINE)).to eq(1 / 6.0)
    expect(ui::KnobTurns.turned(spec, 1.0, ui::KnobTurns::STEP)).to eq(1.0)
    expect(ui::KnobTurns.value_text(spec, 0.25)).to eq('1.n4')
    expect(ui::KnobTurns.value_text(spec, 0.1875)).to eq('3.n16')

    # The inspector offers it, and its first press binds it and steps it
    s, = play(nil, track: :bass, patch: house, clip: clip, buffers: 2)
    g = ui::Inspect::Gatherer.new
    info = g.call(s, { track: :bass, node: nil })
    i = info.shown.find { |n| (x = g.call(s, { track: :bass, node: n }).nodes[n]) && x.label.to_s == 'env' && x.binds&.[](:decay)&.line.to_s.include?('nth: 1') }
    info = g.call(s, { track: :bass, node: i })
    expect(info.selected.binds[:decay].line).to eq('bind :bass, env: :decay, nth: 1')
    snap = ui_fake_snapshot
    snap = snap.with(slow: snap.slow.with(inspector: info), knobs: [].freeze)
    pane = ui.panes.fetch(:inspector)
    st = { title_in_rule: true, mode: true, snap: snap, view: :sections }
    st[:pick] = pane.send(:pick_list, st, info).index { |e| e[0] == :param && e[1] == :decay && e[3] == info.node }
    expect(pane.key_action(:turn, st, ui::KnobTurns::STEP).code).to eq('bind :bass, env: :decay, nth: 1, on: :now; turn :"bass/decay", 1.n4')
    expect(pane.key_action(:turn, st, ui::KnobTurns::STEP).code).to eq('turn :"bass/decay", 1.n3')
  end

  it 'turns an envelope point with the inspector\'s arrows: the first press binds it now, and the preview marks it' do
    ui = MB::Sound::UI
    s, = play(nil, patch: POINTS, buffers: 2)
    g = ui::Inspect::Gatherer.new
    info = g.call(s, { track: :lead, node: nil })
    i = info.nodes.index { |n| n.what == 'amp env' } || info.nodes.index { |n| n.label == 'env' }
    info = g.call(s, { track: :lead, node: i })
    env = info.selected
    expect(env.params.values.keys).to include(:t2, :t2_level, :t1_curve, :release_curve)
    expect(env.binds[:t2].line).to eq('bind :lead, env: :t2')
    expect(env.binds[:release_curve].line).to eq('bind :lead, curve: :release')

    snap = ui_fake_snapshot
    snap = snap.with(slow: snap.slow.with(inspector: info), knobs: [].freeze)
    pane = ui.panes.fetch(:inspector)
    st = { title_in_rule: true, mode: true, snap: snap, view: :sections }
    st[:pick] = pane.send(:pick_list, st, info).index { |e| e[0] == :param && e[1] == :t2 }
    run = pane.key_action(:turn, st, ui::KnobTurns::STEP)
    # (a time steps by a ratio of its value: 0.3 s times 2 ** (1 / 24.0) a press; Param::KEY_RATIO)
    expect(run.code).to match(/\Abind :lead, env: :t2, on: :now; turn :"lead\/t2", 0\.30\d+\z/)
    again = pane.key_action(:turn, st, ui::KnobTurns::STEP)
    expect(again.code).to match(/\Aturn :"lead\/t2", 0\.31\d+\z/) # (the knob it made, a step on, until the inspector shows it)
    ui.run_line(run.code, s)
    4.times { s.process_buffer }
    expect(code_of(s)).to include('knob(:"lead/t2")')
    expect(s.last_carry.matched).to eq(s.last_carry.stateful) # (bound now, mid-note: notes play on)

    # The preview marks the picked point
    pane.key_action(:pick, st, 0)
    expect(ui::Inspect.target[:param]).to eq(:t2)
    chart = MB::Sound::Plot::ChartBuilder.new(title: nil, x: nil, y: nil, legend: false, grid: true)
    MB::Sound::Plot::Panels.preview(env.params.node_class, env.params, chart, live: { focus: :t2 })
    built = chart.build
    expect(built.title).to start_with('▸t2 ')
  ensure
    ui::Inspect.target = nil
  end

  # (ux-notes-1, the maintainer's note of 2026-10-31: "Pressing enter on
  # filter env attack did not give me a way to adjust it, or if it did the
  # knob fader did not appear and the displayed time did not change": the
  # init voice's amp env attack is the knob :"growl/attack", so
  # `bind :growl, filter_env: :attack` was refused, and the inspector's
  # turns after it moved the amp env's attack)
  it 'names a literal\'s knob after its call when the param\'s name is another knob the graph reads (the init voice\'s filter env attack)' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:growl, :init)
      MB::Sound.bg(:growl, MB::Sound.seq(MB::Sound::E3, MB::Sound::G3).n4.loop)
    end
    4.times { s.process_buffer }
    # (the init voice's filter envelope is `v.env(...)` since live knobs M1a)
    MB::Sound::Session.with_context(session: s) { MB::Sound.bind(:growl, env: :attack, on: :now) }
    20.times { s.process_buffer }
    expect(s.knobs.keys).to include(:"growl/env_attack")
    expect(s.knobs[:"growl/attack"].value).not_to eq(s.knobs[:"growl/env_attack"].value) # (the amp env's own knob, untouched)
    tr = s.arrangement.tracks[:growl]
    expect(tr.patch.literal_bindings.map { |b| b.respond_to?(:knob) ? b.knob : b }.inspect).to include('env_attack')

    # The inspector offers the same knob and says so on the line
    roots = MB::Sound::UI::Inspect.roots(s.ui_graphs[:growl])
    env = described_class.nodes(roots).find { |n| n.is_a?(MB::Sound::Envelope) && (described_class.target(roots, n, :sustain) rescue nil)&.call_name == :env }
    t = described_class.target(roots, env, :sustain)
    name, qualified = described_class.knob_name(:growl, t, roots)
    expect([name, qualified]).to eq([:"growl/env_sustain", true])
    expect(described_class.line(:growl, t, as: name)).to eq('bind :growl, env: :sustain, as: :"growl/env_sustain"')
  end

  # take-friction-2 (the maintainer's note of 2026-12-13: "this said it
  # created a knob but nothing is moving"): a knob of the param's name the
  # graph doesn't read (one an earlier patch of the track made, turned
  # since) was offered as the literal's knob, bind refused it ("give as:
  # another name"), and the inspector's `; turn` after the bind moved that
  # knob, which nothing read.
  it 'names a literal\'s knob after its call when a knob of the param\'s name is taken at another value, read or not' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:bass, MB::Sound::L.inst.house_bass)
      MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::E2, MB::Sound::G2).n4.loop)
      MB::Sound.track(:bass) { |c| c.synth { |v| v.hz.saw * v.env(0.002, 0.3, 0.25, 0.04) } }
    end
    4.times { s.process_buffer }
    # (the new patch dropped the entry's knobs; one of the name made again,
    # read by nothing, as an earlier patch's left knob was before that)
    expect(s.knobs[:"bass/sustain"]).to be_nil
    MB::Sound::Session.with_context(session: s) { MB::Sound.knob(:"bass/sustain", 1.0) }
    4.times { s.process_buffer }

    roots = MB::Sound::UI::Inspect.roots(s.ui_graphs[:bass])
    env = described_class.nodes(roots).find { |n| n.is_a?(MB::Sound::Envelope) && (described_class.target(roots, n, :sustain) rescue nil) }
    t = described_class.target(roots, env, :sustain)
    expect(described_class.knob_name(:bass, t, roots, knobs: s.knobs)).to eq([:"bass/env_sustain", true])
    # (a knob of the name at the literal's value is the same setting: kept)
    expect(described_class.knob_name(:bass, t, roots)).to eq([:"bass/sustain", false])

    # (take-friction-3: a literal Param.for_value can't range has no knob
    # of its own to compare; a broken call raises instead of reading as
    # "not taken", as the removed knob_default's NoMethodError would have)
    allow(MB::Sound::Param).to receive(:for_value).and_raise(MB::Sound::Param::Error, 'no range')
    expect(described_class.knob_name(:bass, t, roots, knobs: s.knobs)).to eq([:"bass/sustain", false])
    allow(MB::Sound::Param).to receive(:for_value).and_raise(NoMethodError, "undefined method 'knob_default'")
    expect { described_class.knob_name(:bass, t, roots, knobs: s.knobs) }.to raise_error(NoMethodError, /knob_default/)
    allow(MB::Sound::Param).to receive(:for_value).and_call_original

    MB::Sound::Session.with_context(session: s) { MB::Sound.bind(:bass, env: :sustain, on: :now) }
    20.times { s.process_buffer }
    expect(s.knobs[:"bass/env_sustain"].value).to eq(0.25)
    expect(s.knobs[:"bass/sustain"].value).to eq(1.0)
    readers = described_class.nodes(MB::Sound::UI::Inspect.roots(s.ui_graphs[:bass])).grep(MB::Sound::GraphNode::Knob::Reader).map { |r| r.knob.name }
    expect(readers).to include(:"bass/env_sustain")
  end

  # sd-ux-fixes-1 (the review's #9, the wording part): a per_harmonic width
  # printed cut off ("#<MB::Sound::PerHarmonic per_harmonic(20)...") with
  # nothing about what binds instead
  it 'refuses a setting that is not a number with its whole value and what binds instead' do
    expect(MB::Sound.per_harmonic(20.cents..120.cents, curve: :exp).inspect).to eq('#<per_harmonic(20.cents..120.cents, curve: :exp)>')
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:ghost) { |c| c.synth { |v| MB::Sound.noise.bandpass_series(v.hz, count: 8, width: MB::Sound.per_harmonic(20.cents..120.cents, curve: :exp), pan: -0.6..0.6).lp1(3000) * v.amp_env } }
      MB::Sound.bg(:ghost, MB::Sound.seq(MB::Sound::C3).n4.loop, on: :now)
      4.times { s.process_buffer }
      expect { MB::Sound.bind(:ghost, bandpass_series: :width) }.to raise_error(described_class::Error,
        /\Awidth of bandpass_series is a per-harmonic spread \(per_harmonic\(20\.cents\.\.120\.cents, curve: :exp\)\): only numbers become knobs; per_harmonic spreads don't bind \(yet\); bandpass_series has no other numbers to bind/)
      expect { MB::Sound.bind(:ghost, bandpass_series: :pan) }.to raise_error(described_class::Error, /pan of bandpass_series is a range \(-0\.6\.\.0\.6\)/)
    end
  ensure
    s&.close
    MB::Sound.rewind
  end

  # fx-recipes-1, the maintainer's "like presets": numbers in a track's
  # effect blocks become knobs the way a patch's do (:"pad/fx/cutoff"),
  # the stored chain rewritten
  describe 'literals in a track\'s effect insert' do
    PLAIN = ->(c) { c.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.05, 0.2, 0.5, 0.3) } }
    INSERT = [->(sig) { sig.lp4(900, resonance: 0.2) }, -> { it.lp4(2400) }].freeze

    def play_fx(act = nil, fx: INSERT, buffers: 200, patch: PLAIN)
      MB::Sound.rewind
      MB::Sound.seed(1)
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false)
      @sessions << s
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::E3, MB::Sound::G3).n4.loop, fx: fx, &patch)
        MB::Sound.bg(:lead, MB::Sound.seq(MB::Sound::E3, MB::Sound::G3).n4.loop)
      end
      4.times { s.process_buffer }
      result = act && MB::Sound::Session.with_context(session: s) { act.call(s) }
      buffers.times { s.process_buffer }
      [s, Numo::DFloat.cast(out.captured[0]), result]
    end

    it 'binds a literal of an effect block to :"lead/fx/<param>": the same samples, then turning moves them; one undo step' do
      s, bound, entry = play_fx(->(_) { MB::Sound.bind(:lead, lp4: :cutoff) })
      _, ref, = play_fx(REBUILD)
      expect(entry.to_s).to eq('bg :lead lands 2:1 (queued)')
      expect(s.knobs[:"lead/fx/cutoff"].value).to be_within(1e-9).of(900)
      expect(s.knobs).not_to include(:"lead/cutoff")
      expect((bound - ref).abs.max).to eq(0.0)
      expect(bound.abs.max).to be > 0.01
      MB::Sound::Session.with_context(session: s) {
        expect(MB::Sound.fx(:lead).inspect).to eq('[->(sig) { sig.lp4(knob(:"lead/fx/cutoff"), resonance: 0.2) }, -> { it.lp4(2400) }]')
        # (the second block's lp4 is the graph's second: nth: 1; its knob
        # gets an index, the label a control surface shows)
        MB::Sound.bind(:lead, lp4: :cutoff, nth: 1)
        expect(s.knobs[:"lead/fx/cutoff2"].value).to be_within(1e-9).of(2400)
      }
      # Turning moves the sound (against the same binds left alone)
      s2, = play_fx(->(_) { MB::Sound.bind(:lead, lp4: :cutoff); MB::Sound.bind(:lead, lp4: :cutoff, nth: 1) })
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"lead/fx/cutoff", 300) }
      len = bound.length
      100.times { s.process_buffer; s2.process_buffer }
      turned = Numo::DFloat.cast(s.output.captured[0])
      alone = Numo::DFloat.cast(s2.output.captured[0])
      expect((turned[0...len] - alone[0...len]).abs.max).to eq(0.0)
      expect((turned[len..] - alone[len..]).abs.max).to be > 0.01
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.undo(on: :now) # (the turn)
        MB::Sound.undo(on: :now)
        expect(MB::Sound.fx(:lead).inspect).to eq('[->(sig) { sig.lp4(knob(:"lead/fx/cutoff"), resonance: 0.2) }, -> { it.lp4(2400) }]')
        MB::Sound.undo(on: :now)
        expect(MB::Sound.fx(:lead).inspect).to eq('[->(sig) { sig.lp4(900, resonance: 0.2) }, -> { it.lp4(2400) }]')
      }
    end

    it "tells the patch's literal from the insert's, keeps a bound block's knobs when the chain moves, and saves them in set documents" do
      both = ->(c) { PLAIN.(c).lp4(1500) }
      s, = play_fx(->(_) { MB::Sound.bind(:lead, lp4: :cutoff); MB::Sound.bind(:lead, lp4: :cutoff, nth: 1) }, patch: both, buffers: 4)
      expect(s.knobs.keys.grep(/lead/)).to include(:"lead/cutoff", :"lead/fx/cutoff")
      expect(s.knobs[:"lead/cutoff"].value).to be_within(1e-9).of(1500)
      expect(s.knobs[:"lead/fx/cutoff"].value).to be_within(1e-9).of(900)
      MB::Sound::Session.with_context(session: s) {
        bound = s.arrangement.tracks[:lead].fx[0]
        MB::Sound.fx(:lead, [:juno1, bound], on: :now) # (behind a stereo chorus: per-channel calls)
        expect(MB::Sound.fx(:lead).inspect).to eq('[:juno1, ->(sig) { sig.lp4(knob(:"lead/fx/cutoff"), resonance: 0.2) }]')
      }
      4.times { s.process_buffer }
      expect(s.arrangement.send(:reads_knob?, MB::Sound::UI::Inspect.roots(s.ui_graphs[:lead]), :"lead/fx/cutoff")).to eq(true)
      text = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO::SetWriter.new(s.arrangement).to_s }
      expect(text).to include('knob :"lead/fx/cutoff", (20.hz..20000.hz).at(900.hz)')
      expect(text).to include('fx: [:juno1, ->(sig) { sig.lp4(knob(:"lead/fx/cutoff"), resonance: 0.2) }]')
      s2 = MB::Sound::Session.new(realtime: false)
      @sessions << s2
      MB::Sound::Session.with_context(session: s2) { MB::Sound::GraphIO.load(text, session: s2) }
      expect(s2.knobs[:"lead/fx/cutoff"].value).to be_within(1e-9).of(900)
    end

    it "rebuilds an armed track's monitor and a cued track's copy reading the insert's new knob" do
      reads = ->(s, name) { s.ui_graphs[name] && s.arrangement.send(:reads_knob?, MB::Sound::UI::Inspect.roots(s.ui_graphs[name]), :"lead/fx/resonance") }
      s, = play_fx(->(s) {
        s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
        MB::Sound.arm(:lead)
        MB::Sound.cue(:lead, MB::Sound.seq(MB::Sound::A3).n4.loop)
        s.process_buffer
        expect(reads.(s, :"lead/live")).to eq(false)
        MB::Sound.bind(:lead, lp4: :resonance)
      }, buffers: 2)
      expect(reads.(s, :"lead/live")).to eq(true)
      expect(reads.(s, :"lead/cue")).to eq(true)
      expect(s.arrangement.copy_problems).to be_empty
      MB::Sound::Session.with_context(session: s) { MB::Sound.undo(on: :now) }
      4.times { s.process_buffer }
      expect(reads.(s, :"lead/live")).to eq(false)
      MB::Sound::Session.with_context(session: s) { MB::Sound.disarm(:lead) }
    end

    it "gives the inspector's and a control surface's bind parts for an insert literal, and says why a library effect's can't bind" do
      s, = play_fx(nil, fx: [->(sig) { sig.lp4(900) }, :juno1], buffers: 2)
      lb = described_class
      roots = MB::Sound::UI::Inspect.roots(s.ui_graphs[:lead])
      lp4 = lb.nodes(roots).find { |n| n.is_a?(MB::Sound::GraphNode::FourPole) }
      line, knob, default = lb.insert_bind(s, :lead, roots, lp4, :cutoff)
      expect([line, knob]).to eq(['bind :lead, lp4: :cutoff', :"lead/fx/cutoff"])
      expect(MB::Sound::Param.magnitude(default.default)).to be_within(1e-9).of(900)
      chorus = lb.nodes(roots).find { |n| n.class.name.include?('Chorus') && n.respond_to?(:param_info) && !n.param_info.empty? }
      param = chorus && chorus.param_info.keys.first
      expect { lb.insert_bind(s, :lead, roots, chorus, param) }.to raise_error(lb::Error) if chorus
      MB::Sound::Session.with_context(session: s) { MB::Sound.bind(:lead, lp4: :cutoff) }
      expect(s.knobs).to include(knob)
    end
  end
end

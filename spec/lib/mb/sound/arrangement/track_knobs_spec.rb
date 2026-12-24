# Preset params become knobs on tracks (library-instruments-1, item 2):
# a track whose patch loads a graph document gets each param it doesn't
# give as the Session knob :"track/param", at the param's value with its
# Param's range and curve, read by the graph: the same samples until it is
# turned; `bind :bass, cutoff: :cut` makes the param follow another knob.
RSpec.describe(MB::Sound::Arrangement::TrackKnobs, :aggregate_failures) do
  BASS_RIFF = MB::Sound.seq(MB::Sound::F1, MB::Sound::T, MB::Sound::R, MB::Sound::Ab1, MB::Sound::C2.n4).n8.loop
  DRUM_GRID = MB::Sound.grid(16, kick: 'x...', snare: '..x.', closed_hat: 'xxxx').loop

  # The clip a preset sweep plays on preset +name+ (document +doc+): the
  # drum grid for kits (a name saying so, or the tag :drums), else the
  # bass riff (a kit plays nothing on the riff's notes).
  def self.sweep_clip(name, doc)
    name.to_s.match?(/drum|beat|perc/) || Array(doc.header[:tags]).include?(:drums) ? DRUM_GRID : BASS_RIFF
  end

  before { @sessions = [] }
  after {
    @sessions.each(&:close)
    MB::Sound.rewind
  }

  # A Session that runs +setup+, then plays +buffers+ buffers, running
  # +acts+ ({ buffer => Proc }) on the way; returns [session, left, right].
  def run(setup, buffers: 120, acts: {})
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) { setup.call(s) }
    buffers.times do |i|
      (a = acts[i]) && MB::Sound::Session.with_context(session: s) { a.call(s) }
      s.process_buffer
    end
    [s, *out.captured.map { |c| Numo::DFloat.cast(c) }]
  end

  # The shipped instrument presets with params (graph documents).
  def self.preset_names
    MB::Sound::Library.index.entries(kind: :instrument, family: :preset)
      .select { |e| e.settings.is_a?(Hash) && e.settings[:document] && !e.params.empty? && e.shelf.shipped? }.map(&:name)
  end

  # The curated knobs of the shipped instrument presets (item 3: saved
  # from the scripts' knob tables, e.g. bin/synths/dnb.rb's DNB_KNOBS; the
  # same sound at their defaults: bin/save_presets.rb --check and the
  # renders against master-ai's documents).
  CURATED = {
    dnb_reese: %i[cutoff resonance drive glide lfo_depth lfo_bars slope low_cut], dnb_sub: %i[cutoff release], dnb_neuro: %i[cutoff decay grit],
    dnb_pad: %i[cutoff attack release], dnb_pluck: %i[cutoff decay echo], dnb_boom: %i[decay drop],
    jungle_breaks: %i[cutoff grit], jungle_sub: %i[release], jungle_reese: %i[glide release], jungle_keys: %i[decay],
    jungle_pad: %i[cutoff attack release], jungle_flute: %i[glide attack echo],
    funk_bass: %i[bite decay], funk_keys: %i[body decay], funk_clav: %i[cutoff decay], funk_talkbox: %i[glide echo],
    funk_choir: %i[dub keep attack release],
    ambient_bowl: %i[space decay], ambient_rin: %i[space decay], ambient_koto: %i[space wear decay],
    ambient_drone: %i[attack release], ambient_rainstick: %i[tip],
    tine_piano: %i[bark pickup decay release amp], tine_crunch: %i[bark pickup decay release amp], reed_piano: %i[bark pickup decay release],
  }.freeze

  it 'ships the curated knobs as preset params' do
    CURATED.each do |name, params|
      expect(MB::Sound::GraphIO.parse(MB::Sound::GraphIO.find_preset(name)).params.keys).to match_array(params), name.inspect
    end
  end

  it 'finds the shipped instrument presets with params' do
    expect(self.class.preset_names).to include(:dnb_reese, :digibrass, :sq80_classic, :ambient_gong)
  end

  # (a guard over every family whose params become track knobs: each
  # entry declares those params as numeric Params, so knob_for can make
  # the knob; ux-friction-4 added the kits by kind's tune)
  it 'declares every knob param of the ENTRY_PARAMS families as a numeric Param on each of their entries' do
    families = described_class::ENTRY_PARAMS.keys
    expect(families).to include(:installed, :struck, :generator)
    families.each do |family|
      entries = MB::Sound::Library.index.entries.select { |e| e.family == family && e.shelf.shipped? }
      expect(entries).not_to be_empty, family.inspect
      entries.each do |e|
        names = described_class.entry_params(e)
        names.each do |n|
          param = e.params[n]
          expect(param).to be_a(MB::Sound::Param), "#{e.head_path} #{n}"
          expect(param.numeric?).to eq(true), "#{e.head_path} #{n}" if param
        end
      end
    end
    expect(described_class.entry_params(MB::Sound::L.kit.jazz)).to eq(%i[tune])
  end

  # (a few in the everyday tier, every one under SLOW=1)
  [:dnb_reese, :digibrass, :reed_piano, *SlowTier.slow_tier(preset_names - %i[dnb_reese digibrass reed_piano], keep: 0)].each do |n|
    it "plays #{n} bit for bit like its params given as numbers, with them as the track's knobs" do
      doc = MB::Sound::GraphIO.parse(MB::Sound::GraphIO.find_preset(n))
      defaults = doc.params.transform_values { |v| v[:value] }
      clip = self.class.sweep_clip(n, doc)
      _, *ref = run(->(_s) { MB::Sound.track(:t) { |c| MB::Sound.preset(n, midi: c, **defaults) }; MB::Sound.bg(:t, clip) }, buffers: 30)
      s, *got = run(->(_s) { MB::Sound.track(:t, n); MB::Sound.bg(:t, clip) }, buffers: 30)
      knobbed = defaults.keys.select { |k| doc.declarations[k].numeric? } # (choice params, dnb_reese's slope, are given, not knobs)
      expect(s.listed_knobs.keys).to eq(knobbed.map { |k| MB::Sound::Session::Name.param(:t, k) })
      expect(got).to eq(ref)
      expect(ref[0].abs.max).to be > 0.001
      expect(s.listed_knobs.values.map(&:value)).to eq(doc.declarations.values_at(*knobbed).map { |p| MB::Sound::Param.magnitude(p.default).to_f })
    end
  end

  # Genre patches' settings become track knobs (library-2; maintainer,
  # 2026-10-31: "Genre patches now"): Genre::PATCH_KNOBS, read as signals,
  # the same samples until turned (a few in the everyday tier).
  [:house_bass, :acid, *SlowTier.slow_tier(MB::Sound::Genre::PATCH_KNOBS.keys - %i[house_bass acid], keep: 0)].each do |n|
    it "plays genre patch #{n} bit for bit like the plain method, its settings the track's knobs" do
      patches = MB::Sound::Genre::Patches
      clip = n == :breaks ? MB::Sound.seq(MB::Sound::C2, MB::Sound::D2, MB::Sound::E2, MB::Sound::Fs2).n8.loop : BASS_RIFF # (the break's slices from C2)
      _, *ref = run(->(_s) { MB::Sound.track(:t) { |c| patches.public_send(n, c) }; MB::Sound.bg(:t, clip) }, buffers: 40)
      s, *got = run(->(_s) { MB::Sound.track(:t, MB::Sound::L.inst.genre_patch[n]); MB::Sound.bg(:t, clip) }, buffers: 40)
      names = MB::Sound::Genre::PATCH_KNOBS[n].keys
      expect(s.listed_knobs.keys).to eq(names.map { |k| MB::Sound::Session::Name.param(:t, k) })
      expect(got).to eq(ref)
      expect(ref[0].abs.max).to be > 0.001
      expect(s.listed_knobs.values.map(&:value)).to eq(names.map { |k| MB::Sound::Genre.patch_defaults(n).fetch(k).to_f })
    end
  end

  # take-friction-2 (the maintainer's take of 2026-12-13: "I'm not hearing
  # any of the changes to the bass"): `track :bass do it.synth {
  # L.inst.house_bass(it) } end` after `track :bass, L.inst.house_bass`
  # built the instrument with plain numbers, so the knobs the first form
  # made stayed in `knobs` and turned with nothing reading them.  A
  # library instrument called inside a track's patch block gets the
  # track's knobs for the params the call doesn't give, as the entry
  # given alone does (and `preset` inside a block does).
  it 'gives a library instrument called inside a track\'s patch block the track\'s knobs, as the entry alone' do
    entry = MB::Sound::L.inst.house_bass
    names = MB::Sound::Genre::PATCH_KNOBS[:house_bass].keys.map { |k| MB::Sound::Session::Name.param(:t, k) }
    _, *ref = run(->(_s) { MB::Sound.track(:t, entry); MB::Sound.bg(:t, BASS_RIFF) }, buffers: 40)
    s, *got = run(->(_s) { MB::Sound.track(:t) { |c| entry.(c) }; MB::Sound.bg(:t, BASS_RIFF) }, buffers: 40)
    expect(s.listed_knobs.keys).to eq(names)
    expect(got).to eq(ref)

    # A setting the call gives is no knob
    s, = run(->(_s) { MB::Sound.track(:t) { |c| entry.(c, cutoff: 300) }; MB::Sound.bg(:t, BASS_RIFF) }, buffers: 2)
    expect(s.listed_knobs.keys).to eq(names - [:"t/cutoff"])

    # The take's lines: the entry, then a block calling it in each voice;
    # turning the cutoff is heard
    turned = ->(turn) {
      run(->(_s) {
        MB::Sound.track(:t, entry)
        MB::Sound.bg(:t, BASS_RIFF)
        MB::Sound.track(:t) { |c| c.synth { |v| entry.(v) } }
      }, buffers: 80, acts: turn ? { 20 => ->(_s) { MB::Sound.turn(:"t/cutoff", 2000, on: :now) } } : {})
    }
    _, plain = turned.(false)
    s, moved = turned.(true)
    expect(s.listed_knobs.keys).to eq(names)
    expect(plain[0...20 * 800]).to eq(moved[0...20 * 800])
    expect((moved[30 * 800..] - plain[30 * 800..]).abs.max).to be > 0.01
  end

  # (the take's line before it: `track :bass do it.synth(&L.inst.house_bass) end`
  # said only "wrong number of arguments (given 2, expected 0..1)")
  it 'names the forms that play an instrument given as a synth\'s voice block' do
    s, = run(->(_s) {}, buffers: 0)
    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.track(:bass) { |c| c.synth(&MB::Sound::L.inst.house_bass) } }.to raise_error(
        MB::Sound::Arrangement::PatchError, /L\.inst\.house_bass plays its own voices, so it isn't a synth's voice block: give it the track's clip, track :bass do L\.inst\.house_bass\(it\) end, or track :bass, L\.inst\.house_bass/
      )
    end
    # (a signal or a clip still calls it)
    expect(MB::Sound::L.inst.house_bass.to_proc.call(BASS_RIFF)).to be_a(MB::Sound::GraphNode)
  end

  # take-friction-2 (the maintainer, 2026-12-14: "New patch drops them"):
  # take-friction-3 (train 85's set-load check): a set document's knob
  # lines are the user's while it loads, so a second track line doesn't
  # drop them and an instrument change doesn't move them to its own
  # values; what a load drops it says, outside live mode too
  SET_TEXT = <<~SET
    graph #{MB::Sound::GraphIO::FORMAT}, kind: :set
    knob :"bass/cutoff", (40.0..2000.0).at(300.0), curve: :exp
    knob :"bass/sustain", (0.0..1.0).at(0.6)
    knob :"bass/mine", 0.25
    bass = seq(D1, Rest, Rest, D2).n16.loop
    track :bass, bass, :house_bass
    scene :a, bass: { env: 0.5 }
  SET

  it 'keeps a set document\'s own knobs, at its values, through its track lines and over a playing track' do
    s, = run(->(s) { expect { MB::Sound::GraphIO.load(SET_TEXT + "track :bass, bass, :sine_sub\n", session: s) }.not_to output(/mine|cutoff/).to_stdout }, buffers: 4)
    expect(s.knobs.transform_values(&:value)).to include("bass/cutoff": 300.0, "bass/sustain": 0.6, "bass/mine": 0.25)

    s, = run(->(s) {
      MB::Sound.track(:bass, :sine_sub)
      MB::Sound.bg(:bass, BASS_RIFF)
      MB::Sound.turn(:"bass/sustain", 0.9, on: :now)
    }, buffers: 4)
    expect { MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(SET_TEXT, session: s) } }.to output(
      /track :bass: its new patch doesn't read :"bass\/attack", :"bass\/decay", :"bass\/release", .*: dropped \(undo brings them back\)/
    ).to_stdout
    200.times { s.process_buffer }
    expect(s.knobs.transform_values(&:value)).to include("bass/cutoff": 300.0, "bass/sustain": 0.6, "bass/mine": 0.25)
    expect(s.knobs.keys).not_to include(:"bass/attack")
  end

  # (train 90's set-load check: a knob the session had, turned on the
  # frame the set loads on, kept the turn's value, since the knob line's
  # landing compared with the knob's current segment, not the turn queued
  # before it)
  it 'gives a knob the session has the set\'s value over a turn landing on the same frame' do
    [[0, 0.25], [4, 0.25], [0, 0.6]].each do |buffers, value|
      s, = run(->(_s) { MB::Sound.track(:bass, MB::Sound::L.inst.house_bass); MB::Sound.bg(:bass, BASS_RIFF) }, buffers: 4)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.turn(:"bass/sustain", 0.9)
        buffers.times { s.process_buffer }
        expect { MB::Sound::GraphIO.load(SET_TEXT.sub('at(0.6)', "at(#{value})"), session: s) }.not_to output(/sustain/).to_stdout
      end
      8.times { s.process_buffer }
      expect(s.knobs[:"bass/sustain"].value).to eq(value), "#{buffers} buffers, #{value}"
    end
  end

  it 'keeps a knob that follows a MIDI controller through a new patch' do
    s, = run(->(s) { MB::Sound.track(:t, MB::Sound::L.inst.house_bass); s.bind_cc(:"t/cutoff", 74) }, buffers: 2)
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:t) { |c| c.synth { |v| v.hz.saw * v.gate } } }
    2.times { s.process_buffer }
    expect(s.knobs.keys).to include(:"t/cutoff")
    expect(s.knobs.keys).not_to include(:"t/body")
  end

  # a track's new patch drops the knobs named under the track that it
  # doesn't read, in the redefinition's undo step
  [false, true].each do |playing|
    it "drops a redefined track's knobs its new patch doesn't read, and undo brings them back (#{playing ? 'playing' : 'stopped'})" do
      entry = MB::Sound::L.inst.house_bass
      names = MB::Sound::Genre::PATCH_KNOBS[:house_bass].keys.map { |k| MB::Sound::Session::Name.param(:t, k) }
      s, = run(->(_s) {
        MB::Sound.track(:t, entry)
        MB::Sound.bg(:t, BASS_RIFF) if playing
        MB::Sound.knob(:"t/mine", 0.5) # (a knob of the track's name a scene gives a value: kept)
        MB::Sound.scene(:a, "t/mine": 0.25)
        MB::Sound.turn(:"t/cutoff", 900, on: :now)
      }, buffers: 4)
      turned = s.knobs[:"t/cutoff"]
      expect(s.knobs.keys).to include(*names)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:t) { |c| c.synth { |v| v.hz.saw * v.env(0.002, 0.3, 0.25, 0.04) } }
      end
      4.times { s.process_buffer }
      expect(s.knobs.keys & names).to eq([])
      expect(s.knobs.keys).to include(:"t/mine")
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"t/cutoff", 300) } }.to raise_error(ArgumentError, /No knob/)

      MB::Sound::Session.with_context(session: s) { MB::Sound.undo(on: :now) }
      4.times { s.process_buffer }
      expect(s.knobs.keys).to include(*names)
      expect(s.knobs[:"t/cutoff"]).to equal(turned)
      expect(turned.value).to be_within(1e-9).of(900)
      MB::Sound::Session.with_context(session: s) { MB::Sound.redo!(on: :now) }
      4.times { s.process_buffer }
      expect(s.knobs.keys & names).to eq([])
    end
  end

  it 'keeps the knobs a redefined track reads: the same instrument, or a block calling it' do
    entry = MB::Sound::L.inst.house_bass
    s, = run(->(_s) { MB::Sound.track(:t, entry); MB::Sound.bg(:t, BASS_RIFF) }, buffers: 2)
    before = s.knobs.keys
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:t, entry)
      MB::Sound.track(:t) { |c| entry.(c) }
      MB::Sound.track(:t) { |c| c.synth { |v| entry.(v) } }
    end
    4.times { s.process_buffer }
    # (the block's own synth around the bass's has rules of its own)
    expect(s.knobs.keys.grep_v(%r{\At/synth\[1\]/})).to eq(before)
  end

  # The sweep of the drop: every shipped instrument and kit given to a
  # playing track again, and called from a block, drops none of its knobs
  # (a few in the everyday tier, every one under SLOW=1)
  DROP_ENTRIES = (MB::Sound::Library.index.entries(kind: :instrument) + MB::Sound::Library.index.entries(kind: :kit))
    .select { |e| e.shelf.shipped? && !e.name.to_s.start_with?('sq80') }.map { |e| [e.kind, e.family, e.name] }
  FIRST_DROP = %i[dnb_reese bell acid tr909].freeze
  DROP_BEAT = MB::Sound.seq(*(35..81).to_a).n16.loop # (every GM drum note: any kit's voices)
  [*DROP_ENTRIES.select { |_, _, n| FIRST_DROP.include?(n) }, *SlowTier.slow_tier(DROP_ENTRIES.reject { |_, _, n| FIRST_DROP.include?(n) }, keep: 0)].uniq.each do |kind, family, n|
    it "keeps every knob of #{family} #{n} given again and called from a block" do
      entry = MB::Sound::Library.index.entries(kind: kind).find { |e| e.family == family && e.name == n }
      clip = kind == :kit || n.to_s.match?(/drum|beat|perc|kit/) ? DROP_BEAT : BASS_RIFF
      s, = run(->(_s) { MB::Sound.track(:t, entry); MB::Sound.bg(:t, clip) }, buffers: 2)
      before = s.knobs.keys
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:t, entry)
        MB::Sound.track(:t) { |c| entry.(c) } unless kind == :kit # (kits by kind and machines build from their entry's line; kit-tune-1)
      end
      2.times { s.process_buffer }
      expect(before - s.knobs.keys).to eq([])
    end
  end

  # The sweep of that rule: every shipped instrument of an ENTRY_PARAMS
  # family with knob params, called in a patch block, makes the knobs the entry alone makes
  # and plays the same samples (the first of each family in the everyday
  # tier, every one under SLOW=1).
  MB::Sound::Arrangement::TrackKnobs::ENTRY_PARAMS.keys.each do |family|
    entries = MB::Sound::Library.index.entries.select { |e| e.family == family && e.kind == :instrument && e.shelf.shipped? && !MB::Sound::Arrangement::TrackKnobs.entry_params(e).empty? }.map(&:name)
    SlowTier.slow_tier(entries).each do |n|
      it "gives #{family} #{n} called in a patch block the knobs it has alone" do
        entry = MB::Sound::Library.index.entries.find { |e| e.family == family && e.name == n }
        clip = n == :breaks ? MB::Sound.seq(MB::Sound::C2, MB::Sound::D2).n8.loop : BASS_RIFF
        alone, *ref = run(->(_s) { MB::Sound.track(:t, entry); MB::Sound.bg(:t, clip) }, buffers: 12)
        block, *got = run(->(_s) { MB::Sound.track(:t) { |c| entry.(c) }; MB::Sound.bg(:t, clip) }, buffers: 12)
        expect(alone.knobs.keys).not_to be_empty
        expect(block.knobs.keys).to eq(alone.knobs.keys)
        expect(got).to eq(ref)
      end
    end
  end

  it 'gives genre roles\' patches their settings as knobs, except those the role gives' do
    bpm = MB::Sound.transport.bpm
    s, = begin
      run(->(_s) { MB::Sound.genre(:techno).setup; MB::Sound.go(:peak2, on: :now) }, buffers: 4)
    ensure
      MB::Sound.bpm(bpm) # (the template's tempo; transport_guard)
    end
    expect(s.knobs.keys).to include(:"acid/cutoff", :"acid/env_mod", :"bass/cutoff", :"bass/tone")
    expect(s.knobs.keys).not_to include(:"stab/cutoff") # (role :stab gives cutoff: :cut)
    expect(MB::Sound::L.inst.acid.params[:cutoff].range).to eq(40.0..4000.0)
    # The defaults are read from the methods themselves (Prism)
    MB::Sound::Genre::PATCH_KNOBS.each do |n, knobs|
      expect(MB::Sound::Genre.patch_defaults(n).keys).to include(*knobs.keys), n.inspect
    end
    expect(MB::Sound::Genre.patch_defaults(:acid)).to include(cutoff: 300, reso: 0.6)
  end

  it 'gives each track its own knobs with the param\'s range and curve, turned, in scenes, and undone' do
    s, base = run(->(_s) { MB::Sound.track(:bass, :dnb_reese); MB::Sound.bg(:bass, BASS_RIFF) })
    k = s.knobs[:"bass/cutoff"]
    param = MB::Sound::GraphIO.parse(MB::Sound::GraphIO.find_preset(:dnb_reese)).declarations[:cutoff]
    expect(k.spec.range).to eq(param.magnitude_range)
    expect(k.spec.curve).to eq(:exp) # (a plain-number cutoff: the names table's curve)
    expect(s.knobs[:"bass/cutoff"].spec.range).to eq(20.0..10000.0)
    expect(k.spec.param.description).to eq(param.description)

    s2, turned = run(
      ->(_s) { MB::Sound.track(:bass, :dnb_reese); MB::Sound.track(:bass2, :dnb_reese); MB::Sound.bg(:bass, BASS_RIFF) },
      acts: { 30 => ->(_s) { MB::Sound.turn(:"bass/cutoff", 300.0) } }
    )
    expect(s2.knobs.keys).to include(:"bass/cutoff", :"bass2/cutoff")
    expect(turned[0...24_000]).to eq(base[0...24_000])
    expect((turned[30_000..] - base[30_000..]).abs.max).to be > 0.01
    expect(s2.knobs[:"bass2/cutoff"].value).to eq(2400.0)

    # A scene's knob value; the turn undone
    s3, = run(->(_s) {
      MB::Sound.track(:bass, :dnb_reese)
      MB::Sound.scene(:dark, bass: BASS_RIFF, "bass/cutoff": 400.0)
      MB::Sound.go(:dark, on: :now)
    }, buffers: 10)
    expect(s3.knobs[:"bass/cutoff"].value).to eq(400.0)
    MB::Sound::Session.with_context(session: s3) { MB::Sound.turn(:"bass/cutoff", 900.0); MB::Sound.undo(on: :now) }
    4.times { s3.process_buffer }
    expect(s3.knobs[:"bass/cutoff"].value).to eq(400.0)
  end

  it 'makes no knobs for params the patch or the bg gives, nor for presets outside tracks and named players' do
    s, = run(->(s) {
      MB::Sound.knob(:cut, 2400.0, range: 150.0..8000.0)
      MB::Sound.track(:a) { |c| MB::Sound.preset(:digibrass, midi: c, cutoff: 800, grit: :cut) }
      MB::Sound.bg(:pad, MB::Sound.preset(:dnb_reese, midi: BASS_RIFF, cutoff: 900, drive: :cut))
      MB::Sound.bg(MB::Sound.preset(:dnb_sub, midi: BASS_RIFF)) # (an unnamed player)
      MB::Sound.preset(:funk_bass, midi: BASS_RIFF) # (a graph nothing plays)
      MB::Sound.bg(:a, BASS_RIFF)
    }, buffers: 4)
    expect(s.listed_knobs.keys).to contain_exactly(:cut, :"a/resonance", :"pad/resonance", :"pad/glide", :"pad/lfo_depth", :"pad/lfo_bars", :"pad/low_cut")
  end

  # bg presets get param knobs like tracks (library-2; the maintainer,
  # 2026-10-30: "Yes"): the document's param Constants follow the knob.
  [:dnb_reese, :dnb_pad, *SlowTier.slow_tier(preset_names - %i[dnb_reese dnb_pad], keep: 0)].each do |n|
    it "plays #{n} on a named bg player bit for bit like its params given as numbers, with them as the player's knobs" do
      doc = MB::Sound::GraphIO.parse(MB::Sound::GraphIO.find_preset(n))
      defaults = doc.params.transform_values { |v| v[:value] }
      clip = self.class.sweep_clip(n, doc)
      _, *ref = run(->(_s) { MB::Sound.bg(:pad, MB::Sound.preset(n, midi: clip, **defaults)) }, buffers: 30)
      s, *got = run(->(_s) { MB::Sound.bg(:pad, MB::Sound.preset(n, midi: clip)) }, buffers: 30)
      expect(got).to eq(ref)
      expect(ref[0].abs.max).to be > 0.001
      # (init's sync chooses the graph's structure: a build knob on tracks, a
      # number here; the presets built from init's voice share it.  Params
      # carry no build-time mark yet, only their description says so.)
      build = %i[init plain_strings square_pluck].include?(n) ? %i[sync] : []
      build += defaults.keys.reject { |k| doc.declarations[k].numeric? } # (choice params: dnb_reese's slope)
      # (clack_kit's variant sets the clap's weight while the kit builds, so
      # no param Constant reaches the Drums::Kit graph and a bg player
      # gets no knob for it; a track rebuilds on it.  Open question for the
      # maintainer, merge train 7.)
      build += %i[variant] if n == :clack_kit
      expect(s.knobs.keys).to eq((defaults.keys - build).map { |k| MB::Sound::Session::Name.param(:pad, k) })
    end
  end

  it 'turns a bg player\'s knobs, and gives a new document\'s graph its own values where it lands' do
    s, base = run(->(_s) { MB::Sound.bg(:pad, MB::Sound.preset(:dnb_reese, midi: BASS_RIFF)) })
    expect(s.knobs[:"pad/cutoff"].spec.curve).to eq(:exp)
    expect(MB::Sound::GraphIO.document_of(MB::Sound.preset(:dnb_reese, midi: BASS_RIFF)).params[:cutoff][:given]).to be_nil
    _, turned = run(->(_s) { MB::Sound.bg(:pad, MB::Sound.preset(:dnb_reese, midi: BASS_RIFF)) },
                    acts: { 30 => ->(_s) { MB::Sound.turn(:"pad/cutoff", 300.0) } })
    expect(turned[0...24_000]).to eq(base[0...24_000])
    expect((turned[30_000..] - base[30_000..]).abs.max).to be > 0.01

    # Another document on the same player (dnb_sub's cutoff 110 Hz): the
    # knob keeps dnb_reese's turned value until the new graph lands on the
    # next bar, then starts at dnb_sub's
    s2, = run(->(_s) { MB::Sound.bg(:pad, MB::Sound.preset(:dnb_reese, midi: BASS_RIFF)) },
              acts: { 10 => ->(_s) { MB::Sound.turn(:"pad/cutoff", 300.0) }, 20 => ->(_s) { MB::Sound.bg(:pad, MB::Sound.preset(:dnb_sub, midi: BASS_RIFF)) } },
              buffers: 22)
    k = s2.knobs[:"pad/cutoff"]
    expect(k.value).to be_within(1e-9).of(300.0)
    expect(s2.journal.entries.last.to_s).to eq('turn :"pad/cutoff" lands 2:1 (queued)') # (the old graph keeps 300 Hz until then)
    130.times { s2.process_buffer } # (to bar 2, 2 s at 120 BPM)
    expect(k.value).to be_within(1e-6).of(MB::Sound::GraphIO.parse(MB::Sound::GraphIO.find_preset(:dnb_sub)).params[:cutoff][:value])

    # Inside other nodes too (a stereo document under .at)
    s4, = run(->(_s) { MB::Sound.bg(:wide, MB::Sound.preset(:dnb_pad, midi: BASS_RIFF).at(-6.db)) }, buffers: 2)
    expect(s4.knobs.keys).to include(:"wide/cutoff", :"wide/attack", :"wide/release")

    # Setting a document param turns the player's knob
    s3, = run(->(_s) { MB::Sound.bg(:pad, @g = MB::Sound.preset(:dnb_reese, midi: BASS_RIFF)) }, buffers: 2)
    MB::Sound::GraphIO.document_of(@g).set(:cutoff, 700.0)
    3.times { s3.process_buffer }
    expect(s3.knobs[:"pad/cutoff"].value).to be_within(1e-9).of(700.0)
  end

  # knobs-1 (D5): knobs are named in full, whatever short alias a document
  # or a literal used (digibrass declares `param :reso`); the short name
  # still turns it, with a one-line note the first time.
  it 'names params in full and resolves short names with a note' do
    s, = run(->(_s) { MB::Sound.track(:a, :digibrass); MB::Sound.bg(:a, BASS_RIFF) }, buffers: 2)
    expect(s.knobs.keys).to include(:"a/resonance")
    expect(s.knobs.keys).not_to include(:"a/reso")
    expect(MB::Sound::Session::Name.param(:a, :reso)).to eq(:"a/resonance")
    expect(MB::Sound::Session::Name.param(:a, :q)).to eq(:"a/quality")
    expect(MB::Sound::Session::Name.full_name(:"a/freq")).to eq(:"a/frequency")
    expect(MB::Sound::Session::Name.full_name(:"a/cutoff")).to be_nil
    expect(MB::Sound::Session::Name.full_name(:reso)).to be_nil # (plain names are the user's own)

    expect {
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"a/reso", 0.6) }
    }.to output(/knob :"a\/reso" is :"a\/resonance"/).to_stderr
    s.process_buffer
    expect(s.knobs[:"a/resonance"].value).to eq(0.6)
    # (noted once per name; the journal, takes, and scenes keep the full name)
    entry = nil
    expect { MB::Sound::Session.with_context(session: s) { entry = MB::Sound.turn(:"a/reso", 0.5) } }.not_to output.to_stderr
    expect(entry.to_s).to include('a/resonance')
    MB::Sound::Session.with_context(session: s) { MB::Sound.scene(:soft, "a/reso": 0.3) }
    expect(s.arrangement.scenes[:soft].values.keys).to eq([:"a/resonance"])
    MB::Sound::Session.with_context(session: s) { MB::Sound.section(:verse, 4, "a/reso": 0.4) }
    expect(s.arrangement.sections[:verse].knobs.keys).to eq([:"a/resonance"])
    expect(s.knob!(:"a/reso")).to equal(s.knobs[:"a/resonance"])
    expect(s.knob(:"a/reso")).to equal(s.knobs[:"a/resonance"])
  end

  # ui-scaffold-1 (the library picker loads one instrument after another
  # into a playing track): a reused knob takes the new instrument's value,
  # at the track's launch point, one undo step; a turned one too since
  # carry-1 (the maintainer, 2026-10-30: "Always reset"; it carried when
  # the new range held it before)
  it 'gives a playing track\'s reused knobs the new instrument\'s values, turned ones too, at its launch point' do
    s, = run(->(_s) { MB::Sound.track(:bass, :dnb_sub); MB::Sound.bg(:bass, BASS_RIFF) }, buffers: 10)
    cut = s.knobs[:"bass/cutoff"]
    expect(cut.value).to eq(110.0)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:bass, :dnb_reese)
      2.times { s.process_buffer }
      expect(cut.value).to eq(110.0) # (dnb_sub plays on until the launch point)
      120.times { s.process_buffer }
      expect(s.knobs[:"bass/cutoff"].value).to eq(2400.0) # (untouched: dnb_reese's own)

      MB::Sound.turn(:"bass/cutoff", 3000.0, on: :now)
      2.times { s.process_buffer }
      MB::Sound.track(:bass, :jungle_pad) # (another range: 20..16000)
      120.times { s.process_buffer }
      k = s.knobs[:"bass/cutoff"]
      expect(k.value).to eq(2400.0) # (turned, but a new instrument: jungle_pad's own)
      expect(k.spec.range).to eq(20.0..16000.0)
      expect(s.knobs[:"bass/release"].value).to eq(1.8) # (dnb_sub's 0.05 was untouched)

      MB::Sound.track(:bass, :dnb_reese)
      MB::Sound.undo(on: :now) # (one step: the instrument and its knobs)
      4.times { s.process_buffer }
      expect(MB::Sound::Arrangement::InstrumentPatch.entry_of(s.arrangement.tracks[:bass].patch).name).to eq(:jungle_pad)
      expect(s.knobs[:"bass/cutoff"].value).to eq(2400.0)

      # (the same instrument given again keeps a turned knob)
      MB::Sound.turn(:"bass/cutoff", 3000.0, on: :now)
      2.times { s.process_buffer }
      MB::Sound.track(:bass, :jungle_pad)
      120.times { s.process_buffer }
      expect(s.knobs[:"bass/cutoff"].value).to eq(3000.0)
    end
  end

  it 'saves the knobs in set documents and loads them back, turned' do
    text = nil
    s, = run(->(s) {
      MB::Sound.track(:bass, :dnb_reese)
      MB::Sound.scene(:a, bass: BASS_RIFF.named(:riff))
    }, buffers: 0)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.turn(:"bass/cutoff", 900.0, on: :now)
      s.process_buffer
      text = MB::Sound::GraphIO::SetWriter.new(s.arrangement).to_s
    end
    expect(text).to include('knob :"bass/cutoff", (20.0..10000.0).at(900.0)', "track :bass, :dnb_reese\n")
    s2, = run(->(s) { MB::Sound::GraphIO.load(text, session: s); MB::Sound.go(:a, on: :now) }, buffers: 4)
    expect(s2.knobs[:"bass/cutoff"].value).to eq(900.0)
  end

  it 'replays a take with an instrument track and its knob turned, bit for bit' do
    lines = {
      0 => ['track :bass, :dnb_sub', 'bg :bass, seq(F1, T, R, Ab1).n8.loop'],
      40 => ['turn :"bass/cutoff", 300.0, over: 1'],
      120 => ['track :bass, :jungle_sub'],
    }
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true)
    @sessions << session
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    240.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.05
    # (jungle_sub has no cutoff: its patch drops the knob, take-friction-2)
    expect(session.knobs[:"bass/cutoff"]).to be_nil
    expect(session.knobs.keys).to include(:"bass/release")
    MB::Sound.seed(5)
    data = []
    t.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| data << mix[0].dup }
    data = SpecBuffers.join(data)
    expect((data[0...live.length] - live).abs.max).to eq(0)
  end

  it 'binds a preset param to an existing knob (bind :bass, cutoff: :cut), and explains the other spellings' do
    clip = BASS_RIFF
    s, = run(->(_s) {
      MB::Sound.knob(:cut, 2400.0, range: 150.0..8000.0)
      MB::Sound.track(:bass, :dnb_reese)
      MB::Sound.bg(:bass, clip)
    }, buffers: 4)
    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.bind(:bass, :cut) }.to raise_error(MB::Sound::Arrangement::LiteralBinding::Error, /did you mean bind :bass, cutoff: :cut\?/)
      expect { expect(MB::Sound.bind(:bass, :cutoff)).to eq(:"bass/cutoff") }.to output(/already knob :"bass\/cutoff"/).to_stdout
      expect { MB::Sound.bind(:bass, cutoff: :cutt) }.to raise_error(MB::Sound::Arrangement::LiteralBinding::Error, /no knob :cutt.*:cut/m)
      entry = MB::Sound.bind(:bass, cutoff: :cut, on: :now)
      expect(entry.to_s).to start_with('bg :bass')
    end
    4.times { s.process_buffer }
    code = MB::Sound::UI::Inspect.roots(s.ui_graphs[:bass]).first.to_ruby
    expect(code).to include('knob(:cut)')
    expect(code).not_to include('bass/cutoff')
    # the inspector's knob rows: the knob the graph reads
    info = MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :bass, node: nil })
    expect(info.knobs).to include(:cut, :"bass/resonance", :"bass/drive", :"bass/glide")
    expect(info.knobs).not_to include(:"bass/cutoff")

    s2, = run(->(_s) { MB::Sound.track(:bass, :digibrass); MB::Sound.bg(:bass, clip) }, buffers: 4)
    info = MB::Sound::UI::Inspect::Gatherer.new.call(s2, { track: :bass, node: nil })
    expect(info.knobs).to contain_exactly(:"bass/grit", :"bass/cutoff", :"bass/resonance")
  end
end

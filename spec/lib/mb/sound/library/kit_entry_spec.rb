# Kit entries given settings ahead, and a track's knobs per drum (kit-tune-1;
# the maintainer, 2026-12-13: "I want a kick drum or a drum kit on a track,
# and I want to tune the kit or the kick on the line where I create it, in
# addition to having knobs per drum type", and "Transposing a kit is
# sometimes done intentionally to move rhythms to different drums").
RSpec.describe MB::Sound::Library::KitEntry, :aggregate_failures do
  let(:l) { MB::Sound::L }

  before { @sessions = [] }
  after {
    @sessions.each(&:close)
    MB::Sound.rewind
  }

  # A Session playing +setup+'s track :drums from bar 1 for +buffers+
  # 800-frame buffers; returns [session, left channel].
  def run(setup, clip, buffers: 60)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) {
      setup.call
      MB::Sound.bg(:drums, clip)
    }
    buffers.times { s.process_buffer }
    [s, Numo::DFloat.cast(out.captured[0])]
  end

  # The strongest frequency (Hz) between 20 and 400 Hz of +x+ (a kick's
  # fundamental after its pitch sweep), from 80 ms on.
  def low_peak(x, rate: 48000)
    a = (0.08 * rate).round
    x = Numo::SFloat.cast(x[a...[x.length, a + rate / 2].min])
    n = 1 << 17
    pad = Numo::SFloat.zeros(n)
    pad[0...x.length] = x
    mag = Numo::Pocketfft.rfft(pad).abs
    lo = (20.0 * n / rate).round
    hi = (400.0 * n / rate).round
    (mag[lo..hi].max_index + lo) * rate.to_f / n
  end

  # Renders +node+ for +frames+ frames in 800-frame buffers.
  def render(node, frames = 24_000)
    bufs = []
    (frames / 800.0).ceil.times do
      b = node.sample(800) or break
      bufs << b.dup
    end
    SpecBuffers.join(bufs)
  end

  # Every shipped drum machine and fitted kit entry.
  def machine_entries = MB::Sound::Library.index.entries(kind: :kit, family: :machine)

  # The kick grid every kick test plays.
  def kick_grid = MB::Sound.grid(4, kick: 'x')

  it 'keeps a voice\'s setting where a node inside has its name (a cowbell\'s tone, and its oscillators)' do
    g = MB::Sound.grid(16, cowbell: 'x.x.', closed_hat: 'x.x.').loop
    s, = run(-> { MB::Sound.track(:drums, g, l.kit.tr808.with(cowbell: { tone: { amplitude: 0.1 } }, metal: { 'tone[1]': { frequency: 310 } })) }, g, buffers: 4)
    value = ->(n) { s.knob_named(:"drums/#{n}").latest_value }
    expect(value.('cowbell/tone')).to eq(0.5)
    expect(value.('cowbell/tone/amplitude')).to eq(0.1)
    # (what the hats and the cymbal share is the kit's, whichever plays)
    expect(value.('metal/tone[1]/frequency')).to eq(310.0)
    expect { run(-> { MB::Sound.track(:drums, g, l.kit.tr808.with(metal: { toen: { frequency: 310 } })) }, g, buffers: 1) }.to raise_error(ArgumentError, /metal: \{ toen/)
  end

  it "plays each spelling the maintainer tried, or names the one that works" do
    g = MB::Sound.grid(16, kick: 'x...x...').loop
    # (the plain kits on a track)
    %i[tr808 tr909].each do |m|
      _, left = run(-> { MB::Sound.track(:drums, l.kit.public_send(m)) }, g, buffers: 30)
      expect(left.abs.max).to be > 0.01, m.to_s
    end

    # (a tune on the grid: the grid has notes, the kit has the pitch)
    e = (g.tune(-6) rescue $!)
    expect(e).to be_a(NoMethodError)
    expect(MB::Sound::ErrorFormat.summary(e)).to include('track :drums, L.kit.tr909.tune(-6)', '.transpose(-6) on a grid moves its rhythms')

    # (the whole kit tuned on its line: the knob starts there)
    s, = run(-> { MB::Sound.track(:drums, l.kit.tr909.tune(-6)) }, g, buffers: 1)
    expect(s.knobs[:"drums/tune"].value).to eq(-6)

    # (a voice's setting without a clip: the knob starts there)
    s, = run(-> { MB::Sound.track(:drums, l.kit.tr909.call(kick: { tune: 45 })) }, g, buffers: 1)
    expect(s.knobs[:"drums/kick/tune"].value).to eq(45)
    expect(s.knobs[:"drums/tune"].value).to eq(0)

    # (the fitted kick, tuned on its line, with and without .call)
    [l.kit.fit909_kick, l.kit.fit909_kick.tune(-4), l.kit.fit909_kick.call.tune(-4)].each do |entry|
      s, left = run(-> { MB::Sound.track(:drums, entry) }, g, buffers: 30)
      expect(left.abs.max).to be > 0.01
      expect(s.knobs[:"drums/tune"].value).to eq(entry.given[:tune] || 0)
    end

    # (a transpose moves the kick's rhythm 4 keys down, where this one-drum
    # kit has nothing: the error says so and names .tune)
    [l.kit.fit909_kick.transpose(-4), l.kit.fit909_kick.call.transpose(-4)].each do |entry|
      expect(entry.given).to eq(transpose: -4)
      expect { entry.(g) }.to raise_error(ArgumentError, /moved the notes -4 keys.*L\.kit\.fit909_kick\.tune\(-4\) pitches its drums instead/m)
    end
  end

  it 'chains tune, transpose, and settings in any order, prints them as Ruby, and checks voices and settings' do
    e = l.kit.tr909.tune(-6).(kick: { decay: 0.8 }).transpose(2)
    expect(e.given).to eq(tune: -6, kick: { decay: 0.8 }, transpose: 2)
    expect(e.given).to eq(l.kit.tr909.transpose(1).(bd: { decay: 0.8 }).transpose(1).tune(-6).given)
    expect(described_class.text(e)).to eq('L.kit.tr909.tune(-6).transpose(2).with(kick: { decay: 0.8 })')
    expect(e.inspect).to include('L.kit.tr909.tune(-6).transpose(2)')
    expect(l.kit.tr909.call).to eq(l.kit.tr909)
    expect(l.kit.tr909.tune(35.cents).given[:tune]).to eq(35.cents.semitones)
    expect(e.params[:tune].default).to eq(-6.0)
    expect(e.params[:"kick/decay"].default).to eq(0.8)
    # (a value past the knob's range is refused where it is typed, as a
    # turn's is limited; ux-test of live knobs M1b, bug 4: widening it left
    # the knob outside its own range)
    expect { l.kit.tr909.(kick: { tune: 5000 }) }.to raise_error(ArgumentError, /kick: \{ tune: 5000 \}\): kick\/tune goes 20\.hz\.\.2000\.hz/)
    expect(l.kit.tr909.(kick: { tune: 0.5.hz.lfo.at(40..60) }).params).not_to have_key(:"kick/tune") # (a node plays as given)

    # (typed values are the knobs' numbers; a frequency or a length took the
    # knob away)
    typed = l.kit.tr909.(bd: { tune: 60.hz, decay: 300.ms }, snare: { tune: MB::Sound::A3, level: -6.db }).params
    expect(typed[:"kick/tune"].default).to eq(60.0)
    expect(typed[:"kick/decay"].default).to eq(0.3)
    expect(typed[:"snare/tune"].default).to be_within(1e-9).of(220)
    expect(typed[:"snare/level"].default).to be_within(1e-9).of(-6.db.to_f)
    expect(l.kit.tr909.(kick: { decay: 1.n8 }).given[:kick][:decay]).to eq(1.n8) # (follows the tempo)
    # (a setting without a unit keeps what it was given: a pitch for a
    # level is a tremolo, not a gain)
    expect(l.kit.tr909.(kick: { level: 4.hz }).given[:kick][:level]).to be_a(MB::Sound::Pitch)
    expect(render(l.kit.tr909.(kick_grid, seed: 1, kick: { level: 4.hz }), 24_000).abs.max).to be < 1
    expect { l.kit.tr909.(kick: { tune: 300.ms }) }.to raise_error(ArgumentError, /kick\/tune is in Hz; give a number/)

    expect { l.kit.tr909.(kik: { tune: 1 }) }.to raise_error(ArgumentError, /no :kik voice.*:kick/m)
    expect { l.kit.tr909.(kick: { tuen: 1 }) }.to raise_error(ArgumentError, /kick has no :tuen setting.*:tune/m)
    expect { l.kit.tr909.tune }.to raise_error(ArgumentError, /L\.kit\.tr909\.tune\(-6\)/)
    expect { l.kit.tr909.tune(:low) }.to raise_error(ArgumentError, /semitones/)
    expect { l.kit.jazz.(kick: { decay: 1 }) }.to raise_error(ArgumentError, /takes tune: only/)

    # (a call with a source: the given settings first, then the call's)
    a = l.kit.tr909.tune(-6).(kick: { decay: 0.8 }).(kick_grid, seed: 3)
    b = MB::Sound.tr909(kick_grid, seed: 3, tune: -6, kick: { decay: 0.8 })
    expect(render(a)).to eq(render(b))
  end

  it 'moves rhythms onto the drums the transpose reaches, as transposing the clip does' do
    { tr909: MB::Sound::Drums::TR909.machine, tr808: MB::Sound::Drums::TR808.machine }.each do |name, design|
      entry = l.kit.public_send(name)
      kick = MB::Sound::Sequence::Grid::GM_DRUMS[:kick]
      [2, 4, -1].each do |step|
        # (the drum this kit plays step keys above the kick, from its own key map)
        expected = design.voice_name(kick + step)
        next unless expected

        grid = MB::Sound.grid(16, kick: 'x...x...')
        kit = entry.transpose(step).(grid, seed: 2)
        expect(kit.voices.keys).to eq([expected]), "#{name} #{step}"
        expect(render(kit)).to eq(render(MB::Sound.public_send(name, grid.transpose(step), seed: 2))), "#{name} #{step} grid"

        clip = MB::Sound.seq(MB::Sound::Note.new(kick)).n4
        kit = entry.transpose(step).(clip, seed: 2)
        expect(kit.voices.keys).to eq([expected]), "#{name} #{step} clip"
        expect(render(kit)).to eq(render(MB::Sound.public_send(name, clip.transpose(step), seed: 2))), "#{name} #{step} clip"
      end
    end

    # (a kit by kind moves the notes it is given, not its pitch)
    got = nil
    allow(MB::Sound::Drums::InstalledKits).to receive(:play) { |_kind, src, **| got = src }
    l.kit.jazz.transpose(3).(MB::Sound.seq(MB::Sound::Note.new(38)).n4)
    expect(got.values).to eq([41])
  end

  # The voice's other settings (a Hash) under which +entry+'s +setting+
  # sounds: the DnB kick's beater is silent at its center, and its gate
  # closes before its last envelope segment.
  def heard_with(entry, setting)
    return {} unless entry.name == :dnb_kick
    { attack_tone: { attack: 0.5 }, attack_decay: { attack: 0.5 }, attack_delay: { attack: 0.5 },
      env3_time: { length: 0.5 }, env3_curve: { length: 0.5 } }.fetch(setting, {})
  end

  # The sweep (kit-tune-1, item 3): every shipped kit entry as a track has a
  # knob for each of its params, its graph reads each one, and turning each
  # changes the sound; tuning by -6 lowers the kick a tritone.
  it 'gives every shipped kit entry knobs that its graph reads, each changing the sound' do
    machine_entries.each do |entry|
      design = MB::Sound::Drums.design(entry)
      grid = design.grid(16, **design.voices.keys.reject { |v| design.silent_names.include?(v) }.to_h { |v| [v, 'x...'] }).loop
      s, left = run(-> { MB::Sound.track(:drums, entry) }, grid, buffers: 2)
      expect(left.abs.max).to be > 0.001, entry.name.to_s
      names = entry.params.keys.map { |p| MB::Sound::Session::Name.param(:drums, p) }
      expect(s.listed_knobs.keys.grep(%r{\Adrums/})).to match_array(names), entry.name.to_s

      # (each knob in the kit: its voices read the live ones as nodes, the
      # tune while building)
      graph = s.ui_graphs[:drums] || s.arrangement.idle_graph(:drums)
      kit = MB::Sound::GraphNode.graph(graph).grep(MB::Sound::Drums::Kit).first
      read = kit.voices.flat_map { |v, voice|
        voice.knobs.filter_map { |k, x| :"drums/#{v}/#{k}" if x.equal?(s.knobs[:"drums/#{v}/#{k}"]) }
      }
      expect((names - %i[drums/tune]) - read).to eq([]), entry.name.to_s
      expect(s.arrangement.build_knob?(:"drums/tune")).to eq(true)

      # (each setting changes the voice it belongs to; the DnB kick's
      # presets are its voice at other settings)
      next if MB::Sound::Drums::DnbKick::PRESETS.key?(entry.name)
      entry.params.each do |pname, prm|
        next if pname == :tune
        voice, setting = pname.to_s.split('/').map(&:to_sym)
        lo, hi = MB::Sound::Param.magnitude(prm.range.begin).to_f, MB::Sound::Param.magnitude(prm.range.end).to_f
        v = prm.default < hi ? (prm.default + [hi, prm.default * 4 + 1].min) / 2 : (lo + prm.default) / 2
        row = design.grid(16, voice => 'x')
        others = heard_with(entry, setting)
        plain = render(entry.(row, seed: 4, **(others.empty? ? {} : { voice => others })), 12_000)
        turned = render(entry.(row, seed: 4, voice => others.merge(setting => v)), 12_000)
        n = [plain.length, turned.length].min
        changed = plain.length != turned.length || (plain[0...n] - turned[0...n]).abs.max > 1e-4
        expect(changed).to eq(true), "#{entry.name} #{pname} at #{v}"
      end
    end
  end

  it "lowers the kick by the kit's tune on every kit entry: tune(-6) is a tritone down" do
    [*machine_entries, l.kit.acoustic].each do |entry|
      # (the DnB kicks are over by 80 ms or so: held here, without their
      # glide, the body over the knock)
      held = MB::Sound::Drums::DnbKick::DESIGNS.key?(entry.name) ? { kick: { glide: 0.0, decay: 2.0, length: 0.5, env2: 0.9, env2_time: 0.4, room: 0.0, body_level: 1.0 } } : {}
      base = low_peak(render(entry.(kick_grid, **held), 48_000))
      low = low_peak(render(entry.tune(-6).(kick_grid, **held), 48_000))
      high = low_peak(render(entry.tune(4).(kick_grid, **held), 48_000))
      # (FFT bins of 0.37 Hz; the kicks ring at 50 Hz or so)
      expect(low / base).to be_within(0.012).of(2**(-6 / 12.0)), "#{entry.name}: #{base} -> #{low}"
      expect(high / base).to be_within(0.012).of(2**(4 / 12.0)), "#{entry.name}: #{base} -> #{high}"
    end
  end

  it 'starts track knobs at the line\'s values, turns them live, undoes, and saves and loads a set' do
    g = MB::Sound.grid(16, kick: 'x...x...').loop
    s, = run(-> { MB::Sound.track(:drums, l.kit.tr909.tune(-6).(kick: { decay: 0.8 })) }, g, buffers: 10)
    expect(s.knobs[:"drums/kick/decay"].value).to eq(0.8)
    expect(s.arrangement.build_knob?(:"drums/kick/decay")).to eq(false) # (live)
    # (bind names the knob the setting has already)
    expect {
      MB::Sound::Session.with_context(session: s) { MB::Sound.bind(:drums, { tr909: :kick_decay }, on: :now) }
    }.to raise_error(MB::Sound::Arrangement::LiteralBinding::Error, %r{the track's knob :"drums/kick/decay" already})
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"drums/kick/decay", 0.3, on: :now) }
    s.process_buffer
    expect(s.knobs[:"drums/kick/decay"].value).to eq(0.3)
    MB::Sound::Session.with_context(session: s) { MB::Sound.undo(on: :now) }
    s.process_buffer
    expect(s.knobs[:"drums/kick/decay"].value).to eq(0.8)

    # (the same kit given other settings on its line starts there again)
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"drums/tune", -3, on: :now) }
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:drums, l.kit.tr909.tune(-2)) }
    130.times { s.process_buffer } # (a playing track's new kit lands at its launch point, the next bar)
    expect(s.knobs[:"drums/tune"].value).to eq(-2)

    # (sets: knob lines for what knobs hold, Ruby for a transpose; the
    # line's tune is the track's definition, its with: live knobs M1b)
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:drums, l.kit.tr909.tune(-6).transpose(2)) }
    130.times { s.process_buffer }
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'k')
    expect(text).to include('knob :"drums/tune", (-24.0..24.0).at(-6.0)', 'L.kit.tr909.transpose(2).with(tune: -6.0)')
    expect(text).not_to include('.tune(-6)')
    s2 = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false)
    @sessions << s2
    MB::Sound::GraphIO.load(text, session: s2)
    entry = MB::Sound::Arrangement::InstrumentPatch.entry_of(s2.arrangement.tracks[:drums].patch)
    expect(entry.given).to eq(transpose: 2, tune: -6.0)
    expect(s2.knobs[:"drums/tune"].value).to eq(-6)
    expect(s2.knobs[:"drums/tune"].edited?).to be(false)

    # (a kit played as its entry saves as its name with the knob line)
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:drums, l.kit.tr909) }
    130.times { s.process_buffer }
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'k')
    expect(text).to match(/track :drums, \w+, :tr909/)
  end
end

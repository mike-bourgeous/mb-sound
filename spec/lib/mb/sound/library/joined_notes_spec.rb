# What the library's one-voice sounds do in a joined line: the core has one
# rule (joined notes go on; notes_meet_spec), and a sound that wants otherwise
# says so in its definition.
RSpec.describe('library sounds in a joined line', :aggregate_failures) do
  before { MB::Sound.rewind }
  after { MB::Sound.rewind }

  # The level in dB of each quarter second of +seconds+ of a line of eighths.
  def levels(name, share, seconds: 4)
    clip = MB::Sound.seq(MB::Sound::C2, MB::Sound::G2, MB::Sound::Eb2, MB::Sound::Bb1).n8.legato(share).loop
    g = MB::Sound.with_seed(1) { MB::Sound.channels(MB::Sound::L.inst.public_send(name).call(clip)).to_a }
    x = Numo::DFloat.cast(SpecBuffers.join(Array.new(seconds * 60) { g.map { |c| c.sample(800).dup }[0] }))
    10 * Numo::NMath.log10((x.reshape(seconds * 4, 12_000)**2).mean(1) + 1e-12)
  end

  # Every envelope of the one voice of a sound's graph.
  def envelopes(name)
    clip = MB::Sound.seq(MB::Sound::C2).n8.loop
    nodes = MB::Sound.channels(MB::Sound::L.inst.public_send(name).call(clip)).to_a.flat_map(&:graph).uniq
    nodes.grep(MB::Sound::Notes::NoteEnvelope).select { |e| e.notes.mono_voice? }
  end

  strikes = %i[house_bass pulse_bass stab dnb_boom ambient_gong ambient_rainstick]

  it 'strikes every note where the sound says so, and only there' do
    strikes.each { |n| expect(envelopes(n).map(&:goes_on?).uniq).to eq([false]), n.to_s }
    # (roller: the sub and its tick)
    %i[acid roller bleep sync_lead hoover fretless_bass bamboo_flute foghorn].each { |n| expect(envelopes(n).map(&:goes_on?).uniq).to eq([true]), n.to_s }
    %i[house_bass pulse_bass].each { |n| expect((levels(n, 1) - levels(n, 0.99)).abs.max).to be < 1, n.to_s }
  end

  # (the maintainer, 2026-12-27, of the house bass: "I assume that I'll have a
  # knob somewhere I can turn to change envelope retriggering behavior")
  it 'has one knob for all envelopes where it strikes, on its AMP page, that a set keeps' do
    session = -> { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true) }
    level = ->(s) { x = Numo::DFloat.cast(SpecBuffers.join(Array.new(120) { s.process_buffer[0].dup }))[-48_000..]; 10 * Math.log10((x**2).mean) }
    within = ->(s, code) { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) } }
    %i[house_bass pulse_bass].each do |n|
      a = session.call
      within.(a, "track :b, seq(C2, C2, G2, C2).n8.legato(1).loop, L.inst.#{n}; bg :b")
      struck = level.(a)
      within.(a, 'turn :"b/synth/legato", true')
      expect(level.(a)).to be < struck - 3, n.to_s
      table = MB::Sound::UI::Inspect::Gatherer.new.call(a, { track: :b }).slots
      expect(table.pages[:amp].flat_map(&:slots).compact.map(&:name)).to include(:"b/synth/legato")

      text = MB::Sound::GraphIO.dump(a.arrangement, name: 'set')
      b = session.call
      within.(b, 'nil').then { MB::Sound::Session.with_context(session: b) { MB::Sound::GraphIO.load(text, session: b); MB::Sound.bg(:b) } }
      expect(level.(b)).to be < struck - 3, n.to_s
    ensure
      [a, b].compact.each(&:close)
    end
  end

  it 'goes on where it says nothing, held by its sustain' do
    # (an acid line was silent after 3.5 s; bleep and sync_lead struck)
    { acid: 3, bleep: 7, sync_lead: 3, hoover: 3, fretless_bass: 7 }.each do |n, within|
      joined = levels(n, 1)
      expect(joined[8..].min).to be > levels(n, 0.99)[8..].mean - within, n.to_s
    end
  end

  it 'plays the slides of an acid line as a 303 falls' do
    # (0.671 s to half is the start of 3.5 s to nothing along 30 dB)
    e = ->(decay, sustain, curve) {
      MB::Sound.rewind
      env = MB::Sound.seq(MB::Sound::C2).n1.synth(voices: 1) { |v| v.env(0.002, decay, sustain, 0.008, sensitivity: 1.0..1.0, curve: [0, curve, 0], gm: false) }
      SpecBuffers.join(Array.new(40) { env.sample(800).dup })
    }
    expect((e.(0.671, 0.5, 5.75) - e.(3.5, 0, 30)).abs.max).to be < 1e-3
  end

  # (static, so it can ask them all: a volume that falls to nothing says what
  # it does with a joined note)
  it 'dies away in none that says nothing, but the 808s' do
    shipped = Dir["#{MB::Sound::GraphIO.library_presets_dir}/{*,*/*}.mbg.rb"].select { |f| File.read(f).match?(/^(synth|\(synth|voice = synth).*voices: 1\b/) }
    names = shipped.map { |f| File.basename(f, '.mbg.rb').to_sym } + %i[acid house_bass roller stab]
    names = (names + strikes) & MB::Sound::L.inst.names.map(&:to_sym)
    expect(names.length).to be > 25
    dying = names.select { |n|
      volumes = envelopes(n).map(&:notes).uniq.flat_map(&:volume_envelopes)
      volumes.any? && volumes.all? { |e| e.struck_seconds.finite? && e.legato_mode.nil? && e.goes_on? } # (or the synth says it)
    }
    expect(dying).to eq([])
  end
end

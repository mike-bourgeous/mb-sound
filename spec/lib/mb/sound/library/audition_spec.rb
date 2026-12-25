# `audition entry` (ui-scaffold-1, the library picker's `a` key): plays an
# entry for a listen as player :audition, on CUE when the output has it,
# else on MAIN under the set; every kind with a sound plays something
# (effects and mastering chains on the audition mix, envelopes shaping a
# triangle and noise).
RSpec.describe(MB::Sound::Library::Audition, :aggregate_failures) do
  before { @sessions = [] }
  after {
    @sessions.each(&:close)
    MB::Sound.rewind
  }

  def session
    s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false)
    @sessions << s
    s
  end

  it 'plays something for every entry kind with a sound, and says what the others are' do
    idx = MB::Sound::Library.index
    groups = idx.entries.reject { |e| %i[set clip].include?(e.kind) }.group_by { |e| [e.kind, e.family] }
    played = groups.filter_map do |(kind, family), entries|
      e = entries.first
      begin
        g = MB::Sound::Playable.graph(described_class.playable(e))
      rescue MB::Sound::Playable::Unplayable => err
        expect(kind).to eq(:sample_edit), "#{e.head_path}: #{err.message}"
        next
      end
      peak = 60.times.map { g.nodes.map { |n| (b = n.sample(800)) ? b.abs.max : 0 }.max }.max
      expect(peak).to be > 0.001, "#{e.head_path} (#{kind} #{family}) is silent"
      [kind, family]
    end
    expect(played.map(&:first).uniq).to include(:instrument, :kit, :effect, :master, :envelope, :generator, :flow)
  end

  # (ux-friction-4, the maintainer's take of 2026-11-21: with his fonts
  # installed `bg :x, L.kit.jazz` raised "Cannot make a MIDI stream from
  # #<Kit ...>", and `bg :y, L.inst.funk_kit` "Nothing in Clip(...) plays
  # a TR-808 voice"; the sweep above meets the kits by kind on their
  # fallback machine only)
  it 'plays every kit by kind on a SoundFont, and drum instruments a beat' do
    require_relative '../../../../support/sf2_writer'
    dir = File.dirname(tmp_path('fonts/x'))
    FileUtils.mkdir_p(dir)
    MB::Sound::Sampler::FontPath.only = [dir]
    MB::Sound::Drums::InstalledKits::KINDS.each_value do |k|
      name, (bank, program) = k[:fonts].first
      SF2Writer.drum_kit(File.join(dir, "#{name}.sf2"), keys: 35..61, name: name, bank: bank, program: program) unless File.exist?(File.join(dir, "#{name}.sf2"))
    end
    kits = MB::Sound::L.kit.installed.entries
    drums = MB::Sound::Library.index.entries(kind: :instrument).select { |e| e.name.to_s.match?(/kit|drum/) || e.tags.include?(:drums) }
    expect(kits.map(&:name)).to include(:acoustic, :jazz, :hand_percussion, :gm)
    expect(drums.map(&:name)).to include(:funk_kit)
    (kits + drums).each do |e|
      expect(MB::Sound::Drums::InstalledKits.found(e.name)).not_to be_nil if e.family == :installed
      g = MB::Sound::Playable.graph(described_class.playable(e))
      peak = 60.times.map { g.nodes.map { |n| (b = n.sample(800)) ? b.abs.max : 0 }.max }.max
      expect(peak).to be > 0.001, "#{e.head_path} is silent"
    end
  end

  # (the maintainer, 2026-12-24: "The wobble bass audition doesn't audition
  # at bass range")
  it 'plays every bass in its register' do
    bench = MB::Sound::Library::Bench
    instruments = MB::Sound::Library.index.entries(kind: :instrument)
    basses = instruments.select { |e| described_class.bass?(e) }
    expect(basses.map(&:name)).to include(:wobble_bass, :foghorn, :dnb_reese, :warm_sub, :acid, :house_bass, :square_bass)
    expect(basses).to eq(instruments.select { |e| bench.role_of(e) == :bass })
    expect(described_class.bass_phrase.events.map { |e| e.value.to_i }.minmax).to eq([28, 45])

    basses.each do |e|
      played = nil
      allow(e).to receive(:call).and_wrap_original { |m, clip, **o| played = clip; m.call(clip, **o) } unless e.frozen?
      text = MB::Sound::Playable.graph(described_class.playable(e)).description
      expect(text).to match(/playing (a bass line in A|an 808 line)/), "#{e.head_path}: #{text}"
      expect(played.events.map { |x| x.value.to_i }.max).to be <= 45 if played
    end
    expect(MB::Sound::Playable.graph(:wobble_bass).description).to eq('preset :wobble_bass playing a bass line in A')
    expect(MB::Sound::Playable.graph(MB::Sound::L.inst.felt_piano).description).to eq('L.inst.felt_piano playing a demo phrase')
  end

  it 'plays on MAIN at -6 dB without CUE, on CUE with it, and stops' do
    s = session
    MB::Sound::Session.with_context(session: s) do
      r = MB::Sound.audition(MB::Sound::L.inst.dnb.dnb_sub)
      expect(r.where).to eq(:main)
      expect(r.to_s).to eq('audition L.inst.dnb_sub: playing a bass line in A, on MAIN at -6 dB (no CUE on this output); audition off stops it')
      s.process_buffer
      expect(s.players.keys).to eq([:audition])
      expect(MB::Sound.audition(:off).map(&:to_s)).to all(start_with('stop :audition'))
      4.times { s.process_buffer }
      expect(s.players.keys).to be_empty
      expect(MB::Sound.audition(:off)).to eq('audition: nothing playing')

      s.cue_output = :phones
      expect(s.cue_heard?).to eq(true)
      r = MB::Sound.audition(MB::Sound::L.fx.reverb.hall)
      expect(r.where).to eq(:cue)
      expect(r.to_s).to include('on the audition mix (beat and bass, pluck, pad, then its tail), on CUE')
      s.process_buffer
      expect(s.players.keys).to eq([:"audition/cue"])
      MB::Sound.audition(:off)
      4.times { s.process_buffer }
      expect(s.players.keys).to be_empty
    end
  end

  it 'starts on the next beat (maintainer, 2026-10-30)' do
    s = session
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.bg(:pulse, MB::Sound.seq(MB::Sound::C3).n4.loop.tone.sine.at(-30.db) * 1, on: :now)
      5.times { s.process_buffer } # (0.083 s into the first beat at 120 BPM)
      r = MB::Sound.audition(MB::Sound::L.inst.dnb.dnb_sub)
      expect(r.change.to_s).to eq('bg :audition lands 1:2 (queued)')
      expect(r.to_s).to include('on MAIN at -6 dB')
      MB::Sound.audition(:off)
    end
  end

  it 'takes names, and explains ambiguous and unknown ones' do
    expect(described_class.entry_for(:tr909).head_path).to eq('L.kit.tr909')
    expect { described_class.entry_for(:dnb) }.to raise_error(ArgumentError, /audition :dnb: \d+ entries are named or tagged dnb \(L\./)
    expect { described_class.entry_for(:hal) }.to raise_error(ArgumentError, /audition :hal: nothing under L.all is :hal.*hall/m)
    expect { described_class.entry_for('hall') }.to raise_error(ArgumentError, /takes a library entry/)
  end

  # (humanize-feel-1: fm_ep humanized its own input until ux-friction-5
  # moved look-ahead processing off instruments; the maintainer: "build
  # humanize into the right places where it would have existed on the
  # instrument before", then "a very light strum+reduced humanize might be
  # good enough for now")
  describe 'FELT' do
    def instrument(name) = MB::Sound::Library.index.entries(kind: :instrument).find { |e| e.name == name }
    def starts(clip) = clip.events.map(&:start).sort
    def whole(length) = MB::Sound::Sequence::Duration.whole_notes(length)

    it 'names library instruments only' do
      described_class::FELT.each do |name|
        expect(instrument(name)).not_to be_nil, "FELT names #{name.inspect}, not a library instrument"
      end
    end

    it "strums fm_ep's chords lightly and humanizes every note a little, seeded; other instruments play as written" do
      fm_ep = instrument(:fm_ep)
      other = instrument(:fm_bass)
      plain = MB::Sound::Playable.demo_phrase
      strum = whole(described_class::FEEL_STRUM[0])
      wiggle = whole(described_class::FEEL_HUMANIZE)
      expect(described_class::FEEL_STRUM[1]).to eq(:down)

      felt = MB::Sound.with_seed(3) { described_class.feel(fm_ep, plain) }
      expect(MB::Sound.with_seed(3) { described_class.feel(fm_ep, plain) }.events).to eq(felt.events)
      expect(MB::Sound.with_seed(4) { described_class.feel(fm_ep, plain) }.events).not_to eq(felt.events)

      # Single notes move by the humanize only
      line = plain.events.first(4).zip(felt.events.sort_by(&:start).first(4))
      expect(line.map { |a, b| (b.start - a.start).abs }.max).to be <= wiggle
      expect(line.count { |a, b| b.start != a.start }).to be >= 3

      # The closing chord rolls low to high over about the strum, each note
      # within the humanize of its strummed place
      chord_start = plain.events.map(&:start).max
      chord = felt.events.select { |e| e.start >= chord_start - wiggle }.sort_by { |e| e.value.to_i }
      expect(chord.length).to eq(3)
      chord.each_with_index do |e, i|
        expect((e.start - (chord_start + strum * i / 2)).abs).to be <= wiggle
      end
      spread = chord.map(&:start).max - chord.map(&:start).min
      expect(spread).to be_between(strum - 2 * wiggle, strum + 2 * wiggle)

      expect(described_class.feel(other, plain)).to equal(plain)
    end

    it 'keeps the strum on a loop and draws new humanize offsets each cycle, and leaves a chord at the start rolled' do
      fm_ep = instrument(:fm_ep)
      strum = whole(described_class::FEEL_STRUM[0])
      wiggle = whole(described_class::FEEL_HUMANIZE)
      chord = MB::Sound.seq([MB::Sound::A3, MB::Sound::C4, MB::Sound::E4]).n2

      loop = MB::Sound.with_seed(0) { described_class.feel(fm_ep, chord.loop) }
      expect(loop).to be_looping
      cycles = (0..2).map { |c| loop.events_for(c).sort_by { |e| e.value.to_i }.map(&:start) }
      expect(cycles.uniq.length).to eq(3)
      cycles.each do |times|
        times.each_with_index { |t, i| expect((t - strum * i / 2).abs).to be <= wiggle }
      end

      once = MB::Sound.with_seed(0) { described_class.feel(fm_ep, chord) }
      times = once.events.sort_by { |e| e.value.to_i }.map(&:start)
      expect(times.min).to be >= 0
      expect(times.max - times.min).to be >= strum - 2 * wiggle
    end

    it "gives fm_ep's Bench phrases the feel, saying so" do
      fm_ep = instrument(:fm_ep)
      bench = MB::Sound::Library::Bench
      bench.materials_for(fm_ep).each do |m|
        expect(m.about).to end_with(', strummed 6 ms down, humanized +/-2 ms')
        expect(MB::Sound.with_seed(0) { starts(m.build) }).not_to eq(starts(bench.phrase(m.key, fm_ep).build))
      end
      expect(bench.material(fm_ep, :lead_line).about).to end_with('humanized +/-2 ms')
      expect(bench.materials_for(instrument(:fm_bass)).map(&:about).grep(/humanized/)).to be_empty
    end

    it 'leaves the Bench phrases as written beside an Audition without the feel (a --vs checkout from before it)' do
      fm_ep = instrument(:fm_ep)
      stub_const('MB::Sound::Library::Audition', Module.new)
      materials = MB::Sound::Library::Bench.materials_for(fm_ep)
      expect(materials.map(&:about).grep(/humanized/)).to be_empty
      expect(starts(materials[0].build)).to eq(starts(MB::Sound::Library::Bench.phrase(materials[0].key, fm_ep).build))
    end
  end
end

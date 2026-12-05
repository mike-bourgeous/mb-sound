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

  it 'plays on MAIN at -6 dB without CUE, on CUE with it, and stops' do
    s = session
    MB::Sound::Session.with_context(session: s) do
      r = MB::Sound.audition(MB::Sound::L.inst.dnb.dnb_sub)
      expect(r.where).to eq(:main)
      expect(r.to_s).to eq('audition L.inst.dnb_sub: playing a demo phrase, on MAIN at -6 dB (no CUE on this output); audition off stops it')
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
  # instrument before", "+/- 4ms would be better")
  describe 'HUMANIZED' do
    def instrument(name) = MB::Sound::Library.index.entries(kind: :instrument).find { |e| e.name == name }
    def starts(clip) = clip.events.map(&:start).sort

    it 'names library instruments only' do
      described_class::HUMANIZED.each do |name|
        expect(instrument(name)).not_to be_nil, "HUMANIZED names #{name.inspect}, not a library instrument"
      end
    end

    it "humanizes fm_ep's demo phrase and Bench phrases by +/-4 ms, seeded, and leaves other instruments alone" do
      fm_ep = instrument(:fm_ep)
      other = instrument(:fm_bass)
      plain = MB::Sound::Playable.demo_phrase
      limit = MB::Sound::Sequence::Duration.whole_notes(MB::Sound::Sequence::Feel::HUMANIZE_TIME)

      felt = MB::Sound.with_seed(3) { described_class.feel(fm_ep, plain) }
      expect(MB::Sound.with_seed(3) { described_class.feel(fm_ep, plain) }.events).to eq(felt.events)
      expect(MB::Sound.with_seed(4) { described_class.feel(fm_ep, plain) }.events).not_to eq(felt.events)
      moved = felt.events.zip(plain.events).map { |a, b| (a.start - b.start).abs }
      expect(moved.max).to be <= limit
      expect(moved.count(&:positive?)).to be >= plain.events.length - 2
      # The closing chord's three notes strike apart, within 8 ms
      chord = felt.events.select { |e| e.start >= plain.events.map(&:start).max - limit }
      expect(chord.length).to eq(3)
      expect(chord.map(&:start).max - chord.map(&:start).min).to be_between(0, 2 * limit).exclusive

      expect(described_class.feel(other, plain)).to equal(plain)

      bench = MB::Sound::Library::Bench
      bench.materials_for(fm_ep).each do |m|
        expect(m.about).to end_with('humanized (+/-4 ms)')
        expect(MB::Sound.with_seed(0) { starts(m.build) }).not_to eq(starts(bench.phrase(m.key, fm_ep).build))
      end
      expect(bench.material(fm_ep, :lead_line).about).to end_with('humanized (+/-4 ms)')
      expect(bench.materials_for(other).map(&:about).grep(/humanized/)).to be_empty
    end
  end
end

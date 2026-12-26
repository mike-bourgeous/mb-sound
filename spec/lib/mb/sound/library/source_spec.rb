require 'fileutils'

# A library sound written out as code (library-source-1): `ruby L.inst.acid`
# prints a track that plays by itself, and pasted it plays what the entry plays.
RSpec.describe MB::Sound::Library::Source do
  let(:lib) { MB::Sound::Library }
  let(:user) { File.dirname(tmp_path('user/x')) }
  let(:main) { MB::Sound }

  around do |ex|
    old = ENV.to_h.slice('MB_SOUND_USER_PRESETS', 'MB_SOUND_PRESETS')
    ENV.delete('MB_SOUND_PRESETS')
    ENV['MB_SOUND_USER_PRESETS'] = user
    lib.reload!
    ex.run
  ensure
    %w[MB_SOUND_USER_PRESETS MB_SOUND_PRESETS].each { |k| old.key?(k) ? ENV[k] = old[k] : ENV.delete(k) }
    lib.reload!
  end

  after do
    @sessions&.each(&:close)
    MB::Sound.rewind
  end

  # Runs +code+ as the console does (its self is MB::Sound, so A1 is a note).
  def paste(code) = main.module_eval(code)

  # The channels a new Session plays over +buffers+ buffers with what the
  # block sets up on track :mine, from the same seed.
  def played(buffers: 60)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(realtime: false, output: out)
    (@sessions ||= []) << s
    MB::Sound::Session.with_context(session: s) do
      yield s
      MB::Sound.bg(:mine)
      buffers.times { s.process_buffer }
    end
    out.captured.then { |d| d.is_a?(Array) ? d : d.to_a }.map { |c| Numo::DFloat.cast(c) }
  end

  # [the entry's peak, the largest difference its printed code plays].
  def compare(entry, code = described_class.text(entry), buffers: 60)
    a, b = if entry.kind == :effect
             base = -> { MB::Sound.track(:mine, paste(described_class::CLIPS[:lead]), MB::Sound::L.inst.dnb_pluck, level: -12.db) }
             [played(buffers: buffers) { base.(); MB::Sound.fx(:mine, entry) }, played(buffers: buffers) { base.(); paste(code) }]
           else
             [played(buffers: buffers) { MB::Sound.track(:mine, paste(described_class.clip(entry)), entry, level: -12.db) }, played(buffers: buffers) { paste(code) }]
           end
    [a.map { |c| c.abs.max }.max, a.zip(b).map { |x, y| (x - y).abs.max }.max]
  end

  # One of each source, fast ones.
  [
    [:genre_patch, :acid], [:genre_patch, :rain], [:genre_patch, :roller], [:preset, :house_organ], [:struck, :gong],
    [:bass808, :trap_808], [:machine, :tr909], [:reverb, :hall], [:shape_db, :fuzz], [:chorus, :juno2], [:preset, :organ_glow],
  ].each do |family, name|
    it "prints #{family} #{name} as code that plays the same" do
      entry = lib.index.entries(family: family).find { |e| e.name == name }
      peak, diff = compare(entry)
      expect(peak).to be > 0.005
      expect(diff).to eq(0)
    end
  end

  it 'hears a number changed in the printed code' do
    entry = MB::Sound::L.inst.acid
    code = described_class.text(entry)
    expect(code).to include('(40.0..4000.0).at(300.0)').and include("veg = v.env(")
    peak, diff = compare(entry, code.sub('at(300.0)', 'at(900.0)'))
    expect(diff).to be > peak * 0.05
  end

  # Every shipped instrument, kit, and effect.  (Eight effects are -104 to
  # -148 dB off, probably since their track knobs read settings in float32.)
  MB::Sound::Library.index.entries.select { |e| %i[instrument kit effect].include?(e.kind) && e.shelf.shipped? }.group_by { |e| [e.kind, e.family] }.each do |(kind, family), entries|
    it "prints every shipped #{family} #{kind} as code that plays the same", slow: true,
      render_budget: { seconds: entries.length * 5, reason: 'each entry and its printed code, 0.75 s (2 s for a slow riser)' } do
      close = %i[barberpole rubbing_coil blown shredded kicked_in reel slapback ping_pong]
      wrong = entries.filter_map { |e|
        peak, diff = compare(e, buffers: e.name == :riser ? 120 : 45)
        @sessions.each(&:close).clear
        # (a reverb from before set format 50 has its level in numbers, four decimals of a dB)
        close_enough = close.include?(e.name) || described_class.text(e).match?(/level: -?[\d.]+\.db/)
        # (and these two go through a bit crusher after it, whose steps round
        # the other way now and then: 1 of its 2**10)
        crushed = %i[ambient_harp ambient_koto].include?(e.name)
        limit = crushed ? peak * 10**(-50 / 20.0) : close_enough ? peak * 10**(-100 / 20.0) : 0
        "#{e.name}: #{peak < 1e-5 ? 'silent' : "off by #{diff} of #{peak}"}" if diff > limit || peak < 1e-5
      }
      expect(wrong).to eq([])
    end
  end

  it 'writes out a library file\'s instrument and chain' do
    FileUtils.mkdir_p(user)
    File.write(File.join(user, 'lines.rb'), <<~'RUBY')
      library 3
      instrument :keysy, tags: %i[keys] do |midi|
        # a plain saw
        synth(midi, voices: 4) { |v| v.hz.saw.lp4(900) * v.amp_env }
      end
      chain :dubby do |sig|
        sig.delay(3.n16, feedback: 0.4)
      end
    RUBY
    lib.reload!
    expect(described_class.text(MB::Sound::L.inst.keysy)).to end_with(<<~'RUBY'.chomp)
      do |midi|
        # a plain saw
        synth(midi, voices: 4) { |v| v.hz.saw.lp4(900) * v.amp_env }
      end
    RUBY
    expect(described_class.text(MB::Sound::L.fx.dubby)).to end_with("fx :mine, ->(sig) {\n  sig.delay(3.n16, feedback: 0.4, dry: 0)\n}") # (as library 3 played it)
    expect(compare(MB::Sound::L.inst.keysy)).to match([be > 0.005, 0.0])
  end

  # (`.legato` in a shipped document from before format 49 held through
  # touching notes; printed as it stood, the line struck them)
  it 'writes an older document\'s words as they were meant, fast and slow' do
    entry = MB::Sound::L.inst.fretless_bass
    code = described_class.text(entry)
    expect(code).to include('.legato(:touching)')
    expect(code).not_to match(/\.legato\b(?!\()/)
    expect(compare(entry, code)).to match([be > 0.005, 0.0])

    old = "graph 44, name: \"x\"\ninputs :midi\nsynth(midi) { |v| v.hz.saw.lp4(900, drive: 2) * v.env(0, 1, 0, 1).legato }.reverb(:shimmer)\n"
    now = described_class::DocumentText.current(old)
    expect(now).to include('drive: 2, drive_mode: :input)', '.legato(:touching)', 'shimmer_mode: :grains')
    expect(described_class::DocumentText.current(old.sub('44', MB::Sound::GraphIO::FORMAT.to_s))).to eq(old.sub('44', MB::Sound::GraphIO::FORMAT.to_s))
  end

  # (one place knows an older file's words; a new format's must be there)
  it 'knows every change that a library format made for older documents too' do
    changes = described_class::DocumentText::CHANGES
    expect(changes.values.max).to eq(lib::FORMAT)
    expect(MB::Sound::GraphIO::FORMATS.values).to include(*changes.keys)
  end

  it "writes an older library file's words as they were meant" do
    FileUtils.mkdir_p(user)
    voices = {
      held: 'v.hz.saw * v.env(0.001, 0.1, 0, 0.01).legato', kw: 'v.hz.saw * v.env(0.001, 0.1, 0, 0.01, legato: true)',
      meg: 'v.hz.saw * v.acid_env(decay: 0.2)', driven: 'v.hz.saw.lp4(900, drive: 4) * v.amp_env',
    }
    File.write(File.join(user, 'old.rb'), "library 6\n" + voices.map { |n, c| "instrument :old_#{n} do |midi|\n  synth(midi, voices: 1) { |v| #{c} }\nend\n" }.join)
    lib.reload!
    voices.each_key do |n|
      entry = MB::Sound::L.inst.public_send(:"old_#{n}")
      code = described_class.text(entry)
      expect(code).to include(n == :driven ? 'drive_mode: :input' : ':touching'), code
      expect(compare(entry, code)).to match([be > 0.005, 0.0]), n.to_s
    end
    paren = "graph(44, name: \"x\")\ninputs :midi\nsynth(midi) { |v| v.env.legato }\n"
    expect(described_class::DocumentText.current(paren)).to include('v.env.legato(:touching)')
  end

  it "writes acid in the tuning its `with` says, at that tuning's level" do
    acid = MB::Sound::L.inst.acid
    held = { env: { legato: :touching }, diode: { cutoff: { acid_env: { legato: :touching } } } }
    { acid => ['-6.4.db', 'old = false'], acid.with(**held) => ['-5.3.db', 'old = false'], acid.with(diode: { drive_mode: :input }) => ['-4.6.db', 'old = true'] }.each do |entry, texts|
      code = described_class.text(entry)
      expect(code).to include(*texts)
      expect(compare(entry, code)).to match([be > 0.005, be < 1e-6]), texts.to_s
    end
  end

  it 'writes out what `with` gives' do
    text = described_class.text(MB::Sound::L.inst.init.with(cutoff: 700.hz, filter: { drive: 6.db }))
    expect(text).to include('cutoff = param :cutoff, (20.0..20000.0).at(700.0)').and match(%r{^turn :"mine/filter/drive", 1\.99})
    expect(described_class.text(MB::Sound::L.kit.tr909.transpose(2))).to include(').transpose(2), level:')
  end

  it 'prints from the console, a line for what has no code of its own, and says which when a word names several' do
    expect { MB::Sound.ruby(MB::Sound::L.inst.house_bass) }.to output(/\A# L\.inst\.house_bass: .*\ntrack :mine, seq\(.*do \|source\|/).to_stdout
    expect { MB::Sound.ruby(MB::Sound::L.gen.beat.techno) }.to output(/^L\.gen\.beat\.techno\(seed: \d+\)$/).to_stdout
    expect { MB::Sound.ruby(MB::Sound::L.fx.room_smash.limit) }.to output(/^fx :mine, L\.fx\.room_smash\.limit$/).to_stdout
    expect { MB::Sound.ruby(MB::Sound::L.fx.reverb) }.to raise_error(ArgumentError, /one sound's code.*ruby L\.fx\./)
  end

  describe 'save :name, :track of your own code' do
    it 'keeps it as an instrument at the values its knobs hold, which plays the same' do
      code = described_class.text(MB::Sound::L.inst.acid)
      told = nil
      a = played(buffers: 200) do |s|
        paste(code)
        MB::Sound.bg(:mine)
        MB::Sound.turn(:"mine/cutoff", 900)
        4.times { s.process_buffer }
        expect { told = MB::Sound.save(:my_acid, :mine, tags: %i[squelch]) }.to output(/Saved my_acid/).to_stdout
      end
      expect(told).to end_with('my_acid.mbg.rb')
      e = MB::Sound::L.inst.my_acid
      expect(e.params.transform_values(&:default)).to include(cutoff: 900.0, env_mod: 3.0, glide: 0.06, drive: 1.5)
      expect(e.tags).to include(:squelch)
      expect(a.map { |c| c.abs.max }.max).to be > 0.005

      peak, diff = compare(e, code.sub('at(300.0)', 'at(900.0)').sub(/acid\(A1.*?\.loop/, described_class.clip(e)))
      expect(peak).to be > 0.005
      expect(diff).to be < peak * 1e-5
    end

    it 'saves the newest code\'s numbers while it waits for its bar' do
      played do |s|
        paste(described_class.text(MB::Sound::L.inst.acid).sub('at(300.0)', 'at(500.0)'))
        MB::Sound.bg(:mine)
        90.times { s.process_buffer }
        expect { paste(described_class.text(MB::Sound::L.inst.house_bass)) }.to output(/its new patch doesn't read/).to_stdout
        expect { MB::Sound.save(:my_house, :mine) }.to output(/Saved my_house/).to_stdout
      end
      expect(MB::Sound::L.inst.my_house.params[:cutoff].default).to eq(200.0)
    end

    # Saves track :mine, whose patch is +code+, as :kept with +turns+ made;
    # returns its params' values.
    def kept(code, fx: nil, **turns)
      played(buffers: 4) do |s|
        paste("track(:mine, seq(A2, C3).n8.loop) { |m| #{code} }")
        MB::Sound.fx(:mine, fx) if fx
        MB::Sound.bg(:mine)
        2.times { s.process_buffer }
        turns.each { |k, v| MB::Sound.turn(:"mine/#{k}", v) }
        4.times { s.process_buffer }
        expect { MB::Sound.save!(:kept, :mine) }.to output(/Saved kept/).to_stdout
      end
      MB::Sound::L.inst.kept.params.transform_values { |p| MB::Sound::Param.magnitude(p.default) }
    end

    it 'keeps the knobs of a library sound its block plays, turned ones too' do
      expect(kept('L.inst.acid.(m)', cutoff: 900)).to include(cutoff: 900.0, drive: 1.5)
      expect(kept('L.inst.acid.with(drive: 2).(m)', cutoff: 900)).to include(cutoff: 900.0, drive: 2.0)
      expect(kept('preset(:house_organ, midi: m)', bars: 1.5)).to include(bars: 1.5, perc: 1.0)
    end

    it 'keeps params given with units' do
      expect(kept('synth(m) { |v| v.hz.saw.lp4(param(:cut, (20.hz..5000.hz).at(500.hz))) * v.amp_env }', cut: 900)).to eq(cut: 900.0)
      expect(kept('synth(m) { |v| v.hz.saw * v.amp_env }.delay(param(:gap, 50.ms))')).to match(gap: be_within(1e-9).of(0.05))
    end

    it 'refuses what wouldn\'t load, keeping the preset that is there, and names an effect it leaves out' do
      expect { kept('L.inst.acid.(m)', fx: MB::Sound::L.fx.hall) }.to output(/kept doesn't have its effect \(fx :mine\)/).to_stderr
      %w[in if midi Cutoff].each do |name|
        expect { kept("synth(m) { |v| v.hz.saw * v.amp_env } * param(:#{name}, 0.5)") }.to raise_error(ArgumentError, /Not saved: param :#{name}/)
      end
      expect(MB::Sound::L.inst.kept.params).to include(:cutoff)
    end
  end

  # (found comparing builds, 2026-12-25: the pasted code worked only on the
  # machine that printed it)
  it "names the library's own files wherever it is installed" do
    named = %i[bowl_cloud grain_pad jungle_breaks].map { |n| described_class.text(MB::Sound::L.inst.public_send(n)) }
    named += lib.index.entries.select { |e| e.shelf.shipped? && e.family == :preset && %i[instrument effect].include?(e.kind) }.map { |e| described_class.text(e) }
    expect(named.grep(/\#\{MB::Sound::GraphIO.library_presets_dir\}/).length).to be >= 6
    expect(named.join).not_to include(MB::Sound::GraphIO.library_presets_dir)
    file = named[0][/Sample\["[^"]*"\]/]
    expect(MB::Sound.module_eval(file).seconds.to_f).to be > 0.5 # rubocop:disable Security/Eval
    expect(named[0]).to include('its sound is the recording in this file')
  end

  it 'prints a document whose header and body share a line, and its files by their full paths' do
    FileUtils.mkdir_p(File.join(user, 'tight.mbg', 'assets'))
    File.write(File.join(user, 'tight.mbg', 'assets', 'a.wav'), '')
    File.write(File.join(user, 'tight.mbg', 'tight.mbg.rb'), <<~'RUBY')
      graph 47, name: "tight", kind: :synth
      inputs midi: :notes; param :cutoff, (20.0..2000.0).at(500.0); x = 2; synth(midi) { |v| v.hz.saw.lp4(cutoff * x) } + Sample['assets/a.wav'].node
    RUBY
    lib.reload!
    entry = lib.index.entries(kind: :instrument).find { |e| e.name == :tight }
    expect(described_class.text(entry)).to include("\n  x = 2; synth(midi) {").and include("Sample[\"#{user}/tight.mbg/assets/a.wav\"]")
  end
end

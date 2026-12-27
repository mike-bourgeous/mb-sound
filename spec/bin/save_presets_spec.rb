require 'shellwords'

# The presets that come with mb-sound (presets/, bin/save_presets.rb): each
# loads from its document and plays bit for bit like the script patch or
# effect method it was saved from.
require File.expand_path('../../bin/save_presets.rb', __dir__)

RSpec.describe('bin/save_presets.rb') do
  before(:all) do
    %w[dnb jungle ambient funk electric_pianos sq80_voice halftime].each { |s| require File.expand_path("../../bin/synths/#{s}.rb", __dir__) }
  end

  after { MB::Sound.rewind }

  let(:io) { MB::Sound::GraphIO }

  # Words of where a preset came from, kept out of its description (in its
  # metadata's origin instead; fixes-21)
  let(:provenance_words) { /persona|fictional|research branch|research-|bin\/|Bench|first made by|\b[a-z]+(-[a-z0-9]+)*-\d+\b/ }
  let(:midi_file) { MB::Sound::LIBRARY_PRESET_MIDI }

  # Renders +graph+ for +buffers+ buffers of 800 samples, every channel.
  def render_buffers(graph, buffers)
    outs = patch_outputs(graph)
    (0...buffers).map { outs.map { |o| o.sample(800)&.dup } }
  end

  # Bit for bit; a file (or the record in it) with a reverb from before set format 50 beside its
  # script, which has that level in numbers (Reverb::OldLevels.tuned), to -100
  # dB, or -50 dB where a bit crusher after it rounds some steps the other way.
  def expect_the_same(got, expected, file)
    return expect(got).to eq(expected) unless File.read(file).match?(/reverb\b|jungle_record/)
    a, b = [got, expected].map { |bufs| Numo::SFloat.cast(SpecBuffers.join(bufs.flat_map { |x| x.compact })) }
    expect(a.length).to eq(b.length)
    expect(rms_db(a - b) - rms_db(b)).to be < (File.basename(file).match?(/koto|harp/) ? -50 : -100)
  end

  it 'has every preset in presets/, and nothing else' do
    names = io.presets[io.library_presets_dir]
    expect(names.sort).to eq(MB::Sound.library_preset_names.sort)
  end

  MB::Sound::LIBRARY_PRESET_PATCHES.each do |name, (script, patch, *_extra)|
    it "loads #{name} and plays it like #{File.basename(script)} -p #{patch}" do
      file = MB::Sound.library_preset_file(io.library_presets_dir, name)
      doc = io.parse(file)
      expect(doc.inputs).to eq([:midi])
      expect(doc.kind).to eq(:synth)
      wave = script.end_with?('wave_voices.rb')
      expect(doc.description).to eq(MB::Sound.public_send(:"#{File.basename(script, '.rb')}_description", patch))
      # (fixes-21: the description says what it sounds like; where it came
      # from is metadata)
      expect(doc.description).not_to match(provenance_words)
      origin = doc.meta[:origin]
      if script.end_with?('sq80_voice.rb')
        expect(origin).to include("From #{script}", 'sq80-lib-1')
      elsif wave
        expect(origin).to include("From #{script}", 'research-sq80 prototype', 'protos-1')
      elsif script.end_with?('init_voice.rb')
        expect(origin).to include("From #{script}", 'sound-design-2')
      else
        expect(origin).to include("From #{script}", 'persona panel experiment')
      end

      # Drum kits play GM drum notes (kick, hat, snare, shaker, ride, conga)
      midi = -> {
        if [:drums, :perc, :beat].include?(patch)
          MB::Sound::Notes.new(patch_notes([36, 0, 0.1, 1.0], [42, 0.1, 0.2], [38, 0.2, 0.3], [70, 0.3, 0.4], [51, 0.4, 0.5], [64, 0.5, 0.6]))
        else
          MB::Sound::Notes.new(midi_file)
        end
      }

      MB::Sound.seed(MB::Sound::Internal.default_seed) # as the script saw it
      direct =
        if wave
          MB::Sound.wave_voice(midi.(), patch)
        else
          MB::Sound.public_send("#{File.basename(script, '.rb')}_patch", midi.(), patch)
        end
      # (at the library's instrument level, as --save-level saved it)
      direct = MB::Sound.library_level(direct, name)
      expected = render_buffers(direct, 40)

      loaded = io.load(file, inputs: { midi: midi.() })
      got = render_buffers(loaded, 40)
      expect(got.length).to eq(expected.length)
      expect_the_same(got, expected, file)
      expect(expected.flatten.compact.map { |b| b.abs.max }.max).to be > 0
    end
  end

  MB::Sound::LIBRARY_PRESET_VOICES.each do |name|
    it "loads the #{name} library voice and plays it like library_voices.rb -p #{name}" do
      s = MB::Sound::LIBRARY_VOICES.fetch(name)
      file = MB::Sound.library_preset_file(io.library_presets_dir, name)
      doc = io.parse(file)
      expect(doc.inputs).to eq([:midi])
      expect(doc.kind).to eq(:synth)
      expect(doc.description).to eq(MB::Sound.library_voices_description(name))
      expect(doc.description).not_to match(provenance_words)
      expect(doc.meta[:origin]).to include('library-voices-1')
      expect(doc.header[:tags]).to eq(s[:tags])
      expect(doc.params.keys).to eq(s[:knobs].keys)

      midi = -> { MB::Sound::Notes.new(midi_file) }
      direct = MB::Sound.with_seed(0) { MB::Sound.library_level(MB::Sound.library_voice(midi.(), name), name) }
      expected = render_buffers(direct, 40)
      got = render_buffers(io.load(file, inputs: { midi: midi.() }), 40)
      if s[:prepare]
        # (a bounced source: the document keeps it as a 24-bit FLAC asset)
        join = ->(bufs) { Numo::SFloat.cast(SpecBuffers.join(bufs.flat_map { |b| b.compact })) }
        expect(rms_db(join.(got) - join.(expected)) - rms_db(join.(expected))).to be < -100
      else
        expect(got).to eq(expected)
      end
      expect(expected.flatten.compact.map { |b| b.abs.max }.max).to be > 0
    end
  end

  MB::Sound::LIBRARY_PRESET_HALFTIME.each do |name|
    it "loads the #{name} halftime preset and plays it like halftime.rb's #{name}" do
      s = MB::Sound::HALFTIME_PATCHES.fetch(name)
      file = MB::Sound.library_preset_file(io.library_presets_dir, name)
      doc = io.parse(file)
      expect(doc.inputs).to eq([:midi])
      expect(doc.kind).to eq(:synth)
      expect(doc.description).to eq(MB::Sound.halftime_description(name))
      expect(doc.description).not_to match(provenance_words)
      expect(doc.meta[:origin]).to include('n109-1', 'persona panel')
      expect(doc.header[:tags]).to eq(s[:tags])
      expect(doc.params.keys).to eq(s[:knobs].keys)

      midi = -> { MB::Sound::Notes.new(s[:drums] ? patch_notes([36, 0, 0.1, 1.0], [38, 0.1, 0.2], [39, 0.2, 0.3], [42, 0.3, 0.4], [51, 0.4, 0.5]) : midi_file) }
      direct = MB::Sound.with_seed(0) { MB::Sound.library_level(MB::Sound.halftime_patch(midi.(), name), name) }
      expected = render_buffers(direct, 40)
      expect_the_same(render_buffers(io.load(file, inputs: { midi: midi.() }), 40), expected, file)
      expect(expected.flatten.compact.map { |b| b.abs.max }.max).to be > 0
    end
  end

  MB::Sound::LIBRARY_PRESET_SONG_VOICES.each do |name|
    it "loads the #{name} song voice preset and plays it like song_voices.rb's #{name}" do
      s = MB::Sound::SONG_VOICES.fetch(name)
      file = MB::Sound.library_preset_file(io.library_presets_dir, name)
      doc = io.parse(file)
      expect(doc.inputs).to eq([:midi])
      expect(doc.kind).to eq(:synth)
      expect(doc.description).to eq(MB::Sound.song_voices_description(name))
      expect(doc.description).not_to match(provenance_words)
      expect(doc.meta[:origin]).to include('library-additions-1')
      expect(doc.header[:tags]).to eq(s[:tags])
      expect(doc.params.keys).to eq(s[:knobs].keys)

      midi = -> { MB::Sound::Notes.new(midi_file) }
      direct = MB::Sound.with_seed(0) { MB::Sound.library_level(MB::Sound.song_voice(midi.(), name), name) }
      expected = render_buffers(direct, 40)
      expect(render_buffers(io.load(file, inputs: { midi: midi.() }), 40)).to eq(expected)
      expect(expected.flatten.compact.map { |b| b.abs.max }.max).to be > 0
    end
  end

  # The library packs' tables (every table after the song voices)
  MB::Sound::LIBRARY_PATCH_TABLES.drop(2).each do |table, builder, script, description, _|
    table.each do |name, s|
      it "loads the #{name} preset and plays it like #{File.basename(script)}'s #{name}, turned and saved again too" do
        file = MB::Sound.library_preset_file(io.library_presets_dir, name)
        doc = io.parse(file)
        expect(doc.inputs).to eq([:midi])
        expect(doc.kind).to eq(:synth)
        expect(doc.description).to eq(MB::Sound.public_send(description, name))
        expect(doc.description).not_to match(provenance_words)
        expect(doc.meta[:origin]).to match(/library-pack-1|house-organ-1/)
        expect(doc.header[:tags]).to eq(s[:tags])
        expect(doc.params.keys).to eq(s[:knobs].keys)

        midi = -> { MB::Sound::Notes.new(midi_file) }
        direct = MB::Sound.with_seed(0) { MB::Sound.library_level(MB::Sound.public_send(builder, midi.(), name), name) }
        expected = render_buffers(direct, 40)
        got = render_buffers(io.load(file, inputs: { midi: midi.() }), 40)
        if s[:prepare]
          # (a bounced source: the document keeps it as a 24-bit FLAC asset)
          join = ->(bufs) { Numo::SFloat.cast(SpecBuffers.join(bufs.flat_map { |b| b.compact })) }
          expect(rms_db(join.(got) - join.(expected)) - rms_db(join.(expected))).to be < -100
        else
          expect(got).to eq(expected)
        end
        expect(expected.flatten.compact.map { |b| b.abs.max }.max).to be > 0

        # A knob turned, saved, and loaded back plays the same
        knob = s[:knobs].keys.first
        turned = -> { MB::Sound.with_seed(0) { MB::Sound.preset(name, midi: midi.(), knob => s[:knobs][knob][1].end) } }
        again = tmp_path("#{name}_again#{io::EXTENSION}")
        again = MB::Sound.with_seed(0) { io.save(again, turned.()) } # (a sound with an asset saves as a bundle)
        expect(render_buffers(MB::Sound.with_seed(0) { io.load(again, inputs: { midi: midi.() }) }, 40)).to eq(render_buffers(turned.(), 40))
      end
    end
  end

  MB::Sound::LIBRARY_PRESET_EFFECTS.each do |name, (script, params, builder, options)|
    it "loads the #{name} effect and plays it like its method" do
      file = MB::Sound.library_preset_file(io.library_presets_dir, name)
      doc = io.parse(file)
      expect(doc.inputs).to eq([:input])
      expect(doc.params.keys).to eq(params.keys)
      expect(doc.description).not_to match(provenance_words)
      expect(doc.meta[:origin]).to start_with('From bin/synths/')
      expect(doc.meta[:origin]).to include({ 'song_voices.rb' => 'library-additions-1', 'house_organ.rb' => 'house-organ-1' }.fetch(File.basename(script), 'first made by'))

      mono = -> { 110.hz.saw.at(0.3) * MB::Sound.adsr(0.01, 0.2, 0, 0.1) }
      source = options&.dig(:channels) == 2 ? -> { mono.().pan(-0.3) } : mono
      direct = MB::Sound.with_seed(0) { builder.call(source.(), params.transform_values { |p| p[:value].constant }) }
      loaded = io.load(file, inputs: { input: source.() })
      expect_the_same(render_buffers(loaded, 40), render_buffers(direct, 40), file)
    end
  end

  MB::Sound::LIBRARY_PRESET_RACKS.each do |name, (script, method, _description)|
    it "loads the #{name} rack document and plays it like #{File.basename(script)}'s rack" do
      require File.expand_path("../../#{script}", __dir__)
      file = MB::Sound.library_preset_file(io.library_presets_dir, name)
      doc = io.parse(file)
      expect(doc).to be_rack
      expect(doc.description).to start_with("Rack :#{name}: ")
      expect(doc.description).not_to match(provenance_words)
      expect(doc.meta[:origin]).to start_with("From #{script}")

      session = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 1, sleep: false))
      begin
        MB::Sound::Session.with_context(session: session) do
          source = -> { 110.hz.saw.at(0.3) * MB::Sound.adsr(0.01, 0.2, 0, 0.1) }
          direct = source.().then(&MB::Sound.public_send(method, :"#{name}_direct"))
          rack = io.load(file)
          expect(rack).to be_a(MB::Sound::Rack)
          expect(render_buffers(source.().then(&rack), 40)).to eq(render_buffers(direct, 40))
        end
      ensure
        session.close
      end
    end
  end

  MB::Sound::LIBRARY_PRESET_SETS.each do |name, (script, setup, form, form_options, _description)|
    # (the longer flows in the slow tier, SLOW=1; night_bus stays in the everyday run)
    # (n109 waits on a library fix: a set built in the script draws its
    # tracks' seeds when a launch builds them (after play_form's own
    # next_seed), its document the seeds of the definition-time check build,
    # so every noise draw differs; N109's first 8 bars are rain and vinyl
    # alone, and their bars differ by up to 16% here, past the 8%.  The other
    # sets differ the same way, under quieter noise.  It also needs a stereo
    # session (its dub bus is a ping-pong): about 7 s in the slow tier.)
    it "loads the #{name} set document and plays its flow like #{File.basename(script)}", slow: name != :night_bus,
       skip: name == :n109 && 'n109: launch builds draw other seeds than its document (n109-1 report)' do
      require File.expand_path("../../#{script}", __dir__)
      file = MB::Sound.library_preset_file(io.library_presets_dir, name)
      expect(io.parse(file).kind).to eq(:set)
      expect(io.parse(file).description).not_to match(provenance_words)
      expect(io.parse(file).meta[:origin]).to start_with("From #{script}")

      bar = 0
      play = ->(&build) {
        s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
        begin
          MB::Sound.seed(3)
          f = MB::Sound::Session.with_context(session: s) { build.call(s) }
          MB::Sound::Session.with_context(session: s) { MB::Sound.play_form(f, warm_up: false) }
          bar = (s.transport.bar_length / s.transport.whole_notes_per_second * 48000).round
          out = SpecBuffers.join((0...(bar * 8 / 800)).map { s.process_buffer(800)[0].dup }) # (8 bars: tunnel_vision at 12 took 6.65 s on the runner, over the 6 s example budget)
          # (the knobs by name: a kit makes its voices' cells as it builds
          # them, and a set's track plays the clip it held when saved,
          # where the script's first scene builds fewer voices, so the
          # same knobs come in another order; K40)
          [s.arrangement.tracks.keys, s.arrangement.scenes.keys, s.knobs.keys.sort, out]
        ensure
          s.close
        end
      }
      tracks, scenes, knobs, direct = play.() { MB::Sound.public_send(setup); MB::Sound.public_send(form, **form_options) }
      ltracks, lscenes, lknobs, loaded = play.() { |s| io.load(file, session: s).form }
      expect([ltracks, lscenes, lknobs]).to eq([tracks, scenes, knobs])

      # The same music, bar by bar (noise and other drawn seeds differ)
      rms = ->(x) { (0...(x.length / bar)).map { |i| Math.sqrt((x[(i * bar)...((i + 1) * bar)]**2).mean) } }
      expect(rms.(loaded).zip(rms.(direct))).to all(satisfy { |a, b| (a - b).abs <= 0.08 * b + 1e-4 })
      expect(rms.(loaded).max).to be > 0.01
    end
  end

  # (fixes-21: one level for library instruments, the maintainer 2026-12-01)
  it 'ships instrument presets at the library level: -12 LUFS on their louder Bench phrase, or the true peak at +6 dBTP',
     render_budget: { seconds: 60, reason: 'a preset on its two Bench phrases, as the library level is measured' } do
    # (one preset, the persona's "20 dB" pair's quieter one: the file is near
    # its time budget; struck_spec, boom_spec, and genre_spec measure the
    # other families)
    %i[jungle_pad].each do |name|
      key, lufs, peak, trim = MB::Sound.library_level_of(name)
      expect(trim.abs).to be <= 0.25, "#{name} on #{key}: #{lufs.round(2)} LUFS, #{peak.round(2)} dBTP"
    end
    expect(MB::Sound::LIBRARY_LEVELS.keys - MB::Sound::LIBRARY_PRESET_PATCHES.keys - MB::Sound::LIBRARY_PRESET_VOICES -
           MB::Sound::LIBRARY_PATCH_TABLES.flat_map { |table, *| table.keys }).to eq([])
  end

  it 'loads presets by name with `preset`, taking params' do
    g = MB::Sound.preset(:dnb_reese, midi: MB::Sound::Notes.new(midi_file), cutoff: 600)
    expect(io.document_of(g)[:cutoff]).to eq(600)
    expect(render_buffers(g, 10).flatten.compact.map { |b| b.abs.max }.max).to be > 0
  end

  it 'finds the presets up to date (a real run of the script)' do
    # (one of each table, wobble_bass for their knobs' options)
    text = `bin/save_presets.rb --check ambient_tape wobble_bass dawn_pad garage_bass tongue_drum chip_lead 2>&1`
    expect($?).to be_success, text
    expect(text).to include('6 presets up to date')
  end
end

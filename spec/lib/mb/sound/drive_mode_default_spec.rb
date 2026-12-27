# The drive of lp4 and the diode sits after the filter by default (the
# maintainer, 2026-12-22, turning drive on lp4: "I think I want the positive
# drive arrangement for both diode and lp4 (the output instead of input)");
# what was saved while it sat before the filter keeps its sound: graph and
# set documents before format 46, library files before format 7, and takes
# that don't say.
RSpec.describe('the default drive mode of lp4 and diode', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:fp) { MB::Sound::Filter::FourPole }
  let(:sessions) { [] }
  let(:clip) { MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop }

  after { sessions.each(&:close) }

  def session
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      channels: 2, buffer_size: 800, realtime: false, raise_errors: true
    ).tap { |s| sessions << s }
  end

  # The drive modes of the four-pole filters the block builds.
  def modes
    seen = []
    allow(fp).to receive(:new).and_wrap_original { |m, **o| m.call(**o).tap { |f| seen << f.drive_mode } }
    yield
    seen
  end

  def play(s, buffers: 8)
    out = Array.new(buffers) { s.process_buffer.map { |c| Numo::SFloat.cast(c).dup } }
    Numo::SFloat.hstack(out.map(&:first))
  end

  it 'is :output, and :input prints when chosen' do
    node = 220.hz.saw.lp4(900, drive: 4)
    expect(node.kernel_filter.drive_mode).to eq(:output)
    expect(node.to_ruby).to eq('220.hz.saw.lp4(900, drive: 4)')
    expect(node.to_s).not_to include('output')
    expect(220.hz.saw.diode(900, drive: 4).kernel_filter.drive_mode).to eq(:output)
    expect(220.hz.saw.filter(:lowpass, cutoff: 900, slope: 24).kernel_filter.drive_mode).to eq(:output)

    before = 220.hz.saw.lp4(900, drive: 4, drive_mode: :input)
    expect(before.to_ruby).to eq('220.hz.saw.lp4(900, drive: 4, drive_mode: :input)')
    expect(before.to_s).to include('drive 4.0 input')
  end

  it 'takes with_drive_mode and the Session\'s, and rejects unknown modes' do
    fp.with_drive_mode(:input) do
      expect(220.hz.saw.lp4(900).kernel_filter.drive_mode).to eq(:input)
      expect(220.hz.saw.lp4(900).to_ruby).to eq('220.hz.saw.lp4(900, drive_mode: :input)')
      expect(220.hz.saw.lp4(900, drive_mode: :output).kernel_filter.drive_mode).to eq(:output)
    end
    expect(220.hz.saw.lp4(900).kernel_filter.drive_mode).to eq(:output)

    s = session
    s.drive_mode = :input
    MB::Sound::Session.with_context(session: s) { expect(220.hz.saw.lp4(900).kernel_filter.drive_mode).to eq(:input) }
    expect { s.drive_mode = :tape }.to raise_error(ArgumentError, /drive mode/)
    expect { fp.with_drive_mode(:tape) { 1 } }.to raise_error(ArgumentError, /drive mode/)
  end

  describe 'graph documents' do
    it 'loads a driven filter of a format 37 document before the filter, and saves it so' do
      ['lp4(900, drive: 4)', 'diode(900, drive: 4)', 'four_pole(900, drive: 0.5.hz.lfo.at(0..4))', 'lp4(900, self_oscillate: true)'].each do |call|
        old = io.load("graph 37\n\n220.hz.saw.#{call}")
        expect(old.kernel_filter.drive_mode).to eq(:input), call
        text = io.dump(old)
        expect(text).to match(/^graph #{io::FORMAT},/).and include('drive_mode: :input)')
        expect(io.load(text).kernel_filter.drive_mode).to eq(:input), call
        expect(io.load("graph #{io::FORMATS.key(:drive_after_filter)}\n\n220.hz.saw.#{call}").kernel_filter.drive_mode).to eq(:output), call
      end
    end

    it 'leaves an old document\'s filter without a drive, or with its own mode, as written' do
      expect(io.load("graph 37\n\n220.hz.saw.lp4(900)").to_ruby).to eq('220.hz.saw.lp4(900)')
      expect(io.load("graph 37\n\n220.hz.saw.lp4(900, drive: 2, drive_mode: :feedback)").kernel_filter.drive_mode).to eq(:feedback)
    end
  end

  describe 'set documents' do
    def set(format, track, knob: nil)
      "graph #{format}, name: \"s\", kind: :set\n#{knob}\nbpm 120\nline = seq(C3, E3, key: :c).n8.loop\n#{track}\nscene :a, lead: line\n"
    end

    def launched(text)
      s = session
      sound = nil
      seen = modes {
        MB::Sound::Session.with_context(session: s) do
          io.load(text, session: s)
          MB::Sound.go(:a, at: :now)
        end
        sound = play(s)
      }
      [seen.uniq, sound, s]
    end

    it 'keeps a patch\'s drive before the filter in an old set, also saved again' do
      track = "track(:lead) { |clip| clip.synth(voices: 1) { |v| v.hz.saw.lp4(900, drive: 6) * v.amp_env } }"
      seen, old, s = launched(set(37, track))
      expect(seen).to eq([:input])
      text = io.dump(s.arrangement, name: 's')
      expect(text).to include('drive_mode: :input')
      seen, again = launched(text).first(2)
      expect(seen).to eq([:input])
      expect(again).to eq(old)

      seen, now = launched(set(io::FORMAT, track)).first(2)
      expect(seen).to eq([:output])
      expect((now - old).abs.max).to be > 0.01
    end

    it 'keeps a drive a knob line of an old set turned, in a patch without one' do
      track = "track(:lead) { |clip| clip.synth(voices: 1) { |v| v.hz.saw.lp4(900) * v.amp_env } }"
      knob = 'knob :"lead/lp4/drive", (0.0..16.0).at(6.0)'
      seen, old, s = launched(set(37, track, knob: knob))
      expect(seen).to eq([:input])
      text = io.dump(s.arrangement, name: 's')
      expect(text).to include('lp4(900, drive_mode: :input')
      expect(launched(text)[1]).to eq(old)
    end

    it 'keeps a drive turned after the old set loaded, saved and loaded again' do
      ['lp4(900)', 'diode(900)', 'stereo.lp4(900)'].each do |call|
        track = "track(:lead) { |clip| clip.synth(voices: 1) { |v| v.hz.saw.#{call} * v.amp_env } }"
        _, _, s = launched(set(37, track))
        drive = s.container?(:lead).knobs.map(&:name).grep(%r{/drive\z}).first
        MB::Sound::Session.with_context(session: s) { MB::Sound.turn(drive, 6, smooth: 0) }
        play(s)
        text = io.dump(s.arrangement, name: 's')
        expect(text).to include("#{call.chop}, drive_mode: :input").and match(%r{knob #{Regexp.escape(drive.inspect)}.*6})
        expect(launched(text).first).to eq([:input]), call
      end
    end

    # Levels in dB of the first second of each sound of an old set, six
    # parts, [the sound, its slope (the brighter the higher)], recorded from
    # master-ai 90c57a108 (format 37), before the drive moved, acid's
    # resonance opened with the note, and the wave voices were tuned again:
    # every track line (and the knob line with it) plays them for good.
    def self.old_levels = {
      ['L.inst.acid', nil] =>
        [[-13.16, -45.29], [-12.3, -44.9], [-11.8, -45.22], [-26.39, -63.26], [-15.32, -44.28], [-13.19, -43.88]],
      ['L.inst.acid', 'knob :"lead/diode/resonance", (0.0..1.0).at(0.85), written: 0.6'] =>
        [[-13.34, -42.86], [-12.4, -42.28], [-11.88, -42.44], [-26.49, -61.42], [-15.51, -41.96], [-13.32, -41.21]],
      ['L.inst.square_bass', nil] =>
        [[-9.45, -42.6], [-7.81, -40.93], [-8.57, -45.3], [-15.0, -54.28], [-12.25, -41.28], [-9.61, -45.34]],
      ['L.inst.square_bass', 'knob :"lead/lp4/drive", (0.0..16.0).at(6.0), written: 2.5'] =>
        [[-6.97, -43.69], [-6.28, -41.94], [-7.89, -46.21], [-17.29, -56.62], [-9.63, -42.42], [-9.32, -46.5]],
      ['L.inst.square_bass.with(reso: 0.3, lp4: { drive: 5.0 })', nil] =>
        [[-7.12, -43.77], [-6.36, -42.01], [-7.87, -46.2], [-17.07, -56.39], [-9.81, -42.49], [-9.29, -46.47]],
      ['L.inst.organ_reso', nil] =>
        [[-17.64, -46.71], [-15.38, -43.96], [-15.52, -44.57], [-19.19, -48.91], [-20.45, -45.26], [-17.13, -44.41]],
      ['L.inst.digibrass', nil] =>
        [[-18.37, -43.65], [-16.56, -41.17], [-16.69, -40.54], [-18.5, -41.92], [-19.42, -42.87], [-18.9, -40.74]],
    }

    def second(text)
      s = session
      MB::Sound::Session.with_context(session: s) { io.load(text, session: s); MB::Sound.go(:a, at: :now) }
      out = Numo::DFloat.cast(play(s, buffers: 60))
      rms = ->(x) { (10 * Math.log10((x**2).mean)).round(2) }
      [Array.new(6) { |i| x = out[(i * 8000)...((i + 1) * 8000)]; [rms.(x), rms.(x[1..] - x[0..-2])] }, s, out]
    end

    old_levels.each do |(sound, knob), levels|
      it "plays #{sound}#{" with #{knob[/:"([^"]+)/, 1]} turned" if knob} of an older set as it was, also saved again; a new one plays the new tuning" do
        text = ->(format) { "graph #{format}, name: \"s\", kind: :set\n#{knob}\nbpm 120\nline = seq(C2, !E2, R, G2, key: :c).n8.legato(1).loop\ntrack :lead, #{sound}\nscene :a, lead: line\n" }
        near = ->(got) { got.flatten.zip(levels.flatten).map { |a, b| (a - b).abs }.max }
        [37, 44].each do |format| # (trunk's when the drive moved, and the last before it)
          got, s = second(text.(format))
          expect(near.(got)).to be < 0.05, "format #{format}: #{got}"
          again = io.dump(s.arrangement, name: 's')
          expect(again).to match(/^track :lead, lead, L\.inst.*drive_mode: :input/)
          expect(near.(second(again).first)).to be < 0.05, "format #{format}, saved again: #{again}"
        end
        expect(near.(second(text.(io::FORMAT)).first)).to be > 0.3
      end
    end

    it 'keeps a library sound without a tuning of its own, of every older format, also saved again' do
      drive = 'knob :"lead/filter/drive", (0.0..16.0).at(6.0)'
      old = nil
      # (each number a branch gave)
      [37, 38, 39, 41, 42, 44].each do |format|
        seen, out, s = launched(set(format, 'track :lead, L.inst.init', knob: drive))
        expect(seen).to eq([:input]), "format #{format}"
        expect(out).to eq(old ||= out)
        text = io.dump(s.arrangement, name: 's')
        expect(text).to include("track :lead, lead, L.inst.init.with(filter: { drive: 0.0, drive_mode: :input })\n")
        expect(launched(text)[1]).to eq(old), "format #{format}, saved again"
      end
      expect((launched(set(io::FORMAT, 'track :lead, L.inst.init', knob: drive))[1] - old).abs.max).to be > 0.01
    end

    it 'gives a track\'s line typed on an old set the new tuning' do
      s = second(set(37, 'track :lead, L.inst.square_bass'))[1]
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, MB::Sound::L.inst.square_bass)
        play(s, buffers: 60)
        expect([s.knobs[:"lead/resonance"], s.knobs[:"lead/lp4/drive"]].map(&:value)).to eq([0.26, 1.25])
        MB::Sound.undo
        play(s)
        expect([s.knobs[:"lead/resonance"], s.knobs[:"lead/lp4/drive"]].map(&:value)).to eq([0.481, 2.5])
      end
    end

    # (the switch in the `with` of these four means the whole old or new
    # tuning, so `update!` of the switch alone leaves it a knob line)
    { [MB::Sound::GraphIO::FORMAT, :input] => 'a new set', [37, :output] => 'an older set' }.each do |(format, mode), what|
      %w[square_bass organ_reso digibrass acid].each do |sound|
        it "keeps the sound of #{what}'s #{sound} turned to #{mode.inspect}, updated, saved, and loaded twice", slow: %w[organ_reso digibrass].include?(sound) do
          switch = sound == 'acid' ? :"lead/diode/drive_mode" : :"lead/lp4/drive_mode"
          drive = sound == 'acid' ? :"lead/drive" : :"lead/lp4/drive"
          _, _, s = launched(set(format, "track :lead, L.inst.#{sound}"))
          run = ->(&b) { MB::Sound::Session.with_context(session: s, &b).tap { play(s, buffers: 60) } }
          now = ->(x = s) { x.knobs[switch].spec.choice(x.knobs[switch].value) }
          numbers = ->(x) { x.container?(:lead).knobs.to_h { |k| [k.name, k.value] } }
          was = format == io::FORMAT ? :output : :input
          expect(now.()).to eq(was)

          run.() { MB::Sound.turn(switch, mode) }
          before = numbers.(s)
          turned = second(io.dump(s.arrangement, name: 's')).last
          line = run.() { MB::Sound.update!(:lead) }
          expect(line).to include('nothing written').and include("#{switch.inspect} stays an edit, kept as a knob line")

          text = io.dump(s.arrangement, name: 's')
          2.times do
            expect(text).to match(/^knob #{switch.inspect}, #{mode.inspect}.*written: #{was.inspect}/)
            _, loaded, got = second(text)
            expect((got - turned).abs.max).to be < 1e-6
            expect(now.(loaded)).to eq(mode)
            expect(numbers.(loaded)).to eq(before)
            text = io.dump(loaded.arrangement, name: 's')
          end

          # (what else he turned is written in, and undo, COMPARE, and REVERT
          # work as for any edit)
          run.() { MB::Sound.turn(drive, 3) }
          expect(run.() { MB::Sound.update!(:lead) }).to include('1 parameter written').and include("#{switch.inspect} stays an edit")
          text = io.dump(s.arrangement, name: 's')
          expect(text).to match(/^track .*drive: 3\.0.*drive_mode: #{was.inspect}/)
          loaded = second(text)[1]
          expect(numbers.(loaded)).to eq(numbers.(s))
          2.times { |i| run.() { MB::Sound.compare(:lead) }; expect([now.(), s.knobs[drive].value]).to eq([i == 0 ? was : mode, 3]) }
          run.() { MB::Sound.undo }
          expect([now.(), s.knobs[drive].cell.defined]).to eq([mode, before[drive]])
          run.() { MB::Sound.revert(:lead) }
          expect(numbers.(s)).to eq(before.merge(switch => s.knobs[switch].cell.defined))
          expect(now.()).to eq(was)
        end
      end
    end

    describe 'saved to the library' do
      let(:lib) { MB::Sound::Library }

      around do |ex|
        old = ENV.to_h.slice('MB_SOUND_USER_PRESETS', 'MB_SOUND_PRESETS')
        ENV.delete('MB_SOUND_PRESETS')
        ENV['MB_SOUND_USER_PRESETS'] = File.dirname(tmp_path('user/x'))
        lib.reload!
        ex.run
      ensure
        %w[MB_SOUND_USER_PRESETS MB_SOUND_PRESETS].each { |k| ENV[k] = old[k] }
        lib.reload!
      end

      def track(sound) = "track :lead, L.inst.#{sound}"

      def far(a, b) = (a - b).abs.max

      %w[square_bass organ_reso digibrass].each do |sound|
        it "saves an older set's #{sound} as it sounds, played in a new set and in the older one", slow: sound != 'square_bass' do
          _, s, old = second(set(37, track(sound)))
          MB::Sound::Session.with_context(session: s) do
            expect { MB::Sound.save(:kept_sound, :lead) }.to output(/Saved kept_sound/).to_stdout
            play(s, buffers: 60)
          end
          expect(far(second(set(io::FORMAT, track('kept_sound'))).last, old)).to be < 1e-6
          # (the set, whose track plays the saved one now)
          text = io.dump(s.arrangement, name: 's')
          expect(text).to match(/^track :lead, lead, .*kept_sound/)
          expect(far(second(text).last, old)).to be < 1e-6

          # (saved with its own name, which stands before the shipped one)
          _, s = second(set(37, track(sound)))
          MB::Sound::Session.with_context(session: s) { expect { MB::Sound.save(sound.to_sym, :lead) }.to output(/Saved/).to_stdout }
          [37, io::FORMAT].each { |format| expect(far(second(set(format, track(sound))).last, old)).to be < 1e-6, "format #{format}" }
        end

        it "saves a new set's #{sound} in its new tuning, and with a copy on a shelf each set plays its own", slow: sound != 'square_bass' do
          texts = [set(37, track(sound)), set(io::FORMAT, track(sound))]
          _, s, old = second(texts[0])
          texts << io.dump(s.arrangement, name: 's')
          _, s, new = second(texts[1])
          expect(far(old, new)).to be > 0.01
          expect { MB::Sound.promote(sound.to_sym) }.to output(/Promoted/).to_stdout
          expect(lib.index.entries(family: :preset).find { |e| e.name == sound.to_sym }.shelf.name).to eq(:user)
          texts.zip([old, new, old]).each { |text, was| expect(far(second(text).last, was)).to be < 1e-6, text }
          MB::Sound::Session.with_context(session: s) { expect { MB::Sound.save(:kept_sound, :lead) }.to output(/Saved/).to_stdout }
          expect(far(second(set(io::FORMAT, track('kept_sound'))).last, new)).to be < 1e-6
        end
      end

      # (it plays a patch method, with no document to write)
      it 'refuses acid, saying why, in an older set too' do
        _, s = second(set(37, track('acid')))
        MB::Sound::Session.with_context(session: s) { expect { MB::Sound.save(:kept_sound, :lead) }.to raise_error(ArgumentError, /Not saved: .*:acid, which has no graph document/) }
      end
    end

    # (`filter` takes no drive_mode:, so its switch's knob line says it)
    it 'keeps the mode of a filter made by type over two saves, a switch turned there too' do
      ['filter(:lp4, cutoff: 900, resonance: 0.6)', 'filter(:lowpass, cutoff: 900, slope: 24, quality: 4)'].each do |call|
        track = "track(:lead) { |clip| clip.synth(voices: 1) { |v| v.hz.saw.#{call} * v.amp_env } }"
        drive = 'knob :"lead/filter/drive", (0.0..16.0).at(6.0), written: 0.0'
        switch = 'knob :"lead/filter/drive_mode", :bias, range: [:input, :stages, :feedback, :output, :bias], written: :input'
        { [37, drive] => :input, [44, "#{drive}\n#{switch}"] => :bias }.each do |(format, knobs), mode|
          text = set(format, track, knob: knobs)
          outs = Array.new(3) {
            _, out, s = launched(text)
            text = io.dump(s.arrangement, name: 's')
            expect(s.knobs[:"lead/filter/drive_mode"].spec.choice(s.knobs[:"lead/filter/drive_mode"].value)).to eq(mode), "#{call} #{format}"
            out
          }
          expect(outs.map { |o| (o - outs[0]).abs.max }.max).to be < 1e-6, "#{call} #{format}"
        end
      end
    end

    # (a stereo or unison input has a filter for each channel, all of one call)
    it 'keeps the mode of a filter made by type on one channel, two, and a unison over three saves' do
      filters = ['filter(:lp4, cutoff: 900, resonance: 0.6)', 'filter(:lowpass, cutoff: 900, slope: 24, quality: 4)']
      inputs = { 'v.hz.saw' => 'filter', 'stereo(v.hz.saw, v.hz.square)' => 'lp4', 'v.hz.saw.stereo' => 'lp4', 'v.hz.saw.unison(3, detune: 0.2, spread: 0.8)' => 'lp4' }
      saved = ->(text) {
        s = session
        MB::Sound::Session.with_context(session: s) { io.load(text, session: s); MB::Sound.go(:a, at: :now) }
        sound = Array.new(8) { s.process_buffer.map { |c| Numo::SFloat.cast(c).dup } }.flatten.then { |l| Numo::SFloat.hstack(l) }
        [sound, io.dump(s.arrangement, name: 's')]
      }
      inputs.to_a.product(filters).each do |(input, word), call|
        track = "track(:lead) { |clip| clip.synth(voices: 1, seed: 5) { |v| #{input}.#{call} * v.amp_env } }"
        text = set(37, track, knob: "knob :\"lead/#{word}/drive\", (0.0..16.0).at(6.0)")
        outs = Array.new(4) { saved.(text).then { |sound, t| text = t; sound } }
        expect(outs[0].abs.max).to be > 0.01
        expect(outs.map { |o| (o - outs[0]).abs.max }).to all(be < 1e-6), "#{input}.#{call}"
        expect(text).to match(/^knob .*drive_mode", :input/)
        expect((saved.(text.gsub(/^knob .*drive_mode".*\n/, ''))[0] - outs[0]).abs.max).to be > 0.01 # (the mode is heard)
      end
    end

    it 'keeps the drive of a library sound on an old set\'s track before the filter' do
      knob = 'knob :"lead/filter/drive", (0.0..16.0).at(6.0)'
      seen, old, s = launched(set(37, 'track :lead, L.inst.init', knob: knob))
      expect(seen).to eq([:input])
      expect(launched(set(io::FORMAT, 'track :lead, L.inst.init', knob: knob)).first).to eq([:output])
      expect(old.abs.max).to be > 0.01

      # (playing what a save just wrote keeps it: Library::TrackSound)
      MB::Sound::Session.with_context(session: s) { s.container?(:lead).same_sound { MB::Sound.track(:lead, MB::Sound::L.inst.init) } }
      expect(s.container?(:lead).drive_mode).to eq(:input)

      # (a new sound on that track is new, and undo brings the old one back
      # as it was)
      MB::Sound::Session.with_context(session: s) do
        expect(modes { MB::Sound.track(:lead, MB::Sound::L.inst.init); play(s, buffers: 60) }.uniq).to eq([:output])
        expect { MB::Sound.track(:lead) { |_c| raise 'no' } }.to raise_error(/nothing was changed/)
        expect(s.container?(:lead).drive_mode).to be_nil
        MB::Sound.undo
        play(s)
        expect(s.container?(:lead).drive_mode).to eq(:input)
        expect { MB::Sound.track(:lead) { |_c| raise 'no' } }.to raise_error(/nothing was changed/)
        expect(s.container?(:lead).drive_mode).to eq(:input)
        # (refused after its build: a bus that isn't there)
        expect { MB::Sound.track(:lead, MB::Sound::L.inst.init, to: :nobus) }.to raise_error(ArgumentError, /nobus/)
        expect(s.container?(:lead).drive_mode).to eq(:input)
      end
    end
  end

  describe 'takes' do
    def replay(**opts)
      r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 1r, midi_one_based: true, **opts) { |rp|
        rp.line(0r, [0r], 'bg :x, 220.hz.saw.lp4(900, drive: 4)')
        rp.line(1/2r, [1/2r], 'bg :y, 330.hz.saw.diode(900, drive: 4, drive_mode: :feedback)')
      }
      modes { r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0) }
    end

    it 'replays a take that doesn\'t say with the drive before the filter, a newer one as it says' do
      expect(replay).to eq(%i[input feedback])
      expect(replay(drive_mode: :output)).to eq(%i[output feedback])
      expect(220.hz.saw.lp4(900).kernel_filter.drive_mode).to eq(:output)
    end

    it 'plays the library\'s sounds with the numbers they had, on a track and by themselves' do
      drives = ->(**opts) {
        r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 1r, midi_one_based: true, **opts) { |rp|
          rp.line(0r, [0r], 'track :a, L.inst.square_bass; bg :a, seq(C2, E2).n8.loop')
          rp.line(1/4r, [1/4r], 'bg :b, L.inst.square_bass.(seq(C2, E2).n8.loop)')
          rp.line(1/2r, [1/2r], 'bg :c, preset(:square_bass, midi: seq(C2, E2).n8.loop)')
          rp.line(3/4r, [3/4r], 'bg :d, L.inst.acid.(seq(C2, E2).n8.loop)')
        }
        seen = []
        allow(fp).to receive(:new).and_wrap_original { |m, **o| m.call(**o).tap { |f| seen << [f.mode == :diode ? :diode : :lp4, f.drive_mode, f.drive] } }
        r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0)
        seen.uniq.sort_by(&:to_s)
      }
      expect(drives.()).to eq([[:diode, :input, 1.5], [:lp4, :input, 2.5]])
      expect(drives.(drive_mode: :output)).to eq([[:diode, :output, 1.5], [:lp4, :output, 1.25]])
    end

    it 'plays touching notes as one long one, at acid\'s level then, in a take that doesn\'t say they strike' do
      heard = ->(line, **opts) {
        r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: nil, fade_out: nil, rng: nil, ends: 2r, midi_one_based: true, drive_mode: :output, **opts) { |rp| rp.line(0r, [0r], line) }
        out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
        r.render(out, tail: 0)
        x = Numo::DFloat.cast(out.captured[0])
        Array.new(8) { |i| p = (x[(i * 24_000)...((i + 1) * 24_000)]**2).mean; 10 * Math.log10(p + 1e-12) }
      }
      clip = 'seq(C2, C2, E2, G2).n8.legato(1).loop'
      ["track :a, L.inst.acid; bg :a, #{clip}", "bg :a, L.inst.acid.(#{clip})"].each do |line|
        was, now = heard.(line), heard.(line, touching_strikes: true)
        expect(was[6]).to be < was[0] - 15
        expect(now[6]).to be > now[0] - 3
        expect(was[0] - now[0]).to be_between(-4, 1.2)
      end
      env = "bg :a, #{clip}.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.1, 0, 0.01).legato }"
      expect(heard.(env)[3]).to be < -100
      # (turned off and on again as it plays, by a knob that writes outside
      # the Session's context)
      turned = "track(:a, #{clip}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.1, 0, 0.01).legato } }; bg :a; " \
               "at_bar(1, beat: 3) { turn :'a/env/legato', false }; at_bar(2) { turn :'a/env/legato', true }"
      l = heard.(turned)
      expect(l[3]).to be > -40
      expect(l[6]).to be < -100
      expect(heard.(env, touching_strikes: true)[3]).to be > -40
    end

    it 'leaves the Session as it was after playing one' do
      s = session
      allow(MB::Sound::Session).to receive(:default).and_return(s)
      allow(MB::Sound).to receive(:rewind)
      allow(MB::Sound).to receive(:outro)
      allow(MB::Sound).to receive(:wait)
      during = nil
      allow(MB::Sound::Internal).to receive(:wait_audio) { during = s.drive_mode; s.process_buffer }
      r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 1/8r, midi_one_based: true)
      r.play
      expect(during).to eq(:input)
      expect([s.drive_mode, s.exact_lanes, s.old_strikes]).to eq([nil, nil, false])
    end

    it 'says where the drive sits in a new take' do
      expect(MB::Sound::Take.new.send(:start_state)).to include(drive_mode: :output, touching_strikes: true)
    end
  end

  describe 'library files' do
    let(:lines) { "instrument :driven do |midi|\n  midi.synth { |v| v.hz.saw.lp4(900, drive: 4) * v.amp_env }\nend\n" }

    def built(text)
      path = tmp_path('driven.rb')
      File.write(path, text)
      entry = MB::Sound::Library::FileLoader.load(path, shelf: nil).first
      MB::Sound::Session.with_context(session: session) { modes { entry.call(MB::Sound::Notes.new(clip)).sample(800) }.uniq }
    end

    it 'reads format 5 and 6 files with the drive before the filter' do
      [5, 6].each { |n| expect(built("library #{n}\n#{lines}")).to eq([:input]) }
      expect(built("library #{MB::Sound::Library::FORMAT}\n#{lines}")).to eq([:output])
    end

    it 'edits only after the last argument, whatever follows it, and in files with accents' do
      ['lp4(900, drive: 4)', "lp4(\n  900,\n  drive: 4\n)", "lp4(\n  900, # caf\u00e9\n  drive: 4, # cr\u00e8me\n)", 'lp4(900, drive: 4,)', 'diode 900, drive: 4'].each do |call|
        up = MB::Sound::Library::FileLoader.upgrade("library 5\n# caf\u00e9 cr\u00e8me\ninstrument :x do |midi|\n  midi.saw.#{call}\nend\n", 5)
        expect(Prism.parse(up)).to be_success, up
        expect(up).to include('drive: 4, drive_mode: :input').and include("caf\u00e9")
        expect(up.encoding).to eq(Encoding::UTF_8)
      end
    end

    it 'gives statements copied out of format 5 files drive_mode: :input' do
      up = MB::Sound::Library::FileLoader.upgrade("library 5\n#{lines}", 5)
      expect(up).to include('lp4(900, drive: 4, drive_mode: :input)').and start_with("library #{MB::Sound::Library::FORMAT}\n")
      plain = MB::Sound::Library::FileLoader.upgrade("library 5\n#{lines.sub(', drive: 4', '')}", 5)
      expect(plain).not_to include('drive_mode')
    end
  end
end

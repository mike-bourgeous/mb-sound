# The drive of lp4 and the diode sits after the filter by default (the
# maintainer, 2026-12-22, turning drive on lp4: "I think I want the positive
# drive arrangement for both diode and lp4 (the output instead of input)");
# what was made while it sat before the filter says so (`drive_mode: :input`),
# and the library's sounds tuned then play as they did where a set says it.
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

  it 'takes with_drive_mode, and rejects unknown modes' do
    fp.with_drive_mode(:input) do
      expect(220.hz.saw.lp4(900).kernel_filter.drive_mode).to eq(:input)
      expect(220.hz.saw.lp4(900).to_ruby).to eq('220.hz.saw.lp4(900, drive_mode: :input)')
      expect(220.hz.saw.lp4(900, drive_mode: :output).kernel_filter.drive_mode).to eq(:output)
    end
    expect(220.hz.saw.lp4(900).kernel_filter.drive_mode).to eq(:output)

    expect { fp.with_drive_mode(:tape) { 1 } }.to raise_error(ArgumentError, /drive mode/)
  end

  it 'is what a graph document says' do
    { 'lp4(900, drive: 4)' => :output, 'lp4(900, drive: 4, drive_mode: :input)' => :input, 'diode(900, drive: 2, drive_mode: :feedback)' => :feedback }.each do |call, mode|
      g = io.load("graph #{io::FORMAT}\n\n220.hz.saw.#{call}")
      expect(g.kernel_filter.drive_mode).to eq(mode)
      expect(io.dump(g)).to include(call)
    end
  end

  describe 'set documents' do
    # (each of these sounds as a set from before the drive moved says it)
    formerly = {
      'acid' => 'L.inst.acid.with(diode: { drive_mode: :input })',
      'square_bass' => 'L.inst.square_bass.with(reso: 0.481, lp4: { drive_mode: :input })',
      'organ_reso' => 'L.inst.organ_reso.with(reso: 0.5, lp4: { drive_mode: :input })',
      'digibrass' => 'L.inst.digibrass.with(lp4: { drive_mode: :input })',
    }.freeze
    let(:former_sounds) { formerly }

    def set(track, knob: nil)
      "graph #{io::FORMAT}, name: \"s\", kind: :set\n#{knob}\nbpm 120\nline = seq(C3, E3, key: :c).n8.loop\n#{track}\nscene :a, lead: line\n"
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

    it 'keeps a patch\'s drive before the filter where it says so, turned too, also saved again' do
      ['lp4(900, drive: 6, drive_mode: :input)', 'diode(900, drive: 2, drive_mode: :input)'].each do |call|
        track = "track(:lead) { |clip| clip.synth(voices: 1) { |v| v.hz.saw.#{call} * v.amp_env } }"
        seen, was, s = launched(set(track))
        expect(seen).to eq([:input])
        expect(launched(io.dump(s.arrangement, name: 's')).first(2)).to eq([[:input], was])
        seen, now = launched(set(track.sub(', drive_mode: :input', ''))).first(2)
        expect(seen).to eq([:output])
        expect((now - was).abs.max).to be > 0.01
      end
    end

    # Levels in dB of the first second of each sound of a set from then, six
    # parts, [the sound, its slope (the brighter the higher)], recorded from
    # master-ai 90c57a108 (format 37), before the drive moved, acid's
    # resonance opened with the note, and the wave voices were tuned again:
    # every track line (and the knob line with it) plays them for good.  (Its
    # notes joined, as they were then; acid's levels are today's, where a
    # joined note goes on, and a joined accent, the E2, doesn't cut the fall
    # under way: older files play by the rule there is.)
    def self.old_levels = {
      ['L.inst.acid', nil] =>
        [[-13.16, -45.29], [-12.15, -43.38], [-11.45, -40.35], [-25.85, -53.88], [-15.15, -42.87], [-13.11, -43.46]],
      ['L.inst.acid', 'knob :"lead/diode/resonance", (0.0..1.0).at(0.85), written: 0.6'] =>
        [[-13.34, -42.86], [-12.31, -41.24], [-11.63, -38.71], [-26.03, -52.6], [-15.34, -40.73], [-13.26, -40.84]],
      ['L.inst.square_bass', nil] =>
        [[-9.45, -42.6], [-7.81, -40.93], [-8.57, -45.3], [-15.0, -54.28], [-12.25, -41.28], [-9.61, -45.34]],
      ['L.inst.square_bass', 'knob :"lead/lp4/drive", (0.0..16.0).at(6.0), written: 2.5'] =>
        [[-6.97, -43.69], [-6.28, -41.94], [-7.89, -46.21], [-17.29, -56.62], [-9.63, -42.42], [-9.32, -46.5]],
      ['L.inst.square_bass.with(reso: 0.3, lp4: { drive: 5.0, drive_mode: :input })', nil] =>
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
      it "plays #{sound}#{" with #{knob[/:"([^"]+)/, 1]} turned" if knob} in its former tuning as it was, also saved again; plainly it plays the new one" do
        text = ->(said) { "graph #{io::FORMAT}, name: \"s\", kind: :set\n#{knob}\nbpm 120\nline = seq(C2, !E2, R, G2, key: :c).n8.legato(1).loop\ntrack :lead, #{said}\nscene :a, lead: line\n" }
        near = ->(got) { got.flatten.zip(levels.flatten).map { |a, b| (a - b).abs }.max }
        former = formerly.fetch(sound.delete_prefix('L.inst.'), sound)
        got, s = second(text.(former))
        expect(near.(got)).to be < 0.05, got.to_s
        again = io.dump(s.arrangement, name: 's')
        expect(again).to match(/^track :lead, lead, L\.inst.*drive_mode: :input/)
        expect(near.(second(again).first)).to be < 0.05, "saved again: #{again}"
        expect(near.(second(text.(sound.sub(', drive_mode: :input', ''))).first)).to be > 0.3
      end
    end

    # (the switch in the `with` of these four means the whole old or new
    # tuning, so `update!` of the switch alone leaves it a knob line)
    { input: 'a new', output: 'a former' }.each do |mode, what|
      %w[square_bass organ_reso digibrass acid].each do |sound|
        it "keeps the sound of #{what} #{sound} turned to #{mode.inspect}, updated, saved, and loaded twice", slow: %w[organ_reso digibrass].include?(sound) do
          switch = sound == 'acid' ? :"lead/diode/drive_mode" : :"lead/lp4/drive_mode"
          drive = sound == 'acid' ? :"lead/drive" : :"lead/lp4/drive"
          _, _, s = launched(set("track :lead, #{mode == :input ? "L.inst.#{sound}" : formerly[sound]}"))
          run = ->(&b) { MB::Sound::Session.with_context(session: s, &b).tap { play(s, buffers: 60) } }
          now = ->(x = s) { x.knobs[switch].spec.choice(x.knobs[switch].value) }
          numbers = ->(x) { x.container?(:lead).knobs.to_h { |k| [k.name, k.value] } }
          was = mode == :input ? :output : :input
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
      def former(sound) = "track :lead, #{former_sounds[sound]}"

      def far(a, b) = (a - b).abs.max

      %w[square_bass organ_reso digibrass].each do |sound|
        it "saves a former #{sound} as it sounds", slow: sound != 'square_bass' do
          _, s, old = second(set(former(sound)))
          MB::Sound::Session.with_context(session: s) do
            expect { MB::Sound.save(:kept_sound, :lead) }.to output(/Saved kept_sound/).to_stdout
            play(s, buffers: 60)
          end
          expect(far(second(set(track('kept_sound'))).last, old)).to be < 1e-6
          # (the set, whose track plays the saved one now)
          text = io.dump(s.arrangement, name: 's')
          expect(text).to match(/^track :lead, lead, .*kept_sound/)
          expect(far(second(text).last, old)).to be < 1e-6

          # (saved with its own name, which stands before the shipped one)
          _, s = second(set(former(sound)))
          MB::Sound::Session.with_context(session: s) { expect { MB::Sound.save(sound.to_sym, :lead) }.to output(/Saved/).to_stdout }
          expect(far(second(set(track(sound))).last, old)).to be < 1e-6
        end

        it "saves a new set's #{sound} in its new tuning, and with a copy on a shelf each set plays its own", slow: sound != 'square_bass' do
          texts = [set(former(sound)), set(track(sound))]
          _, s, old = second(texts[0])
          texts << io.dump(s.arrangement, name: 's')
          _, s, new = second(texts[1])
          expect(far(old, new)).to be > 0.01
          expect { MB::Sound.promote(sound.to_sym) }.to output(/Promoted/).to_stdout
          expect(lib.index.entries(family: :preset).find { |e| e.name == sound.to_sym }.shelf.name).to eq(:user)
          texts.zip([old, new, old]).each { |text, was| expect(far(second(text).last, was)).to be < 1e-6, text }
          MB::Sound::Session.with_context(session: s) { expect { MB::Sound.save(:kept_sound, :lead) }.to output(/Saved/).to_stdout }
          expect(far(second(set(track('kept_sound'))).last, new)).to be < 1e-6
        end
      end

      # (it plays a patch method, with no document to write)
      it 'refuses acid, saying why, in its former tuning too' do
        _, s = second(set(former('acid')))
        MB::Sound::Session.with_context(session: s) { expect { MB::Sound.save(:kept_sound, :lead) }.to raise_error(ArgumentError, /Not saved: .*:acid, which has no graph document/) }
      end
    end
  end

  it 'is what a take plays, whatever it says of itself (Take::Versions names its commit)' do
    [{}, { drive_mode: :input, reverb_makeup: false, echo_dry: 0 }].each do |opts|
      r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 1r, midi_one_based: true, **opts) { |rp|
        rp.line(0r, [0r], 'bg :x, 220.hz.saw.lp4(900, drive: 4)')
        rp.line(1/2r, [1/2r], 'bg :y, 330.hz.saw.diode(900, drive: 4, drive_mode: :feedback)')
      }
      expect(modes { r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0) }).to eq(%i[output feedback])
    end
    expect(MB::Sound::Take.new.send(:start_state).keys).not_to include(:drive_mode, :reverb_makeup, :echo_dry)
  end
end

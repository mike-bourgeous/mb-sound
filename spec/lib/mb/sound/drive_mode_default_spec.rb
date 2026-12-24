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

    # (each number a branch gave: a set saved by any of them had the drive
    # before the filter)
    it 'plays a library sound of an older format as it did, also saved again' do
      drive = 'knob :"lead/filter/drive", (0.0..16.0).at(6.0)'
      {
        ['L.inst.init', drive] => 'L.inst.init.with(filter: { drive: 0.0, drive_mode: :input })',
        ['L.inst.init.with(filter: { drive: 4.0 })', nil] => 'L.inst.init.with(filter: { drive: 4.0, drive_mode: :input })',
        ['L.inst.acid', nil] => 'L.inst.acid.with(diode: { drive_mode: :input })',
        ['L.inst.square_bass', nil] => ':square_bass', # (its code says :output)
      }.each do |(sound, knob), line|
        track = "track :lead, #{sound}"
        old = nil
        [37, 38, 39, 41, 42, 44].each do |format|
          next if format != 44 && sound != 'L.inst.init'
          seen, out, s = launched(set(format, track, knob: knob))
          expect(seen).to eq([line.include?(':input') ? :input : :output]), "#{sound} of format #{format}: #{seen}"
          expect(out).to eq(old ||= out)
          text = io.dump(s.arrangement, name: 's')
          expect(text).to include("track :lead, lead, #{line}\n")
          expect(launched(text)[1]).to eq(old), "#{sound} of format #{format}, saved again"
        end
        now = launched(set(io::FORMAT, track, knob: knob))[1]
        expect((now - old).abs.max).to(line.include?(':input') ? be > 0.01 : eq(0))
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
      expect([s.drive_mode, s.exact_lanes]).to eq([nil, nil])
    end

    it 'says where the drive sits in a new take' do
      expect(MB::Sound::Take.new.send(:start_state)).to include(drive_mode: :output)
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

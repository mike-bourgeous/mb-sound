# Saving a tuned fit patch (tuner-fixes-1; the maintainer's 2026-11-07
# take "I hope my tunings were saved when I pressed E": E reloaded the fit
# from its file and nothing wrote his knobs anywhere but the take).
# save_fit writes the track's knobs into the fit's file (bound numbers of
# the code becoming params), the track plays the saved version, tune
# starts from it afterwards instead of writing the fit's numbers over it,
# and a take keeps the save as the document it wrote.  Synthetic fits only.
RSpec.describe('MB::Sound::HandTune.save_fit', :aggregate_failures) do
  SV_CODE = 'synth(CLIP, voices: 1) { |v| v.hz.saw.lp4(1234.5, resonance: 0.25) * v.amp_env(0.01, 0.2, 0.5, 0.1) }'.freeze
  SV_PARAMS = 'cutoff: (100.0..8000.0).at(1234.5), resonance: (0.0..1.0).at(0.25)'.freeze
  SV_TUNE = "tune :lead, #{SV_CODE.inspect}, play: seq(A2).n4.loop, #{SV_PARAMS}".freeze

  let(:session) {
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                           buffer_size: 800, realtime: false, raise_errors: true)
  }

  before {
    @fits = ENV['MB_SOUND_FITS']
    ENV['MB_SOUND_FITS'] = File.join(File.dirname(tmp_path('x')), 'fits')
    allow(MB::Sound::UI::Design).to receive(:open) { |track, patch, *clip|
      MB::Sound.track(track, patch)
      MB::Sound.bg(track, clip.first || MB::Sound.seq(45).n4.loop)
      nil
    }
  }

  after {
    ENV['MB_SOUND_FITS'] = @fits
    session.close
    MB::Sound.rewind
  }

  def new_session
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                           buffer_size: 800, realtime: false, raise_errors: true)
  end

  def perform(lines, buffers:, s: session, take: MB::Sound::Take.new(session: s))
    b = MB::Sound::Take.console_binding
    MB::Sound.seed(5)
    out = []
    buffers.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: s) { take.line(code, b) } }
      out << s.process_buffer[0].dup
    end
    [SpecBuffers.join(out), take]
  end

  def knob(name) = session.knobs[name]&.value
  def fit_file = MB::Sound::FitPatch.path_of(:lead_fit)
  def param_of(text, name) = MB::Sound::GraphIO.parse(text).declarations[name].default

  it 'writes the edits while COMPARE is on, which stays on' do
    lines = { 0 => [SV_TUNE], 20 => ['turn :"lead/cutoff", 700'], 30 => ['compare :lead'], 40 => ['save_fit :lead'] }
    expect { perform(lines, buffers: 80) }.to output(/saved lead: 1 knob .*\(cutoff 1234\.5 -> 700\)/).to_stdout
    expect(param_of(File.read(fit_file), :cutoff)).to eq(700.0)
    expect(knob(:"lead/cutoff")).to eq(1234.5)
    expect(MB::Sound::HandTune.unsaved(session, :lead)).to eq({})
    expect(session.comparing?(:lead)).to be(true)
    session.compare_sound(:lead)
    2.times { session.process_buffer }
    expect(knob(:"lead/cutoff")).to eq(700.0)
  end

  it 'writes the knobs into the fit file, plays the saved version with the same sound, and tune starts from it again' do
    lines = { 0 => [SV_TUNE], 20 => ['turn :"lead/cutoff", 700'], 40 => ['save_fit :lead'] }
    expect { @live, @take = perform(lines, buffers: 80) }.to output(%r{saved lead: 1 knob into .*fits/lead_fit\.mbg\.rb \(cutoff 1234\.5 -> 700\)}).to_stdout
    text = File.read(fit_file)
    expect(param_of(text, :cutoff)).to eq(700.0)
    expect(param_of(text, :resonance)).to eq(0.25)
    expect(MB::Sound::FitPatch.tuned_at(text)).to match(/\A\d{4}-\d\d-\d\dT/)
    expect(File.read(MB::Sound::Reference.document_path(session, :lead))).to eq(text) # (the track plays the saved version)
    expect(knob(:"lead/cutoff")).to eq(700.0)
    expect(MB::Sound::HandTune.unsaved(session, :lead)).to eq({})

    # (the same sound as without the save: the rebuild carries the voice)
    other = new_session
    mine = ENV['MB_SOUND_FITS']
    begin
      ENV['MB_SOUND_FITS'] = File.join(File.dirname(tmp_path('y')), 'fits2')
      plain, = perform(lines.slice(0, 20), buffers: 80, s: other)
    ensure
      other.close
      MB::Sound.rewind
      ENV['MB_SOUND_FITS'] = mine
    end
    expect(plain.length).to eq(@live.length)
    d = (plain - @live).abs
    expect(d.max).to eq(0)

    # (nothing to save twice)
    expect { MB::Sound::Session.with_context(session: session) { MB::Sound.save_fit(:lead) } }.to output(/nothing to save/).to_stdout

    # (tune again from the code: the saved tuning, not the code's numbers)
    expect { perform({ 0 => [SV_TUNE] }, buffers: 2, take: @take) }.to output(/your tuning saved .* in lead_fit\.mbg\.rb plays/).to_stdout
    expect(knob(:"lead/cutoff")).to eq(700.0)
    expect(File.read(fit_file)).to eq(text)
    expect(@take.lines.last.code).to match(%r{\Atune :lead, ".*versions/lead_fit-\h{12}\.mbg\.rb", play: seq\(A2\)\.n4\.loop, as: :lead_fit\z})

    # (fresh: the fit's numbers again; the saved file stays a version)
    expect { perform({ 0 => ["#{SV_TUNE}, fresh: true"] }, buffers: 2, take: @take) }.to output(/fit patch lead_fit/).to_stdout
    expect(param_of(File.read(fit_file), :cutoff)).to eq(1234.5)
    expect(knob(:"lead/cutoff")).to eq(1234.5)
    expect(Dir[File.join(MB::Sound::FitPatch.dir, 'versions', 'lead_fit-*')].map { |f| File.read(f) }).to include(text)
  end

  it 'makes a turned bound number of the code a param where the code writes it', every_track: false do
    lines = { 0 => [SV_TUNE], 10 => ['bind :lead, amp_env: :decay'], 20 => ['turn :"lead/decay", 0.45'], 30 => ['save_fit :lead'] }
    expect { perform(lines, buffers: 40) }.to output(/new params from bound numbers: decay/).to_stdout
    text = File.read(fit_file)
    expect(param_of(text, :decay)).to eq(0.45)
    expect(MB::Sound::FitPatch.body_of(text)).to include('v.amp_env(0.01, decay, 0.5, 0.1)')
    expect(knob(:"lead/decay")).to eq(0.45)
    expect(MB::Sound::HandTune.unsaved(session, :lead)).to eq({})
  end

  it 'lists unsaved turns: tune again carries them and says so, fresh: names the line that puts them back' do
    expect { perform({ 0 => [SV_TUNE], 10 => ['turn :"lead/cutoff", 900', 'turn :"lead/resonance", 0.5'] }, buffers: 12) }.to output.to_stdout
    expect(MB::Sound::HandTune.unsaved(session, :lead)).to eq(cutoff: [1234.5, 900.0], resonance: [0.25, 0.5])
    expect { perform({ 0 => [SV_TUNE] }, buffers: 1) }.to output(/2 turned knobs of lead carried, not saved in the file yet \(S or save_fit :lead saves\)/).to_stdout
    expect(knob(:"lead/cutoff")).to eq(900.0)
    expect { perform({ 0 => ["#{SV_TUNE}, fresh: true"] }, buffers: 1) }.to output(
      /lead's turns that weren't saved are gone from the track \(turn :lead, cutoff: 900, resonance: 0\.5 puts them back\)/
    ).to_stdout
    expect(knob(:"lead/cutoff")).to eq(1234.5)
  end

  it 'keeps the save in the take as the document it wrote, which replays to the same samples without writing the file' do
    lines = { 0 => [SV_TUNE], 20 => ['turn :"lead/cutoff", 700'], 40 => ['save_fit :lead'], 60 => ['turn :"lead/resonance", 0.4'] }
    expect { @live, @take = perform(lines, buffers: 100) }.to output.to_stdout
    text = @take.to_ruby
    expect(text).to include('save_fit :lead, document: "# mb-sound graph document')
    t = @take.turns
    expect(t.structures.length).to eq(1)
    expect(t.values(:lead, :finish)).to eq(cutoff: 700.0, resonance: 0.4)
    saved = File.read(fit_file)

    File.write(fit_file, saved.sub('at(700.0)', 'at(800.0)')) # (edited since: the replay must not write it)
    path = tmp_path('take.rb')
    expect { @take.save(path) }.to output(/Saved/).to_stdout
    load path
    MB::Sound.seed(5)
    out = []
    expect {
      MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_sizes: [800], tail: 0) { |mix| out << mix[0].dup }
    }.to output(/replay: its version only/).to_stdout
    data = SpecBuffers.join(out)
    expect((data[0...@live.length] - @live).abs.max).to eq(0)
    expect(File.read(fit_file)).to include('at(800.0)')
  end

  # (the maintainer, 2026-11-08: "Does the save key preserve version
  # history? That would be ideal.")
  it 'keeps a readable history of saves, lists it newest first, and restores one as an undoable step' do
    lines = {
      0 => [SV_TUNE], 10 => ['turn :"lead/cutoff", 700'], 20 => ['save_fit :lead, note: "darker"'],
      30 => ['turn :"lead/cutoff", 2000', 'turn :"lead/resonance", 0.6'], 40 => ['save_fit :lead'],
    }
    expect { @live, @take = perform(lines, buffers: 50) }.to output(/save 1 of lead_fit.*\n.*\n?.*save 2 of lead_fit/m).to_stdout
    hist = File.read(MB::Sound::HandTune.history_path(:lead_fit))
    expect(hist.lines.length).to eq(3) # (a comment, two saves)
    expect(hist).to match(/^save 1, at: "\d{4}-\d\d-\d\dT[\d:]+Z", version: "versions\/lead_fit-\h{12}\.mbg\.rb", knobs: 1, note: "darker", take: "the take started .*, line 3"$/)
    expect(hist).to match(/^save 2, at: .*, knobs: 2, take: .*$/)
    MB::Sound::GraphIO.parse(hist) rescue nil # (plain Ruby lines)

    list = nil
    expect { MB::Sound::Session.with_context(session: session) { list = MB::Sound.fit_saves(:lead) } }.to output(/lead_fit: 2 saves, newest first.*\n\s+2  .*2 knobs .*\n\s+1  .*1 knob  darker/).to_stdout
    expect(list.map(&:number)).to eq([2, 1])
    expect(param_of(File.read(list.last.version), :cutoff)).to eq(700.0)

    # (restore save 1: the file, the patch, and the knobs; one undo step)
    # (it lands at the track's launch point, the next bar)
    expect { perform({ 0 => ['restore_fit :lead, 1'] }, buffers: 130, take: @take) }.to output(/saved lead: 2 knobs into .*\n.*save 3 of lead_fit/m).to_stdout
    expect(param_of(File.read(fit_file), :cutoff)).to eq(700.0)
    expect(knob(:"lead/cutoff")).to eq(700.0)
    expect(knob(:"lead/resonance")).to eq(0.25)
    expect(MB::Sound::HandTune.saves(:lead_fit).last.note).to start_with('restored save 1')
    expect(@take.lines.last.code).to start_with('save_fit :lead, document: "# mb-sound graph document').and end_with('note: "restored save 1"')
    perform({ 0 => ['undo'] }, buffers: 130, take: @take)
    expect(param_of(File.read(MB::Sound::Reference.document_path(session, :lead)), :cutoff)).to eq(2000.0)
  end

  # (fit-keep-1: a tuned fit whose file had a typo from an edit by hand, was
  # half written, or came from a newer mb-sound read as never tuned, and
  # tune wrote the code's numbers over it without a word)
  describe 'with a fit file that can\'t be read' do
    fits = MB::Sound::FitPatch
    newer = MB::Sound::GraphIO::FORMAT + 1
    breaks = {
      'a typo' => [->(t) { "#{t}\n(((" }, /line \d+: syntax error: /],
      'half of it' => [->(t) { t[0, t.rindex('(') + 1] }, /line \d+: syntax error: /],
      'a newer format' => [->(t) { t.sub(/^graph \d+/, "graph #{newer}") }, /line \d+: the document is format #{newer}, newer than this mb-sound reads/],
      # (old-forms-1: his tuned fits are of format 9, and tune read them as never tuned)
      'an older format' => [->(t) { t.sub(/^graph \d+/, 'graph 9') }, %r{line \d+: this is graph format 9, older .* bin/convert_saved\.rb --to DIR \S+ writes it in today's}],
    }

    # The error +line+ raises in session +s+ (nil: none), whatever it prints.
    def refused(line, s: session, take: MB::Sound::Take.new(session: s))
      error = nil
      expect {
        begin
          perform({ 0 => [line] }, buffers: 1, s: s, take: take)
        rescue MB::Sound::FitPatch::Error => e
          error = e.message
        end
      }.to output(/.*/m).to_stdout
      error
    end

    # Tunes and saves the fit (one save), and returns its file's text.
    def tuned
      expect { perform({ 0 => [SV_TUNE], 5 => ['turn :"lead/cutoff", 700'], 10 => ['save_fit :lead'] }, buffers: 20) }.to output(/saved lead/).to_stdout
      File.read(fit_file)
    end

    def versions = Dir[File.join(MB::Sound::FitPatch.dir, 'versions', '*')].map { |f| File.read(f) }

    # The samples of +take+ replayed, and what it printed.
    def replayed(take)
      path = tmp_path('take.rb')
      expect { take.save(path) }.to output(/Saved/).to_stdout
      load path
      MB::Sound.seed(5)
      out = []
      expect {
        MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_sizes: [800], tail: 0) { |mix| out << mix[0].dup }
      }.to output(/.*/m).to_stdout.and output(/.*/m).to_stderr
      SpecBuffers.join(out)
    end

    breaks.each do |what, (change, why)|
      it "stops every command that writes it, with #{what}, and plays on" do
        bad = change.(tuned)
        File.write(fit_file, bad)
        beside = Dir.children(fits.dir).sort
        said = /\A#{Regexp.escape(fit_file)} can't be read, so nothing was written: #{why}/

        other = new_session
        expect(refused(SV_TUNE, s: other)).to match(said).and match(/; #{what == 'an older format' ? 'convert' : 'mend'} it, .*as: :another_name.*fresh: true/)
        other.close
        ["turn :\"lead/cutoff\", 900\nsave_fit :lead", 'retune :lead', "retune :lead, #{SV_CODE.sub('CLIP', 'midi').inspect}", "retune :lead, document: #{bad.inspect}",
         'restore_fit :lead, 1', "fit_patch :lead_fit, #{SV_CODE.inspect}, #{SV_PARAMS}"].each do |line|
          expect(refused(line)).to match(said), line
          expect(File.read(fit_file)).to eq(bad), line
        end
        expect(Dir.children(fits.dir).sort).to eq(beside)
        expect(session.process_buffer[0].abs.max).to be > 0

        # (another sound under its name, and it as the source of one: the tuner's lines)
        copy = File.join(fits.dir, 'versions', 'lead_fit-0.mbg.rb')
        File.write(copy, bad)
        expect(refused("tune :lead, #{copy.inspect}, as: :lead_fit")).to match(said)
        expect(refused("tune :lead, #{copy.inspect}, as: :lead_fit, fresh: true")).to match(/lead_fit-0\.mbg\.rb isn't a graph document/)
        expect(refused('tune :lead, L.inst.house_bass, as: :lead_fit')).to be_nil # (no fit: nothing is written)
        expect(File.read(fit_file)).to eq(bad)
        File.delete(copy)

        expect(refused("#{SV_TUNE}, as: :other_fit")).to be_nil
        expect(File.read(fit_file)).to eq(bad)
        expect(refused("#{SV_TUNE}, fresh: true")).to be_nil
        expect(param_of(File.read(fit_file), :cutoff)).to eq(1234.5)
        expect(versions).to include(bad)
      end

      it "replays a take without writing it, with #{what}" do
        expect { @live, @take = perform({ 0 => [SV_TUNE], 20 => ['turn :"lead/cutoff", 700'] }, buffers: 40) }.to output(/fit patch lead_fit/).to_stdout
        bad = change.(File.read(fit_file))
        File.write(fit_file, bad)
        data = replayed(@take)
        expect((data[0...@live.length] - @live).abs.max).to eq(0)
        expect(File.read(fit_file)).to eq(bad)
      end
    end

    # (without the refusal in the take, its replay ran the line: up to 0.29
    # from what was played)
    {
      'tune' => SV_TUNE, 'fit_patch' => "track :lead, fit_patch(:lead_fit, #{SV_CODE.inspect}, #{SV_PARAMS})",
      'retune with code' => "retune :lead, #{SV_CODE.sub('CLIP', 'midi').sub('saw', 'square').inspect}", 'retune from the file' => 'retune :lead',
      'save_fit' => 'save_fit :lead', 'restore_fit' => 'restore_fit :lead, 1',
    }.each do |command, line|
      it "refuses #{command} in a take's replay where it was refused live, and the undo after it takes back the same turn" do
        good = nil
        steps = {
          0 => [SV_TUNE], 10 => ['turn :"lead/cutoff", 400'], 15 => ['save_fit :lead'], 18 => ['turn :"lead/cutoff", 2000', 'turn :"lead/resonance", 0.6'], 22 => ['save_fit :lead'],
          40 => ['turn :"lead/cutoff", 5000'], 50 => [line], 60 => ['undo'],
        }
        take = MB::Sound::Take.new(session: session)
        b = MB::Sound::Take.console_binding
        MB::Sound.seed(5)
        out = []
        errors = []
        expect {
          200.times do |i|
            File.write(fit_file, "#{good = File.read(fit_file)}(((") if i == 45
            steps.fetch(i, []).each do |code|
              MB::Sound::Session.with_context(session: session) { take.line(code, b) }
            rescue MB::Sound::FitPatch::Error => e
              errors << [i, e.message]
            end
            out << session.process_buffer[0].dup
          end
        }.to output(/saved lead/).to_stdout
        expect(errors.length).to eq(1)
        expect(errors[0]).to match([50, /can't be read, so nothing was written/])
        expect(knob(:"lead/cutoff")).to eq(2000.0)
        File.write(fit_file, good) # (mended since)
        live = SpecBuffers.join(out)
        data = replayed(take)
        expect((data[0...live.length] - live).abs.max).to eq(0)
        expect(File.read(fit_file)).to eq(good)
      end
    end

    it 'keeps edits by hand it writes over in versions/, and says where' do
      expect { perform({ 0 => [SV_TUNE] }, buffers: 1) }.to output(/fit patch lead_fit/).to_stdout
      edited = File.read(fit_file).sub('at(1234.5)', 'at(1300.0)')
      File.write(fit_file, edited)
      other = new_session
      expect { perform({ 0 => [SV_TUNE] }, buffers: 1, s: other) }.to output(%r{what lead_fit\.mbg\.rb held is in .*versions/lead_fit-\h{12}\.mbg\.rb}).to_stdout
      expect(versions).to include(edited)
      other.close

      edited = tuned.sub('at(700.0)', 'at(800.0)') # (its header says tuned:)
      File.write(fit_file, edited)
      expect { perform({ 0 => ['turn :"lead/cutoff", 900'], 5 => ['save_fit :lead'] }, buffers: 10) }.to output(/what lead_fit\.mbg\.rb held is in /).to_stdout
      expect(versions).to include(edited)
      expect(param_of(File.read(fit_file), :cutoff)).to eq(900.0)
    end

    it 'leaves an edited file where it is when retune\'s code doesn\'t play' do
      edited = "#{tuned}# mine\n"
      File.write(fit_file, edited)
      expect(refused('retune :lead, "synth(midi) { |v| v.hz.saw.no_such_thing(0.5) }"')).to include("doesn't load or play")
      expect(File.read(fit_file)).to eq(edited)
      expect(File.exist?("#{fit_file}.unloaded")).to be(false)
    end
  end
end

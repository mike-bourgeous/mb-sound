# Saving, printing, and writing in while COMPARE is on.  COMPARE turns the
# knobs to their definition; whatever read a knob then took that for the
# sound that was made: a cutoff turned to 600 saved as the instrument's 1200,
# and `update!`, REVERT of one knob, and `save :lead` dropped every other edit.
RSpec.describe('what COMPARE puts aside', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    @presets = tmp_path('compare_presets')
    FileUtils.mkdir_p(@presets)
    allow(MB::Sound::GraphIO).to receive(:presets_dir).and_return(@presets)
    MB::Sound::Library.reload!
  end

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
    RSpec::Mocks.space.proxy_for(MB::Sound::GraphIO).reset
    MB::Sound::Library.reload!
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    @sessions << s
    s
  end

  def run(ses, &b) = MB::Sound::Session.with_context(session: ses) { MB::Sound.instance_exec(&b) }

  def play(ses, n = 2) = Array.new(n) { ses.process_buffer[0].dup }

  cut = :"lead/cutoff"
  drive = :"lead/filter/drive"

  # Track :lead playing, with +edits+ made on it, and then compared.
  def compared(name = :lead, instrument: MB::Sound::L.inst.init, &edits)
    @s = session
    run(@s) { track :lead, seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop, instrument; bg :lead }
    play(@s)
    run(@s, &edits)
    play(@s)
    expect(@s.compare_sound(name)).to include('again returns')
    play(@s)
    @s
  end

  edits = -> { turn :"lead/cutoff", 600; turn :"lead/filter/drive", 3; wire :"lead/resonance", 3.hz.lfo, 0.1 }

  def text_of(ses) = run(ses) { MB::Sound::GraphIO.dump(ses.arrangement, name: 'saved') }.sub(/saved: "[^"]*"/, 'saved: "then"')
  def back(ses) = ses.compare_sound(:lead).tap { play(ses) }
  def values(ses, *names) = names.map { |n| ses.knob_named(n).latest_value.round(6) }

  def printed(ses, what)
    out = StringIO.new
    was = $stdout
    $stdout = out
    run(ses) { ruby what }
    out.string
  ensure
    $stdout = was
  end

  it 'is what a set saves and ruby prints, the same text as without COMPARE' do
    s = compared(&edits)
    expect(values(s, cut, drive)).to eq([1200, 0])
    texts = -> { [text_of(s), printed(s, :lead), printed(s, s.arrangement).sub(/saved: "[^"]*"/, '')] }
    while_compared = texts.()
    expect(values(s, cut, drive)).to eq([1200, 0])
    expect(s.comparing?(:lead)).to be(true)
    back(s)
    expect(while_compared).to eq(texts.())
    expect(while_compared[0]).to include('.at(600.0)', 'wire :"lead/resonance", 3.hz.lfo, 0.1')
    loaded = session
    MB::Sound::GraphIO.load(while_compared[0], session: loaded)
    expect(values(loaded, cut, drive)).to eq([600, 3])
  end

  it 'is what a designed track, a section, and a player print' do
    allow(MB::Sound).to receive(:live?).and_return(true)
    s = session
    run(s) {
      track(:lead, seq(MB::Sound::C3).n8.loop) { |m| m.hz.saw.lp4(param(:cutoff, (100.0..9000.0).at(900.0)), resonance: 0.2).named('filt') }
      bg :lead
      bg :wah, 110.hz.saw.lp4(800)
      turn :"lead/cutoff", 600
      turn :"lead/filt/resonance", 0.7
      turn :"wah/lp4/cutoff", 500
    }
    play(s)
    texts = -> { [printed(s, :lead), printed(s, :"lead/filt"), printed(s, :wah)] }
    plain = texts.()
    %i[lead wah].each { |n| s.compare_sound(n) }
    play(s)
    expect(texts.()).to eq(plain)
    expect(plain[0]).to include('600', '0.7')
  end

  it 'isn\'t heard: saving a set while comparing changes no sample, and COMPARE stays on' do
    renders = [false, true].map { |save|
      s = compared(&edits)
      if save
        text_of(s)
        printed(s, :lead)
        expect { run(s) { save! :compared_set, s.arrangement } }.to output(/Saved/).to_stdout
      end
      heard = play(s, 400)
      expect(s.comparing?(:lead)).to be(true)
      back(s)
      [heard, play(s, 100)].map { |b| SpecBuffers.join(b) }
    }
    expect(renders[0][0].abs.max).to be > 0.05
    expect((renders[0][0] - renders[1][0]).abs.max).to eq(0)
    expect((renders[0][1] - renders[1][1]).abs.max).to eq(0)
  end

  # (saving a track's sound gives the track the entry it wrote, from the next
  # bar: heard is what saving the track as defined sounds like)
  it 'isn\'t heard while comparing where save :lead gives the track its new entry' do
    renders = [edits, -> {}].map { |made|
      s = session
      run(s) { track :lead, seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop, MB::Sound::L.inst.init; bg :lead }
      play(s)
      run(s, &made)
      play(s)
      s.compare_sound(:lead)
      play(s, 40)
      expect { run(s) { save! :compared_lead, :lead } }.to output(/Saved compared_lead/).to_stdout
      heard = SpecBuffers.join(play(s, 500).last(400))
      if made.equal?(edits)
        expect(s.comparing?(:lead)).to be(true)
        back(s)
        expect(values(s, cut, drive)).to eq([600, 3])
        expect(s.knob_named(:"lead/resonance").cables.map(&:on?)).to eq([true])
      end
      heard
    }
    expect(renders[0].abs.max).to be > 0.05
    expect((renders[0] - renders[1]).abs.max).to eq(0)
  end

  it 'comes back at once when COMPARE ends in the bar of a save :lead, and goes again' do
    s = compared(&edits)
    play(s, 40)
    expect { run(s) { save! :compared_lead, :lead } }.to output(/Saved/).to_stdout
    play(s)
    # (the saved cutoff is the definition now)
    [[600, 3], [600, 0], [600, 3]].each do |now|
      s.compare_sound(:lead)
      play(s)
      expect(values(s, cut, drive)).to eq(now)
    end
    play(s, 800)
    expect(values(s, cut, drive)).to eq([600, 3])
  end

  it 'plays inner edits on after save :lead, as the save says, compared or not' do
    s = session
    run(s) { track :lead, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init; bg :lead; turn :"lead/filter/drive", 3 }
    play(s)
    expect { run(s) { save! :compared_lead, :lead } }.to output(/not in it: filter\/drive \(inner edits and live cables play on here\)/).to_stdout
    play(s, 800)
    expect(values(s, drive)).to eq([3])
  end

  it 'goes into the entry save :lead writes' do
    s = compared(&edits)
    out = nil
    expect { out = run(s) { save! :compared_lead, :lead } }.to output(/tuned: cutoff\).*not in it: resonance\/lfo, filter\/drive/).to_stdout
    expect(MB::Sound::GraphIO.parse(Pathname.new(out)).params[:cutoff][:value]).to eq(600)
  end

  it 'is what update! writes in; undo brings the old definition back under the edits' do
    s = compared(&edits)
    expect(run(s) { update! :lead }).to include('3 parameters written')
    play(s)
    expect(values(s, cut, drive)).to eq([600, 3])
    expect(s.knob_named(cut).cell.defined).to eq(600)
    expect(s.knob_named(:"lead/resonance").cables.map { |c| [c.on?, c.defined] }).to eq([[true, true]])
    expect(s.comparing?(:lead)).to be(false)
    run(s) { undo on: :now }
    play(s)
    expect(values(s, cut, drive)).to eq([600, 3])
    expect(s.knob_named(cut).cell.defined).to eq(1200)
  end

  it 'stays aside for the rest when one parameter is reverted or written in, and undo brings that one back' do
    s = compared(&edits)
    expect(run(s) { revert :"lead/filter/drive" }).to include('1 back to the definition')
    play(s)
    expect(values(s, cut, drive)).to eq([1200, 0])
    expect(s.comparing?(:lead)).to be(true)
    run(s) { undo on: :now }
    play(s)
    expect(values(s, cut, drive)).to eq([1200, 3])
    run(s) { redo! on: :now; update! :"lead/cutoff" }
    play(s)
    expect(values(s, cut, drive)).to eq([600, 0])
    expect(s.knob_named(:"lead/resonance").cables.map(&:on?)).to eq([false])
    back(s)
    expect(s.knob_named(:"lead/resonance").cables.map(&:on?)).to eq([true])
  end

  it 'gives way to a knob turned meanwhile, in the save and on the way back' do
    s = compared(&edits)
    run(s) { turn :"lead/cutoff", 700 }
    play(s)
    expect(text_of(s)).to include('.at(700.0)')
    back(s)
    expect(values(s, cut, drive)).to eq([700, 3])
  end

  it 'keeps a knob following an LFO following it' do
    s = compared { turn :"lead/cutoff", 1.hz.lfo.at(300..900) }
    expect(text_of(s)).to include('turn :"lead/cutoff", 1.hz.lfo.at(300..900)')
    expect(values(s, cut)).to eq([1200])
    back(s)
    expect(s.knob_named(cut).follow_source&.first).to be_a(MB::Sound::Tone)
    a = values(s, cut)
    play(s, 40)
    expect(values(s, cut)).not_to eq(a)
  end

  it 'is reverted while comparing where it follows an LFO' do
    s = compared { turn :"lead/cutoff", 1.hz.lfo.at(300..900) }
    expect(run(s) { revert :lead }).to include('1 back to the definition')
    play(s)
    expect([s.knob_named(cut).mode, *values(s, cut)]).to eq([:hold, 1200])
  end

  it 'is a kit\'s tune, which rebuilds its track at the bar' do
    s = session
    run(s) { track :lead, grid(kick: 'x...x...'), :tr909; bg :lead; turn :"lead/kick/tune", 70 }
    play(s, 800)
    was = s.knob_named(:"lead/kick/tune").latest_value
    s.compare_sound(:lead)
    [1, 800].each do |blocks|
      play(s, blocks)
      expect(text_of(s)).to match(/knob :"lead\/kick\/tune", .*\.at\(#{was}\)/)
    end
    run(s) { update! :lead }
    play(s, 800)
    expect([s.knob_named(:"lead/kick/tune").latest_value, s.knob_named(:"lead/kick/tune").cell.defined]).to eq([was, was])
  end

  it 'is said by the track\'s code typed again, as without COMPARE' do
    code = ->(n) { -> { track(:lead, seq(MB::Sound::C3).n8.loop) { |m| m.hz.saw.lp4(n).named('filt') } } }
    lines = [false, true].map { |on|
      s = session
      run(s, &code.(900))
      run(s) { bg :lead; turn :"lead/filt/cutoff", 600 }
      play(s)
      s.compare_sound(:lead) if on
      play(s)
      out = StringIO.new
      $stdout, was = out, $stdout
      begin
        run(s, &code.(950))
      ensure
        $stdout = was
      end
      play(s, 400)
      s.compare_sound(:lead) if s.comparing?(:lead)
      play(s)
      [out.string, values(s, :"lead/filt/cutoff")]
    }
    expect(lines[1]).to eq(lines[0])
    expect(lines[0][0]).to include('turn :"lead/filt/cutoff", 600')
  end

  it 'goes with the plain instrument given in the bar of a save :lead' do
    s = compared(&edits)
    expect { run(s) { save! :compared_lead, :lead } }.to output(/Saved/).to_stdout
    run(s) { track :lead, MB::Sound::L.inst.init }
    play(s, 800)
    expect(values(s, cut, drive)).to eq([1200, 0])
  end

  it 'goes with another instrument, its cables on, and undo brings the edits back' do
    s = compared { turn :"lead/cutoff", 600; turn :"lead/filter/drive", 3; wire :"lead/cutoff", 3.hz.lfo, 1.oct }
    run(s) { track :lead, MB::Sound::L.inst.acid }
    play(s, 800)
    expect(s.comparing?(:lead)).to be(false)
    expect(values(s, cut)).not_to eq([600])
    expect(s.knob_named(cut).cables).to eq([]) # (they are the first sound's)
    2.times do
      run(s) { undo on: :now }
      play(s, 800)
      expect(s.comparing?(:lead)).to be(false)
      expect(values(s, cut, drive)).to eq([600, 3])
      expect(s.knob_named(cut).cables.map(&:on?)).to eq([true])
      run(s) { redo! on: :now }
      play(s, 800)
    end
  end

  # (ended as the new one was given, its turn of a number read as the sound
  # builds went to the new sound by name: an error, or the edit lost)
  it 'comes back by undo of a new instrument for a number read as the sound builds' do
    [-> { track :lead, MB::Sound::L.inst.house_bass }, -> { track :lead, MB::Sound::L.inst.init.with(filter: { drive: 2 }) }].each do |swap|
      s = compared { turn :"lead/sync", 1 }
      play(s, 400)
      run(s, &swap)
      play(s, 400)
      expect(s.knob_named(:"lead/sync")&.latest_value.to_i).to eq(0)
      run(s) { undo on: :now }
      play(s, 400)
      expect(text_of(s)).to match(/^knob :"lead\/sync", .*\.at\(1\)/)
      back(s) if s.comparing?(:lead)
      play(s, 400)
      expect(values(s, :"lead/sync")).to eq([1])
    end
  end

  it 'leaves on a cable that the same instrument with other settings takes over' do
    s = compared { wire :"lead/cutoff", 3.hz.lfo, 1.oct }
    run(s) { track :lead, MB::Sound::L.inst.init.with(filter: { drive: 2 }) }
    play(s, 400)
    expect(s.knob_named(cut).cables.map { |c| [c.on?, c.muted?] }).to eq([[true, false]])
  end

  # (review: 'turned since' was told by the number alone)
  it 'is gone for a knob put at its definition meanwhile, by an undo, a turn, a scene, or a snapshot' do
    { undo: -> { undo on: :now }, turn: -> { turn :"lead/cutoff", 1200 }, scene: -> { go :up }, recall: -> { recall :clean } }.each do |how, line|
      s = session
      run(s) { track :lead, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init; bg :lead; scene :up, lead: :on, "lead/cutoff": 1200 }
      play(s)
      run(s) { snap :clean; turn :"lead/cutoff", 600 }
      play(s)
      s.compare_sound(:lead)
      play(s)
      run(s, &line)
      play(s, 800)
      expect(text_of(s)).not_to include('.at(600.0)'), how.to_s
      back(s)
      expect(values(s, cut)).to eq([1200]), how.to_s
    end
  end

  it 'is what undo of a turn made meanwhile goes back to, before COMPARE ends or after' do
    [false, true].each do |ended|
      s = compared { turn :"lead/cutoff", 600 }
      run(s) { turn :"lead/cutoff", 700 }
      play(s)
      s.compare_sound(:lead) if ended
      run(s) { undo on: :now }
      play(s)
      expect(text_of(s)).to include('.at(600.0)')
      back(s) if s.comparing?(:lead)
      expect(values(s, cut)).to eq([600])
    end
  end

  it 'comes back when a turn waiting for its bar is undone, and plays until that turn lands' do
    s = compared { turn :"lead/cutoff", 600 }
    run(s) { turn :"lead/cutoff", 700, in: 1.bar }
    expect(text_of(s)).to match(/cutoff", .*\.at\(700\)/)
    run(s) { undo on: :now }
    expect(text_of(s)).to include('.at(600.0)')
    run(s) { turn :"lead/cutoff", 800, in: 1.bar }
    back(s)
    expect(values(s, cut)).to eq([600])
    play(s, 800)
    expect(values(s, cut)).to eq([800])
  end

  # (a waiting change hid the edit, and the save had the definition)
  it 'is saved while an undo or a scene waits for its bar, as without COMPARE' do
    up = -> { scene :up, lead: :on, "lead/cutoff": 500 }
    cases = { undo: [-> { turn :"lead/cutoff", 600 }, up, -> { go :up }, -> { undo }],
              undo_bar: [-> { turn :"lead/cutoff", 600 }, -> { turn :"lead/cutoff", 700 }, -> { MB::Sound::Session.current.undo(on: :bar) }],
              scene: [-> { turn :"lead/cutoff", 600 }, up, -> { go :up }] }
    cases.each do |how, (*before, last)|
      got = [false, true].map { |on|
        s = session
        run(s) { track :lead, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init; bg :lead }
        before.each { |b| run(s, &b); play(s, 400) }
        s.compare_sound(:lead) if on
        play(s)
        run(s, &last)
        set = text_of(s)[/^knob :"lead\/cutoff".*/]
        code = printed(s, :lead)
        path = nil
        expect { path = run(s) { save! :compared_lead, :lead } }.to output(/Saved/).to_stdout
        [set, code, MB::Sound::GraphIO.parse(Pathname.new(path)).params[:cutoff][:value].to_f]
      }
      expect(got[1]).to eq(got[0]), "#{how}: #{got.inspect}"
      expect(got[0][2]).not_to eq(1200), how.to_s
    end
  end

  it 'leaves undo of a turn that waited as COMPARE began what it was' do
    s = session
    run(s) { track :lead, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init; bg :lead; turn :"lead/cutoff", 600 }
    play(s)
    run(s) { turn :"lead/cutoff", 700, in: 1.bar }
    s.compare_sound(:lead)
    run(s) { turn :"lead/filter/drive", 1 }
    play(s, 800)
    back(s)
    expect(values(s, cut)).to eq([700])
    run(s) { undo 2, on: :now }
    play(s)
    expect(values(s, cut)).to eq([600])
  end

  it 'is the newer edit where scopes overlap' do
    s = compared { turn :"lead/filter/drive", 3 }
    run(s) { turn :"lead/filter/drive", 5 }
    play(s)
    s.compare_sound(:"lead/filter")
    play(s)
    expect(text_of(s)).to match(/drive.*\.at\(5\.0\)/)
    back(s)
    s.compare_sound(:"lead/filter")
    play(s)
    expect(values(s, drive)).to eq([5])
  end

  it 'keeps a knob turned in the bar of a save :lead where it was turned, held or let go' do
    [false, true].each do |held|
      s = compared(&edits)
      play(s, 40)
      expect { run(s) { save! :compared_lead, :lead } }.to output(/Saved/).to_stdout
      s.compare_sound(:lead) unless held
      play(s)
      run(s) { turn :"lead/cutoff", 700 }
      play(s, 800)
      expect(values(s, cut)).to eq([700])
      expect(text_of(s)).to include('.at(700.0)')
      back(s) if held
      expect(values(s, cut, drive)).to eq([700, 3])
    end
  end

  it 'stays aside when the saved entry can\'t be played' do
    s = compared(&edits)
    allow(MB::Sound).to receive(:track).and_raise(MB::Sound::Arrangement::PatchCheck::PatchError, 'broken')
    expect { run(s) { save! :compared_lead, :lead } rescue nil }.to output.to_stdout
    expect(s.comparing?(:lead)).to be(true)
    expect(text_of(s)).to include('.at(600.0)')
    back(s)
    expect(values(s, cut, drive)).to eq([600, 3])
  end

  it 'is kept by a patch block typed again with another default' do
    code = ->(n) { -> { track(:lead, seq(MB::Sound::C3).n8.loop) { |m| m.hz.saw.lp4(param(:cutoff, (100.0..9000.0).at(n)), resonance: 0.2).named('filt') } } }
    s = session
    run(s, &code.(900.0))
    run(s) { bg :lead; turn :"lead/cutoff", 600 }
    play(s)
    s.compare_sound(:lead)
    play(s)
    run(s, &code.(950.0))
    play(s, 800)
    expect(text_of(s)).to include('.at(600.0)')
    back(s) if s.comparing?(:lead)
    expect(values(s, cut)).to eq([600])
  end

  # (the undo of a cable counted as a turn of its knob: the edit was gone)
  it 'comes back after an undo, a redo!, or the undo of a mute of a cable on the knob meanwhile' do
    wired = -> { turn :"lead/cutoff", 600; wire :"lead/cutoff", 3.hz.lfo, 0.1.oct }
    { 'undo of the wire' => [wired, -> { undo }], 'redo! of it' => [-> { instance_exec(&wired); undo }, -> { redo! }],
      'undo of its mute' => [-> { instance_exec(&wired); mute :"lead/cutoff/lfo" }, -> { undo }] }.each do |name, (before, meanwhile)|
      s = compared(&before)
      expect(values(s, cut)).to eq([1200])
      run(s, &meanwhile)
      play(s)
      expect(text_of(s)).to include('.at(600.0)'), name
      back(s)
      expect(values(s, cut)).to eq([600]), name
    end
  end

  it 'leaves a snapshot what is heard' do
    s = compared(&edits)
    run(s) { snap :heard }
    expect(s.snapshots[:heard][cut]).to eq(1200)
  end
end

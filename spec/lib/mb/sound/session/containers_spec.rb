# Live knobs M1a (plan.md section 4): a designed track's and a console
# player's declared parameters are cells by path, shared by every lane;
# COMPARE, REVERT, update!, live cables, re-runs, and printing work on
# them.  The contract's specs (and several of the milestone's flags as
# checks: no re-plan on a turn or a patch, COMPARE within a block, a re-run
# never losing an edit unlisted).
RSpec.describe(MB::Sound::Session::Container, :aggregate_failures) do
  CONTAINER_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4).n8.loop.named(:riff)
  CONTAINER_UNEVEN = ->(v, i) { i == 0 ? v.hz.saw.lp4(800) : v.hz.saw.lp4(800).lp4(900) }

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A Session capturing its output, with design :lead on the init voice
  # playing CONTAINER_RIFF (+frames+ rendered).
  def designed(frames: 3200, size: 800)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size)
    @sessions << s
    run(s) { design :lead, CONTAINER_RIFF }
    s.process_buffer while s.frame < frames
    [s, out]
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  def mono(out, from, to) = Numo::DFloat.cast(out.captured[0])[from...to]

  # Counts the playing graphs' re-plans while the block runs: installations
  # marked stale (a rebuild) and regions compiled.  (A new source's own
  # Plan.changed calls, an LFO configured as it is made, reach no
  # installation.)
  def replans
    count = 0
    allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    allow_any_instance_of(MB::Sound::Plan::Region).to receive(:compile).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    yield
    count
  end

  describe 'paths' do
    it 'names the init voice\'s parameters by path: the panel, the named filter, its cables, and DSL words' do
      s, = designed
      c = s.container?(:lead)
      paths = c.entries.keys
      expect(paths).to include(:"filter/drive", :"filter/cutoff", :"filter/cutoff/env.amount", :"filter/cutoff/keytrack.amount",
                               :"filter/cutoff/env/attack", :"filter/cutoff/env/sustain", :"amp_env/release", :cutoff, :glide)
      expect(c.entry(:"filter/cutoff").knob.name).to eq(:"lead/cutoff") # (the panel's knob: one cell)
      expect(c.entry(:"filter/cutoff/env.amount").knob.name).to eq(:"lead/fenv")
      expect(s.knob_named(:"lead/filter/drive").cell).to have_attributes(kind: :named, written: 0.0, defined: 0.0)
      expect(s.knob_named(:"lead/filter/cutoff/env/attack").cell.kind).to eq(:role)
      expect(s.param_knob(:"lead/filter/cutoff")).to equal(s.knob_named(:"lead/cutoff"))
      expect(s.param_knob(:"lead/env[0]/attack")).to equal(s.knob_named(:"lead/filter/cutoff/env/attack"))
      expect { s.param_knob(:"lead/filter/drve") }.to raise_error(ArgumentError, /filter\/drive/)
    end

    it 'shares one cell among every lane (the first group): one knob, a reader per lane' do
      s, = designed
      e = s.container?(:lead).entry(:"filter/drive")
      lanes = e.nodes.map(&:first).uniq.grep(MB::Sound::GraphNode::FourPole)
      expect(lanes.length).to be >= 10 # (8 voices + 2 spares)
      expect(lanes.map { |n| n.cell_of(:drive) }.uniq.length).to eq(1)
    end

    # (train 123: :dnb_reese's stereo unison through one lp4 call made two
    # lp4s, and `turn :"bass/lp4[1]/drive"` reached the right channel only)
    it 'shares one cell among the channel copies of one call, unless the code gave them numbers per channel' do
      allow(MB::Sound).to receive(:live?).and_return(true) # (players typed at the console are containers)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @sessions << s
      run(s) { bg :wide, MB::Sound::Notes.new(CONTAINER_RIFF).hz.ramp.stereo.lp4(800, drive: 2) }
      run(s) { bg :split, MB::Sound::Notes.new(CONTAINER_RIFF).hz.ramp.stereo.lp4(800, drive: channels(1, 2)) }
      2.times { s.process_buffer }

      wide = s.container?(:wide)
      expect(wide.entries.keys).to include(:"lp4/drive")
      expect(wide.entries.keys).not_to include(:"lp4[1]/drive")
      copies = wide.entry(:"lp4/drive").nodes.map(&:first).uniq
      expect(copies.length).to eq(2)
      expect(copies.map { |n| n.cell_of(:drive) }.uniq.length).to eq(1)

      # (each channel its own drive: not a cell, so neither side loses its number)
      split = s.container?(:split)
      expect(split.entries.keys).not_to include(:"lp4[1]/drive")
      expect(split.entry(:"lp4/drive")).to have_attributes(kind: :per_channel, knob: nil)
      expect(split.entry(:"lp4/drive").nodes.map { |n, _| n.declared_value(:drive) }).to contain_exactly(1, 2)
      expect(split.entry(:"lp4/resonance").knob).to equal(s.knob_named(:"split/lp4/resonance"))
    end

    # (build order is identity: every track's inner numbers are cells
    # since M3b, so a voice of another shape keeps its numbers rather than
    # refusing the track, and says so once; voice 0's turn)
    it 'leaves a lane of another shape its numbers, and plays the track' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @sessions << s
      once = satisfy('say once that voice 2 keeps its numbers') { |t| t.scan(/^:odd builds voice 2 another way than voice 1: numbers typed there stay/).length == 1 }
      # (a knob that turned one voice of two said nothing)
      expect {
        run(s) { track(:odd) { |clip| synth(clip, voices: 2) { |v, i| i == 0 ? v.hz.saw.lp4(800) : v.hz.saw.lp4(800).lp4(900) } }; bg :odd, CONTAINER_RIFF }
        2.times { s.process_buffer }
        run(s) { turn :"odd/lp4/cutoff", 1200 }
        2.times { s.process_buffer }
      }.to output(once).to_stdout
      k = s.knob_named(:"odd/lp4/cutoff")
      expect(k&.cell).not_to be_nil
      lp4s = s.container?(:odd).entry(:"lp4/cutoff").nodes.map(&:first)
      expect(lp4s).not_to be_empty
      expect(lp4s.map { |n| n.cell_of(:cutoff) }.uniq).to eq([k])
      expect(s.knob_named(:"odd/lp4[1]/cutoff")).to be_nil # (voice 1's second lp4: no path)
    end

    # (each copy of an inner synth repeated the words, and two synths' voices
    # couldn't be told apart)
    {
      'a synth in the voices of another' => ->(c) { MB::Sound.synth(c, voices: 2) { |v, _| v.synth(voices: 2) { |w, j| CONTAINER_UNEVEN.(w, j) } } },
      'an inner synth that follows the outer voice' => ->(c) { MB::Sound.synth(c, voices: 2) { |v, i| v.synth(voices: 2) { |w, _| CONTAINER_UNEVEN.(w, i) } } },
      'two synths' => ->(c) { MB::Sound.synth(c, voices: 2, &CONTAINER_UNEVEN) + MB::Sound.synth(c, voices: 3, &CONTAINER_UNEVEN) },
    }.each do |what, patch|
      it "says once, without numbers, that voices differ in #{what}" do
        s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
        @sessions << s
        once = satisfy('say it once') { |t| t.scan('another way').length == 1 && t.include?(':odd builds some of its voices another way than the first:') }
        expect {
          run(s) { track(:odd, &patch); bg :odd, CONTAINER_RIFF }
          2.times { s.process_buffer }
        }.to output(once).to_stdout
      end
    end

    # (every track is a container since M1b: its panel is its knobs; with
    # Containers.every_track off, M1b's rule: no inner cells undesigned)
    it 'leaves tracks nobody designs as they were: inner numbers stay numbers', every_track: false do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @sessions << s
      run(s) { track :plain, CONTAINER_RIFF, :init; bg :plain }
      2.times { s.process_buffer }
      expect(s.container?(:plain).inner).to be_falsey
      expect(s.container?(:plain).entries.values.map(&:kind).uniq).to eq([:alias])
      expect(s.knob_named(:"plain/filter/drive")).to be_nil
    end
  end

  describe 'turning a cell' do
    it 'lands at the next block with no re-plan (the flag)' do
      s, out = designed
      before = s.frame
      n = replans { run(s) { turn :"lead/filter/drive", 6.db } }
      expect(n).to eq(0)
      n = replans { 4.times { s.process_buffer } }
      expect(n).to eq(0)
      expect(s.knob_named(:"lead/filter/drive").value).to be_within(1e-12).of(6.db.to_f)
      expect(mono(out, before, before + 800).abs.max).to be > 0
    end
  end

  describe 'live cables' do
    it 'patches an LFO around a knob without a re-plan, broadcast to every lane, and unwires' do
      s, = designed
      n = replans { run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct } }
      expect(n).to eq(0)
      k = s.knob_named(:"lead/cutoff")
      expect(k.cables.map(&:name)).to eq([:lfo])
      expect(s.knob_named(:"lead/cutoff/lfo.amount").value).to eq(1.0)
      n = replans { 8.times { s.process_buffer } }
      expect(n).to eq(0)
      expect(k.plan_param_state[0]).to eq(0) # (moving: plans read its span's buffer, every lane the same)
      run(s) { turn :"lead/cutoff/lfo.amount", 0.5 }
      run(s) { unwire :"lead/cutoff/lfo" }
      expect(k.cables).to be_empty
      run(s) { undo on: :now }
      expect(k.cables.map(&:name)).to eq([:lfo])
    end
  end

  describe 'COMPARE, REVERT, update!' do
    it 'flips edits to the definition and back within a block, a live cable off with its amount kept, never an undo step' do
      s, = designed
      run(s) { turn :"lead/cutoff", 900.hz; turn :"lead/filter/drive", 2.0; wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
      4.times { s.process_buffer }
      steps = s.undo_steps rescue nil
      line = run(s) { compare :lead }
      expect(line).to include('2 edits at the definition', '1 live cable off')
      s.process_buffer
      expect(s.knob_named(:"lead/cutoff").value).to eq(1200.0)
      expect(s.knob_named(:"lead/filter/drive").value).to eq(0.0)
      cb = s.knob_named(:"lead/cutoff").cable(:lfo)
      expect(cb.on?).to eq(false)
      expect(cb.amount_value).to eq(1.0)
      expect(s.undo_steps).to eq(steps) if steps
      run(s) { compare :lead }
      s.process_buffer
      expect(s.knob_named(:"lead/cutoff").value).to eq(900.0)
      expect(s.knob_named(:"lead/filter/drive").value).to eq(2.0)
      expect(cb.on?).to eq(true)
      expect(s.journal.changes.count { |e| e.data.is_a?(Hash) && e.data[:compare] }).to be >= 4 # (takes see it)
    end

    it 'compares one section, or all but one parameter' do
      s, = designed
      run(s) { turn :"lead/cutoff", 900.hz; turn :"lead/attack", 0.05 }
      2.times { s.process_buffer }
      run(s) { compare :"lead/filter" }
      s.process_buffer
      expect(s.knob_named(:"lead/cutoff").value).to eq(1200.0)
      expect(s.knob_named(:"lead/attack").value).to eq(0.05)
      run(s) { compare :"lead/filter" }
      run(s) { compare :lead, except: :"lead/cutoff" }
      s.process_buffer
      expect(s.knob_named(:"lead/cutoff").value).to eq(900.0)
      expect(s.knob_named(:"lead/attack").value).to be_within(1e-12).of(0.005)
    end

    it 'reverts one parameter or the sound (an undo step), and update! writes edits into the definition (an undo step)' do
      s, = designed
      run(s) { turn :"lead/fenv", 2.5; turn :"lead/filter/drive", 2.0; wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
      2.times { s.process_buffer }
      run(s) { revert :"lead/fenv" }
      s.process_buffer
      expect(s.knob_named(:"lead/fenv").value).to eq(2.0)
      run(s) { undo on: :now }
      s.process_buffer
      expect(s.knob_named(:"lead/fenv").value).to eq(2.5)
      run(s) { update! :lead }
      drive = s.knob_named(:"lead/filter/drive")
      expect(drive.cell.defined).to eq(2.0)
      expect(drive.edited?).to eq(false)
      expect(s.knob_named(:"lead/cutoff").cable(:lfo).defined).to eq(true)
      expect(run(s) { compare :lead }).to include('nothing to compare')
      run(s) { undo on: :now }
      expect(drive.cell.defined).to eq(0.0)
      run(s) { update! :lead, cutoff: 600.hz }
      expect(s.knob_named(:"lead/cutoff").cell.defined).to be_within(1e-9).of(600.0)
    end

    it 'refuses bind for a designed track\'s live parameter, naming the turn that works' do
      s, = designed
      expect { run(s) { bind :lead, lp4: :drive } }.to raise_error(/:"lead\/filter\/drive" is live already.*turn :"lead\/filter\/drive", 0/)
    end
  end

  describe 're-runs' do
    it 'keeps panel and named edits and the live cable, starts unnamed nodes fresh, lets the code win, and lists the rest' do
      s, = designed
      run(s) { turn :"lead/cutoff", 900.hz; turn :"lead/filter/drive", 2.0; turn :"lead/env/attack", 0.01; turn :"lead/fenv", 2.5 }
      run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
      2.times { s.process_buffer }
      code = s.container?(:lead).to_ruby
      changed = code.sub('around(cutoff, 0.5.oct)', 'around(cutoff, 0.6.oct)').sub(/fenv = param\(:fenv, \(0\.0\.\.6\.0\)\.at\(2\.5\)/, 'fenv = param(:fenv, (0.0..6.0).at(3.0)')
      # (an older file: the code before the edits, the keytrack changed)
      older = code.sub(/cutoff = 0\.3\.hz\.lfo\.around\((param\(:cutoff, .*?\)), 1(\.0)?\.oct\)$/, 'cutoff = \1')
                  .sub(/at\(900(\.0)?\)/, 'at(1200.0)').sub('drive: 2.0, ', '').sub(', drive: 2.0', '').sub('v.env(0.01', 'v.env(0.002')
                  .sub('around(cutoff, 0.5.oct)', 'around(cutoff, 0.6.oct)').sub(/\(0\.0\.\.6\.0\)\.at\(2\.5\)/, '(0.0..6.0).at(2.0)')
      expect(older).not_to include('lfo')
      lines = []
      allow($stdout).to receive(:puts) { |l| lines << l }
      run(s) { instance_eval(older) }
      expect(s.knob_named(:"lead/cutoff").value).to eq(900.0)              # panel: kept
      expect(s.knob_named(:"lead/filter/drive").value).to eq(2.0)          # named: kept
      expect(s.knob_named(:"lead/cutoff").cable(:lfo)).not_to be_nil       # the cable's target stays
      s.process_buffer
      expect(s.knob_named(:"lead/filter/cutoff/env/attack").value).to eq(0.002)          # unnamed: fresh, listed
      expect(lines.join("\n")).to include('lead/filter/cutoff/env/attack', 'turn :"lead/filter/cutoff/env/attack", 0.01')
      expect(s.knob_named(:"lead/filter/cutoff/keytrack.amount").value).to eq(0.6)
      lines.clear
      run(s) { instance_eval(changed) }
      s.process_buffer
      expect(s.knob_named(:"lead/fenv").value).to eq(2.5)                  # (the sound playing to the bar keeps its number)
      130.times { s.process_buffer }
      expect(s.knob_named(:"lead/fenv").value).to eq(3.0)                  # the code changed it: the code wins
      expect(s.knob_named(:"lead/cutoff").cable(:lfo)).to be_nil           # written into the code now
      expect(lines.join("\n")).to include('cutoff/lfo (in the code now)')
    end

    it 'starts a console player\'s unnamed parameters fresh when it plays again, listed' do
      allow(MB::Sound).to receive(:live?).and_return(true) # (players typed at the console are containers; song scripts' aren't)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @sessions << s
      run(s) { bg :wah, MB::Sound::Notes.new(CONTAINER_RIFF).hz.ramp.lp4(800) }
      2.times { s.process_buffer }
      run(s) { turn :"wah/lp4/resonance", 0.5 }
      2.times { s.process_buffer }
      lines = []
      allow($stdout).to receive(:puts) { |l| lines << l }
      run(s) { bg :wah, MB::Sound::Notes.new(CONTAINER_RIFF).hz.ramp.lp4(800) }
      expect(lines.join("\n")).to include('wah/lp4/resonance', 'turn :"wah/lp4/resonance", 0.5 puts it back')
    end

    # The flag "a re-run misplaces a carried edit, or drops one unlisted,
    # even once": random edits, then the same code again (role paths
    # listed, the rest kept) or with every number changed (the code wins,
    # every edit listed).
    it 'never loses an edit unlisted (random edits, 12 rounds)' do
      rng = Random.new(5)
      s, = designed
      c = s.container?(:lead)
      base = c.to_ruby # (the code before any edit: each round runs it again)
      12.times do |round|
        cells = c.knobs.select { |k| k.cell && k.cell.container.equal?(c) && k.name != :"lead/sync" }
        picked = cells.sample(4, random: rng)
        picked.each { |k| v = k.range.begin + (k.range.end - k.range.begin) * rng.rand; run(s) { turn k.name, v, smooth: 0 } }
        2.times { s.process_buffer }
        # (a switch turned to the choice it has is no edit)
        edits = picked.select(&:edited?).to_h { |k| [k.name, k.latest_value] }
        lines = []
        allow($stdout).to receive(:puts) { |l| lines << l }
        run(s) { instance_eval(base) }
        s.process_buffer
        edits.each do |name, v|
          k = s.knob_named(name)
          kept = (k.latest_value - v).abs <= 1e-9 * [v.abs, 1.0].max
          listed = lines.join("\n").match?(/#{Regexp.escape(name.to_s)}(?![\w\/])/)
          expect(kept ^ listed).to eq(true), "round #{round}: #{name} at #{k.latest_value}, was #{v}; said: #{lines.inspect}"
          expect(kept).to eq(k.cell.kept?), "round #{round}: #{name} (#{k.cell.kind}) #{kept ? 'kept' : 'dropped'}"
        end
      end
    end
  end

  # (found by the filters family of live knobs M5 in ambient_harp)
  it 'plays both channels of a stereo filter whose cutoff is written with a knob, 9000 - knob * 7800' do
    sounds = [false, true].map { |cells|
      MB::Sound::Session::Containers.every_track = cells
      MB::Sound.rewind
      MB::Sound.seed(1)
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      @sessions << s
      run(s) {
        knob :wear, 0.5, range: 0..1
        track(:lead, CONTAINER_RIFF) { |c| synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2, spread: 0.6) { |p| p.saw }.lp4(9000 - knob(:wear) * 7800) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
        bg :lead, CONTAINER_RIFF
      }
      14.times { s.process_buffer }
      out.captured.map { |c| Numo::DFloat.cast(c) }
    }
    sounds[0].zip(sounds[1]).each do |code, cell|
      expect(code.abs.max).to be > 0.01
      expect((code - cell).abs.max).to eq(0)
    end
  ensure
    MB::Sound::Session::Containers.every_track = true
  end

  # (dawn_pad's aftertouch: both channels read the one cable, and the second
  # took the knob the first had made for the panel's, so the set was refused)
  it 'saves and loads the turned amounts and base of a stereo filter\'s cable' do
    old = ENV['MB_SOUND_PRESETS']
    ENV['MB_SOUND_PRESETS'] = tmp_path('presets')
    fresh = -> {
      MB::Sound.rewind
      MB::Sound.seed(1)
      MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false, buffer_size: 800).tap { |s| @sessions << s }
    }
    midi = MB::Sound::Notes.new(CONTAINER_RIFF)
    patch = MB::Sound.synth(midi, voices: 2) { |v|
      v.hz.unison(3, detune: 0.2, spread: 0.6) { |p| p.saw }.lp4(v.aftertouch.around(v.velocity.around(900.0, 1.oct), 1.5.oct)) * v.amp_env(0.01, 0.2, 0.5, 0.2)
    }
    MB::Sound::GraphIO.save('stereo_cable', patch, inputs: { midi: midi }, kind: :synth)
    [
      { 'lp4/cutoff/aftertouch.amount': 0.5 }, { 'lp4/cutoff': 400.0 },
      { 'lp4/cutoff': 400.0, 'lp4/cutoff/aftertouch.amount': 0.5, 'lp4/cutoff/velocity.amount': 0.25 },
    ].each do |turns|
      a = fresh.()
      run(a) { track :lead, CONTAINER_RIFF, :stereo_cable; bg :lead, CONTAINER_RIFF }
      a.process_buffer
      run(a) { turns.each { |path, v| turn :"lead/#{path}", v, smooth: 0 } }
      4.times { a.process_buffer }
      text = MB::Sound::GraphIO.dump(a.arrangement, name: 'stereo_cable_set')
      b = fresh.()
      MB::Sound::Session.with_context(session: b) { MB::Sound::GraphIO.load(text, session: b) }
      expect(b.container?(:lead).mismatches.map(&:to_s)).to eq([])
      turns.each { |path, v| expect(b.knob_named(:"lead/#{path}").latest_value).to be_within(1e-6).of(v), "#{path} of #{turns}" }
    end
  ensure
    old ? ENV['MB_SOUND_PRESETS'] = old : ENV.delete('MB_SOUND_PRESETS')
    MB::Sound::Library.reload!
  end

  # (the same refusal met a `with` typed by hand, and any source: found in the
  # review of the fix above)
  it 'takes a typed with for a stereo filter\'s cable, by its route or its ending, whatever its source' do
    old = ENV['MB_SOUND_PRESETS']
    ENV['MB_SOUND_PRESETS'] = tmp_path('presets')
    midi = MB::Sound::Notes.new(CONTAINER_RIFF)
    {
      velocity: ->(v) { v.velocity }, cc: ->(v) { v.cc(1) }, aftertouch: ->(v) { v.aftertouch },
      env: ->(v) { v.env(0.01, 0.2, 0.3, 0.2) }, lfo: ->(_) { 3.hz.lfo },
    }.each do |word, source|
      name = :"stereo_#{word}"
      patch = MB::Sound.synth(midi, voices: 2) { |v|
        v.hz.unison(3, detune: 0.2, spread: 0.6) { |p| p.saw }.lp4(source.(v).around(900.0, 1.5.oct)) * v.amp_env(0.01, 0.2, 0.5, 0.2)
      }
      MB::Sound::GraphIO.save(name.to_s, patch, inputs: { midi: midi }, kind: :synth)
      cable = { "#{word}.amount": 0.5 }
      [{ lp4: { cutoff: cable } }, { cutoff: cable }].each do |given|
        MB::Sound.rewind
        s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false, buffer_size: 800)
        @sessions << s
        run(s) { track :lead, CONTAINER_RIFF, MB::Sound::L.inst[name].with(**given); bg :lead, CONTAINER_RIFF }
        2.times { s.process_buffer }
        expect(s.knob_named(:"lead/lp4/cutoff/#{word}.amount").latest_value).to eq(0.5), "#{word}: #{given}"
        expect(s.knob_named(:'lead/lp4/cutoff').latest_value).to eq(900.0), "#{word}: #{given}"
      end
    end
  ensure
    old ? ENV['MB_SOUND_PRESETS'] = old : ENV.delete('MB_SOUND_PRESETS')
    MB::Sound::Library.reload!
  end

  # (each filter's own number of one shared `env * 3000`: review of the fix
  # above, which first took the second's away)
  it 'gives each reader of one written number its own knobs' do
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false, buffer_size: 800)
    @sessions << s
    run(s) {
      track(:lead, CONTAINER_RIFF) { |c|
        synth(c, voices: 2) { |v|
          x = v.env(0.01, 0.1, 0.3, 0.2) * 3000
          v.hz.saw.lp4(9000 - x).lp4(5000 - x) * v.amp_env(0.01, 0.2, 0.5, 0.2)
        }
      }
      track(:wide, CONTAINER_RIFF, MB::Sound::L.inst.roller)
    }
    amounts = s.container?(:lead).entries.filter_map { |p, e| p if e.knob && p.end_with?('.amount') }
    expect(amounts).to contain_exactly(:'lp4/cutoff/env.amount', :'lp4[1]/cutoff/env.amount')
    expect(s.container?(:wide).entries.keys.grep(/mix.*synth\.level/)).not_to be_empty
  end

  describe 'a time of 0 s in the code (knobs-fixes-1, his "attack curve jumps too quickly at the start from the kronos control")' do
    it 'keeps the attack knob exponential from 0.1 ms, holding the code\'s 0 exactly, and ramps out of it without NaN' do
      MB::Sound.rewind
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      @sessions << s
      run(s) { track :lead, CONTAINER_RIFF, MB::Sound::L.inst.jungle_keys; design :lead }
      s.process_buffer while s.frame < 1600
      k = s.knobs[:"lead/sine/phase_mod/env/attack"]
      expect(k.value).to eq(0.0) # (the code's adsr(0, ...))
      expect(k.spec.curve).to eq(:exp)
      expect(k.spec.range.begin).to be <= 0.0001
      expect(k.spec.position(k.value)).to eq(0.0)
      # (a 7-bit slider: its first steps stay short; widened to 0..10 s
      # linear, the first was 79 ms and the 13th a second)
      expect(k.spec.value(1 / 127.0)).to be < 0.001
      expect(k.spec.value(13 / 127.0)).to be < 0.0005
      expect(k.spec.value(64 / 127.0)).to be_between(0.01, 0.1)
      # (a turn glides out of 0 on the knob's curve: no NaN reaches the voice)
      p = described_class.widened(MB::Sound::Envelope.declared[:attack].param.with(name: :x), 0.0)
      x = s.knob(:"x/attack", nil, param: p.with(name: :"x/attack"))
      r = x.get_sampler
      x.set(0.5, frame: 0)
      buf = r.sample(800)
      expect(buf.to_a.none?(&:nan?)).to eq(true)
      expect(buf[0]).to be_within(1e-4).of(0.0001)
      expect(buf[-1]).to eq(0.5)
    end
  end

  describe 'printing' do
    it 'prints the designed voice as code with every value in place, and that code plays the same samples' do
      s, out = designed(frames: 0)
      run(s) { turn :"lead/cutoff", 900.hz, smooth: 0; turn :"lead/filter/drive", 2.0, smooth: 0; turn :"lead/env/attack", 0.01, smooth: 0 }
      code = s.container?(:lead).to_ruby
      expect(code).to start_with('track :lead do |midi|')
      expect(code).to include('cutoff = param(:cutoff, (20.0..20000.0).at(900.0)', 'drive: 2.0', 'v.env(0.01, fdecay', '.named("filter")')
      s.process_buffer while s.frame < 64_000
      a = mono(out, 0, 64_000)
      s.close # (one Session at a time: open Sessions built together share clip streams)

      MB::Sound.rewind
      MB::Sound.seed(1)
      out2 = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      t = MB::Sound::Session.new(output: out2, realtime: false, buffer_size: 800)
      @sessions << t
      t.container_track!(:lead)
      riff = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4).n8.loop.named(:riff)
      run(t) { instance_eval(code); bg :lead, riff }
      t.process_buffer while t.frame < 64_000
      b = mono(out2, 0, 64_000)
      expect(b.abs.max).to be > 0.01
      expect((a - b).abs.max).to eq(0)
      expect(t.container?(:lead).to_ruby).to eq(code)
    end
  end
end

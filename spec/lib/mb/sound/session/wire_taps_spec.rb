# A `wire` whose source reads a track or bus (`bus(:k)`, `duck(:k)`) does
# nothing yet: its tap has no Session, and knobs are worked out before tracks
# play.  It says so, with a line that works, and only where it is so
# (Session#say_silent_taps).
RSpec.describe('a wire that reads a track or bus', :aggregate_failures) do
  let(:cut) { :"lead/lp4/cutoff" }

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A session with a muted :k (it still plays for its readers), a bus, and
  # :lead, playing, its sound from the block given if any.
  def set_up(inst: nil, size: 256, &patch)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true)
    @sessions << s
    patch ||= ->(c) { c.hz.saw.lp4(400) * c.amp_env } unless inst
    run(s) {
      bus(:grp) { |x| x * 1.0 }
      track(:k, seq(36).n4.loop, to: :grp) { |c| c.hz.sine.named(:hit) * c.amp_env(0.001, 0.1, 0, 0.05) }
      bg :k
      inst ? track(:lead, seq(48).n1.loop, inst) : track(:lead, seq(48).n1.loop, &patch)
      bg :lead
      mute :k
      mute :grp
    }
    s.process_buffer
    s
  end

  def run(ses, &b) = MB::Sound::Session.with_context(session: ses) { MB::Sound.instance_exec(&b) }

  def heard(ses, blocks = 200)
    out = Array.new(blocks) { ses.process_buffer[0].dup }
    Numo::SFloat.zeros(0).concatenate(*out)
  end

  def moved(one, two) = (one - two).abs.max

  # What `wire` says of +src+ on +path+.
  def said(ses, src, amount = 4.oct, path: cut)
    old = $stderr
    $stderr = StringIO.new
    run(ses) { wire path, instance_exec(&src), *amount }
    $stderr.string
  ensure
    $stderr = old
  end

  {
    'a track' => -> { bus(:k).mono.abs },
    'a bus' => -> { bus(:grp).mono.abs },
    'one channel' => -> { bus(:k)[0] },
    'one side by name' => -> { bus(:k).left },
    'a node inside a track' => -> { bus(:k, only: :hit) },
    'a name nobody has' => -> { bus(:nosuch).mono.abs },
    'its own track' => -> { bus(:lead).mono.abs },
    'a tap deep in the source' => -> { 3.hz.lfo * (bus(:k).mono.abs.smooth(0.01) * 2) },
    'a tap at another rate' => -> { bus(:k).mono.abs.oversample(2) },
  }.each do |what, src|
    it "says so for #{what}, which does nothing" do
      s = set_up
      expect(said(s, src)).to match(/\Awire :"lead\/lp4\/cutoff" can't hear :\w+ yet: .*\n\z/)
      out = heard(s)
      none = set_up
      run(none) { wire :"lead/lp4/cutoff", 0.constant, 4.oct }
      expect(moved(out, heard(none))).to eq(0)
    end
  end

  it 'says so for a sidechain, whose ducking does nothing' do
    s = set_up
    expect(said(s, -> { 3.hz.lfo.duck(:k) }, 1.oct)).to include("can't hear :k yet")
    out = heard(s)
    plain = set_up
    expect(said(plain, -> { 3.hz.lfo }, 1.oct)).to eq('')
    expect(moved(out, heard(plain))).to be < 1e-3
  end

  {
    'an LFO' => -> { 3.hz.lfo },
    'the notes of a clip' => -> { seq(48, 52).n8.loop.notes.velocity },
    'a live input' => -> { MB::Sound::MIDI::Stream.new(MIDIListSource.new(MB::Sound::MIDI::Event.parse([0x90, 60, 100], time: 0.1r))).notes.velocity },
    'a note of each voice' => -> { :velocity },
  }.each do |what, src|
    it "says nothing for #{what}, which moves the knob" do
      synth = ->(c) { c.synth(voices: 1, seed: 3) { |v| v.hz.saw.lp4(400) * v.amp_env } }
      s = set_up(&synth)
      expect(said(s, src, 1.oct)).to eq('')
      out = heard(s)
      expect(moved(out, heard(set_up(&synth)))).to be > 0.01
    end
  end

  it 'says nothing for a tap that a track playing reads too, or a node of a track' do
    tap = MB::Sound.bus(:k).mono.abs
    s = set_up { |c| c.hz.saw.lp4(400) * c.amp_env * (tap + 0.5) }
    expect(said(s, -> { tap })).to eq('')
    out = heard(s)
    plain = MB::Sound.bus(:k).mono.abs
    expect(moved(out, heard(set_up { |c| c.hz.saw.lp4(400) * c.amp_env * (plain + 0.5) }))).to be > 0.01

    # (before that track plays, too)
    both = MB::Sound.bus(:k).mono.abs
    s = set_up
    run(s) { track(:pad, seq(48).n1.loop) { |c| c.hz.saw.lp4(400) * c.amp_env * (both + 0.5) } }
    expect(said(s, -> { both }, path: :"pad/lp4/cutoff")).to eq('')
    run(s) { bg :pad }
    out = heard(s, 700)
    alone = MB::Sound.bus(:k).mono.abs
    s = set_up
    run(s) {
      track(:pad, seq(48).n1.loop) { |c| c.hz.saw.lp4(400) * c.amp_env * (alone + 0.5) }
      bg :pad
    }
    expect(moved(out, heard(s, 700))).to be > 0.01

    lfo = 3.hz.lfo
    s = set_up { |c| c.hz.saw.lp4(400) * c.amp_env * (lfo + 1.5) }
    expect(said(s, -> { lfo })).to eq('')
  end

  it 'says it for a tap whose track is gone, not for one that a stopped track or an effect reads' do
    tap = MB::Sound.bus(:k).mono.abs
    s = set_up { |c| c.hz.saw.lp4(400) * c.amp_env }
    run(s) { bg :other, 110.hz.saw.lp4(300) * (tap + 0.5) * 0.1 }
    s.process_buffer
    run(s) { stop :other, fade: 0 }
    heard(s, 20)
    s.instance_variable_get(:@stopped).clear # (as a player no `resume` can bring back)
    expect(said(s, -> { tap })).to include("can't hear :k yet")

    tap = MB::Sound.bus(:k).mono.abs
    s = set_up
    run(s) {
      track(:pad, seq(48).n1.loop, MB::Sound::L.inst.init)
      fx(:pad, ->(sig) { sig * (tap + 0.2) })
    }
    expect(said(s, -> { tap }, path: :"pad/cutoff")).to eq('')
  end

  it 'builds no idle track for a source of its own' do
    s = set_up
    run(s) { track(:pad, seq(48).n1.loop) { |c| c.hz.saw.lp4(400) * c.amp_env } }
    expect(s.arrangement).not_to receive(:idle_graph)
    expect(said(s, -> { bus(:k).mono.abs })).not_to eq('')
  end

  it 'takes one channel, and is one undo step whatever the source' do
    s = set_up
    expect { run(s) { wire :"lead/lp4/cutoff", bus(:k), 1.oct } }.to raise_error(ArgumentError, /a knob is one channel, and this source has 2: give one, or \.mono/)
    [-> { bus(:k)[0] }, -> { 3.hz.lfo.peaks }, -> { 3.hz.lfo.pan(0.3)[0] }, -> { channels(3.hz.lfo) }].each do |src|
      said(s, src)
      expect(s.knob_named(cut).cables.length).to eq(1)
      run(s) { undo }
      s.process_buffer
      expect(s.knob_named(cut).cables).to be_empty
    end
  end

  describe 'the line it gives' do
    # The track with the code said, against the same line reading silence.
    def works(ses, line)
      run(ses) { module_eval(line) } # rubocop:disable Style/EvalWithLocation
      out = heard(ses, 800)
      silent = set_up
      yield silent if block_given?
      run(silent) { module_eval(line.gsub(/bus\(:k\)\.mono\.abs/, '0.constant')) } # rubocop:disable Style/EvalWithLocation
      expect(moved(out, heard(silent, 800))).to be > 0.01
    end

    it 'puts the source into a track of his own code' do
      s = set_up
      text = said(s, -> { bus(:k).mono.abs })
      expect(text).to include("written in :lead's code in place of 400: bus(:k).mono.abs.around(400, 4.0.oct)")
      works(s, "track(:lead) { |c| c.hz.saw.lp4(#{text[/400: (.*)\n/, 1]}) * c.amp_env }")
    end

    it 'gives the ends as a middle and an amount' do
      text = said(set_up, -> { bus(:k).mono.abs.at(400.hz..1600.hz) }, nil)
      expect(text).to end_with("in place of 400: bus(:k).mono.abs.around(800, 1.0.oct)\n")
    end

    it 'makes the track again for a library instrument, its settings kept' do
      s = set_up(inst: MB::Sound::L.inst.init.with(resonance: 0.6))
      line = said(s, -> { bus(:k).mono.abs }, path: :"lead/cutoff")[/This is heard: (.*)\n/, 1]
      expect(line).to eq('track(:lead) { |c| L.inst.init.with(reso: 0.6).(c, cutoff: bus(:k).mono.abs.around(1200, 4.0.oct)) }')
      works(s, line)
    end

    it 'names a knob that is no track\'s' do
      s = set_up
      run(s) { knob :space, 0.4, range: 0..1 }
      expect(said(s, -> { bus(:k).mono.abs }, 0.5, path: :space)).to end_with("written where the code reads :space: bus(:k).mono.abs.around(knob(:space), 0.5)\n")
      works(s, 'track(:lead) { |c| c.hz.saw.lp4(400) * c.amp_env * bus(:k).mono.abs.around(knob(:space), 0.5) }') { |other| run(other) { knob :space, 0.4, range: 0..1 } }
    end

    it 'starts from the value the knob has now, and uses the setting\'s own word' do
      s = set_up
      run(s) { turn :"lead/lp4/cutoff", 300 }
      s.process_buffer
      expect(said(s, -> { bus(:k).mono.abs })).to end_with("in place of 400: bus(:k).mono.abs.around(300, 4.0.oct)\n")
      s = set_up(inst: MB::Sound::L.inst.init)
      expect(said(s, -> { bus(:k).mono.abs }, 0.3, path: :"lead/resonance")).to end_with("L.inst.init.(c, reso: bus(:k).mono.abs.around(0.2, 0.3)) }\n")
    end

    it 'is a sentence where a node may not take the place of the number' do
      general = "In a track's own code the same source is heard, around the number it moves.\n"
      s = set_up(inst: MB::Sound::L.inst.init)
      expect(said(s, -> { bus(:k).mono.abs }, 1.oct, path: :"lead/fenv")).to end_with(general)
      expect(said(s, -> { bus(:k).mono.abs }, 0.5, path: :"lead/sync")).to end_with(general)
      expect(said(s, -> { bus(:k).mono.abs }, 3.db, path: :"lead/filter/drive")).to end_with(general)
      expect(said(set_up(inst: MB::Sound::L.kit.tr808), -> { bus(:k).mono.abs }, 0.2, path: :"lead/kick/decay")).to end_with(general)
      expect(said(set_up, -> { 3.hz.lfo.duck(:k) }, 1.oct)).to end_with(general)
      made = eval('->(x) { x }') # rubocop:disable Style/EvalWithLocation
      expect(said(set_up, -> { bus(:k).mono.abs.proc(&made) })).to end_with(general)
    end

    it 'says where the track would wait for itself, and which name nobody has' do
      s = set_up
      expect(said(s, -> { bus(:lead).mono.abs })).to end_with(":lead is part of what it reads, so in its own code that is a loop too.\n")
      run(s) { feed :lead, :grp, -6.db }
      expect(said(s, -> { bus(:grp).mono.abs })).to include('a loop too')
      expect(said(s, -> { bus(:nosuch).mono.abs })).to end_with("(No track or bus is called :nosuch.)\n")
    end

    SlowTier.slow_tier(%i[cutoff wave1 wave2 tune2 level1 level2 fm am resonance fdecay sustain]).each do |param|
      it "plays as the wire would for #{param} of an instrument" do
        inst = MB::Sound::L.inst.init
        s = set_up(inst: inst)
        path = :"lead/#{param}"
        amount = [s.param_knob(path).latest_value.abs * 0.2, 0.05].max
        line = said(s, -> { bus(:k).mono.abs }, amount, path: path)[/This is heard: (.*)\n/, 1].gsub('bus(:k).mono.abs', '3.hz.lfo')
        wired, written, plain = [-> { wire path, 3.hz.lfo, amount }, -> { module_eval(line) }, -> {}].map { |b| # rubocop:disable Style/EvalWithLocation
          MB::Sound.rewind
          MB::Sound.seed(1)
          s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
          @sessions << s
          run(s) { track(:lead, seq(48, 55).n4.loop, inst) }
          run(s, &b)
          run(s) { bg :lead }
          heard(s, 150)
        }
        expect(moved(written, plain)).to be > 1e-4
        # (a wire stays in the setting's range; what is written needn't)
        expect(moved(wired, written)).to be <= (%i[fm am].include?(param) ? moved(written, plain) * 1.1 : moved(written, plain) * 0.05)
      end
    end
  end

  it 'loads a set with a bare channel, as before' do
    s = set_up
    said(s, -> { bus(:k)[0] }, 1.oct)
    text = run(s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'saved') }
    loaded = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    @sessions << loaded
    expect { MB::Sound::GraphIO.load(text, session: loaded) }.to output(/can't hear :k yet/).to_stderr
    expect(loaded.knob_named(cut).cables.length).to eq(1)
  end

  it 'says it once, and once as a set with the line loads, which plays on' do
    s = set_up
    expect(said(s, -> { bus(:k).mono.abs }).lines.length).to eq(1)
    expect { heard(s) }.not_to output.to_stderr
    text = nil
    expect { text = run(s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'saved') } }.not_to output.to_stderr
    expect(text).to include('wire :"lead/lp4/cutoff", bus(:k).mono.abs, 4.0.oct')
    loaded = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    @sessions << loaded
    expect { MB::Sound::GraphIO.load(text, session: loaded) }.to output(/\Awire :"lead\/lp4\/cutoff" can't hear :k yet: [^\n]*\n\z/).to_stderr
    expect(loaded.knob_named(cut).cables.map(&:name)).to eq([:abs])
    expect { heard(loaded) }.not_to output.to_stderr
  end

  it 'says it as a scheduled line runs, off the audio thread' do
    s = set_up
    expect { run(s) { at_bar(2) { wire :"lead/lp4/cutoff", bus(:k).mono.abs, 1.oct } }; heard(s, 700) }.to output(/\Awire [^\n]*\n\z/).to_stderr
    allow(s).to receive(:realtime?).and_return(true)
    expect { s.with_render_lock { run(s) { wire :"lead/lp4/cutoff", bus(:k).mono.abs, 1.oct } } }.not_to output.to_stderr
  end
end

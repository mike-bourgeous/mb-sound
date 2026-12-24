# A `wire` whose source reads a track or bus (`bus(:k)`, `duck(:k)`) does
# nothing yet: its tap has no Session, and knobs are worked out before tracks
# play.  It says so, with a line that works, and only where it is so
# (Session#say_silent_taps).  With containers it is heard, and nothing is said
# but of a name nobody has (Session::WireOrder; wire_order_spec has the rest).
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
    it "says so for #{what}, which does nothing (with containers: is heard)" do
      s = set_up
      if containers?
        next expect { said(s, src) }.to raise_error(ArgumentError, /:lead would wait for :lead, which is itself \(a loop\)/) if what == 'its own track'

        nobody = what == 'a name nobody has'
        expect(said(s, src)).to eq(nobody ? "wire :\"lead/lp4/cutoff\" can't hear :nosuch yet.  (No track or bus is called :nosuch.)\n" : '')
        # (what feeds the bus is muted, for the other ones)
        run(s) { unmute :k } if what == 'a bus'
        out = heard(s)
        none = set_up
        run(none) { wire :"lead/lp4/cutoff", 0.constant, 4.oct }
        run(none) { unmute :k } if what == 'a bus'
        next expect(moved(out, heard(none))).to(nobody ? eq(0) : be > 0.01)
      end
      expect(said(s, src)).to match(/\Awire :"lead\/lp4\/cutoff" can't hear :\w+ yet: .*\n\z/)
      out = heard(s)
      none = set_up
      run(none) { wire :"lead/lp4/cutoff", 0.constant, 4.oct }
      expect(moved(out, heard(none))).to eq(0)
    end
  end

  it 'says so for a sidechain, whose ducking does nothing' do
    s = set_up
    text = said(s, -> { 3.hz.lfo.duck(:k) }, 1.oct)
    containers? ? expect(text).to(eq('')) : expect(text).to(include("can't hear :k yet"))
    out = heard(s)
    plain = set_up
    expect(said(plain, -> { 3.hz.lfo }, 1.oct)).to eq('')
    expect(moved(out, heard(plain))).to(containers? ? be > 1e-3 : be < 1e-3)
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
    expect(said(s, -> { tap })).to(containers? ? eq('') : include("can't hear :k yet"))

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
    expect(said(s, -> { bus(:k).mono.abs })).to(containers? ? eq('') : include("can't hear"))
  end

  it 'takes one channel, and is one undo step whatever the source' do
    s = set_up
    expect { run(s) { wire :"lead/lp4/cutoff", bus(:k), 1.oct } }.to raise_error(ArgumentError, /a knob is one channel, and this source has 2: give one, or \.mono/)
    expect { run(s) { wire :"lead/lp4/cutoff", bus(:k).at(400.hz..1600.hz) } }.to raise_error(ArgumentError, /this source has 2: give one/)
    [-> { bus(:k)[0] }, -> { 3.hz.lfo.peaks }, -> { 3.hz.lfo.pan(0.3)[0] }, -> { channels(3.hz.lfo) }].each do |src|
      said(s, src)
      expect(s.knob_named(cut).cables.length).to eq(1)
      run(s) { undo }
      s.process_buffer
      expect(s.knob_named(cut).cables).to be_empty
    end
  end

  it 'gives an example that works, and no number of his', map_nodes: 'containers need no example' do
    ["said for his own number", :"lead/lp4/cutoff", "for one he never typed", :"lead/lp4/resonance"].each_slice(2) do |what, path|
      expect(said(set_up, -> { bus(:k).mono.abs }, 0.3, path: path)).to end_with("around the number there, as in lp4(bus(:k).mono.abs.around(400, 1.oct)).\n"), what
    end
    expect(said(set_up(inst: MB::Sound::L.inst.init), -> { 3.hz.lfo.duck(:k) }, 1.oct, path: :"lead/cutoff")).to include('as in lp4(bus(:k).mono.abs.around(400, 1.oct))')
    out = heard(set_up { |c| c.hz.saw.lp4(MB::Sound.bus(:k).mono.abs.around(400, 1.oct)) * c.amp_env })
    expect(moved(out, heard(set_up))).to be > 0.01
  end

  it 'says where the track would wait for itself, and which name nobody has' do
    s = set_up
    if containers?
      run(s) { feed :lead, :grp, -6.db }
      expect { said(s, -> { bus(:grp).mono.abs }) }.to raise_error(ArgumentError, /:lead would wait for :grp, which depends on :lead \(a loop\)/)
      next expect(said(s, -> { bus(:nosuch).mono.abs })).to end_with("(No track or bus is called :nosuch.)\n")
    end
    expect(said(s, -> { bus(:lead).mono.abs })).to end_with(":lead is part of what it reads, so in its own code that is a loop too.\n")
    run(s) { feed :lead, :grp, -6.db }
    expect(said(s, -> { bus(:grp).mono.abs })).to include('a loop too')
    expect(said(s, -> { bus(:nosuch).mono.abs })).to end_with("(No track or bus is called :nosuch.)\n")
  end

  it 'loads a set with a bare channel, as before' do
    s = set_up
    said(s, -> { bus(:k)[0] }, 1.oct)
    text = run(s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'saved') }
    loaded = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    @sessions << loaded
    expect { MB::Sound::GraphIO.load(text, session: loaded) }.to output(containers? ? '' : /can't hear :k yet/).to_stderr
    expect(loaded.knob_named(cut).cables.length).to eq(1)
  end

  it 'says it once, and once as a set with the line loads, which plays on' do
    s = set_up
    expect(said(s, -> { bus(:k).mono.abs }).lines.length).to eq(containers? ? 0 : 1)
    expect { heard(s) }.not_to output.to_stderr
    text = nil
    expect { text = run(s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'saved') } }.not_to output.to_stderr
    expect(text).to include('wire :"lead/lp4/cutoff", bus(:k).mono.abs, 4.0.oct')
    loaded = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    @sessions << loaded
    expect { MB::Sound::GraphIO.load(text, session: loaded) }.to output(containers? ? '' : /\Awire :"lead\/lp4\/cutoff" can't hear :k yet: [^\n]*\n\z/).to_stderr
    expect(loaded.knob_named(cut).cables.map(&:name)).to eq([:abs])
    expect { heard(loaded) }.not_to output.to_stderr
  end

  it 'says it as a scheduled line runs, off the audio thread' do
    s = set_up
    expect { run(s) { at_bar(2) { wire :"lead/lp4/cutoff", bus(:nosuch).mono.abs, 1.oct } }; heard(s, 700) }.to output(/\Awire [^\n]*\n\z/).to_stderr
    allow(s).to receive(:realtime?).and_return(true)
    expect { s.with_render_lock { run(s) { wire :"lead/lp4/cutoff", bus(:nosuch).mono.abs, 1.oct } } }.not_to output.to_stderr
  end
end

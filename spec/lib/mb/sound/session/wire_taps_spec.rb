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
    'one channel' => -> { bus(:k)[0].abs },
    'a node inside a track' => -> { bus(:k, only: :hit).abs },
    'the master' => -> { bus(:master).mono.abs },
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

  it 'refuses a source of several channels' do
    expect { run(set_up) { wire :"lead/lp4/cutoff", bus(:k), 1.oct } }.to raise_error(ArgumentError, /a knob is one channel, and this source has 2: give one, or \.mono/)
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
      expect(said(s, -> { bus(:k).mono.abs }, 3.db, path: :"lead/filter/drive")).to include("in :lead's code (ruby :lead prints it) in place of 0:")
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

    it 'leaves it out where the source has no Ruby' do
      made = eval('->(x) { x }') # rubocop:disable Style/EvalWithLocation
      expect(said(set_up, -> { bus(:k).mono.abs.proc(&made) })).to end_with("A track's own code hears it.\n")
    end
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

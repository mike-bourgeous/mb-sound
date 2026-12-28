require 'mb/sound/help'
require 'stringio'

# The maintainer's Linux test of live knobs M2/M3 (2026-12-19), its
# Session-side notes: each example the console lines that found it, on an
# offline Session (no MIDI ports, no audio device), failing before its fix.
RSpec.describe('live knobs: the Linux test, Session side', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    allow(MB::Sound).to receive(:live?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    # (no MIDI ports here: live input never opens)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << s
    s
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }
  def render(s, seconds) = (seconds * 48000 / 800).ceil.times { s.process_buffer(800) }
  def value(s, path) = s.knob_named(path)&.value

  # The output's peak over +seconds+.
  def peak(s, seconds)
    (seconds * 48000 / 800).ceil.times.map { s.process_buffer(800).map { |c| c.abs.max }.max }.max
  end

  # What the block printed to $stdout and $stderr (live errors, warnings).
  def said
    out = StringIO.new
    was = [$stdout, $stderr]
    $stdout = $stderr = out
    yield
    out.string
  ensure
    $stdout, $stderr = was
  end

  describe 'track :x, <a different patch> (note 3)' do
    # jungle_keys and acid both build a v.env: its cells are :"lead/env/..."
    # under either instrument.
    it 'starts a designed track\'s inner numbers at the new instrument\'s values, and undo brings the old ones back' do
      s = session
      run(s, 'track :lead, L.inst.jungle_keys')
      run(s, 'design :lead')
      render(s, 0.2)
      run(s, 'turn :"lead/env/attack", 6.29')
      run(s, 'turn :"lead/env/sustain", 0.67')
      render(s, 0.2)
      expect(value(s, :"lead/env/attack")).to eq(6.29)

      said { run(s, 'track :lead, L.inst.acid') }
      render(s, 4.5) # (a playing track's new instrument lands at its launch point)
      # (acid's own: v.env(0.002, 0.671, 0.5, 0.008, ...))
      expect(value(s, :"lead/env/attack")).to be_within(1e-9).of(0.002)
      expect(value(s, :"lead/env/decay")).to be_within(1e-9).of(0.671)
      expect(value(s, :"lead/env/sustain")).to eq(0.5)
      expect(value(s, :"lead/env/release")).to be_within(1e-9).of(0.008)
      expect(s.container?(:lead).knobs.select { |k| k.cell && k.edited? }.map(&:name)).to eq([])

      said { run(s, 'undo') }
      render(s, 4.5)
      expect(value(s, :"lead/env/attack")).to eq(6.29)
      expect(value(s, :"lead/env/sustain")).to eq(0.67)
    end

    it 'starts a stopped track\'s inner numbers at the new instrument\'s values at once, one undo step' do
      s = session
      run(s, 'track :lead, L.inst.jungle_keys')
      run(s, 'design :lead')
      render(s, 0.2)
      run(s, 'turn :"lead/env/attack", 6.29')
      run(s, 'bg :hum, 55.hz.sine.at(-40.db)') # (the timeline runs on, so undo lands)
      said { run(s, 'stop :lead, fade: 0') }
      render(s, 0.2)
      expect(value(s, :"lead/env/attack")).to eq(6.29)
      expect(s.playing_after_queue?(:lead)).to eq(false)

      said { run(s, 'track :lead, L.inst.acid') }
      render(s, 0.1)
      expect(value(s, :"lead/env/attack")).to be_within(1e-9).of(0.002)
      expect(value(s, :"lead/env/decay")).to be_within(1e-9).of(0.671)
      expect(s.container?(:lead).knobs.select { |k| k.cell && k.edited? }.map(&:name)).to eq([])

      said { run(s, 'undo') }
      render(s, 4.5) # (an undo's knob values land at the next bar)
      expect(value(s, :"lead/env/attack")).to eq(6.29)
      expect(s.arrangement.tracks[:lead].patch.then { |p| MB::Sound::Arrangement::InstrumentPatch.entry_of(p)&.name }).to eq(:jungle_keys)
    end

    it 'keeps a turned named node\'s value when the same code runs again (answer 4)' do
      s = session
      code = 'track :lead, seq(A2, C3).n8.loop do |v| v.hz.saw.lp4(900).named(:filter) * v.env(0.01, 0.2, 0.5, 0.1) * 0.3 end'
      run(s, code)
      run(s, 'design :lead')
      render(s, 0.2)
      run(s, 'turn :"lead/filter/cutoff", 1500')
      render(s, 0.2)
      said { run(s, code) }
      render(s, 4.5)
      expect(value(s, :"lead/filter/cutoff")).to eq(1500)
    end
  end

  describe 'arm and design\'s preview note (note 2)' do
    it 'stops the preview when a designed track is armed, one undo step' do
      s = session
      run(s, 'track :lead, L.inst.jungle_keys')
      run(s, 'design :lead')
      expect(peak(s, 1)).to be > 0.01
      out = said { run(s, 'arm :lead') }
      expect(out).to include('arm :lead: design\'s preview (a plucked figure in C major) stops')
      expect(s.arrangement.clip_playing?(:lead)).to eq(false)
      expect(s.arrangement.resting?(:lead)).to eq(true) # (its synth stays, for the keys)
      render(s, 3) # (it rings out)
      expect(peak(s, 1)).to be < 1e-3 # (-60 dB: a tail's last)
      expect(s.arrangement.armed.keys).to eq([:lead])

      said { run(s, 'undo') }
      render(s, 4.5)
      expect(s.arrangement.armed).to eq({})
      expect(peak(s, 1)).to be > 0.01
    end

    it 'stops it on a track armed before design (his order: arm, design, arm)' do
      s = session
      run(s, 'track :lead, L.inst.jungle_keys')
      run(s, 'arm :lead')
      run(s, 'design :lead')
      expect(peak(s, 1)).to be > 0.01
      out = said { run(s, 'arm :lead') }
      expect(out).to include('already armed', 'design\'s preview (a plucked figure in C major) stops')
      render(s, 3)
      expect(peak(s, 1)).to be < 1e-3 # (-60 dB: a tail's last)
      expect(s.players.keys).to eq([:lead])
      expect(s.arrangement.resting?(:lead)).to eq(true) # (its synth, for the keys)
    end

    it 'leaves a track\'s own clip playing' do
      s = session
      run(s, 'track :lead, L.inst.jungle_keys')
      run(s, 'design :lead, seq(C4, E4).n4.loop')
      out = said { run(s, 'arm :lead') }
      expect(out).not_to include('stops')
      render(s, 1)
      expect(s.playing_after_queue?(:lead)).to eq(true)
      expect(peak(s, 1)).to be > 0.01
    end
  end

  # His sequence from the take, offline: what kept sounding was design's
  # preview clip on :lead (players: `lead: "lead: seq"`), through acid
  # with jungle_keys' env carried; `bg :lead, seq(R).loop` stopped it.
  it 'leaves nothing sounding after his swap, design, arm/disarm/arm (note 4)' do
    s = session
    run(s, 'track :lead, L.inst.jungle_keys')
    run(s, 'arm :lead')
    run(s, 'design :lead')
    render(s, 0.5)
    run(s, 'turn :"lead/env/attack", 6.29')
    run(s, 'turn :"lead/env/sustain", 0.67')
    render(s, 0.5)
    said {
      run(s, 'track :lead, L.inst.acid')
      run(s, 'design :lead')
      run(s, 'arm :lead')
      run(s, 'disarm :lead')
      run(s, 'arm :lead')
    }
    render(s, 8) # (acid lands at the next bar; the preview rings out)
    expect(peak(s, 2)).to be < 1e-3
    # (both causes gone: the preview stopped when the track was armed
    # (note 2), and acid's own env, sustain 0, would have let its tied G4s
    # fall silent anyway (note 3); with jungle_keys' attack 6.29 and
    # sustain 0.67 carried, they held a near-pure 392 Hz)
    expect(s.arrangement.clip_playing?(:lead)).to eq(false) # (its synth waits for the keys)
    expect(value(s, :"lead/env/attack")).to be_within(1e-9).of(0.002)
  end

  describe 'arm with no such track (note 12)' do
    it 'makes no track and names what does' do
      s = session
      out = said { run(s, 'arm :lead') }
      expect(out).to include('No track :lead to record into', 'arm doesn\'t make tracks: track :lead, ... makes one, or design :lead (on the init voice)')
      expect(s.arrangement.tracks).to eq({})
    end

    it 'suggests a track by its spelling' do
      s = session
      run(s, 'track :lead, L.inst.jungle_keys')
      out = said { run(s, 'arm :leed') }
      expect(out).to include('(tracks: :lead)', 'Did you mean?  :lead')
      expect(s.arrangement.tracks.keys).to eq([:lead])
    end

    it 'has design say plainly that it makes a new init-voice track' do
      s = session
      r = run(s, 'design :h')
      expect(r.to_s).to start_with('design :h: no track :h, so this designs a new init voice, plays')
      said { run(s, 'stop :h, fade: 0') }
    end
  end

  describe 'arm with a MIDI input\'s name where a track goes (note 14)' do
    def fake_inputs(*names)
      row = ->(name) { MB::Sound::MIDI::Ports.send(:rows, [name], :alsa, :in).first }
      allow(MB::Sound::MIDI::Ports).to receive(:list).with(:in).and_return(names.map(&row))
    end

    it 'suggests input:' do
      s = session
      fake_inputs('Midi Through:Midi Through Port-0 14:0', 'mioXL:mioXL Korg KRONOS 20:1')
      run(s, 'track :pad, L.inst.jungle_keys')
      out = said { run(s, "arm :pad, 'mioXL Korg KRONOS'") }
      expect(out).to include('"mioXL Korg KRONOS" names a MIDI input, not a track', '(arm :pad, input: "mioXL Korg KRONOS")')
      expect(s.arrangement.armed).to eq({})
    end

    it 'says No track for a String naming no input' do
      s = session
      fake_inputs('Midi Through:Midi Through Port-0 14:0')
      run(s, 'track :pad, L.inst.jungle_keys')
      out = said { run(s, "arm :pad, 'KRONOS'") }
      expect(out).to include('No track "KRONOS"')
      expect(out).not_to include('input:')
    end
  end

  # His `preset :m2_try` at the end of the take: the load re-ran the
  # designed track's code in the same console, and the container still
  # held jungle_keys' cells from before acid replaced it.
  it 'lists only the knobs the session still has when a saved set re-runs a track (preset :m2_try)' do
    dir = File.dirname(tmp_path('presets/x'))
    FileUtils.mkdir_p(dir)
    allow(MB::Sound::GraphIO).to receive(:presets_dir).and_return(dir)
    allow(MB::Sound::GraphIO).to receive(:user_presets_dir).and_return(dir)
    MB::Sound::Library.reload!

    s = session
    said { run(s, 'track :lead, L.inst.jungle_keys') }
    run(s, 'design :lead')
    render(s, 0.5)
    run(s, 'turn :"lead/sine[1]/phase_mod/env/attack", 8.33486')
    run(s, 'turn :"lead/decay", 15.025')
    render(s, 0.5)
    said { run(s, 'track :lead, L.inst.acid') }
    render(s, 4.5)
    said { run(s, 'design :lead') }
    render(s, 0.5)
    run(s, 'turn :"lead/saw/phase", 0.01514')
    render(s, 4.5)
    said { run(s, 'save :m2_try, set') }
    # (bar doesn't read the saw's start phase, a knob without a bind since
    # live knobs M5: the swap drops it, as it drops
    # every knob the new patch doesn't read (knobs fixes 3, cause O; before,
    # bind's test build had put it among the build knobs every patch
    # counted as read, so it stayed), and the set puts it back at its value)
    swap = said { run(s, 'track :lead, L.inst.bar') }
    expect(swap).to include(':"lead/saw/phase"')
    render(s, 4.5)

    out = said { run(s, 'preset :m2_try') }
    expect(s.knob_named(:"lead/saw/phase").value).to eq(0.01514)
    expect(out).not_to include('env[1]')
    expect(out).not_to include('amp_env')
  end
end

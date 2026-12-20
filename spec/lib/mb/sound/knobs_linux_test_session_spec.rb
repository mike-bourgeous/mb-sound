require 'mb/sound/help'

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

  # What the block printed to $stdout and warned.
  def said
    lines = []
    allow($stdout).to receive(:puts) { |*l| lines.concat(l.flatten.map(&:to_s)) }
    allow_any_instance_of(Object).to receive(:warn) { |_, *l| lines.concat(l.map(&:to_s)) }
    yield
    lines.join("\n")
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
      # (acid's own: v.env(0.002, 3.5, 0.0, 0.008, ...))
      expect(value(s, :"lead/env/attack")).to be_within(1e-9).of(0.002)
      expect(value(s, :"lead/env/decay")).to be_within(1e-9).of(3.5)
      expect(value(s, :"lead/env/sustain")).to eq(0)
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
      expect(value(s, :"lead/env/decay")).to be_within(1e-9).of(3.5)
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
end

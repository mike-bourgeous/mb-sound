# Knobs fix round 2, the panel half (his hardware test of live knobs M4,
# 2026-12-20, note 4): after `track :lead, L.inst.acid` replaced
# jungle_keys the KRONOS's sliders turned nothing.  The controller
# layer's column cache was keyed on the knob count, which stayed the same
# across the swap.  Offline Sessions, a fake KRONOS input.  Since live knobs
# M5 the columns are a page's, ENV until another is picked.
RSpec.describe('knobs fix round 2: panel columns follow the track', :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:kronos) { MB::Sound::Controls::Profile.kronos_127 }

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound::UI::Design.close if defined?(MB::Sound::UI::Design)
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                               channels: 1, master_gain: 1, realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def run(s, code)
    MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }.tap { render(s, 3200) }
  end

  def render(s, frames) = (frames / 800).times { s.process_buffer(800) }

  # (the profile's slider 5 is silent; its knob 5 is on the same column)
  def slots(s) = (1..8).map { |i| s.controls.slot_of('KRONOS', i == 5 ? :knob5 : :"slider#{i}")&.to_s&.delete_prefix('lead/') }

  # ENV on each instrument, by hand.
  ENV_OF = {
    jungle_keys: %w[sine[1]/phase_mod/env/attack sine[1]/phase_mod/env/decay sine[1]/phase_mod/env/sustain sine[1]/phase_mod/env/release amp_env/attack decay amp_env/sustain amp_env/release],
    acid: %w[diode/cutoff/acid_env/attack diode/cutoff/acid_env/decay diode/cutoff/acid_env/sustain diode/cutoff/acid_env/release env/attack env/decay env/sustain env/release],
    init: %w[filter/cutoff/env/attack fdecay filter/cutoff/env/sustain release attack decay sustain release],
  }.freeze

  # Sweeps slider 1 from the bottom to +value+ on the fake KRONOS input
  # (through the knob's position, so pickup takes it) and renders it in.
  def slide(s, value)
    a = kronos.control(:slider1).address
    events = (0..20).flat_map { |i| a.messages(value * i / 20.0).map { |b| ev.parse(b, time: 0.01r + i * 0.005r) } }
    s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    render(s, 4800)
  end

  it 'turns the same column after one instrument replaces another with as many knobs' do
    # (the case his swap hit: the same count.  Which two have it changes with
    # every number that becomes a knob, so knobs of no track make up what the
    # second has fewer)
    few = session.tap { |x| run(x, 'track :lead, seq(R).loop, L.inst.acid') }.knobs.length
    s = session
    run(s, 'track :lead, seq(R).loop, L.inst.jungle_keys')
    s.controls.device('KRONOS', profile: kronos, follow: :lead)
    expect(slots(s)).to eq(ENV_OF[:jungle_keys])
    count = s.knobs.length

    expect(count).to be >= few
    run(s, "track :lead, seq(R).loop, L.inst.acid; #{count - few}.times { |i| knob :\"other/k\#{i}\", 0.5 }")
    expect(s.knobs.length).to eq(count)
    expect(slots(s)).to eq(ENV_OF[:acid])

    k = s.knob_named(:"lead/diode/cutoff/acid_env/attack")
    was = k.value
    slide(s, 0.9)
    expect(k.value).not_to eq(was)
    render(s, 24_000) # (the knob glides to it)
    expect(k.spec.position(k.value).to_f).to be_within(0.02).of(0.9)
  end

  it 'looks again after a redefinition, an undo, a redo, and design' do
    s = session
    run(s, 'track :lead, seq(R).loop, L.inst.jungle_keys')
    s.controls.device('KRONOS', profile: kronos, follow: :lead)
    steps = {
      'track :lead, seq(R).loop, L.inst.acid' => :acid,
      'undo' => :jungle_keys,
      'redo!' => :acid,
      'design :lead' => :acid,
      'track :lead, :init' => :init,
      'turn :"lead/sync", 1' => :init,
      'track :lead, seq(R).loop, L.inst.jungle_keys' => :jungle_keys,
    }
    steps.each do |code, inst|
      slots(s) # (the cache filled before the step)
      run(s, code)
      render(s, 96_000) # (it plays since `design`: past the launch point)
      expect(slots(s)).to eq(ENV_OF[inst]), "after #{code.inspect}: #{slots(s).inspect}"
    end
  end
end

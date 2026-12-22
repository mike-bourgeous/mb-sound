# Knobs fix round 2, the panel half (his hardware test of live knobs M4,
# 2026-12-20, note 4): after `track :lead, L.inst.acid` replaced
# jungle_keys the KRONOS's sliders turned nothing.  The controller
# layer's column cache was keyed on the knob count, which stayed the same
# across the swap.  Offline Sessions, a fake KRONOS input.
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

  def slots(s) = (1..4).map { |i| s.controls.slot_of('KRONOS', :"slider#{i}") }

  # The panel's columns as the track's knobs say they should be.
  def expected(s, t) = s.controls.send(:panel_knobs, t).first(4).then { |l| l + [nil] * (4 - l.length) }

  # Sweeps slider 1 from the bottom to +value+ on the fake KRONOS input
  # (through the knob's position, so pickup takes it) and renders it in.
  def slide(s, value)
    a = kronos.control(:slider1).address
    events = (0..20).flat_map { |i| a.messages(value * i / 20.0).map { |b| ev.parse(b, time: 0.01r + i * 0.005r) } }
    s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    render(s, 4800)
  end

  it 'turns the new first knob after one instrument replaces another with as many knobs' do
    s = session
    run(s, 'track :lead, seq(R).loop, L.inst.cheby_bass')
    s.controls.device('KRONOS', profile: kronos, follow: :lead)
    expect(slots(s).first).to eq(:"lead/drive")
    count = s.knobs.length

    run(s, 'track :lead, seq(R).loop, L.inst.ring_mod_bell')
    expect(s.knobs.length).to eq(count) # (the case his swap hit, jungle_keys to acid then: the same count)
    pad = expected(s, :lead)
    expect(pad.first).not_to be_nil
    expect(slots(s)).to eq(pad)

    k = s.knob_named(pad.first)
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
    steps = [
      'track :lead, seq(R).loop, L.inst.acid',
      'undo',
      'redo!',
      'design :lead',
      'track :lead, :init',
      'design :lead',
      'track :lead, seq(R).loop, L.inst.jungle_keys',
    ]
    steps.each do |code|
      slots(s) # (the cache filled before the step)
      run(s, code)
      expect(slots(s)).to eq(expected(s, :lead)), "after #{code.inspect}"
    end
  end
end

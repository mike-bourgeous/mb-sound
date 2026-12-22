require 'mb/sound/help'

# `learn` says what it caught or passed by (his answer before live knobs
# M4, 2026-12-19: "`learn` prompts 'move a control' and names what it
# caught or ignored"): the device, the control, its address, and the knob a
# control it took over moved until then; a play control or a pitch bend
# moved while a learn waits is said once a learn, not once a device.
# Offline Sessions, no MIDI ports: a device's input is a list of events.
RSpec.describe('live knobs: what learn says', :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:kronos) { MB::Sound::Controls::Profile.kronos_127 }

  before do
    @sessions = []
    allow(MB::Sound).to receive(:attach_live_midi).and_raise(RuntimeError, 'no port here')
  end

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << s
    @said = []
    allow(s).to receive(:controls_say) { |t| @said << t }
    s
  end

  def sent(address, value, time) = address.messages(value).map { |bytes| ev.parse(bytes, time: time.to_r) }
  def device_input(*events) = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.flatten))
  def render(s, frames) = (frames / 800).times { s.process_buffer(800) }
  def cc(n) = MB::Sound::Controls::Address.new(kind: :cc, number: n)

  it 'names the device, the control, and its address it caught' do
    s = session
    s.knob(:x, 0.5, smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    s.learn(:x)
    s.midi_in('KRONOS').input = device_input(sent(kronos.control(:knob3).address, 0.7, 0.01))
    render(s, 4800)
    expect(@said).to eq(['learned :x: KRONOS knob 3 (cc 79)'])
    expect(s.controls.binding(:x).to_ruby).to eq('assign :x, cc: 79, input: "KRONOS"')
  end

  it 'names a controller on the default input by its address' do
    s = session
    s.knob(:x, 0.5, smooth: 0)
    s.midi_in(nil)
    s.learn(:x)
    s.midi_in(nil).input = device_input(sent(cc(20), 0.7, 0.01))
    render(s, 4800)
    expect(@said).to eq(['learned :x: cc 20 (ch 1) on the default input'])
  end

  it 'says which knob a control it took over moved until now' do
    s = session
    s.knob(:x, 0.5, smooth: 0)
    s.knob(:y, 0.5, smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    s.assign(:y, cc(79), input: 'KRONOS')
    s.learn(:x)
    s.midi_in('KRONOS').input = device_input(sent(kronos.control(:knob3).address, 0.7, 0.01))
    render(s, 4800)
    expect(@said).to eq(['learned :x: KRONOS knob 3 (cc 79), which moved :y until now'])
    expect(s.controls.bindings.map(&:target)).to eq([:x])
  end

  it 'says a play control it passes by again at the next learn' do
    s = session
    s.knob(:x, 0.5, smooth: 0)
    s.knob(:y, 0.5, smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    sw1 = kronos.control(:sw1).address
    s.learn(:x)
    s.midi_in('KRONOS').input = device_input(sent(sw1, 1.0, 0.01), sent(sw1, 0.0, 0.02), sent(kronos.control(:knob1).address, 0.3, 0.03), sent(sw1, 1.0, 0.3))
    render(s, 4800)
    s.learn(:y)
    render(s, 19200)
    line = 'SW1 is a play control on KRONOS, so learn passes it by; surface "KRONOS", roles: { sw1: :panel } makes it learnable'
    expect(@said).to eq([line, 'learned :x: KRONOS knob 1 (cc 74)', line])
    expect(s.controls.learning).to eq(:y)
  end

  it 'says a pitch bend on the default input passes by' do
    s = session
    s.knob(:x, 0.5, smooth: 0)
    s.midi_in(nil)
    s.learn(:x)
    s.midi_in(nil).input = device_input(ev.parse([0xe0, 0, 80], time: 0.01r), ev.parse([0xe0, 0, 90], time: 0.02r))
    render(s, 4800)
    expect(@said).to eq(['pitch bend on the default input plays the notes, so learn passes it by (it takes knobs, sliders, faders, and switches)'])
    expect(s.controls.learning).to eq(:x)
  end
end

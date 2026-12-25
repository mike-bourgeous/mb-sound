# A loaded set opens the MIDI inputs its bindings name (BoundInputs), so a fader
# taught before turns its knob without an `arm` or a `learn` first.  No real
# device: which ports are there and what opening one gives are made up here.
RSpec.describe(MB::Sound::BoundInputs, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }

  before do
    @sessions = []
    @ports = ['KRONOS']
    @opened = []
    @default = MB::Sound::Session.instance_variable_get(:@default)
    allow(MB::Sound).to receive(:live?).and_return(true)
    allow(MB::Sound::Internal).to receive(:detect_output).and_return(:device)
    @said = []
    allow(MB::Sound::Internal).to receive(:console_puts) { |t| @said << t if t.start_with?('MIDI for') }
    allow(MB::Sound).to receive(:midi_source_there?) { |n| @ports.include?(n) }
    allow(MB::Sound).to receive(:attach_live_midi) { |s, name = nil, **|
      @opened << name
      s.midi_in(name).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.cc_raw(22, 0, time: 0.02r), ev.cc_raw(22, 127, time: 0.04r)))
    }
    @file = File.join(Dir.mktmpdir, "taught#{MB::Sound::GraphIO::EXTENSION}")
    s = session
    run(s) { knob :cut, 0.0, range: 0..1, smooth: 0; assign :cut, cc: 22, input: 'KRONOS' }
    File.write(@file, run(s) { MB::Sound::GraphIO.dump(s.arrangement) })
    @said.clear
  end

  after do
    MB::Sound.instance_variable_get(:@bound_inputs_waiting)&.stop
    MB::Sound.instance_variable_set(:@bound_inputs_waiting, nil)
    MB::Sound::Session.instance_variable_set(:@default, @default)
    @sessions.each(&:close)
    FileUtils.rm_rf(File.dirname(@file))
    MB::Sound.rewind
  end

  # The console's own session.
  def session
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800).tap { |s|
      @sessions << s
      MB::Sound::Session.instance_variable_set(:@default, s)
    }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
  def load = expect { MB::Sound.preset(@file) }.to(output(/Loaded set/).to_stdout)
  def waiting = MB::Sound.instance_variable_get(:@bound_inputs_waiting)

  it 'opens them, says so once, and the fader turns the knob' do
    s = session
    load
    expect(@opened).to eq(['KRONOS'])
    expect(@said).to eq(['MIDI for the set\'s knobs: opened "KRONOS"'])
    4.times { s.process_buffer }
    expect(s.knob_named(:cut).value).to eq(1.0)
    load # (it is open already)
    expect(@opened.length).to eq(1)
    expect(@said.length).to eq(1)
    expect(waiting).to be_nil
  end

  it 'waits for one that isn\'t there, and opens it when it is' do
    @ports = []
    s = session
    load
    expect(@opened).to eq([])
    expect(@said).to eq(['MIDI for the set\'s knobs: "KRONOS" isn\'t here yet and will be opened when it is'])
    expect(waiting.poll).to be(true)
    expect(@said.length).to eq(1)
    @ports = ['KRONOS']
    expect(waiting.poll).to be(false)
    expect(@opened).to eq(['KRONOS'])
    expect(@said.last).to eq('MIDI for the set\'s knobs: opened "KRONOS"')
    4.times { s.process_buffer }
    expect(s.knob_named(:cut).value).to eq(1.0)
  end

  it 'waits no longer for what is unlearned, or once the session closed' do
    @ports = []
    s = session
    load
    w = waiting
    run(s) { unassign :cut }
    @ports = ['KRONOS']
    expect(w.poll).to be(false)
    s = session
    @ports = []
    load
    s.close
    @ports = ['KRONOS']
    expect(waiting.poll).to be(false)
    expect(@opened).to eq([])
  end

  it 'opens none in a script, a render\'s or sandbox\'s session, a replay, or without a device' do
    session
    allow(MB::Sound).to receive(:live?).and_return(false)
    load
    allow(MB::Sound).to receive(:live?).and_return(true)

    allow(MB::Sound::Internal).to receive(:detect_output).and_return(:null)
    session
    load
    allow(MB::Sound::Internal).to receive(:detect_output).and_return(:device)

    console = MB::Sound::Session.existing
    other = session
    MB::Sound::Session.instance_variable_set(:@default, console)
    expect { MB::Sound.preset(@file, session: other) }.to output(/Loaded set/).to_stdout

    s = session
    s.replay_midi!
    load
    expect(@opened).to eq([])
    expect(waiting).to be_nil
  end

  it 'opens them on another thread for a preset in a scheduled block, with audio waiting for this one' do
    s = session
    by = Thread::Queue.new
    allow(MB::Sound).to receive(:attach_live_midi) { |_s, name = nil, **| s.midi_in(name).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new([])); by << [name, s.render_lock_owned?] }
    file = @file
    run(s) { bg :x, 100.hz.sine.at(0.1), on: :now; at_bar(1, beat: 2) { preset file } }
    expect { 400.times { s.process_buffer } }.to output(/Loaded set/).to_stdout
    expect(by.pop(timeout: 5)).to eq(['KRONOS', false])
  end

  it 'opens a port once, however many ask for it at a time' do
    allow(MB::Sound).to receive(:attach_live_midi).and_call_original
    allow(MB::Sound).to receive(:midi_choice_note)
    made = 0
    fake = Class.new(MIDIListSource) do
      attr_accessor :output

      def closed? = false
      def input = nil
      def close = nil
    end
    allow(MB::Sound::MIDI::LiveSource).to receive(:new) {
      made += 1
      sleep 0.05
      fake.new([])
    }
    was = MB::Sound.instance_variable_get(:@live_midi_streams)
    MB::Sound.instance_variable_set(:@live_midi_streams, nil)
    s = session
    Array.new(3) { Thread.new { MB::Sound.send(:attach_live_midi, s, 'KRONOS', latency: false) } }.each(&:join)
    expect(made).to eq(1)
  ensure
    MB::Sound.instance_variable_set(:@live_midi_streams, was)
  end
end

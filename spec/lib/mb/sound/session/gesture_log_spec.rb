# The raw steps of what a hand played outlast the journal, which keeps its
# newest entries only (takes-keep-1).
RSpec.describe(MB::Sound::Session::Gestures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true) }
  after { session.close; MB::Sound.rewind }

  it 'keeps the first gestures of an evening in the take after the journal has forgotten them' do
    stub_const('MB::Sound::Session::Journal::DEFAULT_LIMIT', 40)
    take = MB::Sound::Take.new(session: session)
    MB::Sound::Session.with_context(session: session) do
      session.knob(:cut, 0.5)
      session.add(session.knobs[:cut] * 0.1, name: :a, on: :now)
      5.times { |i| session.process_buffer; session.preview_turn(:cut, 0.5 + i * 0.05) }
      take.line(session.gesture_line(:cut), MB::Sound::Take.console_binding)
      session.process_buffer
      kept = take.gestures
      expect(kept.length).to eq(1)
      60.times { session.turn(:cut, 0.3); session.process_buffer }
      expect(session.journal.changes.none? { |e| e.data[:raw] }).to eq(true)
      expect(take.gestures).to eq(kept)
      expect(take.to_ruby).to include('r.gestures [')
      expect(session.smooth_gesture(:cut)).to be_truthy
      expect(take.gestures).to eq([])
    end
  end
end

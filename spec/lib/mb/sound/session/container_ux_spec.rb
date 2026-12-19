# Live knobs M1a's UX test (standing in for the maintainer's hands): its
# bugs and small frictions, each as the console lines that found it.
RSpec.describe('live knobs M1a at the console', :aggregate_failures) do
  UX_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop.named(:riff)

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A Session with design :lead on the init voice playing UX_RIFF.
  def designed
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    @sessions << s
    run(s) { design :lead, UX_RIFF }
    4.times { s.process_buffer }
    s
  end

  # A Session as the console has it (players typed there are containers).
  def live_session
    allow(MB::Sound).to receive(:live?).and_return(true)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    @sessions << s
    s
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # What the block printed to $stdout and warned.
  def said
    lines = []
    allow($stdout).to receive(:puts) { |*l| lines.concat(l.flatten.map(&:to_s)) }
    allow_any_instance_of(Object).to receive(:warn) { |_, *l| lines.concat(l.map(&:to_s)) }
    yield
    lines.join("\n")
  end

  describe 'bugs' do
    it 'prints the voice as Ruby after a build knob rebuilds it (no carried envelope state)' do
      s = designed
      run(s) { turn :"lead/sync", 1 }
      4.times { s.process_buffer }
      code = s.container?(:lead).to_ruby
      expect(code).not_to include('restore_state', 'FIXME')
      expect(code.index('env = v.env(')).to be < code.index('amp = v.amp_env(') # (the code's order, not the carry's)
    end
  end
end

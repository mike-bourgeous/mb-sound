# The shared settings every example and every file's before(:all) start
# from (spec/support/example_defaults.rb).
RSpec.describe(ExampleDefaults) do
  after { MB::Sound.rewind }

  it 'puts tuning, tempo, meter, key, master gain, seed, and smoothing back' do
    MB::Sound.tuning a4: 432
    MB::Sound.bpm 99
    MB::Sound.meter 3, 4
    MB::Sound::Session.default.master_gain = 0.5
    MB::Sound.seed(7)
    MB::Sound::Notes.control_smoothing = 0.5

    ExampleDefaults.reset

    expect(MB::Sound::Tuning.default.frequency_of(69)).to eq(440)
    t = MB::Sound::Sequence.transport
    expect([t.bpm, t.position, t.bar_length(0)]).to eq([120, 0, 1])
    expect(MB::Sound::Session.default.master_gain).to eq(MB::Sound::Session::DEFAULT_MASTER_GAIN)
    expect(MB::Sound.seed).to eq(MB::Sound::Internal.default_seed)
    expect(MB::Sound::Notes.control_smoothing).to eq(MB::Sound::Notes::CONTROL_SMOOTHING)
  end

  # batch55-fixes-1: pitch_spec left `tuning a4: 432` set, so
  # render_window_spec's song, rendered once in its before(:all), played at
  # 432 Hz while the sections its examples rendered played at 440 Hz (seed
  # 46309).  One process, two files in that order.
  it "resets them before a file's before(:all), after a file that left them changed" do
    dir = File.dirname(tmp_path('x'))
    # (tuning: the transport has its own guard, which fails an example
    # leaving it moved; support/transport_guard.rb)
    File.write(File.join(dir, 'a_spec.rb'), <<~RUBY)
      RSpec.describe('leaves settings changed') do
        it('changes them') { MB::Sound.tuning(a4: 432) }
      end
    RUBY
    File.write(File.join(dir, 'b_spec.rb'), <<~RUBY)
      RSpec.describe('renders once for the file') do
        before(:all) do
          @seen = MB::Sound::Tuning.default.frequency_of(69)
          MB::Sound.tuning(a4: 450)
        end
        # (a group's examples run before its nested groups, and each
        # example resets the settings: so no example here)
        context('in a nested group') do
          before(:all) { @nested = MB::Sound::Tuning.default.frequency_of(69) }
          it('starts from the defaults') { expect(@seen).to eq(440) }
          it("keeps what its parent's before(:all) set") { expect(@nested).to eq(450) }
        end
      end
    RUBY
    root = File.expand_path('..', __dir__)
    out = IO.popen(
      ['bundle', 'exec', 'rspec', '--order', 'defined', '--no-profile', File.join(dir, 'a_spec.rb'), File.join(dir, 'b_spec.rb')],
      chdir: root, err: [:child, :out], &:read
    )
    expect($?).to be_success, out
    expect(out).to include('3 examples, 0 failures')
  end
end

# A warm-up's sandbox builds into its own container (his hardware test of
# live knobs M4: `ruby :lead` after `design :lead` printed each init param
# twice, the second at a quarter or three quarters of its range).  The
# console warms each new graph in a sandbox Session (Warming#warm_round),
# whose knob copies Warming#warm_turns turns to those positions; the
# track's counted patch adopted what the sandbox built into the track's
# own container, so its entries held the sandbox's knobs beside the
# track's, and Container#to_ruby printed both.
RSpec.describe('a warm-up and the track\'s container', :aggregate_failures) do
  before { MB::Sound::Session::Warming.forget! }

  after do
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @session&.close
    MB::Sound::UI::Design.close if defined?(MB::Sound::UI::Design)
    MB::Sound.rewind
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  [true, false].each do |warm|
    it "keeps only the track's own knobs in its container (warm-ups #{warm ? 'on' : 'off'})" do
      allow(MB::Sound::UI).to receive(:show).and_return(nil)
      out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
      @session = s = MB::Sound::Session.new(output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 2, buffer_size: 256,
                                            realtime: false, raise_errors: true, master_gain: 1)
      s.warm_changes = warm
      MB::Sound::Session.instance_variable_set(:@default, s)
      run(s, 'design :lead')
      40.times { s.process_buffer }
      expect(s.warmed.map(&:name)).to include(:lead) if warm

      c = s.container_track(:lead)
      foreign = c.entries.reject { |_, e| e.knob.nil? || s.knob_named(e.knob.name).equal?(e.knob) }
      expect(foreign.keys).to eq([])

      text = MB::Sound::RecipeMethods::Named.text(:lead, s)
      names = text.scan(/^\s*(\w+) = param\(/).flatten
      expect(names.length).to eq(17) # (the init voice's params; level1 and level2 since K18)
      expect(names.tally.select { |_, n| n > 1 }).to eq({})
    end
  end
end

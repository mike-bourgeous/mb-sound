require_relative '../../../../support/ui_helpers'

# Console commands (ui, off, pane, layout), the prompt status, and Tab
# completion of session names.
RSpec.describe(MB::Sound::UI::UIMethods, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  describe '#ui' do
    around do |example|
      old = $stdout
      $stdout = StringIO.new
      example.run
    ensure
      MB::Sound::UI.off
      $stdout = old
    end

    it 'shows the default band, switches layouts in place, and turns off' do
      band = MB::Sound.ui.screen
      band.refresh
      expect(band).to be_a(MB::Sound::UI::Band)
      expect(band).to be_active
      expect(band.layout.name).to eq(:band)
      expect(band.position).to eq(:bottom) # the default (scrolled lines reach the terminal's scrollback)
      expect(MB::Sound.ui.screen).to equal(band) # `ui` again: the band on screen (through the facade)
      expect(MB::Sound.ui).to equal(MB::Sound::UI.facade)

      expect(MB::Sound.ui(:deck).screen).to equal(band)
      expect(band.layout.name).to eq(:deck)

      top = MB::Sound.ui(:mini, at: :top).screen
      expect(top).not_to equal(band)
      expect(band).not_to be_active
      expect(top.position).to eq(:top)

      expect(MB::Sound.ui(MB::Sound.off)).to be_nil
      expect(top).not_to be_active
      expect($stdout.string).to include("\e[?2026h\e7").and end_with("\e8")
    end

    it 'defines panes and layouts that the band picks up' do
      MB::Sound.ui(:mini)
      p = MB::Sound.pane(:hello, height: 1, rate: 20) { |c, s| c.puts ['hello ', :dim], [s&.stamp.to_s, :key] }
      expect(MB::Sound.pane(:hello)).to equal(p)
      l = MB::Sound.layout(:hi) { cols { pane :transport; pane :hello } }
      expect(MB::Sound.layout(:hi)).to equal(l)
      band = MB::Sound.ui(:hi).screen
      band.refresh
      expect(band.to_text).to include('hello')
    ensure
      ui.panes.delete(:hello)
      ui.layouts.delete(:hi)
    end
  end

  describe 'prompt status' do
    let(:output) { MB::Sound::NullOutput.new(channels: 2, sleep: false, buffer_size: 800) }
    let(:session) { MB::Sound::Session.new(output: output, realtime: false) }

    after do
      session.close
      MB::Sound.rewind
    end

    it 'shows recording and armed tracks and the scene, never the position or load (ux-1 item 5)' do
      MB::Sound::Session.with_context(session: session) do
        expect(ui.prompt_status).to be_nil
        session.add(220.hz.sine, name: :s)
        130.times { session.process_buffer }
        expect(ui.prompt_status).to be_nil # playing, but nothing a command set

        arr = session.arrangement
        arr.track(:lead) { |c| c.tone.saw * c.amp_env }
        arr.scene(:drop, s: :keep)
        arr.go(:drop, at: :now) rescue nil
        session.process_buffer
        allow(arr).to receive(:armed).and_return({ lead: true })
        allow(arr).to receive(:current_scene).and_return(:drop)
        expect(ui.prompt_status(color: false)).to eq('arm:lead drop')
        expect(ui.prompt_status).to eq("\1\e[33m\2arm:lead\1\e[0m\2 \1\e[36m\2drop\1\e[0m\2")
      end
    end
  end

  describe MB::Sound::UI::Completion do
    let(:output) { MB::Sound::NullOutput.new(channels: 2, sleep: false, buffer_size: 800) }
    let(:session) { MB::Sound::Session.new(output: output, realtime: false) }

    after do
      session.close
      MB::Sound.rewind
    end

    it 'completes the names a command takes' do
      session.knob(:cut, 800, range: 100..8000)
      session.knob(:crush, 0.5)
      arr = session.arrangement
      arr.track(:bass) { |c| c.tone.saw * c.amp_env }
      arr.scene(:drop, bass: MB::Sound.seq(MB::Sound::A2).n4.loop)
      arr.scene(:dub, bass: nil)

      c = described_class
      expect(c.names_for(':d', 'go :d', session)).to eq([':drop', ':dub'])
      expect(c.names_for('', 'go ', session)).to eq([':drop', ':dub'])
      expect(c.names_for(':c', 'turn :c', session)).to eq([':crush', ':cut'])
      expect(c.names_for(':c', 'turn(:c', session)).to eq([':crush', ':cut'])
      expect(c.names_for(':b', 'mute :pad, :b', session)).to eq([':bass'])
      expect(c.names_for(':d', 'ui :d', session)).to eq([':deck'])
      # Any other Symbol: session names first
      expect(c.names_for(':d', 'x = :d', session)).to eq([':deck', ':drop', ':dub'])
      expect(c.names_for('', 'x = ', session)).to be_nil
      expect(c.names_for('fo', 'fo', session)).to be_nil
    end

    # (his note, 2026-12-27, after `turn :'lead/` and Tab: "let's add tab
    # completion for knobs")
    describe 'knob paths' do
      before do
        %w[lead/cutoff lead/env/attack lead/env/decay lead/diode/cutoff lead/diode/cutoff/env/attack bass/wavetable/wave/1 bass/wavetable/wave/2 bass/wavetable/wave/2/x pace].each { |n|
          session.knob(n.to_sym, 0.5)
        }
      end

      let(:c) { described_class }

      it 'complete in quotes a section at a time, by short names too' do
        {
          "turn :'" => %w[bass/ lead/ pace], "turn :'le" => %w[lead/cutoff lead/diode/ lead/env/], "learn :\"lead/" => %w[lead/cutoff lead/diode/ lead/env/],
          "turn(:'lead/env/a" => %w[lead/env/attack], "knob :'lead/env/" => %w[lead/env/attack lead/env/decay], "wire :'lead/diode/c" => %w[lead/diode/cutoff lead/diode/cutoff/],
          "x = :'bass/wave/" => %w[bass/wave/1 bass/wave/2 bass/wave/2/], "turn :\"bass/wave/2/" => %w[bass/wave/2/x], "turn 'lead/e" => %w[lead/env/attack lead/env/decay],
          "turn :pace, 0.5; turn :'lead/env/d" => %w[lead/env/decay],
        }.each { |line, want|
          expect(c.quoted_paths(line[/[^'"]*\z/], line, session)).to match_array(want), "#{line}: #{c.quoted_paths(line[/[^'"]*\z/], line, session)}"
        }
        ["turn :'nope", "puts 'lead/", "turn :'lead/cutoff', "].each { |line| expect(c.quoted_paths(line[/[^'"]*\z/], line, session)).to be_nil, line }
      end

      it 'get their quotes from Tab where they were typed without' do
        expect(c.names_for(':l', 'turn :l', session)).to eq([':lead/'])
        expect(c.names_for('', 'turn ', session)).to include(':bass/', ':lead/', ':pace')
        expect(c.quote_path(':lead/', session)).to eq(':"lead/')
        expect(c.quote_path(':lead/en', session)).to eq(':"lead/env/')
        expect(c.quote_path(':lead/env/a', session)).to eq(':"lead/env/attack"')
        expect(c.quote_path(':nope/a', session)).to be_nil
        expect(c.quote_path(':pace', session)).to be_nil
      end

      it 'complete as typed keys in the line editor' do
        c.install_pry
        allow(MB::Sound::Session).to receive(:existing).and_return(session)
        { "turn :lead/\t" => 'turn :"lead/', "turn :le\t\te\t\ta\t, 1" => 'turn :"lead/env/attack", 1', "turn :'lead/env/a\t" => "turn :'lead/env/attack'", "turn :'bass/wa\t" => "turn :'bass/wavetable/wave/" }.each do |keys, want|
          expect(typed(keys)).to eq(want), "#{keys.inspect}: #{typed(keys)}"
        end
      end

      # The line after +keys+ in a Reline line editor with the console's completer.
      def typed(keys)
        completer = Pry::InputCompleter.new(Reline, Pry.new(target: binding))
        editor = Reline.core.line_editor
        editor.reset('> ')
        editor.completion_proc = ->(target, *) { completer.call(target) }
        keys.each_char do |ch|
          next editor.send(:complete, nil) if ch == "\t"
          editor.instance_variable_set(:@completion_state, Reline::LineEditor::CompletionState::NORMAL) # (as any other key does)
          editor.insert_text(ch)
        end
        editor.whole_buffer
      ensure
        editor&.finalize
      end
    end

    # (the maintainer's UI note, 2026-11-21, after typing an sf2 path by
    # hand: "Would like tab completion and/or a filesystem navigator for
    # loading fonts")
    it "completes file paths inside a file command's quotes, on Tab only" do
      dir = File.dirname(tmp_path('x'))
      Dir.mkdir(File.join(dir, 'fonts'))
      File.write(File.join(dir, 'fonts', 'Black.sf2'), '')
      File.write(File.join(dir, 'fonts', 'Blue.sf2'), '')
      File.write(File.join(dir, 'kick.flac'), '')
      File.write(File.join(dir, '.hidden'), '')
      c = described_class
      expect(c.paths_for("#{dir}/fonts/Bl", "kit = sf2('#{dir}/fonts/Bl")).to eq(["#{dir}/fonts/Black.sf2", "#{dir}/fonts/Blue.sf2"])
      expect(c.paths_for("#{dir}/ki", "x = read \"#{dir}/ki")).to eq(["#{dir}/kick.flac"])
      expect(c.paths_for("#{dir}/ki", "Sample['#{dir}/ki")).to eq(["#{dir}/kick.flac"])
      expect(c.paths_for("#{dir}/ki", "bg :a, play(\"#{dir}/ki")).to eq(["#{dir}/kick.flac"])
      # (one directory: its entries, so Reline doesn't close the quote after it)
      expect(c.paths_for("#{dir}/fo", "sf2('#{dir}/fo")).to eq(["#{dir}/fonts/Black.sf2", "#{dir}/fonts/Blue.sf2"])
      # (hidden files only for a dotted prefix)
      expect(c.paths_for("#{dir}/", "sf2('#{dir}/")).to eq(["#{dir}/fonts/", "#{dir}/kick.flac"])
      expect(c.paths_for("#{dir}/.h", "sf2('#{dir}/.h")).to eq(["#{dir}/.hidden"])
      # not a file command, not in quotes, nothing there
      expect(c.paths_for("#{dir}/ki", "puts('#{dir}/ki")).to be_nil
      expect(c.paths_for('ki', 'sf2(ki')).to be_nil
      expect(c.paths_for("#{dir}/zz", "sf2('#{dir}/zz")).to be_nil
      expect(c.paths_for('/no/such/dir/x', "sf2('/no/such/dir/x")).to be_nil

      # through the completer Pry calls on Tab
      c.install_pry
      completer = Pry::InputCompleter.new(Reline, Pry.new(target: binding))
      allow(Reline).to receive(:line_buffer).and_return("kit = sf2('#{dir}/fonts/Bla")
      expect(completer.call("#{dir}/fonts/Bla")).to eq(["#{dir}/fonts/Black.sf2"])
    end

    # (session-2: pane_keys_spec's random keys, seed 55214, typed
    # `seq(Tie).n8` and Tab; Reline's word `Tie).n8` sent Pry's completer
    # to evaluate `Tie).methods`, and Ruby's parser warned about the
    # half expression before raising)
    it "doesn't hand Pry a receiver that isn't Ruby on its own" do
      c = described_class
      expect(%w[Tie).n8 a).b foo(1,.x].map { |w| c.receiver_parses?(w) }).to all(eq(false))
      expect(%w[foo.ba Foo::Bar.x 1..2 x .x :sym seq(Tie).n8 L.inst.dn].map { |w| c.receiver_parses?(w) }).to all(eq(true))

      c.install_pry
      completer = Pry::InputCompleter.new(Reline, Pry.new(target: binding))
      expect(completer.call('Tie).n8')).to eq([]) # (and no warning: WarningGuard fails the example on one)
      expect(completer.call('MB::Soun')).to include('MB::Sound') # (Pry's completion still runs)
    end
  end
end

require 'mb/sound/help'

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

    it 'takes a unit value in the unit a knob says it holds' do
      s = designed
      run(s) { turn :"lead/fenv", 3.oct, smooth: 0 }
      run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
      run(s) { turn :"lead/cutoff/lfo.amount", 2.oct, smooth: 0 }
      run(s) { wire :"lead/filter/drive", 1.hz.lfo, 3.db }
      run(s) { turn :"lead/filter/drive/lfo.amount", 6.db, smooth: 0 }
      s.process_buffer
      expect(s.knob_named(:"lead/fenv").value).to eq(3.0)
      expect(s.knob_named(:"lead/cutoff/lfo.amount").value).to eq(2.0)
      expect(s.knob_named(:"lead/filter/drive/lfo.amount").value).to eq(6.0)
    end

    # (M1a refused these until M4 built them: cable_mute_spec.rb)
    it 'mutes and unmutes the cable a cable path names, never a player of that name that never starts' do
      s = designed
      run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
      run(s) { mute :"lead/cutoff/lfo" }
      expect(s.knob_named(:"lead/cutoff").cable(:lfo).on?).to eq(false)
      expect(s.strip_info[:muted]).to eq([])
      run(s) { unmute :"lead/cutoff/lfo" }
      expect(s.knob_named(:"lead/cutoff").cable(:lfo).on?).to eq(true)
      expect(s.strip_info[:muted]).to eq([])
    end
    it 'prints a console player as its bg line with its values in place, and its cables as wire lines' do
      s = live_session
      run(s) { bg :pad, (MB::Sound::C3.saw + MB::Sound::E3.saw.named(:sw2)).lp4(1200).named(:f).at(-18.db) }
      2.times { s.process_buffer }
      run(s) { turn :"pad/f/cutoff", 400.hz, smooth: 0 }
      run(s) { wire :"pad/f/cutoff", 0.25.hz.lfo, 2.oct }
      s.process_buffer
      code = said { run(s) { ruby :pad } }
      expect(code).to eq("bg :pad, (C3.saw + E3.saw.named(:sw2)).lp4(400).named(:f).at(-18.db)\nwire :\"pad/f/cutoff\", 0.25.hz.lfo, 2.0.oct")

      # (local variables first, the bg line on the last expression)
      run(s) { a = MB::Sound::C3.saw.lp4(900); bg :dly, (a + a.delay(0.1)).at(-18.db) }
      run(s) { turn :"dly/lp4/resonance", 0.4, smooth: 0 }
      expect(s.container?(:dly).to_ruby).to eq("fx = C3.saw.lp4(900, resonance: 0.4)\nbg :dly, (fx + fx.delay(0.1)).at(-18.db)")
    end
  end

  describe 'friction' do
    it 'shows values in their knob\'s unit in notices, inspect, and clamp messages' do
      s = designed
      code = s.container?(:lead).to_ruby # (the code before the edits: run again, it keeps them)
      expect { run(s) { turn :"lead/filter/drive", 30.db } }.to raise_error(MB::Sound::Param::Error, /turn :"lead\/filter\/drive", 30\.db: limited to 16 /)
      expect { run(s) { turn :"lead/cutoff", 50000.hz } }.to raise_error(MB::Sound::Param::Error, /turn :"lead\/cutoff", 50000\.hz: limited to 20000\.hz /)
      run(s) { turn :"lead/filter/drive", 6.db, smooth: 0; turn :"lead/cutoff", 900.hz, smooth: 0 }
      s.process_buffer
      expect(s.knob_named(:"lead/filter/drive").inspect).to eq('#<Knob :"lead/filter/drive" 6.db>')
      expect(s.knob_named(:"lead/cutoff").inspect).to eq('#<Knob :"lead/cutoff" 900.hz>')
      expect(s.knob_named(:"lead/fenv").inspect).to eq('#<Knob :"lead/fenv" 2.oct>')

      said_text = said { run(s) { instance_eval(code) } }
      expect(said_text).to include(':lead kept your edits: cutoff 900.hz, filter/drive 6.db')
    end

    it 'suggests no range below 0 for an exponential knob' do
      s = designed
      expect { run(s) { turn :"lead/cutoff", -5 } }.to raise_error(MB::Sound::Param::Error, /limited to 20\.hz \(.*its curve is exponential, so it stays above 0\)/)
    end

    it 'takes a path as a String, and ranks suggestions by the closest last segment, shortest first' do
      s = designed
      run(s) { turn "lead/cutoff", 800, smooth: 0 }
      s.process_buffer
      expect(s.knob_named(:"lead/cutoff").value).to eq(800.0)
      expect { run(s) { turn :"lead/filter/cuttoff", 900 } }.to raise_error(ArgumentError, /Did you mean\?  :"lead\/cutoff"\n +:"lead\/filter\/cutoff"\z/)
      expect { run(s) { turn :"lead/Cutoff", 900 } }.to raise_error(ArgumentError, /Did you mean\?  :"lead\/cutoff"/)
      expect { run(s) { turn :"lead/filter/q", 0.5 } }.to raise_error(ArgumentError, /Did you mean\?  :"lead\/resonance"\n +:"lead\/filter\/resonance"/)
      expect { run(s) { wire :"lead/filter/drve", 1.hz.lfo, 3.db } }.to raise_error(ArgumentError, /no parameter :"lead\/filter\/drve" \(did you mean :"lead\/filter\/drive"\?\)/)
      expect(run(s) { wire "lead/resonance", 2.hz.lfo, 0.2 }).to eq(:"lead/resonance/lfo")
      expect(run(s) { unwire "lead/resonance/lfo" }).to eq(:"lead/resonance/lfo")
      expect(run(s) { compare "lead" }).to start_with('compare :lead: 1 edit at the definition')
    end

    it 'lists the sound\'s own knobs, or how many, when a path names none' do
      s = designed
      expect { run(s) { turn :"lead/cutof", 900.hz } }.to raise_error(ArgumentError) { |e|
        expect(e.message).to start_with('No knob :"lead/cutof" (:lead has ')
        expect(e.message).to include('knobs :lead, :all lists them') # (its inner numbers too: live knobs M3b)
        expect(e.message).not_to include('knobs: :"lead/wave1"')
      }
      t = live_session
      run(t) { bg :pad, (MB::Sound::C3.saw + MB::Sound::E3.saw.named(:sw2)).lp4(1200).named(:f).at(-18.db) }
      t.process_buffer
      expect { run(t) { turn :"pad/sw2/frequency", 330 } }.to raise_error(ArgumentError, /\ANo knob :"pad\/sw2\/frequency" \(:pad has \d+ knobs: knobs :pad, :all lists them\)\z/)
      run(t) { bg :pan, MB::Sound::C3.saw.pan(0.3).named(:p) }
      t.process_buffer
      expect { run(t) { turn :"pan/x", 330 } }.to raise_error(ArgumentError, /\ANo knob :"pan\/x" \(:pan's knobs: :"pan\/[^)]*position", :"pan\/[^)]*law"\)\z/)
    end

    it 'lists a sound\'s or a section\'s knobs with knobs :name' do
      s = designed
      # (the panel first; its inner numbers at the :all zoom, live knobs M3b)
      expect(run(s) { knobs :lead }.keys).to include(:"lead/cutoff")
      expect(run(s) { knobs :lead }.keys).not_to include(:"lead/filter/drive")
      expect(run(s) { knobs :lead, :all }.keys).to include(:"lead/cutoff", :"lead/filter/drive")
      expect(run(s) { knobs :lead, :all }.keys).to all(satisfy { |k| k.to_s.start_with?('lead/') })
      section = run(s) { knobs :"lead/filter" }
      expect(section.keys).to include(:"lead/filter/cutoff", :"lead/filter/resonance", :"lead/filter/drive", :"lead/filter/cutoff/env.amount")
      expect(section[:"lead/filter/cutoff"]).to start_with('1200.hz (20..20000 exp)')
      expect { run(s) { knobs :leed } }.to raise_error(ArgumentError, /knobs :leed: no knobs under :leed \(did you mean :lead\?\)/)
    end

    it 'documents cables in help :wire' do
      text = MB::U.remove_ansi(MB::Sound::Help.topic_page(:wire).to_s).gsub(/\s+/, ' ')
      expect(text).to include('wire :"lead/cutoff", 0.3.hz.lfo, 1.oct', 'lfo.at(400.hz..1600.hz)', 'lfo[1]', 'unwire :"lead/cutoff/lfo"')
    end

    it 'wires a cable by its ends: the knob to the middle, the amount half the span' do
      s = designed
      run(s) { wire :"lead/cutoff", 0.3.hz.lfo.at(500.hz..2000.hz) }
      s.process_buffer
      k = s.knob_named(:"lead/cutoff")
      expect(k.value).to be_within(1e-9).of(1000.0)
      expect(k.cable(:lfo)).to have_attributes(curve: :pitch, amount_value: 1.0)
      run(s) { undo } # (one undo step: the turn and the cable; the turn's undo lands at the launch point)
      s.process_buffer while s.frame < 48_000 * 6
      expect(k.cable(:lfo)).to be_nil
      expect(k.value).to eq(1200.0)
    end

    it 'prints a section as the turn and wire lines that set it as it is' do
      s = designed
      run(s) { turn :"lead/filter/drive", 6.db, smooth: 0; wire :"lead/filter/drive", 1.hz.lfo, 3.db }
      s.process_buffer
      text = said { run(s) { ruby :"lead/filter" } }
      expect(text.lines(chomp: true)).to include('turn :"lead/filter/cutoff", 1200.hz', 'turn :"lead/filter/resonance", 0.2', 'turn :"lead/filter/drive", 6.db',
                                                 'turn :"lead/filter/cutoff/env.amount", 2.oct', 'wire :"lead/filter/drive", 1.hz.lfo, 3.0.db')
    end

    it 'says where a value goes when an lp4\'s reader is given one' do
      expect { MB::Sound::C3.saw.lp4(1500).resonance(0.3) }.to raise_error(ArgumentError, /resonance reads the setting; give it where the node is made, lp4\(\.\.\., resonance: 0\.3\), or while it plays on a player named at the console \(bg :pad, \.\.\.\), turn :"pad\/lp4\/resonance", 0\.3/)
      t = live_session
      run(t) { bg :pad, MB::Sound::C3.saw.lp4(1500).named(:f).at(-18.db) }
      f = MB::Sound::Session::Container.walk(t.player_graph(:pad)).grep(MB::Sound::GraphNode::FourPole).first
      expect { f.resonance(0.3) }.to raise_error(ArgumentError, /or while it plays turn :"pad\/f\/resonance", 0\.3\z/)
      expect(f.resonance).to be_a(MB::Sound::GraphNode::Knob::Reader)
    end

    it 'lists live cables among what a re-run kept' do
      t = live_session
      graph = -> { (MB::Sound::C3.saw + MB::Sound::E3.saw.named(:sw2)).lp4(1200).named(:f).at(-18.db) }
      run(t) { bg :pad, graph.() }
      t.process_buffer
      run(t) { turn :"pad/f/cutoff", 400.hz; wire :"pad/f/cutoff", 0.25.hz.lfo, 2.oct }
      t.process_buffer
      expect(said { run(t) { bg :pad, graph.() } }).to include(':pad kept your edits: f/cutoff 400.hz, f/cutoff/lfo (a live cable)')
    end

    it 'prints a stepped param\'s value as an Integer' do
      s = designed
      run(s) { turn :"lead/sync", 1 }
      4.times { s.process_buffer }
      expect(s.container?(:lead).to_ruby).to include('sync = param(:sync, (0..1).at(1), ')
    end

    it 'gives every time of an envelope musical lengths, and a panel time its exponential curve' do
      s = designed
      run(s) { turn :"lead/fdecay", 1.n8, smooth: 0 }
      run(s) { turn :"lead/env/attack", 1.n32, smooth: 0 }
      run(s) { turn :"lead/glide", 1.n32, smooth: 0 }
      s.process_buffer
      expect(s.knob_named(:"lead/fdecay").value).to eq(0.25) # (120 BPM)
      expect(s.knob_named(:"lead/filter/cutoff/env/attack").value).to eq(0.0625)
      expect(s.knob_named(:"lead/glide").value).to eq(0.0625)
      expect(s.container?(:lead).to_ruby).to match(/fdecay = param\(:fdecay, \(0\.001\.\.10\.0\)\.at\(0\.25\), curve: :exp,/)
    end
  end
end

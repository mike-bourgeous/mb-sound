# his-notes-2: the maintainer's `knobs :all, /voices/` and `knobs /voices/`
# ("need a way to search or filter knobs"), and "turn should show a see also
# for the command to disconnect an lfo or similar source" (2026-12-26).
RSpec.describe('finding knobs, and taking a source off one', :aggregate_failures) do
  before do
    MB::Sound.rewind
    MB::Sound.seed(1)
    @session = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false, buffer_size: 800)
    run('track(:lead) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.3, 0.6, 0.8) } }; bg :lead, seq(C3, E3).n4.loop')
    run('track(:pad) { |c| c.synth(voices: 3) { |v| v.hz.saw.lp4(700) * v.amp_env(0.1, 0.3, 0.6, 0.8) } }')
    run('knob :cut, (100.hz..8000.hz).at(800.hz)')
    @session.process_buffer
  end

  after do
    @session.close
    MB::Sound.live = false
    MB::Sound.rewind
  end

  def run(code)
    MB::Sound::Session.with_context(session: @session) { MB::Sound.module_eval(code) }
  end

  def printed(code)
    out = StringIO.new
    old, $stdout = $stdout, out
    run(code)
    @session.process_buffer
    out.string
  ensure
    $stdout = old
  end

  # (parentheses where the Regexp comes first: `knobs /voices/`, as he typed it,
  # is the same call, with a warning under ruby -w)
  describe '#knobs' do
    let(:voices) { [:"lead/synth/voices", :"pad/synth/voices"] }

    it 'finds inner numbers by a Regexp or part of a name, as the maintainer typed them' do
      ['knobs :all, /voices/', 'knobs(/voices/)', 'knobs(/voices/, :all)', 'knobs :voices', "knobs 'VOICE'", 'knobs :all, :voices'].each do |code|
        expect(run(code).keys).to eq(voices), code
      end
      expect(run('knobs(/voices/)')).to eq(run('knobs :all').slice(*voices))
      expect(run('knobs :cut').keys).to contain_exactly(:cut, :"lead/lp4/cutoff", :"pad/lp4/cutoff")
    end

    it 'searches one sound, and knows the short ending turn takes' do
      expect(run('knobs :lead, /attack|release/').keys).to eq([:"lead/amp_env/attack", :"lead/amp_env/release"])
      expect(run('knobs :lead, :voices').keys).to eq([:"lead/synth/voices"])
      expect(run('knobs(/voices/, :lead)').keys).to eq([:"lead/synth/voices"])
      expect(run('knobs :"lead/voices"').keys).to eq([:"lead/synth/voices"])
    end

    it 'keeps a sound\'s name a sound, and says so when nothing matches' do
      expect(run('knobs :lead, :all').keys).to all(start_with('lead/'))
      expect { run('knobs(/zork/)') }.to raise_error(ArgumentError, 'knobs: no knob matches /zork/ (knobs :all lists them)')
      expect { run('knobs :pad, /zork/') }.to raise_error(ArgumentError, /no knob under :pad matches/)
      expect { run('knobs :laed, /voices/') }.to raise_error(ArgumentError, /no knobs under :laed \(did you mean :lead\?\)/)
      expect { run('knobs :all, 3') }.to raise_error(ArgumentError, /a Regexp, or part of a name \(got 3\)/)
    end
  end

  describe 'a knob turned to an LFO' do
    let(:knob) { @session.knob_named(:"lead/synth/voices") }

    it 'says once how to take it off, and both ways do' do
      MB::Sound.live = true
      expect(printed('turn :"lead/voices", 6')).to eq('')
      expect(printed('turn :cut, 900.hz')).to eq('') # (a Pitch is a number here)
      said = printed('turn :"lead/voices", 0.2.hz.lfo.at(2..12)')
      expect(said).to eq("\e[2mturn :\"lead/synth/voices\", 6 takes this off again (so does undo)\e[0m\n")
      expect(knob.mode).to eq(:follow)
      expect(printed(said[/turn .*, 6/])).to eq('')
      expect([knob.mode == :follow, knob.latest_value]).to eq([false, 6])
      expect(printed('turn :cut, 0.2.hz.lfo.at(200..1200)')).to eq('')
      printed('undo')
      expect(@session.knob_named(:cut).mode).not_to eq(:follow)
    end

    it 'says it where unwire finds no cable, with a value the knob takes' do
      run('turn :"lead/voices", 1.hz.lfo.at(1..12)')
      50.times { @session.process_buffer }
      expect { run('unwire :"lead/voices"') }.to raise_error(ArgumentError, /not a cable; it follows what `turn` gave it until you turn it to a number \(turn :"lead\/synth\/voices", \d+\) or undo\z/)
    end

    it 'says it for a knob of the set\'s too' do
      run('turn :cut, 0.2.hz.lfo.at(200..1200)')
      @session.process_buffer
      expect { run('unwire :cut') }.to raise_error(ArgumentError, /No stream is wired into :cut .*it follows what `turn` gave it until .*\(turn :cut, [\d.]+(\.hz)?\) or undo\z/)
    end

    it 'says nothing as a set loads' do
      MB::Sound.live = true
      allow(MB::Sound::Arrangement::TrackKnobs).to receive(:loading?).and_return(true)
      expect(printed('turn :"lead/voices", 1.hz.lfo.at(1..12)')).to eq('')
      allow(MB::Sound::Arrangement::TrackKnobs).to receive(:loading?).and_call_original
      expect(printed('turn :"lead/voices", 1.hz.lfo.at(1..12)')).to include('takes this off again')
    end

    it 'says nothing in a script or where the turn is refused' do
      expect(printed('turn :"lead/voices", 1.hz.lfo.at(1..12)')).to eq('')
      MB::Sound.live = true
      expect { printed('turn :"lead/zork", 1.hz.lfo.at(1..12)') }.to raise_error(ArgumentError, /No knob/)
      expect(printed('turn :"lead/voices", 1.hz.lfo.at(1..12)')).to include('takes this off again') # (not said yet)
    end
  end
end

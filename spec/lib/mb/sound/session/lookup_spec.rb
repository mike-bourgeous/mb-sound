# The one place that says what a name somebody gave means (Session::Lookup).
RSpec.describe MB::Sound::Session::Lookup, :aggregate_failures do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2).tap { |s| @sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # A track with two filters and two envelopes, a send, a bus, a rack, and a knob.
  let(:set) do
    session.tap do |s|
      run(s) do
        bus(:verb) { |sig| sig.reverb(:room, mix: 1) }
        track(:lead, seq(MB::Sound::C3, MB::Sound::E3).n8.loop) { |c| synth(c, voices: 2) { |v| v.hz.saw.lp4(v.env(0.1, 0.2, 0.3, 0.1) * 900 + 200) * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
        dub = arack(:dub) { |sig| sig.lp4(knob(:cut, 900.0, range: 200.0..8000.0, curve: :exp)) }
        track(:pad, seq(MB::Sound::C3).n4.loop) { |c| dub.(c.tone.saw) }
        feed :lead, :verb, 0.3
        knob :bright, 0.5, range: 0..1
        bg :lead
        bg :pad
      end
      4.times { s.process_buffer }
    end
  end

  it 'finds a knob by its name, the end of its route, a short name, and an old one' do
    lp4 = set.knob_named(:'lead/lp4/cutoff/env/attack')
    expect(lp4).not_to be_nil
    ['lead/lp4/cutoff/env/attack', :'lead/cutoff/env/attack', :'lead/env/attack', :'lead/lp4[0]/cutoff/env/attack'].each do |n|
      expect(set.look_up(n).knob).to equal(lp4), n.inspect
    end
    expect(set.look_up(:lead, to: :turn).knob.name).to eq(:'lead/level')
    expect(set.look_up(:bright).knob.name).to eq(:bright)
  end

  it 'says whose a name is' do
    {
      'lead/lp4/cutoff/env/attack': [:track, :lead],
      'lead/level': [:track, :lead],
      'lead>verb': [:send, :lead],
      bright: [:set, nil],
      MB::Sound::Session::Master::TRIM => [:master, :master],
    }.each { |n, whose| expect(set.look_up(n, to: :turn).whose).to eq(whose), n.inspect }
  end

  it 'gives the names nearby where there is none, and refuses an ending of two' do
    found = set.look_up(:'lead/env/atack')
    expect(found.knob).to be_nil
    expect(found.near).to include(:'lead/lp4/cutoff/env/attack')
    expect { found.knob! }.to raise_error(ArgumentError, %r{no parameter :"lead/env/atack" \(did you mean})
    expect { set.look_up(:'lead/bogus', to: :turn).knob! }.to raise_error(ArgumentError, %r{No knob :"lead/bogus"})
    expect { set.look_up(:'lead/attack') }.to raise_error(MB::Sound::Session::Knobs::AmbiguousPath, /could be .* or /)
  end

  # (which of two sounds: the one playing, or the one that waits for its bar)
  it 'asks the sound playing or the one that waits' do
    s = session
    run(s) { track :lead, seq(MB::Sound::C3, MB::Sound::E3).n8.loop, MB::Sound::L.inst.acid; bg :lead }
    8.times { s.process_buffer }
    run(s) { track :lead, MB::Sound::L.inst.house_bass }
    heard = s.look_up(:'lead/cutoff', at: :heard).knob
    typed = s.look_up(:'lead/cutoff', at: :typed).knob
    expect(typed).not_to equal(heard)
    expect(heard.sound).to equal(s.heard_sound(:lead))
    expect(typed.sound).to equal(s.container?(:lead))
  end

  # The cases where a turn and a wire read one name differently, kept as they
  # were until what a name is has been settled.
  it 'refuses to turn a number the panel holds, and takes the panel\'s knob for a part' do
    held = :'pad/lp4/cutoff'
    expect(set.look_up(held).knob.name).to eq(:'dub/cut')
    expect(set.look_up(:'pad/cutoff').knob.name).to eq(:'dub/cut')
    expect { set.look_up(held, to: :turn).knob! }.to raise_error(ArgumentError, %r{held by the panel's :"dub/cut": turn that})
    expect(set.look_up(:'pad/cutoff', to: :turn).knob).to be_nil
  end

  it 'says what a track has where a setting of it is wrong' do
    s = session
    run(s) { track(:pad) { 110.hz.saw.lp4(800) } }
    expect { run(s) { turn :pad, gain: 0.5 } }.to raise_error(ArgumentError, /:pad has no knob gain \(did you mean level:\?\)/)
    expect { run(s) { section :q, 4, pad: { cutof: 0.5 } } }.to raise_error(ArgumentError, /:pad has no knob cutof/)
  end

  # (names of format 42: Container::PlayerWords)
  it 'reads an old name with a short setting, and in another track after its set is loaded twice' do
    s = session
    text = <<~RUBY
      graph 42, kind: :set
      knob :"x/sample_wrapper/quality", (0.1..50.0).at(4.0), written: 0.7071067811865476
      bpm 120
      track :b, 110.hz.saw * knob(:"x/sample_wrapper/quality") * 0.01
      track :x, seq(C3).n4.loop, L.inst.dnb_reese
    RUBY
    2.times { run(s) { MB::Sound::GraphIO.load(text, session: s) } }
    run(s) { bg :b, on: :now }
    8.times { s.process_buffer }
    peak = -> { s.process_buffer[0].abs.max }
    before = peak.()
    run(s) { turn :'x/filter/quality', 20, smooth: 0 }
    4.times { s.process_buffer }
    expect(peak.()).to be > before * 2
    expect { expect(s.look_up(:'x/sample_wrapper/q', to: :turn).knob.name).to eq(:'x/filter/quality') }.to output(/ is :"x/).to_stderr
  end
end

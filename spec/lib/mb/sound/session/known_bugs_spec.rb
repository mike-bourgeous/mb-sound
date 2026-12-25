# Faults he'd meet in ordinary playing, from the live-knobs milestones' list of
# known bugs: each plays his lines in an offline Session.
RSpec.describe('ordinary lines that went wrong', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound.live = false
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800, master_gain: 1, fade_out: 4, raise_errors: true)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  # Types +line+ and plays +bars+; returns what it printed.
  def type(s, line, bars = 1.25)
    said = +''
    expect {
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(line) } }.to output(satisfy { |t| said << t }).to_stdout
    }.to output(satisfy { |t| said << t }).to_stderr
    (bars * 120).round.times { s.process_buffer }
    said.gsub(/\e\[[0-9;]*m/, '')
  end

  def x = Numo::DFloat.cast(@out.captured[0])
  # The RMS of the last +bars+.
  def rms(bars = 0.25) = Math.sqrt((x[-(bars * 96_000).round..]**2).mean)
  # The pitch heard last, from its zero crossings.
  def hz = (y = x[-9600..]; ((y[0..-2] * y[1..]) < 0).count_true / 0.4)

  echo = 'track(:x, %s) { |c| (c.synth { |v| v.hz.saw * v.amp_env(0.001, 0.05, 0.3, 0.05) } * 0.2).delay(0.2, feedback: 0.7) }'

  describe 'bg of a one-shot that is over but for its echo' do
    ['bg :x', 'bg :x, $known_riff'].each do |again|
      it "plays it again, over what rings (#{again})" do
        $known_riff = MB::Sound.module_eval('seq(C3, E3).n8')
        s = session
        type(s, format(echo, '$known_riff'), 0)
        type(s, 'bg :x', 1.6)
        tail = rms(0.1)
        expect(type(s, again, 0.6)).not_to include('already')
        expect(rms(0.1)).to be > 4 * tail
        expect(s.spills).to eq(1)
        type(s, 'undo', 0.8)
        expect(s.undo_steps.length).to eq(1)
      ensure
        $known_riff = nil
      end
    end

    it 'still changes nothing while its notes play' do
      s = session
      MB::Sound.live = true
      type(s, format(echo, 'seq(C3, E3).n2'), 0)
      type(s, 'bg :x', 0.4)
      expect(type(s, 'bg :x', 0.1)).to include('already playing')
      expect(s.undo_steps.length).to eq(1)
    end
  end

  it 'plays the line, or the effect, typed since when a track that rings out starts again' do
    { format(echo, 'seq(E4, G4).n8.loop') => [64, 67], 'fx :x, ->(s) { s * 0 }' => [45, 48] }.each do |line, notes|
      s = session
      type(s, format(echo, 'seq(A2, C3).n8.loop'), 0)
      type(s, 'bg :x')
      type(s, 'stop :x, ring: true', 0.9)
      type(s, line, 0.1)
      type(s, 'bg :x', 1.2)
      expect(s.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource).map { |n| n.clip.events.map { |e| e.value.to_i } }).to eq([notes])
      expect(rms).to(line.start_with?('fx') ? be < 0.02 : be > 0.03)
    end
  end

  it 'loads the rest of a set whose playing track cannot be made here' do
    s = session
    type(s, 'track(:x, seq(A2).n4.loop) { |c| c.synth { |v| v.hz.saw.lp4(600) * v.amp_env } * 0.2 }', 0)
    type(s, 'track :y, seq(A2).n4.loop, L.inst.acid', 0)
    type(s, 'bg :x; bg :y', 0.5)
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'z')
    expect(text).to include("playing :x, :y\n")
    MB::Sound.live = true
    s = session
    said = type(s, "MB::Sound::GraphIO.load(#{text.sub('lp4(600)', 'no_such(600)').dump}, session: Session.current)", 0)
    expect(said).to include('no_such', 'playing leaves out :x')
    expect(s.arrangement.tracks.keys).to eq([:y])
    expect(s.arrangement.start_tracks).to eq([:y])
  end
end

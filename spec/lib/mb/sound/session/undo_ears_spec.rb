# What an undo sounds like where the graph it brings back, or the one it takes
# out, still sounds.
RSpec.describe('undo while the sound before it still plays', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A Session that ran +steps+ ([line, bars played after it]); returns [it, its
  # left channel].
  def run(*steps, size: 800)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size, master_gain: 1, fade_out: 4, raise_errors: true)
    @sessions << s
    steps.each do |line, bars|
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(line) } }.to output(/.*/).to_stdout
      (bars * 96_000 / size).round.times { s.process_buffer }
    end
    [s, Numo::DFloat.cast(out.captured[0])]
  end

  line = ->(c, o = '') { "track(:x, #{c}.loop#{o}) { |c| #{'%s'} }" }
  bass = format(line.('seq(A1, R, C2, A1).n8'), 'c.synth(voices: 2) { |v| v.hz.saw.lp4(600) * v.amp_env(0.005, 0.1, 0.6, 0.1) } * 0.4')

  [800, 367].each do |size|
    ['stop :x', 'stop :all', 'fadeout :x, over: 2', 'stop :x, on: :now'].each do |stop|
      it "plays on after undo of `#{stop}` while it fades (#{size} frames)" do
        _, plain = run([bass, 0], ['bg :x', 7], size: size)
        s, back = run([bass, 0], ['bg :x', 1.25], [stop, 1.2], ['undo', 4.55], size: size)
        jump = ->(x) { x.diff.abs.max }
        expect(jump.(back)).to be < 1.05 * jump.(plain)
        expect(back.abs.max).to be < 1.05 * plain.abs.max
        # (the graph never stopped: the notes are where they'd be)
        n = [back.length, plain.length].min
        expect((back[5 * 96_000...n] - plain[5 * 96_000...n]).abs.max).to be < 1e-6
        expect(s.instance_variable_get(:@players).values.count { |p| p.name == :x }).to eq(1)
      end
    end
  end

  it 'fades and plays on in turn, stopped and undone twice' do
    _, plain = run([bass, 0], ['bg :x', 8])
    s, x = run([bass, 0], ['bg :x', 1.25], ['stop :x', 1], ['undo on: :now', 0.3], ['stop :x', 0.6], ['undo on: :now', 4.85])
    expect(x.diff.abs.max).to be < 1.05 * plain.diff.abs.max
    expect((x[5 * 96_000...8 * 96_000] - plain[5 * 96_000...8 * 96_000]).abs.max).to be < 1e-6
    expect(s.instance_variable_get(:@players).values.count { |p| p.name == :x }).to eq(1)
  end
end

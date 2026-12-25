require_relative '../../../../support/midi_list_source'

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
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new) if steps.any? { |line, _| line.start_with?('arm') }
    @sessions << s
    steps.each do |line, bars|
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(line) } }.to output(/.*/).to_stdout
      (bars * 96_000 / size).round.times { s.process_buffer }
    end
    [s, Numo::DFloat.cast(out.captured[0])]
  end

  # The RMS of +x+ over +bars+ (a Range of bars).
  def rms(x, bars) = Math.sqrt((x[(bars.begin * 96_000).round...(bars.end * 96_000).round]**2).mean)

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

  it 'plays on from the fade also where the track was started again over it' do
    _, plain = run([bass, 0], ['bg :x', 8])
    ['bg :x', 'bg :x, seq(C3).n8.loop', "#{bass}; bg :x"].each do |again|
      s, x = run([bass, 0], ['bg :x', 1.25], ['stop :x', 1], [again, 0.9], ["undo #{again.include?(';') ? 3 : 2}", 3.85])
      # (both sound for a while: their steps add up)
      expect(x.diff.abs.max).to be < 2 * plain.diff.abs.max, "#{again}: #{x.diff.abs.max}"
      expect(s.instance_variable_get(:@players).values.count { |p| p.name == :x }).to eq(1)
    end
  end

  it 'has a note held over the bar sound at once after undo and redo, and end with its clip' do
    pad = "track(:x, events([0r, 5.5r, 45, 0.8], length: 8r, loop: true)) { |c| c.synth(voices: 3) { |v| v.hz.saw.lp4(%d) * v.amp_env(0.05, 0.1, 0.8, 0.1) } * 0.2 }"
    { 'at the next bar' => 1.0 }.each do |how, gap|
      _, plain = run([format(pad, 600), 0], ['bg :x', 5])
      want = rms(plain, 3.0..3.4)
      s, x = run([format(pad, 600), 0], ['bg :x', 1.25], [format(pad, 900), gap], ['undo', 1], ['redo!', 1], ['undo', 7 - gap - 3.25])
      expect(rms(x, 5.0..5.4)).to be_within(0.02 * want).of(want), "#{how}: #{rms(x, 5.0..5.4)} for #{want}"
      expect(rms(x, 5.8..6.9)).to be < 1e-4 * want, "#{how}: it ends"
      expect(s.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource).length).to eq(1)
    end
    _, x = run([format(pad, 600), 0], ['bg :x', 1.25], ['stop :x, fade: 0', 1], ['undo', 2])
    expect(rms(x, 3.0..4.0)).to be > 0.03
  end

  # { a patch that sounds without its notes => its block }
  drones = {
    'an oscillator' => 'c.tone.saw.lp4(600).at(-12.db)',
    'one into a reverb' => 'c.tone.saw.lp4(600).at(-12.db).reverb(:room)',
    'one in dynamics' => 'c.tone.saw.lp4(600).at(-12.db).compress(threshold: -3.db)',
    'one as loud as its note' => 'c.tone.saw.lp4(600).at(-12.db) * c.velocity',
    'one beside a synth' => 'c.synth { |v| v.hz.saw * v.amp_env }.at(-24.db) + 55.hz.sine.at(0.2)',
  }
  drones.each do |what, patch|
    it "plays a pad with no envelope once after undo, a new line, and an effect taken off (#{what})" do
      pad = ->(level = '') { format(line.('seq(A2).n1'), "(#{patch})#{level}") }
      _, plain = run([pad.(), 0], ['bg :x', 3])
      want = rms(plain, 2.0..3.0)
      { 'a compressor off' => ['fx :x, ->(s) { s.compress(threshold: -3.db) }', 'fx :x, false'],
        'undo of fx' => ['fx :x, ->(s) { s.softclip(0.9, 0.99) }', 'undo'], 'fx off' => ['fx :x, ->(s) { s.softclip(0.9, 0.99) }', 'fx :x, false'],
        'undo of a line' => [pad.('.softclip(0.9, 0.99)'), 'undo'] }.each do |how, (edit, back)|
        _, x = run([pad.(), 0], ['bg :x', 1.25], [edit, 1.75], [back, 3])
        (3.1..5.6).step(0.5) { |b| expect(rms(x, b..b + 0.4)).to be_within(0.12 * want).of(want), "#{how}, bar #{b}: #{rms(x, b..b + 0.4)} for #{want}" }
      end
    end
  end

  # (a slot's content can bring a sound of its own, or shut the pad's off)
  { 'a drone' => ['->(x) { x + 55.hz.sine.at(0.2) }', 'x', true], 'none' => ['->(x) { x }', 'x + 55.hz.sine.at(0.2)', false] }.each do |what, (content, first, drones)|
    it "looks again after a slot's swap to #{what}" do
      patch = "c.synth { |v| v.hz.saw * v.amp_env(0.001, 0.05, 0, 0.05) }.at(0.2).delay(0.25, feedback: 0.8, wet: 1).slot(:body) { |x| #{first} }"
      kept = format(line.('seq(A2, R, R, R).n4'), patch)
      plain = 'track(:x, seq(R).n1.loop) { |c| c.synth { |v| v.hz.sine * v.amp_env } }'
      swapped = [[kept, 0], ['bg :x', 1.25], ["swap :'x/body', #{content}", drones ? 1 : 7]]
      s, x = run(*swapped, [plain, 1.3])
      # (the content before rings out in the slot for its 10 s)
      at = drones ? 3 : 9
      quiet = rms(x, at + 0.05..at + 0.2)
      # (a drone goes at once, an echo rings on)
      expect(quiet).to(drones ? be < 1e-6 : be_between(1e-4, 0.05))
      expect(s.spills).to eq(drones ? 0 : 1) if s.respond_to?(:spills)
    end
  end

  it 'crossfades a pad with no envelope into another instrument, with no click' do
    pad = format(line.('seq(A2).n1'), 'c.tone.sine.at(0.3)')
    s, x = run([pad, 0], ['bg :x', 1.25], ['track :x, seq(A2).n1.loop, L.inst.scan_pad', 0.74])
    before = x[0...(1.9 * 96_000).to_i].diff.abs.max
    16.times { s.process_buffer }
    y = Numo::DFloat.cast(s.output.captured[0])[(1.99 * 96_000).to_i...(2.01 * 96_000).to_i]
    expect(y.diff.abs.max).to be < 4 * before
    expect(s.instance_variable_get(:@players).values.count { |p| p.name == :x }).to eq(1)
  end

  it 'plays a drone beside the notes once when the track is armed after its one-shot' do
    patch = 'track(:x, seq(A2).n8) { |c| c.synth { |v| v.hz.saw * v.amp_env }.at(-24.db) + 55.hz.sine.at(0.2) }'
    _, x = run([patch, 0], ['bg :x', 1.25], ['arm :x', 2])
    want = rms(x, 1.0..1.2)
    expect(want).to be > 0.1
    expect(rms(x, 1.5..2.0)).to be_within(0.1 * want).of(want)
    expect(rms(x, 2.6..3.0)).to be_within(0.1 * want).of(want)
  end

  { 'a synth' => 'c.synth { |v| v.hz.saw * v.amp_env(0.001, 0.05, 0, 0.05) }.at(0.2)', 'an oscillator at an envelope' => 'c.tone.saw.at(c.amp_env(0.001, 0.05, 0, 0.05)).at(0.2)' }.each do |what, voice|
    it "still lets the echo of #{what} ring out under what takes its place" do
      echo = format(line.('seq(A2, R, R, R).n4'), "#{voice}.delay(0.25, feedback: 0.8, wet: 1)")
      s, x = run([echo, 0], ['bg :x', 1.25], ['track(:x, seq(R).n1.loop) { |c| c.synth { |v| v.hz.sine * v.amp_env } }', 1])
      expect(s.spills).to eq(1) if s.respond_to?(:spills)
      expect(rms(x, 2.02..2.2)).to be > 1e-3
    end
  end

  it 'tells what sounds by itself from what the notes play' do
    drones = ->(code) { MB::Sound::GraphNodeInput.new(MB::Sound.module_eval("c = seq(A2).n1.loop; #{code}")).drones? }
    ['c.tone.saw', 'c.tone.saw.lp4(1.hz.lfo.at(200..900)).delay(0.2, feedback: 0.4)', 'c.tone.saw * 1.hz.lfo', 'noise(:pink) * 0.1', 'c.synth { |v| v.hz.saw * v.amp_env } + 55.hz.sine',
     'dust(5).ping(900, decay: 0.1)', 'c.tone.saw * drift(1)', 'c.tone.saw * c.velocity.smooth(0.1)', 'c.tone.saw.at(c.velocity)', 'c.tone.saw.compress(threshold: -20.db)', 'c.tone.saw.duck(c.trigger)',
     'c.synth { |v| v.hz.saw * v.amp_env }.slot(:s) { |x| x + 55.hz.sine }', 'c.tone.saw.slot(:s) { |x| x + x * c.amp_env }', 'c.tone.saw.slot(:s) { |x| x + c.synth { |v| v.hz.saw * v.amp_env } }', 'c.tone.saw.squeeze', 'c.tone.saw.bands(200) { |lo, hi| lo + hi * 0.5 }', 'c.tone.saw.slot(:s) { |x| x.lp4(500) }', 'c.tone.saw.master', 'c.synth { |v| v.hz.saw }', 'c.tone.saw.chorus'].each { |x| expect(drones.(x)).to be(true), x }
    ['c.tone.saw * c.amp_env', 'c.tone.saw.lp4(600) * c.gate', 'c.synth { |v| v.hz.saw * v.amp_env }.reverb(:room)', 'c.synth { |v| v.hz.saw * v.amp_env } * 1.hz.lfo', 'c.synth { |v| v.hz.saw * v.amp_env }.pan(1.hz.lfo)', '(noise * c.amp_env).delay(0.1, feedback: 0.5)',
     'c.trigger.resonate(:bowl)', 'c.tone.saw.at(c.amp_env)', 'noise.at(c.amp_env)', '(c.tone.saw * c.amp_env).compress(threshold: -20.db)', 'c.tone.saw.slot(:s) { |x| x * c.amp_env }',
     'c.synth { |v| v.hz.saw * v.amp_env }.reverb(:hall) + noise(:pink) * 0.001', 'c.synth { |v| v.hz.saw.lp4(1.hz.lfo.at(200..900)) * v.amp_env } + 0.1'].each { |x| expect(drones.(x)).to be(false), x }
  end
end

# Which notes a patch glides between: the joined ones, and its glide's own two
# knobs for the rest (the maintainer, 2026-12-26: each part says what it does
# at a struck and at a legato note).
RSpec.describe('which notes a patch glides between', :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def empty
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2).tap { |s| sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  def legato(s) = s.knob_named(:'x/glide/legato').then { |k| k.spec.choice(k.target || k.value) }

  def jumps(s) = s.knob_named(:'x/glide/retrigger').then { |k| k.target || k.value }

  # The pitches the track's glide passes through over +buffers+.
  def pitches(s, buffers: 90)
    g = s.instance_variable_get(:@players).values.first.input.nodes.flat_map(&:graph).grep(MB::Sound::Notes::Glide).first
    buffers.times.map { s.process_buffer; g.value }.uniq.length
  end

  it 'is joined notes for a library sound, by the clip or its knob, or all, or none; a set keeps it' do
    s = empty
    run(s) { track :x, seq(MB::Sound::C2, MB::Sound::C3).n8.loop, MB::Sound::L.inst.acid; bg :x, on: :now }
    2.times { s.process_buffer }
    expect([legato(s), jumps(s)]).to eq([true, 1.0])
    expect(pitches(s)).to be <= 2
    run(s) { turn :'x/glide/retrigger', 0 }
    expect(pitches(s)).to be > 6

    text = run(s) { MB::Sound::GraphIO.dump(s.arrangement) }
    l = empty
    run(l) { MB::Sound::GraphIO.load(text, session: l) }
    expect(jumps(l)).to eq(0)

    run(s) { undo }
    pitches(s, buffers: 30)
    expect(jumps(s)).to eq(1)
    expect(pitches(s)).to be <= 2
    run(s) { turn :'x/legato', 1 }
    pitches(s, buffers: 30)
    expect(pitches(s)).to be > 6
    run(s) { turn :'x/glide/legato', false }
    pitches(s, buffers: 30)
    expect(pitches(s)).to be <= 2
  end

  it 'can be given with the sound' do
    { false => false, true => true }.each do |given, has|
      s = empty
      run(s) { track :x, seq(MB::Sound::C2, MB::Sound::C3).n8.loop, MB::Sound::L.inst.dnb_reese.with(glide: { legato: given, retrigger: 0.5 }); bg :x, on: :now }
      2.times { s.process_buffer }
      expect([legato(s), jumps(s)]).to eq([has, 0.5])
    end
  end
end

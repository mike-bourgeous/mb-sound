# Which notes a patch glides between is a knob of its glide (the maintainer,
# 2026-12-24: "I'd make it an option per patch, or maybe even per
# oscillator.  Default to overlap").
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

  # The pitches the track's glide passes through over +buffers+.
  def pitches(s, buffers: 90)
    g = s.instance_variable_get(:@players).values.first.input.nodes.flat_map(&:graph).grep(MB::Sound::Notes::Glide).first
    buffers.times.map { s.process_buffer; g.value }.uniq.length
  end

  it 'is overlapping notes for a library sound, and turns to touching ones or all; a set keeps it' do
    s = empty
    run(s) { track :x, seq(MB::Sound::C2, MB::Sound::C3).n8.legato(1).loop, MB::Sound::L.inst.acid; bg :x, on: :now }
    2.times { s.process_buffer }
    expect(legato(s)).to eq(true)
    expect(pitches(s)).to be <= 2
    run(s) { turn :'x/glide/legato', :touching }
    expect(pitches(s)).to be > 6
    expect(legato(s)).to eq(:touching)

    text = run(s) { MB::Sound::GraphIO.dump(s.arrangement) }
    l = empty
    run(l) { MB::Sound::GraphIO.load(text, session: l) }
    expect(legato(l)).to eq(:touching)

    run(s) { undo }
    s.process_buffer
    expect(legato(s)).to eq(true)
  end

  it 'can be given with the sound, by each spelling' do
    { false => false, true => true, touching: :touching }.each do |given, has|
      s = empty
      run(s) { track :x, seq(MB::Sound::C2, MB::Sound::C3).n8.legato(1).loop, MB::Sound::L.inst.dnb_reese.with(glide: { legato: given }); bg :x, on: :now }
      2.times { s.process_buffer }
      expect(legato(s)).to eq(has)
    end
  end
end

# Whose a source is (GraphNode::Tee#owner): the container that was being built as
# it was made, or the Session's, whoever reads it first and on whatever thread.
RSpec.describe('the owner of a source') do
  after { MB::Sound.rewind }

  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800) }

  def run(&block) = MB::Sound::Session.with_context(session: session) { MB::Sound.instance_eval(&block) }

  def owner(node)
    b = node.get_sampler
    b.owner_tee.owner
  ensure
    b&.destroy
  end

  it 'is the voice for what its block makes, and the Session (nil) for what was there' do
    outside = 3.hz.lfo
    made = []
    s = MB::Sound.seq(60).synth(voices: 2, spares: 0) { |v|
      made << [v.hz, inside = 2.hz.lfo, shaped = v.velocity.blend(1.0) { |x| made << [x * 0.5]; x * outside }]
      v.hz.sine * inside * shaped
    }
    first, second = made.each_slice(2).map { |list| list.flatten.map { |n| owner(n) }.uniq }
    expect(first).to eq([s.voice_at(0)])
    expect(second).to eq([s.voice_at(1)])
    expect(owner(outside)).to be_nil
  end

  it 'is the voice that joins later for what that makes' do
    made = {}
    run {
      track(:x, seq(60, 64).n8.loop) { |c| c.synth(voices: 2) { |v, i| made[i] = 2.hz.lfo; v.hz.sine * made[i] } }
      bg :x, on: :now
    }
    session.process_buffer
    run { turn :"x/voices", 4 }
    40.times { session.process_buffer }
    owners = made.values.map { |n| owner(n) }
    expect(owners).to all(be_a(MB::Sound::Synth::Voice))
    expect(owners.uniq.length).to eq(made.length)
    expect(made.length).to be >= 4
  ensure
    session.close
  end

  # (a source made in a block that no container is being built by belongs to the
  # Session: the block runs on the render thread, the scheduler's, or a form's)
  it 'is the Session for what a scheduled block, a flow, or another thread makes' do
    made = {}
    run {
      at_bar(1) { made[:at_bar] = 2.hz.lfo }
      after(1) { made[:after] = 2.hz.lfo }
      track(:x, seq(60, 64).n8.loop) { |c| c.hz.sine }
      scene :a, x: true
      flow { a 1; goto ->(_) { made[:flow] = 2.hz.lfo; :next } }
      start
    }
    300.times { session.process_buffer }
    MB::Sound::GraphNode::Tee.building(:a_voice) { Thread.new { made[:thread] = 2.hz.lfo }.join }
    expect(made.keys).to contain_exactly(:at_bar, :after, :flow, :thread)
    expect(made.transform_values { |n| owner(n) }.values.uniq).to eq([nil])
  ensure
    session.close
  end
end

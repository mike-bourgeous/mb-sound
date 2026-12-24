# A node's state for check mode and Session::Carry.
RSpec.describe(MB::Sound::Plan::Snapshot, :aggregate_failures) do
  let(:node) {
    list = [1, [2.5]]
    Object.new.tap { |o| { :@level => 0.5, :@name => :a, :@list => list, :@same => list, :@data => Numo::DFloat[1, 2], :@none => nil }.each { |k, v| o.instance_variable_set(k, v) } }
  }
  let(:ivars) { node.instance_variables }

  it 'copies what can change, when it is taken and when it is restored, and keeps one object one' do
    snap = described_class.capture(node, ivars, [3])
    node.instance_variable_get(:@list)[1] << 9
    node.instance_variable_get(:@data)[0] = 7
    node.instance_variable_set(:@level, 1.0)

    2.times do
      snap.restore(node)
      expect(ivars.map { |iv| node.instance_variable_get(iv) }).to eq([0.5, :a, [1, [2.5]], [1, [2.5]], Numo::DFloat[1, 2], nil])
      expect(node.instance_variable_get(:@same)).to equal(node.instance_variable_get(:@list))
      node.instance_variable_get(:@list)[1] << 9 # (the snapshot's own copy stays)
    end
    expect(snap.extra).to eq([3])
  end

  it 'compares by plain values and says what differs' do
    a = described_class.capture(node, ivars)
    expect(described_class.capture(node, ivars)).to eq(a)
    node.instance_variable_set(:@level, 1.0)
    b = described_class.capture(node, ivars)
    expect(b).not_to eq(a)
    expect(a.diff(b)).to eq('@level: 0.5 vs 1.0')
  end
end

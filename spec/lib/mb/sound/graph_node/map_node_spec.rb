require_relative '../../../../support/plan_helpers'

# The map node (live knobs M1a, plan.md §1): a cable written in code,
# `lfo.around(800.hz, 1.oct)` or by its ends `lfo.at(400.hz..1600.hz)`, the
# units picking the curve.
RSpec.describe(MB::Sound::GraphNode::MapNode, :aggregate_failures) do
  include PlanSpecHelpers

  # A constant source of +v+ (a Constant node).
  def src(v) = v.to_f.constant

  describe 'curves by units' do
    it 'moves in pitch for an amount in octaves' do
      out = src(0.5).around(800.hz, 1.oct).sample(4)
      expect(out.to_a).to all(be_within(1e-3).of(800 * 2**0.5))
      expect(src(-1).around(800.hz, 1.oct).sample(1)[0]).to be_within(1e-3).of(400)
      expect(src(0).around(800.hz, 1.oct).sample(1)[0]).to eq(800)
    end

    it 'moves in dB for an amount in dB' do
      out = src(1).around(0.5, 6.db).sample(1)[0]
      expect(out).to be_within(1e-5).of(0.5 * 10**(6 / 20.0))
      expect(src(1).around(0.5, 6.db).curve).to eq(:db)
    end

    it 'moves linearly for a plain or Hz amount' do
      expect(src(0.5).around(0.5, 0.2).sample(1)[0]).to be_within(1e-7).of(0.6)
      expect(src(-1).around(800.hz, 200.hz).sample(1)[0]).to be_within(1e-3).of(600)
      expect(src(1).around(800.hz, 200.hz).curve).to eq(:linear)
    end

    it 'takes curve: to override the units' do
      expect(src(1).around(800, 1, curve: :pitch).sample(1)[0]).to be_within(1e-3).of(1600)
      expect(src(1).around(800, 1, curve: :exp).curve).to eq(:pitch)
      expect { src(1).around(800, 1, curve: :log2) }.to raise_error(ArgumentError, /Unknown curve/)
    end

    it 'takes nodes for the base and the amount' do
      base = 400.constant
      amount = 2.constant
      expect(src(1).around(base, amount, curve: :pitch).sample(1)[0]).to be_within(1e-3).of(1600)
    end

    it 'nests: an inner map node is the outer one\'s base' do
      inner = src(1).around(500.hz, 1.oct)
      expect(src(1).around(inner, 1.oct).sample(1)[0]).to be_within(1e-2).of(2000)
    end
  end

  describe '#at with a Range of frequencies' do
    it 'is the same node: the center in pitch and half the span in octaves' do
      m = 0.3.hz.lfo.at(400.hz..1600.hz)
      expect(m).to be_a(described_class)
      expect(m.spelling).to eq(:at)
      expect(m.curve).to eq(:pitch)
      expect(m.base).to be_within(1e-9).of(800)
      expect(m.amount).to be_within(1e-12).of(1.0)
      expect(src(1).at(400.hz..1600.hz).sample(1)[0]).to be_within(1e-2).of(1600)
      expect(src(-1).at(400.hz..1600.hz).sample(1)[0]).to be_within(1e-2).of(400)
    end

    it 'makes plain ranges a linear map node, the knob at the center and the amount half the span (live knobs M3)' do
      m = src(1).at(400..2000)
      expect(m).to be_a(described_class)
      expect([m.curve, m.spelling, m.base, m.amount, m.arithmetic?]).to eq([:linear, :at, 1200.0, 800.0, true])
      expect(m.sample(1)[0]).to eq(2000)
    end
  end

  describe 'declared parameters' do
    it 'declares the base and the amount in the node\'s units' do
      m = 0.3.hz.lfo.around(800.hz, 1.oct)
      expect(m.declared.keys).to eq([:base, :amount])
      expect(m[:base].value).to eq(800)
      expect(m[:amount].value).to eq(1)
      expect(m[:base].param.type).to eq(:frequency)
      expect(m.amount_unit).to eq('oct')
    end
  end

  describe 'plans' do
    [
      ['pitch, numbers', ->(s) { s.around(800.hz, 1.oct) }],
      ['pitch, nodes', ->(s) { s.around(300.constant + 0, 0.5.constant + 0, curve: :pitch) }],
      ['dB', ->(s) { s.around(0.5, 6.db) }],
      ['linear', ->(s) { s.around(0.5, 0.2) }],
      ['linear, node base', ->(s) { s.around(220.hz.sine * 0.1 + 1, 0.3) }],
      ['nested', ->(s) { s.around(s.around(500.hz, 0.5.oct), 2.oct) }],
      ['by its ends', ->(s) { s.at(400.hz..1600.hz) }],
    ].each do |label, make|
      it "fuses bit for bit (#{label})" do
        r = plan_compare { make.(3.hz.sine) }
        expect(r.program.to_s).not_to include('boundary')
      end
    end
  end

  describe 'printing' do
    it 'prints as written' do
      expect(0.3.hz.lfo.around(800.hz, 1.oct).to_ruby).to eq('0.3.hz.lfo.around(800.hz, 1.oct)')
      expect(0.3.hz.lfo.at(400.hz..1600.hz).to_ruby).to eq('0.3.hz.lfo.at(400.hz..1600.hz)')
    end
  end
end

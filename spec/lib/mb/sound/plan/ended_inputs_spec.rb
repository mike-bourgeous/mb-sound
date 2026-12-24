require_relative '../../../../support/midi_list_source'

# An input that ends and then gives something again (the gate of a clip that
# starts over while its voice rings) is heard again under plans, as without.
RSpec.describe('MB::Sound::Plan::EndedInputs') do
  around do |ex|
    old = MB::Sound::Plan.enabled
    ex.run
  ensure
    MB::Sound::Plan.enabled = old
    MB::Sound.rewind
  end

  # Values by block of the graph, read or not: a buffer of each number, nil
  # where the node has ended.
  # (No planned type, so always a boundary input of the region.)
  let(:list_node) {
    Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::SampleRateHelper

      class << self
        attr_accessor :block
      end

      def initialize(blocks)
        @blocks = blocks
        @sample_rate = 48000.0
      end

      def sources = {}

      def sample(count)
        v = @blocks[self.class.block]
        v && (v.is_a?(Complex) ? Numo::SComplex : Numo::SFloat).new(count).fill(v)
      end
    end
  }

  # Calls the block before block +b+ of the render being made (#both).
  def at(b, &act) = (@at ||= {})[b] = act

  # The buffers of +g+, as they are and planned, joined.
  # The plan may run +unfused+ blocks unfused: one where an input ends, one
  # where it is back.
  def both(blocks = 40, size = 128, unfused: 2)
    [false, true].map { |plan|
      MB::Sound.rewind
      g = yield
      inst = MB::Sound::Plan.install([g]) if plan
      out = Array.new(blocks) { |b| list_node.block = b; @at&.delete(b)&.call; g.sample(size)&.dup || Numo::SFloat.zeros(size) }
      expect(inst.regions.sum(&:unfused_blocks)).to be <= unfused if plan
      SpecBuffers.join(out)
    }
  end

  # Ten blocks of +a+, ten ended, then +b+
  def back(a, b) = list_node.new([a] * 10 + [nil] * 10 + [b] * 20)

  {
    "an envelope's gate" => ->(s) { MB::Sound::Envelope.new(attack: 0.001, decay: 0.01, sustain: 0.5, release: 0.002, gate: s.back(1.0, 1.0)) * 1 },
    "an envelope's velocity" => ->(s) {
      trigger = s.list_node.new(Array.new(40) { |b| b % 4 == 0 ? 1.0 : 0.0 })
      MB::Sound::Envelope.new(attack: 0.001, decay: 0.01, sustain: 0.5, release: 0.002, trigger: trigger, velocity: s.back(0.2, 0.9)) * 1
    },
    "a filter's cutoff" => ->(s) { 110.hz.saw.lp4(s.back(300.0, 4000.0)) * 1 },
    "a resonator's frequency" => ->(s) { 200.hz.square.at(0.1).ping(s.back(200.0, 900.0), decay: 0.05) * 1 },
  }.each do |name, make|
    it "#{name} that ended and came back plays as without plans" do
      unplanned, planned = both { make.call(self) }
      expect(planned).to eq(unplanned)
      # (what came back is heard)
      expect(unplanned[(20 * 128)..].abs.max).to be > 0.01
    end
  end

  # An input with several readers is over for all of them once it ended (its
  # Tee has ended), with plans and without.
  def envelope(**inputs) = MB::Sound::Envelope.new(attack: 0.001, decay: 0.01, sustain: 0.5, release: 0.002, **inputs)

  {
    'the gate of two envelopes' => ->(s) { g = s.back(1.0, 1.0); s.envelope(gate: g) + s.envelope(gate: g) * 0.3 },
    'two inputs of one envelope' => ->(s) { g = s.back(1.0, 0.7); s.envelope(gate: g, velocity: g) * 1 },
    # (the velocity is back later than the gate: that block runs unfused)
    'a shared gate, beside a velocity that comes back' => ->(s) {
      g = s.back(1.0, 1.0)
      s.envelope(gate: g, velocity: s.list_node.new([0.5] * 10 + [nil] * 15 + [0.9] * 15)) + s.envelope(gate: g) * 0.3
    },
  }.each do |name, make|
    it "#{name} stays ended, as without plans" do
      unplanned, planned = both(unfused: 3) { make.call(self) }
      expect(planned).to eq(unplanned)
      expect(unplanned[0...(10 * 128)].abs.max).to be > 0.1
      expect(unplanned[(21 * 128)..].abs.max).to be < 0.001
    end
  end

  it 'keeps the last value of a complex parameter that ends' do
    unplanned, planned = both {
      envelope(gate: list_node.new([1.0] * 40)).tap { |e| e.sustain = list_node.new([Complex(0.3, 0.2)] * 3 + [Complex(0.8, 0.1)] * 4) } * 1
    }
    expect(planned).to eq(unplanned)
  end

  it 'keeps the last value of a velocity that is a one-shot envelope: none' do
    unplanned, planned = both {
      velocity = MB::Sound::Envelope.new(attack: 0.001, decay: 0.002, sustain: 0.5, release: 0.003, hold: 0.05)
      envelope(trigger: 40.hz.square.zero_crossings(:up), velocity: velocity) * 1
    }
    expect(planned).to eq(unplanned)
    expect(unplanned[0...3000].abs.max).to be > 0.05
    expect(unplanned[4000..].abs.max).to eq(0)
  end

  it 'compiles a parameter of many shared parts in one walk' do
    v = 3.hz.lfo
    40.times { v = v * v + 0.1 }
    g = envelope(gate: 1, sustain: v) * 1
    MB::Sound::Plan.install([g])
    expect(g.sample(128).length).to eq(128) # (2 ** 40 steps before)
  end

  it 'ends an input with two readers for good when it is gone for one block' do
    unplanned, planned = both {
      l = list_node.new([0.5] * 5 + [nil] + [0.9] * 34)
      80.hz.saw.lp4(l * 1000 + 200, resonance: l * 0.8) * 0.3
    }
    expect(planned).to eq(unplanned)
  end

  # A reader that joins in the block where an input is back doesn't end it for
  # the one it had, even if the plan compiles again there.
  it 'takes an input back that a second reader joined as it came back' do
    unplanned, planned = both(unfused: 40) {
      @gate = back(1.0, 1.0)
      @sound = envelope(gate: @gate) * 1
      at(20) { @gate.get_sampler; MB::Sound::Plan.changed(@sound) }
      @sound
    }
    expect(planned).to eq(unplanned)
    expect(unplanned[(21 * 128)..].abs.max).to be > 0.1
  end

  # Arithmetic between the input that ends and the parameter that then holds
  # its last value: the plan ended the whole sound there.
  {
    'an lp4 whose LFO ends' => -> { 80.hz.saw.lp4(4.hz.lfo.until(0.1).at(300..3000)) * 0.3 },
    'an lp4 whose resonance ends' => -> { 80.hz.saw.lp4(900, resonance: 4.hz.lfo.until(0.1).at(0.2..0.8)) * 0.3 },
    'an envelope whose velocity ends' => -> { 200.hz.saw * MB::Sound.adsr(0.001, 0.05, 0.5, 0.1, trigger: 40.hz.square.zero_crossings(:up), velocity: 30.hz.lfo.until(0.1) * 0.2 + 0.5) },
    'an envelope whose attack ends' => -> { 200.hz.saw * MB::Sound.adsr((30.hz.lfo.until(0.1) * 0.01 + 0.02).seconds, 0.05, 0.5, 0.1, trigger: 20.hz.square.zero_crossings(:up)) },
  }.each do |name, make|
    # (800: the LFO ends on a block's edge)
    [128, 800].each do |size|
      it "plays #{name} on, in blocks of #{size}" do
        unplanned, planned = both(20_000 / size, size, unfused: 20) { make.call }
        expect(planned).to eq(unplanned)
        expect(unplanned[10_000..].abs.max).to be > 0.05
      end
    end
  end

  # (typed: `bg :a, 200.hz.saw * adsr(..., gate: c.gate) * 0.3`, and `seek 1`
  # once it is over)
  it "opens an envelope on a clip's gate again after a seek" do
    e = MB::Sound::MIDI::Event
    renders = [false, true].map { |plan|
      MB::Sound.rewind
      stream = MB::Sound::MIDI::Stream.new(MIDIListSource.new([e.note_on(48, 0.8, time: 0r), e.note_off(48, time: 0.05r)]))
      g = 200.hz.saw * MB::Sound.adsr(0.001, 0.05, 0.5, 0.02, gate: MB::Sound::Notes.new(stream).gate) * 0.3
      MB::Sound::Plan.install([g]) if plan
      SpecBuffers.join(Array.new(60) { |b|
        stream.seek(0) if b == 40
        g.sample(256)&.dup || Numo::SFloat.zeros(256)
      })
    }
    expect(renders[1]).to eq(renders[0])
    expect(renders[0][(40 * 256)..].abs.max).to be > 0.1
  end

  # One note that starts late: the voices sleep before it.  A restart just
  # after they fall quiet raised "Notes envelope inputs velocity read before
  # its gate, or with another count".
  {
    'an envelope' => proc { |v| v.env(0.001, 0.02, 0.4, 0.05).proc { |x| x } },
    'an envelope of one gate' => proc { |v| (v.hz.saw * MB::Sound::Envelope.new(attack: 0.001, decay: 0.02, sustain: 0.4, release: 0.03, gate: v.gate)).proc { |x| x } },
    'an envelope with its own trigger' => proc { |v| v.env(0.001, 0.02, 0.4, 0.05, trigger: 40.hz.square.zero_crossings(:up)) },
  }.each do |name, voice|
    it "a synth of #{name} plays on when its stream restarts as it falls quiet" do
      e = MB::Sound::MIDI::Event
      events = [e.note_on(48, 0.9, time: 0.2r), e.note_off(48, time: 0.21r)]
      heard = 0
      (79..82).each do |at|
        renders = [false, true].map { |plan|
          MB::Sound::Plan.enabled = plan
          MB::Sound.rewind
          stream = MB::Sound::MIDI::Stream.new(MIDIListSource.new(events))
          synth = MB::Sound.synth(stream, voices: 2, &voice)
          SpecBuffers.join(Array.new(200) { |b|
            stream.restart if b == at
            synth.sample(128)&.dup || Numo::SFloat.zeros(128)
          })
        }
        expect(renders[1]).to eq(renders[0]), "restart in block #{at}"
        heard += 1 if renders[0][(at * 128 + 9600)..].abs.max > 0.1
      end
      expect(heard).to be > 0
    end
  end
end

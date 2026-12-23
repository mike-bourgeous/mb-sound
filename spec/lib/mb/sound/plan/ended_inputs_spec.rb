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

  # Values by block: a buffer of each number, nil where the node has ended.
  # (No planned type, so always a boundary input of the region.)
  let(:list_node) {
    Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::SampleRateHelper

      def initialize(blocks)
        @blocks = blocks
        @sample_rate = 48000.0
        @n = -1
      end

      def sources = {}

      def sample(count)
        v = @blocks[@n += 1]
        v && Numo::SFloat.new(count).fill(v)
      end
    end
  }

  # The buffers of +g+, as they are and planned, joined.
  def both(blocks = 40, size = 128)
    [false, true].map { |plan|
      MB::Sound.rewind
      g, act = yield
      inst = MB::Sound::Plan.install([g]) if plan
      out = Array.new(blocks) { |b| act&.call(b); g.sample(size)&.dup || Numo::SFloat.zeros(size) }
      expect(inst.regions.sum(&:planned_blocks)).to be > blocks / 3 if plan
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
      unplanned, planned = both { [make.call(self)] }
      expect(planned).to eq(unplanned)
      # (what came back is heard)
      expect(unplanned[(20 * 128)..].abs.max).to be > 0.01
    end
  end

  # One note that starts late: the voices sleep before it.  A restart just
  # after they fall quiet raised "Notes envelope inputs velocity read before
  # its gate, or with another count".
  {
    'an envelope' => proc { |v| v.env(0.001, 0.02, 0.4, 0.05).proc { |x| x } },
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

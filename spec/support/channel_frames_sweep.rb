require_relative 'graph_sweep'

# Channel frames sweep: every node that makes several channels at once
# (MB::Sound::GraphNode::ChannelFrames), asked for its sides unevenly, against the
# same node with its sides asked in turn for pieces of the same sizes
# (spec/lib/mb/sound/graph_node/channel_frames_spec.rb).  The nodes are found in the
# graph sweep's graphs, so a new class with a factory there is swept as it is.
module ChannelFramesSweep
  # How a round asks ([side, frames] each: 0 is the first channel, 1 every other),
  # and the pieces that come of it.
  ROUNDS = {
    # (one side is read ahead, then the other: `y + y.oversample(2)`)
    ahead: [[[[0, 256], [0, 19], [1, 256], [1, 19]], [256, 19]], *[[[[0, 237], [0, 19], [1, 237], [1, 19]], [237, 19]]] * 4],
    # (each side at sizes of its own)
    sizes: [[[[0, 100], [1, 256], [0, 300], [1, 144]], [100, 156, 144]]] * 4,
    # (the first side's buffer is still held as the others go on by as much)
    held: [[[[0, 128], [1, 256], [0, 128]], [128, 128]]] * 5,
    # (the same once they have long been in turn)
    held_in_turn: [*[[[[0, 16], [1, 16]], [16]]] * 70, [[[0, 128], [1, 256], [0, 128]], [128, 128]]],
  }.freeze

  # The classes whose channels have a place of their own, and how.
  OWN_WAY = {
    'MB::Sound::GraphNode::Tee::Branch' => 'each reads the Tee from its own place',
    'MB::Sound::GraphNode::Port' => 'one output, of one source',
    'MB::Sound::Synth::Port' => 'one output, of one source',
    'MB::Sound::GraphNode::InputChannelSplit::InputChannelNode' => 'a CircularBuffer for each channel of the file',
    'MB::Sound::GraphNode::MixSource::Channel' => 'a FIFO for each channel of the mix (MixSource#channel_data)',
    'MB::Sound::GraphNode::BusTap::Channel' => 'each counts its own frames of the bus',
    'MB::Sound::GraphNode::SubLane::Output' => "passes its own input on; asleep, its channels rest together in the synth's pieces",
    'MB::Sound::Mastering::Targeting::Tap::Output' => "records a render's first pass (mastering_spec's targeted renders); its frames are ChannelFrames, as LoudnessMeter's",
  }.freeze

  module_function

  # Every class of a node that is one channel of another.
  def channel_classes
    ObjectSpace.each_object(Class).select { |c| (c < MB::Sound::GraphNode::NodeOutput || c == MB::Sound::Synth::Output) && c.name&.start_with?('MB::Sound::') }
      .reject { |c| ObjectSpace.each_object(Class).any? { |d| d < c && d.name&.start_with?('MB::Sound::') } }
  end

  # The ChannelFrames of +factory+'s graph, each once, in the graph's order.
  def makers(factory)
    MB::Sound.seed(1)
    g = factory.call(GraphSweep::Context.new)
    outs = g.respond_to?(:outputs) ? g.outputs.to_a : [g]
    nodes = outs.flat_map { |o| o.respond_to?(:graph) ? o.graph : [o] }
    nodes.filter_map { |n| MB::Sound::GraphNode::ChannelFrames.of(n) }.uniq(&:__id__).select { |f| f.outputs.length > 1 }
  end

  # What each channel of maker +index+ of +factory+'s graph gives, asked as +asks+
  # ([side, frames] each).  The second side's readers have sizes of their own, and
  # say so, as an `.oversample` does.
  def play(factory, index, asks)
    outs = makers(factory)[index].outputs.map(&:get_sampler)
    outs[1..].each { |o| MB::Sound::GraphNode::Tee.read_at(ROUNDS, o) }
    got = outs.map { [] }
    held = {}
    asks.each { |side, count|
      (side == 0 ? [0] : (1...outs.length)).each { |i|
        # (a buffer is good until its own channel is asked again)
        (d = held.delete(i)) && got[i] << d.dup
        d = outs[i].sample(count)
        held[i] = d if d
      }
    }
    held.each { |i, d| got[i] << d.dup }
    got.map { |l| l.empty? ? Numo::SFloat[] : Numo::NArray.concatenate(l) }
  end

  # What is apart in maker +index+ of +factory+'s graph, or nil.
  def failure(factory, index)
    ROUNDS.each { |name, rounds|
      a = play(factory, index, rounds.flat_map(&:first))
      b = play(factory, index, rounds.flat_map { |_, sizes| sizes.flat_map { |n| [[0, n], [1, n]] } })
      a.zip(b).each_with_index { |(x, y), c|
        return "#{name}: channel #{c + 1} gave #{x.length} frames, not #{y.length}" if x.length != y.length
        return "#{name}: channel #{c + 1} is #{(x - y).abs.max} off, in #{y.abs.max}" unless x.eq(y).all?
      }
    }
    nil
  end
end

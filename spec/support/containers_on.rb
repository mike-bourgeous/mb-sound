# Runs a cable spec with containers on (Session::Container::Run), for the
# trial's side by side: `MB_SOUND_CONTAINERS=1 rspec -r
# ./spec/support/containers_on spec/...`.  The specs look into
# Knob::MemberCable#lanes; this gives them what a Wire has in each voice.
require 'mb/sound'

class MB::Sound::Session::Container::Wire
  SpecLane = Struct.new(:synth, :stream, :map, :amount, :followers, :old, :kept, :root)
  SpecOld = Struct.new(:follow)

  # One for every voice that has a source of this wire's.
  def lanes
    return [] unless member?
    @knob.session.send(:voices_reading, @knob).filter_map { |v|
      p = v.instance_variable_get(:@placed)&.[](self) or next
      nodes = p.held.graph.grep(MB::Sound::Notes::Node)
      SpecLane.new(v.synth, v.synth.lanes[v.index], p.held.node, p, nodes, SpecOld.new, nil, [v, @knob.name])
    }
  end
end

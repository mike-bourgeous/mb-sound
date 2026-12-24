# The two ways a live cable works: map nodes in every voice, planned with them
# (GraphNode::Knob::Cable and MemberCable), and sources that containers run
# (Session::Container::Run, with MB_SOUND_CONTAINERS=1).  A spec of cables says
# what is heard, which holds both ways, and asks a cable by what all kinds
# answer: #places, #fading?, #heard, Session#cables_to_come.
#
# `map_nodes: 'why'` on an example or group: it is about how the first way
# does it (its plans, lanes prepared for a bar), and runs with that one alone.
module CableWays
  # True if the example runs with containers.
  def containers? = MB::Sound::Session::Container::Run.enabled
end

RSpec.configure do |c|
  c.include CableWays
  c.around(:each, :map_nodes) do |ex|
    run = MB::Sound::Session::Container::Run
    was = run.enabled
    run.enabled = false
    ex.run
  ensure
    run.enabled = was
  end
end

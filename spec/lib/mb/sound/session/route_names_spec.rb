require 'mb/sound/dsl'

# The names of the numbers inside a sound (Session::Container::Routes) must
# not depend on which classes declare their settings: declaring one adds
# knobs, and renames none.  With names that did, a class declared later moved
# a saved envelope's decay onto another envelope without a word (review 3 of
# live knobs M5, finding 4).
#
# So this fixes the names of nodes that user code writes.  If a change moves
# one, sets already saved lose that line: keep the name, or give the change a
# format step of its own (GraphIO::FORMATS, Container::OldNames).
RSpec.describe MB::Sound::Session::Container::Routes, :aggregate_failures do
  env = -> { MB::Sound.env(0.01, 0.1, 0.4, 0.1) }
  sig = -> { 110.hz.saw }
  ROUTE_NAMES = {
    'what feeds a parameter is named for it, declared or not' => [
      -> { sig.().decimate(env.() * 9000 + 2000).filter(:highpass, cutoff: env.() * 500 + 100) }, %w[filter filter/cutoff/env decimate decimate/rate/env saw],
    ],
    'phase and feedback' => [-> { 110.hz.sine.pm(220.hz.sine * env.()) }, %w[sine sine/phase_mod/sine sine/phase_mod/env]],
    'pitch stays out of names' => [-> { (env.() * 100 + 200).tone.saw.lp4(700) }, %w[lp4 tone env]],
    'delays' => [-> { sig.().delay(3.hz.lfo * 0.001 + 0.01) }, %w[delay/delay/lfo saw]],
    'nodes of one word are counted whatever they are' => [-> { sig.().filter(:highpass, cutoff: 100).filter(:lowpass, cutoff: 900, slope: 24) }, %w[filter filter[1] saw]],
    'a resonator' => [-> { sig.().ping(200, decay: env.() * 0.5 + 0.1) }, %w[ping ping/decay/env saw]],
    'an envelope in an envelope' => [-> { sig.().lp4(MB::Sound.env([[env.(), 0.01], [0, 0.1]]) * 900 + 100) }, ['lp4', 'lp4/cutoff/env', 'lp4/cutoff/env/segment[0]/level/env', 'saw']],
    'a builder is its own section' => [-> { sig.().lp4(700).flanger(:jet, depth: 3.hz.lfo) }, %w[flanger flanger/depth/lfo lp4 saw]],
    'a pan' => [-> { sig.().pan(3.hz.lfo) }, %w[pan/position/lfo saw]],
  }.freeze

  def routes(graph, &keyable)
    order = MB::Sound::Session::Container.walk(graph.is_a?(MB::Sound::GraphNode::Channels) ? graph.outputs : [graph])
    described_class.new(order, &(keyable || ->(_) { true })).keys
  end

  ROUTE_NAMES.each do |what, (graph, names)|
    it "#{what}: #{names.join(', ')}" do
      g = MB::Sound::GraphNode::MapNode.knob_operands(&graph)
      all = routes(g)
      # (every node's, and none that is only arithmetic)
      expect(names - all.values).to eq([]), "has #{all.values.sort}"
      declared = routes(g) { |n| n.is_a?(MB::Sound::GraphNode::Declared) }
      declared.each { |n, key| expect(all[n]).to eq(key) }
      none = routes(g) { |n| n.is_a?(MB::Sound::Envelope) }
      none.each { |n, key| expect(all[n]).to eq(key) }
    end
  end
end

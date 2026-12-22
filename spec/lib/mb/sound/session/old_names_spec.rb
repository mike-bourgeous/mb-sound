require 'mb/sound/dsl'
require 'json'

# How sets before format 38 named the numbers inside a sound (live knobs M5):
# Session::Container::OldNames, a frozen copy of the rule.  Each review of M5
# found old sets losing lines because the rule was worked out with today's
# naming code.
RSpec.describe MB::Sound::Session::Container::OldNames, :aggregate_failures do
  # Graphs of every kind of name, with the keys format 37's own code gave
  # them (written by dd1b6095a, spec/fixtures/graph_io/format37/names.json).
  OLD_NAME_GRAPHS = {
    'a stereo filter call' => -> { v = 110.hz.saw; MB::Sound.stereo(v, v * 0.5).filter(:lowpass, cutoff: 900, slope: 24) },
    'a filter call on a wide unison' => -> { 110.hz.unison(3, detune: 0.2, spread: 0.5) { |p| p.saw }.filter(:lowpass, cutoff: MB::Sound.env(0.01, 0.1, 0.4, 0.1) * 1500 + 200, slope: 24) },
    'a filter call' => -> { 110.hz.saw.filter(:lowpass, cutoff: 900, slope: 24) },
    'cables' => -> { 110.hz.saw.lp4(MB::Sound.env(0.01, 0.1, 0.3, 0.2) * 900 + 300, resonance: 0.3) },
    'a unison' => -> { 110.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4(600 + i * 300) } },
    'named nodes' => -> { (110.hz.saw.lp4(500).named('low') + 220.hz.saw.lp4(700)).lp4(900).named('out') },
    'a sum of filters' => -> { (110.hz.saw.lp4(500) * 0.5 + 220.hz.square.lp4(700) * 0.25).softclip(0.5, 0.9) },
    'a flanger' => -> { 110.hz.saw.lp4(700).flanger(:jet) },
    'a bank' => -> { 110.hz.saw.lp4(700).filter_bank([300, 900], width: 2.0) },
    'a diode' => -> { 110.hz.saw.diode(700) },
  }.freeze

  def self.keys(graph)
    order = MB::Sound::Session::Container.walk(graph.is_a?(MB::Sound::GraphNode::Channels) ? graph.outputs : [graph])
    %i[routes calls].to_h { |rule| [rule.to_s, described_class.public_send(rule, order, :x).then { |keys| order.filter_map { |n| keys[n] } }] }
  end

  names = JSON.parse(File.read(File.expand_path('../../../../fixtures/graph_io/format37/names.json', __dir__)))

  OLD_NAME_GRAPHS.each do |what, graph|
    it "names #{what} as format 37's code did" do
      expect(self.class.keys(graph.call)).to eq(names.fetch(what))
    end
  end

  it "uses none of today's naming" do
    text = File.read(described_class.method(:routes).source_location[0]).lines.reject { |l| l.lstrip.start_with?('#') }.join
    expect(text.scan(/Container\.\w+|Routes|port_parameter|\.declared\b|option\?|family_words/)).to eq([])
  end
end

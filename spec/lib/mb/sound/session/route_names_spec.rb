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

  # (levels are named by the input they feed: an amount into a parameter,
  # which declaring it doesn't change; a level into lp4; else a mix's own)
  it 'names the levels and amounts of what feeds an input by what the input is' do
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:x, MB::Sound.seq(MB::Sound::A3).n8.loop) { |c|
        MB::Sound.synth(c, voices: 1) { |v|
          (v.hz.sine.pm(v.hz.sine * 0.7) * 0.5 + v.hz.saw.lp4(900) * 0.2).softclip(0.5, 0.9) * v.amp_env(0.01, 0.2, 0.5, 0.2)
        }
      }
    end
    expect(s.container?(:x).entries.keys.map(&:to_s).grep(/level|amount/)).to contain_exactly('sine/phase_mod/sine.amount', 'mix/sine.level', 'mix/lp4.level', 'lp4/input/saw.level')
    s.close
    MB::Sound.rewind
  end

  def routes(graph, &keyable)
    order = MB::Sound::Session::Container.walk(graph.is_a?(MB::Sound::GraphNode::Channels) ? graph.outputs : [graph])
    described_class.new(order, &(keyable || ->(_) { true })).keys
  end

  # (three sounds of library-pack-1: their main filter had no drive or
  # resonance to turn, and a highpass after it no cutoff)
  it 'names a node the code named as a call beside it apart from that call, and renames none of the others' do
    first = nil
    second = nil
    main = nil
    g = MB::Sound::GraphNode::MapNode.knob_operands do
      main = 110.hz.saw.lp4(700, resonance: 0.1).named('filter')
      second = main.filter(:highpass, cutoff: 110)
      first = second.filter(:highpass, cutoff: 250).filter(:highpass, cutoff: 90)
    end
    all = routes(g)
    expect(all[main]).to eq('filter')
    expect(all.values.grep(/\Afilter(\[\d\])?\z/)).to contain_exactly('filter', 'filter[1]', 'filter[2]', 'filter[3]')
    expect(all[second]).to eq('filter[2]')
    expect(all[first]).to eq('filter[3]')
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

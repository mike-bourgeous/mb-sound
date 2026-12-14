# Check mode out of the recipe recorder's sight (check-mode-fixes-1): the
# check harness's own calls into a node (the mirror's half, state saves and
# restores, compares) are plumbing, so a graph saved after a check-mode
# render prints what it printed before.  Until then documents saved after a
# check-mode render printed the check's restore_state calls on envelope
# nodes (`it.amp_env(...).restore_state(nil, [3, 2, -1])...`) and failed to
# save ("can't print a Numo::DFloat").  Every graph sweep factory whose
# graph saves is saved before and after a check-mode render, which reaches
# every node kind with a stateful kernel the sweep builds.
require_relative '../../../support/graph_sweep'

RSpec.describe('check mode and the recipe recorder') do
  around(:each) do |example|
    old = MB::Sound::Plan.enabled
    example.run
  ensure
    MB::Sound::Plan.enabled = old
  end

  it 'saves the same document after a check-mode render as before, for every graph the sweep can save' do
    stable = ->(doc) { doc.sub(/saved: "[^"]*"/, '') }
    saved = 0
    changed = []
    [false, true].each do |planned|
      MB::Sound::Plan.enabled = planned
      GraphSweep.factories.each do |name, factory|
        # (knobs and slots about to move save their moves' state, which a
        # render changes whatever the mode: graph_io_spec's values_only)
        next if GraphSweep::PERFORMANCE_STATE.key?(name)

        MB::Sound.seed(1)
        graph = factory.call(GraphSweep::Context.new)
        before = begin
          MB::Sound::GraphIO.dump(graph, name: 'g')
        rescue MB::Sound::GraphIO::DumpError
          next
        end
        MB::Sound::Plan.install(graph) if planned
        MB::Sound::Kernels.with(:check) { GraphSweep.run(graph, 128, 1) }
        after = begin
          MB::Sound::GraphIO.dump(graph, name: 'g')
        rescue MB::Sound::GraphIO::DumpError => e
          e.message
        end
        saved += 1
        changed << "#{name} (#{planned ? 'planned' : 'unplanned'}): #{after.to_s.lines.grep(/FIXME|restore_state|save_state|kernel_state/).first(2).join.strip}" unless stable.(after.to_s) == stable.(before)
      end
    end
    expect(saved).to be > 300
    expect(changed).to eq([])
  end

  it 'records nothing while the harness runs (Kernels.harness)' do
    node = MB::Sound::Kernels.harness { 220.hz.saw.lp4(800) }
    expect(MB::Sound::GraphNode::Recipe.record_of(node)).to be_nil
    expect(MB::Sound::GraphNode::Recipe.record_of(220.hz.saw.lp4(800))).not_to be_nil
  end
end

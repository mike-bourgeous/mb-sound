require_relative 'quick_selection'

RSpec.describe(QuickSelection) do
  it 'finds the spec files of a changed unit by mirror path, file name, and describe' do
    expect(QuickSelection.direct('lib/mb/sound/graph_node/tee.rb')).to include('spec/lib/mb/sound/graph_node/tee_spec.rb')
    expect(QuickSelection.direct('lib/mb/sound/tone.rb')).to include('spec/lib/mb/sound/tone_spec.rb', 'spec/lib/mb/sound/tone_gain_spec.rb')
    expect(QuickSelection.direct('bin/synths/pluck.rb')).to eq(['spec/bin/synths/pluck_spec.rb'])
    expect(QuickSelection.direct('ext/mb/sound/fast_plan/fast_plan.c')).to eq(['spec/ext/mb/sound/fast_plan_spec.rb'])
    expect(QuickSelection.direct('design/notes/plan_layer.md')).to eq([])
  end

  it 'selects the covering set, ALWAYS, changed units, changed specs, and specs newer than the map' do
    specs = QuickSelection.spec_files
    map = { 'cover' => ['spec/lib/mb/sound/pitch_spec.rb'], 'specs_known' => specs - ['spec/lib/mb/sound/phase_spec.rb'] }
    sel = QuickSelection.select(changed: ['lib/mb/sound/graph_node/tee.rb', 'spec/lib/mb/sound/decibels_spec.rb', 'README.md'], map: map)
    expect(sel.reasons['spec/lib/mb/sound/pitch_spec.rb']).to include(:cover)
    expect(sel.reasons['spec/lib/mb/sound/graph_node/tee_spec.rb']).to include(:'unit lib/mb/sound/graph_node/tee.rb')
    expect(sel.reasons['spec/lib/mb/sound/decibels_spec.rb']).to include(:changed)
    expect(sel.reasons['spec/lib/mb/sound/phase_spec.rb']).to include(:new)
    expect(sel.specs).to include(*QuickSelection::ALWAYS)
    expect(sel.specs.length).to be < specs.length / 2
  end

  # (review of tests-combine-1: a save over an existing sound was reached by one
  # spec file, which no name led to when library/saving.rb changed)
  it 'runs what reaches a changed lib file, and says what the map has no coverage of' do
    specs = QuickSelection.spec_files
    other, slow = 'spec/lib/mb/sound/phase_spec.rb', 'spec/lib/mb/sound/decibels_spec.rb'
    map = { 'generated' => '2026-01-02', 'sha' => 'abc', 'target' => 0.95, 'branches' => 1, 'cover' => [], 'specs_known' => specs - [slow], 'uncovered' => [slow],
            'reach' => { 'lib/mb/sound/graph_node/tee.rb' => [other, 'spec/gone_spec.rb'], 'lib/mb/sound/tone.rb' => ['spec/lib/mb/sound/pitch_spec.rb'] } }
    sel = QuickSelection.select(changed: ['lib/mb/sound/graph_node/tee.rb'], map: map)
    expect(sel.reasons[other]).to eq([:'reach lib/mb/sound/graph_node/tee.rb'])
    expect(sel.reasons[slow]).to eq([:uncovered])
    expect(sel.specs).not_to include('spec/gone_spec.rb', 'spec/lib/mb/sound/pitch_spec.rb')
    expect { QuickSelection.describe(sel) }.to output(/1 more that reach changed files, .* 0 newer than the map, 1 without coverage in it.*phase_spec\.rb  <- lib/m).to_stdout
  end

  it 'has what reaches the library files that no spec file is named for' do
    skip 'rake spec:quick:map is recording the map' if ENV['MB_SOUND_COVERAGE_PER_FILE']

    expect(QuickSelection.select(changed: ['lib/mb/sound/library/saving.rb']).specs).to include('spec/lib/mb/sound/library/track_sound_spec.rb')
  end

  it 'picks the cheapest spec files that reach the rest of a file, none needless' do
    by = { 'cover' => Set[1, 2], 'dear' => Set[3, 4, 5], 'cheap' => Set[3, 4], 'last' => Set[4, 5], 'loads' => Set[9] }
    times = { 'dear' => 60.0, 'cheap' => 1.0, 'last' => 1.0, 'loads' => 1.0 }
    expect(QuickSelection.reach(by, Set[9], ['cover'], times)).to eq(%w[cheap last])
    expect(QuickSelection.reach(by, Set[9], %w[cover dear], times)).to eq([])
  end

  it 'lists only spec files that exist in ALWAYS' do
    expect(QuickSelection::ALWAYS - QuickSelection.spec_files).to eq([])
  end

  it 'has a committed map whose covering set mostly still exists' do
    skip 'rake spec:quick:map is recording the map' if ENV['MB_SOUND_COVERAGE_PER_FILE']

    map = QuickSelection.load_map
    expect(map).not_to be_nil, 'no spec/quick_map.json: run rake spec:quick:map'
    gone = map['cover'] - QuickSelection.spec_files
    expect(gone.length).to be <= map['cover'].length / 10, "#{gone.length} covering-set files are gone (#{gone.first(5).join(', ')}): rake spec:quick:map"
  end

  it 'builds a cheapest covering set from per-file coverage' do
    dir = File.dirname(tmp_path('cov/x'))
    FileUtils.mkdir_p(dir)
    b = ->(*ks) { { 'l' => [], 'b' => ks.map { |k| "if:#{k}:0/then:#{k}:0:#{k}:1" } } }
    File.write(File.join(dir, '1.json'), JSON.dump(
      'baseline' => { 'lib/a.rb' => b.(1) },
      'files' => {
        'spec/big_spec.rb' => { 'lib/a.rb' => b.(1, 2, 3, 4, 5, 6, 7, 8, 9, 10) },
        'spec/small_spec.rb' => { 'lib/a.rb' => b.(2, 3, 4, 5, 6, 7, 8, 9) },
        'spec/tail_spec.rb' => { 'lib/a.rb' => b.(10), 'bin/x.rb' => b.(1, 2) },
        '/tmp/written_spec.rb' => { 'lib/a.rb' => b.(11, 12) }, # (written and run by a spec)
      },
      'all' => {}
    ))
    map = QuickSelection.build_map(dir, { 'spec/big_spec.rb' => 50.0, 'spec/small_spec.rb' => 1.0, 'spec/tail_spec.rb' => 1.0 }, target: 0.95)
    expect(map['branches']).to eq(9) # (branch 1 runs while loading; bin/ isn't counted)
    expect(map['cover']).to eq(['spec/small_spec.rb', 'spec/tail_spec.rb'])
    expect(map['seconds']).to eq(2.0)
    # (what has no coverage isn't known: its process may have died)
    expect(map['specs_known'] + map['uncovered']).to match_array(QuickSelection.spec_files)
    expect(map['reach']).to eq({}) # (small and tail reach all of a.rb)

    # Coverage kept from an earlier run: a spec file added since is still new
    File.write(File.join(dir, QuickSelection::RUN_FILE), JSON.dump('generated' => '2026-01-02', 'sha' => 'abc1234', 'specs' => ['spec/big_spec.rb', 'spec/dead_spec.rb']))
    kept = QuickSelection.build_map(dir, {})
    expect(kept.values_at('generated', 'sha', 'specs_known', 'uncovered')).to eq(['2026-01-02', 'abc1234', ['spec/big_spec.rb'], ['spec/dead_spec.rb']])
  end
end

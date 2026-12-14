# Relation fuzzing over small random graphs (spec/support/relation_fuzz.rb):
# planned == unplanned, plan check mode (snapshot/restore), to_ruby and
# graph document round trips, buffer-size invariance within -80 dB.
# Everyday: SEEDS seeds from a fixed base plus a few from RSpec's seed;
# FUZZ=N runs N seeds (the long mode), FUZZ_SEED=n one seed (a repro),
# FUZZ_BASE=n moves the fixed base.
require_relative '../../../support/relation_fuzz'

RSpec.describe('relation fuzzing', :check_shared) do
  seeds =
    if ENV['FUZZ_SEED']
      [Integer(ENV['FUZZ_SEED'])]
    else
      base = Integer(ENV['FUZZ_BASE'] || 1000)
      count = Integer(ENV['FUZZ'] || 30)
      extra = ENV['FUZZ'] ? [] : Array.new(4) { |i| 100_000 + (RSpec.configuration.seed.to_i * 7 + i) % 900_000 }
      (base...(base + count)).to_a + extra
    end

  around do |ex|
    old = [MB::Sound::Plan.enabled, MB::Sound::Plan.precision]
    ex.run
  ensure
    MB::Sound::Plan.enabled, MB::Sound::Plan.precision = old
    MB::Sound.rewind
  end

  it "holds every relation for #{seeds.length} random graphs#{ENV['FUZZ'] ? '' : ' (FUZZ=N for more)'}",
     render_budget: { seconds: 60 + seeds.length * 6, reason: 'each random graph renders 0.1 s about 10 times' } do
    counts = Hash.new(0)
    failures = seeds.flat_map { |s| RelationFuzz.run_seed(s, counts: counts) }
    summary = counts.sort.map { |k, v| "#{k} #{v}" }.join(', ')
    puts "relation fuzz: #{seeds.length} seeds: #{summary}" if ENV['FUZZ'] || ENV['FUZZ_SEED']
    expect(counts[:graphs]).to be >= seeds.length * 0.8, "#{counts[:invalid]} graphs didn't build: #{RelationFuzz.invalid_examples.join("\n")}"
    expect(failures).to eq([]), failures.map(&:to_s).join("\n\n")
  end

  it 'holds every relation for the shrunk graphs of fixed failures (RelationFuzz::FOUND)' do
    RelationFuzz::FOUND.each do |code|
      RelationFuzz::RELATIONS.each do |rel|
        result = RelationFuzz.check(rel, code)
        expect(result).to be_nil, "#{rel} for #{code}: #{result.inspect}"
      end
    end
  end

  # fuzz-fixes-1: sample_hold of a complex source raised Complex#to_f's
  # RangeError.  Every step the generator makes either takes a complex
  # input (complex out, or real: filters, dynamics, decimate, and formant
  # read the real part) or says it can't with a message naming complex
  # data or real signals.
  it 'gives every generated step a complex input a result or a clear error' do
    complex = RelationFuzz::Expr.new(:complex, [], [])
    results = RelationFuzz.every_unary(complex).map do |e|
      code = RelationFuzz.code(e)
      g = RelationFuzz.build(code)
      outs = g.respond_to?(:outputs) ? g.outputs.to_a : [g]
      [e.kind, outs.map { |o| o.sample(800).class }]
    rescue ArgumentError => err
      expect(err.message).to match(/complex|real/), "#{code}: #{err.message}"
      [e.kind, :error]
    end
    expect(results.to_h.select { |_, v| v == :error }.keys).to contain_exactly(:clip, :feedback, :ease, :sample_hold, :shape_db, :derivative, :integral)
  end

  # fix-batch-1102b: seed 768893 drew kit-live-1's moving-knob kit factory
  # as a leaf, and the round trips (which keep knob values, not moves)
  # failed.  Sweep leaves in GraphSweep::PERFORMANCE_STATE skip :recipe and
  # :document; every other relation still runs on them.  (Checked on the
  # leaves by name: a seed's draw moves whenever a factory is added;
  # tracker-1's sweep case moved 768893 off the kit.)
  it 'skips the round trips, and only those, for sweep leaves whose moves are performance' do
    GraphSweep::PERFORMANCE_STATE.each_key do |name|
      code = "RelationFuzz.sweep(#{name.inspect})"
      results = RelationFuzz::RELATIONS.to_h { |r| [r, RelationFuzz.check(r, code)] }
      expect(results.slice(*RelationFuzz::ROUND_TRIPS).values).to eq([:skip, :skip]), name
      expect(results.except(*RelationFuzz::ROUND_TRIPS).values.uniq).to eq([nil]), "#{name}: #{results.inspect}"
    end
    expect(RelationFuzz.check(:recipe, 'RelationFuzz.sweep("drums with held knob settings (a bound kit)")')).to be_nil
  end

  # fuzz-meta-roundtrip-1: seed 811782 gave equal metadata to a sum and to
  # a limiter channel output that `.mono` prints as a whole (no code of its
  # own); the :meta check found both `.with_meta` calls by the sum's one
  # printed call and reported the round trip as losing one.  Equal calls
  # now count by occurrence, and a real loss still shows.
  describe ':meta with equal metadata on two nodes' do
    let(:code) { 'RelationFuzz.sweep("limit (true peak, unlinked) after squeeze") + 110.hz.saw' }

    def given_for(nodes)
      nodes.map { |n| n.with_meta({ options: false }); [n, n.meta, '.with_meta({ options: false })'] }
    end

    it 'matches when only one of two equal calls has code to print in' do
      g = RelationFuzz.build(code)
      channel = g.graph.find { |n| n.is_a?(MB::Sound::GraphNode::Dynamics::Output) }
      expect(channel).not_to be_nil
      given = given_for([g, channel])
      text = g.to_ruby
      expect(text.scan('.with_meta({ options: false })').length).to eq(1)

      back = RelationFuzz.metas_of(RecipeHelpers.eval_recipe(text))
      expect(back).to eq(['{ options: false }'])
      expect(RelationFuzz.printed_metas_match?(given, text, back)).to be(true)
      expect(RelationFuzz.printed_metas_match?(given, text, [])).to be(false)
      expect(RelationFuzz.printed_metas_match?(given, text, back * 2)).to be(false)
    ensure
      MB::Sound.rewind
    end

    it 'still needs both when both print' do
      g = RelationFuzz.build('110.hz.saw + 165.hz.saw')
      given = given_for(g.graph.select { |n| n.is_a?(MB::Sound::Tone) })
      text = g.to_ruby
      expect(text.scan('.with_meta({ options: false })').length).to eq(2)
      back = RelationFuzz.metas_of(RecipeHelpers.eval_recipe(text))
      expect(RelationFuzz.printed_metas_match?(given, text, back)).to be(true)
      expect(RelationFuzz.printed_metas_match?(given, text, back.first(1))).to be(false)
    ensure
      MB::Sound.rewind
    end
  end

  it 'shrinks a failing graph to the parts that fail' do
    big = RelationFuzz::Expr.new(:add, [], [
      RelationFuzz::Expr.new(:softclip, [], [RelationFuzz::Expr.new(:tone, [220, :square, nil], [])]),
      RelationFuzz::Expr.new(:noise, [3], []),
    ])
    stub_const('RelationFuzz::KNOWN', {})
    allow(RelationFuzz).to receive(:check).and_wrap_original { |m, rel, code| code.include?('noise') ? 'fails' : m.call(rel, code) }
    small = RelationFuzz.shrink(big, :buffer_size)
    expect(RelationFuzz.code(small)).to eq('noise(seed: 3).at(0.3)')
  end
end

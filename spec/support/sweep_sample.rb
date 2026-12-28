# The big sweeps (every setting of every class through every state) run whole
# in `rake spec:sweeps`, over an hour of CPU, which the batch end's soak runs.
# Every suite runs a sample of them, picked by a seed that is new each run and
# printed: the everyday tier a small one, the slow tier (SLOW=1) a larger one.
#
#   SweepSample.rows(examples, daily: 1, full: 5) { |e, i, tier| it e.name, **tier do ... end }
#   SweepSample.take(cells, 3).each { |c| ... }   # every one in the whole sweep
#
# The same sample again (a failed example prints its seed; `rspec file[1:2:3]`
# alone runs an example, but on the settings another seed picks):
#
#   SWEEP_SEED=4711 bundle exec rspec spec/lib/mb/sound/graph_node/setting_pairs
#   SWEEP=all bundle exec rspec spec/lib/mb/sound/graph_node/setting_states -e FourPole
module SweepSample
  WHOLE = ENV['SWEEP'] == 'all'

  # One seed for a run: spec:parallel gives its processes the same.
  SEED = Integer(ENV['SWEEP_SEED'].to_s.empty? ? Random.new_seed % 100_000 : ENV['SWEEP_SEED'])

  # The spec files whose examples are sampled (rake spec:sweeps).
  FILES = %w[
    spec/lib/mb/sound/graph_node/setting_states
    spec/lib/mb/sound/graph_node/setting_pairs
    spec/lib/mb/sound/graph_node/setting_ends
    spec/lib/mb/sound/library/setting_ends
    spec/lib/mb/sound/session/declared_effects_spec.rb
    spec/lib/mb/sound/session/declared_filters_spec.rb
    spec/lib/mb/sound/session/effect_knob_edges_spec.rb
    spec/lib/mb/sound/session/route_paths_sweep_spec.rb
    spec/lib/mb/sound/library/variants_sweep_spec.rb
    spec/lib/mb/sound/library/bad_numbers_sweep_spec.rb
    spec/lib/mb/sound/surface/page_places_spec.rb
    spec/lib/mb/sound/surface/rehearsal_sweep_spec.rb
    spec/lib/mb/sound/demo_methods_spec.rb
    spec/lib/mb/sound/ui/inspect_editability_spec.rb
    spec/lib/mb/sound/ui/library_pictures_spec.rb
    spec/lib/mb/sound/session/wire_shared_spec.rb
    spec/lib/mb/sound/session/saved_parts_fresh_spec.rb
  ].freeze

  module_function

  # +n+ places of a list of +length+, evenly apart from one the seed picks
  # (+salt+ picks another for a second list), so seeds in turn reach all.
  def places(length, n, salt = 0)
    return [] if length == 0
    n = [n, length].min
    Array.new(n) { |k| (SEED + salt + k * length / n) % length }
  end

  # +n+ of +list+ in its order (all of it in the whole sweep), drawn apart
  # from the row's place (+salt+ the row): both from the seed plus the row,
  # some settings of some rows never came up.
  def take(list, n, salt = 0)
    return list if WHOLE
    (0...list.length).to_a.sample(n, random: Random.new(SEED * 1000 + salt)).sort.map { |i| list[i] }
  end

  # Calls the block with each of +list+, its index, and the metadata of its
  # example: +daily+ of them run in every suite, +full+ under SLOW=1 (all of
  # them with nil), the rest only in the whole sweep.
  def rows(list, daily:, full:, salt: 0)
    every = places(list.length, daily, salt)
    slow = full ? places(list.length, full, salt) : (0...list.length).to_a
    list.each_with_index do |e, i|
      tier = if every.include?(i) then {}
             elsif slow.include?(i) then { slow: true }
             else { whole_sweep: true }
             end
      yield e, i, { swept: true, **tier }
    end
  end

  # Leaves out what only the whole sweep runs, and has a failed example say
  # how to run it again.
  def configure(config)
    config.filter_run_excluding whole_sweep: true unless WHOLE
    config.after(:each, :swept) do |example|
      RSpec.configuration.reporter.message("  (sampled with SWEEP_SEED=#{SEED}#{' SWEEP=all' if WHOLE}#{' SLOW=1' if SPEC_SLOW}: #{example.location})") if example.exception
    end
  end
end

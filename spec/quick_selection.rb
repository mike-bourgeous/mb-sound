# Selection for `rake spec:quick` (test-tiers-1, 2026-10-25): the
# maintainer's everyday rule, "the 95% coverage set plus the spec files of
# directly changed units" (merges still run the full suite, slow tier
# included).  The spec files run are:
#
# - the covering set in spec/quick_map.json: the cheapest spec files (by
#   their last measured times) that reach 95% of the lib/ branches the whole
#   suite reaches, from per-file coverage (`rake spec:quick:map`);
# - for each lib/ file that changed, the spec files that reach what the covering
#   set doesn't of it (the map's `reach`: the cheapest ones that together do),
#   so a change runs what covers it whatever its spec files are called;
# - ALWAYS: whole-library guards and the property sweeps (buffer-size
#   invariance, take replays, the graph sweep, the relation fuzzer), which no
#   unit name points at;
# - the spec files of units changed since the merge-base with master-ai
#   (#direct): the mirror path (lib/a/b.rb -> spec/lib/a/b_spec.rb, bin/x.rb
#   -> spec/bin/x_spec.rb, ext/mb/sound/fast_x/ -> spec/ext/mb/sound/fast_x_spec.rb),
#   spec files named after the file (tone.rb -> tone_gain_spec.rb), and spec
#   files whose top-level describe names its class or module;
# - changed and untracked spec files, and spec files newer than the map.
#
# Replayed on 143 fix commits (research-test-selection, rule_replay.rb), the
# rule selected every spec file a fix changed for 80% of them (89% of the
# commit/spec pairs).  What it misses runs before and after every merge.
require 'json'
require 'set'
require 'shellwords'

module QuickSelection
  ROOT = File.expand_path('..', __dir__)
  MAP_PATH = File.join(ROOT, 'spec', 'quick_map.json')
  TARGET = 0.95
  RUN_FILE = 'run.json' # (in a coverage directory: see #note_run)

  ALWAYS = %w[
    spec/spec_hygiene_spec.rb
    spec/us_spelling_spec.rb
    spec/proc_paths_spec.rb
    spec/warning_guard_spec.rb
    spec/quick_selection_spec.rb
    spec/lib/mb/sound/buffer_size_invariance_spec.rb
    spec/lib/mb/sound/buffer_size_invariance_synth_spec.rb
    spec/lib/mb/sound/take_spec.rb
    spec/lib/mb/sound/take/replay_saves_spec.rb
    spec/lib/mb/sound/graph_sweep_spec.rb
    spec/lib/mb/sound/relation_fuzz_spec.rb
    spec/lib/mb/sound/session_fuzz_spec.rb
    spec/lib/mb/sound/sample_stretch_attack_sweep_spec.rb
    spec/lib/mb/sound/held_voice_pitch_spec.rb
    spec/lib/mb/sound/sequence/transform_parity_spec.rb
    spec/lib/mb/sound/library/generators_endless_spec.rb
    spec/lib/mb/sound/session/live_clip_spec.rb
    spec/lib/mb/sound/graph_node/dsl_shadowing_spec.rb
    spec/lib/mb/sound/name_clash_guard_spec.rb
    spec/lib/mb/sound/midi/one_based_guard_spec.rb
    spec/lib/mb/sound/output_open_guard_spec.rb
    spec/lib/mb/sound/ui/term_integration_spec.rb
    spec/lib/mb/sound/ui/overlay_guard_spec.rb
    spec/valgrind/memcheck_selection_spec.rb
    spec/docs_index_spec.rb
    spec/data_member_names_spec.rb
    spec/lib/mb/sound/audio_io_boundary_spec.rb
    spec/lib/mb/sound/module_method_names_spec.rb
    spec/lib/mb/sound/output_api_guard_spec.rb
    spec/lib/mb/sound/render_path_guard_spec.rb
    spec/lib/mb/sound/sandbox_sessions_guard_spec.rb
    spec/lib/mb/sound/sequence/time_math_guard_spec.rb
    spec/lib/mb/sound/session/ivar_layout_spec.rb
    spec/lib/mb/sound/spawn_sites_spec.rb
    spec/lib/mb/sound/weak_maps_spec.rb
  ].freeze

  Selection = Struct.new(:specs, :reasons, :changed, :map, keyword_init: true)

  module_function

  def load_map(path = MAP_PATH)
    File.exist?(path) ? JSON.parse(File.read(path)) : nil
  end

  def spec_files
    Dir.chdir(ROOT) { Dir['spec/**/*_spec.rb'].sort }
  end

  # Top-level describe names of every spec file (constants or strings)
  def describes
    @describes ||= spec_files.to_h do |s|
      text = File.read(File.join(ROOT, s))
      [s, text.scan(/^\s*RSpec\.describe[ (]+([A-Z][\w:]*|'[^']*'|"[^"]*")/).flatten.map { |d| d.delete(%q('")) }]
    end
  end

  def camel(s) = s.split('_').map(&:capitalize).join

  # Files outside lib/, bin/, and ext/ that no unit name points at, with
  # the spec files or directories that check them (test-infra-1,
  # 2026-10-30: term-extract-1's Rakefile change broke the Rakefile text
  # guard in parallel_specs_spec.rb, which nothing selected).
  PATH_RULES = [
    [%r{\ARakefile\z}, %w[spec/parallel_specs_spec.rb spec/quick_selection_spec.rb spec/merge_gate_spec.rb spec/valgrind/memcheck_selection_spec.rb]],
    [%r{\Aspec/spec_helper\.rb\z}, %w[spec/spec_hygiene_spec.rb spec/warning_guard_spec.rb spec/stale_extensions_spec.rb]],
    [%r{\Aspec/time_budgets\.yml\z|\Aspec/host_speed_bench\.rb\z}, %w[spec/parallel_specs_spec.rb]],
    [%r{\Aspec/quick_map\.json\z}, %w[spec/quick_selection_spec.rb]],
    [%r{\Aspec/valgrind/}, %w[spec/valgrind/memcheck_selection_spec.rb]],
    [%r{\Aspec/support/plan_helpers\.rb\z}, %w[spec/lib/mb/sound/plan]],
    [%r{\Aspec/support/gc_stress_load\.rb\z}, %w[spec/ext/mb/sound]],
    [%r{\Aspec/support/(fork_script|smoke_runs|subprocess_\w+)\.rb\z|\Aspec/subprocess_\w+\.rb\z}, %w[spec/bin]],
    # (param_guard_spec checks every presets/ param line; track_knobs_spec
    # the curated knobs each preset ships: reese-slope-1's choice param
    # passed spec:quick and failed the merge gate)
    [%r{\Apresets/}, %w[spec/lib/mb/sound/library_spec.rb spec/bin/save_presets_spec.rb spec/lib/mb/sound/param_guard_spec.rb spec/lib/mb/sound/arrangement/track_knobs_spec.rb]],
    [%r{\Agolden/}, %w[spec/lib/mb/sound/sound_guard_spec.rb]],
    [%r{\Agems/mb-term/}, %w[spec/lib/mb/sound/ui/term_integration_spec.rb]],
  ].freeze

  # Spec files of the unit at +path+: a lib/, bin/, or ext/ path, a spec
  # helper (spec/support/x.rb or spec/x.rb -> spec files named x or x_*),
  # or a PATH_RULES path
  def direct(path, specs = spec_files)
    ruled = PATH_RULES.select { |re, _| path.match?(re) }.flat_map { |_, list| list }
    ruled = ruled.flat_map { |p| p.end_with?('_spec.rb') ? [p] : specs.select { |s| s.start_with?("#{p}/") } } & specs
    ruled | direct_unit(path, specs)
  end

  def direct_unit(path, specs)
    case path
    when %r{\Aspec/(?:support/|valgrind/)?(\w+)\.rb\z}
      base = $1
      return [] if base.end_with?('_spec')

      specs.select { |s| sb = File.basename(s, '_spec.rb'); sb == base || sb.start_with?("#{base}_") }
    when %r{\Abin/(.+)\.rb\z}
      ["spec/bin/#{$1}_spec.rb"] & specs
    when %r{\Aext/mb/(sound/)?(fast_\w+)/}, %r{\Aext/mb/(sound/)?(fast_\w+)\z}
      ["spec/ext/mb/#{$1}#{$2}_spec.rb"] & specs
    when %r{\Alib/(.+)\.rb\z}
      rel = $1
      base = File.basename(rel)
      const = rel.split('/').map { |p| p == 'mb' ? 'MB' : camel(p) }.join('::')
      short = camel(base)
      specs.select do |s|
        sb = File.basename(s, '_spec.rb')
        s == "spec/lib/#{rel}_spec.rb" || sb == base || sb.start_with?("#{base}_") ||
          describes.fetch(s, []).any? { |d| d == const || d == short || d.end_with?("::#{short}") }
      end
    else
      []
    end
  end

  def git(*args) = Dir.chdir(ROOT) { IO.popen(['git', *args], &:read) }

  # Files changed since the merge-base of HEAD and +base+, including the
  # working tree and untracked files.
  def changed_files(base = nil)
    base = 'master-ai' if base.to_s.empty?
    mb = git('merge-base', 'HEAD', base).strip
    raise "spec:quick: no merge-base with #{base}" if mb.empty?

    (git('diff', '--name-only', mb).lines + git('ls-files', '--others', '--exclude-standard').lines).map(&:chomp).uniq
  end

  def select(base: nil, changed: nil, map: load_map)
    changed ||= changed_files(base)
    specs = spec_files
    reasons = Hash.new { |h, k| h[k] = [] }
    known = (map && map['specs_known'] || []).to_set
    (map && map['cover'] || []).each { |s| reasons[s] << :cover }
    ALWAYS.each { |s| reasons[s] << :always }
    changed.each do |f|
      if f.start_with?('spec/') && f.end_with?('_spec.rb')
        reasons[f] << :changed
      else
        direct(f, specs).each { |s| reasons[s] << :"unit #{f}" }
        (map && map.dig('reach', f) || []).each { |s| reasons[s] << :"reach #{f}" }
      end
    end
    uncovered = (map && map['uncovered'] || []).to_set
    specs.each { |s| reasons[s] << (uncovered.include?(s) ? :uncovered : :new) unless map.nil? || known.include?(s) }
    reasons.select! { |s, _| specs.include?(s) }
    Selection.new(specs: reasons.keys.sort, reasons: reasons, changed: changed, map: map)
  end

  def describe(sel, times: {})
    total = times.values.sum
    t = sel.specs.sum { |s| times[s] || 0 }
    counts = Hash.new(0)
    sel.reasons.each_value { |r| counts[r.first[/\A\w+/].to_sym] += 1 }
    m = sel.map
    puts "spec:quick: #{sel.specs.length} of #{spec_files.length} spec files" \
         "#{total > 0 ? format(' (%.0f s of %.0f s of last measured example time, %.0f%%)', t, total, 100 * t / total) : ''}: " \
         "#{counts[:cover]} covering set, #{counts[:always]} always, #{counts[:unit]} changed units, #{counts[:reach]} more that reach changed files, #{counts[:changed]} changed specs, #{counts[:new]} newer than the map" \
         "#{counts[:uncovered] > 0 ? ", #{counts[:uncovered]} without coverage in it" : ''}"
    if m
      puts "spec:quick: map from #{m['generated']} (#{m['sha']}): #{m['cover'].length} files reach #{(100 * m['target']).round}% of #{m['branches']} lib/ branches"
    else
      puts 'spec:quick: no spec/quick_map.json (rake spec:quick:map); running ALWAYS and the changed units only'
    end
    sel.reasons.select { |_, r| r.any? { |x| x.match?(/\A(unit|reach) /) || x == :changed } }.each do |s, r|
      puts "  #{s}  <- #{r.map { |x| x.to_s.sub(/\A(unit|reach) /, '') }.uniq.join(', ')}"
    end
  end

  # What a coverage run started now covers: its date, commit, and spec files.
  def this_run
    { 'generated' => Time.now.strftime('%Y-%m-%d'), 'sha' => git('rev-parse', '--short', 'HEAD').strip, 'specs' => spec_files }
  end

  # Notes #this_run in +cov_dir+, as its coverage run starts.
  def note_run(cov_dir)
    File.write(File.join(cov_dir, RUN_FILE), JSON.pretty_generate(this_run))
  end

  # Reads a per-file coverage directory (spec/support/per_file_coverage.rb)
  # and +times+ ({ spec file => seconds }) and returns the map: the cheapest
  # spec files reaching TARGET of the lib/ branches the suite reaches
  # (lazy greedy set cover, most new branches per second first).
  #
  # The map names the commit and the spec files of the coverage run (#note_run),
  # not of today, for coverage kept and read again later.
  def build_map(cov_dir, times, target: TARGET)
    run_path = File.join(cov_dir, RUN_FILE)
    run = File.exist?(run_path) ? JSON.parse(File.read(run_path)) : this_run
    branches = Hash.new { |h, k| h[k] = Set.new }
    free = Set.new
    parts = Hash.new { |h, k| h[k] = {} } # (lib/ file => { spec file => its lines and branches it reaches })
    loaded = Hash.new { |h, k| h[k] = Set.new } # (... => those that loading the library reaches)
    Dir[File.join(cov_dir, '*.json')].grep(%r{/\d+\.json\z}).each do |f|
      d = JSON.parse(File.read(f))
      d['baseline'].each do |p, c|
        next unless p.start_with?('lib/')

        c['b'].each { |k| free << "#{p}\0#{k}" }
        loaded[p].merge(c['l'], c['b'])
      end
      d['files'].each do |spec, h|
        next if spec.start_with?('/') # (a spec file a spec wrote and ran: parallel_specs_spec)

        h.each do |p, c|
          next unless p.start_with?('lib/')

          c['b'].each { |k| branches[spec] << "#{p}\0#{k}" }
          (parts[p][spec] ||= Set.new).merge(c['l'], c['b'])
        end
      end
    end
    ids = {}
    masks = branches.to_h do |s, el|
      m = 0
      (el - free).each { |e| m |= 1 << (ids[e] ||= ids.size) }
      [s, m]
    end
    pop = ->(i) { i.zero? ? 0 : i.to_s(2).count('1') }
    score = ->(s, g) { g / [times[s] || 0.5, 0.05].max }
    cand = masks.map { |s, m| [score.(s, pop.(m)), s] }.sort_by { |sc, s| [-sc, s] }
    covered = 0
    n = 0
    order = []
    while n < target * ids.size && !cand.empty?
      _, s = cand.shift
      g = pop.(masks[s] & ~covered)
      sc = score.(s, g)
      if cand.empty? || sc >= cand.first[0]
        break if g.zero?

        covered |= masks[s]
        n += g
        order << s
      else
        cand.insert(cand.bsearch_index { |c, _| c < sc } || cand.length, [sc, s])
      end
    end
    covered_specs = branches.keys.to_set
    {
      'about' => 'Covering set for rake spec:quick: the cheapest spec files reaching `target` of the lib/ branches the suite reaches (per-file coverage, spec/support/per_file_coverage.rb); `rake spec:quick:map` regenerates it.  See spec/quick_selection.rb.',
      'generated' => run['generated'],
      'sha' => run['sha'],
      'target' => target,
      'branches' => ids.size,
      'seconds' => order.sum { |s| times[s] || 0 }.round(1),
      'suite_seconds' => times.values.sum.round(1),
      'specs_known' => run['specs'].select { |s| covered_specs.include?(s) },
      # (nothing in the everyday tier, or the process that ran it died)
      'uncovered' => run['specs'].reject { |s| covered_specs.include?(s) },
      'cover' => order.sort,
      # lib/ file => what else to run when it changes (see .reach)
      'reach' => parts.keys.sort.to_h { |p| [p, reach(parts[p], loaded[p], order | direct(p, run['specs']), times)] }.reject { |_, v| v.empty? },
    }
  end
  # The cheapest spec files that reach every line and branch of one lib/ file
  # that the suite does and +chosen+ (what runs anyway) don't, from +by+ ({ spec
  # file => what it reaches of it }) less +loaded+: most new ones per second
  # first, then without those the others make needless.
  def reach(by, loaded, chosen, times)
    have = by.values_at(*(chosen & by.keys)).reduce(loaded, :|)
    left = by.values.reduce(Set.new, :|) - have
    picked = []
    until left.empty?
      best = by.keys.max_by { |s| [(by[s] & left).size / [times[s] || 0.5, 0.05].max, s] }
      picked << best
      left -= by[best]
    end
    all = by.values.reduce(Set.new, :|) - have
    picked.dup.each { |s| picked -= [s] if (all - by.values_at(*(picked - [s])).reduce(Set.new, :|)).empty? }
    picked.sort
  end
end

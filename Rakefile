require "bundler/gem_tasks"
require 'rake/extensiontask'
require 'shellwords'

require 'mb-util'
MB::U.sigquit_backtrace

task :default => :spec

# Parallel extension builds (omnibus11, 2026-10-22).  `rake compile` builds
# the extensions side by side, up to rake's thread pool (-j N; the default
# is the CPU count + 3), each with one plain `make` (MAKE_JOBS=N adds make's
# own -j; most extensions are one or two sources, so the gain is across
# extensions).  rake-compiler runs extconf and make inside
# `chdir(tmp_path) { sh ... }`, which changes the whole process's directory:
# two extensions built at once (rake -m, or a multitask) raised "conflicting
# chdir during another chdir block".  This module keeps that directory per
# thread and hands it to each command as `sh(..., chdir:)` instead, so the
# process never changes directory.  Each extension builds in its own
# tmp/<platform>/<name>/<ruby>/ and installs its own lib/**/<name>.so.
module ParallelExtensionBuild
  def chdir(dir, *args, **opts, &block)
    return super unless block

    prev = Thread.current[:mb_ext_chdir]
    Thread.current[:mb_ext_chdir] = File.expand_path(dir, prev || Dir.pwd)
    rake_output_message "cd #{dir}" if verbose
    begin
      yield
    ensure
      Thread.current[:mb_ext_chdir] = prev
    end
  end
  alias cd chdir

  def sh(*cmd, &block)
    dir = Thread.current[:mb_ext_chdir]
    return super unless dir

    opts = cmd.last.is_a?(Hash) ? cmd.pop.dup : {}
    opts[:chdir] ||= dir
    super(*cmd, opts, &block)
  end

  def cp(src, dest, **opts)
    dir = Thread.current[:mb_ext_chdir]
    return super unless dir

    super(File.expand_path(src, dir), File.expand_path(dest, dir), **opts)
  end

  private

  def make
    jobs = ENV['MAKE_JOBS'].to_i
    jobs > 1 ? "#{super} -j#{jobs}" : super
  end
end
Rake::ExtensionTask.prepend(ParallelExtensionBuild)

# The per-platform compile task (every extension's compile:<name>:<platform>
# as a prerequisite) runs its prerequisites in rake's thread pool.  Defined
# before the extension tasks, which add their prerequisites to it.
multitask "compile:#{RUBY_PLATFORM}"

Rake::ExtensionTask.new 'mb-fast_sound' do |ext|
  ext.name = 'fast_sound'
  ext.ext_dir = 'ext/mb/fast_sound'
  ext.lib_dir = 'lib/mb'
end

Rake::ExtensionTask.new 'mb-sound-fast_resample' do |ext|
  ext.name = 'fast_resample'
  ext.ext_dir = 'ext/mb/sound/fast_resample'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_wavetable' do |ext|
  ext.name = 'fast_wavetable'
  ext.ext_dir = 'ext/mb/sound/fast_wavetable'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_delay' do |ext|
  ext.name = 'fast_delay'
  ext.ext_dir = 'ext/mb/sound/fast_delay'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_synth' do |ext|
  ext.name = 'fast_synth'
  ext.ext_dir = 'ext/mb/sound/fast_synth'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_clip' do |ext|
  ext.name = 'fast_clip'
  ext.ext_dir = 'ext/mb/sound/fast_clip'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_arithmetic' do |ext|
  ext.name = 'fast_arithmetic'
  ext.ext_dir = 'ext/mb/sound/fast_arithmetic'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_envelope' do |ext|
  ext.name = 'fast_envelope'
  ext.ext_dir = 'ext/mb/sound/fast_envelope'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_resonator' do |ext|
  ext.name = 'fast_resonator'
  ext.ext_dir = 'ext/mb/sound/fast_resonator'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_filter' do |ext|
  ext.name = 'fast_filter'
  ext.ext_dir = 'ext/mb/sound/fast_filter'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_loudness' do |ext|
  ext.name = 'fast_loudness'
  ext.ext_dir = 'ext/mb/sound/fast_loudness'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_dynamics' do |ext|
  ext.name = 'fast_dynamics'
  ext.ext_dir = 'ext/mb/sound/fast_dynamics'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_recipe' do |ext|
  ext.name = 'fast_recipe'
  ext.ext_dir = 'ext/mb/sound/fast_recipe'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_lofi' do |ext|
  ext.name = 'fast_lofi'
  ext.ext_dir = 'ext/mb/sound/fast_lofi'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_generative' do |ext|
  ext.name = 'fast_generative'
  ext.ext_dir = 'ext/mb/sound/fast_generative'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_latency' do |ext|
  ext.name = 'fast_latency'
  ext.ext_dir = 'ext/mb/sound/fast_latency'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_texture' do |ext|
  ext.name = 'fast_texture'
  ext.ext_dir = 'ext/mb/sound/fast_texture'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_sampler' do |ext|
  ext.name = 'fast_sampler'
  ext.ext_dir = 'ext/mb/sound/fast_sampler'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_ui' do |ext|
  ext.name = 'fast_ui'
  ext.ext_dir = 'ext/mb/sound/fast_ui'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_unison' do |ext|
  ext.name = 'fast_unison'
  ext.ext_dir = 'ext/mb/sound/fast_unison'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_control' do |ext|
  ext.name = 'fast_control'
  ext.ext_dir = 'ext/mb/sound/fast_control'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_audio' do |ext|
  ext.name = 'fast_audio'
  ext.ext_dir = 'ext/mb/sound/fast_audio'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_midi' do |ext|
  ext.name = 'fast_midi'
  ext.ext_dir = 'ext/mb/sound/fast_midi'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_plan' do |ext|
  ext.name = 'fast_plan'
  ext.ext_dir = 'ext/mb/sound/fast_plan'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_loop' do |ext|
  ext.name = 'fast_loop'
  ext.ext_dir = 'ext/mb/sound/fast_loop'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_reverb' do |ext|
  ext.name = 'fast_reverb'
  ext.ext_dir = 'ext/mb/sound/fast_reverb'
  ext.lib_dir = 'lib/mb/sound'
end

Rake::ExtensionTask.new 'mb-sound-fast_convolve' do |ext|
  ext.name = 'fast_convolve'
  ext.ext_dir = 'ext/mb/sound/fast_convolve'
  ext.lib_dir = 'lib/mb/sound'
end

# mb-term's native grid and VT (gems/mb-term; fast_ui's Grid subclasses
# the grid)
Rake::ExtensionTask.new 'mb-term-fast_term' do |ext|
  ext.name = 'fast_term'
  ext.ext_dir = 'gems/mb-term/ext/mb/term/fast_term'
  ext.lib_dir = 'gems/mb-term/lib/mb/term'
end

# A source added to or removed from an extension leaves its Makefile stale
# (mkmf lists the sources extconf found; term-2, 2026-10-31: a new vt.c was
# left out of fast_term.so, which then failed to load with an undefined
# symbol).  Such Makefiles are deleted before compiling, so extconf runs
# again.
task :refresh_makefiles do
  Dir[File.join(__dir__, 'tmp', RUBY_PLATFORM, '*', '*', 'Makefile')].each do |mk|
    text = File.read(mk)
    srcdir = text[/^srcdir = (.*)$/, 1] or next
    listed = text[/^ORIG_SRCS = (.*)$/, 1].to_s.split
    found = Dir[File.join(File.expand_path(srcdir, File.dirname(mk)), '*.{c,cc,cpp,cxx}')].map { |f| File.basename(f) }
    next if listed.sort == found.sort

    puts "compile: #{File.dirname(mk).delete_prefix("#{__dir__}/")}: sources changed (new: #{(found - listed).join(' ')}; gone: #{(listed - found).join(' ')}), extconf runs again"
    File.delete(mk)
  end
end
Rake::Task['compile'].prerequisites.unshift('refresh_makefiles')


# Valgrind memcheck of the C extensions (`bundle exec rake memcheck`), using
# ruby_memcheck, which runs rspec under Valgrind and filters out Ruby's own
# leaks.  Invalid reads/writes are reported wherever they happen; leaks only
# when an extension's code is on the allocation stack.  Needs valgrind >=
# 3.20 (apt install valgrind).  Takes several minutes.
#
# The spec files run in several Valgrind processes at once, split by their
# last memcheck times (spec/valgrind/memcheck_parallel.rb: logs in
# tmp/memcheck/, merged per-example times in tmp/memcheck_times.json,
# per-file times shared by every worktree in the main checkout's
# tmp/memcheck_file_times.json).
#
#   MEMCHECK_PARALLEL=N                             N Valgrind processes (default:
#                                                   the fewest near the best expected
#                                                   time, at most half the CPUs and one
#                                                   per 2.5 GB of available memory)
#   MEMCHECK_SPECS="spec/a_spec.rb spec/b_spec.rb"  run other specs
#   MEMCHECK_GEN_SUPPRESSIONS=1                     print suppressions for errors
#   MEMCHECK_GC_STRESS=1                           GC.stress during each extension call
#                                                   (spec/valgrind/gc_stress_calls.rb)
#   MEMCHECK_UNDEF=1                                also report uses of uninitialized
#                                                   values with an extension on the stack
#   rake memcheck:debug                             rebuild extensions at -O0 first
#
# Selective runs (spec/valgrind/memcheck_selection.rb has the rules):
#
#   rake memcheck:changed[BASE,TO]  only the specs for extensions changed since
#                                   the merge-base of HEAD and BASE (default
#                                   master-ai), up to TO (default: the working
#                                   tree, uncommitted and untracked included)
#     MEMCHECK_DRY=1                print the selection, don't run Valgrind
#     FULL=1                        run the full list
#   rake memcheck:status            the last full run (full runs are manual)
#                                   and whether the map is current
#   rake memcheck:map               rerecord spec/valgrind/memcheck_map.json
#                                   (natively, ~5 min; a full run does it too
#                                   unless MEMCHECK_MAP=0)
#   rake depend:check               compare ext depend files with the includes
#
# The full run is rare (maintainer decision 2026-10-18): a pre-release step,
# or a deliberate choice when hunting a hard-to-find leak; nothing makes it
# due by merge count or age.  It writes the stamp in the main checkout's
# tmp/memcheck_full.stamp (a record of the last one) and refreshes the map.
#
# The map must know the current ext/ structure (sources, headers,
# extensions, Fast* modules, includes, depend files): a branch that changes
# it runs `rake memcheck:map` and commits the map.  memcheck:changed refuses
# to run with a stale map (MEMCHECK_DRY=1 only warns), and
# spec/valgrind/memcheck_selection_spec.rb fails in the normal suite.
#
# Suppressions for known false positives go in spec/valgrind/ruby.supp (or
# ruby-4.0.supp etc. for one Ruby version).
# The spec list and the selection for `memcheck:changed` are in
# spec/valgrind/memcheck_selection.rb.
require_relative 'spec/valgrind/memcheck_selection'
MEMCHECK_SPECS = MemcheckSelection::SPECS

begin
  require 'ruby_memcheck'
  require 'ruby_memcheck/rspec/rake_task'

  # Valgrind stops writing a process's XML when it execs a program that
  # --trace-children-skip excludes (e.g. `sh -c ffmpeg ...`), and
  # ruby_memcheck aborts on the unterminated file.  Close such files before
  # parsing; a truncated file still reports any errors written before the
  # exec.
  module MemcheckTruncatedXml
    private def parse_valgrind_output
      valgrind_xml_files.each do |f|
        xml = File.read(f)
        next if xml.include?('</valgrindoutput>')
        # Cut after the last complete top-level element, then close the root
        ends = xml.to_enum(:scan, %r{<valgrindoutput>|</(?:preamble|args|status|error|errorcounts|suppcounts)>}).map { $~.end(0) }
        File.write(f, "#{xml[0...ends.last.to_i]}\n</valgrindoutput>\n")
      end
      super
    end
  end
  RubyMemcheck::TestTaskReporter.prepend(MemcheckTruncatedXml)

  # With MEMCHECK_UNDEF=1, Ruby's conservative GC stack scanning gives
  # thousands of uninitialized-value errors (gc_mark_set, is_pointer_to_heap,
  # ...), many while an extension is on the stack.  Keep only those where
  # the value is used in this project's extensions, or in a library they
  # called (libm, libsamplerate, ...), before control returns to libruby.
  module MemcheckUndefFilter
    # (and the gems/ extensions: mb-term's fast_term)
    EXT_DIRS = [File.join(__dir__, 'lib', ''), *Dir[File.join(__dir__, 'gems', '*', 'lib', '')]].freeze

    def skip?
      return super unless kind.start_with?('Uninit')

      stack.frames.take_while { |f| !f.in_ruby? }.none? { |f| EXT_DIRS.any? { |d| f.obj.to_s.start_with?(d) } }
    end
  end
  RubyMemcheck::ValgrindError.prepend(MemcheckUndefFilter)

  # Built when the task runs, one per Valgrind process (its own temp
  # directory for the per-PID XML and loaded-features file; +io+ collects
  # its error report).  RubyMemcheck::Configuration creates the temp
  # directory, which would otherwise be left behind by every rake command.
  memcheck_config = lambda do |io|
    RubyMemcheck::Configuration.new(
      output_io: io,
      valgrind_options: [
        *RubyMemcheck::Configuration::DEFAULT_VALGRIND_OPTIONS,
        *(ENV['MEMCHECK_UNDEF'] == '1' ? ['--undef-value-errors=yes', '--track-origins=yes'] : []),
        # --trace-children=yes (a default) keeps the GC.stress `ruby -e` load
        # specs under Valgrind; ffmpeg and other tools run natively.  A
        # process that execs a skipped program leaves truncated XML, which
        # MemcheckTruncatedXml above cleans up.
        # jackd: the MIDI specs' dummy JACK server (spec/support/jack_dummy.rb),
        # started through setpriv.  df: JackDummy#shm_free runs `df -Pk
        # /dev/shm` while another JACK server is running (e.g. a soak), and
        # coreutils df always loses 144 bytes (definitely lost, realloc in
        # df; ux-fix-1, 2026-10-18: not ours, not gdb's libraries).
        '--trace-children-skip=*ffmpeg*,*ffprobe*,*gnuplot*,*/dot,*/git,*jackd*,*setpriv*,*/df',
        # Forked children that don't exec (fork_script) would repeat the
        # parent's leak report, so only exec'd programs report.
        '--child-silent-after-fork=yes',
      ],
      valgrind_suppressions_dir: 'spec/valgrind',
      valgrind_generate_suppressions: ENV['MEMCHECK_GEN_SUPPRESSIONS'] == '1',
    )
  end

  # Runs +specs+ under Valgrind in parallel processes (MemcheckParallel);
  # a full run (the whole list) then writes the full-run stamp and refreshes
  # the spec map (MEMCHECK_MAP=0 skips that).  Specs shrink their inputs and
  # skip memcheck_skip examples under Valgrind (MB_SOUND_MEMCHECK=1:
  # SPEC_MEMCHECK in spec/spec_helper.rb); per-example times go to
  # tmp/memcheck_times.json (for finding what to trim next).
  run_memcheck = lambda do |specs, full:|
    require_relative 'spec/valgrind/memcheck_parallel'
    MemcheckParallel.run(
      specs,
      config_for: memcheck_config,
      env: { 'MB_SOUND_MEMCHECK' => '1' },
      rspec_opts: ENV['MEMCHECK_GC_STRESS'] == '1' ? ['--require', './spec/valgrind/gc_stress_calls.rb'] : [],
    )
    if full
      stamp = MemcheckSelection.write_stamp
      puts "memcheck: full run recorded in #{MemcheckSelection.stamp_path} (#{stamp['commit'][0, 10]}#{stamp['dirty'] ? ', uncommitted changes' : ''})"
      Rake::Task['memcheck:map'].invoke unless ENV['MEMCHECK_MAP'] == '0'
    end
  end

  desc 'Run the C extension specs under Valgrind memcheck (MEMCHECK_SPECS=... for others)'
  task memcheck: :compile do
    specs = ENV['MEMCHECK_SPECS'].to_s.split
    run_memcheck.call(specs.empty? ? MEMCHECK_SPECS : specs, full: specs.empty?)
  end

  namespace :memcheck do
    desc 'Rebuild the extensions at -O0 (exact Valgrind line numbers), then run memcheck; `rake clobber compile` restores -O3'
    task :debug do
      # Later flags win, so these override extconf.rb's -O3.  -O0 disables
      # _FORTIFY_SOURCE, whose warning would fail -Werror.
      ENV['EXTRACFLAGS'] = "-O0 -U_FORTIFY_SOURCE #{ENV['EXTRACFLAGS']}"
      Rake::Task['clobber'].invoke # extconf flags are only read when tmp/ is empty
      Rake::Task['memcheck'].invoke
    end

    desc 'Memcheck only the specs for extensions changed since the merge-base with BASE (default master-ai); MEMCHECK_DRY=1 prints the selection, FULL=1 runs the full list'
    task :changed, [:base, :to] do |_, args|
      sel = MemcheckSelection.select(base: args[:base], to: args[:to])
      MemcheckSelection.describe(sel)
      puts MemcheckSelection.full_status
      puts 'FULL=auto no longer runs anything extra: full runs are manual (FULL=1)' if ENV['FULL'] == 'auto'
      full = sel.full? || ENV['FULL'] == '1'
      puts "FULL=1: running the full list (#{MEMCHECK_SPECS.length} globs)" if full && !sel.full?
      # A stale map could leave out specs; the full list doesn't use it (and
      # refreshes it afterwards)
      stale = MemcheckSelection.structure_message
      if stale
        abort "memcheck:changed: #{stale}" unless full || ENV['MEMCHECK_DRY'] == '1'

        puts "WARNING: #{stale}"
      end
      next if ENV['MEMCHECK_DRY'] == '1'
      next puts('memcheck:changed: nothing to run') if sel.empty? && !full

      Rake::Task[:compile].invoke
      run_memcheck.call(full ? MEMCHECK_SPECS : sel.specs, full: full)
    end
  end
rescue LoadError => e
  desc 'Run the C extension specs under Valgrind memcheck (needs the ruby_memcheck gem)'
  task(:memcheck) { abort "rake memcheck needs the ruby_memcheck gem (bundle install): #{e.message}" }
end

namespace :memcheck do
  desc 'Show the last full memcheck run (full runs are manual) and whether the selection map knows the current ext/'
  task :status do
    puts MemcheckSelection.full_status
    puts MemcheckSelection.structure_message || "#{MemcheckSelection::MAP_PATH} knows the current ext/ structure"
  end

  # In memcheck mode (MB_SOUND_MEMCHECK=1, as under Valgrind), so the map
  # lists the calls the Valgrind runs make (memcheck_skip examples left out)
  desc 'Record which extensions each memcheck spec calls (spec/valgrind/memcheck_map.json; native rspec, a few minutes)'
  task :map do
    sh({ 'MEMCHECK_MAP' => '1', 'MB_SOUND_MEMCHECK' => '1' }, 'bundle', 'exec', 'rspec', *MemcheckSelection.spec_files)
  end
end

# (end of the memcheck section: changes above this line, from "# Valgrind
# memcheck", make memcheck:changed run the full list; see
# MemcheckSelection.rakefile_section)

# The specs of the gems in gems/ (mb-term: the terminal UI's generic
# layers), each in its own rspec process from its own directory with its own
# bundle, so they run without mb-sound loaded (spec/gem_specs.rb).  Returns
# true if they all pass.
require_relative 'spec/gem_specs'
def run_gem_specs = GemSpecs.run

desc 'The suite in one rspec process (bundle exec rspec; the default task), after compiling'
task spec: :compile do
  sh 'bundle', 'exec', 'rspec'
end

namespace :spec do
  desc "The specs of the gems in gems/ (mb-term), each in its own process without mb-sound (spec:parallel, spec:quick, and spec:full run them too)"
  task gems: :compile do
    abort 'spec:gems: failures' unless run_gem_specs
  end

  desc 'Run the specs in PARALLEL rspec processes (default: half the CPUs, capped by available memory), then list the slowest files and examples (SPECS="spec/lib ..." for a subset; the gems/ specs too without SPECS)'
  task parallel: :compile do
    require_relative 'spec/parallel_specs'
    ok = ParallelSpecs.run_default(patterns: ENV['SPECS'].to_s.split)
    abort 'spec:parallel: failures' unless ok & (ENV['SPECS'].to_s.empty? ? run_gem_specs : true) # (& runs the gems' specs either way)
  end

  desc 'The everyday subset: the 95% covering set, ALWAYS guards, and the specs of units changed since master-ai (spec/quick_selection.rb; QUICK_DRY=1 lists, BASE=ref)'
  task quick: :compile do
    require_relative 'spec/parallel_specs'
    require_relative 'spec/quick_selection'
    sel = QuickSelection.select(base: ENV['BASE'])
    QuickSelection.describe(sel, times: ParallelSpecs.known_times)
    next if ENV['QUICK_DRY'] == '1'

    ok = ParallelSpecs.run_default(patterns: sel.specs)
    abort 'spec:quick: failures' unless ok & run_gem_specs # (a few seconds; & runs them either way)
  end

  namespace :quick do
    desc 'Record the covering set for spec:quick (spec/quick_map.json): the suite once with per-file coverage (+50% time), then a greedy set cover'
    task map: :compile do
      require 'tmpdir'
      require_relative 'spec/parallel_specs'
      require_relative 'spec/quick_selection'
      # The coverage run's own times are 50% slow: keep the times from before it
      times_path = ParallelSpecs::TIMES_PATH
      saved = File.exist?(times_path) ? File.read(times_path) : nil
      times = ParallelSpecs.known_times
      abort "spec:quick:map: no #{times_path}: run rake spec:parallel once first" if times.empty?

      # QUICK_COV=dir keeps the coverage there (and reuses it if it has a run)
      keep = ENV['QUICK_COV']
      Dir.mktmpdir('quick-map') do |tmp|
        dir = keep || tmp
        if keep && Dir[File.join(keep, '*.json')].any? { |f| File.basename(f) != QuickSelection::RUN_FILE }
          puts "spec:quick:map: reusing the coverage in #{keep}"
        else
          FileUtils.mkdir_p(dir)
          QuickSelection.note_run(dir)
          ENV['MB_SOUND_COVERAGE_PER_FILE'] = dir
          ENV['MB_SOUND_SPEC_BUDGET'] = 'report' # (coverage makes examples slower than their budgets)
          ok = ParallelSpecs.run_default
          ENV.delete('MB_SOUND_COVERAGE_PER_FILE')
          File.write(times_path, saved) if saved
          abort 'spec:quick:map: failures in the coverage run (no map written)' unless ok
        end

        map = QuickSelection.build_map(dir, times)
        File.write(QuickSelection::MAP_PATH, JSON.pretty_generate(map) + "\n")
        puts format('spec:quick:map: %d spec files (%.0f s of %.0f s) reach %d%% of %d lib/ branches; wrote %s',
                    map['cover'].length, map['seconds'], map['suite_seconds'], (100 * map['target']).round, map['branches'], QuickSelection::MAP_PATH)
      end
    end
  end

  desc 'spec:parallel with the :slow tier included (SLOW=1; the suite before and after merges)'
  task :full do
    ENV['SLOW'] = '1'
    Rake::Task['spec:parallel'].invoke
  end

  desc 'The big sweeps whole (every setting of every class and library sound in every state; suites run a sample: spec/support/sweep_sample.rb), about 11 min at PARALLEL=12; the soak of merge:batch runs it (SWEEP_SEED=n repeats its draws)'
  task sweeps: :compile do
    ENV['SWEEP'] = 'all' # (first: the runner picks its file of times as it loads)
    ENV['SLOW'] = '1'
    ENV['MB_SOUND_SPEC_BUDGET'] = 'report' # (the budgets are the samples')
    require_relative 'spec/parallel_specs'
    require_relative 'spec/support/sweep_sample'
    abort 'spec:sweeps: failures' unless ParallelSpecs.run_default(patterns: SweepSample::FILES)
  end

  # (check-mode-fixes-1: the first whole-suite check-mode run found
  # mismatches and check-harness bugs the trains' near-the-change check
  # runs never met)
  desc 'The whole suite with every kernel in check mode (MB_SOUND_KERNELS=check: each C kernel beside its Ruby mirror; check_skip examples left out, time budgets reported; ~1.5 h at PARALLEL=6, 45 min at 12), then the count of mirror mismatches'
  task check: :compile do
    require_relative 'spec/parallel_specs'
    ENV['MB_SOUND_KERNELS'] = 'check'
    ENV['MB_SOUND_SPEC_BUDGET'] = 'report' # (every kernel runs twice: budgets measure nothing here)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ok = ParallelSpecs.run_default(patterns: ENV['SPECS'].to_s.split)
    since = Time.now - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
    logs = Dir[File.join(__dir__, 'tmp', 'parallel', '*.log')].select { |f| File.mtime(f) >= since }
    kernels = logs.flat_map { |f| File.read(f).scan(/kernel (\w+): (?:the (?:result|state) differs|argument \d+ differs)/).flatten }.tally
    puts format('spec:check: %d mirror mismatch%s%s in %.1f min', kernels.values.sum, kernels.values.sum == 1 ? '' : 'es',
                kernels.empty? ? '' : " (#{kernels.map { |k, n| "#{k} #{n}" }.join(', ')})",
                (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) / 60.0)
    abort 'spec:check: failures' unless ok && kernels.empty?
  end
end

# The merge train (spec/merge_gate.rb; the maintainer's choice, 2026-10-30):
# a short gate per merge, one full run per batch of merges.
namespace :merge do
  desc 'Per-merge gate: compile, the specs of units changed on either side of the merge (from the merge-base of its parents), ALWAYS, guards, gem specs (no args: the merge in progress or HEAD; [sha]: that merge commit; [ours,theirs]: two sides, working tree as the result; MERGE_DRY=1 lists)'
  task :gate, [:merge, :theirs] => :compile do |_, args|
    require_relative 'spec/merge_gate'
    abort 'merge:gate: FAILED' unless MergeGate.run(merge: args[:merge], theirs: args[:theirs])
  end

  desc 'Batch end, once per batch of merges: spec:full (SLOW=1), smoke, golden:check, and a soak: fuzzers (SOAK_SESSION=48, SOAK_RELATION=400, SOAK_HISTORY=40 seeds, about a minute), then spec:sweeps (about 11 min; SOAK_SWEEPS=0 leaves it out) (SOAK_BASE=n; BATCH_STEPS=suite,smoke,golden,soak; OUT=dir)'
  task batch: :compile do
    require_relative 'spec/merge_gate'
    abort 'merge:batch: FAILED' unless MergeGate.batch
  end
end

# The plan layer's full block-size sweep (user decision 2026-10-10: not run
# before every merge, only for branches that change the plan layer itself).
# The default suite runs plan comparisons at block sizes 1, 7, 128, 800, and
# one random size seeded by RSpec's seed; MB_SOUND_PLAN_FULL=1 runs the
# 21-size sweep (see spec/support/plan_helpers.rb).
PLAN_FULL_SPECS = %w[
  spec/lib/mb/sound/plan
  spec/lib/mb/sound/graph_node/feedback_loop_spec.rb
  spec/ext/mb/sound/fast_plan_spec.rb
  spec/ext/mb/sound/fast_loop_spec.rb
].freeze

# Paths whose changes make the full sweep due (plan:changed).
PLAN_FULL_PATHS = %w[
  lib/mb/sound/plan.rb
  lib/mb/sound/plan
  ext/mb/sound/fast_plan
  ext/mb/sound/fast_loop
  spec/support/plan_helpers.rb
].freeze

namespace :plan do
  desc 'Run the plan specs with the full 21-size block sweep (MB_SOUND_PLAN_FULL=1; ~1 min)'
  task full: :compile do
    sh({ 'MB_SOUND_PLAN_FULL' => '1' }, 'bundle', 'exec', 'rspec', *PLAN_FULL_SPECS)
  end

  desc 'Run plan:full if the branch changed the plan layer since the merge-base with BASE (default master-ai) by PLAN_FULL_LINES (default 50) lines or more; PLAN_DRY=1 only reports'
  task :changed, [:base] do |_, args|
    base = args[:base] || ENV['BASE'] || 'master-ai'
    merge_base = `git merge-base HEAD #{base.shellescape}`.strip
    abort "plan:changed: no merge-base with #{base}" if merge_base.empty?

    # Committed and uncommitted changes (git diff against the merge-base
    # includes the working tree), plus untracked files
    stats = `git diff --numstat #{merge_base} -- #{PLAN_FULL_PATHS.shelljoin}`.lines.map(&:split)
    untracked = `git ls-files --others --exclude-standard -- #{PLAN_FULL_PATHS.shelljoin}`.lines.map(&:chomp)
    lines = stats.sum { |add, del, _| add.to_i + del.to_i } + untracked.sum { |f| File.foreach(f).count rescue 0 }
    files = stats.map(&:last) + untracked
    threshold = Integer(ENV['PLAN_FULL_LINES'] || 50)
    due = lines >= threshold

    puts "plan:changed: #{files.length} plan-layer files changed since #{merge_base[0, 10]} (#{base}), #{lines} lines; " \
      "the full sweep is #{due ? 'DUE' : 'not needed'} (threshold #{threshold} lines)"
    files.first(20).each { |f| puts "  #{f}" }
    next if ENV['PLAN_DRY'] == '1' || !due

    Rake::Task['plan:full'].invoke
  end
end

# Sound guards (design/notes/sound_guards.md): the golden set of approved
# renders (golden/set.rb), compared by committed perceptual fingerprints.
# Piece names are task arguments (golden:check[techno,dnb]) or PIECES=a,b;
# PARALLEL=n renders at once (default 2); RUN=dir reuses a run's renders.
namespace :golden do
  golden_pieces = lambda do |names|
    require_relative 'lib/mb/sound/sound_guard'
    names = names.to_a + ENV['PIECES'].to_s.split(',')
    set = MB::Sound::SoundGuard::GoldenSet.load(__dir__)
    [set, set.select(names.map(&:strip).reject(&:empty?))]
  end

  desc 'Render the golden set (or the named pieces) and compare with the approved fingerprints; failures get a Bench set'
  task check: :compile do |_, args|
    set, pieces = golden_pieces.(args.extras)
    results = MB::Sound::SoundGuard::Runner.new(set).check(pieces, run_dir: ENV['RUN'])
    bad = results.reject { |r| r.status == :pass }
    abort "golden:check: #{bad.length} of #{results.length} not passing (#{bad.map { |r| "#{r.piece.name} #{r.status}" }.join(', ')})" unless bad.empty?
  end

  desc 'Render (or take from RUN=dir) and approve the named golden pieces (all when none named), writing their fingerprints'
  task approve: :compile do |_, args|
    set, pieces = golden_pieces.(args.extras)
    results = MB::Sound::SoundGuard::Runner.new(set).approve(pieces, run_dir: ENV['RUN'])
    abort 'golden:approve: some pieces failed to render' unless results.all?(&:ok?)
  end

  desc 'Re-extract the committed fingerprints from the approved renders (after a fingerprint format change)'
  task :refingerprint do |_, args|
    set, pieces = golden_pieces.(args.extras)
    MB::Sound::SoundGuard::Runner.new(set).refingerprint(pieces)
  end

  desc 'List the golden set'
  task :list do
    set, pieces = golden_pieces.([])
    pieces.each do |p|
      approved = File.exist?(set.fingerprint_path(p)) ? '' : ' (unapproved)'
      puts format('%-14s %-12s %s%s', p.name, p.genre, p.shell_command, approved)
    end
  end
end

namespace :depend do
  desc "Check every extension's depend file against the headers its sources include"
  task :check do
    problems = MemcheckSelection.depend_problems
    abort("depend:check:\n  #{problems.join("\n  ")}") unless problems.empty?
    puts "depend:check: #{MemcheckSelection.extensions.length} extensions OK"
  end
end

# design/notes/README.md, generated from the notes' summary blocks
# (spec/docs_index.rb), and the library catalog design/catalog.md, generated
# from the DSL's doc comments and the help topics (spec/catalog.rb, which
# loads mb-sound)
namespace :docs do
  desc "Write design/notes/README.md and design/catalog.md (the library catalog)"
  task :index do
    require_relative 'spec/docs_index'
    DocsIndex.write!
    puts "docs:index: #{DocsIndex.notes.length} notes in #{DocsIndex::GROUPS.length} groups"
    warning = DocsIndex.size_warning
    puts "WARNING: #{warning}" if warning

    require_relative 'spec/catalog'
    Catalog.write!
    puts "docs:index: design/catalog.md, #{Catalog.dsl_lines.length} DSL methods and #{Catalog.topics.length} help topics, " \
      "#{(Catalog.text.bytesize / 1000.0).round(1)} KB of #{(Catalog::BUDGET / 1000.0).round(1)} KB"
    problems = Catalog.problems
    puts "WARNING: catalog:\n  #{problems.join("\n  ")}" unless problems.empty?
  end

  desc "Check the generated index and catalog, the notes' summaries and Quick references, kept terms, and CLAUDE.md's size (warns over budget)"
  task :check do
    require_relative 'spec/docs_index'
    require_relative 'spec/catalog'
    problems = DocsIndex.note_problems + DocsIndex.quick_reference_problems + DocsIndex.stale_problems +
      DocsIndex.missing_terms.map { |s, t| "term in no doc (#{s}): #{t}" } +
      DocsIndex.dangling_references.map { |n| "CLAUDE.md names design/notes/#{n}.md, which doesn't exist" } +
      Catalog.problems + (Catalog.stale? ? ['design/catalog.md is stale: run `rake docs:index`'] : [])
    warning = DocsIndex.size_warning
    puts "WARNING: #{warning}" if warning
    abort("docs:check:\n  #{problems.join("\n  ")}") unless problems.empty?
    puts "docs:check: OK (CLAUDE.md #{(DocsIndex.claude_text.bytesize / 1000.0).round(1)} KB of #{(DocsIndex::BUDGET / 1000.0).round(1)} KB, " \
      "design/catalog.md #{(Catalog.text.bytesize / 1000.0).round(1)} KB of #{(Catalog::BUDGET / 1000.0).round(1)} KB)"
  end

  desc "CLAUDE.md's sections by size, then the files it imports"
  task :size do
    require_relative 'spec/docs_index'
    require_relative 'spec/catalog'
    DocsIndex.sections.each { |h, b| puts format('%7d  %s', b, h) }
    puts format('%7d  total (budget %d)', DocsIndex.claude_text.bytesize, DocsIndex::BUDGET)
    # @-imports load with CLAUDE.md but don't count toward its budget; the
    # catalog has its own (Catalog::BUDGET), collaboration.md none
    DocsIndex.imports.each do |path, bytes|
      budget = path == 'design/catalog.md' ? " (budget #{Catalog::BUDGET})" : ''
      puts format('%7d  imported: %s%s', bytes, path, budget)
    end
    puts format('%7d  loaded with CLAUDE.md', DocsIndex.claude_text.bytesize + DocsIndex.imports.sum(&:last))
  end
end

# A local release (release/local_release.rb, design/notes/release.md): .gem
# files for mb-sound, mb-term, the git-pinned mb-math and mb-util, and the
# locked registry gems in DIR/gems, installed into a fresh DIR/gem_home with
# no Bundler and no checkout; release:smoke runs the clean-room smoke test
# (release/clean_room_smoke.rb) there.
namespace :release do
  release_dir = -> { ENV['DIR'] || File.join(__dir__, 'tmp', 'release') }

  desc 'Build the .gem files into DIR/gems (default tmp/release) and install them into a fresh DIR/gem_home (no Bundler, extensions compiled at install)'
  task :local do
    require_relative 'release/local_release'
    release = MB::Sound::LocalRelease.new(release_dir.call)
    release.build
    release.install
  end

  desc 'Build the .gem files into DIR/gems only'
  task :build do
    require_relative 'release/local_release'
    MB::Sound::LocalRelease.new(release_dir.call).build
  end

  desc 'The clean-room smoke test in DIR (after release:local): render, play, help, library, the console, as a musician runs them'
  task :smoke do
    require_relative 'release/local_release'
    require_relative 'release/clean_room_smoke'
    abort 'release:smoke: failures' unless MB::Sound::CleanRoomSmoke.new(MB::Sound::LocalRelease.new(release_dir.call)).run
  end
end

# Runs the spec suite in several rspec processes (rake spec:parallel), with a
# per-file slowness report so slow specs stay visible instead of hidden by
# the parallelism (the maintainer prefers fixing slow specs; 2026-10-10).
#
# Files are split by their last measured times (tmp/spec_file_times.json,
# written after every parallel run; file sizes stand in for files without
# a time), longest first into the least loaded process.  Each run gets its
# own folder, tmp/parallel/<date>-<time>-<pid>/ (tmp/parallel/latest points
# at the newest; the last RunDirs::KEEP are kept), where each process writes
# progress to N.log and per-example JSON to N.json.  Spec processes already work side by side (per-process
# temp dirs and coverage files; JACK specs take turns through a lock file).
require 'json'
require 'yaml'
require 'fileutils'
require 'etc'
require 'rbconfig'
require_relative 'support/source_watch'
require_relative 'run_dirs'

module ParallelSpecs
  ROOT = File.expand_path('..', __dir__)
  OUT_DIR = File.join(ROOT, 'tmp', 'parallel')
  # (the slow tier, SLOW=1, keeps its own times: its files take longer; so do
  # the big sweeps run whole, SWEEP=all)
  TIMES_PATH = File.join(ROOT, 'tmp', ENV['SWEEP'] == 'all' ? 'spec_file_times_sweeps.json' : ENV['SLOW'] == '1' ? 'spec_file_times_full.json' : 'spec_file_times.json')
  # Time budgets per file and per example (see #check_budgets)
  BUDGETS_PATH = File.join(ROOT, 'spec', 'time_budgets.yml')
  # Each host's speed at each parallelism (see #host_speed), kept in the
  # main checkout's tmp/ (git's common directory's parent), not the
  # worktree's: batch and branch worktrees are new for every run, so each
  # measured the host again, and its idle readings put the Mac's scale
  # anywhere from x2.24 to x3.83 (batches 27-31, 2026-11-11): files near
  # their budgets failed one batch and passed the next.
  # MB_SOUND_SPEC_HOST_SPEED names another file.
  HOST_SPEED_PATH = ENV['MB_SOUND_SPEC_HOST_SPEED'].then { |e| File.expand_path(e) unless e.nil? || e.empty? } || begin
    common = IO.popen(['git', '-C', ROOT, 'rev-parse', '--path-format=absolute', '--git-common-dir'], err: File::NULL, &:read).to_s.strip
    main = File.dirname(common) if $?&.success? && !common.empty?
    File.join(main || ROOT, 'tmp', 'spec_host_speed.json')
  end
  HOST_SPEED_SCRIPT = File.join(ROOT, 'spec', 'host_speed_bench.rb')

  # Files slower than this (seconds) or examples slower than SLOW_EXAMPLE
  # are listed as slow after every run.
  SLOW_FILE = 8.0
  SLOW_EXAMPLE = 2.0
  # Examples growing RSS by more than this are listed (spec/support/rss_report.rb
  # records them; keep the two in step)
  RSS_GROWTH_MB = 200

  module_function

  def spec_files(patterns = nil)
    patterns = ['spec/**/*_spec.rb'] if patterns.nil? || patterns.empty?
    Dir.chdir(ROOT) { patterns.flat_map { |p| File.directory?(p) ? Dir["#{p}/**/*_spec.rb"] : Dir[p] }.uniq.sort }
  end

  def known_times(path = TIMES_PATH)
    File.exist?(path) ? JSON.parse(File.read(path)) : {}
  rescue JSON::ParserError
    {}
  end

  # Splits +files+ into +count+ groups of about equal expected time.
  def partition(files, count)
    times = known_times
    # Unmeasured files: about 1 s per 3 KB of spec (a rough fit)
    weight = ->(f) { times[f] || File.size(File.join(ROOT, f)) / 3000.0 }
    groups = Array.new(count) { [] }
    loads = Array.new(count, 0.0)
    files.sort_by { |f| -weight.(f) }.each do |f|
      i = loads.each_with_index.min_by(&:first).last
      groups[i] << f
      loads[i] += weight.(f)
    end
    groups.zip(loads).reject { |g, _| g.empty? }
  end

  # Available memory per spec process for #default_count: the largest
  # process peaked near 1.1 GB on 2026-10-24 (most stay under 0.7 GB), so
  # 1.5 GB of MemAvailable each leaves room for the rest of the machine.
  MEMORY_PER_PROCESS = 1.5 * 1024**3

  # The number of spec processes: PARALLEL when set, else half the CPUs
  # (hyperthreads: example time grew 21% from 2 to 8 processes on the
  # 8-core i9, where 8 was the knee), capped by available memory
  # (maintainer, 2026-10-25).  Returns [count, reason].
  def default_count(env = ENV)
    return [Integer(env['PARALLEL']), 'PARALLEL'] if env['PARALLEL'] && !env['PARALLEL'].empty?

    half = [Etc.nprocessors / 2, 1].max
    avail = available_memory
    by_ram = avail ? [(avail / MEMORY_PER_PROCESS).floor, 1].max : nil
    count = by_ram ? [half, by_ram].min : half
    ram = avail ? format('%.1f GB available -> at most %d', avail / 1024.0**3, by_ram) : 'memory unknown'
    [count, "half of #{Etc.nprocessors} CPUs, #{ram}"]
  end

  # MB::Sound::ProcessStats, loaded on first use: it needs the compiled
  # fast_latency extension, and this file is loaded before rake compiles
  # in some callers (merge_gate.rb's +compile:+).
  def process_stats
    require_relative '../lib/mb/sound/process_stats'
    MB::Sound::ProcessStats
  end

  # Bytes of available memory (MB::Sound::ProcessStats), or nil
  def available_memory
    process_stats.memory_available
  end

  # Runs #default_count's choice, printing it.
  def run_default(patterns: nil, extra_args: [])
    count, why = default_count
    puts "spec:parallel: #{count} processes (#{why})"
    # (one seed for every process: spec/support/sweep_sample.rb)
    ENV['SWEEP_SEED'] = (Random.new_seed % 100_000).to_s if ENV['SWEEP_SEED'].to_s.empty?
    puts "spec:parallel: sweeps #{ENV['SWEEP'] == 'all' ? 'whole' : 'sampled'} with SWEEP_SEED=#{ENV['SWEEP_SEED']}"
    run(count: count, patterns: patterns, extra_args: extra_args)
  end

  # This machine, for the host speed table: CPU model, hardware threads,
  # and the number of spec processes.
  def host_key(count)
    cpu = process_stats.cpu_model
    "#{cpu || RUBY_PLATFORM} x#{Etc.nprocessors}, PARALLEL=#{count}"
  end

  # The seconds spec/host_speed_bench.rb takes on this machine with +count+
  # copies running at once (the median copy), measured on the first
  # spec:parallel run at that parallelism and kept in the main checkout's tmp/spec_host_speed.json
  # (MB_SOUND_SPEC_CALIBRATE=1 measures again).  Time budgets scale by it
  # over the reference machine's (#budget_scale; maintainer, 2026-10-21:
  # "Set them relative to each machine's performance on first run maybe?").
  # Returns nil if the workload fails.
  #
  # A reading taken while other work ran (LoadWatch: over IDLE_CPUS cores
  # besides the bench) is used for that run but not kept, so the next run
  # measures again (fix-batch-1101: the Mac container's PARALLEL=8 readings
  # ranged 0.49-1.0 s, the idle ones 0.49 s, so a reading under load
  # loosened every budget until the worktree went; #host_speed_unkept says
  # why a reading wasn't kept).
  def host_speed(count, path: HOST_SPEED_PATH)
    @host_speed_unkept = nil
    key = host_key(count)
    table = File.exist?(path) ? (JSON.parse(File.read(path)) rescue {}) : {}
    return table[key] if table[key] && ENV['MB_SOUND_SPEC_CALIBRATE'] != '1'

    seconds, load = measure_host_speed(count)
    return nil if seconds.nil?

    if load.others && !load.idle?
      @host_speed_unkept = load
      return seconds
    end
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.pretty_generate(table.merge(key => seconds)) + "\n")
    seconds
  end

  # The LoadWatch::Load of the last #host_speed reading if it wasn't kept
  # (taken under load), else nil.
  def host_speed_unkept = @host_speed_unkept

  # Runs +count+ copies of the bench at once; returns [the median copy's
  # seconds (nil if one failed), the LoadWatch::Load of other work
  # meanwhile].
  def measure_host_speed(count)
    before = LoadWatch.snapshot
    readers = Array.new(count) do
      r, w = IO.pipe
      pid = Process.spawn(RbConfig.ruby, HOST_SPEED_SCRIPT, out: w, err: File::NULL, chdir: ROOT)
      w.close
      [pid, r]
    end
    times = readers.map { |pid, r|
      out = r.read
      r.close
      Process.wait(pid)
      $?.success? ? Float(out, exception: false) : nil
    }
    load = LoadWatch.between(before, LoadWatch.snapshot)
    return [nil, load] if times.include?(nil)

    [times.sort[times.length / 2].round(4), load]
  end

  # How much slower than the reference machine this one is (never below 1):
  # its host speed over the `reference:` seconds in spec/time_budgets.yml.
  # Returns [scale, explanation].
  def budget_scale(count, budgets_path: BUDGETS_PATH, speed_path: HOST_SPEED_PATH)
    reference = (YAML.safe_load_file(budgets_path)['reference'] if File.exist?(budgets_path)) || {}
    ref = reference['seconds'].to_f
    return [1.0, nil] unless ref > 0

    speed = host_speed(count, path: speed_path)
    return [1.0, 'host speed: the workload failed; budgets unscaled'] unless speed

    scale = [speed / ref, 1.0].max
    unkept = host_speed_unkept && " (measured while #{host_speed_unkept}: not kept, measured again next run)"
    [scale, format('host speed %.3f s (%s) vs the reference %.3f s (%s): budgets x%.2f%s',
                   speed, host_key(count), ref, reference['machine'], scale, unkept)]
  end

  # Runs the groups, returns true if every process passed.
  def run(count: 4, patterns: nil, extra_args: [])
    load_before = LoadWatch.snapshot
    sources_before = SourceWatch.snapshot
    files = spec_files(patterns)
    groups = partition(files, count)
    out_dir = RunDirs.fresh(OUT_DIR)
    scale, why = budget_scale(count)
    puts "spec:parallel: #{why}" if why

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    puts "spec:parallel: #{files.length} files in #{groups.length} processes (expected #{groups.map { |_, l| l.round }.join(', ')} s; logs in #{out_dir.delete_prefix("#{ROOT}/")})"
    pids = groups.each_with_index.map do |(group, _), i|
      log = File.join(out_dir, "#{i}.log")
      json = File.join(out_dir, "#{i}.json")
      env = { 'MB_SOUND_WARNINGS_REPORT' => File.join(out_dir, "#{i}.warnings.json"), 'MB_SOUND_RSS_REPORT' => File.join(out_dir, "#{i}.rss.json"),
              'MB_SOUND_TRANSPORT_REPORT' => File.join(out_dir, "#{i}.transport.json") }
      # (SafeJsonFormatter: a non-UTF-8 string can't lose the report)
      Process.spawn(env, 'bundle', 'exec', 'rspec', '--require', './spec/support/safe_json_formatter.rb',
                    '--format', 'progress', '--format', 'SafeJsonFormatter', '--out', json, *extra_args, *group,
                    out: log, err: [:child, :out], chdir: ROOT)
    end
    statuses = pids.map { |pid| Process.wait2(pid).last }
    wall = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    ok = report(groups.map(&:first), statuses, wall, out_dir: out_dir, budget_scale: scale, load: LoadWatch.between(load_before, LoadWatch.snapshot))
    edits = SourceWatch.message(SourceWatch.changed(sources_before))
    edits.each { |l| puts l }
    $stdout.flush
    ok && edits.empty?
  end

  # The spec file that ran +example+ (a report's Hash).  Its id names it; its
  # file_path is the spec/support/ file of a shared example, whose time would
  # then belong to no spec file (tests-combine-1: 25 files had none, so the
  # split and spec:quick:map guessed).
  def spec_file(example)
    (example['id'] || example['file_path']).delete_prefix('./').sub(/\[[\d:]+\]\z/, '')
  end

  # What rspec takes to run +example+ alone: its file and line, or for a shared
  # example its id (its line is in a support file, which runs nothing).
  def rerun(example)
    return "#{example['file_path']}:#{example['line_number']}" if spec_file(example) == example['file_path'].delete_prefix('./')

    "'#{example['id']}'"
  end

  # Prints the summary of a run of +groups+ (lists of files), whose
  # processes ended with +statuses+ (Process::Status), and writes the
  # measured file times.  A process without a readable JSON report crashed
  # (e.g. a segfault in a C library): it's listed with its signal, files, and
  # log, and the other processes' times are still written.  Returns true if
  # every process passed.
  #
  # +load+ is the run's LoadWatch::Load (for MB_SOUND_SPEC_BUDGET=idle), or
  # nil.
  def report(groups, statuses, wall, out_dir: OUT_DIR, times_path: TIMES_PATH, budgets_path: BUDGETS_PATH, budget_scale: 1.0, load: nil)
    examples = []
    crashed = []
    outside = {} # (process index => errors outside examples, e.g. a spec file that doesn't load)
    scrubbed = [] # ([process index, entry, its examples] for strings SafeJsonFormatter had to make UTF-8)
    groups.each_index do |i|
      json = File.join(out_dir, "#{i}.json")
      begin
        report = JSON.parse(File.read(json))
        examples.concat(report.fetch('examples'))
        Array(report['scrubbed']).each { |s| scrubbed << [i, s, report['examples']] }
        n = report.dig('summary', 'errors_outside_of_examples_count').to_i
        outside[i] = n if n > 0
      rescue Errno::ENOENT, JSON::ParserError, KeyError, TypeError
        crashed << i
      end
    end

    file_times = Hash.new(0.0)
    examples.each { |e| file_times[spec_file(e)] += e['run_time'] }
    File.write(times_path, JSON.pretty_generate(known_times(times_path).merge(file_times.transform_values { |t| t.round(3) })) + "\n")

    failed = examples.select { |e| e['status'] == 'failed' }
    pending = examples.count { |e| e['status'] == 'pending' }
    puts format('spec:parallel: %d examples, %d failures, %d pending%s in %.1f s wall (%.1f s of examples)',
                examples.length, failed.length, pending,
                outside.empty? ? '' : format(', %d errors outside examples', outside.values.sum), wall, file_times.values.sum)

    unless scrubbed.empty?
      # (the source of the batch-10 report crash's "\x90"; see
      # support/safe_json_formatter.rb)
      puts "Strings in the reports that weren't UTF-8 (#{scrubbed.length}; scrubbed; spec/support/safe_json_formatter.rb):"
      scrubbed.first(20).each do |i, s, list|
        where = s['path'].to_s[%r{\Aexamples/(\d+)}, 1]
        ex = where && list[where.to_i]
        puts "  process #{i} #{s['path']} (#{s['encoding']})#{ex ? " #{ex['file_path']}:#{ex['line_number']}" : ''}: #{s['start']}"
      end
    end

    puts 'Slowest files:'
    file_times.sort_by { |_, t| -t }.first(10).each { |f, t| puts format('  %6.2f s %s%s', t, f, t > SLOW_FILE ? '  SLOW' : '') }
    slow_examples = examples.select { |e| e['run_time'] > SLOW_EXAMPLE }.sort_by { |e| -e['run_time'] }
    unless slow_examples.empty?
      puts "Examples over #{SLOW_EXAMPLE} s:"
      slow_examples.first(15).each { |e| puts format('  %6.2f s %s %s', e['run_time'], rerun(e).delete_prefix('./'), e['full_description'][0, 90]) }
    end

    report_rss(groups.length, out_dir)
    report_transport(groups.length, out_dir)
    within_budget = check_budgets(file_times, examples, budgets_path, scale: budget_scale, load: load)

    failed.each { |e| puts "rspec #{rerun(e)} # #{e['full_description']}" }
    # (dropouts-2: a spec file with a syntax error printed "0 failures"; its
    # examples never ran)
    outside.each { |i, n| puts "spec:parallel: process #{i} had #{n} error#{n == 1 ? '' : 's'} outside examples (a file that didn't load?; see #{display_path(File.join(out_dir, "#{i}.log"))})" }
    report_warnings(groups.length, out_dir)
    crashed.each { |i| report_crash(i, groups[i], statuses[i], out_dir) }
    bad = statuses.each_with_index.reject { |s, i| s.success? || crashed.include?(i) }
    bad.each { |s, i| puts "spec:parallel: process #{i} exited with #{s.exitstatus} (see #{display_path(File.join(out_dir, "#{i}.log"))})" }
    $stdout.flush # before rake's abort message on stderr
    bad.empty? && crashed.empty? && within_budget
  end

  # Checks measured times against spec/time_budgets.yml (test-speed-2): a
  # file's examples together, and each example, get the default budget
  # unless the file has its own entry, which needs a reason.  Lists what
  # went over and returns false then, so a file that grew slow fails the
  # run until it is made faster or its entry says why it needs the time
  # (MB_SOUND_SPEC_BUDGET=report lists without failing: a loaded machine;
  # =idle fails only when the machine stayed idle apart from this run,
  # +load+ (a LoadWatch::Load) saying how busy it was: merge:batch's
  # suite, the maintainer's "Fail when idle", 2026-10-30).
  # Budgets are in the reference machine's seconds, times +scale+ (this
  # machine's #budget_scale).  Returns true when everything is within its
  # budget.
  def check_budgets(file_times, examples, path = BUDGETS_PATH, scale: 1.0, load: nil)
    return true unless File.exist?(path)

    budgets = YAML.safe_load_file(path)
    default = budgets.fetch('default')
    entries = budgets['files'] || {}
    missing = entries.reject { |_, e| e['reason'].to_s.strip.length >= 10 }.keys
    unless missing.empty?
      puts "Time budgets without a reason (#{display_path(path)}): #{missing.join(', ')}"
      return false
    end

    budget = ->(file, kind) { (entries[file] || {}).fetch(kind, default.fetch(kind)) * scale }
    over = []
    file_times.each do |f, t|
      b = budget.(f, 'file')
      over << format('  %6.2f s > %5.1f s  %s', t, b, f) if t > b
    end
    examples.each do |e|
      b = budget.(spec_file(e), 'example')
      next unless e['run_time'] > b

      over << format('  %6.2f s > %5.1f s  %s %s', e['run_time'], b, rerun(e).delete_prefix('./'), e['full_description'].to_s[0, 60])
    end
    return true if over.empty?

    # (plan check mode reruns every planned block unfused: budgets are
    # for normal runs, so check-mode suites only list what went over)
    check_mode = !ENV['MB_SOUND_PLAN_CHECK'].to_s.empty? && ENV['MB_SOUND_PLAN_CHECK'] != '0'
    mode = ENV['MB_SOUND_SPEC_BUDGET']
    busy = mode == 'idle' && !load&.idle?
    report_only = mode == 'report' || busy || check_mode
    scaled = scale > 1 ? format('; scaled x%.2f for this machine', scale) : ''
    why =
      if check_mode then '; MB_SOUND_PLAN_CHECK: not failing'
      elsif busy then "; MB_SOUND_SPEC_BUDGET=idle, but #{load ? load.to_s : 'the load is unknown'}: not failing"
      elsif mode == 'idle' then "; MB_SOUND_SPEC_BUDGET=idle and #{load}: failing"
      else '; MB_SOUND_SPEC_BUDGET=report: not failing'
      end
    why = '' if !report_only && mode != 'idle'
    puts "Over their time budgets (#{display_path(path)}#{scaled}#{why}):"
    over.each { |l| puts l }
    puts '  A slow spec is often a slow library path: profile and fix that first (design/notes/testing.md), or give the file an entry with the time it needs and why.' unless report_only
    report_only
  end

  # How busy the machine was with other work while a run went on
  # (MB_SOUND_SPEC_BUDGET=idle): the CPU time every process on the machine
  # used (ProcessStats.cpu_busy_seconds: Linux /proc/stat, macOS host CPU ticks), less what this process and its children (the spec
  # processes, and theirs, once reaped) used (Process.times), over the
  # run's wall time.  The machine stayed idle when the others averaged
  # under IDLE_CPUS cores.  (In the Mac container /proc/stat is the Docker
  # VM's: other containers' and sessions' work counts as busy.)
  module LoadWatch
    # Other work that still counts as an idle machine, in cores on
    # average over the run (a session typing, a stray Ruby).
    IDLE_CPUS = 0.5

    Snapshot = Struct.new(:time, :busy, :own)

    # A run's measured load: +others+ is the other processes' average use
    # in cores (nil where the machine's CPU time can't be read).
    Load = Struct.new(:others, :wall) do
      def idle?
        !others.nil? && others < IDLE_CPUS
      end

      def to_s
        return 'the load is unknown (no machine CPU time)' if others.nil?

        format('other work used %.2f cores on average over %.0f s (idle below %.1f)', others, wall, IDLE_CPUS)
      end
    end

    module_function

    # Busy CPU seconds of the whole machine (MB::Sound::ProcessStats), or
    # nil.
    def machine_busy
      ParallelSpecs.process_stats.cpu_busy_seconds
    end

    # CPU seconds of this process and its reaped children.
    def own_cpu
      t = Process.times
      t.utime + t.stime + t.cutime + t.cstime
    end

    def snapshot
      Snapshot.new(Process.clock_gettime(Process::CLOCK_MONOTONIC), machine_busy, own_cpu)
    end

    # The Load between snapshots +a+ and +b+.
    def between(a, b)
      wall = b.time - a.time
      return Load.new(nil, wall) if a.busy.nil? || b.busy.nil? || wall <= 0

      others = ((b.busy - a.busy) - (b.own - a.own)) / wall
      Load.new([others, 0.0].max, wall)
    end
  end

  # Lists the examples that grew their process's resident memory by more
  # than RssReport::THRESHOLD_MB (written by spec/support/rss_report.rb to
  # N.rss.json).  Returns how many.
  def report_rss(count, out_dir)
    records = (0...count).flat_map do |i|
      JSON.parse(File.read(File.join(out_dir, "#{i}.rss.json")))
    rescue Errno::ENOENT, JSON::ParserError
      []
    end
    records = records.select { |r| r['grew_mb'] > RSS_GROWTH_MB }
    return 0 if records.empty?

    puts "Examples growing RSS over #{RSS_GROWTH_MB} MB (spec/support/rss_report.rb):"
    records.sort_by { |r| -r['grew_mb'] }.first(15).each do |r|
      puts format('  %+6d MB (to %d) %s %s', r['grew_mb'], r['rss_mb'], r['example'].delete_prefix('./'), r['description'].to_s[0, 70])
    end
    records.length
  end

  # Lists the examples that left the default transport moved (written by
  # spec/support/transport_guard.rb to N.transport.json; report only:
  # spec_helper resets it before each example).  Returns how many.
  def report_transport(count, out_dir)
    records = (0...count).flat_map do |i|
      JSON.parse(File.read(File.join(out_dir, "#{i}.transport.json")))
    rescue Errno::ENOENT, JSON::ParserError
      []
    end
    return 0 if records.empty?

    files = records.group_by { |r| r['example'].delete_prefix('./').sub(/:\d+\z/, '') }
    puts "Examples leaving the default transport moved (#{records.length} in #{files.length} files; spec/support/transport_guard.rb):"
    files.sort_by { |_, rs| -rs.length }.first(10).each { |f, rs| puts format('  %3d %s  (%s)', rs.length, f, rs.first['moved']) }
    records.length
  end

  # Lists the warnings that failed examples or processes (written by
  # spec/support/warning_guard_hooks.rb to N.warnings.json), each with the
  # examples that printed it, or "outside examples".  Returns the number
  # of distinct warnings.
  def report_warnings(count, out_dir)
    records = (0...count).flat_map do |i|
      JSON.parse(File.read(File.join(out_dir, "#{i}.warnings.json")))
    rescue Errno::ENOENT, JSON::ParserError
      []
    end
    reported, stray = records.partition { |r| r['report_only'] }

    unless reported.empty?
      # Ruby prints these once per process, from wherever they happen, so
      # one line per message without the place
      texts = reported.map { |r| warning_text(r.merge('origin' => nil, 'process' => nil)).sub(/\A\S+:\d+: /, '').lines.first.chomp }.uniq
      puts "Reported warnings (#{texts.length}; not failing; see spec/support/warning_guard.rb):"
      texts.sort.each { |t| puts "  #{t}" }
    end
    return 0 if stray.empty?

    by_text = stray.group_by { |r| warning_text(r) }
    puts "Stray warnings (#{by_text.length}; these fail the examples or processes listed; see spec/support/warning_guard.rb):"
    by_text.each do |text, rs|
      where = rs.map { |r| r['example'] || 'outside examples' }.uniq
      puts "  #{text.gsub("\n", "\n    ")}"
      puts "    from #{where.first(5).join(', ')}#{where.length > 5 ? " and #{where.length - 5} more" : ''}"
    end
    by_text.length
  end

  # A warning record's message with its origin, category, and process.
  def warning_text(record)
    text = record['message'].to_s.chomp
    text = "#{record['origin']}: #{text}" if record['origin'] && !text.match?(/\A\S+:\d+: /)
    text += " [#{record['category']}]" if record['category']
    text += " (in #{record['process']})" if record['process']
    text
  end

  # Lists a process that ended without its JSON report.
  def report_crash(index, files, status, out_dir)
    log = File.join(out_dir, "#{index}.log")
    how =
      if status.nil?
        'never reported'
      elsif status.signaled?
        name = Signal.signame(status.termsig) rescue nil
        "was killed by #{name ? "SIG#{name}" : 'signal'} (#{status.termsig})"
      else
        "exited with #{status.exitstatus}"
      end
    bug = File.foreach(log).find { |l| l.include?('[BUG]') } rescue nil
    progress = File.foreach(log).sum { |l| l[/\A[.*FE]+/].to_s.length } rescue 0

    puts "spec:parallel: process #{index} CRASHED: it #{how} without its JSON report after #{progress} examples (log #{display_path(log)})"
    puts "  #{bug.strip[0, 200]}" if bug
    puts "  Its #{files.length} files:"
    files.each { |f| puts "    #{f}" }
  end

  def display_path(path)
    path.delete_prefix("#{ROOT}/")
  end
end

# Linux /proc paths stay in MB::Sound::ProcessStats (proc-stats-1,
# 2026-12-10): the maintainer runs the suite natively on macOS too, where
# spec_helper once failed to load on /proc/self/statm.  Process and machine
# readings go through ProcessStats (one implementation per platform, nil
# where a platform has no equivalent); the files below read /proc for a
# Linux-only feature behind an explicit platform check, with the reason.
RSpec.describe('/proc paths') do
  root = File.expand_path('..', __dir__)

  # Relative path => why it may name /proc.
  allowed = {
    'lib/mb/sound/process_stats.rb' => 'the Linux implementation',
    'lib/mb/sound/latency_probe/system.rb' => "the latency probe's own Linux and macOS samplers (PSI, vmstat, CPU MHz), switched by LINUX (ProcessStats.linux?)",
    'lib/mb/sound/jack.rb' => 'which libjack is mapped (/proc/self/maps), Linux-only behind a RUBY_PLATFORM check (ProcessStats is outside the audio I/O boundary): PipeWire is Linux-only',
    'lib/mb/sound/pipewire.rb' => "another process's environment (/proc/<pid>/environ), Linux-only behind ProcessStats.linux?: PipeWire is Linux-only",
    'lib/mb/sound/help/content/topics.rb' => 'a shell command shown in the PipeWire help text',
    'spec/proc_paths_spec.rb' => 'this guard',
    'spec/lib/mb/sound/process_stats_spec.rb' => 'compares ProcessStats with /proc on Linux',
    'spec/lib/mb/sound/ffmpeg_output_spec.rb' => "how many threads an ffmpeg runs, behind ProcessStats.linux?",
    'spec/lib/mb/sound/no_devices_spec.rb' => "a process's open sockets and sound devices (none counted where there is no /proc)",
    'spec/ext/mb/sound/fast_latency_spec.rb' => 'compares FastLatency.rss_bytes with /proc/self/statm where it is readable',
    'spec/support/fork_script.rb' => "a hung child's threads and wait channels, behind ProcessStats.linux?",
    'spec/support/jack_dummy.rb' => 'running jackd processes (/proc/*/cmdline), behind ProcessStats.linux?',
    'spec/lib/mb/sound/starter_spec.rb' => "the starter process's memory and arguments, behind ProcessStats.linux?",
    'spec/lib/mb/sound/jack_spec.rb' => "a stopped JACK dummy server's state (/proc/<pid>/stat; the JACK dummy server specs run on Linux)",
    'spec/lib/mb/sound/pipewire_spec.rb' => "PipeWire.environ against /proc (skips without it; PipeWire is Linux-only)",
    'spec/lib/mb/sound/device_report_spec.rb' => 'Jack.library against /proc/self/maps, where there is one',
    'spec/valgrind/memcheck_parallel.rb' => 'memcheck runs Valgrind, which runs on Linux',
    'bin/jit_bench.rb' => 'peak resident memory (VmHWM), falling back to ps; CPU model falling back to sysctl',
    'bin/scene_profile.rb' => 'current and peak resident memory (VmRSS, VmHWM), falling back to ps',
    'bin/ui_bench.rb' => "a thread's CPU time from schedstat, nil without /proc",
    'bin/midi_check.rb' => 'loaded shared libraries (/proc/self/maps), nil without /proc',
  }.freeze

  it 'appear only in ProcessStats and the allowed files' do
    files = Dir.chdir(root) { Dir.glob('{lib,spec,bin}/**/*.rb') }
    hits = files.filter_map { |f|
      next if allowed.key?(f)

      lines = File.foreach(File.join(root, f)).with_index(1).filter_map { |line, n|
        "#{f}:#{n}: #{line.strip}" if line.include?('/proc/') && !line.lstrip.start_with?('#')
      }
      lines unless lines.empty?
    }.flatten
    expect(hits).to be_empty, "Read process and machine statistics through MB::Sound::ProcessStats (Linux and macOS), or add the file to spec/proc_paths_spec.rb's allow-list with its platform check and reason:\n#{hits.join("\n")}"
  end

  it 'allows only files that still name /proc' do
    stale = allowed.keys.reject { |f| path = File.join(root, f); File.exist?(path) && File.read(path).include?('/proc/') }
    expect(stale).to be_empty, "Remove from the allow-list: #{stale.join(', ')}"
  end
end

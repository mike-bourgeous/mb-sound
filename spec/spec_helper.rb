# Per-spec-file coverage for rake spec:quick:map (spec/support/per_file_coverage.rb)
require_relative 'support/per_file_coverage' if ENV['MB_SOUND_COVERAGE_PER_FILE']

require 'fileutils'

# C extensions older than their sources stop the run before they load
# (support/stale_extensions.rb; the rake spec tasks compile first)
require_relative 'support/stale_extensions'
StaleExtensions.check!

# Source files edited while the run goes on are listed after it
# (support/source_watch.rb; rake spec:parallel fails such a run)
require_relative 'support/source_watch'
SOURCES_AT_START = SourceWatch.snapshot
RSpec.configure { |c| c.after(:suite) { SourceWatch.message(SourceWatch.changed(SOURCES_AT_START)).each { |l| $stderr.puts(l) } } }

# Ruby warnings fail the example that printed them (or the run, for
# warnings outside examples); see support/warning_guard.rb.  Installed
# first, so warnings from loading the library count too (verbose-only
# ones from then on, once config.warnings sets $VERBOSE below).
require_relative 'support/warning_guard'
WarningGuard.install!

# Code coverage is opt-in, since it slows the suite: SIMPLECOV=1 (CI sets it)
# measures the spec process and the Ruby subprocesses it starts (see
# support/subprocess_coverage.rb), reporting to coverage/.
SPEC_COVERAGE = %w[1 true yes].include?(ENV['SIMPLECOV'].to_s.downcase)

if SPEC_COVERAGE
  require 'simplecov'
  SimpleCov.start do
    track_files("bin/**/*.rb")
    enable_coverage :branch
  end
end

require 'shellwords'

ENV['GLHTUI'] = '0' # FIXME: still can't run rspec when injecting plotter

# Realtime "is taking N% of its audio buffer time" warnings depend on
# machine load, so specs (and the scripts they run, which inherit this)
# turn them off; the slow-warning specs turn them back on.
ENV['MB_SOUND_SPEED_WARNINGS'] ||= '0'

# The UI paces frame writes for the detected terminal by default
# (pace-default-1, 2026-11-21: Konsole before 26.04 from KONSOLE_VERSION),
# so specs run from a Konsole would pace their screens differently: specs
# (and scripts they run) see no terminal identity and the default pacing;
# specs of the pacing set a UI::TerminalProfile themselves.
ENV.delete('KONSOLE_VERSION')
ENV.delete('MB_SOUND_UI_PACE')
# Smooth frames are the default (ui-looks-1): specs see the default, not
# a shell's MB_SOUND_UI_SMOOTH=0 or a part's own variable.
%w[MB_SOUND_UI_SMOOTH MB_SOUND_UI_EVERY_BUFFER MB_SOUND_UI_SNAPSHOT_TIMED MB_SOUND_UI_ECHO_WAKE].each { |v| ENV.delete(v) }

require 'mb/util'
require 'mb/m/rspec_matchers'
require 'mb/sound'

# mb-util loads the word_wrap gem lazily, and word_wrap 1.0.0 (the latest
# release) warns about an ambiguous `/` once warnings are on (see
# config.warnings), so load it now with warnings off.
begin
  verbose, $VERBOSE = $VERBOSE, nil
  require 'word_wrap'
ensure
  $VERBOSE = verbose
end

# True when the specs run under Valgrind (rake memcheck sets
# MB_SOUND_MEMCHECK=1): specs may use smaller inputs there, and examples
# tagged memcheck_skip: 'reason' (the reason naming what else runs their C
# paths under Valgrind) are left out.
SPEC_MEMCHECK = ENV['MB_SOUND_MEMCHECK'] == '1'

# True when every kernel runs in check mode (MB_SOUND_KERNELS=check, as
# `rake spec:check` sets): each kernel runs its Ruby mirror beside C, so
# realtime and timing examples (live demos, terminal UIs played in real
# time, the GC-off soak's memory slope) can't hold; examples tagged
# check_skip: 'reason' are left out then (check-mode-fixes-1), never given
# looser budgets.
SPEC_CHECK = ENV['MB_SOUND_KERNELS'].to_s.split(',').map(&:strip).include?('check')

# True when the slow tier runs too (SLOW=1, as `rake spec:full`, the
# post-merge tests, and CI set; always under memcheck).  Examples tagged
# :slow (exactness sweeps and long renders guarding rare regressions; each
# file keeps a fast representative untagged) are skipped otherwise, so the
# everyday run stays short (test-tiers-1, 2026-10-24).  A location (file:line)
# or -e filter still runs a :slow example by itself.
SPEC_SLOW = ENV['SLOW'] == '1' || SPEC_MEMCHECK

require_relative 'support/spec_tmp'
# The library's user shelf is an empty directory of this process (scripts
# the specs run inherit it), so specs never read or write the user's own
# presets (design/notes/library.md)
ENV['MB_SOUND_USER_PRESETS'] = File.join(SpecTmp::ROOT, 'user-presets')
# (and UI notes, ui.note, go to one too)
ENV['MB_SOUND_UI_NOTES'] = File.join(SpecTmp::ROOT, 'ui-notes')
ENV['MB_SOUND_FITS'] = File.join(SpecTmp::ROOT, 'fits')
# (and MIDI bridges: a hub running on this machine never shows in the
# specs' port lists; bridge specs start their own here)
ENV['MB_SOUND_BRIDGE_DIR'] = File.join(SpecTmp::ROOT, 'midi-bridge')
# (the console's tune doesn't start refine's worker ahead in the specs;
# refine's specs start their own: hand_tune/worker_spec.rb)
ENV['MB_SOUND_REFINE_WORKER'] ||= '0'
# (and the tuner's: its jobs run in the process; wizard_spec starts one)
ENV['MB_SOUND_TUNER_WORKER'] ||= '0'
# (and Bench sets given no directory, which otherwise go to the main
# checkout's tmp/listening: Library::Bench.default_root)
ENV['MB_SOUND_BENCH_DIR'] = File.join(SpecTmp::ROOT, 'listening')
# (and everything else the console keeps in the main checkout's tmp/:
# takes, the tuner's files, dropout probes; set whatever the shell had, so
# the suite's results don't depend on who runs it: known-failures-1, eight
# examples of the defaults failed in every run from a shell that set it.
# An example of the defaults deletes it; EnvRestore puts it back)
ENV['MB_SOUND_CHECKOUT_TMP'] = File.join(SpecTmp::ROOT, 'checkout-tmp')
require_relative 'support/spec_buffers'
require_relative 'support/library_files'
require_relative 'support/slow_tier'
require_relative 'support/sweep_sample'
require_relative 'support/wait_helpers'
require_relative 'support/buffer_size_helpers'
require_relative 'support/smoke_runs'
require_relative 'support/warning_guard_hooks' # after spec_tmp, before subprocess_coverage
require_relative 'support/subprocess_coverage' if SPEC_COVERAGE # after spec_tmp
PerFileCoverage.setup_subprocesses! if ENV['MB_SOUND_COVERAGE_PER_FILE'] # after warning_guard_hooks
require_relative 'support/fork_script' # after subprocess_coverage
require_relative 'support/jack_dummy'
require_relative 'support/midi_list_source'
require_relative 'support/midi_transform_helpers'
require_relative 'support/render_window_song'
require_relative 'support/clip_node_reference'
require_relative 'support/plan_helpers'
require_relative 'support/kernel_helpers'
require_relative 'support/gc_stress_load' # (the C extensions' shared example)
require_relative 'support/env_restore' # (OUTPUT_TYPE and friends put back after every example)
# Specs never open a real sound card: OUTPUT_TYPE=null unless set, and a
# stream on one raises (MB_SOUND_SPEC_DEVICES=1 allows them; ux-friction-12)
require_relative 'support/device_guard'
DeviceGuard.install!
require_relative 'support/example_defaults' # (the shared settings reset before examples and files)
require_relative 'support/transport_guard'
require_relative 'support/session_guard'
require_relative 'support/take_line_guard'
require_relative 'support/pry_config_guard' # (examples leaving Pry.config's printer, commands, or hooks changed)
require_relative 'support/spawn_guard' # (process starts while a Session plays)
require_relative 'support/tie_shuffle' if ENV['MB_SOUND_SHUFFLE_TIES'] # (a diagnostic: sort ties shuffled; tie_shuffle.rb)
# The process starter, as bin/sound.rb launches it: library code starts its
# processes (ffmpeg, ffprobe, git, refine's worker) through it, so specs that
# load files while a Session plays pass the spawn guard the way the console
# does
MB::Sound::Starter.start
# (scripts played live in this process leave Kernel#require alone; scripts
# the specs start as processes install RequireOnce as they would for him)
MB::Sound::ScriptRunner.require_once = false
require_relative 'support/child_guard' # (examples leaving the starter's children running)
require_relative 'support/no_gnuplot'
require_relative 'support/recipe_helpers'
require_relative 'support/patch_helpers'
require_relative 'support/carry_check'
require_relative 'support/cable_ways' # (live cables with map nodes, or with containers)
require_relative 'support/render_budget'
require_relative 'support/scheduler_delay' # (MB_SOUND_SCHEDULER_DELAY: a late scheduler thread)
require_relative 'support/multiple_exception_backtrace' # (RSpec's formatters and two after-hook errors)
require_relative 'support/rss_report'
require_relative 'support/rss_cap' # (a watcher failing the example that passes MB_SOUND_SPEC_RSS_CAP)
require_relative 'support/ui_thread_guard' # (examples leaving UI threads running; before ui_screen_guard: its around hook is outside)
require_relative 'support/ui_screen_guard'

# Records the extension methods each memcheck spec calls (rake memcheck:map)
require_relative 'valgrind/memcheck_map_recorder' if ENV['MEMCHECK_MAP'] == '1'

MB::U.sigquit_backtrace

RSpec::Matchers.define_negated_matcher :not_change, :change

# This file was generated by the `rspec --init` command. Conventionally, all
# specs live under a `spec` directory, which RSpec adds to the `$LOAD_PATH`.
# The generated `.rspec` file contains `--require spec_helper` which will cause
# this file to always be loaded, without a need to explicitly require it in any
# files.
#
# Given that it is always loaded, you are encouraged to keep this file as
# light-weight as possible. Requiring heavyweight dependencies from this file
# will add to the boot time of your test suite on EVERY test run, even for an
# individual file that may not need all of that loaded. Instead, consider making
# a separate helper file that requires the additional dependencies and performs
# the additional setup, and require it from the spec files that actually need
# it.
#
# See http://rubydoc.info/gems/rspec-core/RSpec/Core/Configuration
RSpec.configure do |config|
  # Session graphs' structural edits must go through Plan.changed (the
  # node-set caches of Session::Strip trust it; omnibus10): checked every
  # span in specs
  MB::Sound::Session::Strip.structure_check = true
  # A thread holding a realtime Session's render lock never waits for a
  # song form's lock (the deadlock of fixes-17): checked in specs
  MB::Sound::Form::Playback::Lock.check = true
  # A Session looks only at the knobs something woke; one that moves
  # without a wake raises in specs (Session::Knobs.walk; live knobs M5)
  MB::Sound::Session::Knobs.walk = :check

  # Examples tagged :check_shared raise if a node modifies a buffer that a
  # Tee shares among its branches (see MB::Sound::GraphNode::Tee)
  config.around(:each, :check_shared) do |example|
    old_check = MB::Sound::GraphNode::Tee.shared_check
    MB::Sound::GraphNode::Tee.shared_check = :raise
    example.run
  ensure
    MB::Sound::GraphNode::Tee.shared_check = old_check
  end

  # The bin/ script smoke tests (spec/bin/script_smoke_spec.rb) run every
  # script and take several minutes, so plain `rspec` skips them; run them
  # with `bundle exec rspec --tag smoke` (CI runs them as a separate job).
  config.filter_run_excluding smoke: true

  # The slow tier (see SPEC_SLOW): `SLOW=1 bundle exec rspec` or `rake spec:full`
  config.filter_run_excluding slow: true unless SPEC_SLOW
  SweepSample.configure(config) # (the big sweeps' samples)
  config.include SlowTier # slow_tier(sizes): sweeps' extra sizes only under SLOW=1
  config.include WaitHelpers # wait_until!(what) { }: a wait that fails on timeout

  # Under Valgrind, leave out examples whose C paths other examples cover
  # (see SPEC_MEMCHECK).
  config.filter_run_excluding memcheck_skip: ->(reason) { SPEC_MEMCHECK && reason } if SPEC_MEMCHECK

  # Under check mode, leave out realtime and timing examples (see
  # SPEC_CHECK).
  config.filter_run_excluding check_skip: ->(reason) { SPEC_CHECK && reason } if SPEC_CHECK

  # Each example gets new outputs from MB::Sound.output.  A cached
  # NullOutput paces writes to real time, so an example that stubs sleep
  # while playing a long sound left the next example using that output
  # sleeping for the sound's length.
  config.before(:each) do
    MB::Sound.close_outputs
    # A play or bg in an earlier example leaves the default Session's render
    # thread running (as in the console), so later examples would share a
    # running Session: its MidiInput is pumped by that thread instead of
    # read by the graph (midi_methods_spec's JACK example read nothing after
    # channels_spec's play), and the thread renders at real time in the
    # background for the rest of the run.  Each example starts without one.
    # The same for a default Session holding set state (tracks, scenes,
    # players, names, scheduled blocks; omnibus12: a song's tracks
    # :lead and :hum showed in a later example's tracks pane): closed, so
    # the next use makes a fresh one (support/session_guard.rb names the
    # example that left it).
    default = MB::Sound::Session.existing
    default.close if default && (default.running? || SessionGuard.leftovers(default))
    # (and the default Session itself left paused, suspended, or with its
    # output opened, when an around hook's context comes first: fixes-16)
    raw = SessionGuard.default_session
    raw.close if raw && !raw.equal?(default) && (raw.running? || SessionGuard.leftovers(raw))
    # Tuning, transport, master gain, seed, smoothing (support/example_defaults.rb)
    ExampleDefaults.reset
    # The plan layer's "folded 0 * x" notice prints once per kind of node
    # per process, so whichever example folds first would print it
    # (failing it; see support/warning_guard.rb).  Off here; the Plan::Fold
    # specs turn it on to check it.
    MB::Sound::Plan.fold_warnings = false
    # The same for the ringing-sum hint bg prints once per process
    # (GraphNode::RingHint); its specs turn it on.
    MB::Sound::GraphNode::RingHint.enabled = false
    # The kits by kind's fallback and missing-drum lines print once per
    # process (fixes-21: scripts too); their specs turn them on.
    MB::Sound::Drums::InstalledKits.enabled = false
    # (no installed SoundFont plays in specs: synthetic fonts only, in the
    # folders a spec gives Sampler::FontPath.only; drum-gen-1)
    MB::Sound::Sampler::FontPath.only = []
    # (nor the user's drum map files: specs give their own folders;
    # drum-grid-1)
    MB::Sound::Sequence::DrumMap.only = []
  end

  # The same shared settings before each file's before(:all) hooks, so a
  # render made once for a whole file doesn't hear what the example run
  # before it left (support/example_defaults.rb).  (RSpec runs a
  # configuration's before(:context) for top-level groups only: a nested
  # group's before(:all) still sees what its parent's set.)
  config.before(:context) do
    ExampleDefaults.reset
  end

  # An example or group tagged `every_track: false` runs with M1b's rule
  # (a track's inner numbers are cells once designed: the switch back,
  # Session::Containers.every_track), for the specs of binding a number in
  # a track's code (live knobs M3b: every track's are cells otherwise).
  config.before(:each, every_track: false) do
    MB::Sound::Session::Containers.every_track = false
  end
  config.before(:context, every_track: false) do
    MB::Sound::Session::Containers.every_track = false
  end

  # rspec-expectations config goes here. You can use an alternate
  # assertion/expectation library such as wrong or the stdlib/minitest
  # assertions if you prefer.
  config.expect_with :rspec do |expectations|
    # This option will default to `true` in RSpec 4. It makes the `description`
    # and `failure_message` of custom matchers include text for helper methods
    # defined using `chain`, e.g.:
    #     be_bigger_than(2).and_smaller_than(4).description
    #     # => "be bigger than 2 and smaller than 4"
    # ...rather than:
    #     # => "be bigger than 2"
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  # rspec-mocks config goes here. You can use an alternate test double
  # library (such as bogus or mocha) by changing the `mock_with` option here.
  config.mock_with :rspec do |mocks|
    # Prevents you from mocking or stubbing a method that does not exist on
    # a real object. This is generally recommended, and will default to
    # `true` in RSpec 4.
    mocks.verify_partial_doubles = true
  end

  # This option will default to `:apply_to_host_groups` in RSpec 4 (and will
  # have no way to turn it off -- the option exists only for backwards
  # compatibility in RSpec 3). It causes shared context metadata to be
  # inherited by the metadata hash of host groups and examples, rather than
  # triggering implicit auto-inclusion in groups with matching metadata.
  config.shared_context_metadata_behavior = :apply_to_host_groups

  # The settings below are suggested to provide a good initial experience
  # with RSpec, but feel free to customize to your heart's content.

  # This allows you to limit a spec run to individual examples or groups
  # you care about by tagging them with `:focus` metadata. When nothing
  # is tagged with `:focus`, all examples get run. RSpec also provides
  # aliases for `it`, `describe`, and `context` that include `:focus`
  # metadata: `fit`, `fdescribe` and `fcontext`, respectively.
  # config.filter_run_when_matching :focus

  # Allows RSpec to persist some state between runs in order to support
  # the `--only-failures` and `--next-failure` CLI options. We recommend
  # you configure your source control system to ignore this file.
  config.example_status_persistence_file_path = "spec/examples.txt"

  # Limits the available syntax to the non-monkey patched syntax that is
  # recommended. For more details, see:
  #   - http://rspec.info/blog/2012/06/rspecs-new-expectation-syntax/
  #   - http://www.teaisaweso.me/blog/2013/05/27/rspecs-new-message-expectation-syntax/
  #   - http://rspec.info/blog/2014/05/notable-changes-in-rspec-3/#zero-monkey-patching-mode
  config.disable_monkey_patching!

  # This setting enables warnings. It's recommended, but in some cases may
  # be too noisy due to issues in dependencies.
  config.warnings = true

  # Many RSpec users commonly either run the entire suite or an individual
  # file, and it's useful to allow more verbose output when running an
  # individual spec file.
  if config.files_to_run.one?
    # Use the documentation formatter for detailed output,
    # unless a formatter has already been configured
    # (e.g. via a command-line flag).
    config.default_formatter = "doc"
  end

  # Print the 10 slowest examples and example groups at the
  # end of the spec run, to help surface which specs are running
  # particularly slow.
  config.profile_examples = 10

  # Run specs in random order to surface order dependencies. If you find an
  # order dependency and want to debug it, you can fix the order by providing
  # the seed, which is printed after each run.
  #     --seed 1234
  config.order = :random

  # Seed global randomization in this process using the `--seed` CLI option.
  # Setting this allows you to use `--seed` to deterministically reproduce
  # test failures related to randomization by passing the same `--seed` value
  # as the one that triggered the failure.
  Kernel.srand config.seed
end

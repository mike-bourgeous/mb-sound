#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Interactive sound environment.  Uses Pry within the MB::Sound module context.
# See README.md for more info, including copyright and license.

# Installed as a gem, `sound.rb` is RubyGems' wrapper, which starts Ruby
# without the shebang's variables (Ruby reads RUBY_THREAD_TIMESLICE when it
# starts; the render thread needs the short time slice, design/notes/audio_io.md):
# start this file again with them, before anything loads
# (design/notes/release.md)
if File.basename($0) == 'sound.rb' && File.expand_path($0) != File.expand_path(__FILE__) && !ENV.key?('RUBY_THREAD_TIMESLICE')
  require 'rbconfig'
  exec({ 'RUBY_THREAD_TIMESLICE' => '10', 'MB_SOUND_YJIT' => ENV.fetch('MB_SOUND_YJIT', '1') }, RbConfig.ruby, __FILE__, *ARGV)
end

# Startup progress on a terminal: each step's name, then how long it took,
# so a slow start shows where the time goes (nothing into pipes and logs)
startup_began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
startup_shown = $stdout.tty? && ENV['TERM'] != 'dumb'
startup_step = ->(label, &block) {
  t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  if startup_shown
    $stdout.print("#{label}...")
    $stdout.flush
  end
  result = block.call
  $stdout.puts(format(' %.2f s', Process.clock_gettime(Process::CLOCK_MONOTONIC) - t)) if startup_shown
  result
}

startup_step.('Loading Pry') do
  require 'rubygems'
  # In a checkout (or a project with a Gemfile), its bundle; in an installed
  # gem with no Gemfile around, bundler/setup does nothing and the installed
  # gems load (design/notes/release.md)
  require 'bundler/setup'

  require 'io/console'
  require 'pry'
  begin
    require 'pry-byebug' # step/next/break in the console (a development gem)
  rescue LoadError
  end
end

# Bundler.require loads mb-sound itself too (the Gemfile names its gemspec);
# an installed gem outside a bundle requires it
startup_step.('Loading mb-sound') { Bundler::SharedHelpers.in_bundle? ? Bundler.require : require('mb-sound') }

MB::U.sigquit_backtrace

$LOAD_PATH << File.expand_path('../lib', __dir__)

require 'mb/sound'

# No color into pipes and logs, or under NO_COLOR or TERM=dumb: one decision
# for every part of the console (MB::Sound::ColorPolicy)
unless MB::Sound::ColorPolicy.color?($stdout)
  Pry.config.color = false
  MB::Sound::ColorPolicy.strip_output!
end

# Live mode: mistakes that raise in scripts only warn here, so a live set keeps
# playing (see MB::Sound::LiveMethods)
MB::Sound.live = true

# A prompt to type `reconnect` at: the audio reconnect's lines name it, and
# it stops trying after a minute (scripts keep trying; MB::Sound::Reconnector)
MB::Sound::Reconnector.prompt = true

# Every Pry result printed requires io/console again, and Ruby looks a C
# extension's feature up on the load path each time, holding the GVL: over
# a network mount of the checkout that held it up to 135 ms a line
# (dropouts).  Features already required return at once (see
# MB::Sound::RequireOnce).
MB::Sound::RequireOnce.install

# Shared Tee buffer checks are off unless MB_SOUND_CHECK_SHARED is set; here
# they only warn, so a live set keeps playing (see GraphNode::Tee)
MB::Sound::GraphNode::Tee.shared_check = :warn if MB::Sound::GraphNode::Tee.shared_check

# The process starter (MB::Sound::Starter), launched while nothing plays: every
# later process (ffmpeg for files, git, refine's worker) starts through it, since
# starting one from this process holds the GVL through the fork (a dropout risk).
# MB_SOUND_STARTER=0 starts them directly instead.
MB::Sound::Starter.start

# Compile common node types before anything plays (YJIT is on via the shebang and MB::Sound::JIT),
# and the dashboard band's painter (`ui`)
startup_step.('Warming up the sound engine') { MB::Sound.warm_up(cables: true) } # (cables: live patching; knobs fixes 3)
startup_step.('Warming up the terminal UI') { MB::Sound::UI.warm_up }

# Per-second levels of what the console plays (RMS, peak, short-term LUFS,
# spectral tilt; the last ten minutes), measured on a worker thread from copies
# the render thread makes, and written beside the take's lines by
# `take.save_debug` and `debug_dump` (MB::Sound::Session::AudioStats).
# MB_SOUND_AUDIO_STATS: unset, the master only (about 0.25% of a 256-frame
# buffer on the render thread); 1 or all, every track too (about 1-1.7% with 8
# tracks, over the 1% budget); 0, off.  (After the warm-ups: their sandboxes
# measure nothing.)
MB::Sound::Session::AudioStats.console = MB::Sound::Session::AudioStats.console_mode(ENV['MB_SOUND_AUDIO_STATS'])
MB::Sound::Session.existing&.then { |s| s.audio_stats = MB::Sound::Session::AudioStats.console if s.realtime? && s.render_thread&.alive? } if MB::Sound::Session::AudioStats.console

# Clears the screen; once, a dim line saying clear_set empties the set; with
# an argument (`clear :form`), what clears that instead (see
# MB::Sound::Internal.console_clear)
def clear(*what, quiet: false)
  MB::Sound::Internal.console_clear(*what, quiet: quiet)
end

puts
clear(quiet: true) if ARGV.include?('--clear')

# The terminal's name and version (XTVERSION), asked once, for debug_dump
# (see MB::Sound::TerminalInfo)
MB::Sound::TerminalInfo.query!

# Console help (lib/mb/sound/help.rb): help, now, lesson; Pry's own help
# moves to pry-help.  The welcome screen is a few lines and one random tip.
startup_step.('Loading console help') { require 'mb/sound/help' }
puts format('Started in %.1f s', Process.clock_gettime(Process::CLOCK_MONOTONIC) - startup_began) if startup_shown
MB::Sound::Help::Level.apply # the saved listening level becomes the monitor trim
MB::Sound::Session::Cue::Prefs.apply # the saved phones blend (cue_mix 0.3, save: true)
MB::Sound::Help.first_level_check # first launch only, in a terminal, with a sound card
puts MB::Sound::Help.welcome, ''

# MB_SOUND_DROPOUT_PROBE=1 probes the whole session's dropouts, as it does for
# scripts (`dropouts :stop`, or quitting, prints the report; see
# MB::Sound::DropoutMethods)
MB::Sound::DropoutMethods.start_from_env

# MB_SOUND_GC=quiet or lines sets `gc` (Ruby's major collections held off for
# the set, or while each console line runs) for A/B runs
MB::Sound::WarmUpMethods.gc_from_env

# A line when the sound card opens (backend, rate, buffer, and how many frames
# it pulls at a time), and a warning when it pulls more than the buffer; checked
# after every console line, on the console's thread (MB::Sound::DeviceReport)
MB::Sound::DeviceReport.poll
Pry.config.hooks.add_hook(:after_eval, :mb_sound_device_report) { |_result, _pry| MB::Sound::DeviceReport.poll }

# The take: an always-on log of every line typed and exactly where each change
# it made landed (see MB::Sound::Take); `take.save` writes a script that
# replays the performance.  Started after warm_up, so it records the random
# generator as the first line will find it.
# The take saves itself every minute to the user data dir (autosave_*.rb), so
# even a crash leaves it.
MB::Sound::Take.current.autosave!
# A set saved here is loaded again in a process of its own, and what doesn't
# come back is said (MB::Sound::GraphIO::ReadBack; MB_SOUND_READ_BACK=0: off)
MB::Sound::GraphIO::ReadBack.console = ENV['MB_SOUND_READ_BACK'] != '0'
# What the console prints (each line's output, and lines other threads print
# between commands) is kept with the take, ANSI escapes removed, within limits;
# only `take.save_debug` writes it, as comments (see MB::Sound::Take::Output)
MB::Sound::Take::Output.install!
Pry.config.hooks.add_hook(:before_eval, :mb_sound_take) { |code, _pry| MB::Sound::Take.current.begin_line(code) }

# Typing a line hands the GVL to the render thread whenever it waits
# (Reline's editing, Pry's highlighting, history recalls: ux-friction-12's
# xruns while typing at :low; MB::Sound::UI::ConsoleYield)
MB::Sound::UI::ConsoleYield.install!
Pry.config.hooks.add_hook(:after_eval, :mb_sound_take) { |_result, _pry| MB::Sound::Take.current.end_line }

# Pry commands named like console commands (help, play, finish, ...) move
# to pry-<name> (see MB::Sound::Help.rename_pry_collisions!)
MB::Sound::Help.install_pry!

# Tab completion of track, scene, knob, bus, layout, and pane names after the
# commands that take them (`go :<Tab>`), and session names first for any
# Symbol (see MB::Sound::UI::Completion)
MB::Sound::UI::Completion.install

# The tiled screen's `:` palette evaluates in the console's binding (see
# MB::Sound::UI::Tiles)
MB::Sound::UI.install_pry!

# Continuation lines of Reline's multiline editor get a dim prompt naming the
# open constructs, and Enter runs a complete command wherever the cursor is
# (Alt-Enter for a new line; see MB::Sound::UI::Prompt and
# MB::Sound::UI::EnterSubmits); deleting the first word of a line keeps the
# space after it (MB::Sound::UI::FirstLineSpaces), and Backspace after a
# continuation line's indentation joins it to the line above
# (MB::Sound::UI::BackspaceJoins).  Alt-Up/Alt-Down on a number steps it and
# runs the line again; Alt-Shift-Left/Right jump between numbers
# (MB::Sound::UI::NudgeKeys)
MB::Sound::UI::Prompt.install!
MB::Sound::UI::EnterSubmits.install!
MB::Sound::UI::FirstLineSpaces.install!
MB::Sound::UI::BackspaceJoins.install!
MB::Sound::UI::NudgeKeys.install!

# A line being typed is measured whole where its characters are plain, not a
# character at a time (MB::Sound::UI::LineWidths: fewer objects while a line is
# typed, so fewer collections beside the sound)
MB::Sound::UI::LineWidths.install!

# A switch out of the tiled screen from a key (NAV q, the palette) puts the
# line being edited aside in order with the keys typed before it
# (MB::Sound::UI::Switch::LineSave)
MB::Sound::UI::Switch::LineSave.install!

# Up and Down walk the lines in the order they ran, as the screen shows them:
# repeats stay, and edits to a recalled line are dropped once a line runs
# (MB::Sound::UI::ReplHistory)
MB::Sound::UI::ReplHistory.install!

# A flooded MIDI port (a MIDI loop's clock) saves pw-dump, debug_dump, and
# the console history to tmp/flood/ once (MB::Sound::MIDI::FloodCapture)
MB::Sound::MIDI::FloodCapture.install!

# Lines other threads print while a line is being typed at the plain prompt
# (dropout notices, MIDI notices, warnings) go above the prompt, and the line
# is drawn again below them (MB::Sound::UI::AbovePrompt)
MB::Sound::UI::AbovePrompt.install!

# Pry 0.16 reads with Reline's multiline editor, which treats piped input as
# one paste and evaluates it as a single block (so `printf 'a\nb\n' |
# bin/sound.rb` stopped at the first error and printed no results).  Read
# piped input a line at a time, as Pry 0.14 did.
Pry.config.multiline = false unless $stdin.tty?

# A console started with $MB_SOUND_CHECKOUT_TMP (an agent's, or a console
# replay's: MB::Sound::Take::ConsoleReplay) keeps its line history there, as
# it keeps its takes (MB::Sound::Take.data_dir), not in the user's own
if (console_scratch = MB::Sound::Internal.checkout_tmp_override)
  Pry.config.history_file = File.join(console_scratch, 'pry_history')
end

# Work around issue introduced in pry-byebug 3.10.x that breaks Pry when
# launched from a console script like this one.
#
# See comments on https://github.com/mike-bourgeous/mb-sound/issues/37
#
# TODO: remove this workaround if/when a proper fix ends up upstream.
#
# Without pry-byebug (an installed gem), Pry's own REPL.
if Pry::REPL.respond_to?(:start_without_pry_byebug)
  class PryByebugWorkaround < Pry::REPL
    def self.start(options = {})
      return start_without_pry_byebug(options) unless options[:load_pry_byebug] != false
      super
    end
  end
  console_driver = PryByebugWorkaround
else
  console_driver = Pry::REPL
end

# The console's line editing, evaluation, and printing compiled by YJIT before
# anything plays (the first lines typed otherwise hold the GVL while it
# compiles them: dropouts; MB::Sound::UI.warm_up_console)
startup_step.('Warming up the console') { MB::Sound::UI.warm_up_console }

# An exception that ends the console writes a debug_dump (the take, the
# session's state, the exception) before it prints
begin
  Pry.start(
    MB::Sound,
    prompt: Pry::Prompt.new(:mb_sound, "The interactive sound environment's default prompt", [
      # Pry's line counter, then the state only commands change: recording and
      # armed tracks, the form's section or scene (MB::Sound::UI::Prompt and
      # UI.prompt_status; MB::Sound::UI.prompt_status_enabled = false turns the
      # state off); continuation lines get a dim prompt naming what is open
      -> (obj, nest, pry) { MB::Sound::UI::Prompt.main(obj, nest, pry) },
      -> (obj, nest, pry) { MB::Sound::UI::Prompt.continuation(pry.eval_string) },
    ]),
    # Typos and errors raised on purpose print as one line with suggestions;
    # likely bugs keep a backtrace without Pry's frames (see
    # MB::Sound::ErrorFormat; `wtf?` shows the last full backtrace); the
    # take keeps the error for a debug take's `# raised:` line
    exception_handler: ->(output, exception, pry) {
      MB::Sound::Take::Output.raised(exception)
      output.puts(MB::Sound::ErrorFormat.console(exception, color: MB::Sound::ColorPolicy.color?(output), code: pry.input_ring.to_a.last))
    },
    load_pry_byebug: false,
    driver: console_driver
  )
rescue Exception => e # rubocop:disable Lint/RescueException (SystemExit and Interrupt pass)
  raise if e.is_a?(SystemExit) || e.is_a?(Interrupt)
  begin
    dir = MB::Sound.debug_dump(exception: e) # (before the UI closes: ui.txt keeps the screen)
    MB::Sound::UI.off rescue nil
    $stderr.puts "\e[1;31mThe console ended with #{e.class}: #{e.message}\e[0m (debug dump: #{dir})"
  rescue Exception => e2 # rubocop:disable Lint/RescueException
    $stderr.puts "(debug_dump failed: #{e2.class}: #{e2.message})"
  end
  raise
ensure
  MB::Sound::Take.active&.wait_for_saves # (a save waiting on the git version lookup still writes)
  MB::Sound::Take.active&.stop_autosave
end

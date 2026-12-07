# A late scheduler thread, on demand: MB_SOUND_SCHEDULER_DELAY=seconds (or
# SchedulerDelay.seconds = s in an example) makes a realtime Session's
# scheduler thread sleep that long (wall clock) before it starts each block
# handed to it, as a loaded machine can (fixes-25 found form_spec's start
# race this way: 0 failures in 50 runs under load, every run with a 0.2 s
# delay).
#
# Specs that drive a realtime Session on a virtual-clock NullOutput across
# scheduled blocks must pass with it: Internal.wait_audio waits for blocks
# handed to the scheduler thread before it lets more audio through
# (Scheduler#wait_handed, fixes-26), so a late thread can't see the
# timeline carried past a block's time.  A spec that consumes the virtual
# clock directly (NullOutput#consume) has no such wait and fails with it.
#
#     MB_SOUND_SCHEDULER_DELAY=0.2 bundle exec rspec spec/lib/mb/sound/form_spec.rb
#
# Examples that use it in the suite: schedule_methods_spec's "on a virtual
# clock" (everyday), and the slow tier's delayed variants in form_spec
# (a form's start, a silent section) and session_fuzz_spec (form_start).
# Rendering sessions run blocks inline and are never delayed.
module SchedulerDelay
  @seconds = ENV['MB_SOUND_SCHEDULER_DELAY'] && Float(ENV['MB_SOUND_SCHEDULER_DELAY'])

  class << self
    # The delay (seconds), or nil for none.
    attr_accessor :seconds

    # Runs the block with a delay of +seconds+, putting the old one back.
    def with(seconds)
      was = @seconds
      @seconds = seconds
      yield
    ensure
      @seconds = was
    end
  end

  # Prepended to Session::Scheduler.
  module Run
    private

    def run(entry, time, deadline)
      d = SchedulerDelay.seconds
      sleep d if d && d > 0 && Thread.current.equal?(@thread)
      super
    end
  end
end

MB::Sound::Session::Scheduler.prepend(SchedulerDelay::Run)

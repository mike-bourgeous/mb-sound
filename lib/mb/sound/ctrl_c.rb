module MB
  module Sound
    # Ctrl-C as the way a script stops (midi-ctrl-c-1, 2026-12-12): the
    # bin/midi scripts print "(Ctrl-C quits)" or "(Ctrl-C stops)" when they
    # start reading live input, and from that line on Ctrl-C must end them
    # the way their normal end does (exit status 0, their closing lines
    # printed, inputs and Sessions closed), not by the signal with a
    # backtrace.  The Mac's merge gate caught midi_events.rb dying of
    # SIGINT when Ctrl-C came between that line and its rescue; the chart
    # scripts (MidiViewer) had the same window.
    #
    # One mechanism: the reading runs inside CtrlC.quits, which rescues the
    # Interrupt Ruby raises in the main thread on SIGINT anywhere in the
    # block, setup included; and the line that promises it is printed only
    # inside such a block (MIDI::Input.reading_text asks CtrlC.armed?), so a
    # script that forgets the block doesn't promise what it can't keep.
    # Code that wants a gentler stop (finish the current loop, print a
    # chart) still traps INT itself inside the block.
    #
    #     MB::Sound::CtrlC.quits do
    #       reader = MB::Sound::MIDI::RealtimeReader.new(nil)  # prints "... (Ctrl-C quits)"
    #       loop { ... }
    #     end                                                  # => :interrupted after Ctrl-C
    module CtrlC
      @depth = 0

      class << self
        # Runs the block with Ctrl-C ending it: returns the block's value,
        # or :interrupted when an Interrupt ended it.
        def quits
          @depth += 1
          yield
        rescue Interrupt
          :interrupted
        ensure
          @depth -= 1
        end

        # True inside .quits: a line may promise that Ctrl-C quits.
        def armed?
          @depth > 0
        end
      end
    end
  end
end

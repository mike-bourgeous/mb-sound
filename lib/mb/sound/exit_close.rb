module MB
  module Sound
    # Closes open Sessions and outputs at exit (so their threads stop and
    # their outputs drain before Ruby tears down) without keeping them
    # alive: one at_exit hook for the process, and a weak registry of what
    # it closes.
    #
    # Each realtime Session used to register its own `at_exit { close }`,
    # and that block held the Session, so every Session that ever started
    # its thread, with every graph it had played, stayed reachable until
    # the process exited, closed or not (a full spec run kept a dozen
    # Synths alive this way; see design/notes/audio_io.md).  A block
    # registered with at_exit is a GC root, so library code registers
    # objects here instead (spec/lib/mb/sound/exit_close_spec.rb checks
    # lib/ for other at_exit blocks).
    #
    # Objects are closed latest first, like separate at_exit blocks were
    # (a Session before the output it opened).
    module ExitClose
      @mutex = Mutex.new
      @registry = ObjectSpace::WeakMap.new
      @serial = 0
      @hook = false
      @error_printer = nil

      # Added to the serial of objects registered with +first: true+.
      FIRST = 1 << 60

      class << self
        # Closes +object+ (calling its #close) at exit unless it was
        # collected or #unregister-ed first.  Holds +object+ weakly.
        # +:first+ objects close before all others (latest first among
        # themselves): the top-level DSL's wait for background playback
        # (DSL::ExitWait) must run before the Session it waits for closes.
        # Returns +object+.
        def register(object, first: false)
          @mutex.synchronize do
            unless @hook
              @hook = true
              at_exit { close_all }
            end
            @registry[object] = (@serial += 1) + (first ? FIRST : 0) unless @registry.key?(object)
          end
          object
        end

        # Has +object+ close right after +user+, which uses it, if it would
        # close before (it was registered later: the output `latency` or
        # `use_output` gives a Session that plays already).  Does nothing for
        # one that isn't registered.
        def close_after(object, user)
          @mutex.synchronize do
            mine, first = @registry[object], @registry[user]
            @registry[object] = first - 0.5 if mine && first && mine > first
          end
        end

        # Forgets +object+ (call from #close).  Returns +object+.
        def unregister(object)
          @mutex.synchronize { @registry.delete(object) }
          object
        end

        # Returns true if +object+ will be closed at exit.
        def registered?(object)
          @mutex.synchronize { @registry.key?(object) }
        end

        # The objects still registered, latest first.
        def objects
          list = []
          @mutex.synchronize { @registry.each { |o, n| list << [o, n] } }
          list.sort_by { |_, n| -n }.map(&:first)
        end

        # A Proc printing an error that is ending the program, or nil (Ruby
        # prints it): the top-level DSL and the script helpers set
        # ErrorFormat's script printer (see ErrorFormat.print_script_error).
        attr_reader :error_printer

        # Prints errors ending the program with +printer+ (a Proc taking
        # the exception, returning true if it printed it) after everything
        # registered has closed (see #close_all); nil goes back to Ruby's
        # backtrace.
        def error_printer=(printer)
          @mutex.synchronize do
            @error_printer = printer
            unless @hook || printer.nil?
              @hook = true
              at_exit { close_all }
            end
          end
        end

        # Closes every registered object, latest first, ignoring errors
        # (the at_exit hook).  Then, if an uncaught error is ending the
        # program and an #error_printer is set, prints it that way instead
        # of Ruby's backtrace (the status is still 1).
        def close_all
          # (read first: what closes empties it by raising and rescuing inside,
          # on Ruby 4.1 also by an early `return` from a method with a rescue)
          e = $!
          ending = nil
          objects.each do |o|
            o.close
          rescue StandardError
            nil
          rescue Exception => other # rubocop:disable Lint/RescueException
            # (a second Ctrl-C, or a script's `trap('TERM') { exit }`: the rest
            # closes too, or a Session's recordings would be cut short; the
            # first one's exit status stays)
            ending ||= other
          end
          raise ending if ending
          return unless error_printer && e.is_a?(StandardError)

          printed = begin
            error_printer.call(e)
          rescue StandardError
            false
          end
          return unless printed

          # Ruby prints the uncaught error to $stderr after the at_exit
          # hooks (a SystemExit raised here doesn't replace it), so that
          # print goes nowhere; the exit status stays 1
          $stderr.flush
          $stderr = File.open(File::NULL, 'w')
        end
      end
    end
  end
end

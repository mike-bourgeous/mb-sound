module MB
  module Sound
    module UI
      # The console's thread hands the GVL to the live render thread while
      # a line is being typed (ux-friction-12; the maintainer, natively on
      # macOS at `latency :low`: "typing causes xruns, but the 8 parallel
      # rspec in another tab does not").  Each key runs Reline's editing
      # and redraw, Pry's syntax highlighting of the whole line, and, on
      # Up and Down, a history entry's redraw, all as Ruby on the console's
      # thread, which was not a yielder: the render thread, woken for its
      # next buffer, waited for Ruby's timer (RUBY_THREAD_TIMESLICE, 10 ms)
      # or the next blocking read, longer than :low's queue holds.
      #
      # Prepended to Pry::REPL, so #read_line (one line's editing, from its
      # prompt to Enter) runs in Internal.yielding_to_render: a yielder
      # gives the GVL up at its next interrupt check once the render thread
      # waits for it, and a thread switch changes nothing it computes.
      # Evaluating the line does not yield by default (the maintainer's
      # call: his lines run there); MB_SOUND_CONSOLE_YIELD=all also wraps
      # Pry#eval (the line's hooks, evaluation, and printed result), for
      # measuring.  .install! is idempotent (bin/sound.rb, and Tiles before
      # it hosts a REPL); MB_SOUND_CONSOLE_YIELD=0 leaves it out.
      module ConsoleYield
        # True unless MB_SOUND_CONSOLE_YIELD=0.
        def self.enabled?(env = ENV) = env['MB_SOUND_CONSOLE_YIELD'] != '0'

        # True with MB_SOUND_CONSOLE_YIELD=all: evaluating lines yields too.
        def self.evaluation?(env = ENV) = env['MB_SOUND_CONSOLE_YIELD'] == 'all'

        # Prepended to Pry with MB_SOUND_CONSOLE_YIELD=all.
        module Evaluation
          def eval(*args, **kwargs, &block)
            Internal.yielding_to_render { super }
          end
        end

        # Prepends this module to Pry::REPL (once), and Evaluation to Pry
        # with .evaluation?.  Returns true if it is installed.
        def self.install!
          return false unless enabled? && defined?(::Pry::REPL)
          ::Pry::REPL.prepend(self) unless ::Pry::REPL.ancestors.include?(self)
          ::Pry.prepend(Evaluation) if evaluation? && !::Pry.ancestors.include?(Evaluation)
          true
        end

        def read_line(*args, **kwargs, &block)
          Internal.yielding_to_render { super }
        end
      end
    end
  end
end

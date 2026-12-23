module MB
  module Sound
    module UI
      # The console's thread hands the GVL to the live render thread while
      # a line is being typed, and while it runs (ux-friction-12; the maintainer, natively on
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
      # Pry#eval (the line's hooks, evaluation, and printed result) yields
      # too, since typed-lines-1: a line that builds a sound (`track`, `fx`)
      # runs 0.1-0.4 s of Ruby, and one that changed a single number dropped
      # audio on `latency :default` where the render thread had to wait for
      # it.  The line returns later by what the render thread took.
      #
      # MB_SOUND_CONSOLE_YIELD: unset or `all`, both; `typing`, only while a
      # line is typed, as before; `0`, neither.  .install! is idempotent
      # (bin/sound.rb, and Tiles before it hosts a REPL).
      module ConsoleYield
        # True unless MB_SOUND_CONSOLE_YIELD=0.
        def self.enabled?(env = ENV) = env['MB_SOUND_CONSOLE_YIELD'] != '0'

        # True unless MB_SOUND_CONSOLE_YIELD is `typing` or 0: evaluating
        # lines yields too.
        def self.evaluation?(env = ENV) = !%w[0 typing].include?(env['MB_SOUND_CONSOLE_YIELD'])

        # Prepended to Pry with .evaluation?.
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

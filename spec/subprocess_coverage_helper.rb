# Loaded through RUBYOPT (see spec/support/subprocess_coverage.rb) into Ruby
# subprocesses started by specs, mostly bin/ scripts.  Records plain Ruby
# Coverage and writes this process's results for project files to its own
# JSON file, which the spec process adds to its SimpleCov report.
#
# Only the stdlib Coverage extension is loaded before the script, so gems
# are still activated by the script's own `require 'bundler/setup'`.
require 'coverage'

Coverage.start(lines: true, branches: true)

# The error (or exit) that ended the script, once it has ended.
module SubprocessCoverageEnd
  class << self
    attr_accessor :error
  end

  # Prepended to Kernel.  A script loaded from a -r file ends before Ruby's
  # main program starts, and Ruby then runs its at_exit blocks with $! nil,
  # after printing the error itself: they can't tell a script that raised
  # from one that ended (MB::Sound::DSL::ExitWait waited for a forever tone
  # after an error, 2026-12-26).  This gives a block the $! it has without
  # coverage, once the script itself raised or exited.
  #
  # Still different under coverage (nothing in lib/ or bin/ does these): an
  # exit or error inside an at_exit block of a script that ended well leaves the
  # status 0, `END { }` sees $! nil, and there is no DATA.
  module AtExit
    private

    def at_exit(&block)
      return super unless block

      super() do
        if SubprocessCoverageEnd.error
          begin
            raise SubprocessCoverageEnd.error
          rescue Exception # (exits and signals too; $! is set in here)
            block.call
          end
        else
          block.call
        end
      end
    end
  end

  # The same for Kernel.at_exit { }.
  module KernelAtExit
    def at_exit(&) = Object.new.send(:at_exit, &)
  end
end

save_coverage = lambda do
  dir = ENV['MB_SOUND_SUBPROCESS_COVERAGE']
  next unless dir && File.directory?(dir)

  require 'json'

  root = File.expand_path('..', __dir__) + '/'
  results = Coverage.result.select { |path, _| path.start_with?(root) && !path.include?('/vendor/') }
  name = File.join(dir, "#{Process.pid}-#{rand(1 << 32).to_s(16)}.json")

  # Written to a temporary name and renamed, so a reader never sees half a file
  File.write("#{name}.part", JSON.dump(results))
  File.rename("#{name}.part", name)
rescue => e
  warn "Could not save subprocess coverage: #{e}"
end

# (registered first, so it runs after every at_exit block of the script)
at_exit do
  save_coverage.call
  # Raised again last, for Ruby to print it (or end by its signal) where it
  # does after a main program
  raise SubprocessCoverageEnd.error if SubprocessCoverageEnd.error
end

Kernel.prepend(SubprocessCoverageEnd::AtExit)
Kernel.singleton_class.prepend(SubprocessCoverageEnd::KernelAtExit)

# Coverage only records files loaded after it starts, so the script ($0)
# is loaded from here instead of by Ruby itself (with load, not require, so
# extensionless scripts like binstubs work too).
if File.file?($0)
  begin
    load File.expand_path($0)
  rescue Exception => e # (exits and signals too)
    SubprocessCoverageEnd.error = e
    # (the status is this exit's: Ruby ignores an at_exit block's here)
    exit(e.is_a?(SystemExit) ? e.status : 1)
  end
  exit 0
end

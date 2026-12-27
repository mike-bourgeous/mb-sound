require 'open3'
require 'json'

# A script run under coverage (RUBYOPT's spec/subprocess_coverage_helper.rb)
# must end as it does without: tests-combine-1's coverage run waited 21
# minutes for a forever tone, because the exit's wait didn't see the error
# that had ended the song.
RSpec.describe('spec/subprocess_coverage_helper.rb') do
  helper = File.expand_path('subprocess_coverage_helper.rb', __dir__)

  {
    'ends' => ['', 0],
    'raises' => ["raise ArgumentError, 'oops'", 1],
    'raises over an error' => ["begin; raise 'inner'; rescue; raise 'outer'; end", 1],
    'exits with a status' => ['exit 3', 3],
    'aborts' => ["abort 'bye'", 1],
    'is interrupted' => ['Process.kill(:INT, $$); sleep 5', :INT],
    'is terminated' => ['Process.kill(:TERM, $$); sleep 5', :TERM],
  }.each do |how, (code, ended)|
    it "ends a script that #{how} as without coverage" do
      script = tmp_path('ends.rb')
      File.write(script, "at_exit { puts \"at exit: \#{$!.inspect}\" }\nKernel.at_exit { puts \"Kernel's: \#{$!.inspect}\" }\n$stdout.sync = true\n#{code}\n")
      dir = tmp_path('coverage')
      FileUtils.mkdir_p(dir)

      plain, covered = [[], ["-r#{helper}"]].map { |args|
        out, status = Open3.capture2e({ 'RUBYOPT' => nil, 'MB_SOUND_SUBPROCESS_COVERAGE' => dir }, RbConfig.ruby, *args, script)
        # (the trace has the helper's own frames, and "<top (required)>")
        [out.lines.grep_v(/^\s+from /).map { |l| l.gsub(script, 'ends.rb').gsub('<top (required)>', '<main>') },
         status.signaled? ? Signal.signame(status.termsig).to_sym : status.exitstatus]
      }
      expect(plain.last).to eq(ended)
      expect(covered).to eq(plain)
      expect(Dir[File.join(dir, '*.json')].length).to eq(1) # (only the covered run writes, whatever ended it)
    end
  end
end

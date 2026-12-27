#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Brings saved sets, graph documents, and library files of older formats to
# the form that mb-sound reads and writes now, and compares how each sounds
# before and after.
#
# Usage: $0 PATH [...]                    how many files there are of each format
#        $0 --to DIR PATH [...]           converted copies in DIR; PATH is left alone
#        $0 --in-place PATH [...]         the files themselves
#        $0 --reader                      the folder of the mb-sound that reads them
#
# PATH is a file or a folder (searched for .rb files that begin with a `graph
# N` or `library N` line).
#
# mb-sound reads one format.  The last commit that read the ones before is
# MB::Sound::GraphIO::LAST_READER, and its own bin/convert_saved.rb does the
# work: this script checks that commit out into a folder (tmp/reader-COMMIT of the
# checkout, or of $MB_SOUND_CHECKOUT_TMP), compiles it there the first time (a
# minute or two), and runs it.  It needs mb-sound's git history, so a checkout,
# not an installed gem.  An older file can also be played there as it is:
#
#     cd $(bin/convert_saved.rb --reader) && bin/sound.rb
#
# A document of one graph keeps its text, comments too, with what later
# formats changed written out (a delay's `dry: 0`, a reverb's `level:
# -18.6.db`); a set from format 46 on too if it sounds the same so, and any
# other set is loaded and saved again.  Each is played before and after,
# --seconds of it (4) and of each scene, and its line says how far apart they
# are, in dB below the peak; one further apart than --apart (-80) is not
# written.
#
# Examples:
#     $0 ~/my_sets
#     $0 --to /tmp/converted ~/my_sets

require 'bundler/setup'
require 'mb-sound'
require 'fileutils'

MB::Sound.script(
  args: 0..,
  to: [nil, String, 'Write converted copies into this folder'],
  in_place: [false, 'Write the converted text into the files themselves'],
  seconds: [4.0, 'How much of each document, and of each scene, is compared (0: nothing)', 0.0..60.0],
  apart: [-80.0, 'The most a converted document may differ, in dB below its peak', -200.0..0.0],
  reader: [false, 'Only make the mb-sound that reads older files, and print its folder'],
) { |paths, p|
  stop = ->(why) { raise MB::Sound::ScriptRunner::InputError, why }
  stop.('Pass the files or folders to convert') if paths.empty? && !p.reader

  commit = MB::Sound::GraphIO::LAST_READER
  root = File.expand_path('..', __dir__)
  dir = File.join(MB::Sound::Internal.checkout_tmp_override || File.join(root, 'tmp'), "reader-#{commit}")
  ready = File.join(dir, 'compiled')
  unless File.file?(ready)
    known = system('git', '-C', root, 'cat-file', '-e', "#{commit}^{commit}", out: File::NULL, err: File::NULL)
    stop.("This mb-sound has no git history with commit #{commit}, which reads older files: run it from a checkout") unless known
    $stderr.puts "Making the mb-sound of #{commit} in #{dir} (once; a minute or two)"
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(File.dirname(dir))
    fetched = system('git', 'clone', '-q', '--shared', '--no-checkout', root, dir) && system('git', '-C', dir, 'checkout', '-q', commit)
    log = "#{dir}/compile.log"
    built = fetched && Bundler.with_unbundled_env {
      system({ 'BUNDLE_GEMFILE' => File.join(dir, 'Gemfile') }, 'bundle', 'exec', 'rake', '-f', 'Rakefile', 'compile', chdir: dir, out: log, err: %i[child out])
    }
    stop.("Couldn't make it: see #{log}") unless built
    FileUtils.touch(ready)
  end
  next puts(dir) if p.reader

  options = ['--seconds', p.seconds.to_s, '--apart', p.apart.to_s]
  options.push('--to', File.expand_path(p.to)) if p.to
  options << '--in-place' if p.in_place
  done = Bundler.with_unbundled_env {
    system({ 'BUNDLE_GEMFILE' => File.join(dir, 'Gemfile') }, File.join(dir, 'bin/convert_saved.rb'), *options, *paths.map { |f| File.expand_path(f) }, chdir: dir)
  }
  stop.('Not everything was converted') unless done
}

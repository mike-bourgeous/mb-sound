# A fresh log folder for every run of a parallel spec runner
# (spec/parallel_specs.rb, spec/valgrind/memcheck_parallel.rb), so a later
# run never removes an earlier one's logs (the maintainer, 2026-12-14, after
# a merge gate's failure text was lost: "Fix the loss of logs; each run
# should use a separate log").
#
#     dir = RunDirs.fresh('tmp/parallel')
#     # => "tmp/parallel/20261214-224512-123456" (the run's logs go here);
#     #    tmp/parallel/latest points at it; the oldest beyond KEEP go
require 'fileutils'

module RunDirs
  # Runs kept per base folder (the newest; older ones are removed when a new
  # one starts).  A merge train runs the gate, the slow group, and the batch
  # suite, and a day may hold several trains.
  KEEP = 30

  # The link to the newest run's folder.
  LATEST = 'latest'

  # Names of run folders: the start time (local, so they match the dated
  # work folders) and the process id (two runs started in one second).
  NAME = /\A\d{8}-\d{6}-\d+\z/

  module_function

  # Makes and returns a new run folder under +base+, points base/latest at
  # it, and removes the oldest run folders beyond +keep+ and any loose
  # files the runners wrote straight into +base+ before this.
  def fresh(base, keep: KEEP, now: Time.now, pid: Process.pid)
    FileUtils.mkdir_p(base)
    name = "#{now.strftime('%Y%m%d-%H%M%S')}-#{pid}"
    dir = File.join(base, name)
    FileUtils.mkdir_p(dir)
    link(base, name)
    prune(base, keep)
    dir
  end

  # Run folders under +base+, oldest first.
  def runs(base)
    return [] unless File.directory?(base)

    Dir.children(base).select { |n| n.match?(NAME) && File.directory?(File.join(base, n)) }
       .sort_by { |n| [n[0, 15], n[16..].to_i] }
  end

  def link(base, name)
    path = File.join(base, LATEST)
    tmp = "#{path}.#{Process.pid}"
    File.symlink(name, tmp)
    File.rename(tmp, path) # (atomic: a reader never sees no link)
  rescue NotImplementedError, SystemCallError
    FileUtils.rm_f(tmp) if tmp
  end

  def prune(base, keep)
    old = runs(base)
    old.first([old.length - keep, 0].max).each { |n| FileUtils.rm_rf(File.join(base, n)) }
    Dir.children(base).each do |n|
      path = File.join(base, n)
      FileUtils.rm_f(path) if File.file?(path) && !File.symlink?(path) && n.match?(/\A\d+\.[\w.]+\z/)
    end
  end
end

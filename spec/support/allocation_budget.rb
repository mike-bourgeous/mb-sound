require 'objspace'

# Counts the Ruby objects (and their bytes) a render path allocates per
# buffer, for render_allocations_spec.rb's budgets (alloc-2, 2026-10-25).
#
#     m = AllocationBudget.measure(buffers: 400) { session.process_buffer }
#     m.objects_per_buffer   # every object Ruby allocated (GC.stat), hidden ones too
#     m.bytes_per_buffer     # ObjectSpace.memsize_of of the traceable ones (Numo data included)
#     m.top(5)               # [["lib/mb/sound/x.rb:12 Numo::SFloat", objects per buffer, bytes per buffer], ...]
#     m.report               # a few lines for failure messages
#
# The window runs with GC off and ObjectSpace.trace_object_allocations on
# (a TracePoint: fine in a spec, never in lib/), then walks the objects of
# that GC generation by allocating file:line and class.  Objects internal
# to the VM or Numo (no source file) count in the totals but not in #top.
# Debug checks that walk graphs on the render path are off meanwhile
# (Session::Strip.structure_check, which spec_helper turns on).
#
# Budgets are for the C kernels: under MB_SOUND_KERNELS=check or ruby the
# mirrors allocate per sample (about 30,000 objects a buffer for the small
# song), so #measure skips the example there.  With GC off, everything a
# window allocates stays until it ends (with its allocation record and the
# walk's keys, about 0.8 kB an object), so a window stops with
# WindowTooBig past MAX_OBJECTS instead of growing the process without
# bound (fixes-22: render_allocations_spec in check mode reached 27 GB).
module AllocationBudget
  # Objects one measured window may allocate (about 1.6 GB of memory with
  # GC off; budgeted windows allocate at most a few hundred thousand).
  MAX_OBJECTS = 2_000_000

  class WindowTooBig < RuntimeError; end

  Result = Struct.new(:buffers, :objects, :bytes, :sites, keyword_init: true) do
    def objects_per_buffer = objects.to_f / buffers
    def bytes_per_buffer = bytes.to_f / buffers

    # The +n+ sites allocating the most objects, per buffer.
    def top(n = 5)
      sites.sort_by { |_, (c, _)| -c }.first(n).map { |k, (c, b)| [k, (c.to_f / buffers).round(2), (b.to_f / buffers).round] }
    end

    def report(n = 8)
      lines = [format('%.1f objects (%.0f bytes) per buffer over %d buffers; top allocators (objects, bytes per buffer):', objects_per_buffer, bytes_per_buffer, buffers)]
      top(n).each { |site, c, b| lines << format('  %7.2f %8d  %s', c, b, site) }
      # (objects ObjectSpace.each_object never yields: imemos, from a
      # return or break out of a block, each_with_index, loop do, a
      # captured block's environment; ObjectSpace.dump_all lists them
      # with their sites; ui-perf-2 round 3 found 77 a frame there)
      unseen = objects - sites.sum { |_, (c, _)| c }
      lines << format('  %7.2f          without a site (imemos and other internal objects: ObjectSpace.dump_all shows them)', unseen.to_f / buffers) if unseen > buffers / 2
      lines.join("\n")
    end
  end

  # Why allocation budgets can't be measured with the current kernel modes
  # (a String), or nil when every kernel runs C.
  def self.unmeasurable
    shown = kernel_modes or return nil
    "allocation budgets measure the C kernels; with kernels #{shown} the Ruby mirrors allocate per sample"
  end

  # The kernel modes other than C, as MB_SOUND_KERNELS says them ("check",
  # "fast_ui=ruby"), or nil when every kernel runs C.
  def self.kernel_modes
    k = MB::Sound::Kernels
    modes = k.overrides.reject { |_, m| m == :c }
    return nil if k.mode == :c && modes.empty?

    k.mode == :c ? modes.map { |n, m| "#{n}=#{m}" }.join(',') : k.mode.to_s
  end

  # Skips the running example unless every kernel runs C, for examples
  # that measure the C path without .measure: a GC.stat count around a few
  # lines, or a realtime timing (+why+ says what then; fixes-23: under
  # MB_SOUND_KERNELS=check such examples failed by design, not by a kernel
  # mismatch).  Returns nil when it doesn't skip.
  def self.c_kernels_only(why = nil)
    shown = kernel_modes or return nil
    skip_example(why ? "#{why}; with kernels #{shown} the Ruby mirrors run instead" : unmeasurable)
  end

  # Skips the running example (RSpec's skip, which marks it skipped).
  def self.skip_example(reason)
    RSpec.current_example.example_group_instance.skip(reason)
  end

  # How many objects per call above a baseline still count as allocating
  # nothing per call (see .objects_per_call): under one, so a path that
  # allocates even one object a call fails, with room for a few strays.
  PER_CALL_MARGIN = 0.5

  # The objects allocated per call of the block, over +calls+ calls after
  # +warm+ unmeasured ones, with GC off (a Float).  GC.stat counts every
  # thread's allocations, so a few objects another thread allocates (a
  # waiter reaping a child process an earlier example started, a reader
  # thread an example left) can land in any window: compare per-call counts
  # over many calls within PER_CALL_MARGIN, never one window's exact count.
  # (fixes-25: faders_spec's pan check counted 869 objects against 868 over
  # 50 buffers in a parallel merge-gate run, and never alone: no stray in
  # 400 windows quiet, beside 20 busy loops, or after the session specs in
  # one process.)
  def self.objects_per_call(calls:, warm: 1)
    warm.times { yield }
    GC.disable
    before = GC.stat(:total_allocated_objects)
    calls.times { yield }
    (GC.stat(:total_allocated_objects) - before).to_f / calls
  ensure
    GC.enable
  end

  # Runs the block +buffers+ times in the measured window (after the
  # caller's warm-up).  Returns a Result.  Skips the current example when
  # kernels aren't all C (see .unmeasurable), and raises WindowTooBig once
  # the window passes +max_objects+.
  def self.measure(buffers:, max_objects: MAX_OBJECTS)
    if (reason = unmeasurable)
      skip_example(reason)
    end

    root = File.expand_path('../..', __dir__)
    check = MB::Sound::Session::Strip.structure_check
    MB::Sound::Session::Strip.structure_check = false
    GC.start
    GC.disable
    gen = GC.count
    a0 = GC.stat(:total_allocated_objects)
    ObjectSpace.trace_object_allocations do
      buffers.times do |i|
        yield
        n = GC.stat(:total_allocated_objects) - a0
        next if n <= max_objects

        raise WindowTooBig, format('the measured window allocated %d objects in %d of %d buffers (%.0f a buffer), over %d: stopped, since GC is off while it runs', n, i + 1, buffers, n.to_f / (i + 1), max_objects)
      end
    end
    objects = GC.stat(:total_allocated_objects) - a0

    # Counted by [file, line, class] first: with GC still off, one Array
    # and the file String an object, not a formatted key each
    raw = Hash.new { |h, k| h[k] = [0, 0] }
    bytes = 0
    ObjectSpace.each_object do |o|
      next unless ObjectSpace.allocation_generation(o) == gen
      file = ObjectSpace.allocation_sourcefile(o) or next
      size = ObjectSpace.memsize_of(o)
      bytes += size
      s = raw[[file, ObjectSpace.allocation_sourceline(o), Kernel.instance_method(:class).bind_call(o)]]
      s[0] += 1
      s[1] += size
    end
    sites = Hash.new { |h, k| h[k] = [0, 0] }
    raw.each do |(file, line, klass), (c, b)|
      s = sites["#{file.delete_prefix("#{root}/").sub(%r{\A.*/gems/}, 'gem ')}:#{line} #{klass}"]
      s[0] += c
      s[1] += b
    end
    Result.new(buffers: buffers, objects: objects, bytes: bytes, sites: sites)
  ensure
    MB::Sound::Session::Strip.structure_check = check unless check.nil?
    ObjectSpace.trace_object_allocations_clear
    GC.enable
  end
end

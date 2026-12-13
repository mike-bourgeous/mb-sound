module MB
  module Sound
    class DropoutProbe
      # Every garbage collection while the probe runs, one record each, and
      # the process's allocation per second (jit-gc-1, 2026-12-12: the GC
      # study at `latency :low`, where nearly every dropout on the
      # maintainer's Linux desktop was a GC step).
      #
      # A collection is the GC steps FastUI::GVLProbe logged with its
      # GC.count (the marking and sweeping steps of one collection, on
      # whichever threads ran them; steps under the probe's +gc_threshold+
      # are not logged), plus what the probe's polls read: whether it was a
      # major (GC.stat's major count) and why (GC.latest_gc_info's
      # :major_by and :gc_by, read for the newest collection at each poll,
      # so a poll that saw several collections names only the last).  The
      # per-second rows give objects allocated (every thread), live, old,
      # and write-barrier-unprotected objects, malloc growth and its limit,
      # collections, YJIT's compile time, and resident memory, so a burst of
      # collections can be matched with what allocated then.
      #
      # Fed by the probe's thread under its lock; read by Report.
      class GCLog
        # Collections kept (a run collecting more keeps the first ones).
        MAX_COLLECTIONS = 50_000

        # Per-second rows kept (about 14 hours).
        MAX_SECONDS = 50_000

        attr_reader :collections, :seconds

        def initialize(started_mono, gc_count)
          @started_mono = started_mono
          @count0 = gc_count
          @collections = {} # GC.count => Hash
          @seconds = []
          @last_count = gc_count
          @last_majors = GC.stat(:major_gc_count)
          @second = nil # [second index, allocated at its start, count at its start, majors at its start]
        end

        # One logged GC step of collection +count+ by +thread+ (a name or
        # nil), from +a+ to +b+ (monotonic ns).
        def step(count, thread, a, b)
          c = collection(count) or return
          c[:a] ||= a
          c[:ns] += b - a
          c[:longest_ns] = b - a if b - a > c[:longest_ns]
          c[:steps] += 1
          name = thread || 'another thread'
          c[:by][name] = c[:by].fetch(name, 0) + (b - a)
        end

        # Reads GC's counters at a poll (+now+: monotonic ns; +yjit_ns+:
        # YJIT's compile time so far, or nil).
        def poll(now, yjit_ns = nil)
          count = GC.count
          majors = GC.stat(:major_gc_count)
          if count > @last_count
            new_majors = majors - @last_majors
            ((@last_count + 1)..count).each { |n| collection(n) }
            newest = collection(count)
            if newest
              major_by = GC.latest_gc_info(:major_by)
              newest[:gc_by] = GC.latest_gc_info(:gc_by)&.to_s
              newest[:major_by] = major_by&.to_s
              # (major_by names a reason even when the collection ran as a
              # minor, as with full marking off: GCQuiet; only a major count
              # that grew makes it a major)
              newest[:major] = true if major_by && new_majors > 0
            end
            # (the rest of this poll's majors: the earliest collections,
            # as DropoutProbe#sample guesses)
            marked = newest && newest[:major] ? 1 : 0
            ((@last_count + 1)...count).first([new_majors - marked, 0].max).each do |n|
              c = collection(n)
              c[:major] = true if c
            end
            ((@last_count + 1)..count).each do |n|
              c = collection(n)
              c[:seen] ||= now if c
            end
          end
          @last_count = count
          @last_majors = majors

          sec = (now - @started_mono) / 1_000_000_000
          allocated = GC.stat(:total_allocated_objects)
          if @second.nil?
            @second = [sec, allocated, count, majors, yjit_ns]
          elsif sec > @second[0]
            row(@second, allocated, count, majors, yjit_ns)
            @second = [sec, allocated, count, majors, yjit_ns]
          end
        end

        # The collections as Hashes for JSON, in order: :count, :t_s (its
        # first logged step, else the poll that saw it), :ms (all its
        # logged steps), :longest_ms, :steps, :by (ms per thread), :major,
        # :major_by, :gc_by (nil where a poll saw a later one).
        def to_a
          @collections.values.map { |c|
            at = c[:a] || c[:seen]
            {
              count: c[:count], t_s: at ? ((at - @started_mono) / 1e9).round(3) : nil,
              ms: (c[:ns] / 1e6).round(3), longest_ms: (c[:longest_ns] / 1e6).round(3), steps: c[:steps],
              by: c[:by].transform_values { |v| (v / 1e6).round(3) }, major: c[:major], major_by: c[:major_by], gc_by: c[:gc_by],
            }
          }
        end

        # Summary numbers: per kind (:minor, :major) the count and the
        # p50/p99/max of collection time and longest step (ms), reasons
        # tallied, and the allocation rate (objects per second, mean and
        # the busiest second).
        def summary
          list = to_a
          kinds = { minor: list.reject { |c| c[:major] }, major: list.select { |c| c[:major] } }
          h = kinds.transform_values { |cs|
            {
              count: cs.length,
              ms: stats(cs.map { |c| c[:ms] }),
              longest_ms: stats(cs.map { |c| c[:longest_ms] }),
              over_10ms: cs.count { |c| c[:longest_ms] >= 10.0 },
            }
          }
          h[:major_by] = kinds[:major].map { |c| c[:major_by] || '?' }.tally
          h[:gc_by] = list.map { |c| c[:gc_by] || '?' }.tally
          rates = @seconds.map { |r| r[:allocated] }
          h[:alloc_per_s] = { mean: rates.empty? ? nil : (rates.sum / rates.length.to_f).round, max: rates.max }
          h
        end

        # Lines for the text report.
        def text_lines
          s = summary
          lines = []
          %i[minor major].each do |k|
            x = s[k]
            next if x[:count] == 0

            lines << format('  %ss %d: p50/p99/max %s ms each (all steps), longest step %s ms; %d with a step of 10 ms or more',
              k, x[:count], trio(x[:ms]), trio(x[:longest_ms]), x[:over_10ms])
          end
          reasons = s[:major_by].map { |k, v| "#{k} #{v}" }.join(', ')
          lines << "  majors by: #{reasons}" unless reasons.empty?
          lines << "  started by: #{s[:gc_by].map { |k, v| "#{k} #{v}" }.join(', ')} (the newest at each poll; ? where a poll saw several)"
          a = s[:alloc_per_s]
          lines << format('  objects allocated per second: mean %s, busiest %s', a[:mean] || '-', a[:max] || '-') if a[:mean]
          worst = to_a.max_by(5) { |c| c[:longest_ms] }
          unless worst.empty?
            lines << '  longest: ' + worst.map { |c|
              by = c[:by].max_by { |_, v| v }&.first
              format('%.1f ms at +%s (%s%s, %s)', c[:longest_ms], Report.elapsed(((c[:t_s] || 0) * 1e9).round),
                c[:major] ? 'major' : 'minor', c[:major_by] ? " #{c[:major_by]}" : '', by || '?')
            }.join(', ')
          end
          lines
        end

        private

        def collection(count)
          return nil if count <= @count0
          return @collections[count] if @collections.key?(count)
          return nil if @collections.length >= MAX_COLLECTIONS

          @collections[count] = { count: count, a: nil, seen: nil, ns: 0, longest_ns: 0, steps: 0, by: {}, major: false, major_by: nil, gc_by: nil }
        end

        def row(start, allocated, count, majors, yjit_ns)
          return if @seconds.length >= MAX_SECONDS

          @seconds << {
            second: start[0], allocated: allocated - start[1], collections: count - start[2], majors: majors - start[3],
            yjit_ms: yjit_ns && start[4] ? ((yjit_ns - start[4]) / 1e6).round(2) : nil,
            live: GC.stat(:heap_live_slots), old: GC.stat(:old_objects), available: GC.stat(:heap_available_slots),
            # (write-barrier-unprotected objects every minor marks again, as
            # Numo arrays: the remembered set)
            unprotected: GC.stat(:remembered_wb_unprotected_objects),
            malloc_limit_mb: (GC.stat(:malloc_increase_bytes_limit) / 1e6).round(2),
            rss_mb: ProcessStats.rss_mb&.round(1),
            malloc_mb: (GC.stat(:malloc_increase_bytes) / 1e6).round(2), oldmalloc_mb: (GC.stat(:oldmalloc_increase_bytes) / 1e6).round(2),
          }
        end

        def stats(xs)
          return { p50: nil, p99: nil, max: nil } if xs.empty?

          s = xs.sort
          { p50: s[(s.length - 1) / 2], p99: s[((s.length - 1) * 0.99).round], max: s.last }
        end

        def trio(h)
          h[:max] ? format('%.1f/%.1f/%.1f', h[:p50], h[:p99], h[:max]) : '-'
        end
      end
    end
  end
end

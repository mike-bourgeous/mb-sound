# GC compaction sweep (fixes-25): every graph sweep factory renders the same
# samples when GC.compact moves Ruby objects between two of its buffers.
#
# C extensions that keep a VALUE where the GC can't update it (a library's
# callback data, a C struct's field marked with rb_gc_mark_movable but no
# dcompact) read a moved object's old slot after compaction: FastResample
# handed libsamplerate its own VALUE as callback data, and after
# GC.verify_compaction_references a resampler's next read raised "Callback
# is NilClass, not a Proc" (graph sweep entry "resample and oversample").
# Nothing in mb-sound compacts the heap, but a console user may
# (GC.compact, or GC.auto_compact = true).
#
# The graphs run in a forked child, so a crash fails this example instead
# of the spec process.  A factory whose two builds differ without
# compaction (randomness outside MB::Sound.seed) is checked against a third
# build instead of failing.  Slow tier (7.2 s on the Mac container); fast_resample_spec's
# compaction example stays in the everyday suite.
require_relative '../../../support/graph_sweep'

RSpec.describe('GC compaction sweep', :slow, memcheck_skip: 'graph_sweep_spec runs the same factories under Valgrind; a heap compaction there takes minutes') do
  # Every output's buffers (copies; nil once an output ends) for +count+
  # buffers of +graph+, or the exception it raised.
  def self.render(graph, count)
    outs = graph.respond_to?(:outputs) ? graph.outputs.to_a : [graph]
    Array.new(count) { outs.map { |o| o.sample(128)&.dup } }
  rescue => e
    "#{e.class}: #{e.message}"
  end

  def self.build(factory)
    MB::Sound.seed(1)
    factory.call(GraphSweep::Context.new)
  rescue => e
    "#{e.class}: #{e.message}"
  end

  # The names of the factories whose output changed across a compaction,
  # with what changed (run in the child), rendering +before+ and +after+
  # 128-sample buffers around it.
  def self.sweep(before: 2, after: 2)
    factories = GraphSweep.factories
    reference = factories.map { |_, f| g = build(f); g.is_a?(String) ? g : render(g, before + after) }
    graphs = factories.map { |_, f| build(f) }
    first = graphs.map { |g| g.is_a?(String) ? g : render(g, before) }
    GC.verify_compaction_references(expand_heap: true, toward: :empty)

    failures = []
    factories.each_with_index do |(name, f), i|
      next if graphs[i].is_a?(String)

      rest = render(graphs[i], after)
      got = rest.is_a?(String) || first[i].is_a?(String) ? [first[i], rest] : first[i] + rest
      next if got == reference[i]

      g = build(f)
      control = g.is_a?(String) ? g : render(g, before + after)
      next if control != reference[i] # (differs without compaction too)

      failures << "#{name}: #{[first[i], rest].grep(String).first || 'other samples after the compaction'}"
    end
    failures
  end

  it 'renders every factory the same when GC.compact runs between buffers' do
    r, w = IO.pipe
    pid = fork do
      r.close
      result = begin
        self.class.sweep.join("\n")
      rescue Exception => e # rubocop:disable Lint/RescueException
        "the sweep raised #{e.class}: #{e.message}"
      end
      w.write(result)
      w.close
      exit!(0)
    end
    w.close
    out = nil
    reader = Thread.new { out = r.read }
    deadline = MB::U.clock_now + 300
    status = nil
    until (status = Process.wait2(pid, Process::WNOHANG)&.last) || MB::U.clock_now > deadline
      sleep 0.05
    end
    if status.nil?
      Process.kill(:KILL, pid)
      Process.wait(pid)
      raise 'the compaction sweep child ran past 300 s'
    end
    reader.join(10)
    r.close

    expect(status).to be_success, "the sweep child ended with #{status.inspect} (a crash?)"
    expect(out).to eq('')
  end
end

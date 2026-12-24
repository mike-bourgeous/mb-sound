# "Memcheck light": every GraphNode type, every filter type, in small
# graphs with modulated inputs, MIDI events, stereo bundles, and feedback
# loops, run planned and unplanned (MB::Sound::Plan) at buffer sizes 1, 128,
# and 800.  In the normal suite it checks for exceptions and non-finite
# output; under Valgrind (every `rake memcheck:changed` run includes it, see
# MemcheckSelection::ALWAYS) it reaches C paths that the per-extension specs
# may not combine.
#
# FACTORIES builds one representative graph per entry from a context with
# modulated sources and short clips.  Filter entries are generated from the
# filters' own type lists (Filter::SVF::FILTER_TYPES, Cookbook::FILTER_TYPES,
# FourPole::MODES / DRIVE_MODES), so new types are swept automatically.
# Filters are plan ops (SVF, cookbook biquad, four-pole; 2026-10-10), so
# the planned variant covers their fused regions; an example checks every
# filter entry is fused.
#
# The guard records every GraphNode, multi-output, and Filter class
# constructed while building the factories, and requires every such class
# in lib/ to be built by some factory or listed in EXEMPT with a reason.
require_relative '../../../support/graph_sweep'

RSpec.describe('graph sweep (memcheck light)', :check_shared) do
  around(:each) do |example|
    old = MB::Sound::Plan.enabled
    example.run
  ensure
    MB::Sound::Plan.enabled = old
  end

  names = GraphSweep.factories.map(&:first)
  it 'has unique factory names' do
    expect(names.length).to eq(names.uniq.length)
  end

  GraphSweep.factories.each do |name, factory|
    it "runs #{name} planned and unplanned at every buffer size" do
      [true, false].each do |planned|
        GraphSweep::SIZES.each do |size, buffers|
          MB::Sound::Plan.enabled = planned
          MB::Sound.seed(1)
          graph = factory.call(GraphSweep::Context.new)
          MB::Sound::Plan.install(graph) if planned
          begin
            GraphSweep.run(graph, size, buffers)
          rescue => e
            raise e.class, "#{name} (#{planned ? 'planned' : 'unplanned'}, #{size}-sample buffers): #{e.message}", e.backtrace
          end
          next unless size == GraphSweep::NOTES_REFERENCE[0] && GraphSweep.notes?(graph)

          # The Notes reference path (see GraphSweep::NOTES_REFERENCE)
          MB::Sound::Kernels.with(notes_fast: :ruby) do
            MB::Sound.seed(1)
            graph = factory.call(GraphSweep::Context.new)
            MB::Sound::Plan.install(graph) if planned
            GraphSweep.run(graph, *GraphSweep::NOTES_REFERENCE)
          rescue => e
            raise e.class, "#{name} (#{planned ? 'planned' : 'unplanned'}, Notes reference path, #{GraphSweep::NOTES_REFERENCE[0]}-sample buffers): #{e.message}", e.backtrace
          end
        end
      end
    end
  end

  # Filters are plan ops (2026-10-10): the planned variant above runs them
  # fused.  This keeps it that way: every SVF, cookbook biquad, and
  # four-pole entry (outside feedback loops) has its filter node in a
  # region when planned.
  it 'fuses every filter entry in the planned variant' do
    MB::Sound::Plan.enabled = true
    filters = GraphSweep.factories.select { |name, _| name.start_with?('filter(:', 'lp4', 'diode') }
    expect(filters.length).to be > 40
    unfused = filters.reject { |name, factory|
      MB::Sound.seed(1)
      graph = factory.call(GraphSweep::Context.new)
      inst = MB::Sound::Plan.install(graph)
      members = inst ? inst.regions.flat_map(&:members) : []
      members.any? { |m| m.is_a?(MB::Sound::Filter::SampleWrapper) || m.is_a?(MB::Sound::GraphNode::FourPole) }
    }.map(&:first)
    expect(unfused).to eq([])
  end

  # One NaN or infinity in every input (nan-guard-1): each node must be
  # finite again soon after, planned and unplanned, and as loud as without
  # it (Finite).  A new node is covered as soon as a factory builds it on
  # the context's sources; the guard below checks that one does.
  describe 'one bad number' do
    GraphSweep.bad_factories.each do |name, factory|
      it "leaves #{name} finite and sounding" do
        next if GraphSweep.fed(GraphSweep.bad_graph(name, factory, 0.0)).empty? # (notes only: nothing to give one to)

        # (a knob following one says so)
        allow_any_instance_of(MB::Sound::GraphNode::Knob).to receive(:warn).with(/\AKnob :\w+ follows numbers that aren't finite/)
        [true, false].each do |planned|
          MB::Sound::Plan.enabled = planned
          peaks = [0.0, Float::NAN, Float::INFINITY].map do |value|
            graph = GraphSweep.bad_graph(name, factory, value)
            MB::Sound::Plan.install(graph) if planned
            GraphSweep.recover(graph)
          rescue => e
            raise e.class, "#{name} (#{planned ? 'planned' : 'unplanned'}, #{value}): #{e.message}", e.backtrace
          end
          loudest, last = peaks.shift
          where = "#{name} (#{planned ? 'planned' : 'unplanned'})"
          expect(peaks.map(&:first)).to all(be <= loudest * GraphSweep::BAD_RUN[:louder] + 1e-6), "#{where}: finite buffers reach #{peaks.map(&:first)} with a NaN and an infinity, #{loudest} without"
          expect(peaks.map(&:last)).to all(be >= last * GraphSweep::BAD_RUN[:quieter] - 1e-6), "#{where}: ends at #{peaks.map(&:last)} after a NaN and an infinity, #{last} without"
        end
      end
    end

    it 'leaves the Ruby mirrors finite too' do
      names = ['shapers', 'ease (CurveShaper)', 'smooth (B-spline', 'inertia (', 'derivative and integral', 'ping (Resonator)', 'Biquad', 'Butterworth', 'compress (rms',
               'bands LR2', 'feedback one-pole', 'feedback sine', 'multitap feedback', 'reverb parameter nodes', 'sync and softsync', 'phase_table']
      names.each do |prefix|
        name, factory = GraphSweep.factories.find { |n, _| n.start_with?(prefix) }
        expect(name).not_to be_nil, "no factory starts with #{prefix.inspect}"
        [Float::NAN, Float::INFINITY].each do |value|
          MB::Sound.kernels = :ruby
          GraphSweep.recover(GraphSweep.bad_graph(name, factory, value), buffers: 6, finite: 1)
        rescue => e
          raise e.class, "#{name} (Ruby kernels, #{value}): #{e.message}", e.backtrace
        ensure
          MB::Sound.kernels = :c
        end
      end
    end

    it 'reaches every node class that reads a signal, or says why not in NOT_FED' do
      reads = Set.new
      fed = Set.new
      GraphSweep.bad_factories.each do |name, factory|
        graph = GraphSweep.bad_graph(name, factory, Float::NAN)
        GraphSweep.nodes(graph).each { |n| reads << n.class if n.sources.values.flatten.any? { |s| s.respond_to?(:sample) } }
        GraphSweep.fed(graph).each { |n| fed << n.class }
      end
      missing = (reads - fed).map(&:name).compact.grep(/\AMB::Sound::/).sort
      expect(missing - GraphSweep::NOT_FED.keys).to eq([])
      expect(GraphSweep::NOT_FED.keys - missing).to eq([]) # NOT_FED lists classes a bad number does reach
    end
  end

  describe 'coverage guard' do
    def library_classes
      LibraryFiles.require_all
      g = MB::Sound::GraphNode
      ObjectSpace.each_object(Class).select { |c|
        c.name&.start_with?('MB::Sound::') && (c.include?(g) || c.include?(g::MultiOutput) || c <= MB::Sound::Filter)
      }.reject { |c| c.name.start_with?('MB::Sound::Plan') || c == MB::Sound::Filter }
    end

    it 'builds every GraphNode, multi-output, and Filter class, or lists it in EXEMPT' do
      built = Set.new
      # Ruby 4's opt_new skips the Class#new call event, so watch initialize
      tp = TracePoint.new(:call, :c_call) { |t| built << t.self.class if t.method_id == :initialize }
      tp.enable do
        GraphSweep.factories.each do |_name, factory|
          MB::Sound.seed(1)
          g = factory.call(GraphSweep::Context.new)
          GraphSweep.run(g, 64, 1)
        end
      end

      # An abstract base counts as built when a subclass is
      covered = ->(c) { built.any? { |b| b <= c } }
      missing = library_classes.reject { |c| covered.(c) || GraphSweep::EXEMPT.key?(c.name) }.map(&:name).sort
      expect(missing).to eq([])

      names = library_classes.map(&:name)
      expect(GraphSweep::EXEMPT.keys - names).to eq([]) # EXEMPT names classes that no longer exist
      stale = library_classes.select { |c| GraphSweep::EXEMPT.key?(c.name) && covered.(c) }.map(&:name)
      expect(stale).to eq([]) # EXEMPT lists classes the sweep builds
    end
  end
end

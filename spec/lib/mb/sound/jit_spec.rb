require 'open3'

# YJIT runs in subprocesses here (specs run without it).
RSpec.describe(MB::Sound::JIT, :aggregate_failures) do
  before { skip 'needs YJIT' unless defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enable) }

  def with_yjit(script)
    out, status = Open3.capture2e({ 'MB_SOUND_YJIT' => '1' }, RbConfig.ruby, '-I', File.expand_path('../../../../lib', __dir__), '-e', script)
    expect(status).to be_success, out
    out
  end

  # first-line-1: his evening of 2026-12-22, replayed four times, dropped out
  # each time at the first `track :lead, L.inst.acid` over a playing track.
  # Naming the locals of the sound's build block (Recipe.take_frame) reads
  # every frame on the stack, and YJIT dropped the code of every method there,
  # in one C call that keeps the GVL: 1580 blocks of code, 100 ms of CPU on
  # the Mac container.  Counted in blocks, since those don't depend on the
  # machine or its load; one takes about 0.05 ms on the Mac container and
  # 0.02 on the Linux desktop (28 ms for 1600).
  #
  # The limit: 300 blocks are about 6 ms on the desktop, half of what
  # `latency :low` has queued (10.7 ms).  With the marks this line drops 51,
  # its own path's, without them 887; in a console, which warms up more, 190
  # and 1900.
  it 'drops little compiled code at the first line that builds a sound from code' do
    out = with_yjit(<<~'RUBY')
      require 'mb/sound/dsl'
      warm_up
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, channels: 2)
      dropped = -> { RubyVM::YJIT.runtime_stats[:invalidate_ep_escape] }
      MB::Sound::Session.with_context(session: s) do
        track :lead, seq(C3, G3).n8.loop, MB::Sound::L.inst.jungle_keys
        bg :lead
        200.times { s.process_buffer }
        a = dropped.call
        track :lead, MB::Sound::L.inst.acid
        puts "dropped #{dropped.call - a} of #{RubyVM::YJIT.runtime_stats[:compiled_block_count]}"
      end
      s.close
    RUBY
    dropped, compiled = out[/dropped \d+ of \d+/].to_s.scan(/\d+/).map(&:to_i)
    expect(compiled).to be > 5000, out # (there was code to drop)
    expect(dropped).to be_between(1, 300), out
  end

  # (a Ruby that writes another iterator in Ruby: add it to .mark_iterators)
  it "marks each of Ruby's iterators written in Ruby, and the recorders, before their code is compiled" do
    out = with_yjit(<<~'RUBY')
      require 'mb/sound/dsl'
      warm_up
      fresh = Class.new {
        def synth = yield
        def plain = yield
      }
      MB::Sound::GraphNode::Recipe.record(fresh, [:synth, :plain])
      read = proc { MB::Sound::JIT.read_frames; true }
      dropped = -> { RubyVM::YJIT.runtime_stats[:invalidate_ep_escape] }
      read.call # (this script's own frames)
      found = { Array => [1], Integer => 1, Kernel => Object.new }.flat_map { |mod, on|
        mod.instance_methods(false).filter_map { |n|
          m = mod.instance_method(n)
          next unless m.source_location&.first.to_s.start_with?('<internal:') && m.arity == 0
          a = dropped.call; ran = false
          catch(:out) { on.public_send(n) { ran = true; read.call; throw :out } }
          [n, dropped.call - a] if ran
        }
      }
      found << [:downto, dropped.call.then { |a| 1.downto(1, &read); dropped.call - a }]
      found << [:loop, dropped.call.then { |a| loop { read.call; break }; dropped.call - a }]
      found << [:recorder, dropped.call.then { |a| fresh.new.synth(&read); fresh.new.plain(&read); dropped.call - a }]
      puts "found #{found.map { |n, d| "#{n}=#{d}" }.join(' ')}"
    RUBY
    found = out[/^found (.*)/, 1].to_s.split.to_h { |x| x.split('=') }.transform_values(&:to_i)
    expect(found.keys).to include('each', 'map', 'collect', 'select', 'filter', 'times', 'tap', 'then', 'downto', 'loop', 'recorder'), out
    # (a few blocks: this script's own frames)
    expect(found.select { |_, n| n > 10 }).to eq({}), out
  end
end

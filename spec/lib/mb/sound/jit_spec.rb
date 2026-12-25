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
  # The limit: 150 blocks are 7.5 ms on the slower of the two, less than
  # `latency :low` has queued (10.7 ms).  This line drops 51, its own path's;
  # 264 without Recipe.mark_recorders, 887 without JIT.mark_iterators too.  (A
  # console warms up more: 190 there, and 1900 without either.)
  it 'drops little compiled code at the first line that builds a sound from code, and none of an iterator' do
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

      # (what every such line passes through: a Ruby that writes another
      # iterator in Ruby shows here, for .mark_iterators)
      read = proc { MB::Sound::JIT.read_frames; true }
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
      puts "found #{found.map { |n, d| "#{n}=#{d}" }.join(' ')}"
    RUBY
    dropped, compiled = out[/dropped \d+ of \d+/].to_s.scan(/\d+/).map(&:to_i)
    expect(compiled).to be > 5000, out # (there was code to drop)
    expect(dropped).to be_between(1, 150), out

    found = out[/^found (.*)/, 1].to_s.split.to_h { |x| x.split('=') }.transform_values(&:to_i)
    expect(found.keys).to include('each', 'map', 'collect', 'select', 'filter', 'times'), out
    # (a few blocks: this script's own frames)
    expect(found.select { |_, n| n > 10 }).to eq({}), out
  end
end

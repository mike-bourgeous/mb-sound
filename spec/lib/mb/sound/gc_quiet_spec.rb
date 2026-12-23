require 'mb/sound/help'

RSpec.describe(MB::Sound::GCQuiet) do
  before { skip 'GC.config is not available' unless MB::Sound::GCQuiet::ENABLED }

  it 'holds off major collections inside the block (nested too) and restores the setting' do
    expect(GC.config[:rgengc_allow_full_mark]).to eq(true)
    MB::Sound::GCQuiet.during do
      expect(GC.config[:rgengc_allow_full_mark]).to eq(false)
      MB::Sound::GCQuiet.during { expect(MB::Sound::GCQuiet.active?).to eq(true) }
      expect(GC.config[:rgengc_allow_full_mark]).to eq(false)
    end
    expect(GC.config[:rgengc_allow_full_mark]).to eq(true)
    expect(MB::Sound::GCQuiet.active?).to eq(false)

    expect { MB::Sound::GCQuiet.during { raise 'oops' } }.to raise_error('oops')
    expect(GC.config[:rgengc_allow_full_mark]).to eq(true)
  end

  it 'leaves a setting someone else turned off alone' do
    GC.config(rgengc_allow_full_mark: false)
    MB::Sound::GCQuiet.during { }
    expect(GC.config[:rgengc_allow_full_mark]).to eq(false)
  ensure
    GC.config(rgengc_allow_full_mark: true)
  end

  # dropouts-real-1: Ruby finishes the collection under way, in one step,
  # before it changes the setting: a warm-up that began while a major
  # marked stopped the render thread for as long as the rest of it took.
  describe 'while a render thread writes and a collection is under way' do
    let(:allowed) { -> { GC.config[:rgengc_allow_full_mark] } }
    let(:mark) { -> { GC.start; GC.start(full_mark: true, immediate_mark: false, immediate_sweep: false); expect(GC.latest_gc_info(:state)).not_to eq(:none) } }

    before { stub_const('MB::Sound::GCQuiet::WRITING', 60.0) } # (a slow collection of a suite's heap isn't a stopped render thread)

    after do
      GC.start
      described_class.instance_variable_set(:@wrote, -Float::INFINITY)
      described_class.instance_variable_set(:@wanted, nil)
      GC.config(rgengc_allow_full_mark: true)
    end

    it 'switches once the collection has ended, never ending it early' do
      described_class.after_write
      mark.call
      described_class.during do
        expect([GC.latest_gc_info(:state) == :none, allowed.call, described_class.waiting?]).to eq([false, true, true])
        described_class.after_write
        expect(described_class.waiting?).to eq(true)
        GC.start # (it ends)
        described_class.after_write
        expect([allowed.call, described_class.waiting?]).to eq([false, false])

        GC.start(full_mark: false, immediate_mark: false, immediate_sweep: false)
        expect(GC.latest_gc_info(:state)).to eq(:sweeping)
      end
      expect([allowed.call, described_class.waiting?, described_class.active?]).to eq([false, true, false])
      GC.start(full_mark: false)
      described_class.after_write
      expect([allowed.call, described_class.waiting?]).to eq([true, false])
    end

    it 'forgets a switch that a block ending, or the next one starting, takes back' do
      described_class.after_write
      mark.call
      described_class.during { expect(described_class.waiting?).to eq(true) }
      expect([GC.latest_gc_info(:state) == :none, allowed.call, described_class.waiting?]).to eq([false, true, false])

      GC.start
      described_class.during { GC.start(full_mark: false, immediate_mark: false, immediate_sweep: false) }
      expect([allowed.call, described_class.waiting?]).to eq([false, true])
      described_class.during { expect([allowed.call, described_class.waiting?]).to eq([false, false]) }
      GC.start(full_mark: false)
      described_class.after_write
      expect(allowed.call).to eq(true)
    end

    it 'switches at once when nothing writes (renders, specs)' do
      mark.call
      described_class.during { expect([allowed.call, described_class.waiting?]).to eq([false, false]) }
      expect(allowed.call).to eq(true)
    end

    it 'is told of every write by a live Session, and when its render thread ends' do
      out = MB::Sound::NullOutput.new(channels: 1, sleep: :virtual, buffer_size: 256)
      s = MB::Sound::Session.new(output: out, realtime: true, channels: 1, transport: MB::Sound::Sequence::Transport.new)
      s.add(0.1.constant, name: :quiet)
      pump = Thread.new { loop { out.consume(0.02); sleep 0.01 } }
      expect(wait_until { described_class.instance_variable_get(:@wrote) > 0 }).to eq(true)
      described_class.instance_variable_set(:@wanted, false) # (as if a switch waited)
      GC.start(full_mark: false, immediate_mark: false, immediate_sweep: false)
      s.close
      expect([allowed.call, described_class.waiting?, described_class.instance_variable_get(:@wrote)]).to eq([false, false, -Float::INFINITY])
    ensure
      pump&.kill&.join
      s&.close
    end
  end

  it "runs a Session's scheduled blocks inside it" do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: false,
      transport: MB::Sound::Sequence::Transport.new(bpm: 120), raise_errors: true)
    seen = nil
    MB::Sound::Session.with_context(session: s) { MB::Sound.at_bar(1) { seen = GC.config[:rgengc_allow_full_mark] } }
    s.process_buffer
    expect(seen).to eq(false)
    expect(GC.config[:rgengc_allow_full_mark]).to eq(true)
  ensure
    s&.close
  end

  # (session-2, the maintainer's "Console switch": a whole live set)
  it 'holds majors off from `gc :quiet` to `gc :normal`, through blocks inside it, and says so' do
    expect { expect(MB::Sound.gc).to eq(:normal) }.to output(/gc normal/).to_stdout
    expect { MB::Sound.gc(:quiet) }.to output(/gc quiet for 0s.*memory grows about 1-2 MB\/s/).to_stdout
    expect(GC.config[:rgengc_allow_full_mark]).to eq(false)
    expect(MB::Sound::GCQuiet.hold).to eq(false) # (held already)
    MB::Sound::GCQuiet.during { }
    expect(GC.config[:rgengc_allow_full_mark]).to eq(false) # (a block ending doesn't end the hold)
    expect(MB::Sound::GCQuiet.held_for[0]).to be >= 0
    expect(MB::Sound::Help::Now.new(MB::Sound::Session.current).to_s).to include('gc quiet')
    expect { expect(MB::Sound.gc).to eq(:quiet) }.to output(/gc quiet/).to_stdout
    expect { MB::Sound.gc(:normal) }.to output(/gc normal/).to_stdout
    expect(GC.config[:rgengc_allow_full_mark]).to eq(true)
    expect(MB::Sound::GCQuiet.release).to eq(false)
    expect { MB::Sound.gc(:quite) }.to raise_error(ArgumentError, /did you mean :quiet/)
  ensure
    MB::Sound::GCQuiet.release
  end

  # (jit-gc-1: an arm of the GC study at `latency :low`, where console lines'
  # builds started majors)
  it 'holds majors off while each console line runs with `gc :lines`, set by MB_SOUND_GC too' do
    require 'pry'
    pry = Pry.new(output: StringIO.new, color: false, pager: false, target: binding)
    expect { expect(MB::Sound::WarmUpMethods.gc_from_env(env: { 'MB_SOUND_GC' => 'lines' })).to eq(:lines) }.to output(/gc lines/).to_stdout
    expect(MB::Sound::GCQuiet.lines?).to eq(true)
    expect(GC.config[:rgengc_allow_full_mark]).to eq(true) # (only while a line runs)
    pry.eval('$gc_lines_seen = GC.config[:rgengc_allow_full_mark]')
    expect($gc_lines_seen).to eq(false)
    expect(GC.config[:rgengc_allow_full_mark]).to eq(true)
    expect { expect(MB::Sound.gc).to eq(:lines) }.to output(/gc lines/).to_stdout

    expect { MB::Sound.gc(:normal) }.to output(/gc normal/).to_stdout
    pry.eval('$gc_lines_seen = GC.config[:rgengc_allow_full_mark]')
    expect($gc_lines_seen).to eq(true)
    expect(MB::Sound::WarmUpMethods.gc_from_env(env: {})).to eq(nil)
    expect { MB::Sound.gc(:line) }.to raise_error(ArgumentError, /did you mean :lines/)
  ensure
    $gc_lines_seen = nil
    MB::Sound::GCQuiet.lines!(false)
  end
end

# A MIDI clock flood (midi-clock-flood-1): an input port carried 12,000
# timing clocks a second (a MIDI loop outside mb-sound, saturating its
# path at 65 per 256-frame JACK cycle), and mb-sound handled each one in
# Ruby on the live input and logged each into the take: the armed
# track's monitor took 85% of its buffer time, and an 18-minute take was
# 364 MB, 11.4 million clock lines.  Nothing in mb-sound follows an
# external clock, so timing messages (clock, active sensing, MIDI time
# code; MIDI::Input.timing_message?) are dropped at the input: in the C
# readers (MIDI::Input, unless realtime: true), in MIDI::LiveSource for
# inputs without one, and by the Session's MIDI inputs for every source,
# so takes never hold them.
require_relative '../../../../support/midi_list_source'

RSpec.describe('a MIDI clock flood into an armed track', :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }

  CLOCK_FLOOD_SAMPLE_RATE = 48000
  CLOCK_FLOOD_BUFFER = 256

  # A MIDI::Input stand-in with JACK frame stamps, giving each read the
  # messages of one buffer, prepared before rendering (so its own cost
  # isn't measured): +clocks+ timing clocks a second, and a few notes.
  class ClockFloodInput
    attr_reader :sent

    def initialize(clocks:, buffers:, notes:)
      @reads = Array.new(buffers) { [] }
      if clocks > 0
        step = Rational(CLOCK_FLOOD_SAMPLE_RATE, clocks)
        f = 0r
        while f < buffers * CLOCK_FLOOD_BUFFER
          @reads[(f / CLOCK_FLOOD_BUFFER).floor] << [f.floor, "\xF8".b]
          f += step
        end
      end
      notes.each do |frame, bytes|
        list = @reads[frame / CLOCK_FLOOD_BUFFER]
        idx = list.index { |fr, _| fr > frame } || list.length
        list.insert(idx, [frame, bytes.pack('C*')])
      end
      @sent = @reads.sum(&:length)
      @next = 0
    end

    def read_raw
      @reads[@next].tap { @next += 1 } || []
    end

    def frame_times? = true
    def frame_rate = CLOCK_FLOOD_SAMPLE_RATE.to_f
    def port = 'fake kronos'
    def close; end
    def closed? = false
  end

  # Notes played into the input: [frame, bytes]
  CLOCK_FLOOD_NOTES = [[24000, [0x90, 60, 100]], [30000, [0x80, 60, 64]], [60100, [0x90, 64, 90]], [96000, [0x80, 64, 0]]].freeze

  # Arms :pad on input 'kronos' fed by a ClockFloodInput, records a take, and
  # renders +buffers+ buffers.  Returns the take, the mix, the
  # ClockFloodInput, the seconds per buffer, and the objects allocated per
  # buffer (both over the rendering only).
  def play(clocks, buffers: 500)
    MB::Sound.seed(5)
    out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
    s = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 2,
                               buffer_size: CLOCK_FLOOD_BUFFER, realtime: false, raise_errors: true)
    fake = ClockFloodInput.new(clocks: clocks, buffers: buffers + 10, notes: CLOCK_FLOOD_NOTES)
    b = MB::Sound::Take.console_binding
    take = MB::Sound::Take.new(session: s)
    mix = []
    t = nil
    allocated = nil
    MB::Sound::Session.with_context(session: s) do
      take.line('track(:pad) { |c| synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.005, 0.1, 0.6, 0.05) * 0.1 } }', b)
      s.midi_in('kronos').input = MB::Sound::MIDI::Stream.new(MB::Sound::MIDI::LiveSource.new(fake))
      take.line("arm :pad, input: 'kronos'", b)
      10.times { s.process_buffer } # (warm: the monitor's first buffers)
      GC.start
      a0 = GC.stat(:total_allocated_objects)
      t0 = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID)
      buffers.times { mix << s.process_buffer.map(&:dup) }
      t = (Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID) - t0) / buffers
      allocated = (GC.stat(:total_allocated_objects) - a0).fdiv(buffers)
    end
    [take, mix.transpose.map { |c| SpecBuffers.join(c) }, fake, t, allocated]
  ensure
    MB::Sound::Session.with_context(session: s) { MB::Sound.disarm(:pad) } if s
    s&.close
  end

  it 'costs the render nothing per clock, logs no clock into the take, and plays the notes exactly' do
    clean_take, clean_mix, = play(0)
    flood_take = flood_mix = fake = nil
    # (once, naming the port and the rate: the loop is worth fixing)
    expect { flood_take, flood_mix, fake, = play(30_000) }.to output(
      /\AMIDI input fake kronos is receiving 3\d{4} messages a second, 100% of them clock or other timing messages \(dropped\): a MIDI loop\?.*\n\z/
    ).to_stderr
    expect(fake.sent).to be > 30_000 * 2

    # The notes play the same, sample for sample
    expect(clean_mix[0].abs.max).to be > 0.01
    expect((flood_mix[0] - clean_mix[0]).abs.max).to eq(0)

    # The take holds the notes alone; its size doesn't depend on the clock
    expect(flood_take.midi['kronos'].map { |_, _, bytes| bytes }).to eq(CLOCK_FLOOD_NOTES.map(&:last))
    a = tmp_path('clean_take.rb')
    f = tmp_path('flood_take.rb')
    expect { clean_take.save(a); flood_take.save(f) }.to output(/Saved the take/).to_stdout
    expect(File.size(f)).to eq(File.size(a))

    # No Ruby work per clock (before the fix, 30,000 clocks a second took
    # 6.46 ms per 256-frame buffer against 0.40 ms without them, on the
    # reference machine: more than the buffer's 5.33 ms)
    times = { clean: [], flood: [] }
    allocs = { clean: [], flood: [] }
    expect {
      3.times do
        %i[clean flood].each do |k|
          _, _, _, t, al = play(k == :clean ? 0 : 30_000, buffers: 400)
          times[k] << t
          allocs[k] << al
        end
      end
    }.to output(/a MIDI loop/).to_stderr
    expect(allocs[:flood].min - allocs[:clean].min).to be < 5, "objects per buffer: #{allocs}"
    ratio = times[:flood].min / times[:clean].min
    expect(ratio).to be < 1.25, "render time per buffer: flood #{(times[:flood].min * 1e3).round(3)} ms, clean #{(times[:clean].min * 1e3).round(3)} ms"
  end

  it 'replays a take saved with clock in it as it played, skipping the clock' do
    rows = [[0, 1r, [0x90, 60, 100]], [0, 2r, [0x80, 60, 64]]]
    flooded = rows.flat_map { |e, pos, bytes| [*Array.new(65) { [e, pos - 1/8r, [0xF8]] }, [e, pos, bytes]] } + Array.new(65) { [0, 5/2r, [0xF8]] }
    renders = [rows, flooded].map { |midi|
      history = nil
      r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 3r) { |rp| rp.midi midi }
      allow(MB::Sound::Session).to receive(:new).and_wrap_original { |m, *a, **k|
        m.call(*a, **k).tap { |s| history = -> { [s.midi_in.history(0r, 3r).map { |pos, e| [pos, e.bytes.bytes] }, s.midi_log.length] } }
      }
      r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0)
      history.call
    }
    expect(renders[1]).to eq(renders[0])
    expect(renders[0][0]).to eq(rows.map { |_, pos, bytes| [pos, bytes] })
  end

  it 'keeps clock out of the Session from any source (a stream wired or attached, not only live input)' do
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    s = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                               buffer_size: 800, realtime: false, raise_errors: true)
    events = [ev.parse([0x90, 60, 100], time: 0.1r), *Array.new(20) { |i| ev.parse([0xF8], time: Rational(i, 48)) },
              ev.parse([0xFE], time: 0.2r), ev.parse([0xF1, 0x21], time: 0.2r), ev.parse([0xFA], time: 0.3r), ev.parse([0x80, 60, 0], time: 0.4r)]
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events, realtime: true))
    40.times { s.process_buffer }
    expect(s.midi_log.map(&:last)).to eq([[0x90, 60, 100], [0xFA], [0x80, 60, 0]])
  ensure
    s&.close
  end
end

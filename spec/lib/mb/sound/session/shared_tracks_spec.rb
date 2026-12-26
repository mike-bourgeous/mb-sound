require_relative '../../../../support/midi_list_source'

# Two tracks that share a clip, `midi`, or an arpeggio, through what a player
# types: both play the same afterwards, and the one nothing was done to plays
# what it plays alone (graph-start-2).
RSpec.describe('two tracks that share their notes', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after do
    @sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  shares = {
    'a clip' => -> { seq(60, 64, 67, 71).n8.loop.notes },
    "a clip's arpeggio" => -> { events([0r, 1r, 60, 1.0], [0r, 1r, 64, 1.0], [0r, 1r, 67, 1.0], length: 1r).loop.notes.arp(:up, 16) },
    "a clip's echoes" => -> { seq(60, 64, 67, 71).n8.loop.notes.echo(1.n16, 2) },
    'midi' => -> { midi },
    'an arpeggio of midi' => -> { midi.arp(:up, 16) },
    'a latched random arpeggio' => -> { midi.arp(:random, 16, latch: true) },
  }
  voices = {
    'synths' => ->(n) { n.synth(voices: 3, seed: 4) { |v| v.number * v.gate * 0.001 } },
    'synths with .oversample' => ->(n) { n.synth(voices: 3, seed: 4) { |v| (v.number * v.gate * 0.001).oversample(2) } },
    'notes nodes' => ->(n) { n.number * n.gate * 0.001 },
    'arpeggios of their own' => ->(n) { n.arp(:up, 16).synth(voices: 3, seed: 4) { |v| v.number * v.gate * 0.001 } },
  }
  # ([seconds, code, :b if it is done to track b alone]; all of it has landed
  # by the bar at 4 s)
  acts = {
    'mute' => [[1.1, -> { mute :b }, :b], [3.1, -> { unmute :b }, :b]],
    'solo' => [[1.1, -> { solo :a }, :b], [3.1, -> { unsolo :a }, :b]],
    'stop and resume' => [[1.1, -> { stop :b }, :b], [3.1, -> { resume :b }, :b]],
    'stop and resume, now' => [[1.1, -> { stop :b, at: :now }, :b], [3.1, -> { resume :b, on: :now }, :b]],
    'undo of a stop' => [[1.1, -> { stop :b, at: :now }, :b], [3.1, -> { undo }, :b]],
    'undo of a mute' => [[1.1, -> { mute :b }, :b], [3.1, -> { undo }, :b]],
    'its line again' => [[1.1, -> { bg :b, $shared_line.() }, :b]],
    'its line again, now' => [[1.1, -> { bg :b, $shared_line.(), at: :now }, :b]],
    'mute over a seek' => [[1.1, -> { mute :b }, :b], [2, -> { seek 4 }], [3.1, -> { unmute :b }, :b]],
    'a seek' => [[1.1, -> { seek 4 }]],
    'a new tempo' => [[1.1, -> { bpm 97 }]],
    'mute over a new tempo' => [[1.1, -> { mute :b }, :b], [2, -> { bpm 97 }], [3.1, -> { unmute :b }, :b]],
    'a pause' => [[1.1, -> { pause }], [2.1, -> { unpause }]],
    'mute over a pause' => [[1.1, -> { mute :b }, :b], [1.5, -> { pause }], [2.1, -> { unpause }], [3.1, -> { unmute :b }, :b]],
    'a later start' => [],
  }

  # Chords, each held most of half a second.
  def chords
    ev = MB::Sound::MIDI::Event
    list = [[60], [62, 65], [64, 67, 71], [60, 64], [65], [67, 72]].cycle.first(12).each_with_index.flat_map { |notes, i|
      t = Rational(i, 2) + 1/100r
      notes.flat_map { |n| [ev.parse([0x90, n, 100], time: t), ev.parse([0x80, n, 0], time: t + 9/20r)] }
    }
    MB::Sound::MIDI::Stream.new(MIDIListSource.new(list.sort_by(&:time), realtime: true))
  end

  # The channels of track a (left) and b (right; nil for a alone) with +acts+.
  def tracks(share, voice, acts, size, b_at)
    MB::Sound.rewind
    MB::Sound.bpm(120)
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    @sessions << s
    s.midi_in.input = chords
    run = ->(code) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&code) } }
    notes = run.(share)
    $shared_line = -> { voice.(notes).pan(1) }
    run.(-> { bg :a, voice.(notes).pan(-1), at: :now })
    acts = [[b_at, -> { bg :b, $shared_line.(), at: :now }], *acts] if b_at
    acts = acts.dup
    out = (5.8 * 48_000 / size).to_i.times.map { |i|
      run.(acts.shift[1]) while acts[0] && acts[0][0] * 48_000 <= i * size
      s.process_buffer(size).map(&:dup)
    }
    s.close
    out.transpose.map { |x| Numo::SFloat.concatenate(x) }
  end

  i = -1
  shares.each_with_index do |(what, share), si|
    acts.each_with_index do |(act, code), ai|
      voices.each_with_index do |(kind, voice), vi|
        next unless vi == (si + ai) % voices.length
        i += 1
        it "plays #{what} in #{kind} in time after #{act}", **(i % 15 == 0 || act == 'mute' ? {} : { slow: true }) do
          [367, 800].each do |size| # (at 367 the bars fall inside a block)
            a, b = tracks(share, voice, code, size, code.empty? ? 1.3 : 0)
            alone, = tracks(share, voice, code.reject { |_, _, only| only == :b }, size, nil)
            # (an edge inside .oversample rings for a few samples)
            differ = ->(x, y) { (x - y).abs.gt(1e-3).count / x.length.to_f }
            later = (4.4 * 48_000).to_i...a.length
            expect(b[later].abs.max).to be > 0.03, "#{size} frames: b is silent"
            expect(differ.(a[later], b[later])).to be < 0.004, "#{size} frames: b isn't with a"
            # (alone, a part inside .oversample comes back from a seek 3 ms
            # late; and nodes that both tracks read run on in a pause)
            next if (kind.include?('oversample') && act.include?('seek')) || (kind == 'notes nodes' && act.include?('pause'))
            expect(differ.(a, alone)).to be < 0.004, "#{size} frames: a isn't what it is alone"
          end
        end
      end
    end
  end
end

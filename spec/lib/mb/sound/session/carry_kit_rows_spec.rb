require_relative '../../../../support/midi_list_source'

# A drum kit that keys can play has a source for every drum (those its grid
# has no row for wait on silent ones).  Where the grid had one row, a rebuild
# gave every one of them that row's clip (Session::Carry.plan), so each hit
# played the whole kit, 14 dB louder, until the track was built anew without
# its keys (kit-rows-1).
RSpec.describe('Rebuilds of a drum kit that keys play', :aggregate_failures) do
  after { MB::Sound.rewind }

  kick = "grid(16, kick: 'X...X...').loop"
  two = "grid(16, kick: 'X...X...', hat: '..X...X.').loop"
  fx = 'fx :d, ->(s) { s * 1 }, on: :now'
  arm = 'arm :d'
  # (on the kick's own hits)
  wire = 'wire :d, seq(C2.n4, R.n4).loop.stream, on: :now'
  tr808 = 'track(:d) { |k| tr808(k) }'

  # The peak of each half second (one hit each) of the console lines +steps+
  # ({ seconds => lines }).
  def peaks(steps, seconds: 4)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: 800, channels: 1,
                               output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
    b = MB::Sound::Take.console_binding
    steps = steps.transform_keys { |t| (t * 60).to_i }
    blocks = Array.new(seconds * 60) { |i|
      MB::Sound::Session.with_context(session: s) { Array(steps[i]).each { |code| b.eval(code) } }
      s.process_buffer(800)[0].abs.max
    }
    blocks.each_slice(30).map(&:max)
  ensure
    s&.close
  end

  # Expects three rebuilds by +line+ to leave every hit at most 3 dB louder
  # than the loudest one without them.
  def expect_as_loud(lines, line)
    limit = peaks({ 0 => lines }).max * 3.db
    after = peaks({ 0 => lines, 1.5 => line, 2.5 => line, 3.0 => line })
    expect(after.max).to be_between(limit / 4, limit), "#{lines.join('; ')}: #{after.map { |x| x.round(2) }}, limit #{limit.round(2)}"
  end

  {
    'armed' => [arm, fx], 'wired' => [wire, fx],
    'its line typed again' => [arm, 'track(:d, on: :now) { |k| tr808(k) * 1.0 }'],
  }.each do |what, (keys, line)|
    it "play one drum where the grid has one: tr808, #{what}" do
      expect_as_loud([tr808, "bg :d, #{kick}, on: :now", keys], line)
    end
  end

  # (every kit of the library that makes its sound from the grid's rows)
  kits = MB::Sound::Library.index.entries(kind: :kit).reject { |e| e.family == :installed }.map { |e| "L.kit.#{e.name}.(k)" } +
    %w[dnb_drums funk_kit clack_kit].map { |n| "L.inst.#{n}.(k)" } +
    ['kit(k) { borrow :fit909_kick; tr909 except: :kick }', 'tr808(k) * 0.5 + tr909(k) * 0.5', 'tr808(k.swing(0.6))']
  SlowTier.slow_tier(kits.sort_by { |k| k.include?('modeled') || k.include?('tr909(k)') ? 0 : 1 }, keep: 2).each do |code|
    [arm, wire].each do |keys|
      it "play one drum where the grid has one: #{code}, #{keys[/\w+/]}" do
        expect_as_loud(["track(:d) { |k| #{code} }", "bg :d, #{kick}, on: :now", keys], fx)
      end
    end
  end

  it 'play one drum after an undo, a redo, and a clip that stopped and came back' do
    lines = [tr808, "bg :d, #{kick}, on: :now", arm]
    limit = peaks({ 0 => lines }).max * 3.db
    expect(peaks({ 0 => lines, 1.0 => fx, 2.0 => 'undo on: :now', 3.0 => 'redo! on: :now' }).max).to be <= limit
    after = nil
    expect { after = peaks({ 0 => lines, 1.0 => 'stop :d', 2.0 => fx, 3.0 => "bg :d, #{kick}, on: :now" }) }.to output(/its keys still play it/).to_stderr
    expect([after.max, after.last]).to all(be_between(limit / 4, limit))
  end

  # (without keys as well: the hat's voice, new in the line, took the kick's row)
  it 'gives a drum that the new line adds its own row, armed or not' do
    add = 'track(:d, on: :now) { |k| tr808(k) }'
    all, got = [], []
    expect {
      [nil, arm].each { |keys|
        play = ["bg :d, #{two}, on: :now", *keys]
        all << peaks({ 0 => [tr808, *play] }).last(3)
        got << peaks({ 0 => ['track(:d) { |k| tr808(k, only: [:kick]) }', *play], 1.5 => add }).last(3)
      }
    }.to output(/plays nothing on this TR-808 kit/).to_stderr
    got.flatten.zip(all.flatten) { |a, b| expect(a).to be_within(0.03).of(b) }
  end
end

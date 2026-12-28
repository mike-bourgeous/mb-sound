# A jump of the timeline never plays a one-shot over its own ringing self
# (Session#jump_unread?; repeats-1).  What rings follows the timeline, so back
# before its clip it plays the clip again; a section launched there took the clip
# for one that is over, from where it was before the jump, and played it too: the
# part twice at once, 6 dB up.
RSpec.describe(MB::Sound::Arrangement, :aggregate_failures) do
  let(:b) { MB::Sound::Take.console_binding }

  # What a jump prints under a one-shot that rings, for its plan's sake (it did
  # before one-shots played again, too)
  jump_notes = /\A(Plan: .* was read from outside it .*\n|Source \d+ gave .* more data than requested: .*\n)*\z/

  # Runs +lines+, and +typed+ (bars from 0 => a line), in buffers of +size+ for
  # +bars+ bars of 1 s.  Returns [the samples, [bars rendered, timeline position]
  # after each buffer].
  define_method(:perform) do |lines, bars, typed = {}, size: 800|
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: size,
                               transport: MB::Sound::Sequence::Transport.new(bpm: 240), realtime: false, raise_errors: true)
    s.exact_lanes = true
    s.advance_idle = true
    steps = { 0 => lines, **typed.transform_values { |l| [l] } }
    out = []
    places = []
    done = 0
    expect {
      while done < bars * 48_000
        steps.keys.select { |t| (t * 48_000).round <= done }.each { |t|
          expect { steps.delete(t).each { |c| MB::Sound::Session.with_context(session: s) { b.eval(c) } } }.to output(/.*/).to_stdout
        }
        # (typed between buffers, on its own frame)
        n = [size, (bars * 48_000).round - done, *steps.keys.map { |t| (t * 48_000).round - done }].select { |x| x > 0 }.min
        out << s.process_buffer(n)[0].dup
        done += n
        places << [done / 48_000.0, s.transport.position.to_f]
      end
    }.to output(jump_notes).to_stderr
    [Numo::DFloat.cast(SpecBuffers.join(out)), places]
  ensure
    s&.close
  end

  # The highest RMS of 125 ms of +out+, in dB.
  def loudest(out)
    10 * Math.log10((0...out.length / 1500 - 3).map { |i| (out[(i * 1500)...(i * 1500 + 6000)]**2).mean }.max)
  end

  flow = ['scene :a, x: $c', 'scene :b, x: $c', 'flow { repeat(12) { a 1; b 1 } }']
  # (what each does typed in the fourth bar; the ones near a bar line land just
  # before the next section's own launch)
  jumps = ['go :a', 'go :b', 'seek 1', 'seek 2.5', 'seek 2.97', 'seek 3', 'seek 3, on: :bar', 'seek 6.99', 'rewind', 'undo', 'goto :b', 'skip', 'skip on: :beat']
  places = [0.6, 0.02, 0.97, *[0.1, 0.2, 0.3, 0.4, 0.5, 0.7, 0.8, 0.9, 0.995]]

  # Yields each command at each of +at+ (bars into the fourth one): what it is
  # and the lines to type.
  define_method(:each_jump) do |at, &block|
    jumps.each do |cmd|
      at.each do |f|
        block.call("#{cmd} at bar #{4 + f}", cmd == 'undo' ? { 3 + f => 'seek 1', 3.3 + f => 'undo(on: :now)' } : { 3 + f => cmd })
      end
    end
  end

  it "doesn't play an organ twice after a go back in a flow, its release still sounding" do
    head = ['track :x, L.inst.house_organ', '$c = seq(C3, E3, G3, C4).n8', *flow]
    [800, *slow_tier([256])].each do |size|
      plain, = perform(head, 6, size: size)
      out, = perform(head, 6, { 2.6 => 'go :a' }, size: size)
      expect(loudest(out)).to be < loudest(plain) + 1, "#{size} frames"
      # (and it plays: what rings plays it, or the next section)
      expect(loudest(out[4 * 48_000..])).to be > loudest(plain) - 1, "#{size} frames"
    end
  end

  # (a patch that adds the note number of each open gate, over a release of 4 s far
  # below it: two copies of one note show as twice its number)
  it 'never has two players sound the clip, and plays every pass once the jump has settled', render_budget: { seconds: 1700, reason: 'thirteen jumps at twelve places, 9 s each' } do
    gates = 'track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate + v.env(0.001, 0.1, 0.5, 4).no_velocity * 1e-3 } }'
    head = [gates, '$c = seq(C3).n16', *flow]
    note = MB::Sound::C3.number
    i = 0
    each_jump(slow_tier(places, keep: 2)) do |about, typed|
      out, timeline = perform(head, 9, typed, size: [800, 256, 367][(i += 1) % 3])
      expect(out.max).to be < note + 1, about
      # Settled: past the last launch before the jump (which a tail, or the
      # player waiting for it, plays again), as far as the timeline goes back
      settled = timeline.find { |t, pos| t > typed.keys.last + 0.1 && pos > typed.keys[0].ceil }&.first
      next unless settled && settled < 7
      on = out[(settled * 48_000).ceil..] > 1
      starts = (1...on.length / 48).select { |k| on[k * 48] == 1 && on[k * 48 - 48] == 0 }
      gaps = [0, *starts, on.length / 48].each_cons(2).map { |x, y| y - x }
      expect(gaps.max).to be <= 1003, "#{about}: settled at #{settled.round(2)}, then hits at #{starts} ms"
    end
  end

  # (a strike is over 13 ms in, but for its release: no jump lands on one)
  { 'a dry synth' => 'c.synth(voices: 4) { |v| v.hz.sine * v.env(0.001, 0.012, 0.02, 4).no_velocity }',
    'an echo' => 'c.synth(voices: 4) { |v| v.hz.sine * v.env(0.001, 0.012, 0.02, 4).no_velocity }.delay(3.n16, feedback: 0.6, wet: 0.05)' }.each do |what, sound|
    it "is never more than 1 dB over a plain strike: #{what}", render_budget: { seconds: 1700, reason: 'thirteen jumps at up to twelve places, 7 s each' } do
      head = ["track(:x) { |c| #{sound} }", '$c = seq(C6).n16', *flow]
      strike = perform([head[0], 'bg :x, seq(C6).n16, on: :now'], 1)[0].abs.max
      each_jump(slow_tier(places)) do |about, typed|
        out, = perform(head, 7, typed)
        expect(20 * Math.log10(out.abs.max / strike)).to be < 1, about
      end
    end
  end
end

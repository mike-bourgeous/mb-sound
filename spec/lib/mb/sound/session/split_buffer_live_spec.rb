# frozen_string_literal: true

# The render thread mixes into buffers it uses again for every span.  Where a
# tempo cell or a change ended in the middle of a buffer, the second half was
# written over the first: 5 ms lost and the next 5 ms played twice, about four
# times a second in an `accel` at 512 frames.  Offline sessions copy, so no
# render had it (the maintainer's ears, 2026-12-27: "every tempo step makes a
# glitch in the audio").
RSpec.describe('Buffers cut in two on the render thread', :aggregate_failures) do
  after { MB::Sound.rewind }

  # What the output gets from the console lines +steps+ ({ buffer => lines }),
  # as the render thread plays it (+live+) or as a render does.
  def output(steps, frames, live:, channels: 2, seconds: 1.2)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: channels, buffer_size: frames)
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: frames, channels: 2, output: out,
                               transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    b = MB::Sound::Take.console_binding
    s.instance_variable_set(:@thread, Thread.current) if live
    (seconds * 48000 / frames).ceil.times { |i|
      MB::Sound::Session.with_context(session: s) { Array(steps[i]).each { |code| b.eval(code) } }
      s.process_buffer(frames)
    }
    out.captured.map { |c| Numo::SFloat.cast(c) }
  ensure
    s&.instance_variable_set(:@thread, nil)
    s&.close
  end

  tone = 'bg :x, 220.hz.sine.at(0.3), on: :now'
  accel = 'accel 170, over: 2'
  {
    'plain' => [tone, accel],
    'a master chain' => ['master { |m| m.softclip(0.2, 0.5) }', tone, accel],
    'a master gain after the chain' => ['master_gain 0.5, post: true', tone, accel],
    'a bus' => ['bus(:room) { |s| s * 0.5 }', tone, 'feed :x, :room, 0.5', accel],
    'a seek' => [tone, 'at_bar(1.25) { seek 3 }'],
  }.each do |name, lines|
    it "plays every sample once: #{name}" do
      [256, 512, 1024].each do |frames|
        want, got = [false, true].map { |live| output({ 0 => lines }, frames, live: live) }
        off = want.zip(got).map { |w, g| (w - g).abs.max }.max
        expect(want[0].abs.max).to be > 0.05
        expect(off).to eq(0), "#{frames} frames: #{off} off"
      end
    end
  end

  it 'plays every sample once in the phones too' do
    lines = [tone, 'track :y, seq(A3).n1.loop, L.inst.house_organ', 'cue :y, on: :now', accel]
    want, got = [false, true].map { |live| output({ 0 => lines }, 512, live: live, channels: 4) }
    expect(want.map { |c| c.abs.max }).to all(be > 0.001)
    expect(want.zip(got).map { |w, g| (w - g).abs.max }).to all(eq(0))
  end
end

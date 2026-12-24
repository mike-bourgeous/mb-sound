# A line typed again whose voices hold something else (an oscillator or a
# filter more or less) goes on without a click (m7-handover-1): what is new
# starts as new, and the voices hand over inside the new synth
# (Synth#hand_over), so an echo or a hall after them goes on uncut.
RSpec.describe('Session::Carry of voices that changed', :aggregate_failures) do
  after { MB::Sound.rewind }

  # One held C3, struck at 0 and every 2 s.
  HELD_C3 = MB::Sound.seq(MB::Sound::C3).n1.loop

  VOICES = {
    sine: ->(v) { v.hz.sine },
    two: ->(v) { v.hz.sine + v.hz.transpose(7).sine },
    filtered: ->(v) { v.hz.sine.lp4(900) },
    enveloped: ->(v) { v.hz.sine + v.hz.transpose(7).sine * v.env(0.01, 0.1, 0.5, 0.2) }
  }.freeze

  AFTER = {
    nothing: ->(x) { x },
    delay: ->(x) { x.delay(0.11, feedback: 0.6, dry: 0.6, wet: 0.7) },
    hall: ->(x) { x.reverb(:hall, mix: 0.7) }
  }.freeze

  def patch(voice, after)
    ->(c) { AFTER[after].(c.synth(voices: 4, seed: 1) { |v| VOICES[voice].(v) * v.amp_env(0.005, 0, 1, 0.1) }.at(0.25)) }
  end

  # Plays patch +from+, then +to+ half a second in, at once.  Returns the mix from 0.1 s
  # before it to 0.1 s after (nil +to+: not typed), and the Session's carry.
  def landing(from, to, clip: HELD_C3)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 256)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 256, master_gain: 1)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.track(:a, q: :now, &from)
      MB::Sound.bg(:a, clip, on: :now)
    }
    s.process_buffer while s.frame < 24_000
    at = s.frame
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:a, q: :now, &to) } if to
    s.process_buffer while s.frame < at + 4800
    [Numo::DFloat.cast(out.captured[0])[(at - 4800)...(at + 4800)], s.last_carry]
  ensure
    s&.close
  end

  # The sharpest bend (the second difference: a click is one) of +x+ in +range+.
  def bend(x, range)
    y = x[range]
    (y[2..] - y[1...-1] * 2 + y[0...-2]).abs.max
  end

  # (these sines bend by at most 0.0002 a sample, a 5 ms fade's ends by up to
  # 1/240 of what fades; the clicks were 0.01 and up)
  VOICES.keys.permutation(2).select { |pair| pair.include?(:sine) }.each do |from, to|
    it "doesn't click from #{from} to #{to}" do
      AFTER.each_key do |fx|
        x, carry = landing(patch(from, fx), patch(to, fx))
        expect(carry).to be_voices_alone, "#{fx}: #{carry}"
        expect(bend(x, 0...4700)).to be < 0.0002
        expect(bend(x, 4700..)).to be < 0.001, "#{fx}: #{bend(x, 4700..)}"
      end
    end
  end

  describe 'unison copies' do
    def copies(n, nested: false)
      inner = ->(p) { p.unison(n, detune: 20.cents, spread: 0.8, layout: :even, seed: 3) { |q| q.sine } }
      ->(c) {
        c.synth(voices: 4, seed: 1) { |v| (nested ? v.hz.unison(3, detune: 7.cents, layout: :even) { |p| inner.(p).mono } : inner.(v.hz)) * v.amp_env(0.005, 0, 1, 0.1) }
          .at(0.25).delay(0.11, feedback: 0.6, dry: 0.6, wet: 0.7)
      }
    end

    it "doesn't click from 7 to 9 and back, in a unison of unisons too" do
      [[7, 9, false], [9, 7, false], [1, 5, false], [7, 9, true]].each do |from, to, nested|
        x, carry = landing(copies(from, nested: nested), copies(to, nested: nested))
        expect(carry).to be_voices_alone, "#{from} to #{to}: #{carry}"
        expect(bend(x, 4700..)).to be < 0.001, "#{from} to #{to}: #{bend(x, 4700..)}"
      end
    end

    it 'goes on in the nearest new place, each copy once' do
      mixer = ->(n) { MB::Sound::C3.unison(n, detune: 20.cents, layout: :even).sine.mono.graph.grep(MB::Sound::GraphNode::ChannelMixer::Unison).first }
      up = mixer.(9).carry_names(mixer.(7)).transform_keys(&:to_s).transform_values(&:to_s)
      a = mixer.(7).offsets
      b = mixer.(9).offsets
      at = ->(name) { name[/\d+/].to_i - 1 }
      expect(up.values.uniq.length).to eq(7)
      expect(up.map { |n, o| (b[at.(n)] - a[at.(o)]).abs }.max).to be < 0.02
      expect(mixer.(7).carry_names(mixer.(9)).values.uniq.length).to eq(7)
      expect(mixer.(7).carry_names(mixer.(7))).to be_nil
    end
  end

  # (the landing moves a delay's line, so nothing that holds one can fade out
  # beside its successor: m7-handover-1's review)
  describe 'where something can\'t crossfade' do
    env = ->(v) { v.amp_env(0.005, 0, 1, 0.1) }

    it 'leaves a synth that nobody changed alone, beside one that changed' do
      line = ->(more) {
        ->(c) {
          c.synth(voices: 2, seed: 1) { |v| (v.hz.sine * env.(v)).delay(0.11, dry: 0, wet: 1) }.at(0.25) +
            c.synth(voices: 2, seed: 2) { |v| (more ? v.hz.sine + v.hz.transpose(7).sine : v.hz.sine) * env.(v) }.at(0.1)
        }
      }
      x, carry = landing(line.(false), line.(true))
      expect(carry.handing.length).to eq(1)
      expect(bend(x, 4700..)).to be < 0.001
    end

    it "cuts voices with a delay of their own, whose echoes go on" do
      line = ->(more) { ->(c) { c.synth(voices: 2, seed: 1) { |v| ((more ? v.hz.sine + v.hz.transpose(7).sine : v.hz.sine) * env.(v)).delay(0.11, dry: 0, wet: 1) }.at(0.25) } }
      plain, = landing(line.(false), nil)
      x, carry = landing(line.(false), line.(true))
      expect(carry).to be_full
      # (only the echoes sound: what was added comes 0.11 s later)
      expect((x - plain).abs.max).to be < 1e-5
    end

    it 'crossfades the whole graphs where the number of channels changes' do
      line = ->(more) { ->(c) { c.synth(voices: 2, seed: 1) { |v| x = (more ? v.hz.sine + v.hz.transpose(7).sine : v.hz.sine) * env.(v); more ? x.pan(0.3) : x }.at(0.25) } }
      x, carry = landing(line.(false), line.(true))
      expect(carry).not_to be_voices_alone
      expect(bend(x, 4700..)).to be < 0.001
    end

    it 'keeps to one reader of the old synth with fewer voices and an effect added in one line' do
      line = ->(n, fx) { ->(c) { x = c.synth(voices: n, seed: 1) { |v| v.hz.sine * env.(v) }.at(0.1); fx ? x.lp4(3000) : x } }
      chord = MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3, MB::Sound::B3]).n1.loop
      x, = landing(line.(8, false), line.(2, true), clip: chord)
      expect(bend(x, 4700..)).to be < 0.002 # (0.2 with two)
    end

    it 'crosses from complex voices to real ones, and back' do
      line = ->(k) { ->(c) { c.synth(voices: 2, seed: 1) { |v| (k ? v.hz.complex_sine : v.hz.sine.lp4(900)) * env.(v) }.at(0.25) } }
      [[true, false], [false, true]].each do |a, b|
        x, = landing(line.(a), line.(b))
        expect(x.isnan.count_true).to eq(0)
        expect(x[-2400..].abs.max).to be > 0.05
      end
    end

    it 'starts a multitap with other taps empty, the old one ringing out, where its taps have gains or filters of their own' do
      voice = ->(c) { c.synth(voices: 2, seed: 1) { |v| v.hz.sine * env.(v) }.at(0.25) }
      few = ->(c) { a, b = voice.(c).multitap(0.05, 0.1).to_a; a * 0.5 + b }
      {
        gains: [->(c) { a, b, d = voice.(c).multitap(0.05, 0.1, 0.15).to_a; a * 0.5 + b + d * 0.7 }, false],
        filters: [->(c) { voice.(c).multitap(0.05, 0.1, 0.15).to_a.map { |t| t.lp1(2000) }.sum }, false],
        mean_to_sum: [->(c) { voice.(c).multitap(0.05, 0.1, 0.15).mono }, false],
        plain: [->(c) { voice.(c).multitap(0.05, 0.1, 0.15).to_a.sum }, true]
      }.each do |name, (line, goes_on)|
        _, carry = landing(goes_on || name == :mean_to_sum ? ->(c) { voice.(c).multitap(0.05, 0.1).to_a.sum } : few, line)
        expect(carry.unfit.empty?).to eq(goes_on), name.to_s
      end
    end
  end

  it 'goes on with the oscillator that is still there, in another place' do
    plain, = landing(patch(:sine, :nothing), nil)
    x, = landing(patch(:sine, :nothing), ->(c) { c.synth(voices: 4, seed: 1) { |v| (v.hz.sine + v.hz.saw * 0) * v.amp_env(0.005, 0, 1, 0.1) }.at(0.25) })
    expect((x - plain).abs.max).to be < 1e-5
  end

  it 'plays the old voices only while they fade' do
    MB::Sound.seed(1)
    a, b = [1, 2].map { |k| MB::Sound.synth(MIDIListSource.new(MB::Sound::MIDI::Event.note_on(60, 1.0, time: 0r)), voices: 2) { |v| v.gate * k } }
    [a, b].each { |s| s.sample(100) }
    b.hand_over(a, 0.005)
    got = [100, 100, 100].flat_map { |n| b.sample(n).to_a }
    expect(got[0]).to be_within(0.01).of(1)
    expect(got[119]).to be_within(0.01).of(1.5)
    expect(got.each_cons(2).map { |x, y| (y - x).abs }.max).to be < 0.0045
    expect(got[240..]).to all(eq(2))
    expect(a).not_to receive(:sample_channel)
    b.sample(100)
  end
end

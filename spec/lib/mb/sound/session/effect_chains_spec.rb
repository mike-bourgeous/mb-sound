# An effect after another, before another, and inside another's block keeps
# its knobs, under its own word (live knobs M5's review: a compressor with a
# reverb after it had none, nor had the synth before it).
RSpec.describe('live knobs M5: effects in chains', :aggregate_failures) do
  CHAIN_EFFECTS = {
    compress: ->(x) { x.compress(threshold: -20.db) }, limit: ->(x) { x.limit }, noise_gate: ->(x) { x.noise_gate(threshold: -50.db) },
    transients: ->(x) { x.transients(attack: 3.db) }, squeeze: ->(x) { x.squeeze(depth: 0.4) }, chorus: ->(x) { x.chorus(:juno1) },
    phaser: ->(x) { x.phaser(:swirl) }, flanger: ->(x) { x.flanger(:jet) }, rotary: ->(x) { x.rotary(:whirl) }, tremolo: ->(x) { x.tremolo(4, depth: 6.db) },
    delay: ->(x) { x.delay(0.1, feedback: 0.3) }, ping_pong: ->(x) { x.ping_pong(0.1, feedback: 0.3) }, tape_echo: ->(x) { x.tape_echo(time: 0.1, seed: 1) },
    reverb: ->(x) { x.reverb(:room, mix: 0.2) }, blend: ->(x) { x.blend(0.3) { |s| s.softclip(0.3, 0.9) } }, pan: ->(x) { x.mono.pan(0.2) },
    width: ->(x) { x.stereo.width(0.5) }, lp4: ->(x) { x.lp4(900) }, haas: ->(x) { x.mono.haas(0.01) }, bands: ->(x) { x.bands(200) { |a, b| [a, b] } },
    mono_below: ->(x) { x.stereo.mono_below(120) }, freq_shift: ->(x) { x.freq_shift(3, mix: 0.4) }, multitap: ->(x) { x.mono.multitap(0.1, 0.2) },
    ride: ->(x) { x.ride(-18) }, dual_delay: ->(x) { x.dual_delay(0.1, 0.15) },
  }.freeze

  before { @sessions = [] }
  after { @sessions.each(&:close) }

  # The knobs' paths of a synth through +chain+.
  def paths(chain)
    @sessions << s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    riff = MB::Sound.seq(MB::Sound::A2).n8.loop
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, riff) { |c| chain.(MB::Sound.synth(c, voices: 1) { |v| v.hz.saw * v.amp_env }) } }
    s.container?(:x).entries.select { |_, e| e.knob }.keys.map(&:to_s)
  end

  def expect_words(paths, what, *words)
    words.each { |w| expect(paths.grep(%r{\A#{Regexp.escape(w)}/})).not_to be_empty, "#{what}: no knob of #{w} (#{paths.map { |p| p[/\A[^\/]+/] }.uniq.join(' ')})" }
  end

  CHAIN_EFFECTS.each do |a, first|
    it "#{a}, with each effect after it", slow: !%i[compress mono_below blend].include?(a) do
      CHAIN_EFFECTS.each do |b, second|
        expect_words(paths(->(x) { second.(first.(x)) }), "#{a}, #{b}", 'synth', 'saw', *(a == b ? [a.to_s, "#{a}[1]"] : [a.to_s, b.to_s]))
      end
    end
  end

  it 'inside a blend, a frequency shifter, and an echo' do
    CHAIN_EFFECTS.each do |w, fx|
      next if %i[pan width haas mono_below multitap ping_pong dual_delay reverb rotary chorus].include?(w) # (stereo: blend's other side is mono)
      expect_words(paths(->(x) { x.blend(0.3, &fx) }), "blend { #{w} }", 'synth', 'saw', 'blend', "blend/#{w}")
    end
    expect_words(paths(->(x) { x.freq_shift(30) { |w| w.compress(threshold: -20.db) } }), 'freq_shift', 'synth', 'freq_shift/compress')
    expect_words(paths(->(x) { x.delay(0.1, feedback: 0.3) { |d| d.wet { |w| w.limit } } }), 'delay', 'synth', 'delay/limit')
  end
end

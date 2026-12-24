# An effect after another, before another, and inside another's block keeps
# its knobs, under its own word (live knobs M5's review: a compressor with a
# reverb after it had none, nor had the synth before it), and a row and
# columns for them in the inspector and on every surface (the one after: it
# had knobs again, and was on no page).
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

  # Numbers of an effect that have a knob and no column yet: a blend's own
  # mix, an lp4's passband compensation, and the level of what goes into it.
  NO_COLUMN = %r{\A(blend(\[1\])?/mix|lp4(\[1\])?/(compensation|input/.*))\z}

  # The knobs' paths of a synth through +chain+; with +words+, what is wrong
  # with the pages of those effects, as text, too.
  def paths(chain, *words)
    @sessions << s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    riff = MB::Sound.seq(MB::Sound::A2).n8.loop
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, riff) { |c| chain.(MB::Sound.synth(c, voices: 1) { |v| v.hz.saw * v.amp_env }) } }
    paths = s.container?(:x).entries.select { |_, e| e.knob }.keys.map(&:to_s)
    words.empty? ? paths : [paths, MB::Sound::Session.with_context(session: s) { page_problems(s, words) }]
  end

  # Each of +words+ has a row with columns, and every number of it that turns
  # is on some page.
  def page_problems(s, words)
    i = MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :x })
    return [i.error] if i.error

    words.flat_map do |w|
      of = ->(n) { n.to_s.start_with?("x/#{w}/") }
      numbers = s.knobs.select { |n, k| of.(n) && k.cell && !s.container?(:x).entry(k.cell.path).declaration.option? }.keys.map { |n| n.to_s.delete_prefix('x/') }.grep_v(NO_COLUMN)
      lost = numbers - i.slots.index.keys.map { |n| n.to_s.delete_prefix('x/') }
      row = i.nodes.any? { |n| MB::Sound::UI::Inspect::SECTIONS.include?(n.section) && n.columns.any? && n.entries.any? { |e| of.(e.name) } }
      [("no row for #{w}" unless row), ("#{w}: on no page: #{lost.join(' ')}" unless lost.empty?)].compact
    end
  end

  def expect_words(paths, what, *words)
    words.each { |w| expect(paths.grep(%r{\A#{Regexp.escape(w)}/})).not_to be_empty, "#{what}: no knob of #{w} (#{paths.map { |p| p[/\A[^\/]+/] }.uniq.join(' ')})" }
  end

  CHAIN_EFFECTS.each do |a, first|
    it "#{a}, with each effect after it", slow: !%i[compress mono_below blend].include?(a) do
      CHAIN_EFFECTS.each do |b, second|
        words = a == b ? [a.to_s, "#{a}[1]"] : [a.to_s, b.to_s]
        got, pages = paths(->(x) { second.(first.(x)) }, *words)
        expect_words(got, "#{a}, #{b}", 'synth', 'saw', *words)
        expect(pages).to eq([]), "#{a}, #{b}: #{pages.join('; ')}"
      end
    end
  end

  # (the review's own chains, and a gain after a compressor)
  it 'has every effect of a longer chain on a page, whatever comes after it' do
    e = CHAIN_EFFECTS
    [%i[chorus reverb compress], %i[chorus reverb delay], %i[reverb tremolo limit], %i[compress lp4 reverb], %i[multitap compress lp4]].each do |chain|
      _, pages = paths(->(x) { chain.reduce(x) { |y, w| e[w].(y) } }, *chain.map(&:to_s))
      expect(pages).to eq([]), "#{chain.join(', ')}: #{pages.join('; ')}"
    end
    _, pages = paths(->(x) { e[:compress].(x) * 0.5 }, 'compress')
    expect(pages).to eq([])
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

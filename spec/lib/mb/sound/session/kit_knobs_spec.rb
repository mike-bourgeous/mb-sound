# A kit's knobs through what happens to it while it plays (the recheck of
# live knobs M5's reviews): a drum that comes and goes with the pattern, a
# tune waiting for its bar or turned while stopped, a tune that becomes a
# knob, and saving what was turned, again and again.
RSpec.describe('live knobs M5: a kit\'s knobs', :aggregate_failures) do
  before { @sessions = [] }
  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A Session playing the 808 on track :x with pattern +rows+.
  def kit(rows = { kick: 'x...', closed_hat: 'xxxx', snare: '..x' })
    MB::Sound.rewind
    @sessions << s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    line(s, 60) { track :x, MB::Sound.grid(16, **rows).loop, MB::Sound::L.kit.tr808; bg :x }
    s
  end

  # A console line, then +blocks+ blocks (120 to a bar).
  def line(s, blocks = 130, &block)
    MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
    blocks.times { s.process_buffer }
  end

  def value(s, name) = s.knob_named(:"x/#{name}")&.latest_value
  def metal(s) = [value(s, 'metal/tone[1]/frequency')&.round(1), value(s, 'tune')]
  # (without the time it was saved)
  def dump(s) = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'kit') }.sub(/ saved: "[^"]*",/, '')

  def load(text)
    MB::Sound.rewind
    @sessions << s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s); MB::Sound.bg(:x) }
    60.times { s.process_buffer }
    s
  end

  it 'saves an inner number again after a load, and prints one typed in a with' do
    s = kit
    line(s) { turn :'x/snare/env/decay', 0.2 }
    text = dump(s)
    expect(text).not_to include('saved:')
    again = load(text)
    expect(value(again, 'snare/env/decay')).to eq(0.2)
    expect(dump(again)).to eq(text)
    line(s) { track :x, MB::Sound.grid(16, kick: 'x...', snare: '..x').loop, MB::Sound::L.kit.tr808.with(snare: { env: { decay: 0.3 } }, metal: { tone: { frequency: 210 } }) }
    2.times { expect(dump(s)).to include('L.kit.tr808.with(', 'decay: 0.3', 'frequency: 210') }
  end

  it 'loads a set saved while a scene without the turned drum played, and gives the drum its number back' do
    { 'snare/env/sustain' => 0.2, 'metal/tone[5]/frequency' => 700.0 }.each do |name, v|
      s = kit
      line(s, 1) {
        scene(:a) { bg :x, MB::Sound.grid(16, kick: 'x...', closed_hat: 'xxxx', snare: '..x').loop }
        scene(:c) { bg :x, MB::Sound.grid(16, kick: 'x...').loop }
      }
      line(s) { turn :"x/#{name}", v }
      line(s) { go :c }
      loaded = load(dump(s))
      line(loaded) { go :a }
      expect(value(loaded, name)).to eq(v), name
    end
    # (a drum that is built takes no name it doesn't have)
    s = kit
    expect { line(s) { track :x, MB::Sound.grid(16, snare: 'x').loop, MB::Sound::L.kit.tr808.with(snare: { env: { sustian: 0.1 } }) } }.to raise_error(ArgumentError, /sustian/)
  end

  it 'plays its metal at the tune it has, however the turn and the start fall' do
    fresh = [304.4, 0.0]
    low = [228.0, -5.0]
    expect(metal(kit)).to eq(fresh)

    s = kit
    line(s) { stop :x }
    line(s) { turn :'x/tune', -5 }
    line(s) { bg :x }
    expect(metal(s)).to eq(low), 'turned while stopped'
    2.times { line(s) { undo } }
    line(s) { bg :x }
    expect(metal(s)).to eq(fresh), 'undone, and started again'

    s = kit
    line(s, 2) { turn :'x/tune', -5 }
    line(s, 260) { bg :x, MB::Sound.grid(16, kick: 'x...', closed_hat: 'xx', cymbal: 'x').loop }
    expect(metal(s)).to eq(low), 'another clip with another drum before the turn landed'

    s = kit
    line(s, 2) { turn :'x/tune', -5 }
    line(s, 260) { track :x, MB::Sound.grid(16, kick: 'x...', closed_hat: 'xxxx', snare: '..x').loop, MB::Sound::L.kit.tr808 }
    expect(metal(s)).to eq(low), 'the line typed again before the turn landed'
  end

  it 'keeps what was turned on the metal when one drum\'s tune becomes a knob' do
    s = kit(kick: 'x...', closed_hat: 'xxxx', cymbal: '...x')
    line(s) { turn :'x/metal/tone[1]/frequency', 700 }
    line(s) { bind :x, tr808: :cymbal_tune }
    expect(value(s, 'metal/tone[1]/frequency')).to eq(700.0)
    hats = s.container?(:x).entry('metal/tone[1]/frequency').nodes
    expect(hats).not_to be_empty
  end

  # (the new line's clip plays from the bar, without the cymbal: it isn't struck
  # again, but the one struck before rings to its end, sample for sample as when
  # only the clip changes; its knobs stay with it)
  it 'lets a drum that its line lost ring out, and keeps its knobs' do
    s = kit(kick: 'x...x...', cymbal: 'x..x')
    line(s) { track :x, MB::Sound.grid(16, kick: 'x...x...').loop, MB::Sound::L.kit.tr808 }
    expect(s.built_clip(:x).rows.keys).to eq([:kick])
    expect { line(s) { turn :'x/cymbal/env[1]/decay', 0.1; turn :'x/metal/tone[1]/frequency', 500 } }.not_to raise_error
    expect([value(s, 'cymbal/env[1]/decay'), value(s, 'metal/tone[1]/frequency')]).to eq([0.1, 500.0])

    with = -> { MB::Sound.grid(16, kick: '........x.......', cymbal: '............x...').loop }
    without = -> { MB::Sound.grid(16, kick: '........x.......').loop }
    again, swapped = [
      -> { MB::Sound.track(:x, without.(), MB::Sound::L.kit.tr808) }, -> { MB::Sound.bg(:x, without.()) },
    ].map { |change|
      MB::Sound.rewind
      MB::Sound.seed(1)
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800, raise_errors: true)
      line(s, 0) { track :x, with.(), MB::Sound::L.kit.tr808; bg :x }
      s.process_buffer while s.frame < 86_400
      line(s, 0, &change)
      s.process_buffer while s.frame < 384_000
      Numo::DFloat.cast(out.captured[0]).tap { s.close }
    }
    ring = 96_000...110_400
    expect(again[ring].abs.max).to be > 1e-3 # (the cymbal, alone)
    expect(again).to eq(swapped)
  end
end

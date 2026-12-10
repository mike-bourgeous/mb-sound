RSpec.describe('MB::Sound#chops (break-chop phrases)', :aggregate_failures) do
  let(:t) { MB::Sound::Tie }
  let(:drummer) {
    MB::Sound.grid(16, kick: 'X.....x...X..x..|X.....x..xX.....', snare: '....X..3.2..X..3|.2..X..3.2..X.32',
                       hat: 'x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.')
  }

  def chopper(source = drummer, energy: 0.5, **opts)
    o = { steps: 16, step: 1/16r, phrase: 8, energy: energy, fill: true, edits: MB::Sound::Generative::Chops::EDITS,
          reverse: :swell, pitch: :mark, roles: nil, seed: 4 }.merge(opts)
    MB::Sound::Generative::Chops.new(source, **o)
  end

  # Bars that differ from their source bar's plain chop.
  def edited(c, energy, bars = 0...64)
    bars.count { |n| n % 8 != 7 && c.bar(n, energy: energy) != c.bar(n % 2, energy: 0) }
  end

  it 'makes a looping generator clip of one bar that plays the drummer\'s notes' do
    c = MB::Sound.chops(drummer, seed: 4)
    expect(c).to be_looping
    expect(c.length).to eq(1)
    expect(c.values).to match_array([36, 38, 42])
    expect(c.events_for(0)).not_to be_empty
    expect(MB::Sound.tr909(c)).to be_a(MB::Sound::GraphNode)
    expect(MB::Sound.chop_phrases(drummer, seed: 4).events_for(9)).to eq(c.events_for(9))
  end

  it 'computes any bar the same cold as in order, and the same for the same seed' do
    warm = MB::Sound.chops(drummer, seed: 4, energy: 0.8)
    list = (0..40).map { |n| warm.events_for(n) }
    [39, 7, 0, 23].each { |n| expect(MB::Sound.chops(drummer, seed: 4, energy: 0.8).events_for(n)).to eq(list[n]), "bar #{n}" }
    expect(MB::Sound.chops(drummer, seed: 5, energy: 0.8).events_for(3)).not_to eq(list[3]) if list[3] != list[1]
  end

  it 'finds the drummer\'s kicks, snares, and ghosts, and walks its bars in a plain chop' do
    c = chopper
    expect(c.roles).to eq(kick: [0, 6, 10, 13, 16, 22, 25, 26], snare: [4, 12, 20, 28], ghost: [7, 9, 15, 17, 23, 30, 31])
    plain = c.bar(0, energy: 0)
    expect(plain.length).to eq(16)
    expect(plain.first).to eq(0)
    expect(c.bar(1, energy: 0).first).to eq(16)
    # The plain chop of a source bar comes back each time that bar does
    expect(c.bar(2, energy: 0)).to eq(plain)
    expect(c.bar(8, energy: 0)).to eq(plain)
    # Ties follow big hits only
    plain.each_with_index { |s, i| expect(c.roles[:kick] + c.roles[:snare]).to include(plain[i - 1]) if s.equal?(t) }
  end

  it 'ends every phrase with a pitched snare roll, the rising roll at higher energy, climbing in the key\'s scale' do
    c = chopper(fill: :roll)
    expect(c.bar(7).last(4)).to eq([28, [28, 2], [28, 4], [28, 7]])
    expect(c.bar(15)).to eq(c.bar(7))
    expect(c.bar(7, scale: MB::Sound.scale(:minor)).last(4)).to eq([28, [28, 2], [28, 3], [28, 7]])
    rise = chopper(fill: :rise).bar(7)
    expect(rise.last(8)).to eq([28, [28, 1], [28, 2], [28, 3], [28, 5], [28, 7], [28, 9], [28, 12]])
    expect(chopper(fill: false, edits: {}).bar(7)).to eq(chopper.bar(1, energy: 0))
    kinds = (0...40).map { |pass| chopper.bar(pass * 8 + 7, energy: 1.0).last(8).count { |s| s.is_a?(Array) } }
    expect(kinds).to include(3, 7)
    expect((0...40).map { |pass| chopper.bar(pass * 8 + 7, energy: 0.0).last(8).count { |s| s.is_a?(Array) } }.uniq).to eq([3])
    expect(chopper(phrase: 4).bar(3).last(4).count { |s| s.is_a?(Array) }).to be >= 3
  end

  it 'only adds edits as the energy rises, none at 0' do
    c = chopper
    counts = [0.0, 0.3, 0.5, 0.8, 1.0].map { |e| edited(c, e) }
    expect(counts.first).to eq(0)
    expect(counts.each_cons(2).all? { |a, b| a <= b }).to be(true), counts.inspect
    expect(counts.last).to be > counts[2]
    # Each kind turns up somewhere
    found = Hash.new(0)
    (0...200).each do |n|
      next if n % 8 == 7
      b = c.bar(n, energy: 1.0)
      p = c.bar(n % 2, energy: 0)
      found[:reverse] += 1 if b.any? { |s| s.is_a?(Array) && s[2] }
      found[:climb] += 1 if b.count { |s| s.is_a?(Array) && !s[2] } >= 3
      found[:repeat] += 1 if b.each_cons(2).any? { |x, y| x.is_a?(Integer) && x == y }
      found[:moved] += 1 if b.each_with_index.any? { |s, i| s.is_a?(Integer) && p[i].is_a?(Integer) && s != p[i] && s != b[i - 1] }
    end
    expect(found.keys).to match_array(%i[reverse climb repeat moved])
    # Only the edits asked for
    only = chopper(edits: MB::Sound::Generative::Chops.edits_of(%i[double_kick]))
    (0...24).each { |n| next if n % 8 == 7; expect(only.bar(n, energy: 1.0).grep(Array)).to be_empty }
    none = chopper(edits: MB::Sound::Generative::Chops.edits_of([]))
    expect(edited(none, 1.0)).to eq(0)
  end

  it 'plays what its bars say through the drummer chop, reversed steps marked (swelled with reverse: :swell)' do
    c = chopper
    n = (0...64).find { |k| c.bar(k, energy: 1.0).any? { |s| s.is_a?(Array) && s[2] } }
    clip = MB::Sound.chops(drummer, seed: 4, energy: 1.0)
    steps = c.bar(n, energy: 1.0)
    expect(clip.events_for(n)).to eq(drummer.to_clip.chop(*steps).events) # (a Clip keeps its events in order: stable, by start)
    expect(clip.events_for(n).count(&:reverse)).to be >= 1
    # (the marks later bars carry, for kits built for the clip)
    expect(MB::Sound::MIDI.marked?(MB::Sound.chops(drummer, seed: 4, energy: 0), :reverse)).to be(true)
    expect(MB::Sound::MIDI.marked?(MB::Sound.chops(drummer, seed: 4, reverse: :swell), :reverse)).to be(false)
    swelled = MB::Sound.chops(drummer, seed: 4, energy: 1.0, reverse: :swell)
    expect(swelled.events_for(n).count { |e| e.velocity == 0.25 }).to be >= 1
  end

  it 'chops the slices of a break, knowing the shipped break\'s drummer' do
    brk = MB::Sound.breakbeat(:jungle).slices(32)
    c = chopper(brk)
    expect(c.roles[:snare]).to eq([4, 12, 20, 28])
    expect(c.roles[:ghost]).to include(7, 9)
    clip = MB::Sound.chops(brk, seed: 4)
    expect(clip.instrument).to equal(brk)
    expect(clip.events_for(7)).to eq(brk.chop_events(c.bar(7)))
    expect(clip.values.length).to eq(64)
    # Other slices guess a backbeat, unless told
    plain = MB::Sound::Sample[Numo::SFloat.new(9600).rand(-0.5, 0.5), sample_rate: 48000].slices(16)
    expect(chopper(plain).roles).to eq(kick: [0], snare: [4, 12], ghost: [])
    expect(chopper(plain, roles: { kick: [0, 10], snare: [4, 12], ghost: [7] }).roles).to eq(kick: [0, 10], snare: [4, 12], ghost: [7])
    expect(chopper(brk, roles: drummer).roles[:kick]).to eq([0, 6, 10, 13, 16, 22, 25, 26])
  end

  it 'reads a knob energy for each bar\'s start' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      channels: 1, buffer_size: 800, realtime: false, raise_errors: true, master_gain: 1)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.knob :energy, 0.0
      c = MB::Sound.chops(drummer, energy: MB::Sound.knob(:energy), seed: 4, fill: false)
      expect(c).to be_steered
      MB::Sound.bg(:d, c.number * 0.01 + c.trigger, on: :now)
      MB::Sound.turn :energy, 1.0, smooth: 0, at: MB::Sound.bar(9)
      Array.new(16 * 120) { s.process_buffer }
      ch = chopper(fill: false)
      expect((0...8).map { |n| c.events_for(n) }).to eq((0...8).map { |n| drummer.to_clip.chop(*ch.bar(n, energy: 0.0)).events })
      expect((8...16).map { |n| c.events_for(n) }).to eq((8...16).map { |n| drummer.to_clip.chop(*ch.bar(n, energy: 1.0)).events })
    }
  ensure
    s&.close
  end

  it 'saves in graph documents with its knob, and plays the same after loading' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false, channels: 1)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.knob :energy, 0.9
      graph = MB::Sound.tr909(MB::Sound.chops(drummer, energy: MB::Sound.knob(:energy), edits: %i[stutter climb reverse], phrase: 2, seed: 3))
      doc = MB::Sound::GraphIO.dump(graph, name: :chops)
      expect(doc).to include('knob :energy, 0.9')
      expect(doc).to include('chops(grid(16, ').and include('energy: energy').and include('edits: [:stutter, :climb, :reverse]')
      loaded = MB::Sound::GraphIO.load(doc)
      a = SpecBuffers.join(Array.new(240) { graph.sample(800).dup })
      b = SpecBuffers.join(Array.new(240) { loaded.sample(800).dup })
      expect(a.abs.max).to be > 0.1
      expect(b).to eq(a)
    }
  ensure
    s&.close
  end

  it 'explains mistakes' do
    expect { MB::Sound.chops(drummer, edits: %i[stuter]) }.to raise_error(ArgumentError, /did you mean :stutter/)
    expect { MB::Sound.chops(drummer, energy: 2) }.to raise_error(ArgumentError, /energy/)
    expect { MB::Sound.chops(drummer, fill: :big) }.to raise_error(ArgumentError, /fill: is true, false/)
    expect { MB::Sound.chops(drummer, phrase: 0) }.to raise_error(ArgumentError, /phrase/)
    expect { MB::Sound.chops(drummer, steps: 12) }.to raise_error(ArgumentError, /whole bars of 12 steps/)
    expect { MB::Sound.chops(42) }.to raise_error(ArgumentError, /a drummer .* or the slices/)
    expect { MB::Sound.chops(drummer, roles: { kik: [0] }) }.to raise_error(ArgumentError, /kick:, snare:, and ghost:/)
    expect { MB::Sound.chops(drummer, scale: :minor) }.to raise_error(ArgumentError, /scale\(:minor\)/)
  end
end

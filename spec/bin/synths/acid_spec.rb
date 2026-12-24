require 'shellwords'

RSpec.describe('bin/synths/acid.rb') do
  before(:all) { require File.expand_path('../../../bin/synths/acid.rb', __dir__) } # (night_bus_set.rb requires it too)

  # Renders +count+ samples of +node+ in 800-sample buffers
  def render(node, count)
    bufs = []
    total = 0
    while total < count && (b = node.sample(800))
      bufs << b.dup
      total += b.length
    end
    SpecBuffers.join(bufs)[0...count]
  end

  def rms(data)
    Math.sqrt((Numo::DFloat.cast(data)**2).mean)
  end

  let(:s) { MB::Sound }
  let(:plain) { s.acid(s::A1, s::A1, s::A1, s::A1, s::A1, s::A1, s::A1, s::A1) }
  let(:accented) { s.acid(!s::A1, !s::A1, !s::A1, !s::A1, !s::A1, !s::A1, !s::A1, !s::A1) }

  it 'plays a clip' do
    out = render(s.acid_voice(plain), 48000)
    expect(out.abs.max).to be_between(0.05, 0.95)
    expect(out.isfinite.all?).to eq(true)
  end

  it 'makes accents louder, building up over a run with the sweep' do
    a = render(s.acid_voice(accented), 48000)
    expect(rms(a)).to be > rms(render(s.acid_voice(plain), 48000)) * 1.3

    # 120 BPM: notes every 6000 samples; the fourth accent is brighter (more
    # energy in the first difference) than the first with the sweep, and
    # about the same as the second without
    bright = ->(d, from) { rms(d[(from + 1)...(from + 3000)] - d[from...(from + 2999)]) }
    flat = render(s.acid_voice(accented, sweep: false), 48000)
    # (1.17 times since the drive moved after the filter, 1.6 before: its
    # louder ring reaches the clipper on the first accent already)
    expect(bright.(a, 18000)).to be > bright.(a, 0) * 1.1
    expect(bright.(flat, 18000)).to be_within(5).percent_of(bright.(flat, 6000))
  end

  it 'holds the sound through slides and gaps it otherwise' do
    slid = s.acid(~s::A1, ~s::C2, ~s::A1, s::C2)
    # 120 BPM: a sixteenth is 6000 samples; without slides the gate closes
    # at 3000
    out = render(s.acid_voice(slid), 24000)
    gap = render(s.acid_voice(s.acid(s::A1, s::C2, s::A1, s::C2)), 24000)
    expect(out[4000...5800].abs.max).to be > 0.02
    expect(gap[4000...5800].abs.max).to be < out[4000...5800].abs.max * 0.2
  end

  # The level over 800 Hz in dB, +ms+ (a Range) from each of +starts+ (in
  # samples)
  def edge_level(out, starts, ms)
    high = MB::Sound::ArrayInput.new(data: [out]).filter(:highpass, cutoff: 800, quality: 0.7).multi_sample(800, out.length / 800)
    parts = starts.map { |t| rms(high[(t + ms.begin * 48).to_i...(t + ms.end * 48).to_i])**2 }
    10 * Math.log10(parts.sum / parts.length + 1e-12)
  end

  # The maintainer, 2026-12-23, of the drive after the filter: "a weird short
  # squelching chirp on the attack and release" (the filter's ring, swept by
  # the envelope's jump: 11 dB over the note's body at the attack)
  {
    'acid_voice' => ->(line) { MB::Sound.acid_voice(line, cutoff: 500, reso: 0.7, decay: 1.3, drive: 4.0, gain: 12.0) },
    'L.inst.acid' => ->(line) { MB::Sound::Genre::Patches.acid(line, cutoff: 500, reso: 0.7, drive: 4.0, gain: 12.0) },
  }.each do |name, voice|
    it "opens and closes #{name}'s notes without a chirp, and keeps the ring in short ones" do
      starts = (1...16).map { |i| i * 6000 }
      line = s.acid(*[s::A1, !s::A1, s::A2, s::C2] * 4)
      out = render(voice.(line), 96000)
      body = edge_level(out, starts, 12..40)
      expect(edge_level(out, starts, 0..4)).to be < body
      expect(edge_level(out, starts, 5..12)).to be > body - 6 # (the ring is back at once)
      # (sixteenths at 120 BPM: the gate closes after 3000 samples)
      expect(edge_level(out, starts.map { |t| t + 3000 }, 1..8)).to be < body - 4
    end
  end

  it 'keeps the resonance open through a slide and a tie' do
    # (the resonance's envelope is the only one of two segments)
    line = s.acid(~s::A1, s::C2, s::T, s::R)
    patch = s.acid_voice(line)
    edge = patch.graph.grep(MB::Sound::Envelope).select { |e| e.segments.length == 2 }
    expect(edge.length).to eq(1)
    levels = []
    edge[0].spy { |b| levels << b.dup }
    render(patch, 24000)
    levels = SpecBuffers.join(levels)
    expect(levels[300...14000].min).to be > 0.99
    expect(levels[16000...17900].max).to be < 0.01
  end

  it 'takes the lp4, square waves, and node knobs' do
    d = render(s.acid_voice(plain), 24000)
    l = render(s.acid_voice(plain, filter: :lp4, wave: :square, cutoff: 2.hz.lfo.at(200..800), reso: 0.4.constant), 24000)
    expect(l.abs.max).to be > 0.02
    expect(l).not_to eq(d)
    expect { s.acid_voice(plain, filter: :moog) }.to raise_error(ArgumentError, /moog/)
  end
end

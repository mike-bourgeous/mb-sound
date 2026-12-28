# A track whose sound is made inside `.oversample` against the same without it,
# through random lines (spec/support/port_fuzz.rb), and the cases by name.
# Everyday: 2 seeds and one picked by RSpec's seed, each at one of the sizes;
# FUZZ=N runs N seeds from FUZZ_BASE at all three, FUZZ_SEED=n one (shrunk).
require_relative '../../../../support/port_fuzz'

RSpec.describe('what an .oversample reads') do
  # [the kind of track, the lines, the buffer size]
  {
    'an LFO that a player starts to read too' => [:lfo, %i[share], 128],
    'an LFO that another reads, while its track is muted' => [:lfo, %i[share mute unmute], 367],
    'an LFO that another reads, while its track is stopped' => [:lfo, %i[share stop bg], 800],
    'an LFO, as its track is typed again' => [:synth, %i[again], 367],
    'an LFO given as it is, as its track is typed again' => [:bare, %i[again again], 800],
    'an LFO that pans, which another reads' => [:pan, %i[share again], 128],
    'a knob with a wire' => [:lfo, %i[wire], 128],
    'a stereo sound that is read outside too' => [:stereo, [], 800],
    'a stereo sound with a gain between' => [:gain, %i[again], 800],
    'one side of a stereo sound' => [:side, [], 128],
    'an echo that is read outside too' => [:echo, [], 367],
    'a chorus that is read outside too' => [:chorus, [], 367],
    'a strike that is read outside too' => [:strikes, [], 128],
  }.each do |what, (kind, steps, size)|
    it "is as it is without: #{what}" do
      f = PortFuzz.try(steps, kind, sizes: [size])
      expect(f).to be_nil, f.to_s
    end
  end

  it 'is as it is without: a strike that it alone reads, and a synth with its notes' do
    fs = { strike: 367, synth: 800 }.filter_map { |kind, size| PortFuzz.try([], kind, sizes: [size]) }
    expect(fs).to eq([]), fs.join("\n\n")
  end

  seeds =
    if ENV['FUZZ_SEED']
      [Integer(ENV['FUZZ_SEED'])]
    else
      base = Integer(ENV['FUZZ_BASE'] || 1)
      extra = ENV['FUZZ'] ? [] : [1000 + RSpec.configuration.seed.to_i % 1000]
      (base...(base + Integer(ENV['FUZZ'] || 2))).to_a + extra
    end

  all = ENV['FUZZ'] || ENV['FUZZ_SEED']

  it "is as it is without in #{seeds.length} random histories#{' (FUZZ=N for more)' unless ENV['FUZZ']}",
     render_budget: { seconds: 60 + seeds.length * 100, reason: 'eight lines of 1.7 s each, in two sessions, at three buffer sizes' } do
    counts = Hash.new(0)
    failures = seeds.each_with_index.filter_map { |s, i| PortFuzz.run_seed(s, counts: counts, sizes: all ? PortFuzz::SIZES : [PortFuzz::SIZES[i % 3]]) }
    failures.map! { |f| PortFuzz.shrink(f) } if ENV['FUZZ_SEED']
    puts "port fuzz: #{seeds.length} seeds: #{counts.sort.map { |k, v| "#{k} #{v.is_a?(Float) ? v.round(6) : v}" }.join(', ')}" if all
    expect(failures).to eq([]), failures.join("\n\n")
  end

  it 'types every kind of line' do
    expect((1..60).flat_map { |s| PortFuzz.steps(s).map(&:op) }.uniq).to match_array(PortFuzz::OPS.keys)
  end
end

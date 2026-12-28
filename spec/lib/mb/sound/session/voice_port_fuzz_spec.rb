# A track whose voices read a shared LFO, a bus, or a knob against the same track
# that reads it once after them, through random lines
# (spec/support/voice_port_fuzz.rb), and the cases by name.  Everyday: 2 seeds and
# one picked by RSpec's seed, each at one of the sizes; FUZZ=N runs N seeds from
# FUZZ_BASE at all three, FUZZ_SEED=n one (shrunk).
require_relative '../../../../support/voice_port_fuzz'

RSpec.describe('what voices read that is not theirs') do
  # [the voice and what it reads, the lines, the buffer size]
  {
    'a shared LFO, as voices join' => [%i[fused lfo], [[:voices, 0.9]], 128],
    'a shared LFO, as sleeping voices join and leave' => [%i[sleeper lfo], [[:voices, 0.9], [:voices, 0.1]], 367],
    'an LFO of the track, as voices join' => [%i[fused own], [[:voices, 0.9], [:voices, 0.1]], 367],
    'a bus read in the voice block' => [%i[fused bus], [], 800],
    'a bus read in the voice block, as voices join' => [%i[sleeper bus], [[:voices, 0.9]], 800],
    'an LFO that the first voice to be built makes for all' => [%i[sleeper lazy], [[:voices, 0.9], [:voices, 0.1], [:voices, 0.6]], 800],
    'all of them, as the line is typed again under held notes' => [%i[delayed all], [:again, [:voices, 0.7], :again], 367],
  }.each do |what, (kind, steps, size)|
    it "is as it is after them: #{what}" do
      skip 'until voices own what crosses their edge'
      f = VoicePortFuzz.try(steps, kind, sizes: [size])
      expect(f).to be_nil, f.to_s
    end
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

  it "is as it is after them in #{seeds.length} random histories#{' (FUZZ=N for more)' unless ENV['FUZZ']}",
     render_budget: { seconds: 60 + seeds.length * 100, reason: 'eight lines of 1.3 s or more each, in two sessions, at three buffer sizes' } do
    skip 'until voices own what crosses their edge' unless all
    counts = Hash.new(0)
    failures = seeds.each_with_index.filter_map { |s, i| VoicePortFuzz.run_seed(s, counts: counts, sizes: all ? VoicePortFuzz::SIZES : [VoicePortFuzz::SIZES[i % 3]]) }
    failures.map! { |f| VoicePortFuzz.shrink(f) } if ENV['FUZZ_SEED']
    puts "voice port fuzz: #{seeds.length} seeds: #{counts.sort.map { |k, v| "#{k} #{v.is_a?(Float) ? v.round(8) : v}" }.join(', ')}" if all
    expect(failures).to eq([]), failures.join("\n\n")
  end

  it 'types every kind of line' do
    expect((1..60).flat_map { |s| VoicePortFuzz.steps(s).map(&:op) }.uniq).to match_array(VoicePortFuzz::OPS.keys)
  end
end

# History fuzzing: random console lines on one track (new instruments, kits,
# and patch blocks, turns, hands, live cables, refused lines, undo and redo),
# many of them inside the bar another waits for, compared as state with what a
# small model says should be there (spec/support/history_fuzz.rb).
# Everyday: 2 seeds and one picked by RSpec's seed; FUZZ=N runs N seeds from
# FUZZ_BASE (the long mode), FUZZ_SEED=n one (a repro).  HISTORY_KNOWN=1 also
# checks what is known to fail (HistoryFuzz::KNOWN), counted, for measuring a
# change to how a track's sound lands.
require_relative '../../../support/history_fuzz'

RSpec.describe('history fuzzing') do
  seeds =
    if ENV['FUZZ_SEED']
      [Integer(ENV['FUZZ_SEED'])]
    else
      base = Integer(ENV['FUZZ_BASE'] || 1)
      extra = ENV['FUZZ'] ? [] : [1000 + RSpec.configuration.seed.to_i % 1000]
      (base...(base + Integer(ENV['FUZZ'] || 2))).to_a + extra
    end

  before do
    @default = MB::Sound::Session.instance_variable_get(:@default)
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound::Session.instance_variable_set(:@default, @default)
    MB::Sound.rewind
  end

  it "holds every relation for #{seeds.length} random histories#{' (FUZZ=N for more)' unless ENV['FUZZ']}",
     render_budget: { seconds: 60 + seeds.length * 60, reason: 'a history of 8 lines renders a bar (0.5 s) or two after most of them, again in the replay of its take, and in the loaded set' } do
    counts = Hash.new(0)
    known = ENV['HISTORY_KNOWN'] == '1'
    failures = seeds.flat_map { |s| HistoryFuzz.run_seed(s, counts: counts, relations: known ? HistoryFuzz::RELATIONS : HistoryFuzz::CHECKED, gaps: known) }
    puts "history fuzz: #{seeds.length} seeds: #{counts.sort.map { |k, v| "#{k} #{v}" }.join(', ')}" if ENV['FUZZ'] || ENV['FUZZ_SEED']
    puts "history fuzz: known: #{failures.map(&:relation).tally}, #{failures.map(&:seed).uniq.length} histories" if known
    expect(failures).to eq([]), failures.map(&:to_s).join("\n\n")
  end

  it 'types every kind of line' do
    ops = (1..60).flat_map { |s| HistoryFuzz.steps(s).map(&:op) }.uniq
    expect(ops).to include(*HistoryFuzz::OPS.keys)
  end
end

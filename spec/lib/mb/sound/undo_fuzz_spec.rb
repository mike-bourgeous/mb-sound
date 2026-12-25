# Undo fuzzing: whatever is typed, `undo` brings back the set's code and what
# sounded before it, and `redo!` what was there after it, several steps deep
# (spec/support/undo_fuzz.rb).  Everyday: one seed and one picked (of 200) by RSpec's
# seed; FUZZ=N runs N seeds from FUZZ_BASE, FUZZ_SEED=n one
# (a repro, with only the lines it needs).
# UNDO_KNOWN=1 shows what UndoFuzz::KNOWN lists too.
require_relative '../../../support/undo_fuzz'

RSpec.describe('undo fuzzing') do
  seeds =
    if ENV['FUZZ_SEED']
      [Integer(ENV['FUZZ_SEED'])]
    else
      base = Integer(ENV['FUZZ_BASE'] || 1)
      extra = ENV['FUZZ'] ? [] : [1000 + RSpec.configuration.seed.to_i % 200]
      (base...(base + Integer(ENV['FUZZ'] || 1))).to_a + extra
    end

  before { allow(MB::Sound::UI).to receive(:show).and_return(nil) }

  it "brings back all there is, both ways, in #{seeds.length} random histories#{' (FUZZ=N for more)' unless ENV['FUZZ']}",
     render_budget: { seconds: seeds.length * 130, reason: 'each line, undo, and redo! plays two bars (1 s), about 50 a history' } do
    counts = Hash.new(0)
    failures = seeds.flat_map { |s| UndoFuzz.run_seed(s, counts: counts, known: ENV['UNDO_KNOWN'] == '1') }
    failures.map! { |f| UndoFuzz.shrink(f) } if ENV['FUZZ_SEED']
    puts "undo fuzz: #{seeds.length} seeds: #{counts.sort.map { |k, v| "#{k} #{v}" }.join(', ')}" if ENV['FUZZ'] || ENV['FUZZ_SEED']
    expect(failures).to eq([]), failures.map(&:to_s).join("\n\n")
  end

  it 'types every kind of line' do
    kinds = (1..60).flat_map { |s| UndoFuzz.words(s).map(&:first) }.uniq
    expect(kinds).to match_array(UndoFuzz::LINES.keys)
  end
end

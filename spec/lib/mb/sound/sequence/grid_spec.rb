RSpec.describe(MB::Sound::Sequence::Grid) do
  # ux-fix-1 item 5: CLAUDE.md and help :sequences write grid('x...')
  it 'defaults to sixteenths when the pattern comes first' do
    expect(MB::Sound.grid('x...x...').events).to eq(MB::Sound.grid(16, 'x...x...').events)
    expect(MB::Sound.grid('x...x...').to_ruby).to eq('grid("x...x...")')
    expect(MB::Sound.grid(kick: 'x...')).to be_a(MB::Sound::Sequence::Kit)
    expect { MB::Sound.grid('x...', 'x...') }.to raise_error(ArgumentError, /step division first/)
  end

  describe '.parse' do
    it 'turns characters into steps' do
      s = described_class.parse(16, 'x.X?5', value: 40)
      expect(s.length).to eq(5/16r)
      expect(s.events.map { |e| [e.start, e.value, e.velocity.round(3), e.probability] }).to eq([
        [0, 40, 0.75, nil],
        [1/8r, 40, 1.0, nil],
        [3/16r, 40, 0.75, 0.5],
        [1/4r, 40, Math.sqrt(5 / 9.0).round(3), nil], # (fixes-21: digits are sqrt(d / 9))
      ])
    end

    it 'ignores bar lines and spaces' do
      expect(described_class.parse(16, 'x... | x...').length).to eq(1/2r)
    end

    it 'raises an error for unknown characters' do
      expect { described_class.parse(16, 'x+x') }.to raise_error(ArgumentError, /Unknown grid character "\+"/)
    end
  end

  # drum-grid-1: nudge marks for played notes off the grid (Clip#to_grid)
  describe 'nudge marks' do
    let(:unit) { described_class::NUDGE }

    it 'moves the next hit early or late by NUDGE of a step each, without taking a step' do
      s = described_class.parse(16, 'x...<x...>>9...<<<x...', value: 36)
      expect(s.length).to eq(1)
      expect(s.events.map { |e| [e.start, e.length] }).to eq([
        [0r, 1/16r], [4/16r - unit / 16, 1/16r], [8/16r + 2 * unit / 16, 1/16r], [12/16r - 3 * unit / 16, 1/16r],
      ])
      expect(s.steps.map(&:nudge).compact).to eq([-unit, 2 * unit, -3 * unit])
    end

    it 'raises for marks that are not right before a hit, mixed, too many, or at the end' do
      expect { described_class.parse(16, 'x<.') }.to raise_error(ArgumentError, /right before a hit, not before "\."/)
      expect { described_class.parse(16, '< x') }.to raise_error(ArgumentError, /right before a hit/)
      expect { described_class.parse(16, '<>x') }.to raise_error(ArgumentError, /mixes < and >/)
      expect { described_class.parse(16, '<<<<x') }.to raise_error(ArgumentError, /At most 3 nudge marks/)
      expect { described_class.parse(16, 'x...<') }.to raise_error(ArgumentError, /not at the end/)
    end

    it 'keeps a downbeat nudged early before the next bar of a seq of grids' do
      beat = MB::Sound.seq(MB::Sound.grid(16, kick: 'x...x...'), MB::Sound.grid(16, kick: '<x...x..'))
      expect(beat[:kick].events.map(&:start)).to eq([0r, 1/4r, 1/2r - unit / 16, 3/4r])
    end

    it 'plays an early downbeat of a loop at the end of the cycle before (at 0 in the first cycle)' do
      loop = MB::Sound.grid(16, kick: '<x...x...').loop[:kick]
      ons = loop.edges(0r, 1r).select { |_, type| type == :on }.map(&:first)
      expect(ons).to eq([0r, 1/4r, 1/2r - unit / 16, 3/4r, 1r - unit / 16])

      # (a looping stack of rows, as drum kits that play by note get it)
      stack = MB::Sound.grid(16, kick: '<x...x...', snare: '..x.....').loop.to_clip
      kicks = stack.edges(0r, 1r).select { |_, type, e| type == :on && e.value == 36 }.map(&:first)
      expect(kicks).to eq(ons)
    end

    it 'shows a hit nudged before the start on the first step' do
      expect(MB::Sound.grid(16, kick: '<x...x...').show(step: 16).rows[:kick]).to eq('x...x...')
    end
  end

  describe '.register' do
    after { described_class::SYMBOLS.delete('o') }

    it 'adds a new character' do
      described_class.register('o', velocity: 0.25)
      expect(described_class.parse(8, 'o').events[0].velocity).to eq(0.25)
    end
  end

  describe 'MB::Sound#grid' do
    it 'returns a Seq for a single pattern' do
      expect(MB::Sound.grid(8, 'x.x.')).to be_a(MB::Sound::Sequence::Seq)
    end

    it 'returns a Kit of rows with GM drum numbers' do
      kit = MB::Sound.grid(16, kick: 'x...', snare: '..x.', 50 => 'x', MB::Sound::C3 => 'x', custom: 'x', map: { custom: 70 })
      expect(kit[:kick].events[0].value).to eq(36)
      expect(kit[:snare].events[0].value).to eq(38)
      expect(kit[50].events[0].value).to eq(50)
      expect(kit.rows.values.map { |r| r.events[0].value }).to eq([36, 38, 50, 48, 70])
    end

    it 'loops rows independently' do
      kit = MB::Sound.grid(16, kick: 'x...', hat: 'x.x').loop
      expect(kit[:kick]).to be_looping
      expect(kit[:hat].length).to eq(3/16r)
    end

    # (fixes-20: `grid(16, kick: ..., snare: ...).loop.to_clip` played once,
    # a Bench script's break going quiet after two bars)
    it 'stacks rows into one clip that loops when every row loops, polymetric rows to their common length' do
      kit = MB::Sound.grid(16, kick: 'x...x...', snare: '....x...')
      expect(kit.to_clip).not_to be_looping
      looped = kit.loop.to_clip
      expect(looped).to be_looping
      expect(looped.length).to eq(1/2r)
      expect(looped.align).to eq(:timeline)
      expect(looped.events.map { |e| [e.value, e.start] }.sort).to eq([[36, 0], [36, 1/4r], [38, 1/4r]])
      expect(kit.loop(align: :launch).to_clip.align).to eq(:launch)

      poly = MB::Sound.grid(16, kick: 'x..', hat: 'x.x.').loop.to_clip
      expect(poly).to be_looping
      expect(poly.length).to eq(3/4r)
      expect(poly.events.select { |e| e.value == 36 }.map(&:start)).to eq([0, 3/16r, 6/16r, 9/16r])
      expect(poly.events.select { |e| e.value == 42 }.map(&:start)).to eq([0, 2/16r, 4/16r, 6/16r, 8/16r, 10/16r])
    end

    it 'says why the stacked clip plays once when only some rows loop or the rows line up too late' do
      mixed = MB::Sound::Sequence::Kit.new({ kick: MB::Sound.grid(16, 'x...').loop, snare: MB::Sound.grid(16, '..x.') })
      expect { expect(mixed.to_clip).not_to be_looping }.to output(/Kit#to_clip: row :snare doesn't loop, so the stacked clip plays once; .*\.to_clip\.loop/).to_stderr
      long = MB::Sound.grid(16, kick: 'x' * 1021, hat: 'x' * 1019).loop
      expect { expect(long.to_clip).not_to be_looping }.to output(/line up only after .*play the Kit itself on a drum machine/).to_stderr
    end

    # (fixes-20, the maintainer's pick: real aliases, not suggestions)
    it 'plays hihat and hi_hat as the closed hat and open_hihat and open_hi_hat as the open hat, on drum machines too' do
      kit = MB::Sound.grid(16, hihat: 'x', hi_hat: 'x', open_hihat: 'x', open_hi_hat: 'x')
      expect(kit.rows.values.map { |r| r.events[0].value }).to eq([42, 42, 46, 46])
      expect(MB::Sound.tr808(MB::Sound.grid(16, hihat: 'x...', open_hi_hat: '..x.')).names).to eq([:closed_hat, :open_hat])
      expect(MB::Sound.tr909(MB::Sound.grid(16, hi_hat: 'x...', open_hihat: '..x.')).names).to eq([:closed_hat, :open_hat])
    end

    it 'accepts drum machine row aliases and GM conga names' do
      kit = MB::Sound.grid(16, bd: 'x', oh: 'x', cymbal: 'x', mid_conga: 'x', low_conga: 'x', cabasa: 'x')
      expect(kit.rows.values.map { |r| r.events[0].value }).to eq([36, 46, 49, 63, 64, 69])
    end

    it 'raises an error for unknown row names' do
      expect { MB::Sound.grid(16, bongo_drum: 'x') }.to raise_error(ArgumentError, /Unknown grid row/)
      expect { MB::Sound.grid(16, kick: 'x')[:snare] }.to raise_error(KeyError, /No row/)
    end

    # (fixes-20, a song writer's guessed row names)
    it 'suggests row names for typos and common guesses' do
      expect { MB::Sound.grid(16, snair: 'x') }.to raise_error(ArgumentError, /Unknown grid row :snair.*\nDid you mean\?  :snare/m)
      expect { MB::Sound.grid(16, closed_hihat: 'x') }.to raise_error(ArgumentError, /Unknown grid row :closed_hihat.*\nDid you mean\?  :closed_hat/m)
      expect { MB::Sound.grid(16, kick_drum: 'x') }.to raise_error(ArgumentError, /Did you mean\?  :kick/)
      expect { MB::Sound.grid(16, wobble: 'x', map: { wibble: 60 }) }.to raise_error(ArgumentError, /Did you mean\?  :wibble/)
      expect(MB::Sound::Sequence::Grid::ROW_GUESSES.values).to all(satisfy { |v| MB::Sound::Sequence::Grid.row_value(v) })
      expect(MB::Sound::Sequence::Grid::ROW_GUESSES.keys & (MB::Sound::Sequence::Grid::GM_DRUMS.keys + MB::Sound::Sequence::Grid::ROW_ALIASES.keys)).to be_empty
    end
  end

  # (omnibus19; Kez, panel 3: seq(two_step, two_step_b) raised, though its
  # message invited "other clips")
  describe 'MB::Sound#seq of drum grids' do
    it 'plays the grids in turn as one Kit, resting rows a grid lacks' do
      a = MB::Sound.grid(16, bd: 'x...x...x...x...', sd: '....x.......x...')
      b = MB::Sound.grid(16, bd: 'x.x.x...', hh: 'xxxxxxxx')
      k = MB::Sound.seq(a, b)
      expect(k).to be_a(MB::Sound::Sequence::Kit)
      expect(k.rows.keys).to eq(%i[bd sd hh])
      expect(k.rows.values.map(&:length)).to eq([3/2r] * 3)
      expect(k[:bd].events.map(&:start)).to eq([0, 1/4r, 1/2r, 3/4r, 1, 9/8r, 5/4r])
      expect(k[:sd].events.map(&:start)).to eq([1/4r, 3/4r])
      expect(k[:hh].events.map(&:start)).to eq((0...8).map { |i| 1 + i / 16r })
      expect(MB::Sound.tr808(k).to_ruby).to eq('tr808(seq(grid(16, bd: "x...x...x...x...", sd: "....x.......x..."), grid(16, bd: "x.x.x...", hh: "xxxxxxxx")))')
    end

    it 'refuses a grid among notes, saying what works' do
      a = MB::Sound.grid(16, bd: 'x...')
      expect { MB::Sound.seq(a, MB::Sound::C4) }.to raise_error(ArgumentError, /drum grid goes in seq only with other drum grids.*grid\[:bd\].*\|/)
    end
  end
end

require_relative '../../../../support/ui_helpers'

# The filter the inspector's / and a control surface's DESIGN pages share
# (surface-kit-find-1; the maintainer: "In addition to zoom levels, we might
# need some kind of search or filter given the number of params on a drum
# kit").
RSpec.describe(MB::Sound::UI::Inspect::Filter, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  after { ui::Inspect.filter = nil }

  it 'matches a Symbol to a word of the label or knob name, a Regexp to label, name, and voice, and nil to everything' do
    f = described_class
    expect(f.match?(:decay, label: 'env decay')).to eq(true)
    expect(f.match?(:decay, label: 'level', name: :"kick/kick/decay")).to eq(true)
    expect(f.match?(:dec, label: 'decay')).to eq(false) # (a word, whole)
    expect(f.match?(/tune|pitch/, label: 'kit tune')).to eq(true)
    expect(f.match?(/snare/, label: 'decay', voice: :snare)).to eq(true)
    expect(f.match?(nil, label: 'anything')).to eq(true)
    expect(f.apply(%w[decay tune], :tune) { |l| [l, nil, nil] }).to eq(['tune'])
    expect(f.describe(/tune/)).to eq('only /tune/')
  end

  it 'takes Ruby values, and says which to give for text' do
    expect { ui::Inspect.filter = 'decay' }.to raise_error(ArgumentError, %r{a Symbol or a Regexp \(Ruby values, not text\): :decay for a word, /decay/i})
    expect { ui::Inspect.filter = 3 }.to raise_error(ArgumentError, /got 3/)
    ui::Inspect.filter = :decay
    expect(ui::Inspect.filter).to eq(:decay)
  end

  describe 'in the inspector (/)' do
    def draw(snap, w: 70, h: 20)
      grid = MB::Term::Cells.new(w, h)
      ui.panes.fetch(:inspector).draw(ui::Canvas.new(grid, 0, 0, w, h), snap, { title_in_rule: true })
      grid.to_text(:none).lines.map(&:rstrip)
    end

    def key(state, action, *args) = ui.panes.fetch(:inspector).key_action(action, state, *args)

    it 'narrows the rows and params as it is typed, says so in the header, keeps it on Enter, and clears on Esc' do
      snap = ui_fake_snapshot
      all = draw(snap).join("\n")
      expect(all).to include('saw', 'softclip', 'highpass')
      state = {}
      ask = key(state, :only)
      expect(ask).to be_a(ui::PaneKeys::Ask)
      expect([ask.prompt, ask.text, ask.answer, ask.changed]).to eq(['only: ', '', :only_kept, :only_typed])
      key(state, :only_typed, 'cut')
      expect(ui::Inspect.filter).to eq(/cut/i)
      lines = draw(snap)
      expect(lines[0]).to include('only /cut/i')
      text = lines.drop(2).join("\n") # (the rows; the signal chain line above stays whole)
      expect(text).to include('lp4', 'highpass')
      expect(text).not_to include('softclip', 'SOURCE', 'AMP')
      expect(key(state, :only_kept, 'cut')).to start_with('only /cut/i (here and on a control surface')
      key(state, :only_typed, '') # (Esc: the line's start, empty)
      expect(ui::Inspect.filter).to be_nil
      expect(draw(snap).drop(2).join("\n")).to include('SOURCE')
    end
  end
end

require_relative '../../../../support/ui_helpers'
require 'mb/sound/help'

# The page pane's colors and search (help-page-color-1, the maintainer,
# 2026-12-06: "I'd like help in the UI panel to retain its colors, and
# highlight `/` search results").
RSpec.describe(MB::Sound::UI::Panes::Page, :aggregate_failures) do
  let(:cells) { MB::Term::Cells }
  let(:pane) { described_class.new }
  let(:t) { MB::Sound::Help::Text }
  let(:text) do
    [
      t.c(:title, 'Turning knobs'),
      '',
      "#{t.c(:head, 'Commands')}",
      "  #{t.c(:key, 'turn')}  turns a knob; turn it again",
      "  #{t.c(:key, 'knob')}  makes a knob",
      'nothing here',
      "a Turn with a capital",
    ].join("\n")
  end

  after { MB::Term::Themes.use(:default) }

  def packed(role) = cells.pack(MB::Term::Themes.rgb(role))

  # Draws the pane at +w+ x +h+ (in its mode: the status row's page keys).
  def draw(w = 50, h = 10)
    @grid = cells.new(w, h)
    pane.draw(MB::Sound::UI::Canvas.new(@grid, 0, 0, w, h), ui_fake_snapshot, { title_in_rule: true, mode: true })
    @grid.to_text(:none).lines.map(&:rstrip)
  end

  def cell(x, y)
    i = y * @grid.width + x
    [@grid.instance_variable_get(:@fg)[i], @grid.instance_variable_get(:@attr)[i]]
  end

  # Columns of row +y+ drawn reversed.
  def reversed(y) = (0...@grid.width).select { |x| cell(x, y)[1] & cells::REVERSE != 0 }

  it "keeps the page's colors in the theme's roles, and copies plain text" do
    pane.show(text, title: 'HELP · knobs')
    rows = draw
    expect(rows[0]).to eq('Turning knobs')
    expect(cell(0, 0)).to eq([packed(:title), cells::BOLD])
    expect(cell(0, 2)).to eq([packed(:title), cells::BOLD])
    expect(cell(2, 3)).to eq([packed(:key), cells::BOLD])
    expect(cell(8, 3)).to eq([packed(:text), 0])
    expect(pane.full_text).not_to include("\e")
    expect(pane.full_text.lines.first.chomp).to eq('Turning knobs')
    expect(pane.lines.length).to eq(7)
    expect(rows[-1]).to start_with('lines 1-7 of 7')

    MB::Term::Themes.use(:paper) # (a light look: the same page in its colors)
    draw
    expect(cell(0, 0)).to eq([packed(:title), cells::BOLD])
    expect(packed(:title)).not_to eq(cells.pack(MB::Term::Themes.named(:default).roles[:title][0]))
  end

  it 'highlights every match, the current one stronger, and counts them' do
    pane.show(text)
    expect(pane.key_found({}, 'turn')).to be_nil
    expect(pane.matches).to eq([[0, 0], [3, 2], [3, 8], [3, 22], [6, 2]]) # (any case: no capital in the search)
    rows = draw
    expect(rows[-1]).to include('/turn  match 1 of 5')
    expect(reversed(0)).to eq([0, 1, 2, 3])
    expect(cell(0, 0)).to eq([packed(:warn), cells::REVERSE | cells::BOLD]) # (the current match)
    expect(reversed(3)).to eq([2, 3, 4, 5, 8, 9, 10, 11, 22, 23, 24, 25])
    expect(cell(2, 3)).to eq([packed(:key), cells::REVERSE]) # (another match, over the command's color)
    expect(cell(12, 3)).to eq([packed(:text), 0]) # (the color past them as before)

    pane.key_find_next({}, 1)
    rows = draw
    expect(rows[-1]).to include('match 2 of 5')
    expect(cell(0, 0)).to eq([packed(:key), cells::REVERSE])
    expect(cell(2, 3)).to eq([packed(:warn), cells::REVERSE | cells::BOLD])

    pane.key_find_next({}, -1)
    pane.key_find_next({}, -1) # (wraps to the last)
    expect(pane.match).to eq(4)
    expect(draw[-1]).to include('match 5 of 5')
  end

  # ui-friction-7, the maintainer's answer to the highlight question: "New
  # theme roles"
  it 'draws matches in the :match and :match_current theme roles, which keep the key and warn look in every built-in theme' do
    %i[default paper phosphor mono].each do |theme|
      MB::Term::Themes.use(theme)
      expect(MB::Term::Themes.rgb(:match)).to eq(MB::Term::Themes.rgb(:key)), theme.to_s
      expect(MB::Term::Themes.rgb(:match_current)).to eq(MB::Term::Themes.rgb(:warn)), theme.to_s
      expect([MB::Term::Themes.bold?(:match), MB::Term::Themes.bold?(:match_current)]).to eq([false, true]), theme.to_s
    end
    MB::Term::Themes.define(:match_roles_spec) do
      role :match, [10, 20, 30]
      role :match_current, [40, 50, 60]
    end
    MB::Term::Themes.use(:match_roles_spec)
    pane.show(text)
    pane.key_found({}, 'turn')
    draw
    expect(cell(0, 0)).to eq([cells.pack([40, 50, 60]), cells::REVERSE]) # (not bold: this theme's role isn't)
    expect(cell(2, 3)).to eq([cells.pack([10, 20, 30]), cells::REVERSE])
  ensure
    MB::Term::Themes.use(:default)
    MB::Term::Themes.all.delete(:match_roles_spec)
  end

  # ui-friction-7, the maintainer: "I'd also like empty `/` to go to the
  # next match, and empty `?` to go to the previous match or search upward"
  it 'searches up with ?, and goes to the next or previous match with / or ? and Enter alone' do
    pane.show(text)
    expect(pane.key_find({})).to eq(MB::Sound::UI::PaneKeys::Ask['/', '', :found])
    expect(pane.key_find_back({})).to eq(MB::Sound::UI::PaneKeys::Ask['?', '', :found_back])
    expect(pane.key_found({}, '')).to eq('nothing to search for') # (no search yet)
    expect(pane.key_found_back({}, '')).to eq('nothing to search for')
    expect(pane.key_found_back({}, 'turn')).to be_nil
    expect(pane.match).to eq(4) # (the last one on the page)
    expect(draw[-1]).to include('?turn  match 5 of 5')
    pane.key_found_back({}, '')
    expect(pane.match).to eq(3) # (the one before, as N)
    pane.key_found({}, '')
    pane.key_found({}, '')
    expect(pane.match).to eq(0) # (the next, as n, wrapping)
    pane.key_found({}, 'knob')
    expect([pane.match, pane.matches.length]).to eq([0, pane.matches.length])
    expect(draw[-1]).to include('/knob  match 1 of')
    expect(MB::Sound::UI::Panes::Page.mode_keymap.help_groups.flatten.join(' ')).to include('/ ? n N', 'Ctrl-] ?', "the screen's keys")
    expect(draw(120)[-1]).to include('/ ? search', 'Ctrl-] ? keys')
    expect(pane.refuse_hint).to include('Ctrl-] then ? lists')
  end

  it 'matches case only when the search has a capital letter (smart case)' do
    pane.show(text)
    pane.key_found({}, 'Turn')
    expect(pane.matches).to eq([[0, 0], [6, 2]])
    draw
    expect(reversed(3)).to be_empty
  end

  it 'says when nothing matches' do
    pane.show(text)
    expect(pane.key_found({}, 'zebra')).to eq('not found: zebra')
    rows = draw
    expect(rows[-1]).to include('/zebra  no match')
    expect((0...7).flat_map { |y| reversed(y) }).to be_empty
    expect(pane.key_find_next({}, 1)).to eq('not found: zebra')
  end

  it 'scrolls to a match off the screen and keeps the screen for one on it' do
    pane.show((1..40).map { |i| i == 30 ? 'the needle row' : "row #{i} needle" if [3, 30].include?(i) }.map(&:to_s).join("\n"))
    draw(40, 8)
    pane.key_found({}, 'needle')
    expect(pane.offset).to eq(1) # (the first match's line second from the top)
    pane.key_find_next({}, 1)
    expect(pane.offset).to eq(28)
    draw(40, 8)
    expect(reversed(1)).to eq((4...10).to_a)
  end

  it 'draws matches on a picked row, and starts a new page without a search' do
    pane.show(text, links: [[3, ':turn'], [4, ':knob']])
    pane.key_found({}, 'knob')
    pane.key_pick({}, 1)
    rows = draw
    expect(rows[3]).to start_with('  turn  turns a knob')
    expect(cell(16, 3)).to eq([packed(:match_current), cells::REVERSE | cells::BOLD]) # (a match on the picked row, as the current match is drawn; bold since the :match_current role, ui-friction-7)
    pane.show('another page with knob')
    expect(pane.matches).to be_empty
    expect(draw[-1]).not_to include('/knob')
    expect(pane.key_find_next({}, 1)).to be_nil # (n searches the new page for the last search)
    expect(pane.matches).to eq([[0, 18]])
  end

  it 'draws a frame with as many objects whatever the matches' do
    long = (1..200).map { |i| "#{t.c(:key, 'turn')} line #{i} turn turn" }.join("\n")
    grid = MB::Term::Grid.new(60, 20)
    canvas = MB::Sound::UI::Canvas.new(grid, 0, 0, 60, 20)
    snap = ui_fake_snapshot
    state = { title_in_rule: true, mode: true }
    count = ->(&blk) {
      3.times { blk.() }
      before = GC.stat(:total_allocated_objects)
      blk.()
      GC.stat(:total_allocated_objects) - before
    }
    pane.show(long)
    plain = count.() { pane.draw(canvas, snap, state) }
    pane.key_found({}, 'turn')
    found = count.() { pane.draw(canvas, snap, state) }
    expect(found).to be <= plain + 2 # (the status row's longer text)
    expect(plain).to be < 20
  end
end

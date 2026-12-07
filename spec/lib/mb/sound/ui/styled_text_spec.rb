require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/allocation_budget'
require 'mb/sound/help'

# Colored text for panes (help-page-color-1, the maintainer, 2026-12-06:
# "I'd like help in the UI panel to retain its colors"): SGR sequences
# parsed once into plain lines and style runs, drawn by Canvas#styled in
# the current theme's roles.
RSpec.describe(MB::Sound::UI::StyledText, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:cells) { MB::Term::Cells }

  after { MB::Term::Themes.use(:default) }

  # [color, attr] of each run on line +i+.
  def styles(st, i) = st.runs(i).map { |_, s, y| [s, y.color, y.attr] }

  # The packed foreground and attribute bits of grid cell (+x+, +y+) (the
  # Ruby grid's arrays).
  def cell(grid, x, y)
    i = y * grid.width + x
    [grid.instance_variable_get(:@fg)[i], grid.instance_variable_get(:@attr)[i]]
  end

  def packed(role) = cells.pack(MB::Term::Themes.rgb(role))

  it "maps the help formatter's colors to theme roles by meaning" do
    t = MB::Sound::Help::Text
    st = described_class.parse("#{t.c(:title, 'Knobs')}  #{t.c(:dim, 'help :knobs')}\n#{t.c(:head, 'Commands')}\n  #{t.c(:key, 'turn')}  Moves a #{t.c(:name, 'knob')}")
    expect(st.lines).to eq(['Knobs  help :knobs', 'Commands', '  turn  Moves a knob'])
    expect(styles(st, 0)).to eq([['Knobs', :title, cells::BOLD], ['  ', :text, 0], ['help :knobs', :dim, 0]])
    expect(styles(st, 1)).to eq([['Commands', :title, cells::BOLD]])
    expect(styles(st, 2)).to eq([['  ', :text, 0], ['turn', :key, cells::BOLD], ['  Moves a ', :text, 0], ['knob', :name, cells::BOLD]])
  end

  it 'gives every help color a theme role' do
    MB::Sound::Help::Text::COLORS.each do |kind, seq|
      next if %i[code reset].include?(kind)
      style = described_class.parse("#{seq}x\e[0m").runs(0).first[2]
      expect(style.color).to be_a(Symbol), "#{kind}: #{style.inspect}"
      expect(MB::Term::Themes.current.roles).to include(style.color)
    end
  end

  it 'keeps the plain text exactly as remove_ansi gives it, for a whole help page' do
    text = MB::Sound::ColorPolicy.with_color { MB::Sound::Help.page_for(:knobs).to_s }
    expect(text).to include("\e[")
    st = described_class.parse(text)
    expect(st.lines).to eq(MB::U.remove_ansi(text).lines.map(&:chomp))
    expect(st.lines.join).not_to include("\e")
    # (every run's text is the plain line's text at its column)
    st.length.times do |i|
      (st.runs(i) || []).each { |col, s, _| expect(st.text(i)[col, s.length]).to eq(s) }
    end
  end

  it 'gets colored help text for the screen through ColorPolicy.with_color, whatever the output' do
    io = StringIO.new
    policy = MB::Sound::ColorPolicy
    expect(policy.color?(io)).to eq(false)
    expect(policy.with_color { [policy.color?(io), MB::Sound::Help.page_for(:knobs).to_s.include?("\e[")] }).to eq([true, true])
    expect { policy.with_color { raise 'x' } }.to raise_error('x')
    expect(policy.color?(io)).to eq(false)
  end

  it 'maps basic colors by hue, keeps 256 and truecolor ones, and drops other sequences' do
    st = described_class.parse("\e[31mred\e[1;30mgray\e[38;5;208morange\e[38;2;1;2;3mrgb\e[0m\e[2Kplain\e]0;title\a!")
    expect(st.text(0)).to eq('redgrayorangergbplain!')
    expect(styles(st, 0)).to eq([['red', :bad, 0], ['gray', :dim, 0], ['orange', cells::INDEXED | 208, cells::BOLD],
                                 ['rgb', 0x010203, cells::BOLD], ['plain!', :text, 0]])
  end

  it 'carries a style across lines, as a terminal does, and leaves plain lines without runs' do
    st = described_class.parse("plain\n\e[32mgreen\nstill green\e[0m\nplain again\n")
    expect(st.runs(0)).to be_nil
    expect(styles(st, 1)).to eq([['green', :ok, 0]])
    expect(styles(st, 2)).to eq([['still green', :ok, 0]])
    expect(st.runs(3)).to be_nil
    expect(st.length).to eq(4)
  end

  describe 'Canvas#styled' do
    let(:st) { described_class.parse("\e[1;36mHeading\e[0m and \e[1;32mcommand\e[0m words") }

    it "draws the runs in the current theme's colors, light and dark" do
      %i[default paper].each do |theme|
        MB::Term::Themes.use(theme)
        grid = cells.new(40, 1)
        ui::Canvas.new(grid, 0, 0, 40, 1).styled(0, 0, st, 0, 40)
        expect(grid.to_text(:none).chomp.rstrip).to eq('Heading and command words')
        expect(cell(grid, 0, 0)).to eq([packed(:title), cells::BOLD])
        expect(cell(grid, 8, 0)).to eq([packed(:text), 0])
        expect(cell(grid, 12, 0)).to eq([packed(:key), cells::BOLD])
      end
      expect(packed(:title)).not_to eq(MB::Term::Themes.named(:default).roles[:title][0].then { |c| cells.pack(c) })
    end

    it 'fits by visible width, the ellipsis in the style it cuts' do
      grid = cells.new(14, 1)
      ui::Canvas.new(grid, 0, 0, 14, 1).styled(0, 0, st, 0, 14)
      expect(grid.to_text(:none).chomp).to eq('Heading and c…')
      expect(cell(grid, 13, 0)).to eq([packed(:key), cells::BOLD])
    end

    it 'draws marks over the colors' do
      grid = cells.new(40, 1)
      marks = [[12, 'comm', :warn, cells::REVERSE | cells::BOLD]]
      ui::Canvas.new(grid, 0, 0, 40, 1).styled(0, 0, st, 0, 40, marks: marks)
      expect(cell(grid, 12, 0)).to eq([packed(:warn), cells::REVERSE | cells::BOLD])
      expect(cell(grid, 16, 0)).to eq([packed(:key), cells::BOLD])
    end

    it 'gives the same frame on the native grid' do
      skip 'no native grid' unless MB::Term::Grid.native?
      ruby = cells.new(30, 2)
      native = MB::Term::Grid.new(30, 2, native: true)
      [ruby, native].each do |g|
        c = ui::Canvas.new(g, 0, 0, 30, 2)
        c.styled(0, 0, st, 0, 20, marks: [[1, 'ead', :key, cells::REVERSE]])
        c.styled(0, 1, st, 0, 30)
      end
      expect(native.lines(:truecolor)).to eq(ruby.lines(:truecolor))
    end

    it 'allocates nothing on the native grid' do
      skip 'no native grid' unless MB::Term::Grid.native?
      grid = MB::Term::Grid.new(30, 1, native: true)
      c = ui::Canvas.new(grid, 0, 0, 30, 1)
      marks = [[1, 'ead', :key, cells::REVERSE]].freeze
      # (per call within a margin, not one window's exact count: another
      # thread's stray object can land in any window)
      count = ->(&blk) { AllocationBudget.objects_per_call(calls: 20, &blk) }
      empty = count.() { nil }
      expect(count.() { c.styled(0, 0, st, 0, 20, marks: marks) }).to be < empty + AllocationBudget::PER_CALL_MARGIN
    end
  end
end

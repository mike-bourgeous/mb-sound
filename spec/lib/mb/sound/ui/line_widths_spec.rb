require 'reline'

# dropouts-real-1: Reline measured the typed line a character at a time at
# every key, 32 000 objects a second for a 100-character line, and the
# collections that followed stopped the render thread.
RSpec.describe(MB::Sound::UI::LineWidths, :aggregate_failures) do
  # Reline's own methods, whether or not another spec has installed these.
  let(:reline) {
    owner = ::Reline::Unicode
    ->(name, *args, **kw) { owner.method(name).then { |m| m = m.super_method while m.owner == MB::Sound::UI::LineWidths; m }.call(*args, **kw) }
  }

  before { described_class.install! }

  it 'gives what Reline gives for every kind of text, width, and offset' do
    pieces = ["\x01\e[1m\x02", "\x01hidden\x02", 'a', 'track :lead, L.inst.acid', ' ', '~', "\e[31m", "\e[1;34m", "\e[0m", "\e[m", "\e[38;5;12m", "\t", "\n", "\x7f", "\x01", "\x02", 'é', "e\u0301", '日本', '👍🏽', "\e", "\e]0;title\a", "\e[31"]
    dice = Random.new(5)
    lines = pieces + [''] + Array.new(400) { Array.new(dice.rand(1..7)) { pieces[dice.rand < 0.7 ? dice.rand(11) : dice.rand(pieces.length)] }.join }
    lines << "\e[1\x01]\x02m" << "\e\x01x\x02[31m" << 'x'.encode(Encoding::US_ASCII) << 'x'.b
    whole = 0
    lines.each do |s|
      whole += 1 if described_class.plain_width(s, true)
      [false, true].each { |e| expect(::Reline::Unicode.calculate_width(s, e)).to eq(reline.(:calculate_width, s, e)), "width of #{s.inspect}, #{e}" }
      expect(::Reline::Unicode.escape_for_print(s)).to eq(reline.(:escape_for_print, s)), s.inspect
      n = reline.(:calculate_width, s, true)
      [1, 2, n - 1, n, n + 1, n + 9, 200].select(&:positive?).product([0, 1, 8]).each do |max, offset|
        mine = ::Reline::Unicode.split_line_by_width(s, max, offset: offset)
        theirs = reline.(:split_line_by_width, s, max, offset: offset)
        expect([mine, mine.map(&:encoding), mine.any?(&:frozen?)]).to eq([theirs, theirs.map(&:encoding), false]), "#{s.inspect} split at #{max} from #{offset}"
      end
    end
    expect(whole).to be_between(100, lines.length - 100) # (both ways were taken)
  end

  it 'makes a few objects for a typed line, not several a character' do
    line = "ui.note \e[31m'#{'a long note ' * 9}'\e[0m"
    count = ->(&b) { b.call; n = GC.stat(:total_allocated_objects); b.call; GC.stat(:total_allocated_objects) - n }
    mine = count.() { ::Reline::Unicode.calculate_width(line, true); ::Reline::Unicode.split_line_by_width(line, 200) }
    theirs = count.() { reline.(:calculate_width, line, true); reline.(:split_line_by_width, line, 200) }
    expect(mine).to be < 20
    expect(theirs).to be > 400 # (if Reline measures whole strings itself one day, this module can go)
  end
end

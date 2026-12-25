require 'mb/sound/help'
require 'pry'

# Console results print cut at Help.result_lines (followups-1; the
# maintainer, 2026-11-21: "default pry output should not be to inspect the
# full ruby object"): Pry's own printer, a dim line saying how to see the
# rest, `_` untouched, and help pages still shown as pages.
RSpec.describe(MB::Sound::Help::PagePrinter) do
  let(:out) { StringIO.new }
  let(:pry) { Pry.new(output: out, color: false, pager: false) }
  let(:printer) { described_class.new(Pry::ColorPrinter.method(:default)) }

  # An object whose default inspect lists thousands of lines
  let(:big) do
    o = Object.new
    o.instance_variable_set(:@records, Array.new(3000) { |i| [i, i * 2, i * 3, 'x' * 40] })
    o
  end

  it 'prints a short result as Pry does' do
    printer.call(pry.output, [1, 2, 3], pry)
    expect(out.string).to eq("=> [1, 2, 3]\n")
  end

  it 'cuts a long result at result_lines lines and says how to see it all' do
    printer.call(pry.output, big, pry)
    lines = out.string.lines
    expect(lines.length).to eq(MB::Sound::Help.result_lines + 1)
    expect(lines.first).to start_with('=> #<Object')
    expect(lines.last).to include('the first 30 lines', 'pp _; nil')
    expect(lines.last).not_to include('result_lines') # (fixes-21: a persona copied the setting into his console calls)
  end

  it 'prints everything with result_lines nil, and leaves another printer alone' do
    was = MB::Sound::Help.result_lines
    MB::Sound::Help.result_lines = nil
    printer.call(pry.output, big, pry)
    expect(out.string.lines.length).to be > 3000
  ensure
    MB::Sound::Help.result_lines = was
  end

  it 'passes results to a printer set before it' do
    seen = nil
    p2 = described_class.new(->(_o, v, _p) { seen = v })
    p2.call(pry.output, big, pry)
    expect(seen).to equal(big)
    expect(out.string).to eq('')
  end

  # (the maintainer, 2026-12-24: "The syntax highlighting used by `find
  # :bass` turns everything red after an apostrophe (string)")
  describe 'prose in a listing' do
    let(:pry) { Pry.new(output: out, color: true, pager: false) }
    let(:red) { "\e[31m" }

    # A value printing +text+ through pp, as our listings do.
    def listing(text) = Object.new.tap { |o| o.define_singleton_method(:pretty_print) { |q| q.text(text) } }

    def shown(value)
      out.truncate(0)
      out.rewind
      printer.call(pry.output, value, pry)
      out.string
    end

    it "takes an apostrophe for a string only where it is one" do
      text = "L.a  the kit's snare, 12 hits\nL.b  it's bright, and isn't loud\nL.c  the drums' 'open' hat\nL.d  cut off in 'the mid\nL.e  :last 5"
      got = shown(listing(text))
      expect(MB::U.remove_ansi(got)).to eq("=> #{text}\n")
      reds = got.lines.map { |l| l.include?(red) }
      expect(reds).to eq([false, false, true, false, false])
      expect(got.lines[2]).to match(/drums' .*\e\[31m'?.*open/)
      expect(got.lines[4]).to include("\e[") # (colors go on after an apostrophe)
    end

    it 'colors code and values as Pry does' do
      [[1, 'two', :three, nil], { a: "it's", b: 2.5 }, "it's", listing("a = 'x'\nb = \"y\#{a}\"\n")].each do |v|
        got = shown(v)
        buf = +''
        Pry::ColorPrinter.pp(v, buf, 79)
        expect(got.gsub("\e[0m", '').strip).to eq("=> #{buf}".gsub("\e[0m", '').strip)
      end
    end

    it 'prints every library entry a search or a head lists without a stray string' do
      hits = MB::Sound::Library.index.find('', limit: 10_000).hits
      expect(hits.length).to be > 300
      bad = hits.each_slice(20).flat_map { |some|
        shown(MB::Sound::Library::Index::Results.new(['x'], some)).lines.select { |l| l.include?(red) && !MB::U.remove_ansi(l).match?(/(?<!\w)'[^']*'|"[^"]*"|`[^`]*`/) }
      }
      expect(bad).to eq([])
    end
  end

  it 'keeps the whole value in _ at the console' do
    pry.config.print = printer
    pry.eval('x = Array.new(500) { |i| [i] * 8 }')
    expect(out.string.lines.length).to eq(31)
    expect(pry.last_result.length).to eq(500)
    pry.eval('_.length')
    expect(out.string).to include('=> 500')
  end
end

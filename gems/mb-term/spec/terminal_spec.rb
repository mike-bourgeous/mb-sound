require 'pty'

RSpec.describe(MB::Term::Terminal, :aggregate_failures) do
  # A pty whose master answers the probe's queries as a terminal would, in
  # order: the cursor report (one-column glyph), the XTVERSION answer when
  # +xtversion+, and the DA1 fence.
  def probe_with(xtversion)
    PTY.open do |master, tty|
      answer = Thread.new do
        got = +''
        got << master.readpartial(4096) until got.include?("\e[c")
        master.write("\e[1;2R#{xtversion && "\eP>|#{xtversion}\e\\"}\e[?62;22c")
        got
      end
      term = described_class.new(input: tty, output: tty)
      tty.raw do
        features = term.probe(timeout: 2)
        yield features, answer.value, term
      end
    ensure
      answer&.kill
    end
  end

  it 'asks XTVERSION in its probe, before the DA1 fence, and keeps the answer' do
    probe_with('XTerm(390)') do |features, sent, term|
      expect(sent).to include("#{described_class::XTVERSION}\e[c")
      expect(features[:xtversion]).to eq('XTerm(390)')
      expect(features[:ambiguous]).to eq(1)
      expect(features[:device]).to eq([62, 22])
      expect(term.typed_during_probe).to eq([])
    end
  end

  it 'leaves :xtversion out when the terminal does not answer it' do
    probe_with(nil) do |features, _sent, _term|
      expect(features).not_to have_key(:xtversion)
      expect(features).to have_key(:device)
    end
  end

  it 'finds the answer in raw input with XTVERSION_ANSWER' do
    expect("x\eP>|Konsole 23.08.5\e\\\e[12;5R"[described_class::XTVERSION_ANSWER, 1]).to eq('Konsole 23.08.5')
  end
end

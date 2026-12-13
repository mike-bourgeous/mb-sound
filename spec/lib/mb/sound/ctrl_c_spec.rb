# MB::Sound::CtrlC (midi-ctrl-c-1): a block that Ctrl-C ends cleanly, and
# the flag that lets a line promise it.
RSpec.describe(MB::Sound::CtrlC) do
  it 'returns the block value, or :interrupted when an Interrupt ended it, armed only inside' do
    expect(described_class.armed?).to eq(false)
    expect(described_class.quits { described_class.armed? }).to eq(true)
    expect(described_class.quits { raise Interrupt }).to eq(:interrupted)
    expect(described_class.quits { described_class.quits { described_class.armed? } }).to eq(true)
    expect(described_class.armed?).to eq(false)
    expect { described_class.quits { raise ArgumentError, 'x' } }.to raise_error(ArgumentError)
    expect(described_class.armed?).to eq(false)
  end
end

# frozen_string_literal: true

RSpec.describe MB::Sound::Sequence::Transport do
  it 'prints in one short line, whatever its tempo has done' do
    transport = described_class.new(bpm: 120)
    40.times { |i|
      transport.bpm = 100 + i
      transport.advance(1/8r)
    }
    expect(transport.inspect).to match(/\A#<Transport\(139 BPM, bar \d+ beat \d+\)>\z/)
  end
end

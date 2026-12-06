RSpec.describe(MB::Sound::LiveMethods) do
  after { MB::Sound.live = false }

  it 'is off by default' do
    expect(MB::Sound.live?).to eq(false)
  end

  it 'raises the given error outside live mode' do
    expect { MB::Sound.live_error(ArgumentError.new('nope')) }.to raise_error(ArgumentError, 'nope')
  end

  it 'warns and returns nil in live mode' do
    MB::Sound.live = true
    expect(MB::Sound.live?).to eq(true)
    result = nil
    expect { result = MB::Sound.live_error(ArgumentError.new('nope')) }.to output(/ArgumentError: nope.*live mode: ignored/).to_stderr
    expect(result).to be_nil
  end

  # clip-baked-1: "... `wire :keys, stream` (live mode: ignored)" read as if
  # the suggested wire were ignored
  it 'ends the message\'s last sentence before the live-mode tag' do
    MB::Sound.live = true
    expect { MB::Sound.live_error(ArgumentError.new('or play it: `wire :keys, stream`')) }.to output(/: or play it: `wire :keys, stream`\.\e\[0m \(live mode: ignored\)/).to_stderr
    expect { MB::Sound.live_error(ArgumentError.new('did you mean x?')) }.to output(/did you mean x\?\e\[0m \(live mode/).to_stderr
    expect { MB::Sound.live_error(ArgumentError.new('done.')) }.to output(/: done\.\e\[0m/).to_stderr
    expect(MB::Sound::LiveMethods.sentence("two lines\nsecond")).to eq("two lines\nsecond.")
  end

  it 'raises on a thread inside Internal.strictly while other threads stay live' do
    MB::Sound.live = true
    MB::Sound::Internal.strictly do
      expect(MB::Sound.live?).to eq(false)
      expect { MB::Sound.live_error(ArgumentError.new('nope')) }.to raise_error(ArgumentError, 'nope')
      expect(Thread.new { MB::Sound.live? }.value).to eq(true)
    end
    expect(MB::Sound.live?).to eq(true)
  end
end

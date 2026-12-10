# ux-friction-12: specs run natively on macOS played to the maintainer's
# sound card (support/device_guard.rb).
RSpec.describe(DeviceGuard) do
  it 'defaults OUTPUT_TYPE to null for the run, so outputs a spec does not choose are NullOutputs' do
    expect(ENV['OUTPUT_TYPE']).not_to be_nil
    expect(MB::Sound::Internal.detect_output).to eq(:null) if ENV['OUTPUT_TYPE'] == 'null'
  end

  it 'names the backends that could reach a sound card: the default order, real backends, JACK without a spec dummy' do
    env = {}
    expect(described_class.host_backend(nil, env)).to eq(:default)
    expect(described_class.host_backend([], env)).to eq(:default)
    expect(described_class.host_backend([:null], env)).to be_nil
    expect(described_class.host_backend([:nope], env)).to be_nil # (opens nothing: FastAudio refuses it)
    expect(described_class.host_backend([:null, :coreaudio], env)).to eq(:coreaudio)
    expect(described_class.host_backend(%i[pulseaudio alsa], env)).to eq(:pulseaudio)
    expect(described_class.host_backend([:jack, :null], env)).to eq(:jack)
    expect(described_class.host_backend([:jack, :null], { 'JACK_DEFAULT_SERVER' => 'mbspec123_4' })).to be_nil
    expect(described_class.host_backend([:jack], { 'JACK_DEFAULT_SERVER' => 'default' })).to eq(:jack)
  end

  it 'refuses a sound card stream before it opens, and lets null streams and MB_SOUND_SPEC_DEVICES=1 through' do
    fa = MB::Sound::FastAudio
    expect { fa::Playback.new([:alsa], -1, 'mbspec_guard', 1, 1, 48000, 0, 0, 2048, 0, 2, false, 0, nil, MB::Sound::Concealment.settings(:silence)) }
      .to raise_error(DeviceGuard::Opened, /opened a sound card playback on alsa: specs use NullOutput/)
    expect { fa::Capture.new(nil, -1, 'mbspec_guard', 1, 48000, 0, 0, 4800, 2, false) }
      .to raise_error(DeviceGuard::Opened, /capture on the platform's default backends/)
    expect { MB::Sound::DeviceOutput.new(channels: 1, backends: %i[coreaudio]) }.to raise_error(DeviceGuard::Opened, /on coreaudio/)

    out = MB::Sound::DeviceOutput.new(channels: 1, backends: [:null], adaptive: false)
    expect(out.backend).to eq(:null)
    out.close

    ENV['MB_SOUND_SPEC_DEVICES'] = '1'
    expect { fa::Playback.new([:nope], -1, 'mbspec_guard', 1, 1, 48000, 0, 0, 2048, 0, 2, false, 0, nil, MB::Sound::Concealment.settings(:silence)) }.to raise_error(ArgumentError, /Unknown audio backend: nope/) # (past the guard)
  ensure
    ENV.delete('MB_SOUND_SPEC_DEVICES')
  end

  it 'is installed on both FastAudio stream classes' do
    expect(MB::Sound::FastAudio::Playback.singleton_class.include?(DeviceGuard::Check)).to eq(true)
    expect(MB::Sound::FastAudio::Capture.singleton_class.include?(DeviceGuard::Check)).to eq(true)
  end

  it 'reads JACK port names as a JACK stream, allowed only with a spec dummy server' do
    fa = MB::Sound::FastAudio
    ENV['JACK_DEFAULT_SERVER'] = 'default'
    expect { fa::Capture.new(nil, -1, 'mbspec_guard', 1, 48000, 0, 0, 4800, 2, false, ['in_1']) }.to raise_error(DeviceGuard::Opened, /capture on jack/)
  ensure
    ENV.delete('JACK_DEFAULT_SERVER')
  end
end

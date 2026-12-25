require 'json'
require 'open3'
require 'socket'

# A process that opens no devices (NoDevices.shut!, for the read-back of a
# saved set): a synth got All Sound Off from the second process that opened it.
# Shutting is for good, so each example has a process of its own.
RSpec.describe(MB::Sound::NoDevices, :aggregate_failures) do
  root = File.expand_path('../../../..', __dir__)

  # A MIDI bridge's hub, as far as a client sees one: what connected.
  let(:bridge) { Dir.mktmpdir('mbnd') }
  let!(:hub) { UNIXServer.new(File.join(bridge, 's.sock')) }

  before do
    File.write(File.join(bridge, 's.json'), JSON.generate('in' => 'KRONOS', 'out' => 'KRONOS', 'socket' => File.join(bridge, 's.sock'), 'pid' => Process.pid, 'slug' => 's'))
  end

  after do
    hub.close
    FileUtils.rm_rf(bridge)
  end

  def connections
    n = 0
    n += 1 while hub.accept_nonblock(exception: false).then { |s| s == :wait_readable ? nil : s.close || true }
    n
  end

  # Runs +code+ in a process of its own, with a `try` that says what a block
  # gave or raised; returns what it printed as JSON.
  define_method(:run) do |code, shut: true|
    script = <<~RUBY
      require 'mb-sound'
      M = MB::Sound
      #{'M::NoDevices.shut!' if shut}
      def try = yield.then { |v| v.is_a?(Numeric) || v.is_a?(Array) || v.nil? || v == false ? v : v.class.name } rescue "refused: \#{$!.class}"
      out = $stdout.dup
      $stdout = $stderr = StringIO.new
      result = begin
        #{code}
      end
      out.puts JSON.generate(result)
    RUBY
    env = { 'MB_SOUND_BRIDGE_DIR' => bridge, 'MB_SOUND_YJIT' => '0' }
    text, err, = Open3.capture3(env, RbConfig.ruby, '-I', File.join(root, 'lib'), '-e', script, chdir: root)
    JSON.parse(text.lines.last || raise("nothing said: #{err[0, 2000]}"))
  end

  OPENERS = <<~RUBY.freeze
    M.live = true
    sockets = -> { Dir['/proc/self/fd/*'].count { |f| (File.readlink(f) rescue '').start_with?('socket:', '/dev/snd') } }
    before = sockets.()
    midi_out = ->(o) { o.connected? && :connected }
    {
      midi_out: try { midi_out.(M.midi_out('KRONOS')) }, clock: try { midi_out.(M.midi_out('KRONOS', clock: true)) }, own_port: try { midi_out.(M.midi_out(port: 'ours')) },
      midi: try { M.midi && M::MIDI::Ports.list }, midi_named: try { M.midi('KRONOS') && nil }, jack_midi: try { M::MIDI::Output.new(api: :jack) }, bridge: try { M::MIDI::Bridge::ClientOutput.new('socket' => File.join(ENV['MB_SOUND_BRIDGE_DIR'], 's.sock')) },
      surface: try { M.surface('KRONOS', profile: :kronos); M.surface_link&.connected? rescue false },
      input: try { M.input(channels: 1) }, sound_card_in: try { M::DeviceInput.new(channels: 1) }, sound_card_out: try { M::DeviceOutput.new(channels: 2) }, use_output: try { M.use_output(:device) }, jack: try { M::Jack.open },
      ffmpeg_in: try { M::FFMPEGInput.new('hw:0', format: 'alsa') }, ffmpeg_out: try { M::FFMPEGOutput.new('-', channels: 2, sample_rate: 48000, format: 'alsa') },
      process: try { Process.spawn('true') }, shell: try { `true` }, system: try { system('true') }, pipe: try { IO.popen('true') }, fork: try { fork { exit!(0) } }, open3: try { require 'open3'; Open3.capture2('true') },
      starter: try { M::Starter.capture('true') }, tcp: try { TCPSocket.new('127.0.0.1', 9) },
      file: try { M.read('#{Dir[File.join(root, 'spec/test_data/*.{wav,flac}')].min}', max_frames: 10).length }, sockets: sockets.() - before,
    }
  RUBY

  it 'opens nothing, by any way a set or a command has' do
    got = run(OPENERS)
    refused = 'refused: MB::Sound::NoDevices::Refused'
    card = 'refused: MB::Sound::DeviceOutput::Unavailable'
    expect(got).to include('midi_out' => false, 'clock' => false, 'own_port' => false, 'midi' => [], 'midi_named' => nil, 'surface' => false, 'jack_midi' => 'refused: MB::Sound::FastAudio::Error',
                           'bridge' => refused, 'input' => 'MB::Sound::InputBufferWrapper', 'sound_card_in' => card, 'sound_card_out' => card, 'use_output' => card, 'jack' => 'refused: MB::Sound::FastAudio::Error',
                           'sockets' => 0)
    expect(got.slice('ffmpeg_in', 'ffmpeg_out', 'process', 'shell', 'system', 'pipe', 'fork', 'open3', 'starter', 'tcp').values.uniq).to eq([refused])
    expect(got['file']).to be_between(1, 2) # (a sound file is read all the same)
    expect(connections).to eq(0)
  end

  it 'is what keeps them out: without it the same line reaches the synth' do
    run("M.live = true; Thread.new { M.midi_out('KRONOS') }.join(1); 1", shut: false)
    expect(connections).to eq(1)
  end

  # What the two native modules define, and one of each kind added to them.
  it 'refuses whatever the native modules define but what is named harmless, a new opener too' do
    got = run(<<~RUBY, shut: false)
      %i[FastAudio FastMIDI].each { |m| M.const_get(m).module_eval('def self.opened_tomorrow(*) = :opened; class OpenedTomorrow; end') }
      M::NoDevices.shut!
      %i[FastAudio FastMIDI].to_h { |n|
        m = M.const_get(n)
        functions = m.singleton_methods(false) | m.singleton_class.ancestors.take_while { |a| a != m.singleton_class }.flat_map { |a| a.instance_methods(false) }
        functions -= Module.instance_methods
        classes = m.constants.map { |c| m.const_get(c) }.grep(Class).reject { |c| c <= Exception }
        names = functions.map { |f| [f, -> { m.public_send(f) }] } + classes.map { |c| [c.name[/\\w+\\z/], -> { c.new }] }
        [n, names.reject { |f, _| M::NoDevices::HARMLESS[n].include?(f.to_sym) }.to_h { |f, call| [f, (call.() rescue $!.message.include?(M::NoDevices::WHY) ? 'refused' : $!.message)] }]
      }
    RUBY
    described_class::ANSWERS.each { |m, answers| answers.each_key { |f| expect(got[m.to_s].delete(f.to_s)).to eq(JSON.parse(JSON.generate(answers[f]))) } }
    expect(got['FastMIDI'].delete('Input')).to match(/Unplayed/) # (an input nobody plays)
    expect(got['FastAudio'].keys).to include('jack_open', 'Playback', 'Capture', 'JackMIDIInput', 'JackMIDIOutput', 'opened_tomorrow', 'OpenedTomorrow')
    expect(got['FastMIDI'].keys).to include('Output', 'opened_tomorrow', 'OpenedTomorrow')
    expect(got.values.flat_map(&:values).uniq).to eq(['refused'])
  end

  it 'names as harmless only what is there' do
    described_class::HARMLESS.each do |name, list|
      m = MB::Sound.const_get(name)
      expect(list - m.singleton_methods(false) - m.constants).to eq([])
    end
  end

  # Another way to a device would pass by the two modules, the sockets, and the
  # processes: say here why it opens none, or shut it in NoDevices.
  it 'knows every native way to a device' do
    ext = File.join(root, 'ext/mb/sound')
    libraries = /\bdlopen\b|RtMidi|miniaudio|\bjack_client_open\b|<jack\/|<alsa\/|snd_(?:seq|pcm|rawmidi)_open|CoreMIDI|CoreAudio|AudioToolbox|AudioUnit|IOKit|libusb|<pulse\/|<pipewire\//
    with = Dir[File.join(ext, '**/*.{c,cpp,h,rb}')].select { |f| File.read(f, encoding: 'BINARY').match?(libraries) }.map { |f| f.delete_prefix("#{ext}/")[%r{\A[^/]+}] }.uniq.sort
    expect(with - %w[include]).to eq(%w[fast_audio fast_midi])

    direct = Dir[File.join(root, '{lib,gems/mb-term/lib}/**/*.rb')].flat_map { |f|
      File.readlines(f).grep_v(/\A\s*#/).grep(%r{\bFiddle\b|\bFFI::|/dev/(?:snd|midi|dsp|input|usb|hidraw)}).map { |l| "#{f.delete_prefix("#{root}/")}: #{l.strip}" }
    }
    expect(direct).to eq([])
  end
end

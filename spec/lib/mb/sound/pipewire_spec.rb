# What forces PipeWire's quantum (pw-quantum-1): the parsers of pw-dump's
# and pw-metadata's output, fed synthesized outputs shaped like those of a
# PipeWire 1.0.5 desktop (a global clock.force-quantum of 1024, a JACK
# program forcing 1024 through an inherited PIPEWIRE_QUANTUM), and .forces
# through the process starter with fake tools on PATH: the fallback to
# pw-metadata, missing tools, and a tool that hangs.
RSpec.describe(MB::Sound::PipeWire, :aggregate_failures) do
  # A pw-dump of the desktop, cut down to the objects .forces reads (and a
  # few it skips).  As on PipeWire 1.4.2, a node's process id is on its
  # client (pipewire-docker-1 found it there on the private daemon).
  def self.dump(own_pid: 999_999)
    JSON.pretty_generate([
      { 'id' => 0, 'type' => 'PipeWire:Interface:Core', 'info' => { 'props' => { 'core.name' => 'pipewire-0' } } },
      {
        'id' => 31, 'type' => 'PipeWire:Interface:Metadata', 'props' => { 'metadata.name' => 'settings' },
        'metadata' => [
          { 'subject' => 0, 'key' => 'log.level', 'type' => '', 'value' => 2 },
          { 'subject' => 0, 'key' => 'clock.rate', 'type' => '', 'value' => 48000 },
          { 'subject' => 0, 'key' => 'clock.quantum', 'type' => '', 'value' => 400 },
          { 'subject' => 0, 'key' => 'clock.min-quantum', 'type' => '', 'value' => 128 },
          { 'subject' => 0, 'key' => 'clock.max-quantum', 'type' => '', 'value' => 400 },
          { 'subject' => 0, 'key' => 'clock.force-quantum', 'type' => '', 'value' => '1024' },
          { 'subject' => 0, 'key' => 'clock.force-rate', 'type' => '', 'value' => 0 },
        ]
      },
      {
        'id' => 32, 'type' => 'PipeWire:Interface:Metadata', 'props' => { 'metadata.name' => 'default' },
        'metadata' => [{ 'subject' => 0, 'key' => 'default.audio.sink', 'type' => 'Spa:String:JSON', 'value' => { 'name' => 'alsa_output.usb' } }]
      },
      { 'id' => 50, 'type' => 'PipeWire:Interface:Client', 'info' => { 'props' => { 'application.process.id' => 4242, 'client.name' => 'jack-keyboard' } } },
      { 'id' => 51, 'type' => 'PipeWire:Interface:Client', 'info' => { 'props' => { 'application.process.id' => own_pid, 'client.name' => 'sound' } } },
      {
        'id' => 58, 'type' => 'PipeWire:Interface:Node',
        'info' => { 'state' => 'running', 'props' => { 'node.name' => 'jack-keyboard', 'client.id' => 50, 'node.force-quantum' => 1024, 'node.force-rate' => 48000 } }
      },
      {
        'id' => 59, 'type' => 'PipeWire:Interface:Node',
        'info' => { 'state' => 'suspended', 'props' => { 'node.name' => 'alsa_output.usb', 'node.force-quantum' => 0 } }
      },
      {
        'id' => 60, 'type' => 'PipeWire:Interface:Node',
        'info' => { 'state' => 'running', 'props' => { 'node.name' => 'sound', 'client.id' => 51, 'node.force-quantum' => '256' } }
      },
      {
        'id' => 61, 'type' => 'PipeWire:Interface:Node',
        'info' => { 'state' => 'idle', 'props' => { 'client.name' => 'another synth', 'node.force-quantum' => '2048' } }
      },
    ])
  end

  METADATA = <<~TEXT
    Found "settings" metadata 31
    update: id:0 key:'log.level' value:'2' type:''
    update: id:0 key:'clock.rate' value:'48000' type:''
    update: id:0 key:'clock.allowed-rates' value:'[ 48000 ]' type:''
    update: id:0 key:'clock.quantum' value:'400' type:''
    update: id:0 key:'clock.min-quantum' value:'128' type:''
    update: id:0 key:'clock.max-quantum' value:'400' type:''
    update: id:0 key:'clock.force-quantum' value:'1024' type:''
    update: id:0 key:'clock.force-rate' value:'0' type:''
  TEXT

  SETTINGS = { 'clock.rate' => 48000, 'clock.quantum' => 400, 'clock.min-quantum' => 128, 'clock.max-quantum' => 400,
               'clock.force-quantum' => 1024, 'clock.force-rate' => 0 }.freeze

  # A folder with fake pw-dump and pw-metadata scripts (+dump+ and
  # +metadata+: their stdout, nil for missing, :fail for exit 1, :hang to
  # sleep), and the environment whose PATH is that folder alone (so a real
  # PipeWire's tools stay out; the scripts name their commands in full).
  #
  # Each script runs once here, before the examples time it: macOS checks
  # an executable file the first time it runs (about 0.3 s each in his
  # native run, 2026-12-09), longer than the 0.3 s timeouts below, so a
  # fresh :fail script read as one that didn't answer.
  def tools(dump: nil, metadata: nil, systemctl: nil)
    @tool_sets = (@tool_sets || 0) + 1
    dir = tmp_path("bin#{@tool_sets}")
    FileUtils.mkdir_p(dir)
    { 'pw-dump' => dump, 'pw-metadata' => metadata, 'systemctl' => systemctl }.each do |name, out|
      next if out.nil?
      body = case out
             when :fail then "echo disabled\nexit 1"
             when :hang then "exec #{which('sleep')} 30"
             else "exec #{which('cat')} '#{File.join(dir, "#{name}.out")}'"
             end
      File.write(File.join(dir, "#{name}.out"), out) if out.is_a?(String)
      File.write(File.join(dir, name), "#!/bin/sh\n[ -n \"$MB_SPEC_WARM\" ] && exit 0\n#{body}\n")
      File.chmod(0o755, File.join(dir, name))
      system({ 'MB_SPEC_WARM' => '1' }, File.join(dir, name), exception: true)
    end
    { 'PATH' => dir }
  end

  def which(cmd) = %w[/bin /usr/bin].map { |d| File.join(d, cmd) }.find { |p| File.executable?(p) }

  it 'reads the global settings and the forcing nodes from pw-dump, leaving out this process and nodes forcing nothing' do
    f = described_class.parse_dump(self.class.dump, exclude_pid: 999_999)
    expect(f[:source]).to eq('pw-dump')
    expect(f[:settings]).to eq(SETTINGS)
    expect(f[:nodes].map(&:to_h)).to eq([
      { name: 'jack-keyboard', force: 1024, pid: 4242, state: 'running' },
      { name: 'another synth', force: 2048, pid: nil, state: 'idle' },
    ])
    expect(described_class.parse_dump(self.class.dump, exclude_pid: nil)[:nodes].map(&:name)).to include('sound')
    expect(described_class.parse_dump('not json')).to be_nil
    expect(described_class.parse_dump('{}')).to be_nil
  end

  it "reads the global settings from pw-metadata's lines" do
    expect(described_class.parse_metadata(METADATA)).to eq(SETTINGS)
    expect(described_class.parse_metadata('Found "settings" metadata 31')).to be_nil
  end

  it "reads another process's environment from /proc where there is one" do
    skip 'no /proc' unless File.readable?("/proc/#{Process.pid}/environ")
    expect(described_class.environ(Process.pid, 'PATH')).to eq(File.binread("/proc/#{Process.pid}/environ")[/(?:\A|\0)PATH=([^\0]*)/, 1])
    expect(described_class.environ(nil, 'PATH')).to be_nil
    expect(described_class.environ(2**30, 'PATH')).to be_nil
  end

  describe '.forces' do
    it 'runs pw-dump through the process starter only' do
      expect(MB::Sound::Starter.current).not_to be_nil
      expect(Process).not_to receive(:spawn)
      allow(MB::Sound::Starter).to receive(:capture).and_call_original
      env = tools(dump: self.class.dump(own_pid: Process.pid), metadata: METADATA)
      f = described_class.forces(env: env)
      expect(f[:source]).to eq('pw-dump')
      expect(f[:settings]['clock.force-quantum']).to eq(1024)
      expect(f[:nodes].map(&:name)).to eq(['jack-keyboard', 'another synth']) # (not this process's own node)
      expect(MB::Sound::Starter).to have_received(:capture).once.with(env, 'pw-dump', err: :null, timeout: described_class::TIMEOUT)
    end

    it 'falls back to pw-metadata when pw-dump fails, hangs, or is missing' do
      expect(described_class.forces(env: tools(dump: :fail, metadata: METADATA))).to eq(settings: SETTINGS, nodes: [], source: 'pw-metadata')
      expect(described_class.forces(env: tools(metadata: METADATA))[:source]).to eq('pw-metadata')
      t = MB::U.clock_now
      expect(described_class.forces(env: tools(dump: :hang, metadata: METADATA), timeout: 0.3)[:source]).to eq('pw-metadata')
      expect(MB::U.clock_now - t).to be < 2.5
    end

    it 'finds a systemd unit known to set the global force, only when enabled' do
      allow(MB::Sound::Starter).to receive(:capture).and_call_original
      env = tools(systemctl: "enabled\n")
      expect(described_class.force_service(env: env)).to eq(['ubuntustudio-pwconfig-start.service', 'Ubuntu Studio'])
      expect(MB::Sound::Starter).to have_received(:capture).with(env, 'systemctl', '--user', 'is-enabled', 'ubuntustudio-pwconfig-start.service', err: :null, timeout: described_class::TIMEOUT)
      expect(described_class.force_service(env: tools(systemctl: :fail))).to be_nil # (is-enabled prints disabled, exits 1)
      expect(described_class.force_service(env: tools)).to be_nil
    end

    it 'gives nil, quietly, without the tools or a PipeWire to answer' do
      expect {
        expect(described_class.forces(env: tools)).to be_nil
        expect(described_class.forces(env: tools(dump: :fail, metadata: :fail))).to be_nil
        expect(described_class.forces(env: tools(dump: 'Error: failed to connect', metadata: 'failed to connect'))).to be_nil
      }.not_to output.to_stderr
    end

    # (fixes-24, the maintainer, 2026-12-06: "Keep the fallback but if this
    # happens in an interactive context let the user know what's going on
    # somehow")
    describe 'in the console (live mode)' do
      around(:each) do |ex|
        MB::Sound.live = true
        ex.run
      ensure
        MB::Sound.live = false
      end

      it 'says pw-dump timed out and pw-metadata is next, as it happens, then nothing more when pw-metadata answers' do
        env = tools(dump: :hang, metadata: METADATA)
        lines = []
        allow(MB::Sound::Internal).to receive(:device_note) { |text| lines << [text] }
        allow(MB::Sound::Starter).to receive(:capture).and_wrap_original do |m, *args, **kw|
          lines << [:run, args[1]]
          m.call(*args, **kw)
        end
        expect(described_class.forces(env: env, timeout: 0.3)[:source]).to eq('pw-metadata')
        expect(lines.map(&:first)).to eq([:run, "Audio out: reading PipeWire's state (pw-dump didn't answer in 0.3 s; trying pw-metadata)…", :run])
      end

      it 'says when both tools fail after a wait that the reasons may be incomplete, once each' do
        notes = []
        allow(MB::Sound::Internal).to receive(:device_note) { |text| notes << text }
        expect(described_class.forces(env: tools(dump: :hang, metadata: :hang), timeout: 0.3)).to be_nil
        expect(notes).to eq([
          "Audio out: reading PipeWire's state (pw-dump didn't answer in 0.3 s; trying pw-metadata)…",
          "Audio out: couldn't read PipeWire's state (pw-metadata didn't answer in 0.3 s either); the reasons that follow may be incomplete",
        ])
        notes.clear
        expect(described_class.forces(env: tools(dump: :hang, metadata: :fail), timeout: 0.3)).to be_nil
        expect(notes.last).to eq("Audio out: couldn't read PipeWire's state (pw-metadata failed too); the reasons that follow may be incomplete")
        notes.clear
        expect(described_class.forces(env: tools(dump: :fail, metadata: :hang), timeout: 0.3)).to be_nil
        expect(notes).to eq(["Audio out: couldn't read PipeWire's state (pw-metadata didn't answer in 0.3 s); the reasons that follow may be incomplete"])
      end

      it 'stays quiet when the tools fail at once' do
        expect(MB::Sound::Internal).not_to receive(:device_note)
        expect(described_class.forces(env: tools)).to be_nil
        expect(described_class.forces(env: tools(dump: :fail, metadata: :fail))).to be_nil
        expect(described_class.forces(env: tools(dump: :fail, metadata: METADATA))[:source]).to eq('pw-metadata')
      end

      it 'prints the line on stderr without a screen' do
        expect {
          described_class.forces(env: tools(dump: :hang, metadata: METADATA), timeout: 0.3)
        }.to output(/\AAudio out: reading PipeWire's state \(pw-dump didn't answer in 0\.3 s; trying pw-metadata\)…\n\z/).to_stderr
      end
    end

    it 'stays quiet about a slow tool in scripts and specs' do
      expect(MB::Sound.live?).to eq(false)
      expect {
        expect(described_class.forces(env: tools(dump: :hang, metadata: :hang), timeout: 0.3)).to be_nil
      }.not_to output.to_stderr
    end
  end
end

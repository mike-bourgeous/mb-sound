RSpec.describe(MB::Sound::MIDI::Bridge::Policy) do
  let(:bc) { MB::Sound::BControl }

  # A B-Control message with command +cmd+ (model +model+, device +device+).
  def bcontrol(cmd, *data, model: 0x14, device: 0x7F)
    [0xF0, 0x00, 0x20, 0x32, device, model, cmd, *data, 0xF7]
  end

  def line(text, index)
    bc.line_bytes(text, index: index)
  end

  # Every flag combination of the policy, and the hex prefixes that would
  # match a B-Control firmware message.
  def every_allow
    flags = described_class::FLAGS
    prefixes = ['hex:F0002032', 'hex:F00020327F14', 'hex:F00020327F1434', 'hex:F00020327F7F34', 'hex:F00020320014']
    (0..flags.length).flat_map { |n| flags.combination(n).to_a }.flat_map { |set| [set, set + prefixes] }
  end

  it 'gives each kind of message its class' do
    p = described_class.new
    expect(p.classify([0x90, 60, 100])).to eq(:channel)
    expect(p.classify([0xB3, 7, 1])).to eq(:channel)
    expect(p.classify([0xE0, 0, 64])).to eq(:channel)
    expect(p.classify([0xC0, 5])).to eq(:program)
    expect(p.classify([0xF8])).to eq(:system)
    expect(p.classify([0xFF])).to eq(:system)
    expect(p.classify([0xF2, 0, 0])).to eq(:system)
    expect(p.classify([0x90, 60])).to eq(:malformed)
    expect(p.classify([0x90, 60, 100, 0x80, 60, 0])).to eq(:malformed)
    expect(p.classify([0x3C])).to eq(:malformed)
    expect(p.classify([0xF0, 0x43, 0x10])).to eq(:malformed)
    expect(p.classify([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7])).to eq(:identity)
    expect(p.classify([0xF0, 0x7E, 0x7F, 0x09, 0x01, 0xF7])).to eq(:unknown)
    expect(p.classify([0xF0, 0x43, 0x10, 0x00, 0xF7])).to eq(:unknown)
    [:preset, 3, :all, :global, :identity, :names, :snapshot].each { |r| expect(p.classify(bc.request(r))).to eq(:read), r.inspect }
    expect(p.classify(bc.select(2))).to eq(:select)
    expect(p.classify(bcontrol(0x34, 1, 2))).to eq(:firmware)
    expect(p.classify(bcontrol(0x35, 0))).to eq(:firmware)
    expect(p.classify(bcontrol(0x02, 1))).to eq(:other) # (an identity answer)
    expect(p.classify(bcontrol(0x78, 65))).to eq(:other)
    expect(p.classify(bcontrol(0x20, 0, 0, 65, model: 0x30))).to eq(:other) # (another Behringer device)
  end

  it 'reads the sections of a chain being sent: $store, $recall, and $global lines' do
    p = described_class.new
    classes = ['$rev F1', '$preset', "  .name 'x'", '$fader 1', '  .easypar CC 1 81 0 127 absolute', '$store 3',
               '$recall 4', '$global', '  .deadtime 0', '  .txinterval 1', '$end'].each_with_index.map { |t, i| p.classify(line(t, i)) }
    expect(classes).to eq([:upload, :upload, :upload, :upload, :upload, :store, :recall, :global, :global, :global, :upload])
    # (a new chain starts outside the global section)
    expect(p.classify(line('$rev F1', 0))).to eq(:upload)
    expect(p.classify(line('  .deadtime 0', 1))).to eq(:upload)
  end

  it 'passes channel messages, identity and read requests by default, and nothing else' do
    p = described_class.new
    ok = [[0x90, 60, 1], [0xB0, 7, 1], [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7], bc.request(:global), bc.request(:snapshot), bc.request(:preset)]
    expect(ok.map { |m| p.check(m).ok }).to all(eq(true))
    no = { [0xC0, 1] => :program, [0xF8] => :system, line('$rev F1', 0) => :upload, bc.select(1) => :select,
           [0xF0, 0x43, 0x10, 0x00, 0xF7] => :unknown, bcontrol(0x78, 1) => :other, bcontrol(0x34, 1) => :firmware }
    no.each do |m, klass|
      v = p.check(m)
      expect([v.ok, v.klass]).to eq([false, klass])
      expect(v.reason).to be_a(String)
    end
    expect(p.check(line('$store 3', 0)).reason).to eq('storing into memory needs --allow upload,store on the host')
    expect(p.check([0xF0, 0x43, 0x10, 0x00, 0xF7]).reason).to match(/SysEx no reader knows \(.*\) is allowed only by its bytes: --allow hex:F04310/)
  end

  it 'allows uploads, stores, recalls, global changes, and selects only with their flags' do
    expect(described_class.new('upload').check(line('$preset', 1)).ok).to eq(true)
    expect(described_class.new('upload').check(line('$store 3', 1)).reason).to eq('storing into memory needs --allow upload,store on the host')
    expect(described_class.new('store').check(line('$store 3', 1)).ok).to eq(false) # (storing is an upload too)
    expect(described_class.new('upload,store').check(line('$store 3', 1)).ok).to eq(true)
    expect(described_class.new('upload,recall').check(line('$recall 3', 1)).ok).to eq(true)
    expect(described_class.new('upload').check(line('$global', 1)).reason).to eq('changing global settings needs --allow upload,global on the host')
    expect(described_class.new(%w[upload global]).check(line('$global', 1)).ok).to eq(true)
    expect(described_class.new('select').check(bc.select(4)).ok).to eq(true)
    expect(described_class.new('select').check([0xC2, 4]).ok).to eq(true)
    expect(described_class.new('system').check([0xFA]).ok).to eq(true)
  end

  it 'allows other SysEx only by a hex prefix, which never allows a class with a flag of its own' do
    p = described_class.new('hex:F04310')
    expect(p.check([0xF0, 0x43, 0x10, 0x4C, 0xF7]).ok).to eq(true)
    expect(p.check([0xF0, 0x43, 0x20, 0x4C, 0xF7]).ok).to eq(false)
    q = described_class.new('hex:F0002032')
    expect(q.check(bcontrol(0x78, 1)).ok).to eq(true) # (the reader's "other")
    expect(q.check(line('$preset', 1)).ok).to eq(false) # (uploads need --allow upload)
    expect(q.check(line('$store 3', 1)).ok).to eq(false)
    expect(q.check(bc.select(1)).ok).to eq(false)
    expect(described_class.new(['hex:F0 00 20 32']).allow).to eq(['hex:F0002032'])
  end

  it 'never allows firmware messages, whatever the flags' do
    messages = [0x7F, 0x14, 0x15, 0x30, 0x00].product([0x7F, 0x00, 0x05], [0x34, 0x35]).map { |model, device, cmd|
      bcontrol(cmd, 0x01, 0x02, model: model, device: device)
    }
    every_allow.each do |allow|
      p = described_class.new(allow)
      messages.each do |m|
        v = p.check(m)
        expect([v.ok, v.klass]).to eq([false, :firmware]), "#{allow.inspect}: #{m.inspect}"
        expect(v.reason).to eq('firmware messages are never sent (no flag allows them)')
      end
    end
    expect(every_allow.length).to eq(128)
  end

  it 'has no flag that allows everything or firmware, and says which flags there are' do
    %w[all everything firmware sysex any].each do |w|
      expect { described_class.new(w) }.to raise_error(ArgumentError, /no flag that allows/)
    end
    expect { described_class.new('uplaod') }.to raise_error(ArgumentError, /no such flag.*did you mean upload\?/)
    expect { described_class.new('hex:F0') }.to raise_error(ArgumentError, /no prefix allows every SysEx/)
    expect { described_class.new('hex:') }.to raise_error(ArgumentError, /in hex/)
    expect { described_class.new('hex:4310') }.to raise_error(ArgumentError, /starts with F0/)
    expect { described_class.new('hex:F00020') }.to raise_error(ArgumentError, /all three bytes/)
  end

  it 'refuses the rest of a chain once one of its lines was refused' do
    p = described_class.new('upload')
    chain = ['$rev F1', '$preset', '$global', '  .deadtime 0', '$end'].each_with_index.map { |t, i| line(t, i) }
    verdicts = chain.map { |m| p.check(m) }
    expect(verdicts.map(&:ok)).to eq([true, true, false, false, false])
    expect(verdicts[3].reason).to eq('changing global settings needs --allow upload,global on the host')
    expect(verdicts[4].reason).to eq('the rest of a chain after a refused line (changing global settings needs --allow upload,global on the host)')
    # (a new chain starts clean)
    expect(p.check(line('$rev F1', 0)).ok).to eq(true)
    expect(p.check(line('$preset', 1)).ok).to eq(true)
  end

  it 'refuses SysEx of readers without a classifier, and a classifier that raises' do
    MB::Sound::MIDI::SysEx.register(0x7D, 'spec raiser', describe: ->(_) {}, classify: ->(_b, _s) { raise 'no' })
    expect(MB::Sound::MIDI::SysEx.classify([0xF0, 0x7D, 1, 0xF7])).to eq(:unknown)
    expect(described_class.new.check([0xF0, 0x7D, 1, 0xF7]).ok).to eq(false)
  ensure
    MB::Sound::MIDI::SysEx.instance_variable_get(:@readers).delete([0x7D])
  end
end

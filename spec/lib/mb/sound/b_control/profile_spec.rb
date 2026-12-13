RSpec.describe(MB::Sound::BControl::Profile) do
  let(:profile) { described_class.new }
  let(:base) { profile.base_preset }

  it 'generates the base preset: unit keys its own, one encoder group, the hello, no $global or $store' do
    rows = base.to_bcl.lines.map(&:strip)
    expect(rows.first(10)).to eq(["$rev F1", '$preset', ".name 'mb-sound surface        '", '.snapshot off', '.request on',
                                  '.egroups 1', '.fkeys on', '.lock off', '.tx $F0 $7D $6D $62 $01 $F7', '.init'])
    expect(rows.grep(/\A\$(global|store|recall)/)).to eq([])
    expect(base.elements.map(&:label).tally.keys.length).to eq(48)
    expect(base.fader(1).rows.map(&:strip)).to eq(['$fader 1', '.easypar NRPN 16 129 0 16383 absolute/14', '.showvalue off', '.motor on', '.override move', '.keyoverride 52'])
    expect(base.encoder(8).rows.map(&:strip)).to eq(['$encoder 8', '.easypar NRPN 16 264 0 16383 absolute/14', '.showvalue off', '.mode bar',
                                                     '.resolution 2048 4096 8192 16384', '.default 0'])
    expect(base.encoder(1)[:mode]).to eq('12dot')
    expect(base.button(57).to_s).to eq('button 57: note 57, channel 16, velocity 127, toggleoff (momentary)')
    expect(base.fader(9).in_preset?).to eq(false) # (the foot controller: no output)
    expect(base.button(61).in_preset?).to eq(false) # (the foot switch)
    expect(base.elements(:button).map(&:number)).to eq([*1..8, *33..52, *57..60])
  end

  it 'reads its own text back to the same preset (no differences), and names what differs' do
    back = MB::Sound::BControl::Preset.parse(base.to_bcl)
    expect(profile.differences(back)).to eq([])
    back.encoder(3)[:mode] = 'pan'
    back.fader(2)[:keyoverride] = false
    back[:egroups] = 4
    back.button(64).note = 64
    expect(profile.differences(back)).to eq([
      '$preset .egroups: "4", want "1"', 'encoder 3 .mode: "pan", want "12dot"', 'fader 2 .keyoverride: "off", want "52"',
      'button 64: not in the base preset (button 64: note 64, channel 1, velocity 127, toggleoff (momentary))',
    ])
  end

  it 'reads what a unit dumps back as the same preset (the dump adds defaults and moves .tx)' do
    # (a dump writes each statement the way a unit does: .default on faders, values as numbers)
    text = base.to_bcl.lines.map { |l| l.include?('.override move') ? "#{l}  .default 0\n" : l }.join
    expect(profile.differences(MB::Sound::BControl::Preset.parse(text))).to eq([])
  end

  it 'turns its messages into surface input and surface output into its messages' do
    nrpn = ->(n, v) { MB::Sound::MIDI::ParamDecoder.new.decode(MB::Sound::MIDI::Event.parse_all([0xBF, 99, n >> 7, 0xBF, 98, n & 127, 0xBF, 6, v >> 7, 0xBF, 38, v & 127].pack('C*')), 1r).find { |e| e.type == :param } }
    expect(profile.decode(nrpn.(131, 16_383))).to eq([:fader3, :value, 1.0, 16_383])
    expect(profile.decode(nrpn.(264, 0))).to eq([:encoder8, :value, 0.0, 0])
    expect(profile.decode(nrpn.(140, 0))).to be_nil
    # (an encoder set to increment/decrement: a burst of Data Increments,
    # then a Decrement, each a step of STEP 14-bit units)
    dec = MB::Sound::MIDI::ParamDecoder.new
    burst = [0xBF, 99, 2, 0xBF, 98, 1, 0xBF, 96, 1, 0xBF, 96, 1, 0xBF, 96, 1, 0xBF, 97, 1]
    steps = dec.decode(MB::Sound::MIDI::Event.parse_all(burst.pack('C*')), 1r).select { |e| e.type == :param }.map { |e| profile.decode(e) }
    expect(steps).to eq([[:encoder1, :step, 128, nil]] * 3 + [[:encoder1, :step, -128, nil]])
    note = ->(*b) { MB::Sound::MIDI::Event.parse(b.pack('C*')) }
    expect(profile.decode(note.(0x9F, 52, 127))).to eq([:user4, :press, nil, 52])
    expect(profile.decode(note.(0x9F, 52, 0))).to eq([:user4, :release, nil, 52])
    expect(profile.decode(note.(0x9F, 41, 127))).to eq([:lower1, :press, nil, 41])
    expect(profile.decode(note.(0x9F, 57, 127))).to eq([:page1, :press, nil, 57])
    expect(profile.decode(note.(0x90, 57, 127))).to be_nil # (another channel)
    expect(profile.decode(MB::Sound::MIDI::Event.parse(described_class::HELLO.pack('C*')))).to eq([nil, :hello, nil, nil])
    expect(profile.drop?(note.(0xB3, 123, 0))).to eq(true) # (EDIT + EXIT's panic, any channel)
    expect(profile.drop?(note.(0xB3, 7, 0))).to eq(false)

    out = []
    fb = MB::Sound::MIDI::Feedback.new(Class.new { define_method(:write) { |m| out << m.to_a } }.new)
    profile.transmit(fb, profile.control(:encoder2), :value, 0.5)
    profile.transmit(fb, profile.control(:upper8), :led, true)
    profile.transmit(fb, profile.control(:page4), :led, false)
    expect(out).to eq([[0xBF, 99, 2], [0xBF, 98, 2], [0xBF, 6, 64], [0xBF, 38, 0], [0x9F, 40, 127], [0x9F, 60, 0]])
    expect(profile.controls.length).to eq(48)
    expect(profile.controls.select(&:led).length).to eq(24)
    expect(profile.shift).to eq(:user4)
    expect(profile.guard(8)).to be > profile.guard(1)
  end

  it 'waits long enough for a whole preset read back (the unit dumps one line about every 28 ms)' do
    link = double('link')
    lines = profile.base_preset.to_bcl.lines.map(&:chomp)
    expect(link).to receive(:request_lines).with(MB::Sound::BControl.request(:preset), timeout: satisfy { |t| t >= lines.length * 0.028 * 1.5 }).and_return(lines)
    expect(profile.differences(profile.read_preset(link))).to eq([])
  end

  it 'reads its own messages straight from the bytes, as #decode reads them as events' do
    st = {}
    raw = ->(*b) { r = profile.decode_raw(b.pack('C*'), st); r.is_a?(Array) ? r.dup : r } # (the profile reuses its Array)
    expect([raw.(0xBF, 99, 1), raw.(0xBF, 98, 3), raw.(0xBF, 6, 127)]).to eq(%i[part part part])
    expect(raw.(0xBF, 38, 127)).to eq([:fader3, :value, 1.0, 16_383])
    expect([raw.(0xBF, 96, 1), raw.(0xBF, 96, 0), raw.(0xBF, 97, 2)]).to eq([[:fader3, :step, 128, nil], [:fader3, :step, 128, nil], [:fader3, :step, -256, nil]])
    expect(raw.(0x9F, 33, 127)).to eq([:upper1, :press, nil, 33])
    expect(raw.(0x9F, 33, 0)).to eq([:upper1, :release, nil, 33])
    expect(raw.(0x90, 33, 127)).to be_nil # (another channel: the event path calls it stray)
    expect(raw.(0xBF, 7, 1)).to be_nil
  end

  it 'keeps a ring style per value kind as data, for every kind' do
    expect(described_class::RING_STYLES.keys).to match_array(MB::Sound::Surface::RingStyle::KINDS.keys)
    expect(described_class::RING_STYLES.values.uniq.length).to eq(8)
    expect(described_class.new(rings: { 3 => 'pan' }).base_preset.encoder(3)[:mode]).to eq('pan')
  end
end

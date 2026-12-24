require 'mb/sound/help'
require_relative '../../../../support/surface_side'

# Controls named by group and position, never by a device's own button
# numbers (the maintainer, 2026-12-13: "I don't know which button 44 is;
# I'd need a spatial map or names"), and the panel map.
RSpec.describe('Surface control names and the panel map') do
  let(:profile) { MB::Sound::BControl::Profile.new }
  let(:now) { [10.0] }
  let(:model) { MB::Sound::Surface::Model.new(profile.controls, shift: :user4, clock: -> { now[0] }) }
  let(:mapper) { MB::Sound::Surface::Mapper.new(model, TracksMapperSpec::Side.new, track: :bass, worker: false, clock: -> { now[0] }) }

  # Device button numbers of a B-Control (rows 33-48, user keys 49-52,
  # page keys 57-60) standing alone in text, not a measurement.
  DEVICE_NUMBER = /(?<![\d.\-:])(3[3-9]|4\d|5[0-2]|5[7-9]|60)(?![\d.]|\s?(ms|s\b|dB|Hz|%|bpm))/

  def map_of(focus, page = 0)
    mapper.focus = focus unless mapper.focus.name == focus
    mapper.page = page
    MB::Sound::Surface::PanelMap.text(mapper)
  end

  it 'names every control by group and position, the user keys from the profile\'s one table, and each uniquely' do
    c = profile.controls.to_h { |x| [x.id, x] }
    expect(c[:upper3].name).to eq('upper row 3')
    expect(c[:lower8].short).to eq('L8')
    expect(c[:page4].name).to eq('page key 4')
    expect(c[:push2].name).to eq('push 2')
    expect(c[:encoder5].short).to eq('E5')
    expect((1..4).map { |i| c[:"user#{i}"].name }).to eq(MB::Sound::BControl::Profile::USER_KEYS.values.map(&:first))
    expect(c.values.map(&:name).uniq.length).to eq(c.length)
    expect(c.values.map(&:short).uniq.length).to eq(c.length)
    expect(MB::Sound::Surface::Event.new(type: :press, control: c[:lower4]).to_s).to eq('press lower row 4')
    expect(MB::Sound::Surface::Generic.new.controls.find { |x| x.id == :upper2 }&.name).to eq('upper row 2') if MB::Sound::Surface::Generic.new.respond_to?(:controls)
  end

  it 'says each key with its role in the focus showing' do
    expect(mapper.spoken(:lower7)).to eq('lower row 7 (hold SAVE)')
    expect(mapper.spoken(:lower4)).to eq('lower row 4 (AUDITION)')
    expect(mapper.spoken(:upper8)).to eq('upper row 8 (REVERT)')
    expect(mapper.spoken(:lower8)).to eq('lower row 8 (DIM)')
    expect(mapper.spoken(:user4)).to eq('user bottom-right (SHIFT)')
    mapper.focus = :perform
    expect(mapper.spoken(:lower3)).to eq('lower row 3 (MUTE)')
    expect(mapper.spoken(:upper1)).to eq('upper row 1 (SELECT)')
    expect(mapper.spoken(:upper8)).to eq('upper row 8 (WATCH)')
  end

  it 'draws the map for DESIGN, PERFORM, and MIX' do
    # (the same picture as the pane: the page and user keys at the side,
    # as on the unit, lit ones marked; surface-hands-on-2)
    expect(map_of(:design, 1).lines.map(&:rstrip)).to eq(<<~TEXT.lines.map(&:rstrip))
      DESIGN  FILTER 1/2 (bass)

                1        2        3        4        5        6        7        8         │ page [1 SOURCE]    [●2 FILTER]
      encoders  p1       p2       p3       p4       p5       p6       p7       p8        │      [3 AMP]       [4 MOD]
      upper row REVERT   REVERT   REVERT   REVERT   REVERT   REVERT   REVERT   REVERT
      lower row PREV     NEXT     COMPARE  AUDITION REV ALL  A/B      hold SAV DIM       │ user [●FOCUS left] [FOCUS right]
      faders    p1       p2       p3       p4       p5       p6       p7       p8        │      [PLAY]        [SHIFT]
      hold a page key: its pages on the two rows (tap the lit one: the next)
      SHIFT + fader 8: the listening level  lower row 8: motors  page key 3: MOD (live cables)  page key 4: FX
    TEXT
    expect(MB::Sound::Surface::PanelMap.text(mapper, width: 80)).to include("page keys [1 SOURCE]    [●2 FILTER]\n          [3 AMP]       [4 MOD]")
    perform = map_of(:perform)
    expect(perform).to include('page [●1 MACRO A]', 'lower row MUTE', 'encoders  drums')
    mix = map_of(:mix, 1)
    expect(mix).to include('[●2 SEND A]', 'cue mix')
  end

  # (surface-hands-on-2, train 82: a kit's own tune beside its kick's on
  # one page, both "tune")
  it 'makes every label on a page different, from the knobs\' names, then by column' do
    pm = MB::Sound::Surface::PanelMap
    kit = %w[tune level tune decay punch drop drive]
    knobs = [:"kick/tune", *%w[level tune decay punch drop drive].map { |p| :"kick/kick/#{p}" }]
    expect(pm.labels(kit, 8, knobs)).to eq(['tune', 'level', 'kic tune', 'decay', 'punch', 'drop', 'drive'])
    expect(pm.labels(kit, 9, knobs)[2]).to eq('kick tune')
    # (patch params alike: unbound ones keep their marks; two knobs with
    # the same part before the name take their columns)
    expect(pm.labels(['q*', 'q*', 'cutoff'], 8, [:"pad/hp/q", :"pad/lp/q", :"pad/cutoff"])).to eq(['hp q*', 'lp q*', 'cutoff'])
    expect(pm.labels(%w[mix mix], 8, [:"pad/fx/mix", :"pad/fx/mix2"])).to eq(['1 fx mix', '2 fx mix'])
    expect(pm.labels(%w[mix mix], 8, [nil, nil])).to eq(['1 mix', '2 mix'])
  end

  it 'keeps device numbers out of what people read: help :surface, the actions, the maps, the spoken names, and the mapping errors' do
    texts = [MB::Sound::Help::TOPICS[:surface].about, *MB::Sound::Surface::Mapper::ACTIONS.values, *MB::Sound::Surface::Mapper::ROLES.values]
    %i[design perform mix].each do |f|
      texts << map_of(f)
      texts.concat(profile.controls.map { |c| mapper.spoken(c.id) })
    end
    texts << (begin; MB::Sound::Surface::Mappings.parse("focus :x do\n key 47, :save\nend\n"); rescue StandardError => e; e.message.sub('(got 47', '(got N'); end)
    found = texts.flat_map { |t| t.to_s.scan(DEVICE_NUMBER).map { |m| [m.first, t.to_s[0, 60]] } }
    expect(found).to eq([])
  end

  it 'refuses a device number for a key in a mapping, naming the positions' do
    expect { MB::Sound::Surface::Mappings.parse("focus :x do\n hold 47, :save\nend\n") }
      .to raise_error(StandardError, /keys are named by group and position: .*:lower1-:lower8.*never a device's own number \(got 47; `surface.map` shows them\)/)
    expect(MB::Sound::Surface::Mappings.parse("focus :x do\n hold :lower7, :save\nend\n").first.holds).to eq(lower7: [1, :save])
  end
end

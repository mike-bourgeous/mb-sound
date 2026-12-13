# control-names-1: what an unnamed controller is called (the maintainer:
# "If a name can be derived from context, use the derived name.  Otherwise
# use the shared name."): an explicit name:, else the context's, else the
# shared table's, else "CC n".
RSpec.describe('MIDI controller names from context', :aggregate_failures) do
  let(:s) { MB::Sound }

  it 'names a spec without a name from the shared table, "CC n" where the table has none' do
    expect(s::MIDI::ControlSpec.new(number: 74).name).to eq('Brightness')
    expect(s::MIDI::ControlSpec.new(number: 74).param.name).to eq(:brightness)
    expect(s::MIDI::ControlSpec.new(number: 3).name).to eq('CC 3')
    expect(s::MIDI::ControlSpec.new(number: 74, name: 'Cutoff').name).to eq('Cutoff')
  end

  it "names a voice's unnamed controllers as the voices do (Notes::CONTROL_NAMES)" do
    notes = s::Notes.new(s.seq(s::C4).n4.loop)
    expect(notes.cc(1).control_specs.map(&:name)).to eq(['Modulation'])
    expect(notes.cc(74).control_specs.map(&:name)).to eq(['Brightness'])
    expect(notes.cc(20).control_specs.map(&:name)).to eq(['CC 20'])
    expect(notes.cc(74, name: 'Cutoff').control_specs.map(&:name)).to eq(['Cutoff'])
  end

  it "names a transform's moving param after the transform and the parameter when it reads one unnamed controller" do
    time = s.cc(21, 0..0.03)
    stream = s.seq(s::C4).n4.loop.stream.humanize(time, velocity: s.cc(22, 0..0.4)).swing(s.cc(23, 0.5..0.7) * 0.5)
      .chance(s.cc(24, 0.3..1, name: 'Mine')).strum(s.cc(1) + s.cc(25))
    names = stream.param_control_specs.to_h { |spec| [spec.number, spec.name] }
    expect(names).to eq(21 => 'Humanize time', 22 => 'Humanize velocity', 23 => 'Swing amount', 24 => 'Mine',
                        1 => 'Mod Wheel', 25 => 'CC 25') # (two controllers in one param: their shared names)
    # (what prints and saves is unchanged: the param's own Ruby)
    expect(time.to_ruby).to eq('cc(21, 0..0.03)') # (the param itself is unchanged: what prints and saves)
    expect(time.spec.name).to eq('CC 21')
  end
end

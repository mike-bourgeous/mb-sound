# A knob line pasted again (the maintainer's note, 2026-12-23: "contradictory
# instructions; give the range once, or range: widens it?").
RSpec.describe('a knob line typed again', :aggregate_failures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, realtime: false, raise_errors: true) }

  after { session.close }

  it 'takes its range, unit, and value from the new line' do
    k = session.knob(:cross, (0.0..1.0).at(1.0))
    session.knob(:cross, (0.0..1.0).at(1.0))
    session.knob(:cross, (0.1..30.0).at(8.0))
    expect(k.spec.range).to eq(0.1..30.0)
    expect(k.spec.default).to eq(8.0)

    session.knob(:cut, (200.0.hz..4000.0.hz).at(600.0.hz))
    session.knob(:cut, (0.0..1.0).at(0.5))
    expect(session.knob(:cut).spec.range).to eq(0.0..1.0)
    session.knob(:cut, 0.25)
    expect(session.knob(:cut).spec.range).to eq(0.0..1.0)
  end
end

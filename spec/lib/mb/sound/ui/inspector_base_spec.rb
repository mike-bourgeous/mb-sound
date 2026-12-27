require_relative '../../../../support/ui_helpers'

# "I am on the cutoff line, and it still bugs me that I cannot change the base
# cutoff from there" (his note, 2026-12-26): the row of a setting that an
# envelope moves turns the knob that sets where it starts (Inspect::Bases).
RSpec.describe('The row of a setting something moves', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:pane) { ui.panes.fetch(:inspector) }
  let(:state) { { title_in_rule: true, mode: true } }

  after do
    ui::Inspect.target = nil
    @poll&.close
    @session&.close
    MB::Sound.rewind
  end

  # A track :t of +sound+ (or the voice block +voice+), playing.
  def track(sound = nil, knobs: {}, &voice)
    @session = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2), realtime: false)
    MB::Sound::Session.with_context(session: @session) do
      knobs.each { |n, r| MB::Sound.knob(n, r.begin * 2, range: r) }
      sound ? MB::Sound.track(:t, sound) : MB::Sound.track(:t) { |c| c.synth(voices: 1, &voice) }
      MB::Sound.bg :t, MB::Sound.seq(MB::Sound::A2).n4.loop
    end
    4.times { @session.process_buffer }
    @poll = ui::Poll.new(@session)
  end

  def info = @poll.call([:inspect]).first.inspector

  # Draws the pane with the +name+ row of the node with that setting picked:
  # its lines that name it.
  def draw_at(name)
    i = info.nodes.index { |n| n.params.values.key?(name) && n.section != :plumbing }
    ui::Inspect.target = { track: :t, node: i }
    slow, knobs = @poll.call([:inspect])
    values = knobs.map { |n, k| ui::KnobValue.new(name: n, value: k.value, spec: k.spec, cc: nil, learning: false, bits: nil) }
    snap = ui_fake_snapshot.with(slow: slow, knobs: values)
    state[:at] = [:param, name, i]
    state[:at_track] = :t
    grid = MB::Term::Cells.new(130, 50)
    pane.draw(ui::Canvas.new(grid, 0, 0, 130, 50), snap, state)
    grid.to_text(:none).lines.map(&:rstrip).grep(/^\s*[\d.]*\s*(#{name}|\S*#{name}) /)
  end

  def lines_of(keys) = Array(keys).flatten.grep(ui::PaneKeys::Run).map(&:line)

  it "shows the base's number and what moves it, in one row, and turns the base by arrows and a typed value" do
    track(MB::Sound::L.inst.acid)
    rows = draw_at(:cutoff).grep(/300 Hz/)
    expect(rows.length).to eq(1) # (`t/cutoff` had a row of its own below)
    expect(rows[0]).to match(/^\s*1 cutoff\s+█+\s+300 Hz\s+← acid_env\s+base t\/cutoff/)
    expect(pane.send(:picked, state)[0]).to eq(:"t/cutoff")
    asked = Array(pane.key_action(:ask, state)).grep(ui::PaneKeys::Ask)[0]
    expect(asked.prompt).to eq('turn :"t/cutoff", ')
    pane.key_action(:turn, state, 1)
    expect(state[:gesture].knob).to eq(:"t/cutoff")
    expect(state[:gesture].value).to be > 300
    n = info.selected
    expect(info.slots.pages[:filter][0].column(:"t/cutoff")).to eq(n.columns[:cutoff][1]) # (its encoder too)
  end

  it 'finds the base behind clips, sums, powers, and controllers nobody moved' do
    cut = 100.0..8000.0
    {
      ->(v) { v.hz.saw.lp4((MB::Sound.knob(:cut) * 2**(v.env(0.01, 0.1, 0, 0.1) * 3)).clip(20, 16000)) } => %i[cut],
      ->(v) { v.hz.saw.lp4(MB::Sound.knob(:cut) + v.env(0.01, 0.1, 0, 0.1) * MB::Sound.knob(:amt)) } => %i[cut],
      ->(v) { v.hz.saw.lp4((MB::Sound.knob(:cut) + v.env(0.01, 0.1, 0, 0.1) * MB::Sound.knob(:amt)) * v.brightness) } => %i[cut],
      ->(v) { v.hz.saw.lp4(MB::Sound.knob(:cut) + MB::Sound.knob(:amt) + v.env(0.01, 0.1, 0, 0.1) * 500) } => %i[cut amt],
      ->(v) { v.hz.saw.lp4(MB::Sound.knob(:cut).smooth(0.05) + v.env(0.01, 0.1, 0, 0.1) * MB::Sound.knob(:amt)) } => %i[cut],
      ->(v) { v.hz.saw.lp4((v.env(0.01, 0.1, 0, 0.1) * MB::Sound.knob(:cut) + v.velocity * MB::Sound.knob(:amt)).clip(20, 16000)) } => [],
    }.each do |voice, bases|
      track(knobs: { cut: cut, amt: cut }) { |v| voice.(v) * v.amp_env }
      lp4 = info.nodes.find { |n| n.label == 'lp4' }
      expect(lp4.bases[:cutoff] || [lp4.knob_of(:cutoff)]).to eq(bases)
      @session.close
    end
  end

  it 'starts a cutoff that follows the note at its ratio, never at the 0 a sum adds' do
    track(knobs: { amt: 100.0..8000.0 }) { |v| v.hz.saw.lp4(v.hz * 4 + v.env(0.01, 0.1, 0, 0.1) * MB::Sound.knob(:amt)) * v.amp_env }
    bases = info.nodes.find { |n| n.label == 'lp4' }.bases[:cutoff]
    expect(bases.map { |k| @session.knob_named(k).value }).to eq([4.0]).or eq([])
  end

  it "keeps the encoder's number where the base has another name" do
    track(MB::Sound::L.inst.plate_reed)
    n = info.nodes.find { |x| x.bases[:cutoff] == [:'t/tone'] }
    expect(n.columns).not_to include(:cutoff)
    expect(draw_at(:cutoff).join).to match(/^\s*1 cutoff .*base t\/tone/)
  end

  it 'says so in the row where several knobs set the base, or none does, and turns none of them' do
    cut = 100.0..8000.0
    track(knobs: { cut: cut, amt: cut }) { |v| v.hz.saw.lp4(MB::Sound.knob(:cut) + MB::Sound.knob(:amt) + v.env(0.01, 0.1, 0, 0.1) * 500) * v.amp_env }
    expect(draw_at(:cutoff).join).to include('several set its base: cut, amt')
    expect(pane.key_action(:turn, state, 1)).to eq('cutoff: several set its base: cut, amt')
    expect(pane.key_action(:ask, state)).to eq('cutoff: several set its base: cut, amt')
    @session.close

    track(knobs: { cut: cut, amt: cut }) { |v| v.hz.saw.lp4((v.env(0.01, 0.1, 0, 0.1) * MB::Sound.knob(:cut) + v.velocity * MB::Sound.knob(:amt)).clip(20, 16000)) * v.amp_env }
    expect(draw_at(:cutoff).join).to include('no base to turn, only')
    expect(pane.key_action(:turn, state, 1)).to include('no base to turn, only')
  end
end

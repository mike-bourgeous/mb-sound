require_relative '../../../../support/ui_helpers'

# The wiring pane: the inspected voice as modules that are plots, from a
# copy, redrawn when something it shows changed.
RSpec.describe('UI wiring pane', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:pr) { ui::PatchRender }
  let(:pane) { ui.panes.fetch(:wiring) }
  let(:state) { { title_in_rule: true, mode: true } }

  before do
    @session = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2), realtime: false, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.instance_eval do
        knob :cut, 2400.hz, range: 150.hz..8000.hz
        track(:saw) { |c| c.synth(voices: 2) { |v| (v.hz.saw.lp4(knob(:cut), resonance: 0.3) * v.amp_env).softclip(0.5, 1) } }
        bg :saw, seq(MB::Sound::A2).n4.loop
      end
    end
    4.times { @session.process_buffer }
    @poll = ui::Poll.new(@session)
    ui::Inspect.target = { track: :saw, node: nil }
  end

  after do
    pr.inline = true # (as ui_helpers sets it)
    ui::Inspect.target = nil
    state[:driver]&.close
    state[:chart_worker]&.close
    @poll&.close
    @session&.close
    MB::Sound.rewind
  end

  def snap = ui_fake_snapshot.with(slow: @poll.call([:inspect, :render]).first)

  def draw(w: 130, h: 40, with: snap)
    grid = MB::Term::Cells.new(w, h)
    pane.draw(ui::Canvas.new(grid, 0, 0, w, h), with, state)
    grid.to_text(:none)
  end

  def box = state[:snapshot].parts[state[:box]].name

  it 'draws the voice, moves from box to box, and opens the lens' do
    expect(draw).to include('saw', 'lp4', 'softclip', 'cutoff', 'cut 2400')
    state[:box] = state[:snapshot].index(:softclip)
    expect(pane.key_action(:step, state, :left)).to eq('times')
    expect(pane.key_action(:step, state, :left)).to eq('lp4')
    expect(pane.key_action(:step, state, :right)).to eq('times')
    pane.key_action(:step, state, :right)
    pane.key_action(:lens, state)
    expect(draw).to include('in (time runs down)')
    pane.key_action(:lens, state)
    pane.key_action(:near, state)
    expect(draw).to include('softclip', 'times').and satisfy { |t| !t.include?('lp4') }
  end

  it 'shows the picked box with its neighbors where the map does not fit' do
    draw
    state[:box] = state[:snapshot].index(:softclip)
    expect(draw(w: 40, h: 20)).to include('softclip', 'times').and satisfy { |t| !t.include?('lp4') }
    expect(draw(w: 30, h: 14)).to include('softclip')
    # (a wider pane has room for the map without its modulators)
    expect(draw(w: 60, h: 20)).to include('3 of 5 boxes', 'saw', 'lp4', 'softclip')
  end

  it "follows the inspector's row, until an arrow moves on" do
    s = snap
    row = s.inspector.nodes.index { |n| n.label.to_s.include?('lp4') }
    ui::Inspect.target = { track: :saw, node: row }
    draw
    expect(box).to eq('lp4')
    pane.key_action(:step, state, :right)
    draw
    expect(box).to eq('times')
  end

  it 'reads and draws again only when something it shows changed' do
    now = 0.0
    state[:driver] = pr::Driver.new(clock: -> { now }, worker: pr::InlineWorker.new(ui::WiringRender))
    allow(ui::WiringRender).to receive(:render).and_call_original
    allow(ui::Panes::Wiring).to receive(:picture).and_call_original
    s = snap
    3.times { draw(with: s); now += 1 }
    expect(ui::WiringRender).to have_received(:render).once
    expect(ui::Panes::Wiring).to have_received(:picture).once
    before = @session.frames_rendered
    state[:driver].again
    3.times { draw(with: s); now += 1 }
    expect(ui::WiringRender).to have_received(:render).twice
    expect(@session.frames_rendered).to eq(before) # (the live graph wasn't played)
  end

  it 'draws on workers, off the calling thread, when it is not inline' do
    pr.inline = false
    s = snap
    text = draw(with: s)
    expect(text).to include('listening...')
    who = nil
    allow(ui::Panes::Wiring).to receive(:picture).and_wrap_original { |m, *a| who = Thread.current; m.call(*a) }
    deadline = MB::U.clock_now + 20
    until text.include?('softclip') || MB::U.clock_now > deadline
      sleep 0.02
      text = draw(with: s)
    end
    expect(text).to include('softclip')
    expect(who).not_to eq(Thread.current)
  end

  it "steps safely while another voice's map is still being drawn, and says when a drawing fails" do
    draw
    old = state[:places]
    state[:snapshot] = state[:snapshot].near(0)
    state[:box] = 0
    expect(state[:places]).to equal(old)
    %i[up down left right].each { |way| expect(pane.key_action(:step, state, way)).to be_a(String) }
    allow(MB::Sound::Plot::Wiring::Map).to receive(:draw).and_raise('no room')
    expect(draw(w: 100)).to include("can't draw it: RuntimeError: no room")
  end

  it 'ends every name it cuts in an ellipsis' do
    draw
    snapshot = state[:snapshot]
    long = 'LONGNAME_' * 8
    parts = snapshot.parts.map { |p| p.with(title: "#{long}#{p.title}", name: "#{long}#{p.name}", rows: [["#{long}set", "#{long}value"]]) }
    named = snapshot.with(parts: parts)
    parts.each_index do |i|
      %i[near lens].each do |show|
        rows = ui::Panes::Wiring.picture(named, i, show, {}, 60, 20).lines(color: :none)
        cut = rows.select { |r| r.include?('LONGNAM') }
        expect(cut).not_to be_empty
        cut.each { |r| expect(r).to include('…'), "#{show} #{i}: #{r.inspect}" }
      end
    end
    strips = MB::Sound::Plot::Wiring::Strips.draw(named, 60).lines(color: :none).select { |r| r.include?('LONGNAM') }
    expect(strips.length).to eq(parts.length)
    strips.each { |r| expect(r).to include('…'), r.inspect }
  end

  it 'says why there is nothing to draw' do
    none = ui_fake_snapshot.with(slow: ui_fake_slow.with(render_source: nil))
    expect(draw(with: none)).to include('nothing to draw')
  end
end

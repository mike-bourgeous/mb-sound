# Live knobs M4 (plan.md section 2, the maintainer's picks, 2026-12-19):
# `mute`/`unmute` on a live cable's path switch the cable off and on, its
# amount kept ("a cable off, amount kept"), one undo step each, journaled
# so takes replay them; COMPARE leaves a muted cable muted, REVERT removes
# it as any live cable, `update!` keeps it muted, and `ruby :x` prints it
# as its `wire` line and a `mute` line.  Track and player names keep
# today's mute.
RSpec.describe('mute and unmute on a live cable', :aggregate_failures) do
  CABLE_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop.named(:riff)

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A Session with design :lead on the init voice playing CABLE_RIFF.
  def designed(size: 800)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size)
    @sessions << s
    run(s) { design :lead, CABLE_RIFF }
    4.times { s.process_buffer }
    s
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  it 'switches a cable off with its amount kept (it still turns), and on again, one undo step each' do
    s = designed
    run(s) { turn :"lead/filter/drive", 2.0, smooth: 0; wire :"lead/filter/drive", 1.hz.lfo, 3.db }
    k = s.knob_named(:"lead/filter/drive")
    cb = k.cable(:lfo)
    2.times { s.process_buffer }
    steps = s.undo_steps.length
    line = run(s) { mute :"lead/filter/drive/lfo" }
    expect(line).to eq('mute :"lead/filter/drive/lfo": off, amount 3 dB kept')
    expect(cb.on?).to eq(false)
    expect(cb.muted?).to eq(true)
    expect(s.undo_steps.length).to eq(steps + 1)
    expect(s.journal.changes.last.kind).to eq(:cable_on)
    expect(k.read(s.frame, 800).to_a.uniq.length).to be > 1 # (fading out over the next block)
    2.times { s.process_buffer } # (faded out: the knob reads its own value)
    expect(k.read(s.frame, 800)).to eq(k.value) # (a number: nothing moves it)

    run(s) { turn :"lead/filter/drive/lfo.amount", 6.db, smooth: 0 } # (the amount turns while muted)
    s.process_buffer
    expect(cb.amount_value).to eq(6.0)
    expect(cb.on?).to eq(false)
    expect(run(s) { mute :"lead/filter/drive/lfo" }).to include('muted already')
    expect(s.undo_steps.length).to eq(steps + 2) # (the turn; muted already is no step)

    expect(run(s) { unmute :"lead/filter/drive/lfo" }).to eq('unmute :"lead/filter/drive/lfo": on, amount 6 dB')
    expect(cb.on?).to eq(true)
    expect(cb.amount_value).to eq(6.0)
    2.times { s.process_buffer }
    expect(k.read(s.frame, 800).to_a.uniq.length).to be > 1 # (moving again)

    run(s) { undo on: :now }
    expect(cb.muted?).to eq(true)
    expect(cb.on?).to eq(false)
    run(s) { redo! on: :now }
    expect(cb.muted?).to eq(false)
    expect(cb.on?).to eq(true)
    expect(cb.amount_value).to eq(6.0)
  end

  it 'keeps a track name\'s mute, takes a String path, and names the cables there are for a wrong one' do
    s = designed
    run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
    run(s) { mute 'lead/cutoff/lfo' }
    expect(s.knob_named(:"lead/cutoff").cable(:lfo).muted?).to eq(true)
    expect(s.strip_info[:muted]).to eq([])
    run(s) { mute :lead }
    s.process_buffer
    expect(s.strip_info[:muted]).to eq([:lead])
    run(s) { unmute }
    s.process_buffer
    expect(s.strip_info[:muted]).to eq([])
    expect(s.knob_named(:"lead/cutoff").cable(:lfo).muted?).to eq(true) # (bare unmute is the players')
    expect { run(s) { mute :"lead/cutoff/env" } }.to raise_error(ArgumentError, /no cable :"lead\/cutoff\/env" \(:"lead\/cutoff" has :"lead\/cutoff\/lfo"\)/)
    expect { run(s) { unmute :"lead/cutoff/lfo", fade: 1 } }.to raise_error(ArgumentError, /fade: is for tracks/)
  end

  # Hardware test 2 of live knobs M4, note 4: `unwire :"lead/filter/drive"`
  # (a parameter whose path has two slashes) said "no parameter
  # :lead/filter".
  # (`unwire` of one with cables takes them all since his note of 2026-12-22)
  it 'says a deep parameter path is a parameter, with its cables, when mute is given one, and unwire takes them all' do
    s = designed
    expect { run(s) { unwire :"lead/filter/drive" } }.to raise_error(ArgumentError, /:"lead\/filter\/drive" is a parameter, not a cable; it has no cables/)
    run(s) { wire :"lead/filter/drive", :aftertouch, 4; wire :"lead/filter/drive", :aftertouch, 16 }
    msg = /:"lead\/filter\/drive" is a parameter, not a cable; its cables: :"lead\/filter\/drive\/aftertouch", :"lead\/filter\/drive\/aftertouch\[1\]" \(name one: unwire :"lead\/filter\/drive\/aftertouch"\)/
    expect { run(s) { mute :"lead/filter/drive" } }.to raise_error(ArgumentError, msg)
    expect(s.knob_named(:"lead/filter/drive").cables.length).to eq(2) # (nothing removed)
    run(s) { unwire :"lead/filter/drive" }
    s.process_buffer
    expect(s.knob_named(:"lead/filter/drive").cables).to be_empty
    expect { run(s) { unwire :"lead/filter/nope/lfo" } }.to raise_error(ArgumentError, /no parameter/)
  end

  it 'mutes at a launch point' do
    s = designed
    run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
    cb = s.knob_named(:"lead/cutoff").cable(:lfo)
    run(s) { mute :"lead/cutoff/lfo", on: :bar }
    expect(cb.muted?).to eq(false)
    s.process_buffer while s.transport.position < 1 && s.frame < 48000 * 3
    s.process_buffer
    expect(cb.muted?).to eq(true)
    e = s.journal.changes.find { |x| x.kind == :cable_on }
    expect(e.lands.pos).to eq(1)
  end

  # (a scheduled block runs ahead of its time: wire and unwire landed when
  # it ran, half a beat early here, and the block's unwire raised on its
  # nil result, so nothing in the block happened)
  it 'mutes, wires, and unwires from a scheduled block, where the block\'s time lands them' do
    s = designed
    run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct; wire :"lead/filter/drive", 1.hz.lfo, 0.5 }
    cb = s.knob_named(:"lead/cutoff").cable(:lfo)
    run(s) { at_bar(2) { mute :"lead/cutoff/lfo"; unwire :"lead/filter/drive/lfo"; wire :"lead/attack", 2.hz.lfo, 0.01 } }
    s.process_buffer while s.transport.position < 1 && s.frame < 48000 * 3
    expect(cb.muted?).to eq(false)
    s.process_buffer
    expect(cb.muted?).to eq(true)
    expect(s.knob_named(:"lead/filter/drive").cables).to be_empty
    expect(s.knob_named(:"lead/attack").cables.map(&:name)).to eq([:lfo])
    expect(s.journal.changes.select { |x| %i[cable_on unwire_param wire_param].include?(x.kind) }.last(3).map { |x| [x.kind, x.lands.pos] })
      .to contain_exactly([:cable_on, 1], [:unwire_param, 1], [:wire_param, 1])
  end

  it 'leaves a muted cable muted through COMPARE, also one muted while compared' do
    s = designed
    run(s) { turn :"lead/filter/drive", 2.0; wire :"lead/cutoff", 0.3.hz.lfo, 1.oct; wire :"lead/filter/drive", 1.hz.lfo, 3.db }
    a = s.knob_named(:"lead/cutoff").cable(:lfo)
    b = s.knob_named(:"lead/filter/drive").cable(:lfo)
    run(s) { mute :"lead/cutoff/lfo" }
    line = run(s) { compare :lead }
    expect(line).to include('1 edit at the definition', '1 live cable off') # (the muted one is off already)
    expect(a.on?).to eq(false)
    expect(b.on?).to eq(false)
    run(s) { mute :"lead/filter/drive/lfo" } # (while compared)
    run(s) { compare :lead }
    expect(a.on?).to eq(false)
    expect(a.muted?).to eq(true)
    expect(b.on?).to eq(false)
    expect(b.muted?).to eq(true)

    run(s) { unmute :"lead/filter/drive/lfo" }
    run(s) { compare :lead }
    run(s) { unmute :"lead/cutoff/lfo" } # (while compared: the last command wins, it plays)
    expect(a.on?).to eq(true)
    run(s) { compare :lead }
    expect(a.on?).to eq(true)
    expect(b.on?).to eq(true)
  end

  it 'reverts a muted live cable away, and update! keeps it muted' do
    s = designed
    run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct; wire :"lead/filter/drive", 1.hz.lfo, 3.db }
    run(s) { mute :"lead/cutoff/lfo" }
    expect(run(s) { revert :lead }).to include(':"lead/cutoff/lfo"', ':"lead/filter/drive/lfo"')
    expect(s.knob_named(:"lead/cutoff").cables).to be_empty
    run(s) { undo on: :now }
    cb = s.knob_named(:"lead/cutoff").cable(:lfo)
    expect(cb.muted?).to eq(true)
    run(s) { update! :lead }
    expect(cb.defined).to eq(true)
    expect(cb.muted?).to eq(true)
    expect(cb.on?).to eq(false)
    expect(run(s) { compare :lead }).to include('nothing to compare')
    expect(cb.on?).to eq(false)
  end

  it 'prints a muted live cable as its wire line and a mute line, on the panel and inside' do
    s = designed
    run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct; wire :"lead/filter/drive", 1.hz.lfo, 3.db }
    on = s.container?(:lead).to_ruby
    expect(on).to include('0.3.hz.lfo.around(param(:cutoff')
    expect(on).not_to include('mute')
    run(s) { mute :"lead/cutoff/lfo"; mute :"lead/filter/drive/lfo" }
    code = s.container?(:lead).to_ruby
    tail = code.lines(chomp: true).drop_while { |l| l != 'end' }.drop(1)
    expect(tail).to eq([
      'wire :"lead/filter/drive", 1.hz.lfo, 3.0.db', 'mute :"lead/filter/drive/lfo"',
      'wire :"lead/cutoff", 0.3.hz.lfo, 1.0.oct', 'mute :"lead/cutoff/lfo"',
    ].sort_by { |l| code.index(l) })
    expect(code).not_to include('lfo.around(param(:cutoff')
    expect(s.container?(:lead).section_ruby(:filter)).to end_with("wire :\"lead/filter/drive\", 1.hz.lfo, 3.0.db\nmute :\"lead/filter/drive/lfo\"")

    # (the printed code in a fresh session plays the cables muted again)
    s2 = designed
    run(s2) { instance_eval(code) }
    expect(s2.knob_named(:"lead/cutoff").cable(:lfo).muted?).to eq(true)
    expect(s2.knob_named(:"lead/filter/drive").cable(:lfo).muted?).to eq(true)
    expect(s2.knob_named(:"lead/filter/drive").cable(:lfo).amount_value).to eq(3.0)
  end

  it 'prints a console player\'s muted cable as its wire and mute lines' do
    allow(MB::Sound).to receive(:live?).and_return(true)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    @sessions << s
    run(s) { bg :pad, MB::Sound::C3.saw.lp4(1200).named(:f).at(-18.db) }
    2.times { s.process_buffer }
    run(s) { wire :"pad/f/cutoff", 0.25.hz.lfo, 2.oct }
    run(s) { mute :"pad/f/cutoff/lfo" }
    expect(s.container?(:pad).to_ruby).to eq("bg :pad, C3.saw.lp4(1200).named(:f).at(-18.db)\nwire :\"pad/f/cutoff\", 0.25.hz.lfo, 2.0.oct\nmute :\"pad/f/cutoff/lfo\"")
  end

  # (at the block size it was played at: a live cable takes effect from
  # the start of the block it lands in, so at another size it moves by up
  # to a block; live knobs M1a's cables, wire_param, do the same)
  it 'replays a take\'s mute and unmute where they landed' do
    lines = {
      0 => ['design :lead, CABLE_RIFF'],
      3 => ['wire :"lead/cutoff", 2.hz.lfo, 1.oct'],
      9 => ['mute :"lead/cutoff/lfo"'],
      12 => ['turn :"lead/cutoff/lfo.amount", 2.oct, smooth: 0'],
      15 => ['unmute :"lead/cutoff/lfo"'],
    }
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    b = MB::Sound::Take.console_binding
    out = []
    t = MB::Sound::Take.new(session: s)
    24.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: s) { t.line(code, b) } }
      out << s.process_buffer[0].dup
    end
    expect(s.journal.changes.count { |e| e.kind == :cable_on }).to eq(2)
    live = SpecBuffers.join(out)
    data = []
    MB::Sound.seed(1)
    t.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [800], tail: 0) { |mix| data << mix[0].dup }
    data = SpecBuffers.join(data)
    expect(live.abs.max).to be > 0.01
    expect((data[0...live.length] - live).abs.max).to be < 1e-6
  end
end

# Live cables in a saved set (GraphIO::SetWriter#wired, Session::WireText,
# GraphIO::Loader#cable_command): a set wrote a track's note wires and only
# the amount's knob of a live cable, so every cable was gone after a load.
RSpec.describe('live cables in a saved set', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    @rebuilds = MB::Sound::Plan.rebuilds
    MB::Sound::Plan.rebuilds = :next_span
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    @sessions << s
    s
  end

  def run(ses, &b)
    MB::Sound::Session.with_context(session: ses) { MB::Sound.instance_exec(&b) }
  end

  def from_the_start
    MB::Sound.rewind
    MB::Sound.seed(1)
  end

  # A session with track :lead, stopped, and what the blocks do.
  def set_up(*blocks)
    from_the_start
    s = session
    run(s) { track(:lead, events([0r, 1/16r, 48, 0.9], [1/8r, 1/16r, 60, 0.4], length: 1/4r).loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(700) * v.amp_env(0.002, 0.1, 0.2, 0.05) * 0.3 } } }
    blocks.each { |b| run(s, &b) }
    s
  end

  def text_of(ses) = run(ses) { MB::Sound::GraphIO.dump(ses.arrangement, name: 'saved') }

  def load_text(text)
    from_the_start
    s = session
    MB::Sound::GraphIO.load(text, session: s)
    s
  end

  # What a set says about cables: its wire, mute, and unwire lines, amounts'
  # knobs, variables, and comments.
  def said(text)
    text.lines(chomp: true).grep(/\A(wire|mute|unwire|lfo\d* =|knob .*\.amount|# (?!mb-sound|MB::))/)
  end

  # Every cable: its knob, name, amount, range of the amount, and mute.
  def cables(ses)
    ses.cables_to_come.map { |k, c, muted| [k.name, c.name, c.amount_value, c.amount.spec.range, muted] }.group_by(&:first).sort.to_h
  end

  def listed(ses) = cables(ses).values.flatten(1)

  def played(ses, blocks = 90)
    from_the_start
    ses.arrangement.tracks.each_key { |t| run(ses) { bg t } }
    Array.new(blocks) { ses.process_buffer.map(&:dup) }.transpose.map { |c| SpecBuffers.join(c) }
  end

  # Saves +ses+ and loads it: the text, and the loaded session, which has
  # the same cables, plays the same samples, and saves the same text.
  def expect_same(ses)
    text = text_of(ses)
    loaded = load_text(text)
    expect(cables(loaded)).to eq(cables(ses))
    expect(text_of(loaded).sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))
    a = played(ses)
    b = played(loaded)
    expect(a[0].abs.max).to be > 0.05
    expect(a.zip(b).map { |x, y| (x - y).abs.max }).to all(eq(0))
    [text, loaded]
  end

  cut = :"lead/lp4/cutoff"

  # Each kind of source, as typed and as the set says it.
  {
    ':velocity' => [-> { :velocity }, ':velocity'],
    ':key' => [-> { :key }, ':key'],
    ':aftertouch' => [-> { :aftertouch }, ':aftertouch'],
    'an LFO' => [-> { 3.hz.lfo }, '3.hz.lfo'],
    'a product' => [-> { 1.7.hz.lfo * 0.5 }, '1.7.hz.lfo * 0.5'],
    'a sum in a product' => [-> { (3.hz.lfo + 1) * 0.5.hz.lfo }, '(3.hz.lfo + 1) * 0.5.hz.lfo'],
    'a knob' => [-> { knob(:macro) * 2 }, 'macro * 2'],
    'an envelope' => [-> { env(0.1, 0.2, 0.5, 1) }, 'env(0.1, 0.2, 0.5, 1)'],
    'noise, with its seed' => [-> { 30.hz.noise }, /\A30\.hz\.noise\(seed: drawn_seed\(\d+\)\)/],
    'a length' => [-> { 2.beats.lfo }, '2.beats.hz.lfo'],
    'a filter' => [-> { 3.hz.lfo.smooth(0.1) }, '3.hz.lfo.smooth(0.1)'],
    'a bus' => [-> { bus(:lead)[0].abs }, 'bus(:lead)[0].abs'],
    'an LFO at another rate' => [-> { 3.hz.lfo.resample(44100) }, '3.hz.lfo.resample(44100)'],
  }.each do |what, (source, code)|
    it "keeps one from #{what}, and plays the same samples" do
      text = nil
      # (its own track: with containers a loop, refused as it is typed)
      if what == 'a bus' && containers?
        next expect { set_up(-> { wire cut, MB::Sound.instance_exec(&source), 1.oct }) }.to raise_error(ArgumentError, /a loop/)
      end
      check = -> { text, = expect_same(set_up(-> { knob :macro, (0..1).at(0.5) }, -> { wire cut, MB::Sound.instance_exec(&source), 1.oct })) }
      # (a bus is silent in a wire, and each line says so: wire_taps_spec)
      what == 'a bus' ? expect(&check).to(output(/\A(wire [^\n]* can't hear :lead yet: [^\n]*\n){2}\z/).to_stderr) : check.call
      line = text[/^wire :"lead\/lp4\/cutoff", (.*), 1\.0\.oct$/, 1]
      expect(line).to(code.is_a?(Regexp) ? match(code) : eq(code))
      expect(text).not_to include('.amount') # (the wire line says it)
    end
  end

  it 'keeps the order, which is heard: octaves over hertz' do
    s = set_up(-> { wire cut, 3.hz.lfo, 300; wire cut, :velocity, 1.oct; wire cut, 2.hz.lfo, -0.5.oct; wire cut, :velocity, 40 })
    text, = expect_same(s)
    expect(said(text)).to eq([
      'wire :"lead/lp4/cutoff", 3.hz.lfo, 300.0', 'wire :"lead/lp4/cutoff", :velocity, 1.0.oct',
      'wire :"lead/lp4/cutoff", 2.hz.lfo, -0.5.oct', 'wire :"lead/lp4/cutoff", :velocity, 40.0',
    ])
  end

  it 'keeps a muted cable muted, silent from the first sample' do
    s = set_up(-> { wire cut, 3.hz.lfo, 1.oct; wire cut, :velocity, 1.oct; mute :"lead/lp4/cutoff/lfo", :"lead/lp4/cutoff/velocity" })
    text, = expect_same(s)
    expect(said(text)).to eq([
      'wire :"lead/lp4/cutoff", 3.hz.lfo, 1.0.oct', 'mute :"lead/lp4/cutoff/lfo"',
      'wire :"lead/lp4/cutoff", :velocity, 1.0.oct', 'mute :"lead/lp4/cutoff/velocity"',
    ])
    expect(played(load_text(text))[0]).to eq(played(set_up)[0])
  end

  it 'keeps an LFO two cables share one LFO, and one a track or a follow reads too' do
    s = set_up(-> {
      l = 3.hz.lfo
      track(:pad, events([0r, 1/4r, 40, 0.9], length: 1/4r).loop) { |c| f = c.hz; f.saw.lp4(l * 300 + 600) * 0.1 }
      wire cut, l, 1.oct
      wire :"lead/lp4/resonance", l * 0.5, 0.2
      turn :"lead/lp4/drive", l * 0.5 + 1.5
    })
    text, loaded = expect_same(s)
    expect(text.scan('3.hz.lfo').length).to eq(1)
    expect(said(text)).to eq(['lfo = 3.hz.lfo', 'wire :"lead/lp4/cutoff", lfo, 1.0.oct', 'wire :"lead/lp4/resonance", lfo * 0.5, 0.2'])
    expect(text).to include('.lp4(lfo * 300 + 600)', 'turn :"lead/lp4/drive", lfo * 0.5 + 1.5')
    expect(text.index('lfo = ')).to be < text.index('track(:lead')
    tops = %i[cutoff resonance].map { |p| MB::Sound::GraphNode.climb_tee_tree(loaded.knob_named(:"lead/lp4/#{p}").cables[0].origin) }
    expect(tops[1].graph(include_tees: true)).to include(tops[0]) unless containers? # (the graph ends where it listens to one that a container runs)
    expect(loaded.knob_named(:"lead/lp4/resonance").cables[0].heard).to be_within(1e-3).of(loaded.knob_named(:"lead/lp4/cutoff").cables[0].heard * 0.5)
  end

  it 'names a shared LFO past a name the set has' do
    s = set_up(-> {
      l = 3.hz.lfo
      track(:pad, events([0r, 1/4r, 40, 0.9], length: 1/4r).loop.named(:lfo)) { |c| c.hz.sine * 0.1 }
      wire cut, l, 1.oct
      wire :"lead/lp4/resonance", l, 0.2
    })
    text, = expect_same(s)
    expect(text).to include('lfo2 = 3.hz.lfo', 'wire :"lead/lp4/cutoff", lfo2, 1.0.oct')
  end

  describe 'amounts' do
    it 'says a turned amount in the wire line alone' do
      s = set_up(-> { wire cut, 3.hz.lfo, 1.oct; turn :"lead/lp4/cutoff/lfo.amount", 2.oct })
      s.process_buffer
      text = text_of(s)
      expect(said(text)).to eq(['wire :"lead/lp4/cutoff", 3.hz.lfo, 2.0.oct'])
      expect(cables(load_text(text))).to eq(cables(s))
    end

    it 'saves the amount a turn waiting for its bar lands at' do
      s = set_up(-> { bg :lead; wire cut, 3.hz.lfo, 1.oct })
      s.process_buffer
      s.turn(:"lead/lp4/cutoff/lfo.amount", 2, start_time: 5r)
      expect(said(text_of(s))).to eq(['wire :"lead/lp4/cutoff", 3.hz.lfo, 2.0.oct'])
    end

    it 'gives the amount a line of its own for what the wire line can\'t say, and keeps that' do
      s = set_up(-> {
        wire cut, 3.hz.lfo, 800
        turn :"lead/lp4/cutoff/lfo.amount", 100 # (the range is still 0..800)
        wire cut, 2.hz.lfo, 1.oct
        turn :"lead/lp4/cutoff/lfo[1].amount", 0.5.hz.lfo.at(0..1)
        wire cut, 1.hz.lfo, 1.oct
        wire :"lead/lp4/cutoff/lfo[2].amount", 0.5.hz.lfo, 1
        wire cut, :velocity, 1.oct
        assign :"lead/lp4/cutoff/velocity.amount", cc: 22, input: 'keys'
      })
      s.process_buffer
      text = text_of(s)
      expect(said(text)).to eq([
        'knob :"lead/lp4/cutoff/lfo.amount", (0.0..800.0).at(100.0)',
        'knob :"lead/lp4/cutoff/lfo[1].amount", (-8.0..8.0).at(1.0), unit: "oct"',
        'knob :"lead/lp4/cutoff/lfo[2].amount", (-8.0..8.0).at(1.0), unit: "oct"',
        'knob :"lead/lp4/cutoff/velocity.amount", (-8.0..8.0).at(1.0), unit: "oct"',
        'wire :"lead/lp4/cutoff", 3.hz.lfo, 100.0', 'wire :"lead/lp4/cutoff", 2.hz.lfo, 1.0.oct',
        'wire :"lead/lp4/cutoff", 1.hz.lfo, 1.0.oct', 'wire :"lead/lp4/cutoff", :velocity, 1.0.oct',
        'wire :"lead/lp4/cutoff/lfo[2].amount", 0.5.hz.lfo, 1.0',
      ])
      expect(text).to include('turn :"lead/lp4/cutoff/lfo[1].amount", 0.5.hz.lfo.at(0..1)')
      loaded = load_text(text)
      expect(listed(loaded).map { |c| c.values_at(0, 1, 3) }).to match_array(listed(s).map { |c| c.values_at(0, 1, 3) })
      expect(loaded.knob_named(:"lead/lp4/cutoff/lfo[1].amount").follow_source).not_to be_nil
    end
  end

  describe 'names' do
    gap = -> { wire :"lead/lp4/drive", :key, 1; wire :"lead/lp4/drive", :key, 2; wire :"lead/lp4/drive", :key, 3; unwire :"lead/lp4/drive/key" }

    it 'counts cables left by an unwire from the first again' do
      s = set_up(gap)
      text = text_of(s)
      expect(said(text)).to eq(['wire :"lead/lp4/drive", :key, 2.0', 'wire :"lead/lp4/drive", :key, 3.0'])
      loaded = load_text(text)
      expect(listed(loaded).map { |c| c[1] }).to eq(%i[key key[1]])
      a, b = [s, loaded].map { |x| played(x) }
      expect((a[0] - b[0]).abs.max).to eq(0)
    end

    it 'keeps a name something else in the set says' do
      s = set_up(gap, -> { scene :up, lead: :on, 'lead/lp4/drive/key[2].amount': 1.5 })
      text, = expect_same(s)
      expect(said(text)).to eq([
        'knob :"lead/lp4/drive/key[2].amount", (0.0..3.0).at(3.0)',
        '# (:"lead/lp4/drive/key": wired for now and unwired below, so the next is :"lead/lp4/drive/key[1]", a name this set uses)',
        'wire :"lead/lp4/drive", :key, 2.0', 'wire :"lead/lp4/drive", :key, 2.0',
        'wire :"lead/lp4/drive", :key, 3.0', 'unwire :"lead/lp4/drive/key"',
      ])
    end

    it 'keeps them where the set says the free name of a cable that is gone' do
      s = set_up(-> { wire :"lead/lp4/drive", :key, 1; wire :"lead/lp4/drive", :key, 2; unwire :"lead/lp4/drive/key" },
                 -> { scene :up, lead: :on, 'lead/lp4/drive/key.amount': 0.5 })
      text = text_of(s)
      expect(cables(load_text(text))).to eq(cables(s))
      expect(text).to include('unwire :"lead/lp4/drive/key"')
    end

    it 'leaves out the amount of a cable that is gone' do
      s = set_up(-> { wire :"lead/lp4/drive", :key, 1; unwire :"lead/lp4/drive/key" })
      expect(said(text_of(s))).to be_empty
    end

    it 'keeps them where the first of a word was wired again after the others' do
      s = set_up(gap, -> { wire :"lead/lp4/drive", :key, 4; mute :"lead/lp4/drive/key"; scene :up, lead: :on, 'lead/lp4/drive/key[1].amount': 1.5 })
      text, = expect_same(s)
      expect(said(text).last(6)).to eq([
        'wire :"lead/lp4/drive", :key, 4.0', 'wire :"lead/lp4/drive", :key, 2.0', 'wire :"lead/lp4/drive", :key, 3.0',
        'unwire :"lead/lp4/drive/key"', 'wire :"lead/lp4/drive", :key, 4.0', 'mute :"lead/lp4/drive/key"',
      ])
    end
  end

  it 'keeps cables on several tracks, a level, an amount, and a session knob' do
    s = set_up(-> {
      knob :width, (0.0..1.0).at(0.3)
      track(:bass, events([0r, 1/4r, 36, 0.9], length: 1/4r).loop, MB::Sound::L.inst.init)
      level :lead, -6.db
      wire :"lead/level", 3.hz.lfo, 3.db
      wire :"bass/cutoff", :velocity, 1.oct
      wire :"bass/filter/drive", 2.hz.lfo, 2
      wire :width, 1.hz.lfo, 0.2
    })
    text, = expect_same(s)
    expect(said(text)).to contain_exactly(
      'wire :"lead/level", 3.hz.lfo, 3.0.db', 'wire :"bass/cutoff", :velocity, 1.0.oct', 'wire :"bass/filter/drive", 2.hz.lfo, 2.0', 'wire :width, 1.hz.lfo, 0.2',
    )
  end

  it 'saves one update! wrote once; COMPARE, REVERT, unwire, and undo work on it after a load' do
    s = set_up(-> { wire cut, 3.hz.lfo, 1.oct; update! :lead })
    text, loaded = expect_same(s)
    expect(said(text)).to eq(['wire :"lead/lp4/cutoff", 3.hz.lfo, 1.0.oct'])
    c = loaded.knob_named(cut).cables[0]
    expect(loaded.compare_sound(:lead)).to include('1 live cable off')
    expect(c.on?).to be(false)
    loaded.compare_sound(:lead)
    expect(c.on?).to be(true)
    run(loaded) { unwire :"lead/lp4/cutoff/lfo" }
    expect(cables(loaded)).to be_empty
    run(loaded) { undo }
    expect(cables(loaded).length).to eq(1)
    expect(loaded.revert_sound(:lead)).to include('unwired')
    expect(cables(loaded)).to be_empty
  end

  it 'keeps the cables of a unison\'s copies, one LFO for all' do
    s = set_up(-> {
      track(:lead, events([0r, 1/8r, 48, 0.9], length: 1/4r).loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.unison(3) { |p, i| p.saw.lp4(600 + i * 300) } * v.amp_env(0.002, 0.1, 0.4, 0.05) * 0.3 } }
      bg :lead
    })
    2.times { s.process_buffer }
    run(s) { wire :"lead/unison/lp4/cutoff", 3.hz.lfo, 1.oct }
    text = text_of(s)
    expect(said(text)).to eq(['lfo = 3.hz.lfo', *%w[lp4 lp4[1] lp4[2]].map { |n| "wire :\"lead/#{n}/cutoff\", lfo, 1.0.oct" }])
    expect(cables(load_text(text))).to eq(cables(s))
  end

  it 'saves the cables of the instrument given last, while the one heard has its own' do
    s = set_up(-> { track(:lead, MB::Sound::L.inst.acid); bg :lead; wire :"lead/cutoff", 3.hz.lfo, 1.oct })
    2.times { s.process_buffer }
    run(s) { track(:lead, MB::Sound::L.inst.house_bass); bg :lead, on: :bar }
    expect(s.sound_waiting?(:lead)).to be(true)
    expect(said(text_of(s))).to be_empty
    run(s) { wire :"lead/cutoff", 0.5.hz.lfo, 2.oct }
    text = text_of(s)
    expect(said(text)).to eq(['wire :"lead/cutoff", 0.5.hz.lfo, 2.0.oct'])
    run(s) { MB::Sound::GraphIO.load(text) }
    expect(cables(s)[:"lead/cutoff"].map { |c| c[1..2] }).to eq([[:lfo, 2.0]])
    expect(s.heard_view { s.knob_named(:"lead/cutoff").cables.map { |c| [c.name, c.amount_value] } }).to eq([[:lfo, 1.0]])
  end

  it 'leaves the cables of a track out with it' do
    made = eval('->(x) { x }') # rubocop:disable Style/EvalWithLocation
    s = set_up(-> {
      track(:bad, events([0r, 1/4r, 40, 0.9], length: 1/4r).loop) { |c| c.hz.saw.lp4(900).proc(&made) * 0.1 }
      l = 3.hz.lfo
      wire cut, l, 1.oct
      wire :"bad/lp4/cutoff", l, 1.oct
    })
    text = run(s) { MB::Sound::GraphIO::SetWriter.new(s.arrangement, name: 'saved', leave_out: true).to_s }
    expect(said(text)).to include('wire :"lead/lp4/cutoff", 3.hz.lfo, 1.0.oct').and(satisfy { |l| l.grep(/\Awire/).length == 1 })
    expect(cables(load_text(text)).keys).to eq([cut])
  end

  it 'saves one COMPARE has off as on' do
    s = set_up(-> { wire cut, 3.hz.lfo, 1.oct; compare :lead })
    expect(said(text_of(s))).to eq(['wire :"lead/lp4/cutoff", 3.hz.lfo, 1.0.oct'])
  end

  it 'saves the cables as the changes waiting for their bar leave them' do
    s = set_up(-> { bg :lead }, -> { wire cut, :velocity, 1.oct })
    s.process_buffer
    lines = -> { said(text_of(s)).map { |l| l.sub(':"lead/lp4/cutoff', '') } }
    run(s) { s.wire_param(cut, 3.hz.lfo, 1.oct, start_time: 5r) }
    both = ['wire ", :velocity, 1.0.oct', 'wire ", 3.hz.lfo, 1.0.oct']
    expect(lines.()).to eq(both)
    s.cable_on(:"lead/lp4/cutoff/lfo", false, start_time: 6r)
    expect(lines.()).to eq([*both, 'mute /lfo"'])
    s.unwire_param(:"lead/lp4/cutoff/velocity", start_time: 7r)
    expect(lines.()).to eq([both[1], 'mute /lfo"'])
    run(s) { undo }
    expect(lines.()).to eq([*both, 'mute /lfo"'])
    2.times { run(s) { undo } }
    expect(lines.()).to eq([both[0]])
    run(s) { redo! }
    expect(lines.()).to eq(both)
  end

  it 'loads inside a scheduled block with a place kept for a name that is wired again' do
    s = set_up(-> { wire :"lead/lp4/drive", :key, 1; wire :"lead/lp4/drive", :key, 2; unwire :"lead/lp4/drive/key"; wire :"lead/lp4/drive", :key, 3 },
               -> { mute :"lead/lp4/drive/key"; assign :"lead/lp4/drive/key[1].amount", cc: 22, input: 'keys' })
    text = text_of(s)
    expect(text).to include('unwire :"lead/lp4/drive/key"')
    from_the_start
    b = session
    run(b) { bg :drone, 100.hz.sine.at(-30.db) }
    b.process_buffer
    run(b) { after(1) { MB::Sound::GraphIO.load(text) } }
    420.times { b.process_buffer }
    expect(cables(b)).to eq(cables(s))
  end

  it 'gives a cable its amount back when a set loaded at a bar, which wires that name twice, is undone' do
    drive = :"lead/lp4/drive"
    saved = set_up(-> { wire drive, :key, 1; wire drive, :key, 2; unwire :"#{drive}/key"; wire drive, :key, 3 }, -> { scene :up, lead: :on, "#{drive}/key[1].amount": 1.5 })
    path = tmp_path('twice.mbg.rb')
    File.write(path, text_of(saved))
    expect(File.read(path).scan(/^wire .*:key/).length).to eq(3)
    s = set_up(-> { bg :lead }, -> { wire drive, :key, -1 })
    3.times { s.process_buffer }
    run(s) { at_bar(2) { preset path } }
    470.times { s.process_buffer }
    expect(s.knob_named(drive).cables.map(&:amount_value)).to contain_exactly(2.0, 3.0)
    run(s) { undo 1, on: :now }
    5.times { s.process_buffer }
    expect(s.knob_named(drive).cables.map { |c| [c.name, c.amount_value] }).to eq([[:key, -1.0]])
  end

  it 'loads inside a scheduled block, at its bar' do
    s = set_up(-> { wire :"lead/lp4/drive", :key, 1; wire :"lead/lp4/drive", :key, 2; unwire :"lead/lp4/drive/key" },
               -> { scene :up, lead: :on, 'lead/lp4/drive/key[1].amount': 1.5 },
               -> { wire cut, 3.hz.lfo, 800; turn :"lead/lp4/cutoff/lfo.amount", 100; mute :"lead/lp4/cutoff/lfo" })
    text = text_of(s)
    from_the_start
    b = session
    run(b) { bg :drone, 100.hz.sine.at(-30.db) }
    b.process_buffer
    run(b) { after(1) { MB::Sound::GraphIO.load(text) } }
    420.times { b.process_buffer }
    expect(cables(b)).to eq(cables(s))
  end

  # Random lines of a session, then a save and a load.  Where names count from
  # the first again, only the order, amounts, and mutes are the same.
  it 'keeps whatever wire, unwire, mute, turn, scene, and undo leave' do
    slow_tier([*1..40], keep: 4).each do |seed|
      r = Random.new(seed)
      to = [cut, :"lead/lp4/drive", :"lead/lp4/resonance"]
      amounts = { cut => [1.oct, -0.5.oct, 300], to[1] => [1, 3], to[2] => [0.1, -0.05] }
      shared = 3.hz.lfo
      lines = []
      s = set_up(-> { bg :lead })
      14.times do
        have = s.cables_to_come.map { |k, c, _| :"#{k.name}/#{c.name}" }
        k = to.sample(random: r)
        case r.rand(9)
        when 0..3
          source = [:velocity, :key, shared, shared * 0.5, 2.hz.lfo].sample(random: r)
          amount = amounts[k].sample(random: r)
          lines << "wire #{k.inspect}, #{source.is_a?(Symbol) ? source.inspect : source.graph_node_name}, #{amount}"
          run(s) { wire k, source, amount }
        when 4, 5 then (c = have.sample(random: r)) && (lines << "unwire #{c.inspect}") && run(s) { unwire c }
        when 6 then (c = have.sample(random: r)) && (lines << "mute #{c.inspect}") && run(s) { mute c }
        when 7
          c = have.sample(random: r) or next
          lines << (r.rand < 0.5 ? "scene naming #{c.inspect}" : "undo")
          lines.last == 'undo' ? run(s) { undo } : run(s) { scene :up, lead: :on, "#{c}.amount": 0.5 }
        else 2.times { s.process_buffer }
        end
      end
      why = "seed #{seed}: #{lines.join('; ')}"
      text = text_of(s)
      loaded = load_text(text)
      s.process_buffer # (what is about to land has)
      plain = ->(x) { cables(x).transform_values { |l| l.map { |c| [c[1][/\A\w+/], c[2], c[4]] } } }
      expect(plain.(loaded)).to eq(plain.(s)), why
      # (where the scene names one, its knob's keep their names)
      said = text.scan(/"([^" ]+)\/[^\/" ]+\.amount": 0\.5/).flatten.map(&:to_sym)
      expect(cables(loaded).slice(*said)).to eq(cables(s).slice(*said)), why
      expect(text.scan('3.hz.lfo').length).to be <= 1, why unless text.include?('unwire')
      expect(cables(load_text(text_of(loaded)))).to eq(cables(loaded)), why
    end
  end

  it 'loads again into a session that has its cables, with one of each' do
    s = set_up(-> { wire cut, 3.hz.lfo, 1.oct; mute :"lead/lp4/cutoff/lfo"; wire cut, :velocity, 1.oct; wire :"lead/lp4/drive", :key, 2 })
    text = text_of(s)
    run(s) { bg :lead; wire cut, 1.hz.lfo, 2.oct; wire :"lead/lp4/resonance", 1.hz.lfo, 0.1 }
    s.process_buffer
    run(s) { MB::Sound::GraphIO.load(text) }
    # (a knob the set wires has the set's cables; another keeps its own)
    want = cables(load_text(text)).merge(:"lead/lp4/resonance" => [[:"lead/lp4/resonance", :lfo, 0.1, 0.0..1.0, false]])
    expect(cables(s)).to eq(want.sort.to_h)
    3.times { s.process_buffer }
    run(s) { after(1) { MB::Sound::GraphIO.load(text) } }
    780.times { s.process_buffer }
    expect(cables(s)).to eq(want.sort.to_h)
  end

  describe 'loaded over cables of the session' do
    text = nil
    names = ->(s) { s.knob_named(cut).cables.map { |c| [c.name, c.amount_value, c.muted?] } }
    set = [[:lfo, 1.0, true], [:"lfo[1]", 0.5, false]]

    before do
      text = text_of(set_up(-> { wire cut, 3.hz.lfo, 1.oct; wire cut, 5.hz.lfo, 0.5.oct; mute :"lead/lp4/cutoff/lfo" }))
      @s = set_up(-> { bg :lead; wire cut, 7.hz.lfo, 2.oct; wire cut, :key, 1.oct })
      @s.process_buffer
    end

    it 'has the set\'s, two of one word too, each time' do
      3.times do
        run(@s) { MB::Sound::GraphIO.load(text) }
        @s.process_buffer
        expect(names.(@s)).to eq(set)
      end
    end

    it 'undoes line by line to the session\'s, and back' do
      run(@s) { MB::Sound::GraphIO.load(text) }
      @s.process_buffer
      run(@s) { undo 3, on: :now }
      @s.process_buffer
      expect(names.(@s)).to eq([[:lfo, 2.0, false], [:key, 1.0, false]])
      run(@s) { redo! 3, on: :now }
      @s.process_buffer
      expect(names.(@s)).to eq(set)
    end

    it 'has the set\'s where a wire, a mute, or an unwire of the session\'s waits for a bar' do
      s = @s
      run(s) {
        s.wire_param(cut, 9.hz.lfo, 2.oct, start_time: 1r)
        s.cable_on(:"lead/lp4/cutoff/key", false, start_time: 1r)
        s.unwire_param(:"lead/lp4/cutoff/lfo", start_time: 1r)
      }
      run(@s) { MB::Sound::GraphIO.load(text) }
      expect(said(text_of(@s)).length).to eq(3)
      400.times { @s.process_buffer }
      expect(names.(@s)).to eq(set)
    end
  end

  it 'saves a cable another one\'s waiting unwire or mute isn\'t about' do
    s = set_up(-> { bg :lead; wire cut, 7.hz.lfo, 2.oct })
    s.process_buffer
    s.cable_on(:"lead/lp4/cutoff/lfo", false, start_time: 4r)
    s.unwire_param(:"lead/lp4/cutoff/lfo", start_time: 5r)
    run(s) { unwire :"lead/lp4/cutoff/lfo"; wire cut, 3.hz.lfo, 1.oct }
    expect(said(text_of(s))).to eq(['wire :"lead/lp4/cutoff", 3.hz.lfo, 1.0.oct'])
  end

  it 'loads a source that reads a knob without a line of its own: an amount, a parameter, a level' do
    s = set_up(-> {
      track(:bass, events([0r, 1/4r, 36, 0.9], length: 1/4r).loop, MB::Sound::L.inst.init)
      wire cut, 3.hz.lfo, 1.oct
      wire :"lead/lp4/resonance", 2.hz.lfo * knob(:"lead/lp4/cutoff/lfo.amount"), 0.1
      wire cut, knob(:"lead/lp4/resonance"), 0.5.oct
      wire :"bass/cutoff", knob(:"bass/filter/drive").smooth(0.1), 0.1.oct
      wire :"bass/resonance", knob(:"lead/lp4/drive") * 0.1, 0.1
      level :lead, -6.db
      wire :"bass/fenv", knob(:"lead/level") * 0.5, 0.1
    })
    text, = expect_same(s)
    expect(text).to include('wire :"lead/lp4/cutoff", knob(:"lead/lp4/resonance"), 0.5.oct', 'knob :"bass/filter/drive"', 'knob :"lead/lp4/cutoff/lfo.amount"')
  end

  describe 'a cable whose bar is to come' do
    waiting = -> { wire cut, 3.hz.lfo, 1.oct }

    it 'is muted and unwired from its bar on, not before, where it isn\'t there' do
      s = set_up(-> { bg :lead })
      s.process_buffer
      run(s) { s.wire_param(cut, 3.hz.lfo, 1.oct, start_time: 3r) }
      expect { run(s) { unwire :"lead/lp4/cutoff/lfo" } }.to raise_error(ArgumentError, /no cable/)
      expect { run(s) { mute :"lead/lp4/cutoff/lfo" } }.to raise_error(ArgumentError, /no cable/)
      expect { s.unwire_param(:"lead/lp4/cutoff/lfo", start_time: 2r) }.to raise_error(ArgumentError, /no cable/)
      s.cable_on(:"lead/lp4/cutoff/lfo", false, start_time: 3r)
      expect(cables(s).values.flatten(1).map(&:last)).to eq([true])
      s.unwire_param(:"lead/lp4/cutoff/lfo", start_time: 4r)
      expect(cables(s)).to be_empty
    end

    it 'is wired and muted by one block' do
      s = set_up(-> { bg :lead; at_bar(2) { instance_exec(&waiting); mute :"lead/lp4/cutoff/lfo" } })
      400.times { s.process_buffer }
      expect(s.knob_named(cut).cables.map { |c| [c.name, c.muted?] }).to eq([[:lfo, true]])
    end
  end

  it 'fades a cable in that loaded muted, as one muted while it played' do
    s = load_text(text_of(set_up(-> { wire cut, 3.hz.lfo, 1.oct; mute :"lead/lp4/cutoff/lfo" })))
    run(s) { bg :lead }
    3.times { s.process_buffer }
    c = s.knob_named(cut).cables[0]
    expect(c.active?).to be(false)
    run(s) { unmute :"lead/lp4/cutoff/lfo" }
    expect(c.fading?).to be(true)
    s.process_buffer
    expect(c.fading?).to be(false)
  end

  describe 'what a set can\'t hold' do
    it 'says a source without Ruby in a comment and a warning, and loads the rest' do
      made = eval('->(x) { x }') # rubocop:disable Style/EvalWithLocation
      s = set_up(-> { wire cut, 3.hz.lfo.proc(&made), 1.oct; wire cut, :velocity, 1.oct })
      text = nil
      expect { text = text_of(s) }.to output(/cable :"lead\/lp4\/cutoff\/proc" isn't saved: its source has no Ruby a set can load/).to_stderr
      expect(text).to match(/^# WARNING\(graph-io\): cable :"lead\/lp4\/cutoff\/proc" isn't saved/)
      expect(text).to match(/^# wire :"lead\/lp4\/cutoff", \.\.\., 1\.0\.oct \(:"lead\/lp4\/cutoff\/proc": .*source wasn't found\)$/)
      expect(listed(load_text(text)).map { |c| c[1] }).to eq([:velocity])
    end

    it 'says one a set document may not run' do
      s = set_up(-> { wire cut, 3.hz.lfo.proc { |x| x.map { |v| v.round(1) } }, 1.oct })
      text = nil
      expect { text = text_of(s) }.to output(/set documents can't load it/).to_stderr
      expect(cables(load_text(text))).to be_empty
    end

    it 'says one on a console player, which sets don\'t save' do
      allow(MB::Sound).to receive(:live?).and_return(true)
      s = set_up(-> { bg :wah, 110.hz.saw.lp4(800) }, -> { wire :"wah/lp4/cutoff", 3.hz.lfo, 1.oct })
      text = nil
      expect { text = text_of(s) }.to output(/cable :"wah\/lp4\/cutoff\/lfo" is on :wah, a player/).to_stderr
      expect(text).not_to match(/^wire/)
      load_text(text)
    end

    it 'says a block that has yet to run and wires one' do
      s = set_up(-> {
        bg :lead
        MB::Sound.module_eval('at_bar(3) { [1].each { wire :"lead/lp4/cutoff", 3.hz.lfo, 1.oct } }') # (as typed: no file to read)
        at_bar(4) { turn :"lead/lp4/cutoff", 900 }
      })
      text = nil
      expect { text = text_of(s) }.to output(/\A.*at_bar 3 has yet to run and wires something then.*\n\z/).to_stderr
      expect(text).not_to include('at_bar 4')
    end

    it 'refuses mute and unwire of anything but a cable' do
      ['mute :lead', 'unwire :lead', 'unwire', 'mute :"lead/lp4/cutoff/lfo", fade: 2'].each do |line|
        expect { load_text("#{text_of(set_up)}\n#{line}\n") }.to raise_error(MB::Sound::GraphIO::LoadError, /is about a live cable/)
      end
    end

    it 'loads the rest when a cable\'s parameter is gone, and says so' do
      text = "#{text_of(set_up)}\nwire :\"lead/lp4/wobble\", 3.hz.lfo, 1.0\nwire :\"lead/lp4/cutoff\", 3.hz.lfo, 1.0.oct\n"
      s = load_text(text)
      expect(s.container?(:lead).mismatches.map(&:to_s)).to include(match(/wire line names no knob of the sound: not applied/))
      expect(listed(s).map { |c| c[1] }).to eq([:lfo])
    end

    it 'loads the rest when a cable\'s line can\'t be made, and names the line, live and in a script' do
      text = "#{text_of(set_up)}\nwire :\"lead/lp4/cutoff\", :wobble, 1.0\nwire :\"lead/lp4/cutoff\", 3.hz.lfo, 1.0.oct\n"
      line = text.lines.index { |l| l.include?('wobble') } + 1
      [false, true].each do |live|
        allow(MB::Sound).to receive(:live?).and_return(live)
        s = nil
        expect { s = load_text(text) }.to output(/:#{line}: wire raised .*no source is called :wobble/).to_stderr
        expect(listed(s).map { |c| c[1] }).to eq([:lfo])
      end
    end

    # (a track's own code keeps its knobs as it is typed again)
    it 'says a per-note cable whose knob no voice reads itself any more, and saves it once one does' do
      code = ->(&cut) { -> { track(:lead, events([0r, 1/16r, 48, 0.9], length: 1/4r).loop) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(cut.(param(:cutoff, (100.0..9000.0).at(900.0)))) * v.amp_env(0.01, 0.1, 0.5, 0.1) } } } }
      plain = code.(&:itself)
      # (arithmetic takes a cable, a block of Ruby doesn't)
      sums = code.() { |c| c.proc { |v| v * 0.5 + 100 } }
      s = set_up(plain, -> { wire :"lead/cutoff", :velocity, 0.3; wire :"lead/cutoff", 3.hz.lfo, 1.oct })
      line = 'wire :"lead/cutoff", :velocity, 0.3'
      expect(text_of(s)).to include("\n#{line}\n")
      run(s, &sums)
      text = nil
      expect { text = text_of(s) }.to output(/cable :"lead\/cutoff\/velocity" isn't saved: no voice of :lead reads :"lead\/cutoff" directly/).to_stderr
      expect(text).to match(/^# #{Regexp.escape(line)} \(/)
      expect { expect(listed(load_text(text)).map { |c| c[1] }).to eq([:lfo]) }.not_to output.to_stderr
      run(s) { undo on: :now }
      expect(text_of(s)).to include("\n#{line}\n")
      run(s, &sums)
      run(s, &plain)
      expect { text = text_of(s) }.not_to output.to_stderr
      expect(listed(load_text(text)).map { |c| c[1] }).to eq(%i[velocity lfo])
    end
  end

  it 'loads a set saved before cables were kept as it did: the amount\'s knob, and no cable' do
    old = text_of(set_up).sub(/^graph .*\n/) { |l| "#{l}knob :\"lead/lp4/cutoff/lfo.amount\", (-8.0..8.0).at(1.0), unit: \"oct\"\n" }
    s = load_text(old)
    expect(cables(s)).to be_empty
    expect(s.knob_named(:"lead/lp4/cutoff/lfo.amount").target).to eq(1.0)
    expect(played(s)[0]).to eq(played(set_up)[0])
  end

  describe 'ruby :lead' do
    def printed(ses)
      out = StringIO.new
      was = $stdout
      $stdout = out
      run(ses) { ruby :lead }
      out.string
    ensure
      $stdout = was
    end

    it 'writes a cable around a param with its source in parentheses, and a shared LFO once' do
      from_the_start
      s = session
      run(s) {
        track(:lead, seq(MB::Sound::C3, MB::Sound::E3).n8.loop) { |m|
          cutoff = param(:cutoff, (100.0..9000.0).at(900.0))
          m.hz.saw.lp4(cutoff)
        }
        l = 1.7.hz.lfo
        wire :"lead/cutoff", l * 0.5, 1.oct
        wire :"lead/lp4/resonance", l, 0.1
      }
      code = printed(s)
      expect(code).to include("lfo = 1.7.hz.lfo\n", 'cutoff = (lfo * 0.5).around(param(', "wire :\"lead/lp4/resonance\", lfo, 0.1\n")
      expect(code.scan('1.7.hz.lfo').length).to eq(1)
      b = session
      MB::Sound::Session.with_context(session: b) { MB::Sound.module_eval(code) }
      riff = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop
      run(b) { bg :lead, riff }
      run(s) { bg :lead, riff }
      a, c = [s, b].map { |x| from_the_start; SpecBuffers.join(Array.new(60) { x.process_buffer[0].dup }) }
      expect(a.abs.max).to be > 0.05
      expect((a - c).abs.max).to eq(0)
    end

    it 'prints a library track\'s cables after its line' do
      from_the_start
      s = session
      run(s) { track(:lead, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init); wire :"lead/cutoff", 3.hz.lfo, 1.oct; mute :"lead/cutoff/lfo" }
      expect(printed(s)).to end_with("wire :\"lead/cutoff\", 3.hz.lfo, 1.0.oct\nmute :\"lead/cutoff/lfo\"\n")
    end
  end
end

# K40's second adversarial review (knobs fixes 3, review-2.md): each
# finding taken here replayed as an example that failed before its fix.
RSpec.describe('inner knob identity (K40): review 2', :aggregate_failures) do
  R2_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)

  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after do
    @sessions&.each(&:close)
    MB::Sound.rewind
  end

  def session(channels: 1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: channels, sleep: false), realtime: false, buffer_size: 512, channels: channels)
    (@sessions ||= []) << s
    s
  end

  def run(s, blocks = 4, &block)
    MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) } if block
    blocks.times { s.process_buffer }
  end

  def load(text)
    s = session
    MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s) }
    4.times { s.process_buffer }
    s
  end

  def dump(s) = MB::Sound::GraphIO.dump(s.arrangement, name: 'r2')

  # +text+ as format 36 wrote it: no written:, and each new path of
  # +renames+ ({ new => old }) by its old name (all at once).
  def as_format_36(text, renames = {})
    t = text.sub(/^graph \d+,/, 'graph 36,').gsub(/, written: [\d.e+-]+$/, '')
    renames.each_with_index { |(n, _), i| t = t.gsub(n, "@R#{i}@") }
    renames.each_with_index { |(_, o), i| t = t.gsub("@R#{i}@", o) }
    t
  end

  # The cell knob of track +name+ whose code wrote +written+ at a path
  # ending +leaf+.
  def cell_written(s, name, leaf, written)
    c = s.container?(name)
    c.entries.values.map(&:knob).compact.uniq.find { |k| k.cell&.container.equal?(c) && k.name.to_s.end_with?(leaf) && k.cell.written == written }
  end

  it '1: assign binds a path no knob has yet, as before' do
    s = session
    run(s) { track(:a, R2_RIFF) { |v| v.hz.saw.lp4(800) * 0.3 } }
    b = MB::Sound::Session.with_context(session: s) { s.assign(:"a/later/cutoff", cc: 74) }
    expect(b.target).to eq(:"a/later/cutoff")
  end

  it '1: assign on an ambiguous ending raises naming the full routes' do
    s = session
    run(s) {
      track(:a, R2_RIFF) { |v|
        vib = v.env(0.5, 0.5, 1, 0.5)
        f = v.env(0.01, 0.3, 0.2, 0.4)
        (v.hz + vib * 3).tone.saw.lp4(f.around(800.hz, 2.oct)).named('filter') * v.amp_env(0.02, 0.1, 0.7, 0.25) * 0.5
      }
      bg :a
    }
    expect { MB::Sound::Session.with_context(session: s) { s.assign(:"a/env/attack", cc: 74) } }.to raise_error(ArgumentError, /a\/filter\/env\/attack.*a\/filter\/cutoff\/env\/attack/)
  end

  # Unnamed envelopes whose call order and route order disagree, so a load
  # renaming one line at a time swapped or lost them: two at the output
  # whose old keys swap (env <-> env[1]); three whose old keys chain (env[2]
  # -> env -> env[1] -> the filter's env).
  R2_SWAP = proc { |v|
    e1 = v.env(0.01, 0.1, 0.7, 0.2)                   # old env, new env[1]
    e2 = v.env(0.02, 0.1, 0.7, 0.2)                   # old env[1], new env
    v.hz.saw * e2 * e1 * 0.3
  }
  R2_CHAIN = proc { |v|
    top1 = v.env(0.01, 0.1, 0.7, 0.2)                 # old env, new env[1]
    cut = v.env(0.02, 0.3, 0.2, 0.4)                  # old env[1], new filter/cutoff/env
    top2 = v.env(0.03, 0.1, 0.7, 0.2)                 # old env[2], new env
    v.hz.saw.lp4(cut.around(800.hz, 2.oct)).named('filter') * top2 * top1 * 0.3
  }

  {
    'a swap' => [R2_SWAP, { 0.01 => 'a/env[1]/attack', 0.02 => 'a/env/attack' }, { 'a/env[1]/' => 'a/env/', 'a/env/' => 'a/env[1]/' }],
    'a chain' => [R2_CHAIN, { 0.01 => 'a/env[1]/attack', 0.02 => 'a/filter/cutoff/env/attack', 0.03 => 'a/env/attack' },
                  { 'a/env[1]/' => 'a/env/', 'a/filter/cutoff/env/' => 'a/env[1]/', 'a/env/' => 'a/env[2]/' }],
  }.each do |what, (voice, paths, renames)|
    it "2: a format-36 set whose old keys map onto the new ones as #{what} lands each line on its node" do
      s = session
      run(s) { track(:a, R2_RIFF, &voice); bg :a }
      expect(paths.to_h { |w, _| [w, cell_written(s, :a, 'attack', w).name.to_s] }).to eq(paths)
      MB::Sound::Session.with_context(session: s) { paths.each { |w, p| s.turn(p.to_sym, w + 0.1, smooth: 0) } }
      run(s)
      old = as_format_36(dump(s), renames)
      l = load(old)
      paths.each_key do |w|
        k = cell_written(l, :a, 'attack', w)
        expect(k).not_to be_nil, "the #{w} node's cell"
        expect(k&.value).to be_within(1e-12).of(w + 0.1), "the #{w} node (#{k&.name})"
      end
      expect(l.knobs.keys.grep(/attack/).select { |n| l.knobs[n].cell.nil? }).to eq([])
    end
  end

  it '3: a scene or section value typed as an ending saves as its full route' do
    s = session
    run(s) {
      track(:a, R2_RIFF) { |v|
        f = v.env(0.01, 0.3, 0.2, 0.4)
        v.hz.saw.lp4(f.around(800.hz, 2.oct)).named('filter') * v.amp_env(0.02, 0.1, 0.7, 0.25) * 0.5
      }
      scene :b, a: R2_RIFF, "a/env/attack": 0.2
      scene :c, a: { clip: R2_RIFF, "env/attack": 0.25 }
      section :x, 4.bars, "a/env/sustain": 0.3
    }
    expect(s.arrangement.scenes[:b].values.keys).to include(:"a/filter/cutoff/env/attack")
    expect(s.arrangement.scenes[:c].values.keys).to include(:"a/filter/cutoff/env/attack")
    text = dump(s)
    expect(text).not_to match(/"(a\/)?env\/(attack|sustain)"/)
    expect(text.scan('filter/cutoff/env/attack').length).to be >= 2
    expect(text).to include('filter/cutoff/env/sustain')
  end

  describe '4: K18 translates the init voice\'s old mix everywhere a format-36 set names it' do
    def init_set(extra, knob_line: true)
      s = session
      run(s) { track :lead, R2_RIFF, :init }
      text = dump(s)
      text = as_format_36(text).gsub(/^knob :"lead\/level[12]".*\n/, '')
      text = text.sub("\n\n", "\nknob :\"lead/mix\", (0.0..1.0).at(0.8), description: \"OSC1 0 .. OSC2 1\"\n\n") if knob_line
      text.sub(/^(track :lead.*)$/) { "#{$1}\n#{extra}" }
    end

    it 'a: a scene value in a track hash' do
      l = load(init_set('scene :a, lead: { clip: riff, mix: 0.2 }'))
      v = l.arrangement.scenes[:a].values
      expect(v[:"lead/level1"]).to be_within(1e-12).of(0.8)
      expect(v[:"lead/level2"]).to be_within(1e-12).of(0.2)
      expect(v.key?(:"lead/mix")).to eq(false)
    end

    it 'b: an assign line moves onto level2 (OSC2), with or without the knob line' do
      [true, false].each do |line|
        l = load(init_set('assign :"lead/mix", cc: 21', knob_line: line))
        targets = l.controls.bindings.map(&:target)
        expect(targets).to eq([:"lead/level2"]), "knob line #{line}"
      end
    end

    it 'c: L.inst.init.with(mix: ...)' do
      text = init_set('', knob_line: false).sub(/^track :lead, riff, :init$/, 'track :lead, riff, L.inst.init.with(mix: 0.9)')
      expect(text).to include('L.inst.init.with(mix: 0.9)')
      l = load(text)
      expect(l.knobs[:"lead/level1"].value).to be_within(1e-12).of(0.1)
      expect(l.knobs[:"lead/level2"].value).to be_within(1e-12).of(0.9)
    end

    it 'd: a wire line moves both levels, OSC1 the other way' do
      l = load(init_set('wire :"lead/mix", 1.hz.lfo, 0.3', knob_line: false))
      expect(l.knobs[:"lead/level1"].cables.map(&:amount_text)).to eq(['-0.3'])
      expect(l.knobs[:"lead/level2"].cables.map(&:amount_text)).to eq(['0.3'])
    end
  end

  it '5: with takes the shortest unique ending, and an unknown path suggests full routes' do
    s = session
    run(s) { track :lead, R2_RIFF, MB::Sound::L.inst.init.with(env: { attack: 0.03 }); bg :lead }
    expect(s.knobs[:"lead/filter/cutoff/env/attack"].cell.defined).to be_within(1e-12).of(0.03)
    t = session
    expect {
      run(t) { track :lead, R2_RIFF, MB::Sound::L.inst.init.with(env: { atack: 0.03 }) }
    }.to raise_error(/filter: \{ cutoff: \{ env: \{ attack:/)
  end

  it '6: a format-36 set naming a synth\'s lp4 and the chain\'s, once one key, lands on the voice\'s alone' do
    s = session
    run(s) { track(:a, R2_RIFF) { |c| c.synth { |v| v.hz.saw.lp4(800) * v.amp_env(0.01, 0.1, 0.5, 0.2) }.lp4(3000) }; bg :a }
    MB::Sound::Session.with_context(session: s) { s.turn(:"a/lp4/cutoff", 1200, smooth: 0) }
    run(s)
    old = as_format_36(dump(s))
    expect(old).to include('knob :"a/lp4/cutoff"')
    l = load(old)
    expect(l.knobs[:"a/lp4/cutoff"].value).to eq(1200)
    expect(l.knobs[:"a/lp4[1]/cutoff"].value).to eq(3000)
    c = l.container?(:a)
    expect(c.translate(:"a/lp4/cutoff")).to eq(:"a/lp4/cutoff")
  end

  it '10: a format-36 set\'s scene block names paths by the old rule too (turn, mute)' do
    # (two unnamed lp4s: the old rule counted the first one called as lp4,
    # routes count the one nearer the output first)
    s = session
    run(s) {
      track(:a, R2_RIFF) { |v| v.hz.saw.lp4(800).lp4(2000) * v.amp_env(0.01, 0.1, 0.5, 0.2) * 0.3 }
      bg :a
    }
    expect(cell_written(s, :a, 'cutoff', 800).name).to eq(:"a/lp4[1]/cutoff")
    text = as_format_36(dump(s))
    text = text.sub(/^(track\(:a.*?\n\}\n)/m) {
      "#{$1}wire :\"a/lp4/cutoff\", 0.5.hz.lfo, 1.oct\nscene(:dark) {\n  turn :\"a/lp4/cutoff\", 300\n  mute :\"a/lp4/cutoff/lfo\"\n}\n"
    }
    expect(text).to include('scene(:dark)')
    l = load(text)
    k = cell_written(l, :a, 'cutoff', 800)
    expect(k.cables.length).to eq(1)
    MB::Sound::Session.with_context(session: l) { MB::Sound.play; MB::Sound.go(:dark) }
    l.process_buffer while l.frame < 48000 * 5 # (the launch point: the next bar)
    expect(k.value).to eq(300)
    expect(k.cables.first.muted?).to eq(true)
    expect(cell_written(l, :a, 'cutoff', 2000).value).to eq(2000)
  end

  describe '14: a strip read before it folds' do
    # (built as at the console, where sums are strips: a named player's
    # graph is a container)
    def build(read_first)
      s = session
      was = MB::Sound.instance_variable_get(:@live)
      MB::Sound.live = true
      run(s, 2) {
        mix = 110.hz.saw * 0.3 + 165.hz.square * 0.2
        early = mix * 2 if read_first
        plus = mix + 1
        early ||= mix * 2
        bg :x, plus * 0.1 + early * 0.1
      }
      s
    ensure
      MB::Sound.live = was
    end

    [true, false].each do |rf|
      it "keeps one knob per wire, and its turn reaches both sums and the printed code (read first: #{rf})" do
        s = build(rf)
        c = s.container?(:x)
        saws = c.entries.keys.grep(/saw\.level/)
        expect(saws.length).to eq(1), saws.inspect
        MB::Sound::Session.with_context(session: s) { s.turn(:"x/#{saws.first}", 0.9, smooth: 0) }
        2.times { s.process_buffer }
        code = MB::Sound::Session.with_context(session: s) { c.to_ruby }
        expect(code).to include('0.9')
        expect(code).not_to include('* 0.3')
      end
    end
  end
end

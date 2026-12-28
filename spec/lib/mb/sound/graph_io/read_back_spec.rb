# A saved set read back (GraphIO::ReadBack): what the Session holds
# (Session::Holdings) against what loading the text brings back.  The faults
# are ones saved sets have had, planted in the text as the printer wrote it
# then.
require 'open3'

RSpec.describe(MB::Sound::GraphIO::ReadBack, :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(realtime: false)
    MB::Sound.rewind
    output = MB::Sound::NullOutput.new(channels: 2, sleep: realtime ? :virtual : false)
    MB::Sound::Session.new(output: output, transport: MB::Sound::Sequence::Transport.new(bpm: 120), tuning: MB::Sound::Tuning.new, realtime: realtime, buffer_size: 800, channels: 2).tap { |s| sessions << s }
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  SET = <<~RUBY.freeze
    bpm 126; key :d, :minor
    knob :cut, 900.0, range: 100.0..8000.0, curve: :exp
    knob :bright, 0.4, range: 0.0..1.0
    master { |mix| mix.softclip(0.5, 0.97) }
    bus(:verb) { |sig| sig.reverb(:room, mix: 1) }
    bus(:slap) { |sig| sig.delay(1.n8, feedback: 0.3) * 0.5 }
    feed :slap, :verb, -6.db
    track(:bass, seq(D2, F2, A2).n8.loop.named(:line), send: { verb: -12.db, slap: -9.db }, level: -3.db) { |midi|
      synth(midi, voices: 2) { |v| v.hz.saw.filter(:lp4, cutoff: knob(:cut)).softclip * v.amp_env(0.01, 0.1, 0.5, 0.1) }
    }
    track :lead, L.inst.supersaw, seq(D4, A4).n4.loop, fx: :juno1
    track :drums, grid(16, kick: 'x...x...', snare: '....x...').loop, :tr909
    turn :"lead/cutoff", 1200.0
    turn :"bass/softclip/threshold", 0.3
    wire :"lead/cutoff", 3.hz.lfo, 1.oct
    link :bright, "lead/detune": 0.1..0.5
    turn :"lead/spread", 0.2.hz.lfo.at(0.1..0.9)
    assign :"lead/release", cc: 22
    mute :"bass>slap"
    scene :intro, bass: :on, lead: { cutoff: 900 }
    scene :drop, bass: :on, drums: :on, cut: 2600.0
    mutes :low, :bass
    section :outro, 8, scene: :intro
    bg :bass
  RUBY

  def set(code = SET)
    s = session
    run(s, code)
    4.times { s.process_buffer }
    s
  end

  # The findings of +s+'s set, its text changed by the block.
  def read_back(s)
    path = tmp_path('gig.mbg.rb')
    lost = {}
    path = run_in(s) { MB::Sound::GraphIO.save(path, s.arrangement, left_out: lost) }
    held = JSON.parse(JSON.generate(MB::Sound::Session::Holdings.of(s, without: lost.keys)))
    if block_given?
      text = File.read(path)
      changed = yield(text)
      expect(changed).not_to eq(text)
      File.write(path, changed)
    end
    described_class.findings(path, held).map(&:to_s)
  end

  # Runs the block without what live mode tells (a turn past a range).
  def quietly
    out, err = $stdout, $stderr
    $stdout = $stderr = StringIO.new
    yield
  ensure
    $stdout = out
    $stderr = err
  end

  def run_in(s, &block) = MB::Sound::Session.with_context(session: s, &block)

  it 'finds nothing in a set that comes back whole' do
    expect(read_back(set)).to eq([])
  end

  {
    'a cable that left no line' => [/^wire .*\n/, '', /\Athe cable on :"lead\/cutoff" \(3\.hz\.lfo\) doesn't come back/],
    'a cable at another amount' => [/^(wire .*), 1\.0\.oct/, '\1, 0.5.oct', /cable on :"lead\/cutoff"'s amount comes back at 0\.5, not at 1\.0/],
    'an edit left out' => [/^knob :"lead\/cutoff".*\n/, '', /\A:"lead\/cutoff" comes back at .*, not at 1200\.0.* \(after loading: turn :"lead\/cutoff", 1200\.0\)/],
    'an edited inner number' => [/^knob :"bass\/softclip\/threshold".*\n/, '', /\A:"bass\/softclip\/threshold" comes back at .*, not at 0\.3/],
    'a filter of another type' => ['filter(:lp4, cutoff: cut)', 'filter(:lowpass, cutoff: cut)', /numbers of :bass don't come back: filter\//],
    'a knob the code no longer reads' => ['cutoff: cut', 'cutoff: 900.0', /\A:"bass\/filter\/cutoff" comes back as bass\/filter\/cutoff, not cut/],
    'a link' => [/^link .*\n/, '', /\A:"lead\/detune"'s follows comes back without one, not knob bright/],
    "a link's range" => [/^(link .*)0\.1\.\.0\.5/, '\10.1..0.3', /\A:"lead\/detune"'s link comes back/],
    'a follow' => [/^turn :"lead\/spread".*\n/, '', /\A:"lead\/spread"'s follows comes back without one, not/],
    'a muted send' => [/^mute .*\n/, '', /\Asend :"bass>slap"'s muted comes back false, not true \(after loading: mute :"bass>slap"\)/],
    'an older routing' => [/, slap: -9\.db/, '', /\Asend :"bass>slap" .*doesn't come back/],
    "a bus's send" => [/^feed .*\n/, '', /\Asend :"slap>verb" .*doesn't come back/],
    "a bus's chain as it was" => ['feedback: 0.3', 'feedback: 0.6', /\A:"slap\/delay\/feedback" comes back at 0\.6/],
    "the master's chain as it was" => ['mix.softclip(0.5, 0.97)', 'mix.softclip(0.2, 0.97)', /\Athe master's chain comes back with .*threshold 0\.2.* for .*threshold 0\.5/],
    'a controller' => [/^assign .*\n/, '', /\Aassign :"lead\/release", cc: 22 doesn't come back/],
    "a scene's number" => ['cut: 2600.0', 'bright: 0.1', /\Ascene :drop's cut comes back without one, not at 2600\.0/],
    'a range' => ['(100.0..8000.0)', '(100.0..1000.0)', /\A:cut's to comes back at 1000\.0, not at 8000\.0/],
    'a note' => ['seq(D2, F2, A2', 'seq(D2, F2, B2', /\Atrack :bass's clip comes back/],
    'the key' => [/^key :d, :minor/, 'key :c, :major', /\Athe key comes back key :c, :major, not key :d, :minor/],
    'a mute group' => [/^mutes .*\n/, '', /\Agroup :low doesn't come back/],
    'a section' => [/^section .*\n/, '', /\Asection :outro doesn't come back/],
    'what plays' => [/^playing .*\n/, '', /\Atrack :bass's starts comes back false, not true/],
    'a range over notes' => [/^knob :cut.*$/, 'knob :cut, C2..C4..', /\Ait doesn't load: /],
  }.each do |what, (from, to, said)|
    it "finds #{what}" do
      found = read_back(set) { |text| text.sub(from, to) }
      expect(found).to include(a_string_matching(said))
      expect(found.length).to be <= 6
    end
  end

  # (the load tells of the wire again, as it was told when typed)
  it 'takes a wire that hears a bus or a track, which says it gets silence, for no loss' do
    MB::Sound.live = true
    s = nil
    expect { s = set("#{SET}\nwire :\"lead/spread\", bus(:bass).mono.abs, 0.5\n") }.to output(/can't hear :bass/).to_stderr
    expect(read_back(s)).to eq([])
  ensure
    MB::Sound.live = false
  end

  # (the call keeps the mode it was typed with)
  it "takes a filter's mode that `update!` wrote into the code for no loss, and finds one that is" do
    s = set("track(:a, seq(D2, F2).n8.loop) { |m| synth(m) { |v| v.hz.saw.lp4(900, mode: :lp2) * v.amp_env(0.01, 0.1, 0.5, 0.1) } }")
    expect(read_back(s) { |text| text.sub('mode: :lp2', 'mode: :bp2') }).to include(a_string_matching(%r{\A:"a/lp4/mode"}))
    quietly { run(s, 'turn :"a/lp4/mode", :hp4; update! :a') }
    expect(read_back(s)).to eq([])
    quietly { run(s, 'turn :"a/lp4/mode", 0.0; update! :a') } # (its number)
    expect(read_back(s)).to eq([])
  end

  # (what the branches played together in one build save: snapshots, numbers
  # of a bus and the master, pictures)
  it 'finds what differs of snapshots, a bus, the master, and pictures, and nothing where they come back' do
    more = <<~'RUBY'
      snap :open, "lead/cutoff" => 3000.0
      turn :"slap/delay/feedback", 0.45
      turn :"master/softclip/threshold", 0.3
      big :title, 'Evening', y: 12
      fx :title, ->(pic) { pic.fuzz(0.1).tear }
      wire :"title/x", 4.bars.lfo, 10
      wire :"slap/delay/dry", bus(:bass).mono.abs, 0.5
    RUBY
    s = quietly { set("#{SET}\n#{more}") }
    MB::Sound.live = true
    expect(read_back(s)).to eq([])
    {
      /^snap .*\n/ => ['', /\Asnapshot :open.*doesn't come back/], /^(snap .*)3000\.hz/ => ['\1 2000.hz', /\Asnapshot :open's lead\/cutoff comes back at 2000\.0/],
      /^fx :title.*\n/ => ['', /\Apicture :title's effects comes back without one|:"title\/fuzz"/],
      /^(turn|knob) :"slap\/delay\/feedback".*\n/ => ['', /\A:"slap\/delay\/feedback" /], /^(turn|knob) :"master\/softclip\/threshold".*\n/ => ['', /\A:"master\/softclip\/threshold" /],
    }.each { |from, (to, said)| expect(read_back(s) { |text| expect(text).to match(from); text.sub(from, to) }).to include(a_string_matching(said)), from.inspect }
  ensure
    MB::Sound.live = false
  end

  # (its number as it was just then, and the one its line was typed with)
  it "takes a bus's number that a wire moves, or that `update!` wrote into its code, for no loss" do
    s = quietly { set("#{SET}\nbus(:soft) { |x| x.softclip(0.5, 0.9).delay(0.2) }\nfeed :slap, :soft, 0.3\n") }
    quietly { run(s, 'wire :"soft/softclip/limit", 0.7.hz.lfo, 0.4; turn :"soft/softclip/threshold", 0.2; turn :"slap/delay/feedback", 0.5; update! :slap') }
    10.times { s.process_buffer }
    expect(read_back(s)).to eq([])
  end

  # (the save's own build of the block named the level of what goes in another
  # way, and left that knob in the set: said to be lost at every save)
  it 'makes no knob as it saves a bus or a master whose first effect is a filter, and says nothing' do
    s = quietly { set("#{SET}\nbus(:dim) { |x| x.lp4(900).delay(0.2) }\nmaster { |m| m.lp4(9000) }\nfeed :slap, :dim, 0.3\n") }
    10.times { s.process_buffer }
    before = s.knobs.keys
    expect(read_back(s)).to eq([])
    expect(s.knobs.keys - before).to eq([])
  end

  it 'says a line that names nothing, and loads the rest' do
    found = read_back(set) { |text| text.sub(/^wire .*$/, 'wire :"lead/nothing", 3.hz.lfo, 1.oct') }
    expect(found).to include(/lead\/nothing/)
  end

  it "says why a track is lost in plain words, and not each of its numbers" do
    MB::Sound.live = true
    broken = ->(text) { text.sub('.softclip *', '.softclipp *') }
    lost = /\Atrack :bass is lost: its sound can't be made again from what was saved \(.*softclipp isn't a graph method/
    # (playing or not: the rest of the set loads, and plays)
    [broken, ->(text) { broken.(text).sub(/^playing.*\n/, '') }].each do |change|
      expect(read_back(set, &change)).to match([lost, "scene :intro doesn't come back", "scene :drop doesn't come back"])
    end
  ensure
    MB::Sound.live = false
  end

  it "says an edit whose line names nothing the loaded sound has" do
    found = read_back(set) { |text| text.sub('knob :"bass/softclip/threshold"', 'knob :"bass/softclip[1]/threshold"') }
    expect(found).to include(%r{:"bass/softclip/threshold"})
  end

  it 'says what a set has no words for: a player, a tuning, a named rack' do
    s = set("#{SET}\nbg :riser, noise.at(0.01)\ntuning a4: 432\n")
    found = read_back(s)
    expect(found).to include(':riser plays, but is no track, and a set saves its tracks',
                             'the tuning comes back at 440.0, not at 432.0 (after loading: tuning a4: 432.0)')

    s = set("arack(:warm) { |sig| sig.softclip(0.4, 0.9) }\nmaster :warm\ntrack :a, 0.1.constant")
    expect(read_back(s)).to match([/\Ait doesn't load: line \d+: rack :warm isn't defined here.*`save :warm, rack\(:warm\)` saves that rack beside it/])
  end

  it "says how to save a rack a track's effects name, after which the set comes back" do
    MB::Sound.live = true
    ENV['MB_SOUND_PRESETS'] = File.dirname(tmp_path('presets/x')).tap { |d| FileUtils.mkdir_p(d) }
    s = quietly { set("arack(:warm) { |sig| sig.softclip(0.4, 0.9) }\ntrack :a, 0.1.constant\ntrack :b, L.inst.supersaw, seq(C3).loop, fx: :warm\nbg :b") }
    path = File.join(ENV['MB_SOUND_PRESETS'], 'gig.mbg.rb')
    quietly { run_in(s) { MB::Sound::GraphIO.save(path, s.arrangement) } }
    held = MB::Sound::Session::Holdings.of(s)
    expect(described_class.findings(path, held).map(&:text)).to match([
      'track :b plays through :warm, a rack only this console has: `save :warm, rack(:warm)` saves that rack beside it, and it loads',
    ])
    quietly { run(s, 'save :warm, rack(:warm)') }
    expect(described_class.findings(path, held)).to eq([])
  ensure
    MB::Sound.live = false
    ENV.delete('MB_SOUND_PRESETS')
    MB::Sound::Library.reload!
  end

  # (what a limiter turns down just now, and a kit's voices not built yet, are
  # no loss: the first sweep's false alarms)
  it 'finds nothing in a set that has played, with a limiter, a kit, and a per-note cable' do
    s = set(<<~RUBY)
      master :club
      bus(:room) { |sig| sig.reverb(:room, mix: 1).limit(ceiling: -12.db) * 0.5 }
      track :drums, grid(16, kick: 'x...x...', snare: '....x...').loop, :tr808, send: { room: 0.db }
      track(:keys, seq(C3, E3).n8.loop) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(800) * v.amp_env } }
      wire :"keys/lp4/cutoff", :velocity, 1.oct
      bg :drums; bg :keys
    RUBY
    120.times { s.process_buffer }
    expect(s.cables_to_come.map { |k, _, _| k.name }).to eq([:"keys/lp4/cutoff"])
    expect(read_back(s)).to eq([])
  end

  it "says a typed turn that hasn't landed, not what the set moves itself, nor what the file says" do
    s = set
    run(s, 'turn :cut, 3000.0, at: bar(5); turn :bright, 0.9, over: 4')
    2.times { s.process_buffer }
    expect(read_back(s)).to contain_exactly(/\A:cut was on its way to 3000\.0, and comes back at 900\.0 \(after loading: turn :cut, 3000\.0\)/, /\A:bright was on its way to 0\.9/)

    s = set
    run(s, 'at_bar(1, beat: 2) { turn :cut, 3000.0, over: 4 }')
    40.times { s.process_buffer }
    expect(s.knobs[:cut].mode).to eq(:ramp)
    expect(read_back(s)).to eq([])
  end

  it "takes a scene's numbers for the scene's while it waits for its bar, and a turn typed after it for his" do
    s = set("#{SET}\nscene :b, bass: { level: -9.db }, cut: 5000.0, bright: [0.8, over: 2]")
    run(s, 'send(:go, :b)')
    s.process_buffer
    expect(s.queued.map(&:subject)).to include(:cut, :bright, :'bass/auto')
    expect(read_back(s)).to eq([])

    run(s, 'turn :cut, 2000.0, at: bar(9)')
    expect(read_back(s)).to match([/\A:cut was on its way to 2000\.0/])
  end

  it 'finds nothing where a new master chain waits for its bar' do
    s = set
    run(s, 'master { |mix| mix.softclip(0.1, 0.8) }')
    s.process_buffer
    expect(s.queued.map(&:kind)).to include(:master)
    expect(read_back(s)).to eq([])
  end

  it "leaves out a track that isn't in the file, and what belongs to it" do
    MB::Sound.live = true
    s = set
    run(s, 'track(:odd, seq(D4).loop) { |c| c.tone.sine.proc { |b| b * 0.5 }.lp4(800) }; bg :odd')
    s.process_buffer
    expect { expect(read_back(s)).to eq([]) }.not_to output(/odd/).to_stdout
  ensure
    MB::Sound.live = false
  end

  it "hides only what the file itself says, not a loss whose name is part of it" do
    MB::Sound.live = true
    code = 'track(:keyboard, seq(D4).loop) { |c| c.tone.sine.proc { |b| b * 0.5 } }; track :keyb, 0.1.constant; bg :keyb; knob :board, 0.5, range: 0.0..1.0; scene(:drop, keyb: :on) { nil }'
    s = quietly { set(code) }
    path = tmp_path('hides.mbg.rb')
    quietly { run_in(s) { MB::Sound::GraphIO.save(path, s.arrangement) } }
    expect(File.read(path)).to include('# LEFT OUT: track :keyboard is not', "# WARNING(graph-io): scene :drop's block")
    held = {
      'setting' => { 'key' => { 'value' => 'key :e, :major' } }, 'track' => { 'keyboard' => { 'clip' => 'x' }, 'keyb' => { 'clip' => 'x' } },
      'knob' => { 'board' => { 'value' => 0.1 } }, 'scene' => { 'drop' => { 'block' => true, 'keyb' => 'off' } },
    }
    found = described_class.findings(path, held).map(&:text)
    expect(found).to include(/\Athe key comes back/, /\Atrack :keyb's clip/, /\A:board comes back at 0\.5, not at 0\.1/, /\Ascene :drop's keyb comes back/)
    expect(found.grep(/track :keyboard|:drop's block/)).to eq([])
  ensure
    MB::Sound.live = false
  end

  it "finds nothing where a clip was typed over an instrument's track" do
    s = quietly { set("track :bass, L.inst.supersaw, seq(C3, E3).n8.loop\nbg :bass") }
    quietly { run(s, 'track :bass, seq(D3, F3).n8.loop') }
    20.times { s.process_buffer }
    expect(read_back(s)).to eq([])
    expect(File.read(tmp_path('gig.mbg.rb'))).to match(/^track :bass, seq\(D3, F3/)
    expect(read_back(s) { |text| text.sub('seq(D3, F3', 'seq(D3, G3') }).to include(/\Atrack :bass's clip comes back/)
  end

  # Every library instrument and kit, and every genre's set, some of their
  # numbers turned while they play.
  # Known: a modeled kit's snare names a number otherwise as it loads
  # (resonator[34] for resonate), and with it turned the track is lost.
  # (how far down a strike starts goes by the attack: a set that turned the
  # attack has another number there when it loads, and plays the same)
  it 'finds nothing in a setting that goes by its rule, and keeps one that was turned' do
    s = set("track :lead, L.inst.hoover, seq(C3, E3).n8.loop\nbg :lead")
    run_in(s) { MB::Sound.turn(:"lead/attack", 0.2) }
    4.times { s.process_buffer }
    expect(read_back(s)).to eq([])
    run_in(s) { MB::Sound.turn(:"lead/env[1]/retrigger", 0.4) }
    4.times { s.process_buffer }
    expect(read_back(s)).to eq([])
    s.close

    # (a turn that waits for its bar is one, though the knob is at its rule's number yet)
    s = set("track :lead, L.inst.hoover, seq(C3, E3).n8.loop\nbg :lead")
    run_in(s) { MB::Sound.turn(:"lead/env[1]/retrigger", 0.4, at: MB::Sound.bar(9)) }
    4.times { s.process_buffer }
    expect(read_back(s).join).to include('was on its way to 0.4')
    s.close
  end

  it 'finds nothing in the library\'s instruments and genres with numbers turned' do
    entries = MB::Sound::Library.index.entries.select { |e| %i[instrument kit].include?(e.kind) && e.name != :modeled } # (Known)
    beat = "grid(16, kick: 'X...x...', snare: '....X...', hat: 'x.x.x.x.').loop"
    sets = entries.map { |e| "track :lead, #{e.head_path}, #{e.kind == :kit ? beat : 'seq(C3, E3, C2, G2).n8.loop'}\nbg :lead" }.uniq + MB::Sound::Genre.names.map { |g| "genre(#{g.inspect}).setup" }
    MB::Sound.live = true
    lost = slow_tier(sets.sort_by(&:sum), keep: 3).filter_map { |code|
      rng = Random.new(code.sum)
      s = quietly { set(code) }
      quietly {
        run_in(s) {
          s.knobs.each do |n, k|
            spec = s.sound_spec(k) || k.spec
            next if rng.rand < 0.5 || spec.choices?
            MB::Sound.turn(n, spec.scale.value(rng.rand), smooth: 0)
          rescue ArgumentError
            next # (a number that takes no turn while it plays)
          end
        }
        4.times { s.process_buffer }
      }
      found = read_back(s).grep_v(/'s (from|to) comes back/) # (a range made around the number the code has)
      s.close
      "#{code.lines.first.chomp}: #{found.first(3).join('; ')}" unless found.empty?
    }
    expect(lost).to eq([])
  ensure
    MB::Sound.live = false
  end

  describe '.check' do
    around do |example|
      was = [described_class.console, MB::Sound.live?]
      described_class.console = MB::Sound.live = true
      example.run
    ensure
      described_class.console, MB::Sound.live = was
    end

    def saved(s, name = 'gig')
      path = tmp_path("#{name}.mbg.rb")
      run_in(s) { MB::Sound::GraphIO.save(path, s.arrangement) }
    end

    it "reads a set back in a process of its own and says at the prompt what doesn't come back, once" do
      s = session(realtime: true)
      run(s, "#{SET.sub("bg :bass\n", '')}\nsnap :one\ntuning a4: 432")
      path = nil
      expect { path = saved(s) }.to output(/snap :one: :"lead\/spread" moves by .*can't hold yet/).to_stderr
      said = -> { described_class.check(:gig, path, s).wait }
      expect(&said).to output(/\Agig is saved, but loading it won't bring everything back:\n  the tuning comes back at 440\.0, not at 432\.0 \(after loading: tuning a4: 432\.0\)\n  .*take\.save/).to_stderr
      expect(&said).not_to output.to_stderr
      run(s, 'tuning a4: 433')
      expect(&said).to output(/everything back:\n  the tuning comes back at 440\.0, not at 433\.0 \(after loading: tuning a4: 433\.0\)\n  It all/).to_stderr
    end

    # (five minutes of samples took the check 5 GB: their playback tables)
    it 'takes little more memory than its samples, at the lowest priority from its start' do
      path = tmp_path('long.mbg.rb')
      MB::Sound.write(tmp_path('long.wav'), [Numo::SFloat.new(48000 * 100).rand(-0.3, 0.3)])
      File.write(path, <<~RUBY)
        graph #{MB::Sound::GraphIO::FORMATS.keys.max}, name: "long", kind: :set
        low = seq(C3).loop
        track(:low, low) { |c| sampler(c, Sample["long.wav"]) }
        playing :low
      RUBY
      priorities = []
      allow(MB::Sound::Starter).to receive(:spawn).and_wrap_original { |m, *a, **o|
        m.call(*a, **o).tap { |c| 20.times { priorities << Process.getpriority(Process::PRIO_PROCESS, c.pid); sleep 0.005 } }
      }
      room = 700 * 1024**2 # (1.6 GB before)
      check = described_class::Check.new(:long, path, { 'track' => {} }, memory: room).start
      expect { check.wait }.to output(/track :low comes back, though the set has none now/).to_stderr
      expect(priorities.last).to eq(19)
      expect(priorities.uniq.length).to be <= 2 # (`nice`, then all the rest)

      expect { described_class::Check.new(:long, path, {}, memory: 50 * 1024**2).start.wait }.to output(
        "long is saved, but wasn't read back to check it: there is too little memory to load it a second time\n"
      ).to_stderr
    end

    it "opens none of the set's devices, and says nothing of a synth that's off" do
      s = session(realtime: true)
      quietly do
        run(s, <<~RUBY)
          knob :cut, 900.0, range: 100.0..8000.0, cc: 74
          track :kronos, midi_out('KRONOS', program: 12, clock: true, cc: { cut: 74 }), seq(C3).n1.loop
          track(:lead, seq(C4).loop) { |m| m.tone.saw.lp4(knob(:cut)) * m.amp_env }
          assign :"lead/level", cc: 23, input: 'KRONOS'
          bg :kronos; bg :lead
        RUBY
      end
      path = quietly { saved(s) }
      expect(File.read(path)).to include('midi_out("KRONOS", program: 12, cc: { cut: 74 }, clock: true)', 'input: "KRONOS"')
      Dir.mktmpdir('mbrb') do |dir|
        # (the synth, on a MIDI bridge the check's process finds)
        hub = UNIXServer.new(File.join(dir, 's.sock'))
        File.write(File.join(dir, 's.json'), JSON.generate('in' => 'KRONOS', 'out' => 'KRONOS', 'socket' => hub.path, 'pid' => Process.pid, 'slug' => 's'))
        ENV['MB_SOUND_BRIDGE_DIR'] = dir
        check = nil
        expect { (check = described_class.check(:gig, path, s)).wait }.not_to output.to_stderr
        expect(check.findings).to eq([])
        expect(hub.accept_nonblock(exception: false)).to eq(:wait_readable)
      ensure
        ENV.delete('MB_SOUND_BRIDGE_DIR')
        hub&.close
      end
    end

    it 'says which track is lost, and how to save the rest' do
      s = session(realtime: true)
      run(s, "track(:a, seq(C4).loop) { |c| c.tone.saw.softclip }\ntrack :b, 0.1.constant\nbg :a")
      path = saved(s)
      File.write(path, File.read(path).sub('.softclip', '.softclipp').sub(/^playing.*$/, 'playing :a'))
      expect { described_class.check(:gig, path, s).wait }.to output(
        /\Agig is saved, but loading it won't bring everything back:\n  track :a is lost: .*\n  `save! :gig, set, without: :a` saves the rest without it\.\n/
      ).to_stderr
      expect { described_class.check(:gig, path, s).wait }.not_to output.to_stderr # (each is said once)
      run_in(s) { MB::Sound::GraphIO.save(path, s.arrangement, without: :a) }
      expect { described_class.check(:gig, path, s, without: [:a]).wait }.not_to output.to_stderr
    end

    it 'says again in a word that a file still won\'t load' do
      s = session(realtime: true)
      run(s, 'track :b, 0.1.constant')
      path = saved(s)
      File.write(path, "#{File.read(path)}\nmaster :nowhere\n")
      expect { described_class.check(:gig, path, s).wait }.to output(/\Agig is saved, but the file won't load:\n  it doesn't load: line \d+: /).to_stderr
      expect { described_class.check(:gig, path, s).wait }.to output("gig is saved, but the file still won't load, as said at an earlier save\n").to_stderr
    end

    it 'ends a check still running when another save comes' do
      s = session(realtime: true)
      run(s, 'track :a, 0.1.constant; tuning a4: 432')
      path = saved(s)
      first = described_class.check(:gig, path, s)
      second = described_class.check(:gig, path, s)
      expect { [first, second].each(&:wait) }.to output(/\Agig is saved, but(?!.*gig is saved)/m).to_stderr
      expect(first.findings).to be_nil
      expect(second.findings.map(&:text)).to eq(['the tuning comes back at 440.0, not at 432.0'])
    end

    it 'says nothing of a file written again since, and checks two sets saved one after the other' do
      s = session(realtime: true)
      run(s, 'track :a, 0.1.constant; tuning a4: 432')
      stale = described_class.check(:gig, path = saved(s), s)
      saved(s)
      File.utime(Time.now + 1, Time.now + 1, path) # (two saves within 1 ms have one time)
      one = described_class.check(:one, saved(s, 'one'), s)
      two = described_class.check(:two, saved(s, 'two'), s)
      expect { [stale, one, two].each(&:wait) }.to output(/\Aone is saved, but.*^two is saved, but/m).to_stderr
      expect(stale.findings).to be_nil
      expect(File.file?(path)).to eq(true)
    end

    it "doesn't take a ramp's number for news at the next save" do
      at = ->(v) { [described_class::Finding.new(about: ':cut', text: ":cut was on its way to 3000.0, and comes back at #{v}")] }
      path = tmp_path('ramp.mbg.rb')
      expect(described_class.news(path, at.(922.86)).length).to eq(1)
      expect(described_class.news(path, at.(1022.1))).to eq([])
      expect(described_class.news(path, [described_class::Finding.new(about: ':cut', text: ':cut was on its way to 500.0, and comes back at 900.0')]).length).to eq(1)
    end

    # (a knob bound to a synth that isn't there says so on a thread of its
    # own, which landed beside the answer: "wasn't read back ... unexpected
    # token")
    it 'answers alone, whatever its process prints meanwhile' do
      code = "require 'mb-sound'; Thread.new { loop { puts 'assign: not here yet'; sleep 0.001 } }; sleep 0.05; MB::Sound::GraphIO::ReadBack.serve"
      job = JSON.generate('path' => tmp_path('none.mbg.rb'), 'held' => {}, 'channels' => 2)
      out, = Open3.capture2({ 'MB_SOUND_YJIT' => '0' }, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), '-e', code, stdin_data: job)
      expect(out.lines.grep_v(/not here yet/).map { |l| JSON.parse(l).keys }).to eq([['error']])
      expect(out.lines.last).not_to match(/not here yet/)
    end

    it 'checks nothing in a script, a render, or where it is off' do
      s = session
      run(s, 'track :a, 0.1.constant')
      path = saved(s)
      expect(described_class.check(:gig, path, s)).to be_nil # (a render's Session)
      live = session(realtime: true)
      described_class.console = false
      expect(described_class.check(:gig, path, live)).to be_nil
      described_class.console = true
      MB::Sound.live = false
      expect(described_class.check(:gig, path, live)).to be_nil
    end
  end
end

# Live knobs M3b, item 8 (his answer on the knobs card, 2026-12-19:
# "tempo-length envelope times (`1.n8`) as knobs"; his older "decay time
# should never be a rebuild trigger"): an envelope time written as a tempo
# length is a cell holding the length (a :duration knob, in whole notes,
# one detent a straight, dotted, or triplet note), which the envelope reads
# in seconds at the current tempo: a turn and a tempo change land at the
# next block with no rebuild and no re-plan, COMPARE, REVERT, and update!
# work, and `ruby` prints the length as written, or the turned one.
require 'open3'
require 'json'

RSpec.describe('tempo-length envelope times as cells', :aggregate_failures) do
  TEMPO_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop.named(:riff)

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    # (the seconds nodes the cells reach their envelopes through:
    # [cell, the TempoNode of a whole note it is multiplied by])
    @seconds = []
    allow(MB::Sound::GraphNode::Declared).to receive(:length_seconds).and_wrap_original { |m, cell, node|
      m.call(cell, node).tap { |n|
        tempo = n.equal?(node) ? nil : n.graph.find { |x| x.is_a?(MB::Sound::Sequence::TempoNode) }
        @seconds << [cell, tempo] if tempo
      }
    }
  end

  after do
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    @sessions.each(&:close)
    MB::Sound.rewind
    MB::Sound.bpm(120)
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # A Session at 120 bpm with track :a designed (+code+ its patch block),
  # 8 buffers rendered.  @builds counts the patch's builds.
  def designed(size: 500, &code)
    MB::Sound.rewind
    @builds = 0
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size)
    @sessions << s
    counter = self
    patch = code || ->(v) { v.hz.saw * v.env(0.002, 1.n8, 0, 0.2) * 0.5 }
    run(s) {
      bpm 120
      track(:a, TEMPO_RIFF) { |v| counter.instance_variable_set(:@builds, counter.instance_variable_get(:@builds) + 1); patch.call(v) }
      design :a
    }
    8.times { s.process_buffer }
    [s, out]
  end

  # The seconds the envelope's tempo-length times read now: each cell's
  # whole notes times the seconds of a whole note at the current tempo
  # (one product per lane and time; here only the decay).
  def decay_seconds(_s)
    expect(@seconds).not_to be_empty
    @seconds.map { |k, tempo| k.latest_value * tempo.value }.uniq
  end

  def rms(out, buffers, size: 500)
    x = Numo::DFloat.cast(out.captured[0])[-(buffers * size)..]
    Math.sqrt((x**2).mean)
  end

  def replans
    count = 0
    allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    allow_any_instance_of(MB::Sound::Plan::Region).to receive(:compile).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    yield
    count
  end

  it 'makes a cell of a decay written as a tempo length, in whole notes with musical detents' do
    s, = designed
    k = s.knob_named(:"a/env/decay")
    expect(k).not_to be_nil
    expect(k.cell).not_to be_nil
    expect(k.value).to eq(0.125)
    expect(k.spec.param.type).to eq(:duration)
    expect(MB::Sound::UI::KnobTurns.turned(k.spec, k.value, 0.02)).to eq(1 / 6.0) # (one detent: a quarter-note triplet)
    expect(decay_seconds(s)).to eq([0.25])
    env = s.container?(:a).entry(:"env/decay").nodes.first.first
    expect(env[:decay].to_s).to eq('a/env/decay 1.n8')
  end

  it 'turns the length at the next block and follows the tempo, with no rebuild and no re-plan' do
    s, out = designed
    builds = @builds
    # (48 buffers of 500 are two eighths at 120 bpm: whole notes compare)
    40.times { s.process_buffer }
    before = rms(out, 48)
    n = replans {
      run(s) { turn :"a/env/decay", 1.n4, smooth: 0 }
      s.process_buffer
      expect(decay_seconds(s)).to eq([0.5])
      47.times { s.process_buffer }
    }
    after = rms(out, 48)
    expect(after).to be > before * 1.2 # (a longer decay at sustain 0 is louder)
    run(s) { bpm 60 }
    s.process_buffer
    expect(decay_seconds(s)).to eq([1.0])
    expect(@builds).to eq(builds)
    expect(n).to eq(0)
  end

  it 'plays a turned length as the same sound written with that length' do
    s, out = designed
    16.times { s.process_buffer }
    run(s) { turn :"a/env/decay", 1.n4, smooth: 0 }
    96.times { s.process_buffer }
    written, ref = designed { |v| v.hz.saw * v.env(0.002, 1.n4, 0, 0.2) * 0.5 }
    112.times { written.process_buffer }
    # (from the next note after the turn on: the eighths start every 24
    # buffers of 500, the turn landed at buffer 24 after 8 + 16)
    a = Numo::DFloat.cast(out.captured[0])[(48 * 500)...(120 * 500)]
    b = Numo::DFloat.cast(ref.captured[0])[(48 * 500)...(120 * 500)]
    expect(a.abs.max).to be > 0.01
    expect((a - b).abs.max).to eq(0)
  end

  it 'prints the turned length in the code, and COMPARE, REVERT, and update! go by the length' do
    s, = designed
    expect(s.container?(:a).to_ruby).to include('.env(0.002, 1.n8, 0, 0.2)')
    run(s) { turn :"a/env/decay", 1.n4, smooth: 0 }
    s.process_buffer
    expect(s.container?(:a).to_ruby).to include('.env(0.002, 1.n4, 0, 0.2)')
    expect { run(s) { ruby :a } }.to output(/1\.n4/).to_stdout

    run(s) { compare :a }
    s.process_buffer
    expect(s.knob_named(:"a/env/decay").value).to eq(0.125)
    expect(decay_seconds(s)).to eq([0.25])
    run(s) { compare :a }
    s.process_buffer
    expect(s.knob_named(:"a/env/decay").value).to eq(0.25)

    run(s) { revert :"a/env/decay" }
    s.process_buffer
    expect(s.knob_named(:"a/env/decay").value).to eq(0.125)

    run(s) { turn :"a/env/decay", 1.n16.dotted, smooth: 0 }
    s.process_buffer
    run(s) { update! :a }
    s.process_buffer
    expect(s.knob_named(:"a/env/decay").edited?).to eq(false)
    expect(s.knob_named(:"a/env/decay").cell.defined).to eq(3 / 32.0)
    expect(s.container?(:a).to_ruby).to include('.env(0.002, 3.n32, 0, 0.2)') # (1.n16.dotted as RubyValue prints a length)
  end

  it 'makes cells of amp_env and filter_env lengths too, and of a release' do
    s, = designed { |v| v.hz.saw.lp4(300.hz * v.filter_env(1.n32, 1.n8, 0.2, 1.n16, depth: 4)) * v.amp_env(1.n64, 1.n4, 0.5, 1.n8) * 0.5 }
    {
      :"a/lp4/cutoff/filter_env/attack" => 1 / 32r, :"a/lp4/cutoff/filter_env/decay" => 1 / 8r, :"a/lp4/cutoff/filter_env/release" => 1 / 16r,
      :"a/amp_env/attack" => 1 / 64r, :"a/amp_env/decay" => 1 / 4r, :"a/amp_env/release" => 1 / 8r,
    }.each do |path, wn|
      k = s.knob_named(path)
      expect(k&.cell).not_to be_nil, path.to_s
      expect(k.value).to eq(wn.to_f) if k
    end
    run(s) { turn :"a/amp_env/release", 1.n4, smooth: 0 }
    s.process_buffer
    expect(s.container?(:a).to_ruby).to include('.amp_env(1.n64, 1.n4, 0.5, 1.n4)')
  end

  it 'writes a held gesture that ends on one length as a turn to that length, taken as the gesture' do
    s, = designed
    s.preview_turn(:"a/env/decay", 0.25)
    line = s.gesture_line(:"a/env/decay")
    expect(line).to eq('turn :"a/env/decay", 1.n4')
    run(s) { eval(line) }
    expect(s.knob_gestures).to eq({})
    expect(s.journal.changes.last.data).to include(gesture: true)
    s.process_buffer
    expect(s.knob_named(:"a/env/decay").value).to eq(0.25)
  end

  it 'refuses a plain number or seconds on a tempo-length time, naming both forms' do
    s, = designed
    expect { run(s) { turn :"a/env/decay", 0.3 } }.to raise_error(MB::Sound::Param::Error, /1\.n8.*seconds|seconds.*1\.n8/m)
    expect { run(s) { turn :"a/env/decay", 0.3.seconds } }.to raise_error(MB::Sound::Param::Error, /tempo length/)
    expect(s.knob_named(:"a/env/decay").value).to eq(0.125)
  end

  # Loads the set at ARGV[0] in a new Ruby process (as saved_design_spec
  # does: in the saving process the container is still alive) and reports
  # the decay's cell, what it plays, and COMPARE.
  TEMPO_CHILD = <<~'RUBY'
    require 'mb/sound/dsl'
    require 'json'
    MB::Sound::UI.define_singleton_method(:show) { |*_a, **_k| nil }
    $seconds = []
    MB::Sound::GraphNode::Declared.singleton_class.prepend(Module.new {
      def length_seconds(cell, node, *) = super.tap { |n| $seconds << [cell, n.graph.find { it.is_a?(MB::Sound::Sequence::TempoNode) }] unless n.equal?(node) }
    })
    secs = -> { $seconds.map { |k, t| k.latest_value * t.value }.uniq }
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 500)
    out = {}
    $stdout = StringIO.new
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_eval {
        preset ARGV[0]
        bg :a
      }
      4.times { s.process_buffer }
      k = s.knob_named(:"a/env/decay")
      out['decay'] = k.value
      out['type'] = k.spec.param.type.to_s
      out['cell'] = !!k.cell
      out['seconds'] = secs.()
      out['ruby'] = s.container?(:a).to_ruby
      MB::Sound.instance_eval { compare :a }
      s.process_buffer
      out['compared'] = [k.value, secs.()]
    }
    $stdout = STDOUT
    puts "RESULT #{JSON.generate(out)}"
  RUBY

  it 'saves a turned length as a Duration on the knob line and reloads it as saved in a fresh process' do
    s, = designed
    run(s) { turn :"a/env/decay", 1.n4 }
    4.times { s.process_buffer }
    path = tmp_path('presets/tempo_times.mbg.rb')
    FileUtils.mkdir_p(File.dirname(path))
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'tempo_times')
    File.write(path, text)
    expect(text).to include('knob :"a/env/decay", (1.n64..1.n1).at(1.n4)')
    expect(text).to include('v.env(0.002, 1.n8, 0, 0.2)') # (the code as written: the turn is the knob line's)

    script = tmp_path('tempo_child.rb')
    File.write(script, TEMPO_CHILD)
    env = { 'MB_SOUND_USER_PRESETS' => File.dirname(path), 'MB_SOUND_PRESETS' => File.dirname(path) }
    out, status = Open3.capture2e(env, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), script, path)
    expect(status).to be_success, out
    r = JSON.parse(out[/^RESULT (.*)$/, 1] || '{}')
    expect(r['decay']).to eq(0.25)
    expect(r['type']).to eq('duration')
    expect(r['cell']).to eq(true)
    expect(r['seconds']).to eq([0.5])
    expect(r['ruby']).to include('env(0.002, 1.n4, 0, 0.2)')
    expect(r['compared']).to eq([0.125, [0.25]])
  end

  # (both basses' amp envelope decays go by :"lead/env/decay" since paths
  # route from names; the tempo length was landed as a plain number, which
  # `turn` refuses, so house_bass played on with acid's 0.671 s)
  it "lands a new instrument's tempo length where the one before had a time in seconds, and back" do
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    at = lambda { |inst|
      run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.public_send(inst)) }
      130.times { s.process_buffer }
      s.knob_named(:"lead/env/decay").then { |k| [k.latest_value, k.spec.param.type] }
    }
    run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.acid); bg :lead }
    expect(at.(:house_bass)).to eq([3 / 16.0, :duration])
    expect(at.(:acid)).to eq([0.671, :seconds])
    expect(at.(:house_bass)).to eq([3 / 16.0, :duration])
  end
end

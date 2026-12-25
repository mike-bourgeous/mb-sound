require 'open3'
require 'json'

# A set saved with a designed track (its inner numbers cells, turned),
# loaded in a fresh console: it plays and turns as saved, COMPARE and
# REVERT go back to the code's numbers, and `ruby` prints what plays
# (ux-test of live knobs M3, bugs 2 and 3: the reload played the code's
# numbers with its knobs connected to nothing until `design` again, and
# COMPARE and REVERT had nothing to go back to).
#
# The load runs in a new Ruby process: in the process that saved the set
# the container is still alive, which is why a same-process reload passed.
RSpec.describe('a saved set with designed tracks, reloaded in a fresh process', :aggregate_failures) do
  RIFF_SAVED = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop.named(:riff)

  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
  end

  after do
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    @session&.close
    MB::Sound.rewind
  end

  # Saves a set with track :a designed: its lp4 cutoff turned from the
  # code's 300 to 5000 and its envelope's release from 0.2 to 0.5.
  def save_designed_set(path)
    MB::Sound.rewind
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
    MB::Sound::Session.with_context(session: @session) {
      MB::Sound.instance_eval {
        track(:a, RIFF_SAVED) { |v| v.hz.saw.lp4(300) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.5 }
        design :a
      }
    }
    4.times { @session.process_buffer }
    MB::Sound::Session.with_context(session: @session) {
      @session.turn(:"a/lp4/cutoff", 5000)
      @session.turn(:"a/amp_env/release", 0.5)
    }
    4.times { @session.process_buffer }
    File.write(path, MB::Sound::GraphIO.dump(@session.arrangement, name: 'saved_design'))
    File.read(path)
  end

  # Saves a set whose track :a was never designed (every track's inner
  # numbers are cells: live knobs M3b): its lp4 cutoff turned to 5000 and
  # written into the definition with `update!`, then its release turned
  # to 0.5 (an edit only).
  def save_updated_set(path)
    MB::Sound.rewind
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
    MB::Sound::Session.with_context(session: @session) {
      MB::Sound.instance_eval {
        track(:a, RIFF_SAVED) { |v| v.hz.saw.lp4(300) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.5 }
        bg :a
      }
    }
    4.times { @session.process_buffer }
    MB::Sound::Session.with_context(session: @session) {
      MB::Sound.instance_eval {
        turn :"a/lp4/cutoff", 5000
        update! :a
        turn :"a/amp_env/release", 0.5
      }
    }
    4.times { @session.process_buffer }
    File.write(path, MB::Sound::GraphIO.dump(@session.arrangement, name: 'saved_design'))
    File.read(path)
  end

  # Loads the set at +path+ in a new Ruby process and reports what plays.
  SAVED_DESIGN_CHILD = <<~'RUBY'
    require 'mb/sound/dsl'
    require 'json'
    MB::Sound::UI.define_singleton_method(:show) { |*_a, **_k| nil }
    $cap = []
    MB::Sound::NullOutput.prepend(Module.new { def write(d); $cap << d.map { |c| c.to_a.dup }; super; end })
    # (500-frame buffers: 96 make one whole loop of the riff, 1 s, so
    # levels compare whatever note each measurement starts on)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 500)
    rms = ->(n) {
      $cap.clear
      n.times { s.process_buffer }
      x = $cap.flat_map(&:first)
      Math.sqrt(x.sum { it * it } / x.size)
    }
    out = {}
    $stdout = StringIO.new
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_eval {
        preset ARGV[0]
        bg :a
      }
      4.times { s.process_buffer }
      out['saved'] = rms.(96)
      out['cutoff'] = s.knob_named(:"a/lp4/cutoff").value
      c = s.container?(:a)
      out['cell'] = !!c&.entry(:"lp4/cutoff")&.knob&.cell
      out['ruby'] = c.to_ruby
      MB::Sound.instance_eval { compare :a }
      4.times { s.process_buffer }
      out['compared'] = [s.knob_named(:"a/lp4/cutoff").value, s.knob_named(:"a/amp_env/release").value]
      out['compared_rms'] = rms.(96)
      MB::Sound.instance_eval { compare :a }
      4.times { s.process_buffer }
      out['back'] = [s.knob_named(:"a/lp4/cutoff").value, s.knob_named(:"a/amp_env/release").value]
      MB::Sound.instance_eval { turn :"a/lp4/cutoff", 300; turn :"a/amp_env/release", 0.2 }
      4.times { s.process_buffer }
      out['turned_rms'] = rms.(96)
      MB::Sound.instance_eval { turn :"a/lp4/cutoff", 5000 }
      MB::Sound.instance_eval { revert :a }
      4.times { s.process_buffer }
      out['reverted'] = [s.knob_named(:"a/lp4/cutoff").value, s.knob_named(:"a/amp_env/release").value]
    }
    $stdout = STDOUT
    puts "RESULT #{JSON.generate(out)}"
  RUBY

  # Runs SAVED_DESIGN_CHILD on the set at +path+; returns its RESULT.
  def run_child(path)
    script = tmp_path('child.rb')
    File.write(script, SAVED_DESIGN_CHILD)
    env = { 'MB_SOUND_USER_PRESETS' => File.dirname(path), 'MB_SOUND_PRESETS' => File.dirname(path) }
    out, status = Open3.capture2e(env, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), script, path)
    expect(status).to be_success, out
    JSON.parse(out[/^RESULT (.*)$/, 1] || '{}')
  end

  it 'keeps an update! made before saving: the code prints the definition, a knob line the edit (live knobs M3b, K14)' do
    path = tmp_path('presets/saved_design.mbg.rb')
    FileUtils.mkdir_p(File.dirname(path))
    text = save_updated_set(path)
    expect(text).to include('lp4(5000)') # (the definition update! wrote, in the code)
    expect(text).not_to include('knob :"a/lp4/cutoff"') # (live at its definition: no knob line)
    expect(text).to include('amp_env(0.01, 0.1, 0.7, 0.2)') # (the release's definition)
    expect(text).to match(/^knob :"a\/amp_env\/release", .*at\(500\.ms\)/) # (its live edit)
    expect(text.scan(/^knob /).length).to eq(1) # (the other cells play their definitions: no lines)

    r = run_child(path)
    expect(r['cutoff']).to eq(5000)
    expect(r['cell']).to eq(true)
    expect(r['ruby']).to include('lp4(5000)')
    expect(r['ruby']).to include('amp_env(0.01, 0.1, 0.7, 0.5)')
    # (COMPARE and REVERT go to the definition update! wrote, not to the
    # number the code first had)
    expect(r['compared']).to eq([5000, 0.2])
    expect(r['back']).to eq([5000, 0.5])
    expect(r['reverted']).to eq([5000, 0.2])
  end

  it 'plays and turns as saved, COMPAREs and REVERTs to the code, and prints what plays' do
    path = tmp_path('presets/saved_design.mbg.rb')
    FileUtils.mkdir_p(File.dirname(path))
    text = save_designed_set(path)
    expect(text).to include('lp4(300)') # (the code as written: the turn is the knob line's)
    expect(text).to include('at(5000.hz)')
    expect(text).not_to include('set_time') # (the envelope's cells print as the code wrote it)

    script = tmp_path('child.rb')
    File.write(script, SAVED_DESIGN_CHILD)
    env = { 'MB_SOUND_USER_PRESETS' => File.dirname(path), 'MB_SOUND_PRESETS' => File.dirname(path) }
    out, status = Open3.capture2e(env, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), script, path)
    expect(status).to be_success, out
    r = JSON.parse(out[/^RESULT (.*)$/, 1] || '{}')

    expect(r['cutoff']).to eq(5000)
    expect(r['cell']).to eq(true)
    expect(r['ruby']).to include('lp4(5000)')
    expect(r['ruby']).to include('amp_env(0.01, 0.1, 0.7, 0.5)')
    expect(r['compared']).to eq([300, 0.2])
    expect(r['back']).to eq([5000, 0.5])
    expect(r['reverted']).to eq([300, 0.2])
    # (the saved 5000 plays: louder than the code's 300, which COMPARE and
    # a turn to 300 both reach)
    expect(r['saved']).to be > r['compared_rms'] * 1.2
    expect(r['turned_rms']).to be_within(r['compared_rms'] * 0.02).of(r['compared_rms'])
  end

  # A set a designed track saved before format 33 (made by knobs-m3b's
  # code, 74a66d1cc): a knob line for every cell, the code's numbers.
  OLD_DESIGNED_SET = <<~'MBG'
    graph 32, name: "old_designed", kind: :set, saved: "2026-12-20T08:04:14Z", mb_sound: "0.12.0.usegit (74a66d1)"
    knob :"a/amp_env/attack", (0.0001.seconds..10000.ms).at(10.ms), clamp: false, description: "Attack time"
    knob :"a/amp_env/decay", (0.0001.seconds..30000.ms).at(100.ms), clamp: false, description: "Decay time"
    knob :"a/amp_env/sustain", (0.0..1.0).at(0.7), description: "Sustain level (of the peak)"
    knob :"a/amp_env/release", (0.0001.seconds..30000.ms).at(500.ms), clamp: false, description: "Release time"
    knob :"a/lp4/cutoff", (20.hz..20000.hz).at(5000.hz), description: "Cutoff frequency"
    knob :"a/lp4/resonance", (0.0..1.0).at(0.0), description: "Resonance (1 at the edge of self-oscillation)"
    knob :"a/lp4/drive", (0.0..16.0).at(0.0), description: "Saturation level: tanh(drive x) / drive (0 linear)"

    bpm 120
    key :c, :major
    riff = seq(A2, C3, E3, G3, key: :c).n8.loop.named(:riff)
    track(:a, riff) { |v|
      v.hz.saw.lp4(300) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.5
    }
  MBG

  # Loads +text+ into a new Session playing track :a; returns it.
  def load_old(text)
    MB::Sound.rewind
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
    MB::Sound::GraphIO.load(text, session: @session)
    MB::Sound::Session.with_context(session: @session) { MB::Sound.bg(:a) }
    4.times { @session.process_buffer }
    @session
  end

  it 'loads an older set (format 32) saved with a designed track as saved, and saves it again as format 33' do
    s = load_old(OLD_DESIGNED_SET)
    cut = s.knob_named(:"a/lp4/cutoff")
    rel = s.knob_named(:"a/amp_env/release")
    expect([cut.value, rel.value]).to eq([5000, 0.5])
    expect([cut.cell.defined, rel.cell.defined]).to eq([300, 0.2]) # (the code's numbers: the definitions)
    expect(s.designed_track?(:a)).to eq(true) # (as it was saved)
    lp4 = s.container?(:a).entry(:"lp4/cutoff").nodes.map(&:first).first
    expect(lp4.cell_of(:cutoff)).to equal(cut) # (the playing build reads it)

    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'again')
    expect(text).to start_with("# mb-sound set document").and include("graph #{MB::Sound::GraphIO::FORMAT},")
    # (before format 46: its drive stays before the filter, where it was then)
    expect(text).to include('lp4(300, drive_mode: :input)', 'amp_env(0.01, 0.1, 0.7, 0.2)')
    expect(text.scan(/^knob :"a\/[^"]+"/)).to contain_exactly('knob :"a/lp4/cutoff"', 'knob :"a/amp_env/release"')
  end

  it 'loads an older set whose designed envelope printed as set_time(..., knob(...)) chains, playing its knob' do
    text = OLD_DESIGNED_SET.sub('v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.5', 'v.amp_env(0.01, 0.1, 0.7, 0.2).set_time(:release, knob(:"a/amp_env/release")) * 0.5')
    s = load_old(text)
    rel = s.knob_named(:"a/amp_env/release")
    expect(rel.value).to eq(0.5)
    env = s.container?(:a).entry(:"amp_env/release").nodes.map(&:first).first
    expect(env.cell_of(:release)).to equal(rel)
    expect(s.knob_named(:"a/lp4/cutoff").value).to eq(5000)
  end

end

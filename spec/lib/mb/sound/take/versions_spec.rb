RSpec.describe(MB::Sound::Take::Versions) do
  let(:session) { MB::Sound::Session.new(realtime: false) }
  after { session.close }

  let(:start) { { bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 1r } }

  def render(replay)
    replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, tail: 0)
  end

  it 'gives the running code and format versions' do
    described_class.dirty # (the lookup #prefetch runs; #current never waits for it)
    v = described_class.current
    expect(v.keys).to eq(%i[commit dirty mb_sound graph_format library_format take_format])
    expect(v[:mb_sound]).to eq(MB::Sound::VERSION)
    expect(v[:graph_format]).to eq(MB::Sound::GraphIO::FORMAT)
    expect(v[:library_format]).to eq(MB::Sound::Library::FORMAT)
    if MB::Sound::Internal.checkout_dir
      expect(v[:commit]).to match(/\A\h{9}\z/)
      expect(v[:dirty]).to eq(true).or eq(false)
    end
    expect(described_class.current(dirty: false)[:dirty]).to eq(nil)
  end

  it 'never waits for the uncommitted-changes lookup when a take saves (dirty: nil until it is done)' do
    vs = described_class
    known, value, thread = %i[@dirty_known @dirty @prefetch].map { |k| vs.instance_variable_get(k) }
    gate = Queue.new
    vs.instance_variable_set(:@dirty_known, false)
    vs.instance_variable_set(:@prefetch, nil)
    allow(vs).to receive(:lookup_dirty) { gate.pop(timeout: 3); true } # (a slow git status)
    prefetch = vs.prefetch
    t = MB::Sound::Take.new(session: session)
    started = MB::U.clock_now
    text = t.to_ruby
    expect(MB::U.clock_now - started).to be < 2
    expect(text[/^  versions: .*$/]).to include('dirty: nil')
    expect(vs.prefetch).to equal(prefetch) # (one lookup at a time: the running one)
    gate << :go
    prefetch.join(5)
    expect(t.to_ruby[/^  versions: .*$/]).to include('dirty: true')
  ensure
    gate << :go
    prefetch&.join(5)
    { :@dirty_known => known, :@dirty => value, :@prefetch => thread }.each { |k, v| vs.instance_variable_set(k, v) }
  end

  # known-failures-1: take_spec's autosave example compared the autosave
  # with take.to_ruby read a moment later, and failed under load when the
  # `git status` autosave! started finished in between (the file said
  # `dirty: nil`, to_ruby `dirty: false`).  The autosave thread now joins
  # that lookup before its first write.  The gate holds the lookup open:
  # the old code wrote `dirty: nil` at once, every time.
  it 'has an autosave wait for the lookup it started, so every autosave has its answer' do
    vs = described_class
    known, value, thread = %i[@dirty_known @dirty @prefetch].map { |k| vs.instance_variable_get(k) }
    gate = Queue.new
    vs.instance_variable_set(:@dirty_known, false)
    vs.instance_variable_set(:@prefetch, nil)
    allow(vs).to receive(:lookup_dirty) { gate.pop(timeout: 10); false } # (a slow git status)
    t = MB::Sound::Take.new(session: session)
    path = t.autosave!(every: 0, dir: tmp_path('auto'))
    saver = t.instance_variable_get(:@autosave)
    waiting = ->(th) { th.backtrace.to_a.any? { |l| l.include?('join') } }
    wait_until!('the first autosave, or the autosave thread waiting on the lookup') { File.exist?(path) || waiting.(saver) }
    expect(File.exist?(path)).to eq(false), "written before the lookup finished: #{File.exist?(path) && File.read(path)[/^  versions: .*$/]}"
    gate << :go
    wait_until!('the first autosave') { File.exist?(path) }
    expect(File.read(path)[/^  versions: .*$/]).to include('dirty: false')
    expect(File.read(path)).to eq(t.to_ruby)
  ensure
    t&.stop_autosave(save: false)
    gate << :go
    vs.instance_variable_get(:@prefetch)&.join(5)
    { :@dirty_known => known, :@dirty => value, :@prefetch => thread }.each { |k, v| vs.instance_variable_set(k, v) }
  end

  # knobs fixes-2 (the maintainer, 2026-12-20: "wait for the git version
  # before saving"): every take.save, not only autosaves, waits for the
  # lookup, at most STATUS_TIMEOUT; in the console the write waits in a
  # background thread, so the console's thread never does.  The old code
  # wrote `dirty: nil` at once.
  context 'when a take saves before the uncommitted-changes lookup is done' do
    let(:vs) { described_class }
    let(:gate) { Queue.new }
    let(:take) { MB::Sound::Take.new(session: session) }

    around do |ex|
      known, value, thread = %i[@dirty_known @dirty @prefetch].map { |k| vs.instance_variable_get(k) }
      vs.instance_variable_set(:@dirty_known, false)
      vs.instance_variable_set(:@prefetch, nil)
      ex.run
    ensure
      gate << :go
      vs.instance_variable_get(:@prefetch)&.join(5)
      { :@dirty_known => known, :@dirty => value, :@prefetch => thread }.each { |k, v| vs.instance_variable_set(k, v) }
    end

    before { allow(vs).to receive(:lookup_dirty) { gate.pop(timeout: 10); false } } # (a slow git status)

    it 'waits where it is in a script, and writes the answer' do
      path = tmp_path('saved.rb')
      opener = Thread.new { sleep 0.3; gate << :go }
      expect { take.save(path) }.to output(/Saved the take to/).to_stdout
      opener.join
      expect(File.read(path)[/^  versions: .*$/]).to include('dirty: false')
    end

    it 'returns at once in the console and writes from a background thread once the answer is known' do
      allow(MB::Sound).to receive(:live?).and_return(true)
      path = tmp_path('saved_live.rb')
      text = take.to_ruby
      expect {
        started = MB::U.clock_now
        expect(take.save(path)).to eq(path)
        expect(MB::U.clock_now - started).to be < 2
        expect(File.exist?(path)).to eq(false)
        gate << :go
        expect(take.wait_for_saves).to eq(true)
      }.to output(/once the git version lookup finishes.*Saved the take to/m).to_stdout
      saved = File.read(path)
      expect(saved[/^  versions: .*$/]).to include('dirty: false')
      expect(saved.sub(/^  versions: .*$/, '')).to eq(text.sub(/^  versions: .*$/, ''))
    end
  end

  it 'writes the versions into the take header as Ruby that reads back as the same Hash' do
    t = MB::Sound::Take.new(session: session)
    text = t.to_ruby
    line = text[/^  versions: (.*),$/, 1]
    expect(line).to eq(MB::Sound::RubyValue.to_ruby(described_class.current))
    # (a take is a trusted script: eval is how it runs)
    script = eval(text.sub(/\.main\(ARGV, __FILE__\)\n\z/, "\n")[/^MB::Sound::Take::Replay\.new.*/m], TOPLEVEL_BINDING) # rubocop:disable Security/Eval
    expect(script.versions).to eq(described_class.current)
  end

  it 'replays a take saved on the same versions without a word' do
    r = MB::Sound::Take::Replay.new(**start, versions: described_class.current)
    expect { render(r) }.not_to output.to_stderr
    expect(r.check_versions).to eq(nil)
  end

  it 'warns once and replays anyway when the versions differ' do
    saved = described_class.current(dirty: false).merge(commit: 'abcdef012', graph_format: 3)
    r = MB::Sound::Take::Replay.new(**start, versions: saved) { |rp| rp.line(0r, [0r], 'bg :x, 0.1.constant') }
    frames = nil
    expect { frames = render(r) }.to output(/warning: .*commit abcdef012 -> .*graph_format 3 -> #{MB::Sound::GraphIO::FORMAT}.*may sound different; for the evening as it was, git checkout abcdef012\n\z/).to_stderr
    expect(frames).to be > 0
    expect { render(r) }.not_to output.to_stderr
  end

  # his-notes-2: the commit was read at each save, so a checkout while the
  # console was open put the new commit on what the old code played
  it 'keeps the commit mb-sound was loaded from when HEAD moves' do
    was = described_class.commit
    skip 'not a checkout' unless was
    gio = MB::Sound::GraphIO
    old = gio.instance_variable_get(:@library_version)
    gio.instance_variable_set(:@library_version, nil)
    allow(MB::Sound::Internal).to receive(:git_head) { |_dir, length: 7| ('ab' * 20)[0, length] }
    expect(described_class.current(dirty: false)[:commit]).to eq(was)
    expect(gio.library_version).to end_with("(#{was[0, 7]})")
    expect(MB::Sound::Take.new(session: session).to_ruby).to include("commit: '#{was}'").or include("commit: \"#{was}\"")
    # (git status compares with the new HEAD, which says nothing of the code)
    expect(described_class.send(:lookup_dirty)).to eq(nil)
  ensure
    gio&.instance_variable_set(:@library_version, old)
  end

  it 'names a dirty saved commit and an unknown one' do
    now = { commit: nil, mb_sound: '1', graph_format: 1, library_format: 1, take_format: 1 }
    expect(described_class.warning(now.merge(commit: 'abc', dirty: true), now)).to include('commit abc (dirty) -> unknown')
    expect(described_class.warning(now.merge(dirty: true), now)).to eq(nil)
  end

  it "says so for a take made by the rules before today's, on the same commit too (a checkout with changes)" do
    now = described_class.current(dirty: false)
    text = described_class.warning(now.except(:take_format).merge(dirty: true), now)
    expect(text).to include("take_format 1 -> #{described_class::FORMAT}").and include('may sound different')
    expect(text).not_to include('git checkout')
    expect(described_class.warning(now.merge(commit: 'abc', dirty: true), now)).to include('git checkout abc (and the changes it had, which no commit holds)')
  end

  it 'gives takes saved before versions a notice, not a warning' do
    r = MB::Sound::Take::Replay.new(**start)
    expect { render(r) }.to output(/note: this take was recorded before takes kept versions/).to_stdout # (stderr: the warning guard)
  end
end

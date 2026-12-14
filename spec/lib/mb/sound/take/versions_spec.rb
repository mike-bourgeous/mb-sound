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
    expect(v.keys).to eq(%i[commit dirty mb_sound graph_format library_format])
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
    expect(vs.prefetch).to eq(nil) # (one lookup at a time)
    gate << :go
    prefetch.join(5)
    expect(t.to_ruby[/^  versions: .*$/]).to include('dirty: true')
  ensure
    gate << :go
    prefetch&.join(5)
    { :@dirty_known => known, :@dirty => value, :@prefetch => thread }.each { |k, v| vs.instance_variable_set(k, v) }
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
    expect { frames = render(r) }.to output(/warning: .*commit abcdef012 -> .*graph_format 3 -> #{MB::Sound::GraphIO::FORMAT}.*behavior may differ/).to_stderr
    expect(frames).to be > 0
    expect { render(r) }.not_to output.to_stderr
  end

  it 'names a dirty saved commit and an unknown one' do
    now = { commit: nil, mb_sound: '1', graph_format: 1, library_format: 1 }
    expect(described_class.warning(now.merge(commit: 'abc', dirty: true), now)).to include('commit abc (dirty) -> unknown')
    expect(described_class.warning(now.merge(dirty: true), now)).to eq(nil)
  end

  it 'gives takes saved before versions a notice, not a warning' do
    r = MB::Sound::Take::Replay.new(**start)
    expect { render(r) }.to output(/note: this take was recorded before takes kept versions/).to_stdout # (stderr: the warning guard)
  end
end

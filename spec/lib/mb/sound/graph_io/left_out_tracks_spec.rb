require 'tmpdir'

# A set with a track that can't be written as code (his K102): a live save
# writes the rest and says so, at the console and at the top of the file, and
# never over a set that has the track.
RSpec.describe('saving a set without a track that has no code', :aggregate_failures) do
  before do
    @sessions = []
    @dir = Dir.mktmpdir
    allow(MB::Sound::GraphIO).to receive(:presets_dir).and_return(@dir)
    MB::Sound.live = true
  end

  after do
    @sessions.each(&:close)
    MB::Sound.live = false
    MB::Sound.rewind
    FileUtils.rm_rf(@dir)
  end

  def session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800).tap { |s| @sessions << s }
  def within(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }
  def file(name) = File.join(@dir, "#{name}.mbg.rb")

  # A set whose :lead names itself everywhere a track can be named; +odd+
  # gives it a block that reads an object from the code around it.
  def song(odd:)
    s = session
    within(s) do
      shared = seq(MB::Sound::C3).n4.loop.named(:shared)
      own = seq(MB::Sound::E3).n4.loop.named(:only_lead)
      knob :cut, 700.0, range: 100.0..8000.0
      track :two, shared, :acid
      gain = Object.new.then { |o| o.hash ? 1 : 0 }.then { |n| [n].each }
      if odd
        track(:lead, own) { |c| c.synth(voices: 1) { |v| v.hz.saw.lp4(900) * v.amp_env }.proc { |b| b * gain.size } }
      else
        track(:lead, own) { |c| c.synth(voices: 1) { |v| v.hz.saw.lp4(900) * v.amp_env } }
      end
      track(:pad, shared) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.amp_env }.duck(:lead, amount: 12.db) }
      scene :a, lead: { clip: own, level: -6.db }, two: { clip: shared, cutoff: 900 }
      mutes :both, :two, :lead
      mutes :alone, :lead
      meta :lead, from: 'a dream'
      section :a, 2, two: { cutoff: 500 }, lead: { level: 0.5 }
      flow { a 4, two: { cutoff: 700 }, lead: { level: 0.25 } }
      bg :two
      bg :lead
    end
    3.times { s.process_buffer }
    s
  end

  def save!(s, name = :song, **o) = within(s) { save! name, s.arrangement, **o }

  it 'writes the rest, says so at the console, at the top of the file, and as it loads, and the file plays' do
    s = song(odd: true)
    expect { save!(s) }.to output(/song was saved WITHOUT track :lead, which can't be written as code: the proc block uses gain/).to_stderr.and output(/Saved song/).to_stdout
    text = File.read(file(:song))
    expect(text.lines.first).to match(/\A# LEFT OUT: track :lead is not in this file: it can't be written as code, the proc block uses gain/)
    # (named only by the track that ducks to it, and in its own code, a comment)
    expect(text.lines.drop(1).grep(/lead/).map(&:strip)).to eq(['# only_lead = seq(E3, key: :c).n4.loop.named(:only_lead)', '# track(:lead, only_lead) { |c|', '}.duck(:lead, amount: 12.db)'])
    expect(text).to include("#     v.hz.saw.lp4(900) * v.amp_env\n")
    expect(text).to include('scene :a, two: { clip: shared, cutoff: 900 }', 'mutes :both, :two', 'section :a, 2, two: { cutoff: 500 }', 'a 4, two: { cutoff: 700 }')
    expect(text).not_to include('mutes :alone')

    q = session
    expect { MB::Sound::GraphIO.load(file(:song), session: q) }.to output(/LEFT OUT: track :lead/).to_stdout
    within(q) { bg :pad }
    expect { 20.times { q.process_buffer } }.not_to raise_error
    expect(q.arrangement.tracks.keys).to eq(%i[two pad])
  end

  it 'never replaces a set that has the track, until the save says without:' do
    save!(song(odd: false))
    whole = File.read(file(:song))
    expect(whole).to match(/^track\(:lead/)
    s = song(odd: true)
    expect { expect(save!(s)).to be_nil }.to output(/Not saved: the saved song has track :lead, which this save would lose: .*without: :lead replaces it anyway/).to_stderr
    expect(File.read(file(:song))).to eq(whole)
    expect { MB::Sound::GraphIO.save(file(:song), s.arrangement) }.to raise_error(MB::Sound::GraphIO::DumpError, /has track :lead/)
    expect(File.read(file(:song))).to eq(whole)

    expect { within(s) { save :song, s.arrangement, bump: true } }.to output(/song_v2 was saved WITHOUT/).to_stderr
    expect { save!(s, without: :lead) }.to output(/song was saved WITHOUT track :lead: the save asked for it/).to_stderr
    expect(File.read(file(:song)).lines.first).to match(/\A# LEFT OUT: track :lead is not in this file: the save asked/)
    # (a set already without it: nothing left to lose)
    expect { expect(save!(s)).to be_a(String) }.to output(/WITHOUT track :lead, which/).to_stderr
  end

  it 'keeps a bundle that has the track' do
    s = song(odd: false)
    within(s) { save! :song, s.arrangement, bundle: true }
    doc = File.join(@dir, 'song.mbg', 'song.mbg.rb')
    whole = File.read(doc)
    expect { expect(save!(song(odd: true))).to be_nil }.to output(/has track :lead/).to_stderr
    expect(File.read(doc)).to eq(whole)
  end

  it 'leaves out any track asked for, and refuses a name that is no track' do
    s = song(odd: false)
    text = MB::Sound::GraphIO.dump(s.arrangement, without: %i[two])
    expect(text.lines.drop(1).grep(/\btwo\b/)).to eq([])
    expect(text).to match(/^track\(:lead/)
    expect { MB::Sound::GraphIO.dump(s.arrangement, without: :nobody) }.to raise_error(ArgumentError, /no track :nobody/)
    expect { MB::Sound::GraphIO.dump(220.hz.saw, without: :two) }.to raise_error(ArgumentError, /without: goes with sets/)
  end

  it 'saves nothing when no track is left, when the trouble is no track\'s, or in a script' do
    s = session
    gain = [1].each
    within(s) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.amp_env }.proc { |b| b * gain.size } } }
    expect { expect(save!(s)).to be_nil }.to output(/Not saved: can't save this set yet: track :lead: the proc/).to_stderr
    m = song(odd: true)
    odd = [1].each
    within(m) { master { |x| x.proc { |b| b * odd.size } } }
    expect { expect(save!(m)).to be_nil }.to output(/Not saved: can't save this set yet: master.*track :lead/).to_stderr
    MB::Sound.live = false
    expect { MB::Sound::GraphIO.save(file(:song), song(odd: true).arrangement) }.to raise_error(MB::Sound::GraphIO::DumpError, /can't save this set yet/)
    expect(Dir.children(@dir)).to eq([])
  end
end

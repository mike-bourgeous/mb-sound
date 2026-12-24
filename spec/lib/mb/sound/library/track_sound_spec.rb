require 'fileutils'

# A track's tuned library instrument saved as a library entry
# (library-save-track-1): `save :name, :track`, `save!`, bump, the saved
# document's values and provenance, playing it back, and the calls a control
# surface needs (step; what differs from the sound and putting it back are
# the track's container's since live knobs M1b: `compare`, `revert`).
RSpec.describe MB::Sound::Library::TrackSound do
  let(:lib) { MB::Sound::Library }
  let(:user) { File.dirname(tmp_path('user/x')) }
  let(:clip) { -> { MB::Sound.seq(MB::Sound::F1.n4, MB::Sound::Ab1.n4, MB::Sound::C2.n2).loop } }

  around do |ex|
    old = ENV.to_h.slice('MB_SOUND_USER_PRESETS', 'MB_SOUND_PRESETS')
    ENV.delete('MB_SOUND_PRESETS')
    ENV['MB_SOUND_USER_PRESETS'] = user
    lib.reload!
    ex.run
  ensure
    ENV.delete('MB_SOUND_PRESETS')
    old.each { |k, v| ENV[k] = v }
    lib.reload!
  end

  before do
    @sessions = []
  end

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A non-realtime Session collecting its output, with track :bass playing
  # +entry+ on the clip and its knobs turned to +knobs+.
  def session(entry, **knobs)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(realtime: false, output: out)
    @sessions << s
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:bass, entry)
      MB::Sound.turn(:bass, **knobs) unless knobs.empty?
      # (the turns land before the clip starts: a turn glides briefly)
      4.times { s.process_buffer }
      MB::Sound.bg(:bass, clip.())
    end
    [s, out]
  end

  def run(s, n)
    MB::Sound::Session.with_context(session: s) { n.times { s.process_buffer } }
  end

  def quietly(&block)
    expect(&block).to output.to_stdout
  end

  # { param => [definition, now] } of track +name+'s edited knobs (its
  # container's: live knobs M1b), by param.
  def edits(s, name = :bass)
    s.container_track(name).knobs.select(&:edited?).to_h { |k| [MB::Sound::Session::Name[k.name].leaf, [k.cell.defined, k.latest_value]] }
  end

  it 'saves a track\'s tuned instrument as a new entry with its knobs as the values, plays it, and refuses to replace it' do
    s, = session(MB::Sound::L.inst.clean_reese, cutoff: 220.0, glide: 0.09)
    run(s, 4)
    MB::Sound::Session.with_context(session: s) do
      expect(described_class.entry(:bass).name).to eq(:clean_reese)
      expect(edits(s)).to eq(cutoff: [83.0, 220.0], glide: [0.035, 0.09])

      path = nil
      expect { path = MB::Sound.save(:reese_tuned, :bass) }.to output(/Saved reese_tuned \(preset :clean_reese tuned: cutoff, glide\) to .*reese_tuned\.mbg\.rb/).to_stdout
      expect(path).to eq(File.join(user, 'reese_tuned.mbg.rb'))
      doc = MB::Sound::GraphIO.parse(File.read(path))
      expect(doc.name).to eq('reese_tuned')
      expect(doc.declarations[:cutoff].default).to eq(220.0)
      expect(doc.declarations[:glide].default).to eq(0.09)
      expect(doc.declarations[:sweep].default).to eq(5.554)
      expect(doc.meta[:tuned_from]).to include(name: :clean_reese, shelf: :builtin)
      expect(doc.meta[:origin]).to eq(MB::Sound::L.inst.clean_reese.meta[:origin])
      expect(doc.description).to eq(MB::Sound::L.inst.clean_reese.about)

      # (the track plays what it saved, so nothing differs from its entry now)
      run(s, 2)
      expect(described_class.entry(:bass).name).to eq(:reese_tuned)
      expect(edits(s)).to eq({})

      expect { expect(MB::Sound.save(:reese_tuned, :bass)).to be_nil }.to output(/Not saved: reese_tuned exists .*bump: true saves :reese_tuned_v2/).to_stderr
      quietly { MB::Sound.save(:reese_tuned, :bass, bump: true) }
      expect(File.exist?(File.join(user, 'reese_tuned_v2.mbg.rb'))).to eq(true)
    end
  end

  it 'saves over the entry a track plays with save!, on the save shelf (a shipped preset is shadowed, never written)' do
    shipped = File.read(MB::Sound::L.inst.clean_reese.location)
    s, = session(MB::Sound::L.inst.clean_reese, cutoff: 150.0)
    run(s, 2)
    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.save!(:clean_reese, :bass) }.to output(/Saved clean_reese \(preset :clean_reese tuned: cutoff\) to .*user.*clean_reese\.mbg\.rb/).to_stdout
      expect(File.read(MB::Sound::Library::TrackSound.entry(:bass).location)).to include('(20.0..2000.0).at(150.0)')
      MB::Sound.turn(:bass, cutoff: 300.0)
      run(s, 2)
      expect { MB::Sound.save!(:clean_reese, :bass) }.to output(/Saved clean_reese .*tuned: cutoff.*\(replaced\)/).to_stdout
      expect(MB::Sound::GraphIO.parse(File.read(File.join(user, 'clean_reese.mbg.rb'))).declarations[:cutoff].default).to eq(300.0)
    end
    expect(File.read(MB::Sound::GraphIO.library_presets_dir + '/clean_reese.mbg.rb')).to eq(shipped)
  end

  # (surface-3: a control surface's "save as new" key; plain bump: true
  # puts a first save under a shipped preset's own name on the save shelf,
  # shadowing it)
  it 'saves as new with bump: :always, never under a name any entry has, a shipped one included' do
    s, = session(MB::Sound::L.inst.clean_reese, cutoff: 150.0)
    run(s, 2)
    MB::Sound::Session.with_context(session: s) do
      p1 = nil
      quietly { p1 = described_class.save(:bass, bump: :always) }
      expect(File.basename(p1)).to eq('clean_reese_v2.mbg.rb')
      expect(MB::Sound::L.inst.clean_reese.location).to start_with(MB::Sound::GraphIO.library_presets_dir) # (still the shipped one)
      MB::Sound.turn(:bass, cutoff: 300.0)
      run(s, 2)
      p2 = nil
      quietly { p2 = described_class.save(:bass, bump: :always) }
      expect(File.basename(p2)).to eq('clean_reese_v3.mbg.rb')
    end
  end

  it 'plays the saved entry back as the tuned track played, bit for bit' do
    tuned, = session(MB::Sound::L.inst.clean_reese, cutoff: 260.0, sweep: 2.0, glide: 0.07)
    path = nil
    MB::Sound::Session.with_context(session: tuned) { quietly { path = MB::Sound.save(:reese_tuned, :bass) } }
    # (the tuned track as it played, before the save switched it)
    reference, reference_out = session(MB::Sound::L.inst.clean_reese, cutoff: 260.0, sweep: 2.0, glide: 0.07)
    run(reference, 30)
    saved, saved_out = session(lib.index.entries(family: :preset, shadowed: true).find { |e| e.location == path })
    run(saved, 30)
    expected = reference_out.captured
    expect(expected.map { |c| c.abs.max }.max).to be > 0.01
    expect(saved_out.captured).to eq(expected)
    # (and differently from the entry it was tuned from)
    plain, plain_out = session(MB::Sound::L.inst.clean_reese)
    run(plain, 30)
    expect(plain_out.captured).not_to eq(expected)
  end

  it 'saves a bundled instrument (one with an audio asset) as a bundle of its own' do
    s, = session(MB::Sound::L.inst.grain_pad, density: 12.0)
    run(s, 2)
    path = nil
    MB::Sound::Session.with_context(session: s) { quietly { path = MB::Sound.save(:grains_sparse, :bass) } }
    expect(path).to eq(File.join(user, 'grains_sparse.mbg', 'grains_sparse.mbg.rb'))
    expect(File.file?(File.join(user, 'grains_sparse.mbg', 'assets', 'grain_source.flac'))).to eq(true)
    MB::Sound::Session.with_context(session: s) { expect(described_class.entry(:bass).name).to eq(:grains_sparse) }
    expect(MB::Sound::GraphIO.parse(File.read(path)).declarations[:density].default).to eq(12.0)
  end

  # (TrackSound's own revert went with live knobs M1b: the track's
  # container reverts every track's knobs; every_track_spec.rb)
  it 'reverts one knob or all of them to the entry\'s values through the track\'s container, as one change each' do
    s, = session(MB::Sound::L.inst.clean_reese, cutoff: 220.0, glide: 0.09, sweep: 3.0)
    run(s, 2)
    MB::Sound::Session.with_context(session: s) do
      expect(MB::Sound.revert(:"bass/glide")).to eq('revert: 1 back to the definition')
      run(s, 2)
      expect(s.knobs[:"bass/glide"].value).to eq(0.035)
      expect(edits(s).keys).to contain_exactly(:cutoff, :sweep) # (in path order: the inner cells come first since live knobs M3b)
      expect(MB::Sound.revert(:bass)).to eq('revert: 2 back to the definition')
      run(s, 2)
      expect(s.knobs[:"bass/cutoff"].value).to eq(83.0)
      expect(edits(s)).to eq({})
      expect(MB::Sound.revert(:bass)).to include('nothing to revert')
      expect { MB::Sound.revert(:"bass/cutof") }.to raise_error(ArgumentError, /cutoff/)
    end
  end

  # (live knobs M1a's UX test, bug 5: the save's rebuild printed ":lead
  # kept your edit: filter/drive 1.99526" and started unnamed nodes' edits
  # fresh, as a re-run of new code does)
  it 'saves a designed track quietly, its edits playing on, and says what the entry leaves out' do
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false))
    @sessions << s
    s.container_track!(:lead)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:lead, MB::Sound::L.inst.init)
      MB::Sound.bg(:lead, clip.())
      run(s, 2)
      MB::Sound.turn(:"lead/filter/drive", 6.db, smooth: 0)
      MB::Sound.turn(:"lead/env/attack", 0.01, smooth: 0)
      MB::Sound.turn(:"lead/cutoff", 700.hz, smooth: 0)
      MB::Sound.wire(:"lead/filter/drive", 1.hz.lfo, 3.db)
      run(s, 2)
      expect { MB::Sound.save(:lead_tuned, :lead) }.to output(
        /\ASaved lead_tuned \(preset :init tuned: cutoff\) to .*; not in it: filter\/cutoff\/env\/attack, filter\/drive, filter\/drive\/lfo \(inner edits and live cables play on here\)\n\z/
      ).to_stdout
      run(s, 250) # (past the next bar, where another instrument would land)
      expect(described_class.entry(:lead).name).to eq(:lead_tuned)
      expect(s.knob_named(:"lead/filter/cutoff/env/attack").value).to eq(0.01) # (an unnamed node's edit too: the entry plays what played)
      expect(s.knob_named(:"lead/filter/drive").value).to be_within(1e-9).of(6.db.to_f)
      expect(s.knob_named(:"lead/filter/drive").cable(:lfo)).not_to be_nil
    end
  end

  it 'steps to the next and previous entries of a kind on a shelf, wrapping around' do
    e = MB::Sound::L.inst.clean_reese
    list = lib.index.entries(kind: :instrument, shadowed: true).select { |x| x.shelf.name == e.shelf.name }.uniq { |x| [x.family, x.name] }.sort_by { |x| [x.name.to_s, x.family.to_s] }
    i = list.index { |x| x.name == e.name }
    expect(described_class.step(e, 1)).to eq(list[i + 1])
    expect(described_class.step(e, -1)).to eq(list[i - 1])
    expect(described_class.step(list.last, 1)).to eq(list.first)
  end

  it 'refuses tracks it can\'t save, and a document that wouldn\'t load, writing nothing' do
    s, = session(MB::Sound::L.inst.bell)
    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.save(:bell_tuned, :bass) }.to raise_error(ArgumentError, /Not saved: save: track :bass plays struck :bell, which has no graph document/)
      # (a track of your own code saves by name: source_spec.rb; not over nothing)
      MB::Sound.track(:pad) { |c| c.synth { |v| v.hz.sine * v.amp_env } }
      expect { described_class.save(:pad) }.to raise_error(ArgumentError, /track :pad plays its own patch/)
      expect { MB::Sound.save(:x, :nope) }.to raise_error(ArgumentError, /:nope is a name; save takes a graph .*or a track playing a library instrument/)

      MB::Sound.track(:bass, MB::Sound::L.inst.clean_reese)
      good = described_class.method(:text)
      allow(described_class).to receive(:text) { |*a, **k|
        text, changed, e = good.call(*a, **k)
        [text.sub('param :glide,', 'param :midi,').gsub('glide(glide,', 'glide(midi,'), changed, e]
      }
      expect { MB::Sound.save(:reese_bad, :bass) }.to raise_error(ArgumentError, /Not saved: reese_bad: param :midi has the name of the document's input; rename it/)
    end
    expect(Dir.exist?(user) ? Dir.children(user).grep(/bell_tuned|pad_x|reese_bad/) : []).to eq([])
  end

  # The save-time guard as a sweep: every shipped graph document instrument
  # with params saves from a track (each param at the far end of its
  # range) into a document that loads, so no shipped knob has a name the
  # loader refuses (a knob `open` saved but never loaded; an effect param
  # `input` met its document's input).
  it 'saves every shipped instrument document with its knobs turned into a document that loads' do
    entries = lib.index.entries(kind: :instrument, family: :preset)
      .select { |e| e.shelf.shipped? && e.settings.is_a?(Hash) && e.settings[:document] && !e.params.empty? }
    expect(entries.length).to be > 40
    entries.each do |e|
      values = e.params.values.select { |p| p.numeric? && p.range }.to_h { |p|
        lo, hi = MB::Sound::Param.magnitude(p.range.begin).to_f, MB::Sound::Param.magnitude(p.range.end).to_f
        d = MB::Sound::Param.magnitude(p.default).to_f
        [p.name, (d - lo).abs > (hi - d).abs ? lo : hi]
      }
      text, changed = described_class.entry_text(e, values, :"#{e.name}_tuned")
      expect(described_class.check(text, e.name, base_dir: File.dirname(e.location))).to eq(true), e.name.to_s
      expect(changed.keys).to match_array(values.reject { |k, v| (v - MB::Sound::Param.magnitude(e.params[k].default).to_f).abs < 1e-12 }.keys), e.name.to_s
    end
  end
end

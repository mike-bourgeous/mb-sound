require 'fileutils'
require_relative '../../../support/sf2_writer'

# The library core (library-core-1; design/notes/library.md): entries, the
# index, Presettable, shelves and library files, save/save!/bump, collect,
# promote, the L heads, and Param positions.
RSpec.describe MB::Sound::Library do
  let(:lib) { MB::Sound::Library }
  let(:index) { lib.index }
  let(:user) { File.dirname(tmp_path('user/x')) }

  around do |ex|
    old = ENV.to_h.slice('MB_SOUND_USER_PRESETS', 'MB_SOUND_PRESETS')
    ENV.delete('MB_SOUND_PRESETS')
    ENV['MB_SOUND_USER_PRESETS'] = user
    lib.reload!
    index.clear_uses
    ex.run
  ensure
    ENV.delete('MB_SOUND_PRESETS')
    old.each { |k, v| ENV[k] = v }
    lib.reload!
  end

  def write(rel, text, dir: user)
    path = File.join(dir, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    lib.reload!
    path
  end

  def render(graph, n = 20, size = 512)
    SpecBuffers.join(Array.new(n) { b = graph.sample(size); b&.dup })
  end

  describe MB::Sound::Library::Entry do
    it 'is a frozen value with checked fields and words for the heads' do
      e = lib::Entry.new(name: :dark_hall, kind: :effect, family: :reverb, tags: ['Dark', :big], about: 'x', settings: { decay: [1, 2] })
      expect(e).to be_frozen
      expect(e.tags).to eq(%i[dark big])
      expect(e.settings).to be_frozen
      expect(e.settings[:decay]).to be_frozen
      expect(e.words).to eq(%i[reverb dark big])
      expect(e.name_words).to eq(%i[dark hall])
      expect { lib::Entry.new(name: 'x', kind: :effect, family: :reverb) }.to raise_error(ArgumentError, /Symbols/)
      expect { lib::Entry.new(name: :x, kind: :sound, family: :reverb) }.to raise_error(ArgumentError, /Unknown entry kind/)
      expect { lib::Entry.new(name: :x, kind: :effect, family: :reverb).call }.to raise_error(ArgumentError, /holds data only/)
    end
  end

  describe MB::Sound::Presettable do
    let(:fresh) { lib::Index.new }

    before { allow(lib).to receive(:index).and_return(fresh) }

    def klass(&block)
      Class.new do
        extend MB::Sound::Presettable
        class_eval(&block)
      end
    end

    it 'declares presets with the class DSL line and looks them up with suggestions' do
      k = klass {
        preset_family :wobble, kind: :effect, label: 'wobble mode', keys: %i[rate depth], apply: ->(name, x, **o) { [name, x, o] }
        param :rate, 1.0, range: 0.1..10.0, curve: :exp, unit: 'Hz'
        preset :slow, rate: 0.5, depth: 0.2, tags: %i[gentle], about: 'Slow', aliases: %i[lazy]
        preset :fast, rate: 6.0, depth: 0.1, tags: %i[nervous]
      }
      expect(k.preset_names).to eq(%i[slow fast])
      expect(k.preset_settings(:slow)).to eq(rate: 0.5, depth: 0.2)
      expect(k.preset_settings(:lazy)).to eq(rate: 0.5, depth: 0.2)
      expect(k.preset?(:fast)).to be(true)
      expect(k.preset?(:medium)).to be(false)
      expect(k.presets[:slow].params[:rate].default).to eq(0.5)
      expect(k.presets[:slow].location).to match(/library_spec\.rb:\d+/)
      expect(k.presets[:fast].(:sig, x: 1)).to eq([:fast, :sig, { x: 1 }])
      expect { k.preset_entry(:slwo) }.to raise_error(ArgumentError, /Unknown wobble mode :slwo \(:slow, :fast\)\nDid you mean\?  :slow/)
      expect { k.class_eval { preset :odd, speed: 1 } }.to raise_error(ArgumentError, /wobble :odd: unknown setting :speed/)
    end

    it 'raises for a repeated shipped name and for a name that is another entry\'s tag' do
      k = klass {
        preset_family :wobble, kind: :effect
        preset :slow, tags: %i[gentle]
      }
      expect { k.class_eval { preset :slow } }.to raise_error(lib::Collision, /wobble :slow is defined twice/)
      expect { k.class_eval { preset :gentle } }.to raise_error(lib::Collision, /named like a tag of wobble :slow/)
      expect { k.class_eval { preset :warm, tags: %i[slow] } }.to raise_error(lib::Collision, /has tag :slow, the name of wobble :slow/)
      expect { k.class_eval { preset :wobble } }.to raise_error(lib::Collision, /named like the wobble family/)
    end
  end

  describe 'the shipped entries' do
    it 'are free of collisions and problems, and every family preset can be used or read' do
      expect(index.problems).to eq([])
      shipped = index.entries(shadowed: true).select { |e| e.shelf.shipped? }
      expect(index.conflicts.keys & shipped.map { |e| [e.family, e.name] }).to eq([])
      expect(shipped.map(&:kind).uniq).to include(:instrument, :effect, :kit, :master, :set, :envelope, :sample_edit)
      families = lib.families
      shipped.each do |e|
        expect(families).to have_key(e.family), e.label
        expect(e.builder || e.settings).not_to be_nil, e.label
        expect(e.to_ruby).to be_a(String)
        expect(e.head_path).to start_with('L.')
        # Every tag is a word, and no name is another entry's tag under the
        # same head (a sub-namespace's names live in their family, L.gen.beat.techno,
        # and narrow like tags under the head: Entry#namespaced?)
        others = shipped.select { |o| o.kind == e.kind && !o.equal?(e) }
        expect(others.flat_map(&:tags)).not_to include(e.name), e.label unless e.namespaced?
        expect(e.head_path).to eq("L.#{lib::HEADS.key(e.kind)}.#{e.family}.#{e.name}") if e.namespaced?
      end
    end

    it 'name each instrument and kit once across families, the struck glass winning (maintainer, 2026-10-31)' do
      listed = index.entries.select { |e| e.shelf.shipped? && %i[instrument kit].include?(e.kind) }
      dups = listed.group_by(&:name).select { |_, l| l.length > 1 }.transform_values { |l| l.map(&:family) }
      expect(dups).to eq({})
      expect(MB::Sound::L.inst.glass.family).to eq(:struck)
      expect(MB::Sound::L.inst.sq80_glass.location).to end_with('presets/sq80_glass.mbg.rb')
      # SQ-80 patches answer under their documents' sq80_ names; every one has its document
      sq80 = index.entries(family: :sq80).select { |e| e.shelf.shipped? }
      expect(sq80.map(&:name)).to include(:classic, :glass)
      sq80.each { |e| expect(listed.map(&:name)).to include(:"sq80_#{e.name}") }
      expect(listed.map(&:family)).not_to include(:sq80)
      expect(MB::Sound::SQ80.patch(:glass).name).to eq(:glass) # (the family's own lookups are unchanged)
    end

    it 'keep the class presets as they were (bit for bit)' do
      g = MB::Sound::GraphNode
      expect(g::Reverb.preset_settings(:hall)).to include(loop_extra: 0, seed: 5)
      expect(g::Reverb.presets[:plate].about).to eq('Dense and bright, a short plate (room-size layout)')
      expect(g::Chorus.mode(:juno)).to eq(rates: [0.513], min: 0.00166, max: 0.00535)
      expect(g::ModalResonator.from_preset(:tam_tam).glide).to eq(0.8)
      expect(MB::Sound::Envelope::Curves.values(:snappy)).to eq([24, 90, 60])
      expect(MB::Sound::Envelope::Curves.shape(:pad)).to eq(:s)
      expect(MB::Sound::Envelope.preset_settings(:amp_env)[:sensitivity]).to eq(-18.db..0.db)
      expect(MB::Sound::Sample::Lofi.preset_settings(:sp1200)).to eq(rate: 26_040, bits: 12, input_filter: false, filter: nil, read: :drop)
      expect(g::DynamicsMethods::Squeeze.preset_settings(:eleven)[:depth]).to eq(1.0)
      expect(MB::Sound::Mastering.from_preset(:club).title).to eq('Club: loud, low crest, mono lows')
      expect(MB::Sound::SQ80.patch(:classic).settings).to eq(transpose: -12, level: 1.99)
    end
  end

  describe 'library files on shelves' do
    let(:file) do
      <<~RUBY
        library 1
        wide = 0.6
        reverb :big_plate, room_size: wide, decay: 3.5, damping: 0.4, seed: 2,
          tags: %i[glassy], about: 'A big bright plate'
        chain :dubby, tags: %i[echo] do |sig|
          space = knob :space, 0.3, description: 'Echo level'
          sig + sig.delay(3.n16, feedback: space * 0.7, wet: space)
        end
        instrument :glass_keys, tags: %i[keys], about: 'Two detuned triangles' do |midi|
          cut = knob :cut, (300.hz..8000.hz).at(2400.hz)
          midi.synth { |v| (v.hz.triangle + v.hz.transpose(0.07).triangle).lp4(cut) * v.amp_env * 0.3 }
        end
        clip :walk_a, seq(A2, C3, E3, G3).n8.loop, tags: %i[walking]
      RUBY
    end

    it "loads a reverb preset's Range and Array of shifts (reverb-shift-4)" do
      write('fx/shifts.rb', <<~RUBY)
        library 1
        reverb :climber, room_size: 0.6, decay: 2, shift: 15..25, seed: 2
        reverb :twoway, room_size: 0.6, decay: 2, shift: [2, -2], diffusion_shift: -3..3, seed: 2
      RUBY
      { climber: { shift: 15..25 }, twoway: { shift: [2, -2], diffusion_shift: -3..3 } }.each do |name, o|
        expect(MB::Sound::GraphNode::Reverb.preset_settings(name)).to include(o)
        expect(render(220.hz.saw.reverb(name))).to eq(render(220.hz.saw.reverb(room_size: 0.6, decay: 2, seed: 2, makeup: MB::Sound::GraphNode::Reverb::OldLevels::OWN, **o)))
      end
    end

    it 'adds class presets, instruments, chains, and clips, found by name and used' do
      write('fx/mine.rb', file)
      expect(MB::Sound::GraphNode::Reverb.preset_names).to include(:big_plate)
      a = render(220.hz.saw.reverb(:big_plate))
      b = render(220.hz.saw.reverb(room_size: 0.6, decay: 3.5, damping: 0.4, seed: 2, makeup: MB::Sound::GraphNode::Reverb::OldLevels::OWN))
      expect(a).to eq(b)

      e = index.lookup(:preset, :glass_keys)
      expect(e.kind).to eq(:instrument)
      expect(e.shelf.name).to eq(:user)
      expect(e.params[:cut].default.frequency).to eq(2400)
      expect(e.location).to end_with('fx/mine.rb:9')
      expect(index.lookup(:reverb, :big_plate).source).to eq("wide = 0.6\n" + file.lines[2..3].join.chomp)

      rack = MB::Sound.preset(:glass_keys)
      expect(rack).to be_a(MB::Sound::Rack)
      expect(rack.kind).to eq(:instrument)
      synth = MB::Sound.preset(:glass_keys, midi: MB::Sound::Notes.new(MB::Sound.seq(MB::Sound::C3).n4))
      expect(synth).to be_a(MB::Sound::Synth)
      expect(render(synth, 10).abs.max).to be > 0.01
      expect(MB::Sound.preset(:dubby)).to be_a(MB::Sound::Rack)
      expect(index.lookup(:clip, :walk_a).call.events.length).to eq(4)
      expect(index.uses.map(&:label)).to include('reverb :big_plate', 'preset :glass_keys', 'preset :dubby')
    ensure
      MB::Sound::Session.existing&.close
    end

    it 'keeps an entry line\'s meta: as the entry\'s description, never its index (metadata-2)' do
      write('fx/described.rb', <<~RUBY)
        library 1
        reverb :dusty_room, decay: 1.5, tags: %i[small], about: 'A small room',
          meta: { author: 'mb', notes: ['from the old demo'], tags: [:huge], about: 'not searched', pack: :demo }
        clip :walk_b, seq(A2, C3).n8.loop, meta: { license: 'CC0-1.0' }
      RUBY
      e = index.lookup(:reverb, :dusty_room)
      expect(e.meta).to eq(author: 'mb', notes: ['from the old demo'], tags: [:huge], about: 'not searched', pack: :demo)
      expect(e.tags).to eq([:small])
      expect(e.about).to eq('A small room')
      expect(index.lookup(:clip, :walk_b).meta.license).to eq('CC0-1.0')
      expect(MB::Sound::GraphNode::Reverb.preset_settings(:dusty_room)).not_to have_key(:meta)
      # (a search for a word only its metadata holds finds nothing)
      expect(index.find('huge').entries.map(&:name)).not_to include(:dusty_room)
      expect(index.find('small').entries.map(&:name)).to include(:dusty_room)

      write('fx/bad_meta.rb', "library 1\nreverb :z1, decay: 2, meta: { by: 220.hz }\n")
      expect { lib::FileLoader.load(File.join(user, 'fx/bad_meta.rb'), shelf: lib.shelf(:user)) }.to raise_error(MB::Sound::GraphIO::LoadError, /plain values only/)
    end

    it 'refuses files outside the format, listing them as problems' do
      write('bad.rb', "reverb :x, decay: 2\nif true then 1 end\n")
      write('typo.rb', "reverb :y, decya: 2\n")
      write('verb.rb', "shout :z\n")
      problems = nil
      expect { problems = index.problems.join("\n") }.to output(/Library: user: file .*bad\.rb.*\(skipped\)/).to_stderr
      expect(problems).to match(/bad\.rb.*if/)
      expect(problems).to match(/typo\.rb:1: reverb :y: unknown setting :decya \(did you mean decay\?\)/)
      expect(problems).to match(/verb\.rb:1: a library file holds entries/)
      expect(MB::Sound::GraphNode::Reverb.preset?(:y)).to be(false)
      expect { lib::FileLoader.load(File.join(user, 'bad.rb'), shelf: lib.shelf(:user)) }.to raise_error(MB::Sound::GraphIO::LoadError, /bad\.rb:2/)
    end

    it 'lets a user shelf shadow a built-in with a warning once, and find shows it' do
      write('fx/hall.rb', "reverb :hall, room_size: 0.9, decay: 5, tags: %i[huge]\n")
      expect { expect(MB::Sound::GraphNode::Reverb.preset_settings(:hall)).to eq(room_size: 0.9, decay: 5) }
        .to output(/Library: reverb :hall from .*fx\/hall\.rb:1 shadows the builtin shelf's/).to_stderr
      expect { MB::Sound::GraphNode::Reverb.preset_settings(:hall) }.not_to output.to_stderr
      expect(index.conflicts[[:reverb, :hall]].map { |e| e.shelf.name }).to eq([:builtin])
      expect(MB::Sound.find('hall huge').to_s).to match(/L\.fx\.hall +effect +user +name, tag huge +\(shadows builtin\)/)
    end
  end

  describe 'find' do
    it 'ranks entries matching every word, names over tags over descriptions, and explains why' do
      r = MB::Sound.find('dnb reese')
      expect(r.first.name).to eq(:dnb_reese)
      expect(r.hits.first.why).to eq(['name dnb', 'name reese'])
      expect(r.entries).to all(satisfy { |e| e.name.to_s.include?('reese') })
      expect(MB::Sound.find(:hall).first.name).to eq(:hall)
      bright = MB::Sound.find(:bright, kind: :effect)
      expect(bright.entries.map(&:kind).uniq).to eq([:effect])
      expect(bright.entries.map(&:name)).to include(:plate, :glass)
      expect(MB::Sound.find('zzzz').to_s).to eq('Nothing in the library matches zzzz')
    end
  end

  describe 'save, save!, and bump' do
    let(:graph) { MB::Sound::GraphIO.load("inputs :input\nparam :mix, 0.25\ninput * mix", inputs: { input: 1.constant }) }

    it 'never replaces a preset with save, replaces with save!, and bumps versions' do
      path = nil
      expect { path = MB::Sound.save(:quarter, graph, tags: %i[test quiet], about: 'A quarter') }.to output(/Saved quarter to .*quarter\.mbg\.rb \(committed\)/).to_stdout
      expect(path).to eq(File.join(user, 'quarter.mbg.rb'))
      doc = MB::Sound::GraphIO.parse(path)
      expect(doc.header[:tags]).to eq(%i[test quiet])
      expect(doc.description).to eq('A quarter')
      expect(index.lookup(:preset, :quarter, note: false)).to be_nil # (documents aren't file entries)
      expect(MB::Sound.find('quiet test').first.name).to eq(:quarter)

      expect { expect(MB::Sound.save(:quarter, graph)).to be_nil }.to output(/Not saved: quarter exists .*bump: true saves :quarter_v2/).to_stderr
      expect { MB::Sound.save(:quarter, graph, bump: true) }.to output(/Saved quarter_v2 to/).to_stdout
      expect { MB::Sound.save(:quarter, graph, bump: true) }.to output(/Saved quarter_v3 to/).to_stdout
      expect { MB::Sound.save(:quarter_v3, graph, bump: true) }.to output(/Saved quarter_v4 to/).to_stdout
      other = MB::Sound::GraphIO.load("inputs :input\nparam :mix, 0.5\ninput * mix", inputs: { input: 1.constant })
      expect { MB::Sound.save!(:quarter, other) }.to output(/Saved quarter to .*\(replaced\) \(committed\)/).to_stdout
      expect(MB::Sound::GraphIO.parse(path).header[:tags]).to eq(%i[test quiet]) # (kept by save!)

      log = `git -C #{user} log --format=%s`.lines.map(&:chomp)
      expect(log.first).to eq('mb-sound: save :quarter (replaced)')
      expect(log.length).to eq(5)
    end

    # sd-ux-fixes-1 (the review's #3): `save :ghost_lead, :lead` printed
    # "Saved" and wrote a document whose body was `:lead`
    it 'refuses a name or anything else that isn\'t a graph, saying what save takes, and writes nothing' do
      expect { MB::Sound.save(:ghost_lead, :lead) }.to raise_error(ArgumentError, /save :ghost_lead, \.\.\.: :lead is a name; save takes a graph .*`ruby set` prints its track :lead line.*nothing was saved/)
      expect { MB::Sound.save!(:ghost_lead, 'lead') }.to raise_error(ArgumentError, /save! :ghost_lead, \.\.\.: "lead" isn't a graph/)
      track = MB::Sound::Arrangement::Track.new(name: :lead)
      expect { MB::Sound.save(:ghost_lead, track) }.to raise_error(ArgumentError, /track :lead is a track .*not a graph/)
      expect(File.exist?(File.join(user, 'ghost_lead.mbg.rb'))).to eq(false)
      live = MB::Sound.live?
      MB::Sound.live = true
      expect { expect(MB::Sound.save(:ghost_lead, :lead)).to be_nil }.to output(/:lead is a name/).to_stderr
    ensure
      MB::Sound.live = live
    end
  end

  # (fixes-21, the maintainer 2026-12-01: descriptions say what a sound is,
  # "at least by default and in persona sessions"; where it came from is
  # metadata, `entry.meta[:origin]`)
  it 'describes every shipped entry by its sound, keeping where it came from in metadata' do
    provenance = /persona|fictional|research branch|research-|bin\/|Bench|first made by|maintainer|\b[a-z]+(-[a-z0-9]+)*-\d+\b/
    texts = index.entries.flat_map { |e|
      params = (e.params rescue {}) || {}
      [["#{e.head_path rescue e.name} about", e.about], *params.map { |n, p| ["#{e.name} #{n}", p.description] }]
    }
    bad = texts.select { |_, t| t.is_a?(String) && t.match?(provenance) }
    expect(bad).to eq([])
    expect(texts.length).to be > 200
    expect(MB::Sound::L.inst.jungle_pad.meta[:origin]).to include('persona panel')
    expect(MB::Sound::Genre.names.map { |g| MB::Sound::Genre[g].about }.grep(provenance)).to eq([])
  end

  describe 'library format 2: tweens play once (fixes-21)' do
    after { MB::Sound::Session.existing&.close }

    def swept(name, loop_text, version)
      write("ins/#{name}.rb", <<~RUBY)
        library #{version}
        instrument :#{name} do |midi|
          midi.synth { |v| v.hz.saw.lp4(tween([200.hz, 4000.hz], 1.n32#{loop_text})) * 0.2 }
        end
      RUBY
      render(MB::Sound.preset(name, midi: MB::Sound::Notes.new(MB::Sound.seq(MB::Sound::C3).n1)), 40)
    end

    it 'loads format 1 tweens without loop: looping, as they played then, and format 2 ones once' do
      old = swept(:sw_old, '', 1)
      expect(old).to eq(swept(:sw_loop, ', loop: true', 2))
      once = swept(:sw_new, '', 2)
      expect(once).to eq(swept(:sw_once, ', loop: false', 2))
      expect((once - old).abs.max).to be > 0.01
    end

    it 'plays a format 2 file\'s SoundFont instrument as ends: :sample, as it played then (library format 3)' do
      dir = File.join(user, 'ins')
      FileUtils.mkdir_p(dir)
      font = SF2Writer.layered_piano(File.join(dir, 'piano.sf2'), release: -1200)
      body = "instrument :%s do |midi|\n  sf2(\"piano.sf2\", 0).sampler(midi, voices: 1)\nend\n"
      write('ins/keys.rb', "library 2\n#{format(body, 'old_keys')}")
      write('ins/now.rb', "library #{MB::Sound::Library::FORMAT}\n#{format(body, 'new_keys')}")
      # (one voice, a note every 2 s held for 1 s: the lane is reused after
      # its voice ended)
      clip = MB::Sound.seq(MB::Sound::C4, MB::Sound::Rest, MB::Sound::E4, MB::Sound::Rest).n2.loop
      old = render(MB::Sound.preset(:old_keys, midi: MB::Sound::Notes.new(clip)).mixdown, 200)
      now = render(MB::Sound.preset(:new_keys, midi: MB::Sound::Notes.new(clip)).mixdown, 200)
      kept = render(MB::Sound.sf2(font, 0, ends: :sample, dc: :keep).sampler(clip, voices: 1).mixdown, 200) # (dc: :keep: library format 4)
      ends = render(MB::Sound.sf2(font, 0).sampler(clip, voices: 1).mixdown, 200)
      expect(old).to eq(kept)
      expect(now).to eq(ends)
      expect((kept - ends).abs.max).to be > 1e-3
    end

    it 'adds loop: true to a format 1 statement it promotes into a format 2 file' do
      project = File.dirname(tmp_path('song/x'))
      FileUtils.mkdir_p(project)
      File.write(File.join(project, 'Gemfile'), "gem 'mb-sound'\n")
      Dir.chdir(project) do
        write('presets/ins/old.rb', "library 1\ninstrument :sw_old2 do |midi|\n  midi.synth { |v| v.hz.saw.lp4(tween([200.hz, 4000.hz], 1.n32)) * 0.2 }\nend\n", dir: project)
        expect { MB::Sound.promote(:sw_old2) }.to output(/Promoted/).to_stdout
        text = File.read(File.join(user, 'ins/old.rb'))
        expect(text).to start_with("library #{MB::Sound::Library::FORMAT}\n")
        expect(text).to include('tween([200.hz, 4000.hz], 1.n32, loop: true)')
      end
    end
  end

  describe 'collect and promote' do
    let(:project) { File.dirname(tmp_path('song/x')) }

    before do
      FileUtils.mkdir_p(project)
      File.write(File.join(project, 'Gemfile'), "gem 'mb-sound'\n")
      write('fx/mine.rb', "reverb :big_plate, room_size: 0.6, decay: 3.5, tags: %i[glassy]\n")
    end

    it 'copies the presets a song used into its presets/, pinned without warnings, and promotes them back out' do
      Dir.chdir(project) do
        lib.reload!
        expect(lib.shelves.map(&:name)).to eq(%i[session project user builtin])
        220.hz.saw.reverb(:big_plate)
        220.hz.saw.reverb(:hall)
        done = nil
        expect { done = MB::Sound.collect }.to output(/Collected reverb :big_plate from the user shelf to presets\/fx\/mine\.rb/).to_stdout
        expect(done.map { |e, _| e.name }).to eq(%i[big_plate hall]) # (built-ins stay with the gem, pinned)
        expect(done.last[1]).to eq(File.join(File.realpath(project), 'presets/pins.rb')) # (from Dir.pwd: resolved)
        expect(File.read(File.join(project, 'presets/fx/mine.rb'))).to eq("library #{MB::Sound::Library::FORMAT}\n\nreverb :big_plate, room_size: 0.6, decay: 3.5, tags: %i[glassy]\n")
        expect { expect(index.lookup(:reverb, :big_plate).shelf.name).to eq(:project) }.not_to output.to_stderr
        expect { MB::Sound.collect }.to output(/Nothing to collect|already in/).to_stdout

        expect { MB::Sound.collect(builtin: true, only: [:hall]) }.to output(/Collected reverb :hall from the builtin shelf to presets\/reverb\.rb/).to_stdout
        lib.reload!
        expect { expect(MB::Sound::GraphNode::Reverb.preset_settings(:hall)).to eq(MB::Sound::GraphNode::Reverb.presets[:hall].settings) }.not_to output.to_stderr
        expect(index.lookup(:reverb, :hall).shelf.name).to eq(:project)
        expect(render(220.hz.saw.reverb(:hall))).to eq(MB::Sound.with_seed(1) { render(220.hz.saw.reverb(**index.conflicts[[:reverb, :hall]].first.settings)) })

        # A song preset onto the user shelf: never over a different one
        write('presets/fx/song.rb', "chorus :song_juno, rates: [0.2], min: 0.001, max: 0.004, tags: %i[gentle]\n", dir: project)
        expect { MB::Sound.promote(:song_juno, family: :chorus) }.to output(/Promoted chorus :song_juno from the project shelf to .*user\/fx\/song\.rb \(committed\)/).to_stdout
        expect(File.read(File.join(user, 'fx/song.rb'))).to include('chorus :song_juno, rates: [0.2]')
        write('presets/fx/song.rb', "chorus :song_juno, rates: [0.3], min: 0.001, max: 0.004\n", dir: project)
        expect { expect(MB::Sound.promote(:song_juno, family: :chorus)).to be_nil }.to output(/Not copied: chorus :song_juno differs/).to_stderr
        expect { MB::Sound.promote!(:song_juno, family: :chorus) }.to output(/\(replaced\)/).to_stdout
        expect(File.read(File.join(user, 'fx/song.rb'))).to eq("library #{MB::Sound::Library::FORMAT}\n\nchorus :song_juno, rates: [0.3], min: 0.001, max: 0.004\n")
      end
    end

    it 'pins the built-ins a song used, warning when one changed since (maintainer, 2026-10-31: "Pin instead")' do
      Dir.chdir(project) do
        lib.reload!
        220.hz.saw.reverb(:hall)
        MB::Sound.preset(:dnb_sub, midi: MB::Sound.seq(MB::Sound::C2).n8)
        version = MB::Sound::GraphIO.library_version
        expect { MB::Sound.collect }.to output(/Pinned built-in reverb :hall \(mb-sound #{Regexp.escape(version)}\) in presets\/pins\.rb\nPinned built-in preset :dnb_sub/).to_stdout
        pins = File.join(project, 'presets/pins.rb')
        text = File.read(pins)
        expect(text).to start_with("library #{MB::Sound::Library::FORMAT}\n\n# Built-in presets this song used, pinned by collect")
        hall = lib::Pins.fingerprint(MB::Sound::GraphNode::Reverb.presets[:hall])
        expect(hall).to match(/\A\h{16}\z/)
        expect(text).to include(%(pin :reverb, :hall, mb_sound: #{version.inspect}, fingerprint: "#{hall}"))
        expect(text).to match(/pin :preset, :dnb_sub, mb_sound: .*, fingerprint: "\h{16}"/)
        expect(index.pins.map(&:label).first(2)).to eq(['reverb :hall', 'preset :dnb_sub']) # (then what dnb_sub's voice looked up: envelope :env, ...)
        expect { MB::Sound.collect }.to output(/Built-in reverb :hall is already pinned/).to_stdout
        expect(File.read(pins)).to eq(text)

        # The built-in changed since (here: the pin's fingerprint): loading warns once, collect pins it again
        File.write(pins, text.sub(hall, '0123456789abcdef'))
        lib.reload!
        expect { MB::Sound::GraphNode::Reverb.preset_settings(:hall) }.to output(/Library: the built-in reverb :hall has changed since this song pinned it with mb-sound .*presets\/pins\.rb:4.*collect/).to_stderr
        expect { MB::Sound.collect(only: [:hall]) }.to output(/Pinned built-in reverb :hall again .*has changed since/).to_stdout
        expect(File.read(pins)).to eq(text)
        lib.reload!
        expect { index.pins }.not_to output.to_stderr

        # One that no longer ships; builtin: true copies instead of pinning
        File.write(pins, "#{text}pin :reverb, :gone_hall, mb_sound: \"0.1.0\", fingerprint: \"0123456789abcdef\"\n")
        lib.reload!
        expect { index.pins }.to output(/reverb :gone_hall .*no longer ships/).to_stderr
        expect(lib::Pins.fingerprint(MB::Sound::Library.index.lookup(:machine, :tr808, note: false))).to be_nil # (pinned by version only)
        # (a bass cut a reverb's modulation brings counts, though its settings don't show it; reverb-cut-1)
        plain = ->(n) { Digest::SHA256.hexdigest(lib::Pins.settings_text(MB::Sound::GraphNode::Reverb.preset_settings(n)))[0, 16] }
        reverb = ->(n) { lib::Pins.fingerprint(MB::Sound::GraphNode::Reverb.presets[n]) }
        %i[shimmer lofi drone].each { |n| expect(reverb.(n)).not_to eq(plain.(n)), n.inspect }
        %i[hall plate grit gated spin rise].each { |n| expect(reverb.(n)).to eq(plain.(n)), n.inspect }
        expect(lib::Pins.fingerprint(MB::Sound::L.inst.acid)).to match(/\A\h{16}\z/) # (a genre patch: its method's source)
        expect { MB::Sound.collect(builtin: true, only: [:hall]) }.to output(/Collected reverb :hall from the builtin shelf/).to_stdout
      end
    end

    it 'copies graph documents whole' do
      Dir.chdir(project) do
        lib.reload!
        g = MB::Sound::GraphIO.load("inputs :input\nparam :mix, 0.25\ninput * mix", inputs: { input: 1.constant })
        MB::Sound::GraphIO.save(File.join(user, 'half.mbg.rb'), g)
        lib.reload!
        MB::Sound.preset(:half, input: 2.constant)
        expect { MB::Sound.collect }.to output(/Collected preset :half from the user shelf to presets\/half\.mbg\.rb/).to_stdout
        expect(File.read(File.join(project, 'presets/half.mbg.rb'))).to eq(File.read(File.join(user, 'half.mbg.rb')))
        expect(MB::Sound::GraphIO.find_preset(:half)).to eq(File.join(File.realpath(project), 'presets/half.mbg.rb')) # (from Dir.pwd: resolved)
      end
    end

    it 'needs a project or a directory' do
      expect { MB::Sound.collect }.to raise_error(ArgumentError, /collect copies into a song's presets/)
    end
  end

  describe 'the L heads' do
    let(:l) { MB::Sound::L }

    it 'narrow by family, tag, and name words, giving entries by name' do
      expect(l.fx.reverb.names).to include(:hall, :plate, :default)
      expect(l.fx.reverb.hall).to eq(MB::Sound::GraphNode::Reverb.presets[:hall])
      expect(l.fx.hall.family).to eq(:reverb)
      expect(l.inst.reese.names).to eq(%i[clean_reese dnb_reese jungle_reese notch_reese])
      expect(l.inst.jungle.reese.name).to eq(:jungle_reese)
      expect(l.kit.tr909.family).to eq(:machine)
      expect(l.fx.bright.names).to include(:plate, :glass)
      expect(l.fx[:hall].name).to eq(:hall)
      expect { l.fx.revreb }.to raise_error(NoMethodError, /revreb/)
      expect { l.fx[:zzz] }.to raise_error(KeyError, /nothing under L\.fx is :zzz/)
      expect(l.fx.reverb.to_s).to start_with("L.fx.reverb: #{l.fx.reverb.size} entries")
      expect(220.hz.saw.then(&l.fx.hall)).to be_a(MB::Sound::GraphNode::Reverb)
      expect(l.fx.reverb.plate.head_path).to eq('L.fx.reverb.plate') # (resonator :plate too)
      expect(l.fx.hall.head_path).to eq('L.fx.hall')
    end

    # sd-ux-fixes-1 (the review's #17)
    it 'say which entries a misspelled or ambiguous path is, wherever one entry goes' do
      expect { l.inst.dnb_reeese }.to raise_error(NoMethodError, /nothing under L\.inst is :dnb_reeese \(\d+ entries: `L\.inst` lists them\)\nDid you mean\?  :dnb_reese/)
      expect { l.inst.reese.dnb_reeese }.to raise_error(NoMethodError, /nothing under L\.inst\.reese is :dnb_reeese \(4 entries: clean_reese, dnb_reese, jungle_reese, notch_reese\)/)
      expect(l.inst.reese.inspect).to eq('#<L.inst.reese: 4 entries (clean_reese, dnb_reese, jungle_reese, notch_reese)>')
      expect(l.inst.reese.pretty_inspect).to start_with('L.inst.reese: 4 entries') # (the console's table)
      expect { l.inst.reese.(1) }.to raise_error(ArgumentError, /L\.inst\.reese is 4 entries \(clean_reese, dnb_reese, jungle_reese, notch_reese\); name one to call it/)
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      MB::Sound::Session.with_context(session: session) do
        # In the session: play reads the session's sample rate before it checks
        # the sound, and the default Session opens the real output device
        # (batch 34: DeviceOutput::Unavailable when no earlier example had set one).
        expect { MB::Sound.play(l.inst.reese) }.to raise_error(MB::Sound::Playable::Unplayable, /\Aplay: L\.inst\.reese is 4 entries .*name one \(L\.inst\.reese\.clean_reese\)/)
        expect { MB::Sound.track(:bass, l.inst.reese) }.to raise_error(ArgumentError, /\Atrack :bass: L\.inst\.reese is 4 entries/)
      end
    ensure
      session&.close
    end

    it 'name note effects mfx and audio-to-notes/control racks analyze (maintainer, 2026-10-30)' do
      expect(MB::Sound::Library::HEADS).to include(mfx: :note_fx, analyze: :listener)
      expect(MB::Sound::Library::HEADS.keys).not_to include(:notes, :listen)
      expect(l.mfx.kind).to eq(:note_fx)
      expect(l.analyze.kind).to eq(:listener)
      expect { l.notes }.to raise_error(NoMethodError)
    end

    it 'complete the words of a chain without running it' do
      c = MB::Sound::Library::Heads
      expect(c.completions('L.fx.re')).to eq(%w[L.fx.reed L.fx.reel L.fx.resonant L.fx.resonator L.fx.reverb]) # (:reed, a chebyshev preset; :reel, a tape echo preset; :resonant, a phaser tag)
      expect(c.completions('L.')).to include('L.inst', 'L.fx', 'L.mfx', 'L.analyze', 'L.mod', 'L.all')
      expect(c.completions('L.')).not_to include('L.notes', 'L.listen') # (renamed in library-2)
      expect(c.completions('MB::Sound::L.kit.tr')).to eq(%w[MB::Sound::L.kit.tr808 MB::Sound::L.kit.tr909])
      expect(c.completions('L.inst.dnb.')).to include('L.inst.dnb.dnb_reese', 'L.inst.dnb.reese')
      expect(c.completions('L.fx.zzz.')).to be_nil
      expect(c.completions('foo.bar')).to be_nil
    end
  end

  describe 'Param positions' do
    it 'map values to 0..1 along the curve and back, typed' do
      p = MB::Sound::Param
      cut = p.declare(:cutoff, (150.hz..8000.hz).at(2400.hz))
      expect(cut.position(150.hz)).to eq(0)
      expect(cut.position(8000.hz)).to be_within(1e-12).of(1)
      expect(cut.value(0.5).frequency).to be_within(1e-9).of(Math.sqrt(150 * 8000))
      expect(cut.value(cut.position(1000.hz)).frequency).to be_within(1e-9).of(1000)
      gain = p.declare(:gain, -12.db)
      expect(gain.position(-24.db)).to be_within(1e-12).of(0.5) # (-60..12 dB: even in dB)
      expect(gain.value(0.5)).to eq(-24.db)
      mix = p.declare(:mix, 0.3)
      expect(mix.position(0.3)).to eq(0.3)
      expect(mix.value(1.5)).to eq(1.5) # (outside the range: #check limits)
      voices = p.declare(:voices, 4)
      expect(voices.value(0.5)).to eq(17)
      mode = p.declare(:mode, :b, range: %i[a b c])
      expect(mode.position(:c)).to eq(1)
      expect(mode.value(0.4)).to eq(:b)
      expect(p.declare(:on, true).value(0.7)).to be(true)
      expect { p.declare(:x, 2.0).position(1) }.to raise_error(ArgumentError, /positions need a range/)
    end
  end
end

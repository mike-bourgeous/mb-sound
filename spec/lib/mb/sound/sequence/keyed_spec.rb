RSpec.describe(MB::Sound::Sequence::Keyed, :aggregate_failures) do
  WK = MB::Sound::Sequence::WrittenKey

  # The note-ons (as [timeline position in whole notes, note]) of +clip+
  # read from a ClipSource on +transport+ over +wholes+ whole notes in reads
  # of +step+ seconds, and whether every note-on got its note-off.
  def note_ons(clip, transport, wholes: 4, step: 1/10r, follow_key: true)
    src = MB::Sound::MIDI::ClipSource.new(clip, transport: transport, follow_key: follow_key)
    src.start_at(0r, transport: transport)
    wnps = transport.whole_notes_per_second
    ons = []
    open = Hash.new(0)
    t = 0r
    stop = wholes / wnps
    # (on past the end for the last notes' note-offs)
    while t < stop + 1
      src.read(t, t + step).each do |e|
        next unless e.respond_to?(:note_on?)
        if e.note_on? && e.time < stop
          ons << [e.time * wnps, e.note]
          open[e.note] += 1
        elsif e.note_off? && open[e.note] > 0
          open[e.note] -= 1
        end
      end
      t += step
    end
    [ons, open.reject { |_, v| v == 0 }]
  end

  def key_of(root, mode = :major)
    MB::Sound::MusicalKey.new(root: MB::Sound::MusicalKey.parse_root(root)[0], mode: mode)
  end

  # Plays +clip+ (as note numbers through a mono Notes) in a rendering
  # Session at 120 BPM (a bar is 96000 samples) for +bars+ bars in buffers
  # of +size+, running +setup+ in the Session first.  Returns the output.
  def render(clip, bars: 4, size: 800, &setup)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                               channels: 1, buffer_size: size, realtime: false, raise_errors: true, master_gain: 1)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.bg(:a, clip.number * 0.001, on: :now)
      setup&.call
    }
    out = []
    n = 0
    while n < bars * 96000
      b = s.process_buffer[0]
      out << b.dup
      n += b.length
    end
    SpecBuffers.join(out)[0...(bars * 96000)]
  ensure
    s&.close
  end

  # The note numbers sounding at the start of each eighth note of +data+
  # (a render; 12000 samples an eighth at 120 BPM), sampled just after it.
  def eighths(data)
    (0...(data.length / 12000)).map { |i| (data[i * 12000 + 10] * 1000).round }
  end

  let(:riff) { MB::Sound.seq(MB::Sound::F3, MB::Sound::A3, MB::Sound::C4, MB::Sound::A3).n8 }

  describe 'spellings' do
    it 'writes a seq of notes in the session key root when it is made' do
      expect(riff.key).to eq(WK.new(root: 0))
      MB::Sound::Sequence.current_transport.key_change(key_of(:d, :dorian))
      r = MB::Sound.seq(MB::Sound::D3, MB::Sound::F3)
      expect(r.key).to eq(WK.of(:d))
      expect(r.key.mode).to be_nil # (only the root: the mode moves only when given)
      expect(r.key.to_s).to eq('D')
    ensure
      MB::Sound::Sequence.current_transport.reset_key
    end

    it 'takes a key as key: or with #key, a mode beside it, nil for atonal' do
      expect(MB::Sound.seq(MB::Sound::F3, key: :f).key).to eq(WK.of(:f))
      expect(MB::Sound.seq(MB::Sound::F3, key: [:f, :major]).key).to eq(WK.of(:f, :major))
      expect(MB::Sound.seq(MB::Sound::F3, key: nil).key).to be_nil
      expect(riff.key(:f).key).to eq(WK.of(:f))
      expect(riff.key(:f, :major).key.to_s).to eq('F major')
      expect(riff.key(nil).key).to be_nil
      expect(riff.key('F#').key.spelling).to eq('F#')
      expect(riff.key(:fs).key.root).to eq(MB::Sound::Fs3.number % 12)
      expect(riff.key(MB::Sound::F2).key).to eq(WK.of(:f))
      expect(riff.key(5).key).to eq(WK.of(:f))
      expect(riff.key(key_of(:a, :minor)).key).to eq(WK.of(:a, :minor))
      # (a mode alone keeps the root)
      expect(riff.key(:f).key(:minor).key).to eq(WK.of(:f, :minor))
      expect(riff.key(:f, :aeolian).key.mode).to eq(:minor)
      expect(MB::Sound.events([0r, 1/8r, 60, 0.75], key: :g).key).to eq(WK.of(:g))
      # A copy: the clip itself doesn't change
      expect(riff.key(:f)).not_to equal(riff)
      expect(riff.key).to eq(WK.new(root: 0))
    end

    it 'explains wrong spellings' do
      expect { riff.key(:f, mode: :major) }.to raise_error(ArgumentError, /key\(:f, :major\)/)
      expect { riff.key(nil).key(:minor) }.to raise_error(ArgumentError, /key\(:f, :minor\)/)
      expect { riff.key(:h) }.to raise_error(ArgumentError, /Unknown root/)
      expect { riff.key(:f, :majr) }.to raise_error(ArgumentError, /did you mean :major/)
      expect { riff.key(nil, :major) }.to raise_error(ArgumentError, /atonal/)
    end

    it 'leaves clips of other values atonal' do
      expect(MB::Sound.seq(0, 7, 12).key).to be_nil
      expect(MB::Sound.seq(800, 1200).key).to be_nil
      expect(MB::Sound.seq(440.hz).key).to be_nil
      expect(MB::Sound.seq(MB::Sound::R).key).to be_nil
      expect(MB::Sound.events([0r, 1/8r, 60, 0.75]).key).to be_nil
      expect(MB::Sound.grid(16, kick: 'x...x...').rows[:kick].key).to be_nil
      expect(MB::Sound.seq(0, 7, 12, key: :c).key).to eq(WK.of(:c))
    end
  end

  describe 'nearest moves' do
    it 'moves the root by the smallest interval, a tritone down' do
      f = WK.of(:f)
      MB::Sound::MusicalKey::FLATS.each_with_index do |name, pc|
        move = f.move_to(pc)
        expect(move).to be_between(-6, 5)
        expect((MB::Sound::F3.number + move - pc) % 12).to eq(0), name
      end
      expect(f.move_to(MB::Sound::D3.number % 12)).to eq(MB::Sound::D3.number - MB::Sound::F3.number)
      expect(f.move_to(MB::Sound::A3.number % 12)).to eq(MB::Sound::A3.number - MB::Sound::F3.number)
      expect(WK.of(:c).move_to(MB::Sound::Fs3.number % 12)).to eq(MB::Sound::Fs2.number - MB::Sound::C3.number)
    end
  end

  describe 'playing' do
    let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }

    it 'transposes a keyed clip from its key to the session key, following key changes at note-ons' do
      clip = riff.key(:f).loop
      transport.key_change(key_of(:f), at: -1)
      transport.key_change(key_of(:d), at: 1)
      transport.key_change(key_of(:a), at: 2)
      ons, open = note_ons(clip, transport, wholes: 3)
      written = riff.events.map(&:value)
      down = MB::Sound::D3.number - MB::Sound::F3.number
      up = MB::Sound::A3.number - MB::Sound::F3.number
      expect(ons.select { |p, _| p < 1 }.map(&:last)).to eq(written * 2)
      expect(ons.select { |p, _| p >= 1 && p < 2 }.map(&:last)).to eq((written * 2).map { |n| n + down })
      expect(ons.select { |p, _| p >= 2 }.map(&:last)).to eq((written * 2).map { |n| n + up })
      expect(open).to eq({})
    end

    it 'keeps a note held across a key change, and ends it' do
      clip = MB::Sound.seq(MB::Sound::F3.n2, MB::Sound::A3.n2, key: :f).loop
      transport.key_change(key_of(:f), at: -1)
      transport.key_change(key_of(:d), at: 1/4r) # (inside the F3)
      ons, open = note_ons(clip, transport, wholes: 1)
      expect(ons).to eq([[0r, MB::Sound::F3.number], [1/2r, MB::Sound::Fs3.number]])
      expect(open).to eq({})
    end

    it 'leaves atonal clips and clips in the session key as written' do
      transport.key_change(key_of(:d))
      ons, = note_ons(riff.key(nil), transport, wholes: 1/2r)
      expect(ons.map(&:last)).to eq(riff.events.map(&:value))
      ons, = note_ons(riff.key(:d), transport, wholes: 1/2r)
      expect(ons.map(&:last)).to eq(riff.events.map(&:value))
      ons, = note_ons(riff.key(:f), transport, wholes: 1/2r, follow_key: false)
      expect(ons.map(&:last)).to eq(riff.events.map(&:value))
    end

    it 'maps degrees into the session mode when a mode is given, chromatic notes above their scale note' do
      clip = MB::Sound.seq(*MB::Sound::Scale[:major, :f][0..7], MB::Sound::Ab3, key: [:f, :major]).n8
      transport.key_change(key_of(:d, :dorian))
      ons, = note_ons(clip, transport, wholes: 9/8r)
      dorian = MB::Sound::Scale[:dorian, MB::Sound::D4]
      move = MB::Sound::D4.number - MB::Sound::F4.number
      expect(dorian.note(0)).to eq(MB::Sound::F4.number + move)
      expected = (0..7).map { |d| dorian.note(d) }
      # (Ab is a half step above G, degree 1 of F major: a half step above
      # degree 1 of D dorian, a step below its root in F's octave... moved
      # by the same root move)
      ab = MB::Sound::Scale[:dorian, MB::Sound::D3].note(1) + 1
      expect(ons.map(&:last)).to eq(expected + [ab])
      # Without the mode only the root moves
      plain, = note_ons(clip.key(:f), transport, wholes: 9/8r)
      expect(plain.map(&:last)).to eq(clip.events.map { |e| e.value + move })
    end

    it 'maps between modes of different sizes in proportion' do
      wk = WK.of(:a, :minor_pentatonic)
      k = key_of(:a, :minor)
      pent = MB::Sound::Scale[:minor_pentatonic, MB::Sound::A3]
      minor = MB::Sound::Scale[:minor, MB::Sound::A3]
      expect((0..5).map { |d| wk.note_in(pent.note(d), k) }).to eq([0, 1, 2, 4, 5, 7].map { |d| minor.note(d) })
    end
  end

  describe 'transforms' do
    it 'keep the key' do
      c = riff.key(:f, :major)
      kits = {
        loop: c.loop, n4: c.n4, transpose: c.transpose(2), reverse: c.reverse, rotate: c.rotate(1.n8), legato: c.legato(0.5),
        humanize: c.humanize, swing: c.swing(0.6), repeat: c.repeat(2), times: c * 2, within: c.within(MB::Sound::C3..MB::Sound::C4),
        echo: c.echo(1.n16, 2), vel: c.vel(0.5), stretch: c.stretch(2), shift: c.shift(1.n8),
      }
      kits.each { |name, x| expect(x.key).to eq(c.key), name.to_s }
    end

    it 'move a clip joined or stacked from another key into the first clip key' do
      d = MB::Sound.seq(MB::Sound::D3, MB::Sound::Fs3, key: :d).n8
      joined = riff.key(:f) | d
      expect(joined.key).to eq(WK.of(:f))
      move = WK.of(:d).move_to(WK.of(:f).root)
      expect(joined.events.map(&:value)).to eq(riff.events.map(&:value) + d.events.map { |e| e.value + move })
      stacked = riff.key(:f) & d
      expect(stacked.events.map(&:value).sort).to eq((riff.events.map(&:value) + d.events.map { |e| e.value + move }).sort)
      both = MB::Sound.seq(riff.key(:f), d, key: :f)
      expect(both.events.map(&:value)).to eq(joined.events.map(&:value))
      # Atonal clips join as they are
      expect((riff.key(:f) | MB::Sound.seq(0, 7)).events.last.value).to eq(7)
    end

    it 'bakes a keyed clip as written, so it moves once' do
      transport = MB::Sound::Sequence::Transport.new(bpm: 120)
      transport.key_change(key_of(:d))
      baked = riff.key(:f).echo(1.n16, 1)
      expect(baked.key).to eq(WK.of(:f))
      expect(baked.events.map(&:value).uniq.sort).to eq(riff.events.map(&:value).uniq.sort)
    end
  end

  describe 'in a Session' do
    it 'moves at key changes on launch points, scenes, and scheduled blocks, at any buffer size' do
      clip = -> { riff.key(:f).loop }
      setup = -> {
        MB::Sound.key(:d, at: MB::Sound.bar(2))
        MB::Sound.at_bar(3) { MB::Sound.key(:a) }
      }
      ref = render(clip.(), &setup)
      notes = eighths(ref)
      written = riff.events.map(&:value)
      c_move = WK.of(:f).move_to(0)
      expect(notes[0...8]).to eq((written * 2).map { |n| n + c_move })
      expect(notes[8...16]).to eq((written * 2).map { |n| n + WK.of(:f).move_to(2) })
      expect(notes[16...24]).to eq((written * 2).map { |n| n + WK.of(:f).move_to(9) })
      [[367], *slow_tier([[64]])].each do |(size)|
        expect(render(clip.(), size: size, &setup)).to eq(ref), "buffer size #{size}"
      end
    end

    it "renders a fresh song in C major, or in render's key:, spelled as the console's key" do
      expect(MB::Sound::MusicalKey.of(nil)).to eq(MB::Sound::MusicalKey.default)
      expect(MB::Sound::MusicalKey.of(:d).to_s).to eq('D major')
      expect(MB::Sound::MusicalKey.of([:d, :dorian]).to_s).to eq('D dorian')
      expect(MB::Sound::MusicalKey.of(:dorian).to_s).to eq('C dorian')
      expect(MB::Sound::MusicalKey.of('F#').root).to eq(MB::Sound::Fs3.number % 12)
      graph = -> { MB::Sound.seq(MB::Sound::F4, key: :f).n2.loop.tone.sine }
      peak = ->(**opts) {
        path = tmp_path("r#{opts.length}.flac")
        MB::Sound::Sequence.current_transport.key_change(key_of(:a)) # (the session key a render ignores)
        MB::Sound.render(path, graph.(), seconds: 0.5, gain: 1.0, **opts)
        MB::Sound::Sequence.current_transport.reset_key
        data = MB::Sound.read(path)[0]
        spec = MB::Sound.real_fft(data).abs
        (spec[1..].max_index + 1) * 48000.0 / data.length
      }
      expect(peak.()).to be_within(4).of(MB::Sound::C4.frequency) # (F down to C: a fresh song in C)
      expect(peak.(key: :d)).to be_within(4).of(MB::Sound::D4.frequency)
      expect(peak.(key: [:d, :dorian], channels: 1)).to be_within(4).of(MB::Sound::D4.frequency)
    ensure
      MB::Sound::Sequence.current_transport.reset_key
    end

    it 'plays a bounce and a warm-up sandbox in the session key (seq-key-2: n109 bounced its voice in C)' do
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.key(:d)
        clip = MB::Sound.seq(MB::Sound::D4, key: :d).n2
        b = MB::Sound.bounce(1.n4) { clip.tone.sine }
        e = MB::Sound.bounce(1.n4, key: :e) { clip.tone.sine }
        data = b.data(0).dup
        spec = MB::Sound.real_fft(data).abs
        hz = (spec[1..].max_index + 1) * 48000.0 / data.length
        expect(hz).to be_within(4).of(MB::Sound::D4.frequency) # (in C it moved down a whole step)
        ed = e.data(0).dup
        expect((MB::Sound.real_fft(ed).abs[1..].max_index + 1) * 48000.0 / ed.length).to be_within(4).of(MB::Sound::E4.frequency)
        box = s.warm_sandbox
        expect(box.transport.key).to eq(s.transport.key)
        box.close
      ensure
        MB::Sound::Sequence.current_transport.reset_key
      end
    ensure
      s&.close
    end

    it 'reads the written key on the render path without recording recipe calls (train 84: Clip#key is a recorded DSL method)' do
      recipe = MB::Sound::GraphNode::Recipe
      calls = []
      sampling = false
      allow(recipe).to receive(:call).and_wrap_original { |m, *args, **kwargs, &block|
        calls << [args[0].class, args[1]] if sampling
        m.call(*args, **kwargs, &block)
      }
      render(riff.key(:f).loop, bars: 2) {
        MB::Sound.key(:d, at: MB::Sound.bar(2))
        sampling = true
      }
      expect(calls.tally).to eq({})
    end

    it 'swaps a keyed clip in at a key change on the same bar' do
      d_riff = MB::Sound.seq(MB::Sound::D3, MB::Sound::E3, key: :d).n4.loop
      out = render(riff.key(:f).loop, bars: 3) {
        MB::Sound.key(:a, at: MB::Sound.bar(2))
        MB::Sound.swap(:a, d_riff, at: MB::Sound.bar(2))
      }
      notes = eighths(out)
      move = WK.of(:d).move_to(9)
      expect(notes[8]).to eq(MB::Sound::D3.number + move)
      expect(notes[10]).to eq(MB::Sound::E3.number + move)
    end
  end

  describe 'printing and documents' do
    it 'prints the key of every seq of notes (a seq without key: is written in the key where it is read)' do
      expect(riff.to_ruby).to eq('seq(F3, A3, C4, A3, key: :c).n8')
      expect(riff.key(:f).to_ruby).to eq('seq(F3, A3, C4, A3, key: :c).n8.key(:f)')
      expect(riff.key(:f, :major).to_ruby).to eq('seq(F3, A3, C4, A3, key: :c).n8.key(:f, :major)')
      expect(MB::Sound.seq(0, 7, 12).to_ruby).to eq('seq(0, 7, 12)')
      expect(MB::Sound.seq(MB::Sound::F3, key: [:f, :major]).to_ruby).to eq('seq(F3, key: [:f, :major])')
      MB::Sound::Sequence.current_transport.key_change(key_of(:bb))
      expect(MB::Sound.seq(MB::Sound::Bb2).n4.to_ruby).to eq('seq(As2, key: :bb).n4')
      expect(MB::Sound.acid(MB::Sound::Bb2, MB::Sound::C3).to_ruby).to start_with('acid(As2, C3, key: :bb)')
    ensure
      MB::Sound::Sequence.current_transport.reset_key
    end

    it 'prints clips without recipes with their keys' do
      ev = riff.events
      lit = MB::Sound::Sequence::Clip.new(ev, length: 1/2r)
      w = ->(c) { MB::Sound::GraphNode::Recipe::RubyWriter.new(c.number).to_s }
      quiet = ->(k) { MB::Sound::GraphNode::Recipe.quietly { lit.key(k) } }
      expect(w.(lit)).to include('seq(F3, A3, C4, A3, key: nil).n8')
      expect(w.(quiet.(:c))).to include('seq(F3, A3, C4, A3, key: :c).n8')
      expect(w.(quiet.(:f))).to include('seq(F3, A3, C4, A3, key: :f).n8')
      expect(w.(MB::Sound::GraphNode::Recipe.quietly { MB::Sound::Sequence::Clip.new([*ev, MB::Sound::Sequence::Event.new(start: 1/16r, length: 3/16r, value: 61, velocity: 0.75)], length: 1).key(:f, :major) }))
        .to match(/\Aevents\(.*key: \[:f, :major\]\n\)/m)
    end

    it 'loads documents in their keys whatever the session key, and seqs without key: in the key where read, old documents too' do
      io = MB::Sound::GraphIO
      expect(io::FORMATS.key(:clip_keys)).to eq(29)
      clip_of = ->(graph) { graph.graph.filter_map { |n| n.instance_variable_get(:@clip) }.grep(MB::Sound::Sequence::Clip).first }
      [riff, riff.key(:f), riff.key(:f, :major), riff.key(nil), MB::Sound.seq(0, 7, key: :e)].each do |c|
        doc = io.dump(c.number * 0.001)
        MB::Sound::Sequence.current_transport.key_change(key_of(:a))
        loaded = clip_of.(io.load(doc))
        MB::Sound::Sequence.current_transport.reset_key
        expect(loaded.key).to eq(c.key), doc
      end
      body = "seq(F3, A3).n8.number * 0.001\n"
      # (the maintainer, 2026-12-14: "Use consistent behavior, no special
      # cases": a document reads a seq as the console does; 28 is
      # kit-tune-1's format)
      [21, 27, 28, io::FORMAT].each do |v|
        expect(clip_of.(io.load("graph #{v}\n#{body}")).key).to eq(WK.of(:c)), "format #{v}"
        MB::Sound::Sequence.current_transport.key_change(key_of(:d))
        expect(clip_of.(io.load("graph #{v}\n#{body}")).key).to eq(WK.of(:d)), "format #{v} in D"
        MB::Sound::Sequence.current_transport.reset_key
      end
    end
    it 'saves the key a set starts in, C major too, and loads it back (format 30)' do
      io = MB::Sound::GraphIO
      expect(io::FORMATS.key(:set_keys)).to eq(30)
      texts = [[:a, :minor], nil].map do |k|
        s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
        begin
          MB::Sound::Session.with_context(session: s) {
            MB::Sound.key(*k) if k
            MB::Sound.track(:lead) { |c| c.number * 0.001 }
            MB::Sound.scene(:a, lead: MB::Sound.seq(MB::Sound::A3, MB::Sound::C4).n8.loop)
          }
          io.dump(s.arrangement, name: 'keys')
        ensure
          s.close
        end
      end
      expect(texts[0]).to include("bpm 120\nkey :a, :minor\n")
      expect(texts[0]).to include('seq(A3, C4, key: :a)')
      expect(texts[1]).to include("bpm 120\nkey :c, :major\n") # (the maintainer: "Always write it")
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      MB::Sound::Session.with_context(session: s) { io.load(texts[0], session: s) }
      expect(s.transport.key.to_s).to eq('A minor')
    ensure
      s&.close
    end

  end


  describe 'genre templates and library clips' do
    it "writes a template's seqs in its root and sets the session key in setup" do
      t = MB::Sound.genre(:dnb)
      expect(t.clips[:riff].key).to eq(WK.of(:f))
      expect(t.clips[:pump].key).to be_nil # (a grid)
      expect(MB::Sound.genre(:ambient).clips[:bowl_a].key).to be_nil # (events rows)
      expect(MB::Sound.genre(:ambient).clips[:motif].key).to be_nil # (a generator: it follows the key itself)
      # (whatever the session key while it builds)
      MB::Sound::Sequence.current_transport.key_change(key_of(:d))
      g = MB::Sound.genre(:dnb) { key :minor, :g; clip :x, seq(MB::Sound::G2, MB::Sound::As2) }
      expect(g.clips[:x].key).to eq(WK.of(:g))
      expect(g.clips[:riff].key).to eq(WK.of(:f))
      MB::Sound::Sequence.current_transport.reset_key
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.key(:d)
        t.setup
        expect(MB::Sound.key.root).to eq(WK.of(:f).root)
        expect(MB::Sound.key.mode).to eq(:minor)
      }
    ensure
      MB::Sound::Sequence.current_transport.reset_key
      s&.close
    end

    it 'reads library clips in the key where the shelf is read, and keeps keys given' do
      path = tmp_path('walk.rb')
      File.write(path, "library #{MB::Sound::Library::FORMAT}\nclip :walk_a, seq(A2, C3, E3, G3, key: :a).n8.loop\nclip :walk_b, seq(A2, C3).n8.loop\n")
      read = -> { MB::Sound::Library::FileLoader.load(path, shelf: nil).to_h { |e| [e.name, e.builder.call] } }
      c = read.()
      expect(c[:walk_a].key).to eq(WK.of(:a))
      expect(c[:walk_b].key).to eq(WK.of(:c))
      expect(c[:walk_b].to_ruby).to include('seq(A2, C3, key: :c)')
      MB::Sound::Sequence.current_transport.key_change(key_of(:d))
      expect(read.()[:walk_b].key).to eq(WK.of(:d))
      expect(MB::Sound::Library::FORMAT).to be >= 5
    ensure
      MB::Sound::Sequence.current_transport.reset_key
    end
  end
  describe 'shipped documents' do
    io = MB::Sound::GraphIO
    sets = Dir[File.expand_path('../../../../../presets/{*.mbg.rb,*.mbg/*.mbg.rb}', __dir__)].select { |f| File.read(f).match?(/kind: :set/) && File.read(f).include?('seq(') }.sort

    it 'covers the preset set documents with seqs' do
      expect(sets.map { |f| File.basename(f, '.mbg.rb') }).to include('night_bus', 'tunnel_vision', 'memory_card', 'n109')
    end

    sets.each do |file|
      name = File.basename(file, '.mbg.rb')
      # (night_bus every day; the longer sets in the slow tier)
      it "#{name} says the key of every seq of notes and plays as written (as before written keys)", slow: name != 'night_bus' do
        text = File.read(file)
        # (seq-key-2: the songs set their real keys, which the sets say)
        expect(text).to match(/^key :[a-g]s?, :[a-z_]+$/), "#{name} says its key"
        text.scan(/seq\((?:[^()]|\([^()]*\))*\)/).each do |call|
          next unless call.match?(/\b[A-G]s?\d\b/)
          expect(call).to include('key:'), "#{name}: #{call[0, 80]}"
        end

        render = -> {
          # (stereo: n109's dub bus is a ping-pong)
          s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
          begin
            MB::Sound.seed(3)
            f = MB::Sound::Session.with_context(session: s) { io.load(file, session: s).form }
            MB::Sound::Session.with_context(session: s) { MB::Sound.play_form(f, warm_up: false) }
            SpecBuffers.join((0...(96000 * 4 / 800)).map { s.process_buffer(800)[0].dup })
          ensure
            s.close
          end
        }
        played = render.()
        allow_any_instance_of(MB::Sound::MIDI::ClipSource).to receive(:key_note) { |_src, value, _pos| value }
        expect(render.()).to eq(played)
        expect(played.abs.max).to be > 0.001
      end
    end
  end
end

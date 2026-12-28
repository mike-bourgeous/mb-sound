# ux-fix-1 (items 2, 6, 9, 11, 17): one color policy, one error format,
# one unknown-keyword wrapper over the DSL surface, quiet device errors.
RSpec.describe(MB::Sound::ErrorFormat) do
  describe MB::Sound::ColorPolicy do
    let(:tty) { StringIO.new.tap { |io| def io.tty? = true } }

    it 'colors only a terminal without NO_COLOR or TERM=dumb, unless FORCE_COLOR' do
      expect(described_class.color?(tty, env: {})).to eq(true)
      expect(described_class.color?(StringIO.new, env: {})).to eq(false)
      expect(described_class.color?(tty, env: { 'NO_COLOR' => '1' })).to eq(false)
      expect(described_class.color?(tty, env: { 'NO_COLOR' => '' })).to eq(true)
      expect(described_class.color?(tty, env: { 'TERM' => 'dumb' })).to eq(false)
      expect(described_class.color?(StringIO.new, env: { 'FORCE_COLOR' => '1' })).to eq(true)
      expect(described_class.color?(StringIO.new, env: { 'FORCE_COLOR' => '0' })).to eq(false)
    end

    it 'strips color codes written to an IO that may not be colored' do
      io = StringIO.new
      described_class.strip_output!([io])
      io.puts "\e[1;33mnow\e[0m bar"
      io.print "\e[2mdim\e[0m\n"
      expect(io.string).to eq("now bar\ndim\n")
    end

    it 'prints help pages and now plainly into a pipe' do
      expect(MB::Sound.help(:turn).to_s).not_to include("\e[")
      expect(MB::Sound.now.to_s).not_to include("\e[")
    end
  end

  describe '.summary' do
    it 'prints a console typo as one line with suggestions' do
      e = (MB::Sound.plya rescue $!)
      expect(described_class.summary(e)).to eq("NoMethodError: undefined method 'plya' (did you mean play?)")
      expect(described_class.short?(e)).to eq(true)
      expect(described_class.console(e, color: false)).to eq("NoMethodError: undefined method 'plya' (did you mean play?)")
    end

    # (ux-friction-3: before asking how to clear everything he tried
    # clear, reset, session.clear, clear :form, Session.clear, "a few
    # others")
    it 'points the guesses at emptying the set to clear_set' do
      want = 'did you mean clear_set (stops everything and takes out the tracks, scenes, flow, knobs, buses, and racks; tempo, key, and master gain stay; undo puts it back)'
      %w[reset clear_session clear_all new_set reset_set start_over Session.clear Session.current.clear Session.current.reset].each do |code|
        e = (MB::Sound.module_eval(code) rescue $!)
        expect(described_class.summary(e)).to include(want), "#{code}: #{described_class.summary(e)}"
      end
      expect(described_class.summary((MB::Sound.module_eval('reset') rescue $!))).to include("or pry-reset (Pry's reset of the console itself)")
      %w[session.clear session.reset].each do |code|
        e = (MB::Sound.module_eval(code) rescue $!)
        expect(described_class.summary(e)).to eq("NameError: undefined local variable or method 'session' (did you mean Session.current (the console's session; " \
                                                 'clear_set empties its set: stops everything and takes out the tracks, scenes, flow, knobs, buses, and racks; ' \
                                                 'tempo, key, and master gain stay; undo puts it back)?)'), code
      end
    end

    # (sf2-friction-1, his take of 2026-12-06: `devices`, `unarm :ride`
    # twice before `disarm`, `launch :bell, :bell_1, :now`)
    it 'points devices at where devices are listed, the un- words that are no commands at what works, and a third launch argument at on:' do
      e = (MB::Sound.module_eval('devices') rescue $!)
      expect(described_class.summary(e)).to eq("NameError: undefined local variable or method 'devices' (did you mean midi_ports (MIDI devices; " \
                                               'ui.show :midi_ports keeps them on screen), latency (the audio output in use), or from a shell ' \
                                               'bin/audio_check.rb --list (the audio devices)?)')
      # (desktop-notes-5: `unarm` is disarm's alias now; the un- words left
      # out name the working form, Help::Opposites::LEFT_OUT)
      expect(MB::Sound.method(:unarm).original_name).to eq(:disarm)
      e = (MB::Sound.module_eval('unconnect :keys') rescue $!)
      expect(described_class.summary(e)).to eq("NoMethodError: undefined method 'unconnect' (did you mean unwire :keys (connect is wire)?)")
      expect(described_class.summary((MB::Sound.module_eval('disconnect') rescue $!))).to include('did you mean unwire (connect is wire)')
      e = (MB::Sound.module_eval('launch :bell, :bell_1, :now') rescue $!)
      expect(described_class.summary(e)).to eq('ArgumentError: wrong number of arguments (given 3, expected 0..2) (did you mean launch :bell, :bell_1, on: :now ' \
                                               '(the launch point is a keyword: on: :now, :beat, :bar, or bars; in: 2.bars; at: a bar)?)')
    end

    # (his hardware test, 2026-12-20: `clips` twice after `capture :larp`)
    it 'points clips at captures' do
      e = (MB::Sound.module_eval('clips') rescue $!)
      expect(described_class.summary(e)).to start_with("NameError: undefined local variable or method 'clips' (did you mean captures (the clips capture and rec made: captures[:lead_2]")
    end

    # (Help loads lazily: the un- words came from Help::Opposites only once
    # something had loaded help, so the hint above depended on spec order)
    it 'names the working form of an un- word before help has loaded' do
      lib = File.expand_path('../../../../lib', __FILE__)
      code = "require 'mb/sound'; abort 'help was loaded' if defined?(MB::Sound::Help::Doc); " \
             "print MB::Sound::ErrorFormat.word_guess(:unconnect).call(:keys)"
      out, status = Open3.capture2e({ 'OUTPUT_TYPE' => 'null' }, RbConfig.ruby, '-I', lib, '-e', code)
      expect(status.success?).to eq(true), out
      expect(out).to eq('unwire :keys (connect is wire)')
    end

    # (desktop-notes-5, his take: `loop :breakdown` during a demo's flow,
    # and `master.chain` wanting a level change before the master chain)
    it 'points loop with a section at practice and loop!, and edits of the master chain at master_gain' do
      e = (MB::Sound.module_eval('loop :breakdown') rescue $!)
      expect(described_class.summary(e)).to eq('ArgumentError: wrong number of arguments (given 1, expected 0) (did you mean practice :breakdown ' \
                                               '(goes to that section of the playing flow next and repeats it until onward), or loop! (repeats the section playing now)?)')
      e = (MB::Sound.module_eval('def self.two(a) = a; two(1, 2)') rescue $!)
      expect(described_class.summary(e)).not_to include('practice')
      s = MB::Sound::Session.new(realtime: false)
      view = MB::Sound::Session.with_context(session: s) { MB::Sound.master }
      expect(view).to be_a(MB::Sound::Session::MasterRack::View)
      e = (view.chain rescue $!)
      expect(described_class.summary(e)).to include('did you mean master_gain -16.db (the master gain comes before the master chain: it turns the mix down going in;')
      expect(described_class.summary((view.append(1) rescue $!))).to include('master_gain -16.db')
      expect(described_class.summary((view.trim rescue $!))).to include('turn :"master/trim", -6.db (a knob always right before the chain')
    ensure
      s&.close
    end

    it 'clears the screen with clear, saying once what empties the set, and points clear :form at the commands that clear parts' do
      MB::Sound::Internal.instance_variable_set(:@clear_told, nil)
      expect { MB::Sound::Internal.console_clear }.to output("\e[H\e[2J\e[2mclear clears the screen; clear_set empties the set (tracks, scenes, flow, knobs, buses, racks)\e[0m\n").to_stdout
      expect { MB::Sound::Internal.console_clear }.to output("\e[H\e[2J").to_stdout
      expect { MB::Sound::Internal.console_clear(:form) }.to raise_error(ArgumentError, /\Aclear clears the screen; :form goes to another command: clear_set empties the whole set .*untrack :name .*finish/)
      MB::Sound::Internal.instance_variable_set(:@clear_told, nil)
      expect { MB::Sound::Internal.console_clear(quiet: true) }.to output("\e[H\e[2J").to_stdout
    end

    it 'points a note for a track at meta notes:, about:, and ui.note (GUESSES)' do
      e = (MB::Sound.note(:lead, 'breathy') rescue $!)
      expect(e).to be_a(NoMethodError)
      expect(described_class.summary(e)).to eq("NoMethodError: undefined method 'note' (did you mean meta :lead, notes: '...' (kept with :lead, saved with the set), " \
                                               "about: '...' when you save a graph, or ui.note '...' (a note about what you hear, with the screen)?)")
    end

    # (ux-friction-12: the maintainer's `bake :a`, `bounce :a`, and
    # `bounce :a, 4.bars`, to turn what track :a plays into audio)
    it 'points bake at capture_audio, bounce, and Clip#bake (GUESSES), and bounce of a track name at capture_audio' do
      e = (MB::Sound.bake(:a) rescue $!)
      expect(e).to be_a(NoMethodError)
      expect(described_class.summary(e)).to start_with("NoMethodError: undefined method 'bake' (did you mean capture_audio(4.bars, on: :bar) (records what plays")
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:a) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.amp_env } }
        expect { MB::Sound.bounce(:a, 4.bars) }.to raise_error(ArgumentError, /\Abounce renders graphs offline, not tracks: :a is a track; capture_audio\(4\.bars, on: :bar\) records/)
        expect { MB::Sound.bounce(:a) }.to raise_error(ArgumentError, /:a is a track/)
        expect { MB::Sound.bounce(:not_a_track, 4.bars) }.to raise_error(MB::Sound::Playable::Unplayable, /No preset or genre :not_a_track/)
      end
    ensure
      s&.close
    end

    it 'points YJIT typed at the prompt at RubyVM::YJIT (CONSTANT_GUESSES)' do
      e = (MB::Sound.module_eval('YJIT.runtime_stats') rescue $!)
      expect(e).to be_a(NameError)
      expect(described_class.summary(e)).to eq("NameError: uninitialized constant MB::Sound::YJIT (did you mean RubyVM::YJIT (RubyVM::YJIT.runtime_stats; " \
                                               "MB::Sound::JIT is mb-sound's switch that turns it on)?)")
    end

    # (track-strip-1: the fader is `level`; the mixer words point there)
    it 'points gain, trim, volume, vol, and fader on a track at level and pan (GUESSES)' do
      %i[gain trim volume vol fader].each do |word|
        e = (MB::Sound.public_send(word, :pad, -6.db) rescue $!)
        expect(e).to be_a(NoMethodError)
        expect(described_class.summary(e)).to eq("NoMethodError: undefined method '#{word}' (did you mean level :pad, -6.db (the track's fader: it stays through a new instrument; " \
                                                 'pan :pad, 0.3 places it; master_gain -6.db is the whole mix)?)')
      end
    end

    # (ux-friction-10: the maintainer's `sample 'take.flac'`, `z.sample`
    # on a bounce, and `d.slices(16)` on read's channels)
    it 'points sample at Sample[...], a Sample\'s play guesses at instrument and node, and Sample methods on read\'s channels at Sample[d]' do
      e = (MB::Sound.sample('take.flac') rescue $!)
      expect(e).to be_a(NoMethodError)
      expect(described_class.summary(e)).to eq("NoMethodError: undefined method 'sample' (did you mean Sample[\"take.flac\"] (the file as a Sample: play it; " \
                                               '.reverse plays it backward, .slices(16) cuts it, track :keys, Sample["take.flac"].instrument puts it on a track\'s keys)?)')
      rec = MB::Sound::Sample[Numo::SFloat.zeros(100)]
      expect(described_class.summary((rec.sample rescue $!))).to include('did you mean sample.instrument (the sample on the keys from its root: track :keys, sample.instrument')
      d = [Numo::SFloat.zeros(100), Numo::SFloat.zeros(100)]
      expect(described_class.summary((d.slices(16) rescue $!))).to include("did you mean Sample[d].slices(16) (read gives an Array of channels; Sample[d] makes it a Sample")
      expect(described_class.summary((d.lofi(:s950) rescue $!))).to include('Sample[d].lofi(:s950)')
    end

    it 'suggests what people meant by common method guesses on nodes (NODE_GUESSES)' do
      e = (220.hz.sine.delta rescue $!)
      expect(described_class.summary(e)).to include('did you mean derivative (the slope of a signal')
      e = (MB::Sound.stereo(1.constant, 2.constant).cumsum rescue $!)
      expect(described_class.summary(e)).to include('did you mean integral (the running sum')
      # (Kez, panel 3: transpose after .fm made a Tone; Ruby suggested "transients")
      e = (220.hz.fm(5.hz.at(2)).transpose(0.1) rescue $!)
      expect(described_class.summary(e)).to include('did you mean v.hz.transpose(7).fm(...) (transpose the pitch first')
      expect(described_class.summary(e)).not_to include('transients')
      # (a node that isn't a Tone keeps Ruby's suggestions)
      e = ((1.constant + 2).transpose(1) rescue $!)
      expect(described_class.summary(e)).not_to include('pitch first')
    end

    # (ux-friction-9, the maintainer's take of 2026-12-08: `->{it.crush}`,
    # where Ruby suggested chorus, `it.crusher`, `it.smash`,
    # `L.fx.room_smash.limit.limit`, `.limiter`, `.compress`,
    # `it.reverb(:space).then(L.fx.barberpole)`, and a clip's `.delay(1.n4)`)
    it "points the maintainer's crush, smash, effect-entry, then, and clip-delay guesses at what exists (ux-friction-9)", :aggregate_failures do
      sig = 220.hz.saw
      %i[crusher bitcrusher].each do |word|
        text = described_class.summary(sig.public_send(word)) rescue described_class.summary($!)
        expect(text).to include('did you mean crush (a bitcrusher: crush(bits: 8, rate: 8000), alias bitcrush), aquantize(8.bits)'), word.inspect
        expect(text).not_to include('chorus')
      end
      # (crush and bitcrush are node methods since fx-entries-1; settings by name)
      expect([sig.crush, sig.bitcrush]).to all(be_a(MB::Sound::GraphNode::Crusher))
      expect(described_class.summary((sig.crush(4) rescue $!))).to include('did you mean crush(bits: 4, rate: 6000) (the bit depth and the hold rate in Hz, by name')
      expect(described_class.summary((sig.bitcrush(4, 6000) rescue $!))).to include('crush(bits: 4, rate: 6000)')
      expect(described_class.summary((sig.smash rescue $!))).to include('did you mean room_smash (drum smash')
      # (the spellings they give work)
      expect([sig.aquantize(8.bits), sig.decimate(8000), sig.room_smash(:slow_smash)]).to all(be_a(MB::Sound::GraphNode))

      # (his DSL methods on a library effect compose since fx-entries-1:
      # library/composed_spec.rb; what can't compose keeps a hint)
      smash = MB::Sound::L.fx.room_smash
      expect([smash.limit, smash.compress(ratio: 4), smash.limiter, smash.limit.limit]).to all(be_a(MB::Sound::Library::Composed))
      expect(described_class.summary((smash.feedback rescue $!))).to include(
        'did you mean fx :track, [L.fx.room_smash, ->{ it.feedback }] (a list chains effects in order), or in a graph: sig.then(&L.fx.room_smash).feedback?'
      )
      expect(described_class.summary((smash * 0.5 rescue $!))).to include('did you mean L.fx.room_smash.at(0.5) (scales the effect', 'sig.then(&L.fx.room_smash) * 0.5')
      expect(sig.then(&smash).limit).to be_a(MB::Sound::GraphNode)
      expect(MB::Sound::Arrangement::Fx.chain([smash, -> { it.limit }]).length).to eq(2)

      # (Object#then takes a block)
      text = described_class.summary((sig.reverb(:space).then(MB::Sound::L.fx.barberpole) rescue $!))
      expect(text).to include('did you mean sig.then(&L.fx.hall) (then takes a block: the & makes a library effect one)', 'fx :track, [:space, L.fx.hall]')
      expect(MB::Sound::Arrangement::Fx.chain([:space, MB::Sound::L.fx.hall]).length).to eq(2)
      expect(sig.reverb(:space).then(&MB::Sound::L.fx.barberpole)).to be_a(MB::Sound::GraphNode)

      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4
      text = described_class.summary((clip.delay(1.n4) rescue $!))
      expect(text).to include("did you mean shift(1.n4) (moves the notes later; notes pushed past the clip's end drop out), rotate(1.n4)")
      expect(clip.shift(1.n4).events.first.start).to eq(1/4r)
    end

    it 'keeps every node guess an unknown name whose hint starts with a method that exists, and every clip guess too' do
      described_class::NODE_GUESSES.each do |word, hint|
        expect(MB::Sound::GraphNode.method_defined?(word)).to eq(false), "#{word} is a node method now: drop its guess"
        next unless hint.is_a?(String)
        method = hint[/\A[a-z_0-9]+[!?]?/].to_sym
        expect(MB::Sound::GraphNode.method_defined?(method) || MB::Sound::Tone.method_defined?(method)).to eq(true), "#{word}'s hint names #{method}, no node method"
      end
      described_class::CLIP_LATER.each do |word|
        expect(MB::Sound::Sequence::Clip.method_defined?(word)).to eq(false), "Clip##{word} exists now: drop its guess"
      end
      expect(%i[shift rotate].all? { |m| MB::Sound::Sequence::Clip.method_defined?(m) && MB::Sound::Sequence::Kit.method_defined?(m) }).to eq(true)
    end

    it "says a library entry that isn't an effect takes node methods on its track (fx-entries-1; ux-friction-9's sweep turned around)" do
      kinds = MB::Sound::Library.index.entries.reject { |e| %i[effect master].include?(e.kind) }.group_by(&:kind)
      expect(kinds.keys).to include(:instrument, :kit, :generator)
      kinds.each_value do |list|
        entry = list.first
        text = described_class.summary((entry.limit rescue $!))
        expect(text).to include("#{entry.head_path} is a", 'not an effect: node methods chain on library effects', 'fx :track, ->{ it.limit }'), entry.head_path
      end
      # (a clip verb a generator doesn't forward keeps its own hint; its transforms work: ux-friction-10)
      expect(described_class.summary((MB::Sound::L.gen.beat.rock.synth rescue $!))).to include('L.gen.beat.rock.call.synth')
      expect(MB::Sound::L.gen.beat.rock.transpose(2)).to be_a(MB::Sound::Sequence::Clip)
      # (a misspelled method on an effect gets a did-you-mean)
      expect(described_class.summary((MB::Sound::L.fx.hall.limt rescue $!))).to include("undefined method 'limt' for L.fx.hall (did you mean limit")
    end

    it "points the maintainer's echo and effect-chaining guesses at what exists (ux-friction-1)" do
      e = (1.constant.echo rescue $!)
      expect(described_class.summary(e)).to include('did you mean delay(0.375, feedback: 0.4) (an echo; also tape_echo, ping_pong')
      cab = MB::Sound::Library.index.lookup(:rotary, :cabinet)
      asym = MB::Sound::Library.index.lookup(:shape_db, :asymmetric)
      %i[| & + >>].each do |op|
        e = (cab.public_send(op, asym) rescue $!)
        expect(described_class.summary(e)).to include("did you mean fx :track, [#{cab.head_path}, #{asym.head_path}] (a list chains effects in order)"), op.inspect
      end
      expect { cab.then(asym) }.to raise_error(ArgumentError, /then takes a block, not an argument: fx :track, \[/)
      expect { cab.call(asym) }.to raise_error(ArgumentError, /call takes a signal, not #{Regexp.escape(asym.head_path)}: fx :track, \[/)
      expect(cab.then { |x| x.name }).to eq(:cabinet)
    end

    # followups-1: the maintainer's `fx :drums, L.fx.circle(mix: 0.5)` and
    # `L.fx.circle(dry: -3.db, wet: -6.db)` said "wrong number of arguments
    # (given 1, expected 2)"
    it 'says an effect entry takes the signal first, with its settings in the spellings that work' do
      circle = MB::Sound::Library.index.lookup(:phaser, :circle)
      expect { circle.call(mix: 0.5) }.to raise_error(ArgumentError,
        /\AL\.fx\.circle takes the signal first: sig\.then \{ L\.fx\.circle\.\(it, mix: 0\.5\) \}, or on a track fx :track, ->\(s\) \{ L\.fx\.circle\.\(s, mix: 0\.5\) \}.*sig\.blend\(0\.5\)/)
      expect { circle.call(dry: -3.db, wet: -6.db) }.to raise_error(ArgumentError, /L\.fx\.circle\.\(s, dry: -3\.db, wet: -6\.db\)/)
      # (the spellings it gives work)
      sig = 220.hz.saw
      expect(circle.(sig, mix: 0.5)).to be_a(MB::Sound::GraphNode)
      expect(sig.blend(0.5) { it.then(&circle) }).to be_a(MB::Sound::GraphNode)
    end

    # (the maintainer's take, 2026-11-21: `bg :drums, L.gen.beat.techno.transpose(4)`)
    # (ux-friction-10: clip transforms on a generator entry work, called
    # with its defaults; the other clip methods keep the guess)
    it 'names .call for a clip method on a generator entry that was not called (ux-friction-2)' do
      gen = MB::Sound::L.gen.beat.techno
      e = (gen.synth(voices: 2) rescue $!)
      expect(described_class.summary(e)).to include('did you mean L.gen.beat.techno.call.synth(voices: 2) (a library generator gives its clip when called; L.gen.beat.techno(...) takes its params)?')
      e = (gen.stream rescue $!)
      expect(described_class.summary(e)).to include('L.gen.beat.techno.call.stream (a library generator')
      e = (gen.frobnicate rescue $!)
      expect(described_class.summary(e)).not_to include('.call.')
      e = (MB::Sound::L.fx.reverb.hall.transpose(4) rescue $!)
      expect(described_class.summary(e)).not_to include('.call.')
    end

    # (the maintainer's takes, 2026-11-21: `track :drums, L.kit.jazz.transpose(-3)`,
    # then `.tune(-3)`; 2026-12-13: `L.kit.tr909.tune(-6)`, `grid(...).loop.tune(-6)`.
    # Kit entries take .tune and .transpose since kit-tune-1; the other
    # pitch words name both)
    it "names a kit's .tune and .transpose for other pitch words on a kit entry, and the kit's tune for a grid's" do
      jazz = MB::Sound::L.kit.jazz
      expect(jazz.tune(-3)).to be_a(MB::Sound::Library::Entry)
      expect(jazz.transpose(-3).given).to eq(transpose: -3)
      e = (jazz.pitch(-3) rescue $!)
      expect(described_class.summary(e)).to include(
        'did you mean track :drums, L.kit.jazz.tune(-3) (every drum -3 semitones, each key still the same drum; on the track, the knob :"drums/tune"); ' \
        'L.kit.jazz.transpose(-3) moves the rhythms -3 keys instead, onto other drums?'
      )
      e = (MB::Sound::L.kit.tr909.detune(2.5) rescue $!)
      expect(described_class.summary(e)).to include('L.kit.tr909.tune(2.5)', 'L.kit.tr909.transpose(2.5)')
      e = (jazz.frobnicate rescue $!)
      expect(described_class.summary(e)).not_to include('drums/tune')

      g = MB::Sound.grid(16, kick: 'x...x...').loop
      e = (g.tune(-6) rescue $!)
      expect(described_class.summary(e)).to include('did you mean track :drums, L.kit.tr909.tune(-6) (the kit pitches its drums, -6 semitones;', '.transpose(-6) on a grid moves its rhythms')
      e = (MB::Sound.seq(MB::Sound::Note.new(36)).loop.tune(-6) rescue $!)
      expect(described_class.summary(e)).to include('L.kit.tr909.tune(-6)')
    end

    # (tween-loop-1)
    it 'says what goes just before a place in time, and that nothing goes after one' do
      expect(described_class.summary((4.before rescue $!))).to include('did you mean 4.bars.before (').and include('4.bars.before => 5000.hz, 4.bars => 200.hz')
      expect(described_class.summary((MB::Sound.bar(4).before rescue $!))).to include('did you mean bar(4) => [5000.hz, 200.hz] (')
      expect(described_class.summary((8.bars.after rescue $!))).to include('did you mean 8.bars (a point already means from there on')
    end

    # (carols-fixes-1)
    it 'says how a note gets its velocity' do
      e = (MB::Sound::C4.vel(0.3) rescue $!)
      expect(described_class.summary(e)).to include('did you mean C4.n8.vel(0.3) (')
      expect(MB::Sound.seq(MB::Sound::C4.n8.vel(0.3)).events[0].velocity).to be_within(1e-6).of(0.3)
      e = (MB::Sound::Eb4.velocity rescue $!)
      expect(described_class.summary(e)).to match(/did you mean \w+4\.n8\.vel\(0\.3\) \(/)
    end

    # (fixes-21: a persona's `[C5, Eb5].n2`, a chord given its own length)
    it 'points a length method on an Array of notes at a one-step seq' do
      e = ([MB::Sound::C5, MB::Sound::Eb5].n2 rescue $!)
      expect(described_class.summary(e)).to include('did you mean seq([C5, Ds5]).n2 (a chord with its own length; in a phrase: seq(G4.n8, seq([C5, Ds5]).n2, A4.n4))?')
      e = ([60, 64].len(3.n8) rescue $!)
      expect(described_class.summary(e)).to include('seq([60, 64]).len(3.n8)')
      expect(described_class.summary(([1, 2].frobnicate rescue $!))).not_to include('seq(')
      # (the hint's spelling works, and keeps the chord's notes together)
      c = MB::Sound.seq(MB::Sound::G4.n8, MB::Sound.seq([MB::Sound::C5, MB::Sound::Eb5]).n2, MB::Sound::A4.n4)
      expect(c.events.map { |ev| [ev.start, ev.length] }).to eq([[0r, 1/8r], [1/8r, 1/2r], [1/8r, 1/2r], [5/8r, 1/4r]])
    end

    it "points the maintainer's LFO, scale, and note guesses at what exists (ux-friction-1 round 2)" do
      lfo = 2.bars.lfo.ramp
      expect(described_class.summary((lfo.exp rescue $!))).to include('did you mean at(D3.number..B6.number).freq (an LFO swept in notes')
      expect(described_class.summary((lfo.at(150..2000).unipolar rescue $!))).to include('did you mean at(150..2000) (it maps the whole -1..1 swing')
      s = described_class.summary((0.2.hz.lfo.freerun rescue $!))
      expect(s).to include('did you mean freewheel (a bar-synced LFO running free of the timeline')
      expect(s).not_to match(/did you mean free\?/)
      expect(described_class.summary((MB::Sound.scale.phrygian rescue $!))).to include('did you mean scale(:phrygian) (a mode by name')
      expect(described_class.summary((MB::Sound::A2.minor rescue $!))).to include('did you mean scale(:minor, A2) (the mode first, then the root)')
      expect(described_class.summary((1.beat.ramp rescue $!))).to include('did you mean 1.beat.lfo.ramp (the shape comes after .lfo')
      expect(described_class.summary((MB::Sound::A2.nonsense_name rescue $!))).not_to include('scale(')
    end

    # (fixes-20, a song writer's friction log: Ruby suggested "send")
    it 'points a musical length asked for its seconds at to_seconds and at passing the length itself' do
      s = described_class.summary((2.bars.seconds rescue $!))
      expect(s).to include("undefined method 'seconds'")
      expect(s).to include('did you mean 2.bars.to_seconds (seconds at the tempo right now, a Float that doesn\'t follow later tempo changes); ' \
                           'length-taking methods take 2.bars itself and follow the tempo: adsr(2.bars, ...)')
      expect(s).not_to include('send')
      expect(described_class.summary((1.n8.secs rescue $!))).to include('1.n8.to_seconds')
      expect(2.bars.to_seconds(transport: MB::Sound::Sequence::Transport.new(bpm: 120))).to eq(4.0) # (what the hint names)
    end

    it 'prints a constant typed at the prompt as one line, not a backtrace (ux-friction-1 round 2: III)' do
      e = (MB::Sound.module_eval('III') rescue $!)
      expect(e).to be_a(NameError)
      expect(described_class.short?(e)).to eq(true)
      expect(described_class.console(e, color: false)).to start_with('NameError: uninitialized constant MB::Sound::III')
    end

    it "prints a typo on the ui facade as one line, and points ui.warn at the messages pane (ux-friction-1 round 2)" do
      e = (MB::Sound::UI.facade.frobnicate rescue $!)
      expect(described_class.short?(e)).to eq(true)
      expect(described_class.console(e, color: false)).to start_with("NoMethodError: undefined method 'frobnicate'")
      e = (MB::Sound::UI.facade.warn rescue $!)
      expect(described_class.console(e, color: false)).to include('did you mean ui.messages (the messages pane, NAV m')
    end

    it "answers the maintainer's unison and motifs guesses of his third take (ux-friction-1 round 2)" do
      sum = ->(&f) { described_class.summary((f.call rescue $!)) }
      expect(sum.() { 110.hz.unison(5, pan: 0..1) }).to eq('ArgumentError: unison: unknown keyword: :pan (did you mean spread:?)')
      expect(sum.() { 110.hz.unison(5, spread: 0..1) }).to include('(got 0..1); 1 is the widest, and an LFO moves it: spread: 4.bars.lfo.at(0..1)')
      expect(sum.() { 3.bar.lfo.at(5.cents..60.cents) }).to include('in semitones that is .at(0.05..0.6), as a detune node takes (1.cents is 0.01)')
      expect(sum.() { 3.bar.lfo.at(5..60) * 1.cents }).to include('an Interval is a pitch step, not a gain: multiply by its semitones')
      expect(sum.() { MB::Sound.motifs(MB::Sound.scale, length: 1.n8) }).to eq('ArgumentError: motifs: unknown keyword: :length (did you mean legato:?)')
      expect(sum.() { MB::Sound.motifs(MB::Sound.scale, answer: true) }).to include('like { b: :a } (the default; {} for none) (got true)')
      expect(sum.() { MB::Sound.scale(:phrygian, :a, range: MB::Sound::A1..MB::Sound::A4) }).to include(
        'scale takes a mode and a root, no keywords (got range: A1..A4): they belong to the call around it, e.g. motifs(scale(:phrygian, :a), range: A1..A4)'
      )
      expect(MB::Sound.motifs(MB::Sound.scale, answer: {})).to be_a(MB::Sound::Sequence::Clip)
    end

    it 'turns Did you mean blocks in messages into a parenthesis' do
      e = ArgumentError.new("no scene :dorp\nDid you mean?  :drop\n                :dorm")
      expect(described_class.summary(e)).to eq('ArgumentError: no scene :dorp (did you mean :drop, :dorm?)')
    end

    it 'keeps backtraces for likely bugs raised inside the library' do
      e = (MB::Sound::ErrorFormat.summary(nil) rescue $!) # a NoMethodError inside lib/
      expect(e).to be_a(NoMethodError)
      expect(described_class.short?(e)).to eq(false)
      expect(described_class.console(e, color: false)).to include('error_format.rb')
      expect(described_class.short?(ArgumentError.new('x').tap { |a| a.set_backtrace(e.backtrace) })).to eq(true)
    end
  end

  describe '.argument_help' do
    it 'suggests keywords for every recorded DSL method' do
      expect { 261.63.hz.saw.lp4(800, resonanse: 0.3) }.to raise_error(ArgumentError, /\Alp4: unknown keyword: :resonanse\nDid you mean\?  resonance:/)
      expect { 261.63.hz.saw.delay(0.1, feedbak: 0.3) }.to raise_error(ArgumentError, /delay: unknown keyword: :feedbak\nDid you mean\?  feedback:/)
      expect { 261.63.hz.saw.lp4(800, zzzzzz: 1) }.to raise_error(ArgumentError, /lp4: unknown keyword: :zzzzzz \(lp4 takes .*resonance:/)
    end

    it 'gives the signature for wrong arity (notes-fix-1)' do
      expect { 261.63.hz.saw.lp4 }.to raise_error(ArgumentError, /\Alp4: wrong number of arguments \(given 0, expected 1\); lp4\(cutoff, resonance: nil, .*tuning: :musical\)\z/)
      # (one line, though lp4's def spans two)
      expect(MB::Sound::ErrorFormat.summary((261.63.hz.saw.lp4 rescue $!))).not_to include("\n")
      clip = MB::Sound.seq(MB::Sound::C4).n8
      expect { clip.ratchet }.to raise_error(ArgumentError, /\Aratchet: wrong number of arguments \(given 0, expected 1\); ratchet\(count, rate: nil, velocity: nil\)\z/)
    end

    it 'leaves other ArgumentErrors alone' do
      expect { 261.63.hz.saw.lp4(800, mode: :zzz) }.to raise_error(ArgumentError) { |e| expect(e.message).not_to start_with('lp4: ') }
    end
  end

  describe 'no sound card' do
    it 'raises DeviceOutput::Unavailable with what to do, holding back C library noise' do
      expect {
        expect {
          MB::Sound::DeviceOutput.opening {
            STDERR.write("ALSA lib confmisc.c:855:(parse_card) cannot find card '0'\n")
            raise MB::Sound::FastAudio::Error, 'Could not open audio device: Failed to open backend device'
          }
        }.to raise_error(MB::Sound::DeviceOutput::Unavailable, /\ANo audio output device \(Failed to open backend device\).*OUTPUT_TYPE=null.*render/)
      }.not_to output.to_stderr_from_any_process
      expect(MB::Sound::DeviceOutput::Unavailable.ancestors).to include(MB::Sound::FastAudio::Error)
    end
  end

  describe 'script inputs' do
    def runner(kind, argv)
      MB::Sound::ScriptRunner.new(kind, {}, argv: argv.dup, script: 'bin/example.rb')
    end

    it 'refuses missing files and -o without an input before building' do
      expect { runner(:effect, ['nosuch.flac', '-o', 'x.flac']).send(:check_inputs) }.to raise_error(MB::Sound::ScriptRunner::InputError, 'no file "nosuch.flac"')
      expect { runner(:effect, ['-o', 'x.flac']).send(:check_inputs) }.to raise_error(MB::Sound::ScriptRunner::InputError, /give one/)
      expect { runner(:synth, ['-o', 'y.flac', 'nosuch.mid']).send(:check_inputs) }.to raise_error(MB::Sound::ScriptRunner::InputError, /no file "nosuch.mid"/)
      expect { runner(:synth, ['-o', 'y.flac', 'Keystation']).send(:check_inputs) }.not_to raise_error
    end

    it 'exits 2 with one line from a plain script (MB::Sound.script) when the sound card is missing' do
      out = `OUTPUT_TYPE=device OUTPUT_DEVICE=no-such-device-ux-fix-2 bin/play.rb spec/test_data/arp_a7.flac 2>&1`
      expect($?.exitstatus).to eq(2)
      expect(out).to start_with(%Q{play.rb: No output device matches "no-such-device-ux-fix-2".  Devices:\n})
      expect(out).not_to include('from ')
    end

    it 'exits 2 with one line from a real script' do
      out = `bin/effects/tape_delay.rb nosuch.flac -o #{tmp_path('x.flac')} 2>&1`
      expect($?.exitstatus).to eq(2)
      expect(out).to eq(%Q{tape_delay.rb: no file "nosuch.flac"\n})
    end
  end
end

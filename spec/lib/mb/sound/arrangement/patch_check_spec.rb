require 'prism'

RSpec.describe(MB::Sound::Arrangement::PatchCheck) do
  let(:sessions) { [] }
  let(:error) { MB::Sound::Arrangement::PatchCheck::PatchError }

  after { sessions.each(&:close) }

  def new_session
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true).tap { |s| sessions << s }
  end

  def in_session(s, &block)
    MB::Sound::Session.with_context(session: s, &block)
  end

  def live
    old = MB::Sound.live?
    MB::Sound.live = true
    yield
  ensure
    MB::Sound.live = old
  end

  describe 'track' do
    # ux-fix-1 item 13: the scene was accepted, then go failed without why
    it 'refuses a scene naming a track whose definition failed, saying why' do
      s = new_session
      in_session(s) do
        expect { MB::Sound.track(:x) { |c| c.tone.saw.lp4(nosuch) } }.to raise_error(error)
        expect { MB::Sound.scene(:a, x: MB::Sound.seq(MB::Sound::C4).loop) }
          .to raise_error(ArgumentError, /\AScene :a names :x, which isn't a track: track :x wasn't defined: its patch raised NameError at .*patch_check_spec\.rb:\d+; fix the track/)
        MB::Sound.track(:x) { |c| c.tone.saw }
        expect(MB::Sound.scene(:a, x: MB::Sound.seq(MB::Sound::C4).loop)).to eq(:a)
        MB::Sound.scene(:b, xx: MB::Sound.seq(MB::Sound::C4).loop)
        expect { MB::Sound.go(:b) }.to raise_error(ArgumentError, /Scene :b names :xx, which is not a track or knob \(tracks: :x\)\nDid you mean\?  :x/)
      end
    end

    it 'raises for a patch that fails to build, naming the track and the line, and stores nothing' do
      s = new_session
      line = __LINE__ + 2
      expect {
        in_session(s) { MB::Sound.track(:y) { it.synth(voices: 2) { |v| v.hz(ratio: 3).sine * v.amp_env } } }
      }.to raise_error(error, /\Atrack :y: the patch raised ArgumentError: hz: wrong.*at spec\/lib\/mb\/sound\/arrangement\/patch_check_spec\.rb:#{line}, built from a test clip\); nothing was changed/)
      expect(s.arrangement.tracks).to be_empty
      expect(s.names.kind(:y)).to be_nil
    end

    # sd-ux-fixes-1 (the review's #18)
    it 'suggests spellings for a misspelled method or keyword, still saying nothing was changed' do
      s = new_session
      expect { in_session(s) { MB::Sound.track(:y) { |c| c.hz.sawz } } }.to raise_error(error, /undefined method 'sawz'.* \(did you mean \.saw\?\) \(at .*nothing was changed/)
      expect { in_session(s) { MB::Sound.track(:y) { |c| c.hz.saw.lp4(800, resonanse: 0.5, drve: 2) } } }.to raise_error(error, /unknown keywords: :resonanse, :drve \(did you mean resonance: and drive:\?\) \(at .*nothing was changed/)
      expect(s.arrangement.tracks).to be_empty
    end

    it 'keeps the old patch when a redefinition fails, and checks it with the clip the track plays' do
      s = new_session
      in_session(s) do
        MB::Sound.track(:y) { |c| c.tone.sine * c.env }
        clip = MB::Sound.seq(MB::Sound::C3).n8.loop.named(:bass_a)
        MB::Sound.bg(:y, clip)
        old = s.arrangement.tracks[:y].patch
        expect { MB::Sound.track(:y) { |c| c.tone.sine * c.envelope_that_isnt } }.to raise_error(error, /track :y: .*NoMethodError.*built from bass_a/)
        expect(s.arrangement.tracks[:y].patch).to equal(old)
      end
    end

    it 'prints the error at the prompt in live mode, returning nil' do
      s = new_session
      live do
        expect {
          expect(in_session(s) { MB::Sound.track(:y) { |c| c.tone.sine * nil } }).to be_nil
        }.to output(/\A\e\[31mPatchError: track :y: the patch raised ArgumentError: Multiplicand nil.*\n\z/).to_stdout
      end
      expect(s.arrangement.tracks).to be_empty
    end

    it 'passes patches written for another kind of source (a method missing on the test clip itself)' do
      s = new_session
      in_session(s) { MB::Sound.track(:drums) { |k| k.only_kits_have_this } }
      expect(s.arrangement.tracks.keys).to eq([:drums])
    end

    it 'keeps the random state (a check draws no seeds the song would see)' do
      s = new_session
      MB::Sound.seed(5)
      expected = MB::Sound.with_seed(5) { MB::Sound.next_seed }
      in_session(s) { MB::Sound.track(:y) { |c| MB::Sound.next_seed; c.tone.sine * c.env } }
      expect(MB::Sound.next_seed).to eq(expected)
    end
  end

  describe 'scene' do
    it "builds each track's patch with the scene's clip, naming the scene and track" do
      s = new_session
      in_session(s) do
        MB::Sound.track(:y) { |c| raise ArgumentError, 'too many notes' if c.events.length > 1; c.tone.sine * c.env }
        expect(MB::Sound.scene(:ok, y: MB::Sound.seq(MB::Sound::C3).loop)).to eq(:ok)
        expect {
          MB::Sound.scene(:busy, y: MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).loop.named(:two))
        }.to raise_error(error, /\Ascene :busy, track :y: the patch raised ArgumentError: too many notes \(at .*patch_check_spec\.rb:\d+, built from two\)/)
        expect(s.arrangement.scenes.keys).to eq([:ok])
      end
    end
  end

  # The effect insert is checked with the patch it will process
  # (take-channel-counts-1: a take's `track :pad, L.inst.clean_reese`, a
  # stereo instrument under a kept `fx :pad, -> { it + it.freq_shift(...)
  # }` written for a mono patch, raised "Can't combine 2 and 4 channels"
  # from the rebuild after the track had stored the instrument: `tracks`
  # named the new instrument while the old one played on).
  describe 'fx' do
    # Fine on a mono patch, a mono-only method on a stereo one
    let(:mono_fx) { ->(sig) { sig + sig.multitap(0.01, 0.02) } }
    let(:clip) { MB::Sound.seq(MB::Sound::C3).n8.loop.named(:bass_a) }

    def play(s, buffers = 4) = buffers.times { s.process_buffer }

    it "refuses a new patch its kept effect insert can't process, saying so, and changes nothing" do
      s = new_session
      in_session(s) do
        MB::Sound.track(:y) { |c| c.hz.saw * c.env }
        MB::Sound.fx(:y, mono_fx)
        old = s.arrangement.tracks[:y]
        expect {
          MB::Sound.track(:y) { |c| (c.hz.saw * c.env).stereo }
        }.to raise_error(error, /\Atrack :y: its effect insert \(a block\) raised NoMethodError: .*'multitap'.* \(at .*patch_check_spec\.rb:\d+, on the patch built from a test clip\); nothing was changed; its effects stay through a new patch: give fx: with it \(fx: :off\) or change them first \(fx :y, \.\.\.\)/)
        expect(s.arrangement.tracks[:y]).to equal(old)
        expect(s.arrangement.tracks[:y].fx).to eq([mono_fx])

        # With fx: given, that chain is the one checked
        MB::Sound.track(:y, fx: :off) { |c| (c.hz.saw * c.env).stereo }
        expect(s.arrangement.tracks[:y].fx).to be_nil
      end
    end

    it 'refuses a playing track a new instrument its kept insert fails on, the old graph playing on, with no undo step' do
      s = new_session
      in_session(s) do
        MB::Sound.track(:y) { |c| c.hz.saw * c.env }
        MB::Sound.fx(:y, mono_fx)
        MB::Sound.bg(:y, clip)
        play(s)
        graph = s.player_graph(:y)
        steps = s.undo_steps.length
        expect {
          MB::Sound.track(:y, :clean_reese)
        }.to raise_error(error, /\Atrack :y: its effect insert \(a block\) raised NoMethodError: .*built from bass_a\); nothing was changed/)
        play(s)
        expect(s.player_graph(:y)).to eq(graph)
        expect(s.arrangement.instrument_label(s.arrangement.tracks[:y])).to be_nil
        expect(s.undo_steps.length).to eq(steps)
      end
    end

    it "builds a playing track's new instrument and its kept insert once, for the check and the rebuild" do
      s = new_session
      calls = 0
      counting = ->(sig) { calls += 1; sig * 0.5 }
      in_session(s) do
        MB::Sound.track(:y, :clean_reese, fx: counting)
        MB::Sound.bg(:y, clip)
        play(s)
        calls = 0
        MB::Sound.track(:y, :dnb_reese)
        play(s, 200)
      end
      expect(calls).to eq(1)
    end

    it 'refuses an insert that fails on the patch, on stopped and playing tracks, leaving the effects as they were' do
      s = new_session
      in_session(s) do
        MB::Sound.track(:y) { |c| (c.hz.saw * c.env).stereo }
        expect { MB::Sound.fx(:y, mono_fx) }.to raise_error(error, /\Afx :y: its effect insert \(a block\) raised NoMethodError: .*built from a test clip\); nothing was changed\z/)
        expect(s.arrangement.tracks[:y].fx).to be_nil

        MB::Sound.fx(:y, [:hall])
        MB::Sound.bg(:y, clip)
        play(s)
        graph = s.player_graph(:y)
        steps = s.undo_steps.length
        expect { MB::Sound.fx(:y, [:hall, mono_fx]) }.to raise_error(error, /\Afx :y: its effect insert \(a block\) raised NoMethodError: .*built from bass_a\); nothing was changed/)
        play(s)
        expect(s.arrangement.tracks[:y].fx).to eq([MB::Sound::L.fx.hall])
        expect(s.player_graph(:y)).to eq(graph)
        expect(s.undo_steps.length).to eq(steps)
      end
    end

    # (his next guess, `it.stereo.map(&:stereo) + it.freq_shift(...)`,
    # was an Array of nodes and bundles: the stereo mix heard its first
    # two, both the left channel)
    it 'refuses an insert that returns an Array instead of a signal, saying why' do
      s = new_session
      in_session(s) do
        MB::Sound.track(:y) { |c| (c.hz.saw * c.env).stereo }
        expect {
          MB::Sound.fx(:y, ->(sig) { sig.map(&:stereo) + (sig * 0.5).to_a })
        }.to raise_error(error, /\Afx :y: its effect insert \(a block\) returned an Array of 4, not a signal \(Channels#map gives an Array, and Array#\+ joins lists\); return a node or a bundle \(channels\(a, b\) makes one\) \(at .*patch_check_spec\.rb:\d+, on the patch built from a test clip\); nothing was changed\z/)
        expect(s.arrangement.tracks[:y].fx).to be_nil
      end
    end

    # fx-recipes-1: a graph wider than the mix played only its first
    # channels (take-channel-counts-1: 12 into stereo)
    it 'refuses patches, inserts, and graphs wider than the mix, changing nothing' do
      s = new_session
      three = ->(sig) { MB::Sound::GraphNode::Channels.new([sig.mono, sig.mono * 0.5, sig.mono * 0.25]) }
      in_session(s) do
        expect { MB::Sound.track(:p) { |c| three.(c.hz.saw * c.env) } }.to raise_error(
          error, /\Atrack :p: its patch builds 3 channels, more than stereo, and the mix 1, so only the first 1 would be heard .*; nothing was changed\z/
        )
        expect(s.arrangement.tracks).not_to include(:p)
        MB::Sound.track(:y) { |c| (c.hz.saw * c.env).stereo }
        expect { MB::Sound.fx(:y, three) }.to raise_error(error, /\Afx :y: its patch through its effect insert \(a block\) builds 3 channels, more than stereo, and the mix 1, .*; nothing was changed\z/)
        expect(s.arrangement.tracks[:y].fx).to be_nil
        expect { MB::Sound.track(:g, MB::Sound::GraphNode::Channels.new([0.1.constant, 0.2.constant, 0.3.constant])) }.to raise_error(
          MB::Sound::Session::WideGraph, /\Atrack :g: the graph has 3 channels, more than stereo, and the mix 1, .*; nothing was changed\z/
        )
        expect(s.arrangement.tracks).not_to include(:g)
      end
      live do
        expect {
          expect(in_session(s) { MB::Sound.fx(:y, three) }).to be_nil
        }.to output(/PatchError: fx :y: its patch through its effect insert \(a block\) builds 3 channels/).to_stdout
      end
      expect(s.arrangement.tracks[:y].fx).to be_nil
    end

    it 'prints the refusal at the prompt in live mode, returning nil' do
      s = new_session
      in_session(s) { MB::Sound.track(:y) { |c| (c.hz.saw * c.env).stereo } }
      live do
        expect {
          expect(in_session(s) { MB::Sound.fx(:y, mono_fx) }).to be_nil
        }.to output(/\A\e\[31mPatchError: fx :y: its effect insert \(a block\) raised NoMethodError: .*nothing was changed\e\[0m\n\z/).to_stdout
      end
      expect(s.arrangement.tracks[:y].fx).to be_nil
    end
  end

  describe 'arm' do
    it "prints that the keys can't play a track at the prompt in live mode, with the patch's line" do
      s = new_session
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
      in_session(s) do
        MB::Sound.track(:odd) { |c| c.equal?(MB::Sound::Arrangement::PatchCheck.probe) ? c.number : c.synth { |v| v.nosuch_patch_method } } # (passes the definition's check)
      end
      live do
        expect {
          in_session(s) { MB::Sound.arm(:odd) }
        }.to output(/\e\[31mTrack :odd can't play the keys \(NoMethodError: .*at spec\/lib\/mb\/sound\/arrangement\/patch_check_spec\.rb:\d+\); recording still works/).to_stdout
      end
      expect(s.arrangement.arms[:odd].state).to eq(:silent)
    end
  end

  # Guard: every method that stores a Track or Scene, or a track's effect
  # insert, checks its patch (pattern F; ux-r3 item 6; the insert with it
  # since take-channel-counts-1).  Walks the arrangement's source with
  # Prism.
  describe 'guard' do
    files = ['lib/mb/sound/arrangement.rb', *Dir['lib/mb/sound/arrangement/*.rb']]

    it 'finds every method that stores a Track, a Scene, or an effect insert calling check_patch' do
      stores = []
      files.each do |f|
        Prism.parse_file(f).value.accept(Class.new(Prism::Visitor) {
          define_method(:initialize) { |out, file| @out = out; @file = file; super() }
          define_method(:visit_def_node) { |node|
            calls = []
            stack = [node]
            until stack.empty?
              n = stack.pop
              calls << n if n.is_a?(Prism::CallNode)
              stack.concat(n.compact_child_nodes)
            end
            stored = calls.any? { |c| c.name == :new && %w[Track Scene].include?(c.receiver&.slice) } ||
              calls.any? { |c| c.name == :[]= && %w[@tracks @scenes].include?(c.receiver&.slice) } ||
              calls.any? { |c| c.name == :fx= }
            @out << [@file, node.name, calls.any? { |c| %i[check_patch check_fx].include?(c.name) }] if stored
            super(node)
          }
        }.new(stores, f))
      end
      expect(stores.map { |_, m, _| m }).to include(:track, :scene, :fx)
      # (methods that only put back a Track #track stored and checked)
      exempt = {
        put_track: "untrack's undo puts back the Track it took out (tuner-fixes-1)",
        restore_undo_state: 'undo and redo put back effects that played before',
        bind_into: "bind_literal's test build (bind_probe) builds the patch through the rewritten chain first, and a bind changes no channel count",
      }
      unchecked = stores.reject(&:last).reject { |_, m, _| exempt.key?(m) }
      expect(unchecked).to be_empty, "these store patches without check_patch: #{unchecked.inspect}"
    end
  end
end

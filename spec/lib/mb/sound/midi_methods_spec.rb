RSpec.describe(MB::Sound::MidiMethods, :aggregate_failures) do
  around(:each) do |ex|
    names = %w[
      AUDIO_BACKEND OUTPUT_TYPE OUTPUT_DEVICE DEVICE MIDI_API MIDI_DEVICE MIDI_TIMING JACK_CLIENT_NAME
      AUDIO_PROFILE AUDIO_LATENCY AUDIO_BUFFER AUDIO_ADAPTIVE
    ]
    saved = names.to_h { |k| [k, ENV.delete(k)] }
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end

  after(:each) do
    MB::Sound.close_midi
    MB::Sound::Session.default.close
    MB::Sound.rewind
  end

  # A MIDI::Input stand-in (see LiveSource's spec) that never receives
  # anything.
  let(:fake_input) {
    double('MIDI::Input', read_raw: [], frame_times?: false, frame_rate: nil, close: nil, port: 'fake')
  }

  describe '#live_midi_latency' do
    before(:each) do
      ENV['OUTPUT_TYPE'] = 'device'
      ENV['AUDIO_BACKEND'] = 'null' # miniaudio's null sound card
      ENV['AUDIO_ADAPTIVE'] = '0' # (its wall-clock pulls drop out under load: no queue notices)
    end

    it 'switches the background session to the :low profile' do
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.to output(/:low latency profile/).to_stderr
      expect(MB::Sound::Session.default.output.profile).to eq(:low)
      expect(MB::Sound::Session.output_chosen?).to eq(false)
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.not_to output.to_stderr
    end

    it 'replaces an automatic output that was already opened' do
      expect(MB::Sound::Session.default.output.profile).to eq(:default)
      expect(MB::Sound.live_midi_latency(quiet: true)).to eq(:low)
      expect(MB::Sound::Session.default.output.profile).to eq(:low)
    end

    it 'leaves a profile chosen with AUDIO_PROFILE (set by -L and profile: in scripts)' do
      ENV['AUDIO_PROFILE'] = 'safe'
      expect(MB::Sound.live_midi_latency).to eq(nil)
      expect(MB::Sound::Session.default.output.profile).to eq(:safe)
    end

    it 'leaves a profile chosen with #latency or an output given to #use_output' do
      MB::Sound.latency(:default)
      expect(MB::Sound.live_midi_latency).to eq(nil)
      expect(MB::Sound::Session.default.output.profile).to eq(:default)

      out = MB::Sound::NullOutput.new(channels: 2)
      MB::Sound.use_output(out)
      expect(MB::Sound.live_midi_latency).to eq(nil)
      expect(MB::Sound::Session.default.output).to equal(out)

      # Back to the automatic output
      MB::Sound.use_output(nil)
      expect(MB::Sound.live_midi_latency(quiet: true)).to eq(:low)
    end

    # (ux-friction-11, the maintainer: "Yes, now": the switch changes the
    # output in place, so players and master effects stay)
    it 'switches a session with players or master effects in place, keeping them' do
      MB::Sound.bg(220.hz.sine)
      session = MB::Sound::Session.default
      players = session.players.keys
      expect(players.length).to eq(1)
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.to output(/\ALive MIDI: using the :low latency profile, keeping the set/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.players.keys).to eq(players)
      expect(session.output.profile).to eq(:low)
      expect { MB::Sound.panic }.to output(/\Apanic: stopped 1 player/).to_stderr
      session.close

      MB::Sound.master { |mix| mix.softclip }
      session = MB::Sound::Session.default
      session.output
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.to output(/:low latency profile, keeping the set/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.master_bypassed?).to eq(false)
      expect(session.output.profile).to eq(:low)
    end

    # arm-low-1: `track :piano, piano` then `arm :piano` switched outputs
    # (the switch read only players and master effects), closing the
    # session that held the track.
    it 'gives a session holding a set whose output has not opened the :low output, keeping the set' do
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env } }
      session = MB::Sound::Session.default
      expect(session.output_open?).to eq(false)
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.to output(/\ALive MIDI: using the :low latency profile, keeping the set/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.arrangement.tracks.keys).to eq([:piano])
      expect(session.output.profile).to eq(:low)
      expect(MB::Sound::Session.output_chosen?).to eq(false)
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.not_to output.to_stderr
    end

    it 'switches a session holding a set whose output is open to :low in place, keeping the set' do
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env } }
      MB::Sound.knob(:cut, 0.5)
      MB::Sound.scene(:a)
      session = MB::Sound::Session.default
      session.output # (opened, as a first sound opens it)
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.to output(
        /\ALive MIDI: using the :low latency profile, keeping the set \(/
      ).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.arrangement.tracks.keys).to eq([:piano])
      expect(session.held_parts(names: true).join(' ')).to match(/knob.*scene|scene.*knob/)
      expect(session.output.profile).to eq(:low)
      expect(MB::Sound::Session.output_chosen?).to eq(false)
      expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.not_to output.to_stderr
    end

    it 'leaves the output of a set it cannot swap in place, saying why and how to get :low' do
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env } }
      session = MB::Sound::Session.default
      session.output
      allow(session).to receive(:replace_output).and_return('a test refusal')
      expect { expect(MB::Sound.live_midi_latency).to eq(nil) }.to output(
        /\ALive MIDI: staying on the :default latency \(about 63 ms from key to sound\) while the session holds the 1 track \(:piano\), since the output can't change in place \(a test refusal\); for about 18 ms, start with AUDIO_PROFILE=low \(`latency :low` would start a new session without the set\)\n\z/
      ).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.output.profile).to eq(:default)
      # (once per cause: one Enter on a MIDI source asked four times;
      # desktop-notes-5)
      expect { 3.times { expect(MB::Sound.live_midi_latency).to eq(nil) } }.not_to output.to_stderr
      MB::Sound.track(:organ) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env } }
      expect { MB::Sound.live_midi_latency }.to output(/while the session holds the 2 tracks/).to_stderr
    end

    it 'keeps :default for a set when chosen with latency :default or AUDIO_PROFILE (the way back)' do
      MB::Sound.latency(:default)
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env } }
      expect(MB::Sound.live_midi_latency).to eq(nil)
      expect(MB::Sound::Session.default.output.profile).to eq(:default)
      MB::Sound::Session.default.close

      ENV['AUDIO_PROFILE'] = 'default'
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env } }
      expect(MB::Sound.live_midi_latency).to eq(nil)
      expect(MB::Sound::Session.default.output.profile).to eq(:default)
    end

    it 'leaves a session sending CUE to ports alone (its output takes twice the channels)' do
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env } }
      session = MB::Sound::Session.default
      session.cue_output = :ports
      expect(session.give_output(MB::Sound::NullOutput.new(channels: 2))).to eq(false)
      expect(session.output_open?).to eq(false)
    end

    it 'keeps every kind of set state through the switch' do
      {
        knob: -> { MB::Sound.knob(:cut, 0.5) },
        bus: -> { MB::Sound.bus(:wet) { |sig| sig } },
        scene: -> { MB::Sound.scene(:a) },
        clock: -> { MB::Sound.clock(:half, 1/2r) },
        scheduled: -> { MB::Sound.at_bar(9) { nil } },
      }.each do |what, build|
        build.call
        session = MB::Sound::Session.default
        session.output # (opened: an unopened one takes :low, see above)
        held = session.held_parts(names: true)
        expect { expect(MB::Sound.live_midi_latency).to eq(:low) }.to output(/keeping the set/).to_stderr, what.to_s
        expect(MB::Sound::Session.default).to equal(session), what.to_s
        expect(session.held_parts(names: true)).to eq(held), what.to_s
        expect(session.output.profile).to eq(:low), what.to_s
        expect { MB::Sound.reset_scheduler }.to output(/cancelled 1 scheduled block/).to_stderr if what == :scheduled
        session.close
      end
    end

    # (fixes-22: a pane key's line, as the MIDI ports pane's Enter, runs
    # pinned; giving the output starts no session, so it may)
    it 'inside a command pinned to the session, gives an output not opened yet :low but never switches' do
      session = MB::Sound::Session.default
      expect {
        MB::Sound::Session.with_context(session: session) { expect(MB::Sound.live_midi_latency).to eq(:low) }
      }.to output(/\ALive MIDI: using the :low latency profile \(/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.output.profile).to eq(:low)
      session.close

      session = MB::Sound::Session.default
      session.output
      expect {
        MB::Sound::Session.with_context(session: session) { expect(MB::Sound.live_midi_latency).to eq(nil) }
      }.to output(/staying on the :default latency .*a line run from a pane or a scheduled block keeps its session/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session).not_to be_closed
    end

    it 'changes nothing while a take replays' do
      session = MB::Sound::Session.default
      expect {
        MB::Sound::Session.with_perform(source: :replay) {
          MB::Sound::Session.with_context(session: session) { expect(MB::Sound.live_midi_latency).to eq(nil) }
        }
      }.not_to output.to_stderr
      expect(session.output_open?).to eq(false)
    end

    it 'does nothing for outputs other than the sound card' do
      ENV['OUTPUT_TYPE'] = 'null'
      expect(MB::Sound.live_midi_latency).to eq(nil)
      expect(MB::Sound::Session.default.output).to be_a(MB::Sound::NullOutput)
    end
  end

  describe '#midi' do
    before(:each) do
      ENV['OUTPUT_TYPE'] = 'device'
      ENV['AUDIO_BACKEND'] = 'null'
      ENV['AUDIO_ADAPTIVE'] = '0' # (its wall-clock pulls drop out under load: no queue notices)
      allow(MB::Sound::MIDI::Input).to receive(:new).and_return(fake_input)
    end

    # The first MB::Sound.midi of an example switches the session output to
    # the :low latency profile, saying so.
    def first_midi
      midi = nil
      expect { midi = MB::Sound.midi }.to output(/:low latency profile/).to_stderr
      midi
    end

    it 'is a Notes on a cached live stream that follows the session output, switched to :low' do
      midi = nil
      expect { midi = MB::Sound.midi }.to output(/:low latency profile/).to_stderr
      expect(midi).to be_a(MB::Sound::Notes)
      expect(MB::Sound.midi).to equal(midi)
      expect(MB::Sound.midi_stream).to equal(midi.stream)

      expect(midi.stream.source).to be_a(MB::Sound::Session::MidiInput::Tap)
      expect(midi.stream.source.hub).to equal(MB::Sound::Session.default.midi_in)
      source = midi.stream.source.live_source
      expect(source).to be_a(MB::Sound::MIDI::LiveSource)
      expect(source.timing).to eq(:exact)
      expect(source.output).to equal(MB::Sound::Session.default.output)
      expect(source.output.profile).to eq(:low)
    end

    it 'applies the sustain pedals unless sustain: false, which is another Notes on the same input' do
      midi = first_midi
      expect(midi.sustain?).to eq(true)
      dry = MB::Sound.midi(sustain: false)
      expect(dry.sustain?).to eq(false)
      expect(dry).not_to equal(midi)
      expect(MB::Sound.midi(sustain: false)).to equal(dry)
      expect(dry.stream).to equal(midi.stream)

      MB::Sound.close_midi
      expect(dry.stream.source).to be_closed
    end

    it 'follows the output when the session switches outputs' do
      midi = first_midi
      old = midi.stream.source.live_source
      MB::Sound.latency(:safe)
      source = MB::Sound.midi_stream.source.live_source
      expect(source).to equal(old) # the same input, read by the new session
      expect(source.output).to equal(MB::Sound::Session.default.output)
      expect(source.output.profile).to eq(:safe)
    end

    it 'opens a new input after #close_midi' do
      midi = first_midi
      MB::Sound.close_midi
      expect(midi.stream.source).to be_closed
      expect(MB::Sound.midi).not_to equal(midi)
    end

    it 'leaves the output alone if the input fails to open' do
      allow(MB::Sound::MIDI::Input).to receive(:new).and_raise(MB::Sound::FastMIDI::Error, 'no MIDI')
      expect { MB::Sound.midi }.to raise_error(MB::Sound::FastMIDI::Error)
      expect(MB::Sound::Session.default.output.profile).to eq(:default)
    end

    it 'makes synths with Notes#synth and Synth.new' do
      expect(first_midi.synth(voices: 2) { |v| v.hz.saw * v.amp_env }).to be_a(MB::Sound::Synth)
      expect(MB::Sound::Synth.new(MB::Sound.midi) { |v| v.gate }).to be_a(MB::Sound::Synth)
    end
  end

  describe '#midi_file' do
    it 'returns a Notes playing the file, or the result of a block given one' do
      notes = MB::Sound.midi_file('spec/test_data/c2_sustain.mid')
      expect(notes).to be_a(MB::Sound::Notes)
      expect(notes.stream.source).to be_a(MB::Sound::MIDI::FileSource)
      expect(notes.stream.source.looping?).to eq(false)
      expect(notes.sustain?).to eq(true)
      expect(MB::Sound.midi_file('spec/test_data/c2_sustain.mid', sustain: false).sustain?).to eq(false)

      gate = MB::Sound.midi_file('spec/test_data/c2_sustain.mid', loop: true) { |midi|
        expect(midi.stream.source.looping?).to eq(true)
        midi.gate
      }
      expect(gate).to be_a(MB::Sound::GraphNode)
      expect(gate.sample(48000).max).to eq(1)
    end

    it 'plays as a mono voice to the end of the file' do
      midi = MB::Sound.midi_file('spec/test_data/c2_sustain.mid')
      graph = midi.hz.saw * midi.amp_env(0.001, 0.1, 0.5, 0.05)
      peak = 0
      100.times do
        buf = graph.sample(4800)
        break if buf.nil?
        peak = [peak, buf.abs.max].max
      end
      expect(peak).to be > 0.1
      expect(graph.sample(4800)).to eq(nil)
    end

    it 'refuses files that are not MIDI files' do
      expect { MB::Sound.midi_file('spec/test_data/make_arp_a7.rb') }.to raise_error(ArgumentError, /make_arp_a7.rb is not a MIDI file/)
    end
  end

  describe '#synth' do
    it 'builds a Synth from a Notes, a filename, a clip, or a stream' do
      notes = MB::Sound::Notes.new('spec/test_data/c2_sustain.mid')
      [notes, 'spec/test_data/c2_sustain.mid', MB::Sound.seq(MB::Sound::C3).n8, notes.stream].each do |source|
        s = MB::Sound.synth(source, voices: 2, spares: 1) { |v| v.hz.saw * v.amp_env }
        expect(s).to be_a(MB::Sound::Synth)
        expect(s.voices).to eq(2)
        expect(s.lanes.length).to eq(3)
      end
    end

    it 'has 8 voices by default and passes options to Synth.new' do
      s = MB::Sound.synth('spec/test_data/c_major.mid', seed: 5, controls: [:volume]) { |v, i| v.hz * v.env }
      expect(s.voices).to eq(8)
      expect(s.seed).to eq(5)
      expect(s.output_controls).to eq([:volume])

      mono = MB::Sound.synth('spec/test_data/c_major.mid', voices: 1) { |v| v.hz * v.env }
      expect(mono).to be_mono
    end

    it 'plays a MIDI file to the end' do
      s = MB::Sound.synth('spec/test_data/c2_sustain.mid', voices: 2, tail: 0) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0.5, 0.05) }
      peak = 0
      200.times do
        buf = s.sample(4800)
        break if buf.nil?
        peak = [peak, buf.abs.max].max
      end
      expect(peak).to be > 0.1
      expect(s.ended?).to eq(true)
    end

    it 'reads live MIDI (the console midi) without a source' do
      ENV['OUTPUT_TYPE'] = 'null'
      allow(MB::Sound::MIDI::Input).to receive(:new).and_return(fake_input)
      notes = MB::Sound.midi
      expect(MB::Sound::Synth).to receive(:new).with(notes, voices: 2).and_call_original
      expect(MB::Sound.synth(voices: 2) { |v| v.hz.saw * v.amp_env }).to be_a(MB::Sound::Synth)
    end

    it 'requires a block' do
      expect { MB::Sound.synth('spec/test_data/c2_sustain.mid') }.to raise_error(ArgumentError, /block/)
    end
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }

    before(:each) do
      skip @jack_error if @jack_error
      ENV['OUTPUT_TYPE'] = 'null'
      ENV['JACK_CLIENT_NAME'] = "mbspec_console#{rand(1 << 20)}"
    end

    after(:each) do
      MB::Sound.close_midi
      MB::Sound::Jack.close
    end

    it 'plays notes sent to a port given by name' do
      ENV['MIDI_TIMING'] = 'asap'
      keyboard = MB::Sound::FastMIDI::Output.new(:jack, "#{ENV['JACK_CLIENT_NAME']}_keys", nil, 'out')
      midi = MB::Sound.midi("#{ENV['JACK_CLIENT_NAME']}_keys")
      expect(midi.stream.source.live_source.input.api).to eq(:jack)
      expect(midi.stream.source.live_source.input.connections.join).to include("#{ENV['JACK_CLIENT_NAME']}_keys")

      gate = midi.gate
      number = midi.number
      mod = midi.mod(smooth: false) # the value as sent, not its 10 ms glide
      sleep 0.1
      keyboard.send_bytes([0xb0, 1, 127].pack('C*'))
      keyboard.send_bytes([0x90, 67, 100].pack('C*'))

      deadline = MB::U.clock_now + 3
      seen = nil
      until seen || MB::U.clock_now > deadline
        g = gate.sample(256).max
        n = number.sample(256).max
        m = mod.sample(256).max
        seen = [g, n, m] if g > 0
        sleep 0.005
      end

      expect(seen).to eq([1, 67, 1])
    ensure
      keyboard&.close
    end
  end
end

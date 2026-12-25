require 'prism'

# Commands that may switch the background session's output (arm-low-1):
# live MIDI's switch to the :low latency profile, #latency, and
# #use_output.  They started a new default Session and closed the old one
# until ux-friction-10, which changes the output in place (Session::
# OutputSwap; a new Session only when the output can't change in place,
# another channel count or rate).  The
# maintainer's `track :piano, piano` then `arm :piano` closed the session
# holding the track (the switch ignored set state), and arm went on with
# the closed one: "IOError: Session is closed".
#
# Two rules keep that from coming back:
# - an implicit switch (live MIDI) happens only while the session holds
#   nothing a new one would lose (Session#held_parts); and
# - a command that may switch goes on with the session current after the
#   call, never one it fetched before.
#
# The first part reads lib/ with Prism and lists every method calling one
# of the switching methods: each must be in SITES, saying how it follows a
# switch, so a new caller is looked at.  The second part runs the console
# commands that open live MIDI on a sound-card output (miniaudio's null
# backend) with a set (nothing switches, the set stays) and with a switch
# forced (no command touches the closed session).
module OutputSwitchSites
  ROOT = File.expand_path('../../../..', __dir__)

  # Methods that may switch the default session's output.
  SWITCHERS = %i[
    attach_live_midi attach_session_midi attach_recording_midi attach_knob_input live_midi_latency switch_output use_output
  ].freeze

  # "file#method" calling a switcher => how it follows a switch.
  SITES = {
    'lib/mb/sound/knob_methods.rb#knob' => 'opens live MIDI before defining the knob, then uses the session current after',
    'lib/mb/sound/knob_methods.rb#learn' => 'uses the session current after opening live MIDI (the knob there: no switch)',
    'lib/mb/sound/knob_methods.rb#listen_knob_midi' => 'its knobs are in the session already (adopted), so the session ' \
                                                       'holds set state and live MIDI never switches (held_parts)',
    'lib/mb/sound/knob_methods.rb#attach_knob_input' => 'returns the session current after attaching live MIDI',
    'lib/mb/sound/bound_inputs.rb#open_bound_input' => 'the session holds the set just loaded, so live MIDI changes its output in place or not at all',
    'lib/mb/sound/bound_inputs.rb#open_late_input' => 'pinned to its session, whose open output stays',
    'lib/mb/sound/midi_methods.rb#midi' => 'attach_live_midi returns the input of the session current after the switch',
    'lib/mb/sound/midi_methods.rb#attach_live_midi' => 'fetches Session.current again after live_midi_latency',
    'lib/mb/sound/playback_methods.rb#use_output' => 'an explicit switch, in place (the session stays); returns the output; ' \
                                                     'a new session only when the output cannot change in place, naming why and what it dropped',
    'lib/mb/sound/playback_methods.rb#latency' => 'an explicit switch, in place (the session stays); returns the profile',
    'lib/mb/sound/playback_methods.rb#live_midi_latency' => 'gives a default session whose output has not opened the :low ' \
                                                            'output (no new session, also pinned); switches only an empty, unpinned one',
    'lib/mb/sound/playback_methods.rb#switch_output' => 'the switch itself (Session.use_output)',
    'lib/mb/sound/midi_viewer.rb#open_session' => 'bin/midi\'s chart scripts start a fresh session on a NullOutput on purpose and keep the new one',
    'lib/mb/sound/player.rb#new_session' => 'bin/player.rb starts a fresh session per file on purpose and keeps the new one',
    'lib/mb/sound/record_methods.rb#arm' => 'uses Session.current after attaching live MIDI',
    'lib/mb/sound/record_methods.rb#rec' => 'uses Session.current after attaching live MIDI',
    'lib/mb/sound/record_methods.rb#capture' => 'uses Session.current after attaching live MIDI',
    'lib/mb/sound/record_methods.rb#attach_session_midi' => 'passes the session it is given to attach_live_midi (see there)',
    'lib/mb/sound/record_methods.rb#attach_recording_midi' => 'attaches each input to Session.current',
    'lib/mb/sound/record_methods.rb#keyboard_wire' => 'attaches the default input, then uses Session.current (a pane ' \
                                                      'line runs pinned: :low by give_output only, no switch); the command ' \
                                                      "block's attach finds it open",
  }.freeze

  # ["file#method", line] for each call of a switcher in +path+.
  def self.calls(path)
    rel = path.delete_prefix("#{ROOT}/")
    found = []
    stack = [[Prism.parse_file(path).value, nil]]
    while (n, defn = stack.pop)
      defn = n.name if n.is_a?(Prism::DefNode)
      found << ["#{rel}##{defn}", n.location.start_line] if n.is_a?(Prism::CallNode) && SWITCHERS.include?(n.name)
      n.compact_child_nodes.each { |c| stack << [c, defn] }
    end
    found
  end
end

RSpec.describe('commands that may switch outputs', :aggregate_failures) do
  describe 'callers in lib/' do
    let(:found) { Dir[File.join(OutputSwitchSites::ROOT, 'lib/**/*.rb')].sort.flat_map { |f| OutputSwitchSites.calls(f) } }

    it 'are all listed with how they follow a switch' do
      unknown = found.reject { |site, _| OutputSwitchSites::SITES.key?(site) }.map { |site, line| "#{site} (line #{line})" }.uniq
      expect(unknown).to eq([]), "new callers of methods that may switch outputs: #{unknown.join(', ')}; make each go on " \
        'with the session current after the call (or keep the session holding set state), then list it in ' \
        'OutputSwitchSites::SITES with how'
      gone = OutputSwitchSites::SITES.keys - found.map(&:first)
      expect(gone).to eq([]), "SITES lists callers that no longer call a switcher: #{gone.join(', ')}"
    end
  end

  describe 'console commands opening live MIDI' do
    around(:each) do |ex|
      names = %w[AUDIO_BACKEND OUTPUT_TYPE OUTPUT_DEVICE DEVICE MIDI_API MIDI_DEVICE MIDI_TIMING JACK_CLIENT_NAME AUDIO_PROFILE AUDIO_LATENCY AUDIO_BUFFER AUDIO_ADAPTIVE]
      saved = names.to_h { |k| [k, ENV.delete(k)] }
      ENV['OUTPUT_TYPE'] = 'device'
      ENV['AUDIO_BACKEND'] = 'null' # (miniaudio's null sound card: live_midi_latency's switch runs)
      ENV['AUDIO_ADAPTIVE'] = '0' # (its wall-clock pulls drop out under load: no queue notices)
      ENV['MIDI_TIMING'] = 'asap'
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end

    # A MIDI::Input stand-in whose first read once +ready+ is set is a
    # note-on (C4, velocity 100), then nothing.
    let(:keyboard) {
      Class.new do
        attr_writer :ready

        def initialize
          @sent = false
          @ready = false
        end

        def frame_times? = false
        def frame_rate = nil
        def close = nil
        def port = 'fake keyboard'
        def connections = ['fake keyboard']

        def read_raw
          return [] if @sent || !@ready

          @sent = true
          [[0.0, [0x90, 60, 100].pack('C*')]]
        end
      end.new
    }

    before(:each) do
      allow(MB::Sound::MIDI::Input).to receive(:new).and_return(keyboard)
    end

    after(:each) do
      MB::Sound.close_midi
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    def define_track
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.triangle * v.amp_env(0.001, 0.1, 0.8, 0.1) * 0.5 } }
    end

    # Commands that open live MIDI, each given a session with a track.
    commands = {
      arm: -> { MB::Sound.arm(:piano) },
      rec: -> { MB::Sound.rec(4, :piano) },
      capture: -> do
        MB::Sound.capture(:piano, 1)
      rescue ArgumentError => e
        raise unless e.message.include?('Nothing played') # (it got past opening live MIDI)
      end,
      midi: -> { MB::Sound.midi },
      knob_cc: -> { MB::Sound.knob(:cut, 0.5, cc: 74) },
      learn: -> { MB::Sound.knob(:res, 0.5) && MB::Sound.learn(:res) },
      wire: -> { MB::Sound.wire(:piano, MB::Sound.midi.stream) },
    }.freeze

    commands.each do |name, command|
      # (ux-friction-11, the maintainer: "Yes, now"; before, a session
      # holding a set kept :default with a line naming `latency :low`)
      it "#{name} switches a session holding a set whose output is open to :low in place, keeping the set" do
        define_track
        session = MB::Sound::Session.default
        session.output # (opened, as a first sound opens it)
        expect { instance_exec(&command) }.to output(/using the :low latency profile, keeping the set/).to_stderr
        expect(MB::Sound::Session.current).to equal(session)
        expect(session).not_to be_closed
        expect(session.arrangement.tracks.keys).to eq([:piano])
        expect(session.output.profile).to eq(:low)
        expect(MB::Sound::Session.output_chosen?).to eq(false)
      end

      it "#{name} gives a session holding a set whose output has not opened the :low output, keeping the set" do
        define_track
        session = MB::Sound::Session.default
        expect { instance_exec(&command) }.to output(/using the :low latency profile, keeping the set/).to_stderr
        expect(MB::Sound::Session.current).to equal(session)
        expect(session).not_to be_closed
        expect(session.arrangement.tracks.keys).to eq([:piano])
        expect(session.output.profile).to eq(:low)
      end

      # (ux-friction-10: the switch changes the output in place, so the
      # session the command fetched stays the one playing)
      it "#{name} keeps its session when a switch happens (the output changes in place)" do
        define_track
        old = MB::Sound::Session.default
        old.output # (open: a session whose output hasn't opened takes :low itself)
        error = nil
        begin
          expect { instance_exec(&command) }.to output(/:low latency profile/).to_stderr
        rescue StandardError => e
          error = e
        end
        expect(old).not_to be_closed
        expect(error&.message.to_s).not_to match(/Session is closed/)
        expect(MB::Sound::Session.current).to equal(old)
        expect(old.arrangement.tracks.keys).to eq([:piano])
        expect(MB::Sound::Session.current.output.profile).to eq(:low)
      end

      # (fixes-22: the MIDI ports pane's Enter runs `wire midi("name")`
      # pinned to the screen's session, and stayed at :default in a fresh
      # console while a typed line took :low)
      it "#{name} run pinned to the default session (a pane key's line) gives its fresh output :low, keeping the set" do
        define_track
        session = MB::Sound::Session.default
        expect {
          MB::Sound::Session.with_context(session: session) { instance_exec(&command) }
        }.to output(/using the :low latency profile, keeping the set/).to_stderr
        expect(MB::Sound::Session.current).to equal(session)
        expect(session).not_to be_closed
        expect(session.arrangement.tracks.keys).to eq([:piano])
        expect(session.output.profile).to eq(:low)
      end
    end

    it 'midi pinned to the default session in a fresh console takes :low without starting a session' do
      session = MB::Sound::Session.default
      expect {
        MB::Sound::Session.with_context(session: session) { MB::Sound.midi }
      }.to output(/\ALive MIDI: using the :low latency profile \(-L/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.output.profile).to eq(:low)
    end

    it 'midi typed in a fresh console keeps the session too (it takes the :low output)' do
      session = MB::Sound::Session.default
      expect { MB::Sound.midi }.to output(/\ALive MIDI: using the :low latency profile \(-L/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.output.profile).to eq(:low)
    end

    it 'a pinned line on an open :default output stays there, saying how to get :low' do
      session = MB::Sound::Session.default
      session.output
      expect {
        MB::Sound::Session.with_context(session: session) { MB::Sound.midi }
      }.to output(/\ALive MIDI: staying on the :default latency \(about \d+ ms from key to sound\), since a line run from a pane or a scheduled block keeps its session; for about \d+ ms, run `latency :low` at the console/).to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.output.profile).to eq(:default)
    end

    it 'a line pinned to another session leaves the default session alone' do
      other = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, channels: 2)
      session = MB::Sound::Session.default
      expect {
        MB::Sound::Session.with_context(session: other) { MB::Sound.live_midi_latency }
      }.not_to output.to_stderr
      expect(session.output_open?).to eq(false)
    ensure
      other&.close
    end

    it "the maintainer's track then arm: the track is armed and a key played sounds through it" do
      define_track
      session = MB::Sound::Session.default
      peak = 0.0
      session.add_tap { |mix| peak = [peak, mix.map { |c| c.abs.max }.max].max }
      entry = nil
      expect { entry = MB::Sound.arm(:piano) }.to output(/using the :low latency profile, keeping the set/).to_stderr
      expect(session.output.profile).to eq(:low)
      expect(entry).to be_a(MB::Sound::Session::Journal::Entry)
      expect(session.arrangement.armed).to eq({ piano: nil })
      expect(wait_until { session.players.key?(:piano) && session.keys_on?(:piano) }).to eq(true)
      keyboard.ready = true
      expect(wait_until { peak > 0.01 }).to eq(true) # (a quiet monitor before: silence)
      expect(session.midi_in.held_notes.map(&:note)).to eq([60])
    end

    # (ux-friction-10, the maintainer's pick "Swap output in place": the
    # explicit switches keep the set; a new session starts only for an
    # output that can't change in place, saying why and what went)
    it 'latency and use_output keep the set, and name why and what went when the output cannot change in place' do
      expect { MB::Sound.latency(:low) }.not_to output.to_stderr
      define_track
      MB::Sound.knob(:cut, 0.5)
      session = MB::Sound::Session.default
      expect { MB::Sound.latency(:safe) }.not_to output.to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.output.profile).to eq(:safe)
      expect(session.arrangement.tracks.keys).to eq([:piano])
      expect(session.knobs.keys).to include(:cut)
      expect(MB::Sound::Session.dropped).to eq([])
      expect { MB::Sound.use_output(:device) }.not_to output.to_stderr
      expect(MB::Sound::Session.default).to equal(session)

      four = MB::Sound::NullOutput.new(channels: 4, sleep: false)
      expect { MB::Sound.use_output(four) }.to output(
        /\Ause_output started a new session \(the output couldn't change in place: the new output has 4 channels and this session plays 2\) without the set: 1 track \(:piano\) and 1 knob \(:cut\) dropped; choose the output before building a set\n\z/
      ).to_stderr
      expect(MB::Sound::Session.default).not_to equal(session)
      expect(session).to be_closed
      expect(MB::Sound::Session.dropped).to eq(['1 track (:piano)', '1 knob (:cut)'])
      expect { MB::Sound.use_output(nil) }.not_to output.to_stderr
    end

    it 'a knob with a controller in a fresh console switches to :low and keeps the knob' do
      # (the knob used to be defined before live MIDI opened, so the switch
      # closed the session holding it)
      k = nil
      expect { k = MB::Sound.knob(:cut, 0.5, cc: 74) }.to output(/using the :low latency profile/).to_stderr
      session = MB::Sound::Session.default
      expect(session.output.profile).to eq(:low)
      expect(session.knobs[:cut]).to equal(k)
      expect(session.controls.targets_on(session.knob_midi, 74)).to eq([:cut]) # (the controller layer serves it: live knobs M2)
    end

    it 'midi alone in a fresh console still switches to :low' do
      expect { MB::Sound.midi }.to output(/using the :low latency profile/).to_stderr
      expect(MB::Sound::Session.default.output.profile).to eq(:low)
    end

    it 'latency :low first, then a track and arm, plays through :low' do
      expect { MB::Sound.latency(:low) }.not_to output.to_stderr
      define_track
      session = MB::Sound::Session.default
      expect { MB::Sound.arm(:piano) }.not_to output.to_stderr
      expect(MB::Sound::Session.default).to equal(session)
      expect(session.output.profile).to eq(:low)
      expect(session.arrangement.armed.keys).to eq([:piano])
    end
  end
end

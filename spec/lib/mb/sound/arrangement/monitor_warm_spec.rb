# An armed track's live monitor warms with notes (arm-low-1): the
# warm-up copied the monitor from its recipe, which can't print a
# LiveClip, so it failed, and the first buffers after `arm` and the first
# key compiled the patch's voice path on the render thread (measured with
# YJIT at 256 frames on a SoundFont piano: 58-100 ms for the monitor's
# first buffer and 40-50 ms for the first key, against a 5.3 ms period: a
# dropout at the first sound).  The monitor's warm-up now builds the patch
# on a LiveClip of the sandbox's own MIDI input playing a few notes
# (Arrangement::Recording.monitor_warm_input), so its voices strike,
# hold, and release there, and the live graph plays the same samples.
require_relative '../../../../support/midi_list_source'

RSpec.describe('an armed track\'s monitor warm-up', :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }

  before { MB::Sound::Session::Warming.forget! }

  def new_session(warm)
    out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
    s = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 2,
                               buffer_size: 256, realtime: false, raise_errors: true)
    s.warm_changes = warm
    s
  end

  # Arms track :lead in a session whose MIDI input plays a note at 0.5 s;
  # returns the mix of +buffers+ buffers after the arm and the session's
  # warm-ups.
  def armed(warm, buffers: 200)
    MB::Sound.seed(5)
    s = new_session(warm)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:lead) { |c|
        MB::Sound.synth(c, voices: 2) { |v|
          v.hz.saw.rnd * v.amp_env(0.005, 0.1, 0.6, 0.05) * 0.3
        }
      }
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.note_on(60, 0.8, time: 1/2r), ev.note_off(60, time: 1r), ev.cc(99, 0, time: 1000r), realtime: true))
      MB::Sound.arm(:lead)
      mix = buffers.times.map { s.process_buffer.map(&:dup) }.transpose.map { |c| SpecBuffers.join(c) }
      [mix, s.warmed]
    ensure
      MB::Sound.disarm(:lead)
      s.close
    end
  end

  it 'plays the monitor\'s copy with notes in the sandbox (voices strike there before any key)' do
    seen = []
    s = new_session(true)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:lead) { |c| MB::Sound.synth(c, voices: 2) { |v| v.gate.spy { |buf| seen << buf.max if buf.max > 0 } * v.hz.saw * 0.1 } }
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.cc(99, 0, time: 1000r), realtime: true)) # (no key played)
      MB::Sound.arm(:lead)
      warm = s.warmed.find { |w| w.name == :lead }
      expect(warm).not_to be_nil
      expect(warm.result).to eq(:played), "the monitor's warm-up: #{warm.result} #{warm.reason}"
      expect(seen).not_to be_empty # (the sandbox's copy played the warm-up's notes)
    ensure
      MB::Sound.disarm(:lead)
      s.close
    end
  end

  it 'leaves what the monitor plays unchanged (the same samples with and without the warm-up)' do
    cold, = armed(false)
    hot, warmed = armed(true)
    expect(warmed.map(&:result)).to include(:played)
    expect(hot.map(&:max).max).to be > 0.05 # (the key sounded)
    hot.zip(cold).each { |h, c| expect(h).to eq(c) }
  end

  # ux-friction-6: the maintainer's "first time I armed the beat a bunch of
  # simultaneous hits went out to the KRONOS": the warm-up's copy of a MIDI
  # out track's monitor sent the warm-up chord straight to the synth (live
  # input is sent at once), 92 messages in one burst.
  it 'sends nothing to a MIDI out track\'s destination from the warm-ups, then the keys as played' do
    s = new_session(true)
    d = MB::Sound.midi_out(log: true)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:hw, d)
      MB::Sound.bg(:hw, MB::Sound.seq(MB::Sound::C3, nil).n4.loop)
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.note_on(38, 0.5, time: 1/2r), ev.note_off(38, time: 1r), ev.cc(99, 0, time: 1000r), realtime: true))
      MB::Sound.arm(:hw)
      expect(s.warmed.map(&:name)).to eq([:hw]) # (one synth: the arm builds nothing)
      expect(d.log).to eq([]) # (nothing from its warm-up)
      300.times { s.process_buffer }
      expect(d.log.select { |f, _| f.nil? }).to eq([[nil, [0x90, 38, 64]], [nil, [0x80, 38, 64]]]) # (the key, at once)
      expect(d.log.reject { |f, _| f.nil? }.map { |_, b| b[1] }.uniq).to eq([48]) # (the clip, timed)
    ensure
      MB::Sound.disarm(:hw)
      s.close
    end
  end
end

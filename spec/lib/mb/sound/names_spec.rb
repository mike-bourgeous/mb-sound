require_relative '../../../support/midi_list_source'

# What a name means (the maintainer, 2026-12-24: "A name makes it a track";
# unknown names are questioned).  His `bg :light, L.gen.dorian_melody` for
# :lights played beside the set; `untrack :echo` on a bus and `unplay :light`
# were refused; "How do I get the clip from the track to mutate it?"
RSpec.describe('names of tracks, players, and buses', :aggregate_failures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false, channels: 1) }
  let(:arr) { session.arrangement }

  after {
    session.close
    MB::Sound.rewind
  }

  def run(n = 4, &block)
    r = MB::Sound::Session.with_context(session: session) { MB::Sound.instance_exec(&block) } if block
    n.times { session.process_buffer }
    r
  end

  def playing?(name) = session.playing_after_queue?(name)

  def riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3).n8.loop

  before do
    r = riff
    run do
      track(:lights) { |c| synth(c) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
      bg(:lights, r)
    end
  end

  describe 'a clip on a name nothing has' do
    it 'is refused, naming the near one, and nothing plays' do
      r = riff
      expect { run { bg(:light, r) } }.to raise_error(ArgumentError, /bg :light: there is no track :light \(did you mean :lights\?\); nothing was changed.*track :light, L\.inst\.x, clip/)
      expect { run { bg(:zebra, r) } }.to raise_error(ArgumentError, /no track :zebra \(tracks: :lights\)/)
      expect { run { bg(:light, grid(16, kick: 'x...').loop) } }.to raise_error(ArgumentError, /did you mean :lights/)
      expect(playing?(:light)).to eq(false)
      expect(arr.tracks.keys).to eq([:lights])
    end

    it 'takes a generator, which brings its instrument, unless the name is spelled like another' do
      expect { run { bg(:light, MB::Sound::L.gen.dorian_melody) } }.to raise_error(ArgumentError, /did you mean :lights/)
      expect { run { bg(:light, MB::Sound::L.gen.dorian_melody.call) } }.to raise_error(ArgumentError, /did you mean :lights/)
      run { bg(:lights2, MB::Sound::L.gen.dorian_melody) }
      run { bg(:zebra, MB::Sound::L.gen.dorian_melody) }
      expect(playing?(:lights2) && playing?(:zebra)).to eq(true)
    end

    it 'says that a bus plays no clips' do
      r = riff
      run { bus(:echo) { |s| s.delay(0.1) } }
      expect { run { bg(:echo, r) } }.to raise_error(ArgumentError, /:echo is a bus, which plays no clips/)
    end

    it 'plays in a take from before, on the default voice' do
      code = "bg :light, seq(A2, C3).n8.loop\n"
      heard = [true, false].map { |named|
        r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: 0, fade_out: 0, rng: nil, ends: 1r, named: named) { |t| t.line(0r, [0r], code) }
        peak = 0.0
        play = -> { r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0) { |mix| peak = [peak, mix[0].abs.max].max } }
        expect(&play).to output(named ? /no track :light/ : /.*/).to_stderr
        peak > 0
      }
      expect(heard).to eq([false, true])
      expect(MB::Sound::Take.new(session: session).to_ruby).to include("  named: true,\n")
    end
  end

  describe 'untrack, unplay, and unbus' do
    %i[untrack unplay unbus].each do |word|
      it "#{word} takes out a track, a player, or a bus, and undo brings each back" do
        run {
          bus(:echo) { |s| s.delay(0.1) }
          bg(:hum, 110.hz.sine.at(0.1))
        }
        run(60) { public_send(word, :echo) }
        expect(session.bus?(:echo)).to eq(false)
        run(60) { undo(on: :now) }
        expect(session.bus?(:echo)).to eq(true)

        run(60) { public_send(word, :lights) }
        expect(arr.tracks).to be_empty
        expect(playing?(:lights)).to eq(false)
        expect(session.stopped).not_to have_key(:lights) # (nothing `resume` could bring back without its track)
        run(60) { undo(on: :now) }
        expect(arr.tracks.keys).to eq([:lights])
        expect(playing?(:lights)).to eq(true)

        run(60) { public_send(word, :hum) }
        expect(playing?(:hum)).to eq(false)
        expect(session.stopped).not_to have_key(:hum)
        run(60) { undo(on: :now) }
        expect(playing?(:hum)).to eq(true)

        expect { run { public_send(word, :light) } }.to raise_error(ArgumentError, /#{word}: nothing is named :light \(did you mean :lights\?\)/)
      end
    end

    it 'forgets a stopped track with it; undo keeps it resumable' do
      run(4) { stop(:lights, fade: 0) }
      expect(session.stopped.keys).to eq([:lights])
      run { untrack(:lights) }
      expect(session.stopped).to be_empty
      run(120) { undo(on: :now) }
      expect(session.stopped.keys).to eq([:lights])
      expect(arr.tracks.keys).to eq([:lights])
    end

    it 'disarms an armed track, one undo step' do
      session.midi_in(nil).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new) # (no device is opened)
      run { arm(:lights) }
      run(60) { untrack(:lights) }
      expect([arr.tracks, arr.arms]).to all(be_empty)
      run(60) { undo(on: :now) }
      expect(arr.tracks.keys).to eq([:lights])
      expect(arr.arms.keys).to eq([:lights])
      expect(arr.arm_problems).to eq([])
      expect(playing?(:lights)).to eq(true)
    end
  end

  describe 'a track by its name' do
    it 'is the track, printed as its line, with its clip' do
      run { track(:keys, MB::Sound::L.inst.fm_ep, seq(MB::Sound::C4).loop) }
      tr = run { track(:keys) }
      expect(tr).to equal(arr.tracks[:keys])
      expect(PP.pp(tr, +'')).to match(/^track :keys, .*:fm_ep/)
      expect(tr.clip).to be_a(MB::Sound::Sequence::Clip)
      run { untrack(:keys) }
      expect(tr.inspect).to eq('#<Track :keys, not in the set>')
    end

    it 'tweaks its clip with a block, one undo step' do
      before = arr.tracks[:lights].clip
      run(120) { tweak(:lights) { it.legato(1/2r) } }
      now = arr.tracks[:lights].clip
      expect(now.named? && now.name.to_s).to end_with('_v2')
      expect(now.events.map(&:length)).to eq(before.legato(1/2r).events.map(&:length))
      expect(session.undo_steps.last.label).to match(/\Atweak\(:lights\) \{ it\.legato\(1\/2r\) \} -> /)
      run(120) { undo(on: :now) }
      expect(arr.tracks[:lights].clip).to equal(before)
    end

    it 'says what a tweak block should give' do
      expect { run { tweak(:lights) { 3 } } }.to raise_error(ArgumentError, /the block gave Integer, not a clip/)
      expect { run { tweak(:lights) { it } } }.to raise_error(ArgumentError, /the same clip/)
      expect { run { tweak(:lights) { it.legatto(1) } } }.to raise_error(ArgumentError, /a clip has no legatto\s+Did you mean\?\s+legato/)
      expect { run { tweak(:lights, transpose: 2) { it } } }.to raise_error(ArgumentError, /a transform or a block, not both/)
    end
  end
end

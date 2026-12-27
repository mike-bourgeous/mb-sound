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
      expect { run { bg(:light, r) } }.to raise_error(ArgumentError, /bg :light: there is no track :light \(did you mean :lights\?\), so this clip isn't played.*track :light, L\.inst\.x, clip/)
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

    it 'takes a generator for another part of a name' do
      run { bg(:bass1, MB::Sound::L.gen.dorian_melody) }
      run { bg(:bass_low, MB::Sound::L.gen.dorian_melody) }
      expect(playing?(:bass_low)).to eq(true)
      expect { run { bg(:bas, MB::Sound::L.gen.dorian_melody) } }.to raise_error(ArgumentError, /did you mean :bass/)
    end

    it 'plays in the scene block of a loaded set, whose line was written so' do
      text = <<~SET
        graph 53, kind: :set
        bpm 120
        scene(:one) { bg :ghost, seq(A2).n8.loop }
      SET
      s = session
      run { MB::Sound::GraphIO.load(text, session: s) }
      run(200) { go(:one) }
      expect(playing?(:ghost)).to eq(true)
      r = riff
      expect { run { bg(:other, r) } }.to raise_error(ArgumentError, /no track :other/)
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
      expect(session.questions_names?).to eq(true)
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

  describe 'takes out for good, and undo and redo agree' do
    def gone = [arr.tracks.keys, session.player_named?(:lights)]

    it 'a player by its number' do
      n = run { bg(110.hz.sine.at(0.1)) }.name
      run(60) { unplay(n) }
      expect(playing?(n)).to eq(false)
      run(60) { undo(on: :now) }
      expect(playing?(n)).to eq(true)
    end

    it 'a start that waits for its bar' do
      run { bg(:hum, 110.hz.sine.at(0.1), on: 2) }
      run(400) { unplay(:hum) }
      expect(session.player_named?(:hum)).to eq(false)
      run(400) { undo(on: :now) }
      expect(playing?(:hum)).to eq(true)
    end

    it 'one that fades out, and undo keeps it resumable' do
      run { bg(:hum, 110.hz.sine.at(0.1), on: :now) }
      run(4) { stop(:hum, fade: 1) }
      run(200) { unplay(:hum) }
      expect(session.stopped).not_to have_key(:hum)
      run { undo(on: :now) }
      expect(session.stopped).to have_key(:hum)
    end

    it 'one whose stop fades or waits' do
      [{ fade: 1 }, { on: 4 }].each do |how|
        run(4) { stop(:lights, **how) }
        run(20) { untrack(:lights) }
        run(400)
        expect(gone).to eq([[], false])
        expect(session.stopped).not_to have_key(:lights)
        run(400) { undo(2, on: :now) }
        expect(playing?(:lights)).to eq(true)
      end
    end

    it 'redone as it was the first time' do
      run(60) { untrack(:lights) }
      run(60) { undo(on: :now) }
      run(60) { redo!(on: :now) }
      expect(gone).to eq([[], false])
      run(60) { undo(on: :now) }
      expect(playing?(:lights)).to eq(true)
      run(60) { stop(:lights, fade: 0) } # (and a stop keeps it again)
      expect(session.stopped).to have_key(:lights)
    end
  end

  # (what `untrack` did then: Take::Replay without `named: true`)
  describe 'in a take from before' do
    before { session.questions_names = false }

    it 'refuses an armed track and a player, and keeps an untracked one for resume' do
      run { bg(:hum, 110.hz.sine.at(0.1)) }
      expect { run { untrack(:hum) } }.to raise_error(ArgumentError, /untrack: no track :hum/)
      session.midi_in(nil).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
      run { arm(:lights) }
      expect { run { untrack(:lights) } }.to raise_error(ArgumentError, /it is armed/)
      run { disarm(:lights) }
      run(60) { untrack(:lights) }
      expect(session.stopped).to have_key(:lights)
    end

    it 'goes on after clear_set' do
      r = riff
      run(20) { clear_set }
      run { bg(:light, r) }
      expect(playing?(:light)).to eq(true)
    end
  end

  # (the same for the keys' rule: Arrangement::OneSynth)
  it 'keeps the rules of a take through clear_set and its undo' do
    old = session.arrangement
    old.one_synth = false
    old.hands_win = false
    session.questions_names = false
    rules = -> { [*session.arrangement.keys_design, session.questions_names?] }
    run(60) { clear_set }
    expect(session.arrangement).not_to equal(old)
    expect(rules.()).to eq([false, false, false])
    run(60) { undo(on: :now) }
    expect(rules.()).to eq([false, false, false])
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

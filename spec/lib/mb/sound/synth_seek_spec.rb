# A one-shot clip started over by a seek or rewind while its synth still
# rings plays what it plays from a fresh start, however many voices the synth
# has.  Voices the clip hadn't used ended with it and never came back: a note
# given to one was silent.
RSpec.describe('Seeking back while a one-shot clip rings') do
  around do |ex|
    old = MB::Sound::Plan.enabled
    ex.run
  ensure
    MB::Sound::Plan.enabled = old
    MB::Sound.rewind
  end

  # Two notes, 0.6 s apart; the last ends 0.75 s in
  let(:clip) { MB::Sound.seq(MB::Sound::C3.n16, MB::Sound.rest.n4, MB::Sound::E3.n16) }
  let(:envelope) { proc { |v| v.env(0.01, 0.1, 0.5, 0.5) * 0.5 } }

  # The sound of +sound+ played for +before+ blocks of 800 frames, then for
  # +after+ more once +jump+ was typed: [before, after].
  def play(sound, before: 0, after: 40, plans: true, jump: nil)
    MB::Sound::Plan.enabled = plans
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: false, master_gain: 1, raise_errors: true)
    typed = ->(&b) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&b) } }
    typed.call { bg :a, sound, on: :now }
    parts = [before, after].map.with_index { |n, i|
      typed.call(&jump) if i == 1 && jump
      n == 0 ? nil : SpecBuffers.join(Array.new(n) { s.process_buffer[0].dup })
    }
    @players_left = s.players.length
    parts
  ensure
    s&.close
    MB::Sound.rewind
  end

  jumps = { 'seek 0' => proc { seek 0 }, 'rewind' => proc { rewind } }

  # (15: between its notes; the rest: ringing, 0.8 s to 1.13 s in)
  SlowTier.slow_tier([[1, 2, 3, 4, 8], [5, 6, 7]]).flatten.product([true, false]).each do |voices, plans|
    it "plays the clip as from a fresh start, #{voices} voice#{'s' if voices > 1}, #{plans ? 'planned' : 'unplanned'}" do
      sound = -> { clip.synth(voices: voices, &envelope) }
      fresh = play(sound.(), plans: plans)[1]
      slow_tier([[48, 62], [15, 54, 68]]).flatten.each do |at|
        ring = play(sound.(), before: at, plans: plans)[1]
        jumps.each do |name, jump|
          label = "#{name} after #{at} blocks"
          again = play(sound.(), before: at, plans: plans, jump: jump)[1]
          expect(again.abs.max).to be >= fresh.abs.max * 0.99, label
          next if voices == 1 || at == 15

          # (the note that rings on keeps its voice)
          expect((again - ring - fresh).abs.max).to be < 1e-5, label
        end
      end
    end
  end

  {
    'two envelopes on one gate' => proc { |v| v.env(0.01, 0.1, 0.5, 0.5, gate: v.gate) * 0.3 + v.env(0.01, 0.2, 0.2, 0.5, gate: v.gate) * 0.3 },
    'a voice that sleeps' => proc { |v| (v.env(0.01, 0.1, 0.5, 0.5) * 0.5).proc { |x| x } },
    'a voice with a filter' => proc { |v| (v.hz.saw * v.env(0.01, 0.1, 0.5, 0.5)).lp4(900, resonance: 0.5) },
    'a struck voice' => proc { |v| v.trigger.ping(v.hz.freq, decay: 0.5) },
  }.each do |name, voice|
    it "plays #{name} again" do
      sound = -> { clip.synth(voices: 4, &voice) }
      fresh = play(sound.())[1]
      again = play(sound.(), before: 54, jump: jumps['seek 0'])[1]
      # (the first note alone, before the ring adds much)
      expect(again[0...8000].abs.max).to be_between(fresh[0...8000].abs.max * 0.8, fresh[0...8000].abs.max * 1.6)
    end
  end

  it 'plays again however long the last note rings' do
    stub_const('MB::Sound::Notes::Node::TAIL_SECONDS', 0.1)
    sound = -> { clip.synth(voices: 4, &envelope) }
    expect(play(sound.(), before: 62, jump: jumps['seek 0'])[1].abs.max).to be >= play(sound.())[1].abs.max * 0.99
  end

  it 'stays over, and its player leaves, when nothing seeks' do
    after = play(clip.synth(voices: 8, &envelope), before: 80)[1]
    expect(after.abs.max).to eq(0)
    expect(@players_left).to eq(0)
  end

  it 'lets what waits for a voice to end (and_then) follow it once the clip is over' do
    tag = proc { |v| (v.env(0.01, 0.1, 0.5, 0.1) * 0.1).and_then(330.hz.sine.at(0.7).until(0.1)) }
    expect(play(clip.synth(voices: 2, &tag), after: 90)[1].abs.max).to be > 0.3
  end
end

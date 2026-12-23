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
    'an oversampled voice' => proc { |v| (v.hz.saw * v.env(0.01, 0.1, 0.5, 0.5)).softclip.oversample(2) },
    'a voice with an LFO in time' => proc { |v| v.hz.saw.lp4(1.n8.lfo.at(300..900)) * v.env(0.01, 0.1, 0.5, 0.5) },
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

  # Read by nobody while a note of 4 s rings on: all but that voice rest.
  {
    'a filtered voice' => proc { |v, i| (v.hz.saw * v.env(0.01, 0.1, 0.5, i == 0 ? 4 : 0.1)).lp4(900) },
    'an oversampled voice' => proc { |v, i| (v.hz.saw * v.env(0.01, 0.1, 0.5, i == 0 ? 4 : 0.1)).softclip.oversample(2) },
    'a voice with an LFO in time' => proc { |v, i| v.hz.saw.lp4(1.n8.lfo.at(300..900)) * v.env(0.01, 0.1, 0.5, i == 0 ? 4 : 0.1) },
    'a voice that settles at an offset' => proc { |v, i| v.hz.saw * v.env(0.01, 0.1, 0.5, i == 0 ? 4 : 0.1) + 0.05 },
  }.each do |name, voice|
    it "#{name} rests once the clip is done with it" do
      synth = clip.synth(voices: 8, spares: 0, &voice)
      100.times { synth.sample(800) }
      expect((0...8).count { |i| synth.asleep?(i, nil) }).to eq(7)
    end
  end

  # (with every voice at rest, a block over a grid point stopped at it)
  it 'keeps its time in the tail, in blocks of any size' do
    [367, 800, 2048].each do |size|
      MB::Sound.rewind
      synth = clip.synth(voices: 4, tail: 3, &envelope)
      n = 0
      n += synth.sample(size).length while n < 120_000
      expect((synth.stream_time * 48000).to_i).to eq(n), "blocks of #{size}"
    end
  end

  # (nodes inside the oversampler had read past the seek's own note)
  it 'plays the first note of an oversampled voice, envelope and all, once every voice rests' do
    voice = proc { |v| (v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 0.2)).softclip.oversample(2) }
    sound = -> { clip.synth(voices: 4, tail: 3, &voice) }
    fresh = play(sound.(), after: 15)[1].abs.max
    [true, false].each do |plans|
      expect(play(sound.(), before: 90, after: 15, plans: plans, jump: jumps['seek 0'])[1].abs.max).to be_within(fresh * 0.05).of(fresh)
    end
  end

  # What counts time in a voice counts it while the voice rests: the same
  # sound as from voices that never do.
  {
    'an LFO in time' => proc { |v| v.env(0.01, 0.1, 0.5, 2, gm: false) * 3.n8.lfo.sine.at(0.1..1) },
    'an until' => proc { |v| v.env(0.01, 0.1, 0.5, 2, gm: false).until(8) },
  }.each do |name, voice|
    it "keeps #{name} in place through a rest that a swap or its undo ends" do
      renders = [true, false].map { |rests|
        allow_any_instance_of(MB::Sound::Synth).to receive(:may_rest?).and_return(false) unless rests
        loop4 = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3, MB::Sound::C4).n4.loop
        MB::Sound.rewind
        s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: false, master_gain: 1, raise_errors: true)
        typed = ->(&b) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&b) } }
        one_shot = clip
        typed.call { track(:a, loop4) { |c| c.synth(voices: 4, &voice) }; bg :a, on: :now }
        out = Array.new(560) { |i|
          typed.call { swap :a, one_shot } if i == 125
          typed.call { undo } if i == 300
          s.process_buffer[0].dup
        }
        s.close
        MB::Sound.rewind
        SpecBuffers.join(out)
      }
      expect((renders[0] - renders[1]).abs.max).to be < 1e-3
      # (the loop is back at frame 288000)
      expect(renders[0][300_000...380_000].abs.max).to be > 0.05
    end
  end

  # (a swap jumps inside the read: voices woke and rested again in that block)
  it 'plays every note of a clip swapped in while voices rest' do
    [256, 800, 2048].each do |size|
      MB::Sound.rewind
      source = MB::Sound::MIDI::ClipSource.new(clip, transport: MB::Sound::Sequence::Transport.new)
      synth = MB::Sound.synth(MB::Sound::MIDI::Stream.new(source), voices: 4, &envelope)
      out = []
      pos = 0
      while pos < 96_000
        if pos >= 40_000 && source.clip.equal?(clip)
          source.swap_clip(MB::Sound.seq(MB::Sound::C4.n16, MB::Sound.rest.n4, MB::Sound::E4.n16, MB::Sound.rest.n1), time: 0.45r)
        end
        out << synth.sample(size).dup
        pos += size
      end
      sound = SpecBuffers.join(out)
      # (at 0.9 s, and its second note 0.625 s later)
      [43_200, 73_200].each { |f| expect(sound[f...(f + 6000)].abs.max).to be > 0.3, "blocks of #{size}, frame #{f}" }
    end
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

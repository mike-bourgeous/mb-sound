# The containers trial (Session::Container::Run): what a `wire` line reads is
# held and run by a container, the Session or each voice.
RSpec.describe('containers that run what they hold', :aggregate_failures) do
  before do
    @sessions = []
    @was = MB::Sound::Session::Container::Run.enabled
    MB::Sound::Session::Container::Run.enabled = true
  end

  after do
    @sessions.each(&:close)
    MB::Sound::Session::Container::Run.enabled = @was
    MB::Sound::Session::Container::Run.over = :hold
    MB::Sound.rewind
  end

  def session(size: 256)
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true).tap { |s| @sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # +frames+ more frames, in the Session's blocks, the last one cut there.
  def play(s, frames)
    out = []
    while frames > 0
      n = [s.buffer_size, frames].min
      out << s.process_buffer(n)[0].dup
      frames -= n
    end
    Numo::SFloat.zeros(0).concatenate(*out)
  end

  def far(a, b) = (a - b).abs.max

  PLAIN_VOICE = ->(v, cutoff) { v.hz.saw.lp4(cutoff) * v.amp_env(0.01, 0.1, 0.6, 0.1) }
  # (a Ruby node keeps it out of whole-voice plans: it sleeps between notes)
  SLEEPING_VOICE = ->(v, cutoff) { (v.hz.saw.lp4(cutoff) * v.amp_env(0.01, 0.05, 0.3, 0.05)).proc { |x| x } }

  # A second of :lead with +source+ on its cutoff, wired or written.
  def lead(source, voice, how, size)
    s = session(size: size)
    run(s) {
      track(:lead, seq(MB::Sound::C3, nil, MB::Sound::G3, nil, nil, nil, MB::Sound::B3, nil).n16.loop) { |c|
        c.synth(voices: 3) { |v| voice.(v, how == :written ? source.(v).around(800, 1.oct) : 800) }
      }
      bg :lead
      wire :"lead/lp4/cutoff", source.(track), 1.oct if how == :wired
    }
    play(s, 96_000)
  end

  # (m7-voices-1 with the voices' own sources: the note that goes on in another
  # lane takes what its voice held along)
  it "keeps each voice's own LFO going as the line is typed again with another number of voices" do
    out = [nil, 5, 3].map { |count|
      s = session
      line = ->(n) { run(s) { track(:lead, events([0r, 8r, 48, 0.8], [1/32r, 7r, 52, 0.8], [1/16r, 7r, 55, 0.8], length: 8r).loop) { |c| c.synth(voices: n) { |v| PLAIN_VOICE.(v, 800) } } } }
      line.(count == 3 ? 8 : 4)
      run(s) { bg :lead; wire :"lead/lp4/cutoff", track.lfo(5), 1.oct }
      play(s, 60_000)
      line.(count) if count
      play(s, 120_000)
    }
    expect(out[0].abs.max).to be > 0.05
    expect(far(out[1], out[0])).to be < 1e-3
    expect(far(out[2], out[0])).to be < 1e-3
  end

  {
    'an LFO at its note' => ->(v) { v.hz.lfo }, 'an LFO of its own' => ->(v) { v.lfo(5) }, 'its velocity' => ->(v) { v.velocity },
    'an envelope times its key' => ->(v) { v.keytrack * v.env(0.1, 0.2, 0.3, 0.1) },
  }.each do |name, source|
    { 'a plain voice' => PLAIN_VOICE, 'a voice that sleeps' => SLEEPING_VOICE }.each do |kind, voice|
      it "plays #{name}, one in each voice, as written in the code: #{kind}" do
        [128, 333].each do |size|
          written, wired, dry = %i[written wired dry].map { |how| lead(source, voice, how, size) }
          expect(far(written, wired)).to eq(0)
          expect(far(written, dry)).to be > 0.01
        end
      end
    end
  end

  it 'plays an LFO held by the Session as the old way does' do
    way = ->(on) {
      MB::Sound::Session::Container::Run.enabled = on
      s = session
      run(s) { track(:lead, seq(MB::Sound::C3, MB::Sound::E3).n8.loop) { |c| c.synth(voices: 2) { |v| PLAIN_VOICE.(v, 800) } }; bg :lead }
      play(s, 9600)
      run(s) { wire :"lead/lp4/cutoff", 3.hz.lfo, 1.oct }
      play(s, 48_000)
    }
    expect(far(way.(true), way.(false))).to eq(0)
  end

  it 'keeps an LFO running while its cable is off, and gives a track that starts late its place now' do
    s = session
    lfo = 0.1.hz.lfo.ramp
    run(s) { knob :a, 0, range: -1..1; wire :a, lfo, 1; bg :a, knob(:a) * 1 }
    play(s, 4800)
    run(s) { mute :'a/lfo' }
    play(s, 72_000)
    run(s) { level :a, -200.db; bg :late, lfo * 1, on: :now }
    play(s, 24_000)
    at = s.frame
    expect(play(s, 1)[0]).to be_within(1e-3).of(at / 48_000.0 * 0.2)
  end

  it 'holds the last value of a source that is over, or gives nothing' do
    { hold: 1.0, silence: 0.0 }.each do |over, last|
      MB::Sound::Session::Container::Run.over = over
      s = session
      run(s) { knob :a, 0, range: 0..1; wire :a, tween([0.2, 1.0], 1/8r).until(1/4r), 1; bg :a, knob(:a) * 1 }
      expect(play(s, 48_000)[-1]).to be_within(1e-3).of(last)
    end
  end

  [1, 0.5].each do |scale|
    it "comes back in step with a shared LFO (times #{scale}) after an unwire and undo, or a mute" do
      s = session
      lfo = 1.7.hz.lfo
      run(s) {
        a, b = %i[a b].map { |n| knob(n, 0.5, range: 0..1) }
        bg :x, a - b
        wire :a, scale == 1 ? lfo : lfo * scale, 0.3
        wire :b, scale == 1 ? lfo : lfo * scale, 0.3
      }
      expect(play(s, 9600).abs.max).to be < 1e-6
      { -> { unwire :'b/lfo' } => -> { undo }, -> { mute :'b/lfo' } => -> { unmute :'b/lfo' } }.each do |rest, back|
        run(s, &rest)
        expect(play(s, 100_000).abs.max).to be > 0.03
        run(s, &back)
        play(s, 512)
        expect(play(s, 48_000).abs.max).to be < 1e-6
      end
    end
  end

  # (before, the first of these to play set the LFO's rate for both, and
  # playback stopped)
  it 'reads an outside LFO at the edge of .oversample, whichever line comes first' do
    late = %i[track wire].map { |first|
      s = session
      lfo = 1.7.hz.lfo
      lines = [-> { bg :os, (lfo * 0.5).oversample(2), on: :now }, -> { knob :a, 0, range: -1..1; wire :a, lfo, 0.5 }]
      (first == :track ? lines : lines.reverse).each { |l| run(s, &l); play(s, 4800) }
      expect(lfo.sample_rate).to eq(48_000)
      run(s) { bg :kn, knob(:a) * -1, on: :now }
      # (a track that played before the wire hears the LFO 3 ms late from then
      # on: its resamplers had read ahead already)
      near = first == :track ? 0.02 : 1e-3
      play(s, 48_000)
      expect(play(s, 96_000).abs.max).to be < near
      run(s) { mute :os }
      play(s, 60_000)
      run(s) { unmute :os }
      play(s, 9600)
      expect(play(s, 96_000).abs.max).to be < near
      s
    }
    expect(late.length).to eq(2)
  end

  it 'plays a cable into .oversample the same at any block size' do
    [->(_) { 3.hz.lfo }, ->(t) { t.hz.lfo }].each do |source|
      out = [128, 800].map { |size|
        s = session(size: size)
        run(s) {
          track(:lead, seq(MB::Sound::C3, MB::Sound::E3).n8.loop) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(800).oversample(2) * v.amp_env(0.01, 0.1, 0.6, 0.1) } }
          bg :lead
          wire :"lead/lp4/cutoff", source.(track), 1.oct
        }
        play(s, 48_000)
      }
      expect(far(*out)).to eq(0)
    end
  end

  # (C read the resting knob for a reader that a resampler, or a bigger buffer,
  # had read ahead; it didn't know, and the cable came some 3 ms off)
  {
    '.oversample' => ->(v) { v.hz.saw.lp4(800).oversample(2) },
    '.oversample, a number worked out from the knob' => ->(v) { v.hz.saw.crush(bits: 6).oversample(2) },
    '.with_buffer' => ->(v) { v.hz.saw.lp4(800).with_buffer(700) },
    'neither' => ->(v) { v.hz.saw.lp4(800) },
  }.each do |where, voice|
    it "plays a cable that lands seconds later alike with plans and without: #{where}" do
      enabled = MB::Sound::Plan.enabled
      rebuilds = MB::Sound::Plan.rebuilds
      MB::Sound::Plan.rebuilds = :next_span
      [->(t) { t.velocity * 2.hz.lfo }, ->(_) { 3.hz.lfo }].each do |source|
        out = [true, false, nil].map { |plans|
          MB::Sound::Plan.enabled = plans != false
          s = session
          code = ->(c) { c.synth(voices: 2, seed: 3) { |v| voice.(v) * v.amp_env(0.01, 0.1, 0.4, 0.1) } }
          run(s) { track(:lead, seq(MB::Sound::C3, nil, MB::Sound::E3, nil).n8.loop, &code); bg :lead }
          play(s, 60_000)
          path = s.knobs.keys.find { |k| k.to_s.end_with?('/cutoff', '/bits') }
          run(s) { wire path, source.(track), path.to_s.end_with?('bits') ? 2 : 1.oct } unless plans.nil?
          play(s, 60_000)
        }
        expect(far(out[0], out[1])).to eq(0)
        expect(far(out[0], out[2])).to be > 0.01
      end
    ensure
      MB::Sound::Plan.enabled = enabled
      MB::Sound::Plan.rebuilds = rebuilds
    end
  end

  # A voice's source that reads something from outside the voices (review of
  # container-run-1): the Session holds that, whichever line comes first, and it
  # keeps its place while voices sleep and its rate under `.oversample`.
  describe 'a source in every voice that reads an outside sound' do
    { 'voices that never sleep' => PLAIN_VOICE, 'voices that sleep' => SLEEPING_VOICE }.each do |kind, voice|
      it "plays as written in the voice, whichever line comes first: #{kind}" do
        way = ->(how, order) {
          s = session
          lfo = 0.7.hz.lfo
          source = ->(v) { v.velocity * lfo }
          lines = [
            -> { knob :a, 0, range: -1..1; wire :a, lfo, 0.5 },
            -> {
              track(:lead, events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 55, 0.5], length: 1r).loop) { |c| c.synth(voices: 2) { |v| voice.(v, how == :written ? source.(v).around(800, 1.oct) : 800) } }
              bg :lead, on: :now
              wire :"lead/lp4/cutoff", source.(track), 1.oct if how == :wired
            },
          ]
          (order == :wire_first ? lines : lines.reverse).each { |l| run(s, &l) }
          play(s, 192_000)
        }
        written = way.(:written, :wire_first)
        expect(written.abs.max).to be > 0.05
        expect(far(written, way.(:wired, :wire_first))).to eq(0)
        expect(far(written, way.(:wired, :voice_first))).to eq(0)
      end
    end

    it 'leaves the outside sound its rate under .oversample around the synth, and after a re-run' do
      way = ->(how) {
        s = session
        lfo = 0.7.hz.lfo
        source = ->(v) { v.velocity * lfo }
        code = -> { track(:lead) { |c| c.synth(voices: 2) { |v| PLAIN_VOICE.(v, how == :written ? source.(v).around(800, 1.oct) : 800) }.oversample(2) } }
        run(s) { knob :a, 0, range: -1..1; wire :a, lfo, 0.5 }
        run(s, &code)
        run(s) { bg :lead, seq(MB::Sound::C3, MB::Sound::E3).n8.loop }
        run(s) { wire :"lead/lp4/cutoff", source.(track), 1.oct } if how == :wired
        out = play(s, 48_000)
        run(s, &code)
        expect(lfo.sample_rate).to eq(48_000)
        out.concatenate(play(s, 96_000))
      }
      expect { expect(far(way.(:written), way.(:wired))).to eq(0) }.to output(/kept your edit/).to_stdout
    end
  end

  it 'has a tempo LFO on the timeline after a seek, held by the Session or by a voice' do
    value = ->(source) {
      s = session
      run(s) {
        track(:lead) { |c| c.synth(voices: 1) { |v| v.velocity.around(0.5, 0) * v.amp_env(0.001, 0.1, 1, 0.1) } }
        bg :lead, seq(MB::Sound::C3).n1.loop
        wire :"lead/around/base", source.(track), 0.5
      }
      play(s, 24_000)
      run(s) { seek 33 }
      play(s, 48_000)[-9600..]
    }
    outside, voices = value.(->(_) { 5.bars.lfo.ramp }), value.(->(t) { t.velocity * 0 + 5.bars.lfo.ramp })
    expect(outside.abs.max).to be > 0.01
    expect(far(outside, voices)).to be < 1e-6
  end

  it 'takes `track` after a number, and refuses it after a node' do
    s = session
    run(s) { track(:lead) { |c| c.synth(voices: 1) { |v| PLAIN_VOICE.(v, 800) } }; bg :lead, seq(MB::Sound::C3).n8.loop }
    run(s) { wire :"lead/lp4/cutoff", 0.5 * track.velocity, 1.oct }
    expect(run(s) { (0.5 * track.velocity).inspect }).to eq('0.5 * track.velocity')
    expect { run(s) { wire :"lead/lp4/cutoff", 3.hz.lfo * track.velocity, 1.oct } }.to raise_error(ArgumentError, /track\.velocity/)
  end

  # (each load added another; on a rack's knob the set was refused)
  it 'has a wire from `track` once, by its name, however often its set is loaded' do
    { env: ->(t) { t.env(0.1, 0.2, 0.3, 0.1) }, velocity: ->(t) { t.velocity * 0.5 }, smooth: ->(t) { t.velocity.smooth(0.1) } }.each do |name, source|
      rack = ->(s, track) {
        run(s) {
          d = arack(:dub) { |sig| sig.lp4(knob(:cut, 900.0, range: 200.0..8000.0, curve: :exp)) }
          track(track, seq(48).n8.loop) { |c| c.synth(voices: 1) { |v| d.(v.hz.saw) * v.amp_env } }
        }
      }
      s = session
      rack.(s, :keys)
      run(s) { bg :keys }
      play(s, 4800)
      run(s) { mute wire(:"dub/cut", source.(track), 1.oct) }
      play(s, 4800)
      text = MB::Sound::GraphIO.dump(s.arrangement)
      other = session
      rack.(other, :other)
      [s, s, other].each do |to|
        expect { MB::Sound::GraphIO.load(text, session: to) }.to output(/.*/m).to_stdout
        play(to, 96_000)
        expect(to.knobs[:"dub/cut"].cables.map { |c| [c.name, c.muted?] }).to eq([[name, true]])
      end
    end
  end

  it 'says where .oversample has nothing to clean up' do
    s = session
    lfo = 3.hz.lfo
    run(s) { knob :a, 0, range: -1..1; wire :a, lfo, 0.5 }
    expect { run(s) { bg :x, lfo.oversample(4) } }.to output(/:x: \.oversample\(4\) has nothing to clean up here: 3\.hz\.lfo is read elsewhere too/).to_stdout
    expect { run(s) { bg :y, (lfo * 2).softclip.oversample(4) } }.not_to output(/clean up/).to_stdout
  end

  it 'gives a bounce of a held sound a copy from its beginning, and leaves the sound where it is' do
    s = session
    lfo = 0.1.hz.lfo.ramp
    run(s) { knob :a, 0, range: -1..1; wire :a, lfo, 1; bg :a, knob(:a) * 1 }
    play(s, 48_000)
    expect((lfo * 1).sample(4800)[0]).to be_within(1e-6).of(0)
    expect(play(s, 48_000)[-1]).to be_within(1e-3).of(0.4)
  end

  it 'leaves `track` a name to give when it is off' do
    MB::Sound::Session::Container::Run.enabled = false
    expect { run(session) { track } }.to raise_error(ArgumentError, /takes a name/)
  end
end

# The containers trial with a voice's plan running what the voice holds
# (Session::Container::Fused): the same samples as from Ruby, wherever the one
# hands over to the other.
RSpec.describe('what a voice holds, run by its plan', :aggregate_failures) do
  run = MB::Sound::Session::Container::Run

  before do
    @was = [run.enabled, run.fused, MB::Sound::Plan.rebuilds]
    run.enabled = true
    @ways = []
    ways = @ways
    allow_any_instance_of(MB::Sound::Session::Container::Voice).to receive(:run).and_wrap_original { |m, *a|
      m.call(*a).tap { v = m.receiver; ways << v.by_plan? if v.held_nodes.any? }
    }
  end

  after do
    run.enabled, run.fused, MB::Sound::Plan.rebuilds = @was
    MB::Sound.rewind
  end

  plain = ->(v, _ = 0) { v.hz.saw.lp4(800) * v.amp_env(0.01, 0.1, 0.6, 0.1) * 0.3 }
  sleeps = ->(v, _ = 0) { (v.hz.saw.lp4(800) * v.amp_env(0.01, 0.05, 0.3, 0.05) * 0.3).proc { |x| x } }
  over = ->(v, _ = 0) { v.hz.saw.lp4(800).softclip.oversample(4) * v.amp_env(0.01, 0.1, 0.6, 0.1) * 0.3 }
  cut = :"a/lp4/cutoff"

  # What +steps+ (seconds to play, and lines to type) sound like, and the share
  # of the voices' pieces that the plan ran.
  def heard(voice, steps, fused:, size:, rebuilds: :next_span)
    MB::Sound::Session::Container::Run.fused = fused
    MB::Sound::Plan.rebuilds = rebuilds
    MB::Sound.rewind
    MB::Sound.seed(1)
    @ways.clear
    s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true)
    line = ->(l) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&l) } }
    line.(-> {
      track(:a, events([0r, 1/8r, 48, 0.9], [1/8r, 1/16r, 55, 0.5], [1/4r, 1/2r, 51, 0.7], [5/8r, 1/16r, 60, 0.3], length: 1r).loop) { |c| c.synth(voices: 3, seed: 3, &voice) }
      bg :a
    })
    out = []
    steps.each { |x|
      next line.(x) if x.is_a?(Proc)
      n = (x * 48_000).round
      while n > 0
        out.concat(s.process_buffer([size, n].min).map { |c| Numo::SFloat.cast(c) })
        n -= size
      end
    }
    [Numo::SFloat.zeros(0).concatenate(*out), @ways.empty? ? 0 : @ways.count(true).fdiv(@ways.length)]
  ensure
    s&.close
  end

  lfo = -> { wire cut, track.hz.lfo, 1.oct }
  {
    'its velocity' => [plain, [0.2, -> { wire cut, :velocity, 1.oct }, 1], 0.95],
    'an LFO at its note' => [plain, [0.2, lfo, 1], 0.95],
    'an LFO in a voice that sleeps' => [sleeps, [0.2, lfo, 2], 0.9],
    'a cable for a later bar, its undo, and redo' => [plain, [0.2, -> { wire cut, track.hz.lfo, 1.oct, on: 1/2r }, 1.5, -> { undo }, 0.3, -> { redo! }, 0.5], 0.4],
    'an undo in the block after' => [plain, [0.2, lfo, 0.001, -> { undo }, 0.001, -> { redo! }, 0.7], 0.9],
    'the track run again' => [plain, [0.2, lfo, 0.6, -> { track(:a) { |c| c.synth(voices: 3, seed: 3) { |v| v.hz.square.lp4(700) * v.amp_env(0.01, 0.1, 0.6, 0.1) * 0.2 } } }, 1], 0.9],
    'a cable muted and unmuted' => [plain, [0.2, lfo, 0.3, -> { mute :"#{cut}/lfo" }, 0.3, -> { unmute :"#{cut}/lfo" }, 0.3], 0.9],
    'a tempo LFO and a seek' => [plain, [0.2, -> { wire cut, track.lfo(1/4r), 1.oct }, 0.5, -> { seek 7.3r }, 0.7], 0.9],
    'a source that ends' => [plain, [0.2, -> { wire cut, track.hz.lfo.until(0.4), 1.oct }, 1], 0.1],
    'velocity times an LFO of the Session' => [plain, [0.2, -> { l = 1.7.hz.lfo; wire cut, track.velocity * l, 1.oct; bg :b, 110.hz.sine * l * 0.1 }, 1], 0.9],
    'a filter in .oversample, always from Ruby' => [over, [0.2, lfo, 0.7], 0],
  }.each do |name, (voice, steps, share)|
    it "plays as from Ruby: #{name}" do
      [128, 333].each do |size|
        a, = heard(voice, steps, fused: false, size: size)
        b, by_plan = heard(voice, steps, fused: true, size: size)
        expect((a - b).abs.max).to eq(0)
        share == 0 ? expect(by_plan).to(eq(0)) : expect(by_plan).to(be > share)
        expect(a.abs.max).to be > 0.05
      end
    end
  end

  it 'takes no program made for a list that is another by then' do
    # (made on the plan worker, as in real time: the undo lands meanwhile)
    steps = [0.2, lfo, 0.002, -> { undo }, 0.004, -> { redo! }, 0.8]
    a, = heard(plain, steps, fused: false, size: 48)
    jobs = []
    made_at = landed_at = nil # (blocks after it was asked for)
    allow_any_instance_of(MB::Sound::Plan::Deferral).to receive(:submit).and_wrap_original { |m, job|
      job.is_a?(MB::Sound::Session::Container::Fused::Job) ? jobs << [m.receiver, job, 0] : m.call(job)
    }
    allow_any_instance_of(MB::Sound::Plan::Deferral).to receive(:apply).and_wrap_original { |m, *x|
      jobs.each { |j| j[2] += 1; j[1].run if j[2] == made_at }
      jobs.reject! { |_, job, n| n == landed_at && (job.installation.adopt(job); true) }
      m.call(*x)
    }
    [[1, 1], [1, 2], [2, 3], [1, 3], [1, 4], [2, 6], [1, 7], [3, 8]].each do |made, landed|
      made_at, landed_at = made, landed
      b, by_plan = heard(plain, steps, fused: true, size: 48)
      expect((a - b).abs.max).to eq(0), "made #{made} blocks later, landed #{landed}"
      expect(by_plan).to be > 0.5
    end
  end
end

# Sets of the trunk before live knobs M5 sound the same, and say only what is
# news (Linux loaded 200 of them, 2026-12-24).
RSpec.describe('sets from before live knobs M5', :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2).tap { |s| sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # (a track's kit has a voice for every drum, for its keys: the hats' shared
  # oscillators ran on between a lone hat's hits, so each came at another phase)
  it "plays a lone hat of an 808 the same with a track's keys as without" do
    {
      "a grid" => -> { track :k, grid(hat: 'x.x.x.x.').loop, MB::Sound::L.kit.tr808 },
      "a grid with both hats" => -> { track :k, grid(hat: 'x.x.x.x.', open_hat: '.x').loop, MB::Sound::L.kit.tr808 },
      "a clip" => -> { track :k, seq(MB::Sound::Fs2).n8.loop, MB::Sound::L.inst.jungle_perc },
    }.each do |what, code|
      keyless, keys = [false, true].map do |one|
        s = session
        s.arrangement.one_synth = one
        run(s, &code)
        run(s) { bg :k, on: :now }
        SpecBuffers.join(45.times.map { s.process_buffer[0].dup })
      end
      expect(keys.abs.max).to be > 0.01
      expect(keys).to eq(keyless), what
    end
  end

  # (an 808's envelopes are inside its builder now; they had a sustain of 0,
  # which every set of one said)
  it "says nothing of a number inside a builder that plays anyway, and once that a turned one is gone" do
    load = lambda do |line|
      s = session
      text = <<~RUBY
        graph 37, kind: :set
        #{line}
        bass = seq(C2, E2).n8.loop
        track :lead, bass, L.inst.clean_808.with("env[1]": { sustain: 0.0 }, env: { sustain: 0.0 })
        playing :lead
      RUBY
      run(s) { MB::Sound::GraphIO.load(text, session: s) }
      4.times { s.process_buffer }
      s.container?(:lead).mismatches.select { |m| m.path.end_with?('sustain') }.map(&:reason)
    end
    knob = ->(at) { %(knob :"lead/env/sustain", (0.0..1.0).at(#{at}), written: 0.0) }
    expect(load.(knob.(0.0))).to eq([])
    expect(load.(knob.(0.5))).to match([/\Athe set's 0\.5 .*not applied/])
  end
end

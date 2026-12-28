# What sets of 2026-12-24 brought up (Linux loaded 200 of them) and still holds.
RSpec.describe('sounds and names in a set', :aggregate_failures) do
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

  it 'stops at a name in `with` that the sound does not have, in a set or typed' do
    ['envv: { sustain: 0.3 }', 'env: { sustian: 0.3 }', 'env: { sustain: 0.3 }'].each do |with|
      said = /with\(\.\.\.\) .*#{with[/envv|sustian|sustain/]}/
      s = session
      text = "graph #{MB::Sound::GraphIO::FORMAT}, kind: :set\n\nbass = seq(C2, E2, key: :c).n8.loop\ntrack :lead, bass, L.inst.clean_808.with(#{with})\n"
      expect { run(s) { MB::Sound::GraphIO.load(text, session: s) } }.to raise_error(MB::Sound::GraphIO::LoadError, said), with
      typed = "track :lead, seq(C2).n8.loop, L.inst.clean_808.with(#{with})"
      expect { run(s) { MB::Sound.module_eval(typed) } }.to raise_error(ArgumentError, said), with
    end
  end
end

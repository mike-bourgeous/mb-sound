# A kit with an inner number turned (`turn :"x/snare/env/decay", 0.2`) is
# saved as `L.kit.tr808.with(snare: { env: { decay: 0.2 } })`.  Loaded, those
# hashes are the entry's own and frozen: the next save wrote into them and
# raised FrozenError, so the set never saved again.
RSpec.describe('saving a kit\'s inner numbers again after a load', :aggregate_failures) do
  before { @sessions = [] }
  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    @sessions << s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    s
  end

  def line(s, blocks = 2, &block)
    MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
    blocks.times { s.process_buffer }
  end

  # (without the time it was saved, in seconds)
  def dump(s)
    MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'kit') }.sub(/ saved: "[^"]*",/, '')
  end

  %i[tr808 tr909].each do |kit|
    it "saves #{kit} after each load, with the numbers turned before and since" do
      s = session
      line(s) { track :x, MB::Sound.grid(16, kick: 'x...', snare: '..x').loop, MB::Sound::L.kit.public_send(kit); bg :x }
      # (a number at least two names inside a drum: snare/env/decay)
      inner = s.knobs.keys.grep(%r{\Ax/(snare|kick)/[^/]+/[^/]+\z}).reject { |n| s.knobs[n].steps? }.first(2) # (no switches)
      expect(inner.length).to eq(2)
      part = ->(k, f) { r = s.knobs[k].range; r.begin + (r.end - r.begin) * f }
      a = part.(inner[0], 0.25)
      b = part.(inner[1], 0.5)

      line(s, 130) { turn inner[0], a, smooth: 0 }
      text = dump(s)
      expect(text).to match(/L\.kit\.#{kit}\.with\(\w+: \{/)

      again = session
      line(again) { MB::Sound::GraphIO.load(text, session: MB::Sound::Session.current); bg :x }
      expect(again.knob_named(inner[0]).latest_value).to be_within(1e-6 * a.abs).of(a)
      expect(dump(again)).to eq(text)

      line(again, 130) { turn inner[1], b, smooth: 0 }
      both = dump(again)
      third = session
      line(third) { MB::Sound::GraphIO.load(both, session: MB::Sound::Session.current); bg :x }
      expect(third.knob_named(inner[0]).latest_value).to be_within(1e-6 * a.abs).of(a)
      expect(third.knob_named(inner[1]).latest_value).to be_within(1e-6 * b.abs).of(b)
      expect(dump(third)).to eq(both)
    end
  end
end

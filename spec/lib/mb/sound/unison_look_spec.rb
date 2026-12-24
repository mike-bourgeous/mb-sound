# A unison given without a block waits for its wave (`pitch.unison(3).saw`:
# Unison::Pending).  Looking at a track prints it, and that must build nothing:
# a second unison nobody played left the pitch's branches unread, and the
# track stopped a second after `design :x` or `ruby :x`.
RSpec.describe('looking at a unison that waits for its wave') do
  after do
    @session&.close
    MB::Sound.rewind
  end

  def session
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 4000, raise_errors: true)
  end

  {
    'the inspector' => ->(s) { MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :x }) },
    'ruby :x' => ->(s) { MB::Sound::GraphIO::SetWriter.new(s.arrangement).piece(:x) },
  }.each do |what, look|
    it "keeps the track playing after #{what}" do
      s = session
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:x, MB::Sound.seq(MB::Sound::C3).n4.loop) { |c|
          c.synth(voices: 4) { |v|
            h = v.hz
            u = h.transpose(12).unison(3, detune: 0.12, detune_mode: :interp)
            (u.saw.lp4(800) + h.sine) * v.amp_env
          }
        }
        MB::Sound.bg(:x)
        s.process_buffer
        look.call(s)
        # (a branch nothing reads overflows after a second)
        expect { 16.times { s.process_buffer } }.not_to raise_error
      end
      expect(s.players).to include(:x)
    end
  end

  it 'counts its channels without building' do
    u = 110.hz.unison(3)
    expect(MB::Sound::Unison).not_to receive(:build)
    expect(u.channel_count).to eq(1)
  end
end

# A player that stops with an internal error (sf2-friction-1, from the
# maintainer's take of 2026-12-06 and swap-envelope-1's measurements): the
# line says how to play it again, and `resume :x` says why it can't,
# instead of returning nil without a word.
RSpec.describe(MB::Sound::Session, :aggregate_failures) do
  # A node raising on its +at+th buffer.
  let(:boom_class) {
    Class.new {
      include MB::Sound::GraphNode

      def initialize(at)
        @n = 0
        @at = at
      end

      def sources = {}
      def sample_rate = 48000

      def sample(count)
        @n += 1
        raise ArgumentError, 'boom on purpose' if @n == @at
        Numo::SFloat.new(count).fill(0.1)
      end
    }
  }

  let(:session) { described_class.new(realtime: false, channels: 1, master_gain: 1, raise_errors: false) }

  after do
    session.close
    MB::Sound.rewind
  end

  it 'says how to bring back a track whose player stopped with an error, and resume says it can\'t, naming bg' do
    boom = boom_class
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.track(:x) { |c| (c.tone.sine * c.amp_env) + boom.new(6) }
      MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::A4).n4.loop)
      expect { 10.times { session.process_buffer(800) } }.to output(
        /\APlayer :x \(x: seq\) stopped with an error: ArgumentError: boom on purpose \(bg :x plays it again from its next launch point, as a scene playing it does; it can't resume\)\n\t/
      ).to_stderr
      expect(session.players).to be_empty
      expect(session.failed_player(:x)).to eq('ArgumentError: boom on purpose')

      expect { MB::Sound.resume(:x) }.to raise_error(ArgumentError,
                                                     /\A:x stopped with an error \(ArgumentError: boom on purpose\), so there is nothing to resume \(bg :x plays it again/)
      # (live: one line, no second "No background player to resume")
      allow(MB::Sound).to receive(:live?).and_return(true)
      expect { expect(MB::Sound.resume(:x)).to be_nil }.to output(/\A[^\n]*:x stopped with an error[^\n]*\n\z/).to_stderr
    end
  end

  it 'plays the track again with bg, forgetting the error' do
    boom = boom_class
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.track(:x) { |c| (c.tone.sine * c.amp_env) + boom.new(6) }
      MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::A4).n4.loop)
      expect { 10.times { session.process_buffer(800) } }.to output(/stopped with an error/).to_stderr
      MB::Sound.track(:x) { |c| c.tone.sine * c.amp_env }
      MB::Sound.bg(:x)
      120.times { session.process_buffer(800) }
      expect(session.players.keys).to eq([:x])
      expect(session.failed_player(:x)).to be_nil
    end
  end

  it 'says a graph player stopped with an error starts anew from its graph' do
    session.add(boom_class.new(3), name: :g, description: 'boom')
    expect { 5.times { session.process_buffer(800) } }.to output(/Player :g \(boom\) stopped with an error: ArgumentError: boom on purpose \(bg :g, graph starts it anew; it can't resume\)/).to_stderr
    expect { session.resume(:g) }.to raise_error(ArgumentError, /:g stopped with an error .*nothing to resume \(bg :g, graph starts it anew\)/)
  end
end

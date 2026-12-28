# frozen_string_literal: true

# `envelope` was a longer name for `env`; on a sound it is the follower now
# (GraphNode::DynamicsMethods#envelope), and everywhere else it says so.
RSpec.describe('The name envelope', :aggregate_failures) do
  it 'follows the level of a sound' do
    expect(220.hz.sine.envelope(release: 0.2).original_source).to be_a(MB::Sound::GraphNode::Dynamics::EnvelopeFollower)
  end

  it 'names env where it was env' do
    expect { MB::Sound.envelope(0.01, 0.3, 0.6, 0.5) }.to raise_error(ArgumentError, /with times is env \(env\(0\.01.*\.envelope follows a sound's level/)
    clip = MB::Sound.seq(MB::Sound::C3).n8.loop
    expect { clip.envelope(0.01, 0.3) }.to raise_error(ArgumentError, /is clip\.env/)
    expect { clip.notes.envelope(curve: :snappy) }.to raise_error(ArgumentError, /is v\.env/)
  end

  it 'names env on the clip and the voice a track hands to its patch' do
    said = []
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.track(:x) { |c|
        begin
          c.envelope(0.01)
        rescue ArgumentError => e
          said << e.message
        end
        c.synth(voices: 1) { |v|
          begin
            v.envelope(0.01)
          rescue ArgumentError => e
            said << e.message
          end
          v.hz.sine * v.env(0.01, 0.1, 0.5, 0.1)
        }
      }
      MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3).n8.loop)
    }
    expect(said.uniq).to include(/is clip\.env /, /is v\.env /)
  ensure
    s&.close
  end
end

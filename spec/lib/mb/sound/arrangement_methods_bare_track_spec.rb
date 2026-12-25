# ux-friction-5: the maintainer's bare `track :piano` on a track he had
# defined raised "track(:piano) alone would define it again"; he wanted to
# see the track.  It gives the track, which prints as `ruby :piano` does.
RSpec.describe(MB::Sound::ArrangementMethods, :aggregate_failures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false, channels: 1) }

  after { session.close }

  def console(line)
    MB::Sound::Session.with_context(session: session) { MB::Sound::Take.console_binding.eval(line) }
  end

  it 'gives a defined track for a bare track :name, printed like ruby :name, defining nothing' do
    console('track :pad, L.inst.fm_ep')
    expect(console('track :pad')).to equal(session.arrangement.tracks[:pad])
    expect(PP.pp(console('track :pad'), +'')).to eq("track :pad, :fm_ep\n")
    expect { console('ruby :pad') }.to output("track :pad, :fm_ep\n").to_stdout
    expect(session.arrangement.tracks[:pad].patch).not_to be_nil
  end

  it 'still explains a bare track :name for a track that does not exist' do
    expect { console('track :nope') }.to raise_error(ArgumentError, /Give track :nope a patch block, an instrument, or a graph/)
  end
end

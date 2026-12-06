# The watch that follows JACK outputs' connections (reconnect-3,
# Reconnector's thread with DeviceOutput::JackRoutes), in this process on
# a JACK dummy server.  Under load a new watch thread first ran after a
# rewiring by hand had been announced, counted the announcements from
# there, and waited WATCH_WAIT (30 s) without looking, so the output stayed
# classed as connected by its rule (and would have been connected to the
# speakers again after a server restart).
RSpec.describe(MB::Sound::Reconnector, 'watching JACK outputs', :aggregate_failures) do
  before(:context) { @jack_error = JackDummy.start }
  after(:context) { JackDummy.stop }

  before(:each) do
    skip @jack_error if @jack_error
    @opened = []
  end

  after(:each) do
    @opened.each(&:close)
    MB::Sound::Reconnector.reset!
    MB::Sound::Jack.close
  end

  let(:fa) { MB::Sound::FastAudio }

  def output
    MB::Sound::DeviceOutput.new(channels: 2, backends: [:jack], adaptive: false).tap { |o| @opened << o }
  end

  def input
    MB::Sound::DeviceInput.new(channels: 2, backends: [:jack]).tap { |i| @opened << i }
  end

  # Waits until the server's announcements stop for 0.2 s.
  def settled
    wait_until!('the announcements done') { (n = fa.jack_graph_changes) == fa.jack_wait_graph(n, 0.2) && n }
  end

  it 'looks when it starts, so a rewiring announced before it ran is seen' do
    out = output
    inp = input
    skip 'the dummy server has no playback ports' if out.jack_links.empty?
    expect(out.route_state).to eq(:rule)

    # (the watch not running yet, as a thread that hasn't been scheduled)
    MB::Sound::Reconnector.close
    expect(fa.jack_connect(out.jack_ports[0], inp.jack_ports[0])).to eq(true) # (by hand: our own input, as a recorder)
    settled

    MB::Sound::Reconnector.track(out) # (starts the watch)
    wait_until!('the rewiring seen') { out.route_state == :user }
  end

  it 'decides a connection removed while its port stays by its own timer, with nothing announced after it' do
    out = output
    skip 'the dummy server has no playback ports' if out.jack_links.empty?
    settled
    ours, other = out.jack_links.first
    expect(fa.jack_disconnect(ours, other)).to eq(true)
    t = MB::U.clock_now
    # (no announcement comes after the disconnection: the watch looks again
    # when REWIRE_DOUBT ends)
    wait_until!('the removal counted as a rewiring') { out.route_state == :user }
    expect(MB::U.clock_now - t).to be >= MB::Sound::DeviceOutput::JackRoutes::REWIRE_DOUBT
  end
end

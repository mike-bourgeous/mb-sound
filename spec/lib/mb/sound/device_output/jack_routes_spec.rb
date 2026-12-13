# Where a JACK output's playback ports are connected (reconnect-3): the
# states of DeviceOutput::JackRoutes over the shapes a sound card's ports
# take when they go away and come back (late, under other names, never,
# rewired by hand, through a server restart), on a fake JACK graph, plus a
# seeded random walk over those shapes with invariants.  The same shapes
# against a real PipeWire daemon are in reconnect_ports_spec.rb.
RSpec.describe(MB::Sound::DeviceOutput::JackRoutes, :aggregate_failures) do
  # A JACK graph: playback ports (physical or not) and connections.
  class FakeJackGraph
    attr_reader :ports, :links

    def initialize
      @ports = {} # name => physical
      @links = []
    end

    def add_card(name, positions = %w[FL FR], physical: true)
      positions.each { |p| @ports["#{name}:playback_#{p}"] = physical }
    end

    def remove_card(name)
      @ports.reject! { |n, _| n.start_with?("#{name}:") }
      @links.reject! { |_, o| o.start_with?("#{name}:") }
    end

    def connect(ours, other)
      return false unless @ports.key?(other)
      @links << [ours, other] unless @links.include?([ours, other])
      true
    end

    def disconnect(ours, other)
      !@links.delete([ours, other]).nil?
    end

    def connections(port)
      @links.select { |o, _| o == port }.map(&:last)
    end

    def targets(device)
      return [] if device.to_s == 'none'
      if device.nil? || device.to_s == 'default'
        @ports.select { |_, phys| phys }.keys
      else
        @ports.keys.select { |n| n.downcase.include?(device.to_s.downcase) }
      end
    end
  end

  # The parts of a DeviceOutput that JackRoutes reads.
  class FakeRoutedOutput
    include MB::Sound::DeviceOutput::JackRoutes

    attr_accessor :now, :lost

    def initialize(device)
      @jack = true
      @jack_names = %w[out_1 out_2]
      @open_settings = { device: device }
      @fallback = false
      @now = 0.0
      @lost = false
      init_routes
      open_routes(device)
    end

    def jack_ports = @jack_names.map { |n| "sound:#{n}" }
    def closed? = false
    def reconnect_needed? = @lost
    def fallback? = @fallback

    def named_device
      d = @open_settings[:device]
      d.nil? || d.to_s == 'default' ? nil : d
    end

    def clock = @now
  end

  before(:each) do
    @graph = FakeJackGraph.new
    g = @graph
    allow(MB::Sound::Jack).to receive(:client_name).and_return('sound')
    allow(MB::Sound::Jack).to receive(:targets) { |device, **| g.targets(device) }
    allow(MB::Sound::Jack).to receive(:port?) { |name| g.ports.key?(name) }
    allow(MB::Sound::FastAudio).to receive(:jack_connect) { |a, b| g.connect(a, b) }
    allow(MB::Sound::FastAudio).to receive(:jack_disconnect) { |a, b| g.disconnect(a, b) }
    allow(MB::Sound::FastAudio).to receive(:jack_connections) { |p| g.connections(p) }
    MB::Sound::Jack.instance_variable_get(:@own_unlinks).clear # (Jack.disconnect's memory is the process's)
  end

  GRACE = MB::Sound::DeviceOutput::JackRoutes::ROUTE_GRACE

  def targets_of(out)
    out.jack_links.map(&:last)
  end

  # A look of the watch that the server's loss cuts short: the first +reads+
  # reads of a port's connections answer, then the client is lost (its
  # shutdown callback ran on JACK's thread) and the rest read nothing, as
  # FastAudio.jack_connections does for a lost client (and the port list:
  # Jack.port?, Jack.targets).  Returns the note.
  def look_cut_short(out, reads)
    g = @graph
    n = 0
    allow(MB::Sound::FastAudio).to receive(:jack_connections) { |p|
      n += 1
      out.lost = true if n > reads
      out.lost ? [] : g.connections(p)
    }
    allow(MB::Sound::Jack).to receive(:port?) { |name| !out.lost && g.ports.key?(name) }
    allow(MB::Sound::Jack).to receive(:targets) { |device, **| out.lost ? [] : g.targets(device) }
    out.check_routes(out.now)
  ensure
    allow(MB::Sound::FastAudio).to receive(:jack_connections) { |p| g.connections(p) }
    allow(MB::Sound::Jack).to receive(:port?) { |name| g.ports.key?(name) }
    allow(MB::Sound::Jack).to receive(:targets) { |device, **| g.targets(device) }
  end

  # The server goes away and comes back (Reconnector's attempt): the
  # client's memory of the connections, the outage, the reopen.
  def restart(out, remembered = @graph.links.map { |o, other| [o.delete_prefix('sound:'), other, true] })
    out.lost = true
    lost = out.links_lost(remembered)
    @graph.links.clear
    out.lost = false
    out.routes_reopened
    lost
  end

  it 'has a transition for every event in every state' do
    t = MB::Sound::DeviceOutput::JackRoutes::ROUTE_TRANSITIONS
    states = t.keys.map(&:first).uniq
    expect(states).to contain_exactly(:rule, :waiting, :user, :none)
    states.product(%i[linked gone rewired]).each { |k| expect(t).to include(k), k.inspect }
    expect(t.values.uniq - states).to eq([])
  end

  it 'connects a new output to the physical playback ports, and waits when there are none' do
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new(nil)
    expect(out.route_state).to eq(:rule)
    expect(targets_of(out)).to eq(['Card A:playback_FL', 'Card A:playback_FR'])

    @graph.remove_card('Card A')
    lone = FakeRoutedOutput.new(nil)
    expect(lone.route_state).to eq(:waiting)
    expect(lone.check_routes).to eq(nil)

    # (a card plugged in later: at once, since it played into nothing before)
    @graph.add_card('Card B')
    expect(lone.check_routes).to eq(connected: ['Card B:playback_FL', 'Card B:playback_FR'], moved: false)
    expect(lone.route_state).to eq(:rule)
  end

  it 'never connects an output opened with device none' do
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new('none')
    expect(out.route_state).to eq(:none)
    expect(out.check_routes).to eq(nil)
    expect(out.connect_by_rule(fallback: true)).to eq([])
    expect(@graph.links).to eq([])
  end

  it 'reconnects to the same ports at once when a card comes back' do
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new(nil)
    @graph.remove_card('Card A')
    out.now = 10
    expect(out.check_routes(out.now)).to eq(gone: ['Card A:playback_FL', 'Card A:playback_FR'])
    expect(out.route_state).to eq(:waiting)
    expect(out.check_routes(out.now)).to eq(nil)

    @graph.add_card('Card A')
    expect(out.check_routes(out.now + 0.1)).to eq(connected: ['Card A:playback_FL', 'Card A:playback_FR'], moved: false)
    expect(out.route_state).to eq(:rule)
  end

  it 'connects by its rule to other ports after the grace when the old ones do not come back' do
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new(nil)
    @graph.remove_card('Card A')
    out.check_routes(0.0)
    @graph.add_card('Card A', %w[AUX0 AUX1]) # (another profile: other port names)
    expect(out.check_routes(GRACE / 2)).to eq(nil)
    expect(out.route_grace_left(GRACE / 2)).to be_within(1e-9).of(GRACE / 2)
    expect(out.check_routes(GRACE)).to eq(connected: ['Card A:playback_AUX0', 'Card A:playback_AUX1'], moved: true)
    expect(out.route_state).to eq(:rule)
  end

  it 'leaves connections someone else changed alone, and connects them by its rule only when asked' do
    @graph.add_card('Card A')
    @graph.add_card('Recorder', physical: false)
    out = FakeRoutedOutput.new(nil)
    @graph.disconnect('sound:out_1', 'Card A:playback_FL')
    @graph.disconnect('sound:out_2', 'Card A:playback_FR')
    @graph.connect('sound:out_1', 'Recorder:playback_FL')
    expect(out.check_routes(1.0)).to eq(nil)
    expect(out.route_state).to eq(:user)

    @graph.remove_card('Recorder')
    expect(out.check_routes(100.0)).to eq(nil)
    expect(@graph.links).to eq([]) # (quiet: not moved to the speakers by itself)
    expect(out.connect_by_rule(fallback: true)).to eq(['Card A:playback_FL', 'Card A:playback_FR'])
    expect(out.route_state).to eq(:rule)
  end

  it 'counts a removed connection whose port is still there as a rewiring' do
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new(nil)
    @graph.disconnect('sound:out_2', 'Card A:playback_FR')
    expect(out.check_routes(1.0)).to eq(nil)
    expect(out.route_state).to eq(:rule) # (its port may be about to go: a card's node announces its links removed first)
    doubt = MB::Sound::DeviceOutput::JackRoutes::REWIRE_DOUBT
    expect(out.route_grace_left(1.0)).to be > doubt - 0.01
    expect(out.check_routes(1.0 + doubt)).to eq(nil)
    expect(out.route_state).to eq(:user)

    # (and the port going within the doubt is a card going away)
    @graph.links.clear # (the fake outputs share port names)
    @graph.add_card('Card B')
    other = FakeRoutedOutput.new('Card B')
    @graph.links.clear
    expect(other.check_routes(2.0)).to eq(nil)
    @graph.remove_card('Card B')
    expect(other.check_routes(2.1)).to eq(gone: ['Card B:playback_FL', 'Card B:playback_FR'])
  end

  it 'waits for its ports through a server restart, then reconnects by name or by rule' do
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new(nil)
    remembered = @graph.links.map { |o, other| [o.delete_prefix('sound:'), other, true] }
    out.lost = true
    out.links_lost(remembered)
    @graph.remove_card('Card A') # (the new server has no card yet)
    out.lost = false
    out.now = 50
    out.routes_reopened
    expect(out.waiting_for_ports?).to eq(true)
    expect(out.lost_targets).to eq(['Card A:playback_FL', 'Card A:playback_FR'])
    expect(out.check_routes(50.5)).to eq(nil)

    @graph.add_card('Card A 2')
    expect(out.check_routes(50.5)).to eq(nil) # (the grace: the old card may still come)
    expect(out.check_routes(50 + GRACE)).to eq(connected: ['Card A 2:playback_FL', 'Card A 2:playback_FR'], moved: true)
    expect(out.waiting_for_ports?).to eq(false)
  end

  it 'counts connections removed just before the server went away as lost with it' do
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new(nil)
    # (the session manager stops first: the card goes, its links with it,
    # and the client's memory of them; then the server goes)
    @graph.remove_card('Card A')
    out.now = 10.0
    expect(out.check_routes(out.now)).to eq(gone: ['Card A:playback_FL', 'Card A:playback_FR'])
    out.now = 10.5
    expect(out.links_lost([])).to eq([['out_1', 'Card A:playback_FL', true], ['out_2', 'Card A:playback_FR', true]])
    expect(out.waiting_for_ports?).to eq(true)

    # (a card unplugged long before the server went away is not waited for)
    @graph.add_card('Card A')
    late = FakeRoutedOutput.new(nil)
    @graph.remove_card('Card A')
    late.check_routes(0.0)
    late.now = MB::Sound::DeviceOutput::JackRoutes::TEARDOWN_WINDOW + 1
    expect(late.links_lost([])).to eq([])
    expect(late.waiting_for_ports?).to eq(false)

    # (and one whose links went before the watch looked counts its rule's)
    @graph.add_card('Card B')
    quick = FakeRoutedOutput.new('Card B')
    @graph.remove_card('Card B')
    expect(quick.links_lost([])).to eq([['out_1', 'Card B:playback_FL', true], ['out_2', 'Card B:playback_FR', true]])
  end

  # reconnect-notice-order-1: the server went away in the middle of a look
  # (between its check of the client and its reads), and the reads of the
  # lost client, empty, counted as the card's ports gone: "Audio out: the
  # ports it played into went away" came before "PipeWire went away"
  # (reconnect_ports_spec, once in a suite run), or, cut after one port,
  # the rule forgot the other port's connection.
  it 'changes nothing on a look that the server going away cuts short' do
    [0, 1].each do |reads|
      @graph.ports.clear
      @graph.links.clear
      @graph.add_card('Card A')
      out = FakeRoutedOutput.new(nil)
      out.now = 1.0
      expect(look_cut_short(out, reads)).to eq(nil), "#{reads} reads"
      expect(out.route_state).to eq(:rule)

      # (and the server's memory forgot them as it went: the rule's
      # connections are still what the output waits for)
      expect(restart(out, [])).to eq([['out_1', 'Card A:playback_FL', true], ['out_2', 'Card A:playback_FR', true]]), "#{reads} reads"
      expect(out.waiting_for_ports?).to eq(true)
      expect(out.check_routes(1.5)).to eq(connected: ['Card A:playback_FL', 'Card A:playback_FR'], moved: false)
    end
  end

  # fixes-25: a connection this process removed (Jack.disconnect) counted
  # as lost with the server when the server went away within
  # TEARDOWN_WINDOW after it, and was connected again.
  it 'never connects again what this process disconnected, even when the server goes right after' do
    # (the server goes before the watch looked)
    @graph.add_card('Card A')
    out = FakeRoutedOutput.new(nil)
    out.now = 1.0
    MB::Sound::Jack.disconnect('sound:out_1', 'Card A:playback_FL')
    MB::Sound::Jack.disconnect('sound:out_2', 'Card A:playback_FR')
    expect(out.links_lost([])).to eq([])
    expect(out.route_state).to eq(:user)
    expect(out.waiting_for_ports?).to eq(false)
    expect(out.check_routes(1.0 + GRACE * 2)).to eq(nil)
    expect(targets_of(out)).to eq([])

    # (the watch looked first: seen links within the window)
    @graph.ports.clear
    @graph.add_card('Card B')
    other = FakeRoutedOutput.new('Card B')
    MB::Sound::Jack.disconnect('sound:out_1', 'Card B:playback_FL')
    MB::Sound::Jack.disconnect('sound:out_2', 'Card B:playback_FR')
    expect(other.check_routes(0.1)).to eq(nil)
    expect(other.route_state).to eq(:user)
    @graph.remove_card('Card B')
    other.now = 0.2
    expect(other.links_lost([])).to eq([])
    expect(other.waiting_for_ports?).to eq(false)

    # (connected again by hand, it counts again)
    @graph.add_card('Card B')
    @graph.connect('sound:out_1', 'Card B:playback_FL')
    other.check_routes(0.3)
    expect(other.links_lost([['out_1', 'Card B:playback_FL', true]])).to eq([['out_1', 'Card B:playback_FL', true]])
  end

  it 'waits for a named device, and falls back to the physical ports only when asked' do
    @graph.add_card('Card A')
    @graph.add_card('Card B')
    out = FakeRoutedOutput.new('Card B')
    expect(targets_of(out)).to eq(['Card B:playback_FL', 'Card B:playback_FR'])
    @graph.remove_card('Card B')
    expect(out.check_routes(0.0)).to eq(gone: ['Card B:playback_FL', 'Card B:playback_FR'])
    expect(out.check_routes(100.0)).to eq(nil) # (its rule is its name: Card A doesn't match)

    expect(out.connect_by_rule(fallback: true)).to eq(['Card A:playback_FL', 'Card A:playback_FR'])
    expect(out.fallback?).to eq(true)

    @graph.add_card('Card B')
    expect(out.check_routes(200.0)).to eq(nil) # (nothing moves back by itself)
    expect(out.switch_to_named).to eq(['Card B:playback_FL', 'Card B:playback_FR'])
    expect(targets_of(out)).to eq(['Card B:playback_FL', 'Card B:playback_FR'])
    expect(out.fallback?).to eq(false)
  end

  # The outage shapes as a seeded random walk: cards go away and come back
  # (under the same or other names), someone rewires, the server restarts,
  # time passes.  Invariants after every look: an output connected by its
  # rule is connected to something; one that someone rewired is never
  # connected by the watch; a waiting output with its rule's ports there
  # and its grace over is connected after a look; a note names exactly the
  # ports connected.
  it 'keeps its invariants over random outage shapes' do
    events = %i[remove_a add_a add_a_renamed remove_renamed rewire user_link own_unlink restart lost_mid_look time]
    seen = Hash.new(0)
    40.times do |seed|
      rng = Random.new(seed)
      @graph.ports.clear
      @graph.links.clear
      @graph.add_card('Card A') if rng.rand < 0.8
      out = FakeRoutedOutput.new(nil)
      log = []
      unlinked = [] # (removed by this process: never connected again, fixes-25)
      30.times do
        e = events[rng.rand(events.length)]
        log << e
        user_before = out.route_state == :user
        case e
        when :remove_a then @graph.remove_card('Card A')
        when :add_a then @graph.add_card('Card A')
        when :add_a_renamed then @graph.add_card('Card A', %w[AUX0 AUX1])
        when :remove_renamed then @graph.ports.reject! { |n, _| n.include?('AUX') } && @graph.links.reject! { |_, o| o.include?('AUX') }
        when :rewire
          @graph.links.dup.each { |o, other| @graph.disconnect(o, other) }
          @graph.add_card('Rec', physical: false)
          @graph.connect('sound:out_1', 'Rec:playback_FL')
        when :user_link
          @graph.add_card('Rec', physical: false)
          @graph.connect('sound:out_2', 'Rec:playback_FR')
        when :own_unlink
          if (pair = @graph.links.sample(random: rng))
            MB::Sound::Jack.disconnect(*pair)
            unlinked << pair
          end
        when :restart
          restart(out)
        when :lost_mid_look
          # (the server goes in the middle of a look: the look changes
          # nothing, then the restart; reconnect-notice-order-1)
          state = out.route_state
          remembered = @graph.links.map { |o, other| [o.delete_prefix('sound:'), other, true] }
          expect(look_cut_short(out, rng.rand(3))).to eq(nil), "seed #{seed}: #{log.inspect} (a look cut short said something)"
          expect(out.route_state).to eq(state), "seed #{seed}: #{log.inspect} (a look cut short moved the state)"
          restart(out, remembered)
        when :time then out.now += rng.rand * 2 * GRACE
        end
        links_mid = @graph.links.dup
        unlinked -= links_mid # (connected again by hand: it counts again)
        note = out.check_routes(out.now)
        where = "seed #{seed}: #{log.inspect}"
        seen[out.route_state] += 1
        seen[:moved] += 1 if note&.dig(:moved)
        seen[:gone] += 1 if note&.key?(:gone)

        if note&.key?(:connected)
          expect(note[:connected].sort).to eq((@graph.links - links_mid).map(&:last).sort), where
        end
        expect(@graph.links & unlinked).to eq([]), "#{where} (connected again after this process disconnected it)"
        if user_before && e != :restart
          expect(@graph.links - links_mid).to eq([]), "#{where} (connected while rewired by hand)"
        end
        expect(@graph.links).not_to be_empty, "#{where} (:rule, connected to nothing)" if out.route_state == :rule
        if out.route_state == :waiting && out.route_grace_left(out.now).nil? && !@graph.targets(nil).empty?
          out.check_routes(out.now)
          expect(@graph.links).not_to be_empty, "#{where} (waiting with playback ports there)"
        end
      end
    end
    # (the walk reaches every state and both kinds of reconnection)
    expect(seen.keys).to include(:rule, :waiting, :user, :moved, :gone)
  end
end

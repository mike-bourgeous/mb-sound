require_relative '../../../../support/fake_surface'

# The init voice's sync from a pretend BCF2000 on the JACK dummy (his
# hardware test of live knobs M4, notes 8-10): sync is `param :sync,
# (0..1).at(0)`, a build knob, so each turn rebuilds the track.  A fader
# gave it fractions (0.29, 0.44, 0.82: all "on", each a rebuild), and each
# rebuild swapped sync and wave2 between faders 4 and 5, so the fader under
# his hand turned something else.  Never a real unit.
RSpec.describe('the init voice\'s sync from a fake BCF2000', :aggregate_failures) do
  SYNC_JACK_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4).n8.loop

  before(:context) { @jack_error = JackDummy.start(period: 64) }
  after(:context) { JackDummy.stop }
  around(:each) do |ex|
    saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
    ENV['JACK_CLIENT_NAME'] = 'mbspec_sync_switch'
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end
  before(:each) do
    skip @jack_error if @jack_error
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    @unit = FakeSurface.new('mbspec_syncbcf')
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    MB::Sound::Session.instance_variable_set(:@default, @session) # (the surface's threads read the default Session, as at the console)
  end
  after(:each) do
    MB::Sound::SurfaceMethods.reset
    @unit&.close
    MB::Sound::Jack.close
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @session&.close
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    MB::Sound.rewind
  end

  def spin(n = 2) = n.times { sleep 0.01; @session.process_buffer(800) }

  def wait_for(what, timeout: 10)
    t = MB::U.clock_now
    until yield
      raise "timed out waiting for #{what}" if MB::U.clock_now - t > timeout
      spin(1)
    end
  end

  # Renders on for +seconds+ of wall time (past a gesture's end and the
  # bar its rebuild waits for).
  def settle(seconds = 3.5)
    t = MB::U.clock_now
    spin(1) while MB::U.clock_now - t < seconds
  end

  # One hand gesture on fader +n+ (NRPN 128 + n, 14 bits) through
  # +positions+.
  def gesture(n, *positions)
    positions.each_cons(2) do |a, b|
      (0..8).each { |i| @unit.send_nrpn(128 + n, ((a + (b - a) * i / 8.0) * 16_383).round); sleep 0.02; spin(1) }
    end
  end

  def rebuilds(s) = s.journal.changes.count { |e| e.kind == :bg && e.subject == :lead } - 1 # (the first: design's start)
  def sync_turns(s) = s.journal.changes.count { |e| e.kind == :turn && e.subject == :"lead/sync" }

  it 'switches on and off from a fader with two rebuilds, on the same fader throughout, the columns shown after each' do
    s = @session
    MB::Sound::Session.with_context(session: s) { MB::Sound.design(:lead, SYNC_JACK_RIFF) }
    spin(4)
    con = MB::Sound.surface('mbspec_syncbcf', api: :jack, profile: :bcf, setup: false)
    wait_for('the mapper') { con.mapper }
    m = con.mapper
    m.track = :lead
    at = -> { m.bindings[:faders].find { |_, b| b.knob == :"lead/sync" }&.first }
    wait_for('sync on a fader') { at.() }
    n = at.()
    columns = m.columns
    expect(columns[n - 1]).to eq([n, 'sync~', 'sync~'])
    sync = s.knob_named(:"lead/sync")
    sleep 0.3 # (past the motor guard of the page's faders)

    # (resting between the steps: no turn, no rebuild)
    gesture(n, 0.0, 0.35, 0.1)
    settle(1.5)
    expect([sync.value, sync_turns(s), rebuilds(s)]).to eq([0.0, 0, 0])

    gesture(n, 0.0, 1.0)
    settle
    expect([sync.value, rebuilds(s)]).to eq([1.0, 1])
    expect(at.()).to eq(n)
    expect(m.columns).to eq(columns) # (the same faders, refreshed after the rebuild)

    gesture(n, 1.0, 0.0)
    settle
    expect([sync.value, rebuilds(s), sync_turns(s)]).to eq([0.0, 2, 2])
    expect(at.()).to eq(n)
    expect(m.columns).to eq(columns)

    # (a new instrument on the track: its own columns, shown)
    MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval('track :lead, seq(A3, C4).n8.loop, L.inst.acid') }
    wait_for('acid\'s columns') { m.columns.none? { |_, f, _| f.to_s.start_with?('sync') } && m.columns.any? { |_, f, _| f } }
  end
end

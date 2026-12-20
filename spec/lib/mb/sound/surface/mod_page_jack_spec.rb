require_relative '../../../../support/fake_surface'

# The MOD page (live knobs M4) from a pretend BCF2000 on the JACK dummy:
# the unit's own notes and NRPNs through the link, the model, and the
# mapper's worker thread, as at the console (mod_page_spec.rb drives the
# model on a virtual clock instead).  Never a real unit.
RSpec.describe('the MOD page from a fake BCF2000', :aggregate_failures) do
  MOD_JACK_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4).n8.loop

  before(:context) { @jack_error = JackDummy.start(period: 64) }
  after(:context) { JackDummy.stop }
  around(:each) do |ex|
    saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
    ENV['JACK_CLIENT_NAME'] = 'mbspec_mod_page'
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end
  before(:each) do
    skip @jack_error if @jack_error
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    @unit = FakeSurface.new('mbspec_modbcf')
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

  def wait_for(what, timeout: 5)
    t = MB::U.clock_now
    until yield
      raise "timed out waiting for #{what}" if MB::U.clock_now - t > timeout
      spin(1)
    end
  end

  # The unit's notes (channel 16): SHIFT is user key 4 (52), page key 3 is
  # 59, push N is N, lower row N is 40 + N; fader N is NRPN 128 + N.
  def key(note) = [true, false].each { |on| @unit.send_note(note, on); sleep 0.01 }

  it 'shows the cables, mutes from a push, unwires on SHIFT + push, and patches LFO 1 from a held key and a fader' do
    said = []
    allow(MB::Sound::Internal).to receive(:console_puts) { |t| said << t }
    s = @session
    MB::Sound::Session.with_context(session: s) { MB::Sound.design(:lead, MOD_JACK_RIFF) }
    spin(4)
    MB::Sound::Session.with_context(session: s) { MB::Sound.wire(:"lead/cutoff", 0.3.hz.lfo, 1.oct) }
    cutoff = s.knob_named(:"lead/cutoff")
    con = MB::Sound.surface('mbspec_modbcf', api: :jack, profile: :bcf, setup: false)
    wait_for('the mapper') { con.mapper }
    m = con.mapper
    m.track = :lead

    @unit.send_note(52, true)
    key(59)
    @unit.send_note(52, false)
    wait_for('MOD') { m.mod? && m.bindings[:encoders][1]&.knob == :"lead/cutoff/lfo.amount" }

    key(1) # (push 1)
    wait_for('the mute') { cutoff.cable(:lfo)&.muted? }
    key(1)
    wait_for('the unmute') { cutoff.cable(:lfo)&.muted? == false }

    # (the page showing cutoff's fader, then LFO 1 held while it moves)
    n = nil
    [57, 58, 59, 60].each do |page|
      n, = m.bindings[:faders].find { |_, b| b.knob == :"lead/cutoff" }
      break if n

      key(page)
      wait_for("page key #{page}") { m.page_index == page - 57 }
    end
    expect(n).not_to be_nil
    sleep 0.3 # (past the motor guard of the page's faders)
    @unit.send_note(43, true) # (lower row 3: LFO 1)
    wait_for('LFO 1 held') { m.model.pressed?(:lower3) }
    @unit.send_nrpn(128 + n, 15_000)
    @unit.send_nrpn(128 + n, 15_500)
    wait_for('the patch') { cutoff.cables.length == 2 }
    @unit.send_note(43, false)
    expect(cutoff.cables.map(&:name)).to eq([:lfo, :"lfo[1]"])
    expect(cutoff.cable(:"lfo[1]").amount_value).to eq(1.0)
    wait_for('the new cable on encoder 2') { m.bindings[:encoders][2]&.knob == :"lead/cutoff/lfo[1].amount" }

    @unit.send_note(52, true)
    key(2) # (SHIFT + push 2: unwire)
    @unit.send_note(52, false)
    wait_for('the unwire') { cutoff.cables.length == 1 }
    lines = s.journal.changes.select { |e| %i[cable_on wire_param unwire_param].include?(e.kind) }.map(&:kind)
    expect(lines).to eq(%i[wire_param cable_on cable_on wire_param unwire_param])
    expect(said.grep(/\Asurface: (mute|unmute|LFO 1|unwire)/)).to eq([
      'surface: mute :"lead/cutoff/lfo": off, amount 1 oct kept', 'surface: unmute :"lead/cutoff/lfo": on, amount 1 oct',
      'surface: LFO 1 -> cutoff: wire :"lead/cutoff", 0.5.hz.lfo, 1.oct', 'surface: unwire :"lead/cutoff/lfo[1]"',
    ])
  end
end

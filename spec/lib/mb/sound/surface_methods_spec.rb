require_relative '../../../support/ui_helpers'
require_relative '../../../support/fake_surface'

# The console's `surface` command and the `:surface` pane (surface-1), on a
# fake surface over the JACK dummy.
RSpec.describe(MB::Sound::SurfaceMethods, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  def draw(w = 76, h = 11)
    grid = MB::Term::Cells.new(w, h)
    ui.panes.fetch(:surface).draw(ui::Canvas.new(grid, 0, 0, w, h), ui_fake_snapshot, { title_in_rule: true })
    grid.to_text(:none).lines.map(&:rstrip)
  end

  it 'says how to connect one when none is, in the status and the pane' do
    expect(MB::Sound.surface.status).to eq('surface: none connected (surface "BCF2000" connects one; help :surface)')
    expect(draw.join("\n")).to include('no surface (surface "BCF2000" connects one')
    expect { MB::Sound.surface.reload }.to raise_error(ArgumentError, /no surface connected/)
    expect { MB::Sound.surface('nothing like it') }.to raise_error(ArgumentError, /no surface profile for "nothing like it"/)
    expect { MB::Sound.surface('x', profile: :xyz) }.to raise_error(ArgumentError, /surface profiles are :bcf/)
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start(period: 64) }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
      ENV['JACK_CLIENT_NAME'] = 'mbspec_surfacecmd'
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end
    before(:each) do
      skip @jack_error if @jack_error
      @surface = FakeSurface.new('mbspec_unit')
    end
    after(:each) do
      described_class.reset
      @surface&.close
      MB::Sound::Jack.close
    end

    it 'connects, sets the unit up in the background, shows it, reloads, and disconnects' do
      s = MB::Sound.surface('mbspec_unit', api: :jack, profile: :bcf)
      expect(s).to be_on
      wait_until!('the setup', timeout: 10, poll: 0.01) { s.setup_line&.start_with?('sysex: sent') }
      expect(@surface.uploaded.name).to eq('mb-sound surface')
      expect(s.status).to include('surface: B-Control BCF2000 on mbspec_surfacecmd:mbspec_unit_out', 'dead time 100 ms', 'every one acknowledged', 'motors on')

      @surface.send_nrpn(257, 16_383)
      @surface.send_note(57, true)
      wait_until!('the press', poll: 0.005) { s.model.pressed?(:page1) }
      text = draw.join("\n")
      expect(text).to include('B-Control BCF2000', 'encoder 1:1.000', 'page    ■1', 'press page 1')

      n = @surface.received.length
      s.reload
      wait_until!('the second upload', timeout: 10, poll: 0.01) { @surface.received.length >= n + 235 }
      s.off
      expect(s).not_to be_on
      expect(s.status).to start_with('surface: none connected')
    end
  end
end

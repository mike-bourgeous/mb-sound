require_relative '../../../support/ui_helpers'
require_relative '../../../support/fake_surface'

# The console's `surface` command and the `:surface` pane (surface-1), on a
# fake surface over the JACK dummy.
RSpec.describe(MB::Sound::SurfaceMethods, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  def draw(w = 76, h = 16)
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

  # (surface-hands-on-2, the maintainer's note: "1. The surface UI panel is
  # not laid out like the hardware or like surface.map.  2. I want to see
  # the actual parameters in a UI panel like surface.map": his pane read
  # "params  kick0.55 kick0.20 ..." with an empty encoders row)
  it "draws surface.map's picture in the pane, live: names without their shared prefix, values in units, keys lit, groups at the side or below" do
    pending 'the layout: the kick\'s FILTER page as it was, with its envelope\'s times, which are knobs since live knobs M5'
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:kick, MB::Sound::L.kit.fit909_kick)
      MB::Sound.track(:bass) { |c| c.synth { |v| v.hz.saw.lp4(1200.hz) * v.amp_env } }
    end
    now = [100.0]
    profile = MB::Sound::BControl::Profile.new
    model = MB::Sound::Surface::Model.new(profile.controls, shift: :user4, clock: -> { now[0] })
    side = MB::Sound::Surface::SessionSide.new(s)
    mapper = MB::Sound::Session.with_context(session: s) { MB::Sound::Surface::Mapper.new(model, side, track: :kick, worker: false, clock: -> { now[0] }) }
    link = Struct.new(:profile, :model, :received, :feedback) { def ended? = false }.new(profile, model, 12, Struct.new(:sent).new(34))
    allow(MB::Sound::SurfaceMethods).to receive(:console).and_return(Struct.new(:link, :mapper).new(link, mapper))
    MB::Sound::Session.with_context(session: s) do
      [2, 3].each { |n| now[0] += 1; model.tick(now[0]); mapper.tick(now[0]); model.input(:"fader#{n}", :value, 0.4) } # (the kick's level and tune turned)
      now[0] += 3
      model.tick(now[0])
      mapper.tick(now[0])
    end

    wide = draw(118, 24)
    expect(wide[0]).to start_with('B-Control BCF2000  motors on  in 12 out 34')
    expect(wide[1]).to eq('DESIGN  SOURCE columns (kick, not playing)')
    enc = wide.index { |l| l.start_with?('encoders') }
    # (the kit's own tune and its kick's, kit-tune-1: different labels on
    # one page, the kick's from its knob's name, :"kick/kick/tune")
    # (surface-entries-1: the entries' labels, unique within a section and
    # a drum voice, give the kit's and the kick's both "tune"; the page's
    # fallback makes them different; ~: turning the kit's tune rebuilds it)
    # (live-params-2: the library's labels are unique on a kit page now:
    # the kit's own tune reads "kit tune", the kick's "tune"; the picture's
    # column has no room for the ~ after "kit tune", so the label gives way
    # to it: surface-friction-2, where cut labels lost their marks)
    expect(wide[enc]).to match(/\Aencoders  kit tun~ +level +tune +decay +punch +drop +drive +phones +│ +\[3 AMP\] +\[4 MOD\]\z/)
    expect(wide[enc..enc + 6].join("\n")).not_to include('kick_', 'kick/') # (the knob names' shared parts dropped)
    values = wide[enc + 1]
    expect(values).to include('469ms').or include('0.469') # (decay: its value under its name)
    expect(wide.join("\n")).to include('page [●1 SOURCE]', 'user [●FOCUS left]')
    expect(wide.find { |l| l.start_with?('faders') }).to include('│ user')
    narrow = draw(80, 30)
    expect(narrow.join("\n")).to include('page keys [●1 SOURCE]')
    expect(narrow.max_by(&:length).length).to be <= 80
    # (the same rows as surface.map)
    expect(MB::Sound::Surface::PanelMap.text(mapper, width: 118).lines.map(&:rstrip)).to eq(wide[1, MB::Sound::Surface::PanelMap.rows(mapper, width: 118).length])

    # (FILTER and AMP: settings fixed in the kit's code, off the controls
    # and skipped, named on one line; surface-friction-2)
    MB::Sound::Session.with_context(session: s) { mapper.page = 1 }
    filt = draw(118, 24)
    # (the kick's filter turns since every track's inner numbers are cells:
    # live knobs M3b; before, FILTER was skipped as all fixed)
    expect(filt[1]).to eq('DESIGN  FILTER fits (kick, not playing)')
    expect(filt.find { |l| l.start_with?('encoders') }).to start_with('encoders  env sus  env2 sus')
    expect(filt).to include('fixed: env decay, env2 dec, hp cut, hp q, lp cut, lp q, low cut, low q, env att, env rel, env2 att, env2 rel')
  ensure
    s&.close
    MB::Sound.rewind
  end

  # (surface-kit-find-1: finding settings from the console, the filter
  # shared with the inspector's /)
  it 'narrows DESIGN pages with surface.only and shows one setting across voices with surface.across, before a unit too' do
    con = MB::Sound.surface
    expect(con.only(:decay)).to eq('surface: DESIGN pages only :decay')
    expect(MB::Sound::UI::Inspect.filter).to eq(:decay)
    expect(con.only(/tune|pitch/)).to eq('surface: DESIGN pages only /tune|pitch/')
    expect { con.only('decay') }.to raise_error(ArgumentError, /:decay for a word/)
    expect(con.only).to eq('surface: DESIGN pages show every setting')
    expect(MB::Sound::UI::Inspect.filter).to be_nil
    expect(con.across(:decay)).to eq('surface: DESIGN pages across :decay')
    expect { con.across('decay') }.to raise_error(ArgumentError, /Symbol \(:decay\)/)
    expect(con.across).to eq('surface: DESIGN pages show every setting')
    expect(con.follow_notes).to eq(true)
    con.follow_notes = false
    expect(con.follow_notes).to eq(false)
    con.follow_notes = true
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
      expect(s.status).to include('surface: B-Control BCF2000 on mbspec_surfacecmd:mbspec_unit_out, set up (channel 16, dead time 100 ms', 'motors on')
      expect(s.status).to start_with("controllers:\n  mbspec_unit: motor surface, 48 panel")
      expect(s.status).not_to include('every one acknowledged') # (set up: the setup's lines are left out; knobs-fixes-1)

      # (a press inside the setup's snapshot window would be a key's state)
      wait_until!('the snapshot window', timeout: 5, poll: 0.01) { s.model.counts[:snapshot] >= 1 }
      @surface.send_nrpn(257, 16_383)
      @surface.send_note(57, true)
      wait_until!('the press', poll: 0.005) { s.model.pressed?(:page1) }
      # (the motors keep up with a smooth follow's rate: surface-hands-on-2)
      expect(s.motor_follow).to eq(:smooth)
      expect(s.link.feedback.rates[:motor]).to eq(200)
      s.motor_follow = :stepped
      expect(s.link.feedback.rates[:motor]).to eq(20) # (the profile's)
      s.motor_follow = 25
      expect([s.mapper.motor_follow, s.mapper.motor_rate, s.link.feedback.rates[:motor]]).to eq([:smooth, 25.0, 25.0])
      expect { s.motor_follow = :fast }.to raise_error(ArgumentError, /:smooth, :stepped, or a rate/)
      s.motor_follow = :smooth
      # (the link polls at its fine grain while the follower glides: at its
      # idle grain a follow sent 50 positions a second)
      allow(s.mapper).to receive(:following?).and_return(true)
      expect(s.link.instance_variable_get(:@busy_checks).map(&:call)).to eq([true])
      allow(s.mapper).to receive(:following?).and_call_original

      # (a mapping: the pane draws surface.map's picture, the held key marked)
      text = draw(100, 24).join("\n")
      expect(text).to include('B-Control BCF2000', '[■1 SOURCE]', 'press page key 1')

      n = @surface.received.length
      s.reload
      wait_until!('the second upload', timeout: 10, poll: 0.01) { @surface.received.length >= n + 235 }
      s.off
      expect(s).not_to be_on
      expect(s.status).to eq('surface: mbspec_unit not connected (surface "mbspec_unit" connects it again)')
    end

    it 'says on the console when the setup fails, and why, runs no mapping until a setup works, and says when it does' do
      said = []
      allow(MB::Sound::Internal).to receive(:console_puts) { |t| said << t }
      @surface.errors[0] = 3 # (the unit refuses the preset's first line)
      s = MB::Sound.surface('mbspec_unit', api: :jack, profile: :bcf)
      wait_until!('the setup', timeout: 10, poll: 0.01) { said.any? { |t| t.include?('setup FAILED') } }
      expect(said.grep(/setup FAILED/).first).to match(/\Asurface: setup FAILED on .*mbspec_unit_out: sysex: failed after 1 of 235 .*surface.reload to try again\.  No mapping runs: the unit's preset is not known to be mb-sound's\.\z/)
      expect(s.status.lines.first).to include('setup FAILED: sysex: failed after 1 of 235', 'no mapping runs; surface.reload tries again')
      expect(s.mapper).to be_nil

      @surface.errors.clear
      s.reload
      wait_until!('the second setup', timeout: 10, poll: 0.01) { said.any? { |t| t.include?(' is set up, ') } }
      # (it names the line it answers: it comes seconds later, among other output; knobs-fixes-1)
      expect(said.grep(/ is set up, /).first).to match(/\Asurface: .*mbspec_unit_out is set up, \d+\.\d s after `surface "mbspec_unit"`: B-Control BCF2000, channel 16, dead time 100 ms, interval 1 ms; sysex: sent 235 messages/)
      wait_until!('the mapping', timeout: 5, poll: 0.01) { s.mapper }
      expect(s.status.lines.first).not_to include('FAILED')
    end

    # Waits for the mapper's worker to finish what it was given.
    def drain(s)
      done = false
      s.mapper.send(:enqueue) { done = true }
      wait_until!('the worker', poll: 0.005) { done }
    end

    it 'saves the mapping as readable Ruby beside the UI layouts and uses it again' do
      ENV['MB_SOUND_UI_DIR'] = File.dirname(tmp_path('ui/x'))
      s = MB::Sound.surface('mbspec_unit', api: :jack, profile: :bcf, setup: false)
      s.focus(:perform)
      path = s.save_mapping(:mine)
      expect(path).to eq(File.join(ENV['MB_SOUND_UI_DIR'], 'surface', 'mine.rb'))
      text = File.read(path)
      expect(text).to start_with('# mb-sound control surface mapping: `surface.load_mapping :mine`')
      expect(text).to include("focus :perform, ui: :studio, kind: :tracks do\n")

      File.write(path, text.sub('focus :design, ui: :sound do', 'focus :design, ui: :mixer do'))
      s.load_mapping(:mine)
      expect(s.mapper.focus.name).to eq(:perform)
      expect(s.mapping).to include('focus :design, ui: :mixer do')
      s.load_mapping(:mine, focus: :mix)
      expect(s.mapper.focus.name).to eq(:mix)

      expect { s.load_mapping(:other) }.to raise_error(ArgumentError, /no surface mapping :other \(saved: :mine\)/)
      expect { s.save_mapping('mine') }.to raise_error(ArgumentError, /Mapping names are Symbols/)
      expect { s.save_mapping(:'../x') }.to raise_error(ArgumentError, /Mapping names are words/)
      File.write(path, "focus :x do\n  system 'true'\nend\n")
      expect { s.load_mapping(:mine) }.to raise_error(StandardError, /system/)
    end

    it 'says when the device goes and connects again when it is back (the port watch)' do
      stub_const('MB::Sound::SurfaceMethods::Console::WATCH', 0.05)
      said = []
      allow(MB::Sound::Internal).to receive(:console_puts) { |t| said << t }
      s = MB::Sound.surface('mbspec_unit', api: :jack, profile: :bcf, setup: false)
      # (a private method of the link once hid it; a reader of the port
      # shared with the console's inputs on it: MIDI::Input::Share)
      expect(s.link.input).to be_a(MB::Sound::MIDI::Input::Share::Reader)
      expect(s.link.input.input).to be_a(MB::Sound::MIDI::Input)
      @surface.close
      @surface = nil
      wait_until!('the watch to see it go', timeout: 5, poll: 0.01) { said.any? { |t| t.include?('went away') } }
      expect(said.grep(/went away/).first).to eq("surface: #{s.link.name} went away; mb-sound connects again when it is back")
      @surface = FakeSurface.new('mbspec_unit')
      wait_until!('the watch to see it back', timeout: 15, poll: 0.01) { said.any? { |t| t.include?(' is back: ') } }
      expect(said.grep(/ is back: /).first).to match(/\Asurface: .* is back: sysex: sent 235 messages/)
    end

    it 'restyles encoders by partial uploads the unit takes as it did on the real one, coalesced, refused, after a reload and a return' do
      stub_const('MB::Sound::SurfaceMethods::Console::WATCH', 0.05)
      ENV['MB_SOUND_UI_DIR'] = File.dirname(tmp_path('ui/x'))
      said = []
      allow(MB::Sound::Internal).to receive(:console_puts) { |t| said << t }
      s = MB::Sound.surface('mbspec_unit', api: :jack, profile: :bcf)
      wait_until!('the setup', timeout: 10, poll: 0.01) { s.setup_line&.start_with?('sysex: sent') }
      expect(@surface.uploads).to eq(1)
      s.focus(:design, track: :t1, mapping: <<~RUBY)
        focus :design do
          page :a do
            encoder 1, :"t1/x", ring: :pan
            encoder 2, :"t1/y"
          end
          page :b do
            encoder 1, :"t1/x", ring: :width
          end
          page :c do
            encoder 1, :"t1/x", ring: :quality
          end
        end
      RUBY
      wait_until!('the first restyle', timeout: 5, poll: 0.005) { @surface.partial_uploads == 1 && !s.restyler.waiting? }
      expect(@surface.redefinitions).to eq([[:encoder, 1, 0]]) # (only the encoder whose style changed, at its value)
      expect(@surface.uploaded.encoder(1)[:mode]).to eq('pan')
      expect(@surface.uploaded.encoder(2)[:mode]).to eq('12dot')
      expect(s.rings.to_s).to include('rings: :design', 'E1 x', 'Pan', 'from mapping', 'E8 master')
      expect(s.status).to include('rings: :design', '1 partial upload (each engages the motors)')

      # (a hand's value stays: the section's default is the encoder's value)
      s.model.set(:encoder2, 0.5)
      wait_until!('the value out', timeout: 5, poll: 0.005) { !s.link.feedback.pending? }
      s.rings(t1: { y: :width })
      wait_until!('the set\'s ring', timeout: 5, poll: 0.005) { @surface.partial_uploads == 2 && !s.restyler.waiting? }
      expect(@surface.redefinitions.last).to eq([:encoder, 2, 8192])
      expect(@surface.uploaded.encoder(2)[:mode]).to eq('spread')
      expect(s.rings.rows[1].source).to eq(:set)
      s.ring_styles = :pages
      text = File.read(s.save_mapping(:song))
      expect(text).to include("ring_styles :pages\n", "rings t1: { y: :width }\n", 'encoder 1, :"t1/x", ring: :pan')
      s.ring_styles = :design

      # (pages changed quickly: the last one's style)
      s.mapper.page = 1
      s.mapper.page = 2
      wait_until!('the coalesced restyle', timeout: 5, poll: 0.005) { @surface.uploaded.encoder(1)[:mode] == 'qual' && !s.restyler.waiting? }
      expect(@surface.partial_uploads).to be_between(3, 4)

      # (a chain the unit refuses: the styles known stay, said once)
      @surface.errors[1] = 9
      s.mapper.page = 0
      wait_until!('the refusal', timeout: 5, poll: 0.005) { said.any? { |t| t.include?('ring styles not changed') } }
      expect(s.link.profile.unit_rings[1]).to eq('qual')
      @surface.errors.clear

      # (the set cleared: its rings stay behind)
      MB::Sound.clear_set
      expect(s.rings({})).to eq({})
      s.load_mapping(:song) # (its rings for the set loaded now, its setting)
      expect(s.ring_styles).to eq(:pages)
      s.ring_styles = :design
      s.focus(:design, track: :t1)
      wait_until!('the restyle', timeout: 5, poll: 0.005) { @surface.uploaded.encoder(1)[:mode] == 'pan' && !s.restyler.waiting? }

      # (reload: the base styles, kept until the next change)
      n = @surface.partial_uploads
      s.reload
      wait_until!('the reload', timeout: 10, poll: 0.01) { @surface.uploads == 2 && s.setup_line&.start_with?('sysex: sent') }
      expect(@surface.uploaded.encoder(1)[:mode]).to eq('12dot')
      expect(@surface.partial_uploads).to eq(n)

      # (the device gone and back: the base preset, then the page's styles)
      @surface.close
      @surface = nil
      wait_until!('the watch to see it go', timeout: 5, poll: 0.01) { said.any? { |t| t.include?('went away') } }
      @surface = FakeSurface.new('mbspec_unit')
      wait_until!('the return and its styles', timeout: 15, poll: 0.01) { @surface.partial_uploads == 1 && !s.restyler.waiting? }
      expect(@surface.uploads).to eq(1)
      expect(@surface.uploaded.encoder(1)[:mode]).to eq('pan')
      expect(@surface.uploaded.encoder(2)[:mode]).to eq('spread')
    end

    it "shows each focus's layout with the :surface pane when asked to (follow_ui), only while a tiled screen is up" do
      tiles = Struct.new(:layout_name, :panes, :active) do
        def active? = active
        def layout = self
        def show(name, at: nil) = panes << name
      end.new(:tiles, [:repl], true)
      shown = []
      allow(ui).to receive(:tiles).and_return(tiles)
      allow(ui).to receive(:show) { |name| shown << name; tiles.layout_name = name; tiles.panes.replace([:repl]) }

      s = MB::Sound.surface('mbspec_unit', api: :jack, profile: :bcf, setup: false)
      s.focus(:design)
      expect(s.follow_ui).to eq(false)
      s.focus(:perform)
      drain(s)
      expect(shown).to eq([])

      s.follow_ui = true
      expect(shown).to eq([:studio])
      expect(tiles.panes).to eq(%i[repl surface])
      s.focus(:mix)
      wait_until!('the layout', poll: 0.005) { shown.length == 2 && tiles.panes == %i[repl surface] }
      expect(shown).to eq(%i[studio mixer])
      s.focus(:mix) # (the same focus: nothing again)
      s.mapper.focus = :mix # (from the device: the layout is up already)
      drain(s)
      expect(shown).to eq(%i[studio mixer])

      tiles.active = false
      s.focus(:design)
      drain(s)
      expect(shown).to eq(%i[studio mixer])
    end
  end
end

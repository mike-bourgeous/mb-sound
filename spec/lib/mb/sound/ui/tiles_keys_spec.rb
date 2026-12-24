require_relative '../../../../support/ui_helpers'

# KEYS mode in the tiled console, headless (see tiles_spec.rb): a
# FakeTerminal types legacy bytes or kitty protocol sequences into the
# screen, whose virtual keyboard plays into a recorder or a real Session.
RSpec.describe('UI::Tiles KEYS mode', :aggregate_failures) do
  after do
    @tiles&.stop
    @term&.close
    @session&.close
  end

  # Records what the keyboard sends.
  let(:out) do
    Class.new {
      attr_reader :log
      def initialize = @log = []
      def note_on(n, v, channel: 0, time: nil) = @log << [:on, n]
      def note_off(n, _v = nil, channel: 0, time: nil) = @log << [:off, n]
      def cc(i, v, channel: 0, time: nil) = @log << [:cc, i, v]
      def sounding = @log.each_with_object({}) { |(k, n), h| k == :on ? h[n] = true : k == :off ? h.delete(n) : nil }.keys
    }.new
  end

  def start(layout = :tiles, keyboard: MB::Sound::UI::Keyboard.new(out: out), **opts)
    @keyboard = keyboard
    @tiles, @term = ui_tiles(layout, keyboard: keyboard, **opts)
    expect(@term.wait_for('t> ')).to eq(true), @term.text
  end

  it 'starts the :keys layout in KEYS mode and plays with kitty press and release events' do
    start(:keys, keys_kitty: true)
    expect(@term.wait_for(' KEYS ')).to eq(true), @term.text
    expect(@tiles.router.mode).to eq(:grab)
    expect(@tiles.instance_variable_get(:@kitty_pushed)).to eq(true)
    expect(@keyboard.resolved_mode).to eq(:release)

    @term.write("\e[122;1:1u\e[99;1:1u")
    expect(wait_until { out.sounding.sort == [48, 52] }).to eq(true), out.log.inspect
    expect(@term.wait_for(/played C3 E3/)).to eq(true), @term.text
    @term.write("\e[122;1:2u\e[122;1:3u")
    expect(wait_until { out.sounding == [52] }).to eq(true), out.log.inspect

    # Ctrl-] (as the kitty protocol sends it) is NAV: notes off; i: the REPL
    @term.write("\e[93;5u")
    expect(@term.wait_for(' NAV ')).to eq(true)
    expect(out.sounding).to be_empty
    @term.write('i')
    expect(@term.wait_for(' REPL ')).to eq(true)
    expect(out.sounding).to be_empty
    expect(@tiles.instance_variable_get(:@kitty_pushed)).to eq(false)
    @term.type("6 * 7\r")
    expect(@term.wait_for('=> 42')).to eq(true)
  end

  it 'puts the keyboard pane in with NAV k, holds legacy keys while they repeat, and ends notes on every way out' do
    start
    @term.write("\x1d")
    expect(@term.wait_for(' NAV ')).to eq(true)
    @term.type('k')
    expect(@term.wait_for(' KEYS ')).to eq(true)
    expect(@tiles.tiler.layout.panes).to include(:keyboard)
    expect(@tiles.tiler.rects[:keyboard].h).to eq(8)
    expect(@keyboard.resolved_mode).to eq(:tap)
    # (:auto shown as itself, ui-api-1; the pane is painted a frame after
    # the mode line: waited for, as a loaded check-mode suite showed)
    expect(@term.wait_for('auto (tap) (no key-up)')).to eq(true), @term.text
    @keyboard.off_mode = :hold # (notes that last until an exit)

    @term.type('zc')
    expect(wait_until { out.sounding.sort == [48, 52] }).to eq(true)
    # Ctrl-]: off in NAV; Ctrl-] again: back to KEYS; F2: the REPL
    @term.write("\x1d")
    expect(wait_settled(@tiles) { @tiles.router.mode == :nav && out.sounding.empty? }).to eq(true), out.log.inspect
    @term.write("\x1d")
    expect(wait_mode(@tiles, :grab)).to eq(true)
    @term.write("\eOQ")
    expect(wait_mode(@tiles, :repl)).to eq(true)

    # Ctrl-C in KEYS mode: off and back to the REPL (no interrupt)
    @tiles.keys
    @term.type('b')
    expect(wait_until { out.sounding == [55] }).to eq(true)
    @term.write("\x03")
    expect(wait_settled(@tiles) { @tiles.router.mode == :repl && out.sounding.empty? }).to eq(true), out.log.inspect

    # Ctrl-Z hides the tiles: off
    @tiles.keys
    @term.type('n')
    expect(wait_until { out.sounding == [57] }).to eq(true)
    @term.write("\x1a")
    expect(wait_until { @tiles.hidden? }).to eq(true)
    expect(out.sounding).to be_empty
    expect(@tiles.router.mode).to eq(:repl)

    # ui off (stop)
    @term.write("\x1a")
    expect(wait_until { @tiles.active? }).to eq(true)
    @tiles.keys
    @term.type('m')
    expect(wait_until { out.sounding == [59] }).to eq(true)
    @tiles.stop
    expect(out.sounding).to be_empty
  end

  # The REPL's last prompt line ("t> 40 + 2"), without the panes beside it.
  # Read from the REPL's VT (what Reline wrote, not yet the painted screen:
  # the painter draws the pane a frame later, ~55 ms per wait).
  def prompt_line
    host = @tiles.instance_variable_get(:@host)
    host.synchronize { host.vt.lines }.reverse.find { |l| l.match?(/\At[>*] /) }&.rstrip
  end

  # Waits for the REPL's last prompt line to read +text+ (true when it does).
  def wait_prompt(text) = wait_until { prompt_line == text }

  # Up at the REPL prompt recalls +line+, and Down goes back to the empty
  # line being edited (as in readline, Ctrl-U would only empty the
  # recalled line: the next Up then goes on to older lines, or stays put
  # at the first one; test-speed-3 found the old check, matching the whole
  # screen, passing before Up acted).  +up+ is the Up key's sequence.
  def expect_history(line, up: "\e[A", why: nil)
    @term.write(up)
    expect(wait_prompt("t> #{line}")).to eq(true), "#{why}: Up showed #{prompt_line.inspect}"
    @term.write("\e[B")
    expect(wait_prompt('t>')).to eq(true), "#{why}: Down showed #{prompt_line.inspect}"
  end

  # Ctrl-] and back with +key+ (i or Enter): the REPL, not KEYS.
  def nav_round_trip(key)
    @term.write("\x1d")
    expect(wait_mode(@tiles, :nav)).to eq(true)
    @term.write(key)
    expect(wait_mode(@tiles, :repl)).to eq(true), "#{@tiles.router.mode} #{@tiles.tiler.focus}"
  end

  it 'recalls REPL history after every way into and out of KEYS mode, kitty sequences or not (ux-1 bug 2)' do
    start(:keys, keys_kitty: true)
    expect(@term.wait_for(' KEYS ')).to eq(true)
    pushes = -> { @tiles.instance_variable_get(:@kitty_pushed) }
    leave_ways = {
      ctrl_bracket_i: -> {
        @term.write("\e[93;5u")
        expect(wait_mode(@tiles, :nav)).to eq(true)
        @term.write('i')
      },
      f2: -> { @term.write("\e[1;1:1Q\e[1;1:3Q") },
      ctrl_c: -> { @term.write("\e[99;5u") },
      ctrl_z_and_back: -> {
        @term.write("\e[122;5u")
        expect(wait_until { @tiles.hidden? }).to eq(true)
        @term.write("\x1a")
        expect(wait_until { @tiles.active? }).to eq(true)
      },
    }
    enter_ways = {
      nav_k: -> { @term.write("\x1d"); expect(wait_mode(@tiles, :nav)).to eq(true); @term.write('k') },
      f2: -> { @term.write("\eOQ") },
      ruby: -> { @tiles.keys },
    }

    # Leave the start's KEYS mode and put a line in the history
    leave_ways[:ctrl_bracket_i].call
    expect(wait_mode(@tiles, :repl)).to eq(true)
    @term.type("40 + 2\r")
    expect(@term.wait_for('=> 42')).to eq(true)

    n = 0
    enter_ways.each do |how_in, enter|
      leave_ways.each do |how_out, leave|
        enter.call
        expect(wait_settled(@tiles) { @tiles.router.mode == :grab && pushes.call }).to eq(true), "#{how_in}: #{@tiles.router.mode}"
        # Kitty presses, repeats, and releases of arrows and notes (velocity in KEYS)
        @term.write("\e[1;1:1A\e[1;1:2A\e[1;1:3A\e[122;1:1u\e[122;1:3u")
        leave.call
        expect(wait_settled(@tiles) { @tiles.router.mode == :repl && !pushes.call }).to eq(true), "#{how_in}/#{how_out}: #{@tiles.router.mode}"
        expect(@tiles.tiler.focus).to eq(:repl)
        expect(out.sounding).to be_empty
        nav_round_trip(n.even? ? 'i' : "\r")
        n += 1
        expect_history('40 + 2', why: "#{how_in}/#{how_out}")
        # What a terminal that kept the kitty flags would send still recalls
        expect_history('40 + 2', up: "\e[1;1:1A", why: "#{how_in}/#{how_out}, kitty Up")
      end
    end

    # ui off pops the flags too
    @tiles.keys
    expect(wait_until { pushes.call }).to eq(true)
    @tiles.stop
    expect(pushes.call).to eq(false)
  end

  it 'keeps the mode invariants through random key sequences, and the REPL works after any of them' do
    rng = Random.new(RSpec.configuration.seed)
    start(:keys, keys_kitty: true)
    @keyboard.off_mode = :hold
    steps = {
      nav: "\x1d", nav_kitty: "\e[93;5u", p: 'p', k_jump: 'k', t_jump: 't', i: 'i', enter: "\r", ctrl_c: "\e[99;5u", legacy_ctrl_c: "\x03",
      ctrl_z: "\x1a", note: "\e[122;1:1u", note_legacy: 'x', z: 'z', esc: "\e", digit: -> { rng.rand(1..7).to_s },
      ruby_keys: -> { @tiles.keys; nil }, ruby_off: -> { @tiles.keys(false); nil },
      # (round 3: window prefix, overlay, palette, F2, a pane shown over the REPL's slot)
      ctrl_w: "\x17", ctrl_w_right: "\x17\e[C", ctrl_w_w: "\x17\x17", ctrl_w_z: "\x17z", ctrl_w_nav: "\x17\x1d", ctrl_w_a: "\x17a", question: '?', colon: ':', f2: "\eOQ",
      show_on_repl: -> { @tiles.show(:knobs, at: :repl) if @tiles.tiler.layout.panes.include?(:repl); nil },
    }
    path = []
    40.times do
      name, key = steps.to_a.sample(random: rng)
      path << name
      key = key.call if key.respond_to?(:call)
      @term.write(key) if key
      expect(wait_input_idle(@tiles, @term)).to eq(true), path.join(' ')
      expect(@tiles.mode_problems).to eq([]), "#{path.join(' ')}: #{@tiles.mode_problems.inspect}"
    end
    # Back to the REPL from wherever the walk ended
    @term.write("\x1a") if @tiles.hidden?
    expect(wait_input_idle(@tiles, @term)).to eq(true)
    @tiles.keys(false)
    @tiles.router.mode = :repl
    expect(wait_settled(@tiles) { @tiles.active? && @tiles.router.mode == :repl }).to eq(true)
    @term.write("\x03") # Ctrl-C: whatever the walk typed (maybe several lines: ? and : are Ruby) goes
    expect(wait_input_idle(@tiles, @term)).to eq(true)
    @term.write("\x05\x15") # Ctrl-E Ctrl-U
    expect(wait_prompt('t>')).to eq(true), "#{path.join(' ')}: #{prompt_line.inspect}"
    @term.type("6 * 7\r")
    expect(@term.wait_for('=> 42')).to eq(true), "#{path.join(' ')}\n#{@term.text}"
  end

  it 'switches between the REPL and KEYS with F2 (legacy and kitty bytes), and `keys` enters KEYS (ux-1 item 15)' do
    start(keys_kitty: true)
    @term.write("\eOQ") # F2 (legacy)
    expect(wait_mode(@tiles, :grab)).to eq(true)
    expect(@tiles.tiler.layout.panes).to include(:keyboard)
    @term.write("\e[12~") # F2 (tilde form) back
    expect(wait_mode(@tiles, :repl)).to eq(true)
    expect(@tiles.tiler.focus).to eq(:repl)
    MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
    expect(MB::Sound.keys).to equal(@tiles)
    expect(@tiles.router.mode).to eq(:grab)
    @term.write("\e[1;1:1Q\e[1;1:3Q") # F2 press and release in the kitty protocol
    expect(wait_mode(@tiles, :repl)).to eq(true)
    expect(@tiles.mode_problems).to eq([])
  ensure
    MB::Sound::UI.instance_variable_set(:@tiles, nil)
  end

  it "captures into every armed track that builds, naming a broken patch's track and line in the messages (ux-1 item 17)" do
    ev = MB::Sound::MIDI::Event
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false,
                                      transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    events = [ev.parse([0x90, 60, 90], time: 0.1r), ev.parse([0x80, 60, 64], time: 0.3r)]
    @session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    live = MB::Sound.live?
    MB::Sound.live = true
    broken_line = __LINE__ + 2
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.track(:l_bass, q: 1) { |c| c.equal?(MB::Sound::Arrangement::PatchCheck.probe) ? c.number : c.synth { |v| v.nosuch_patch_method } } # (passes the definition check)
      MB::Sound.track(:lead, q: 1) { |c| c.synth { |v| v.hz.saw * v.amp_env } }
      expect { MB::Sound.arm(:l_bass) }.to output(/l_bass can't play the keys/).to_stdout # (live: at the prompt; see Arrangement::PatchCheck)
      MB::Sound.arm(:lead)
    end
    50.times { @session.process_buffer }
    session = @session
    out = Object.new
    out.define_singleton_method(:target_session) { session }
    %i[note_on note_off cc].each { |m| out.define_singleton_method(m) { |*, **| nil } }
    start(keyboard: MB::Sound::UI::Keyboard.new(out: out))
    MB::Sound::UI.instance_variable_set(:@tiles, @tiles) # (UI.screen: the live warning goes to the messages)
    # (and to stderr too: this screen isn't the console's terminal)
    expect { @tiles.send(:capture_keys) }.to output(/capture into :l_bass failed/).to_stderr
    # The painter has seen the error (it opened the pane) after the capture's
    # own flash, and kept that flash: the order a slower machine always
    # gets, which once replaced it (see messages_spec)
    @tiles.refresh
    expect(@tiles.tiler.layout.panes).to include(:messages)
    150.times { @session.process_buffer } # to the launch point
    expect(@session.arrangement.captures.keys).to eq([:lead_1])
    msg = MB::Sound::UI.messages.recent(1)[0]
    expect(msg.severity).to eq(:error)
    expect(msg.text).to match(/capture into :l_bass failed: NoMethodError: undefined method 'nosuch_patch_method'.* \(at spec\/lib\/mb\/sound\/ui\/tiles_keys_spec\.rb:#{broken_line}\)/)
    expect(@tiles.instance_variable_get(:@flash)[0]).to match(/\Acapture: what you played loops into :lead at \d+:\d.*; :l_bass failed \(m: messages\)\z/)
  ensure
    MB::Sound.live = live unless live.nil?
    MB::Sound::UI.instance_variable_set(:@tiles, nil)
    MB::Sound::UI.messages.clear
  end

  it 'builds a clip in step entry and puts its Ruby on the REPL line' do
    start(context: MB::Sound.module_eval('binding'))
    @tiles.keys(step: true)
    expect(@term.wait_for(' STEP ')).to eq(true)
    @term.type('z', delay: 0.15)
    @term.type('x', delay: 0.15)
    @term.type('3', delay: 0.15)
    @term.type('c', delay: 0.15)
    expect(@term.wait_for('seq(C3, D3, E3.n4, key: :c).n8')).to eq(true), @term.text
    @term.write("\r")
    expect(@term.wait_for(' REPL ')).to eq(true)
    expect(@term.wait_for('t> seq(C3, D3, E3.n4, key: :c).n8')).to eq(true), @term.text
    @term.type("\r")
    expect(@term.wait_for(/=> #<Seq\(n2: C3@0\+n8, D3@1\/8\+n8, E3@1\/4\+n4\)>/)).to eq(true), @term.text
    expect(@keyboard.clip.to_ruby).to eq('seq(C3, D3, E3.n4, key: :c).n8')
    expect(out.sounding).to be_empty
  end

  # (ux-friction-3, the maintainer: "I keep forgetting that \"arm\" is a
  # thing")
  it 'flashes arm :name on entering KEYS while nothing is armed (the default patch plays), and nothing once a track is armed' do
    monitor = true
    asked = 0
    out.define_singleton_method(:ensure_monitor) { asked += 1; monitor }
    start
    flashes = []
    allow(@tiles).to receive(:flash).and_wrap_original { |m, text, *rest| flashes << text; m.call(text, *rest) }
    @tiles.keys
    expect(@term.wait_for(' KEYS ')).to eq(true)
    expect(wait_until { flashes.include?(MB::Sound::UI::Tiles::KEYS_UNARMED) }).to eq(true), flashes.inspect
    expect(MB::Sound::UI::Tiles::KEYS_UNARMED).to include('arm :name')
    expect(@term.wait_for('arm :name plays a track')).to eq(true), @term.text
    @term.write("\x1d")
    expect(@term.wait_for(' NAV ')).to eq(true)
    flashes.clear
    monitor = false # (a track armed: the monitor rings out)
    before = asked
    @term.write("\x1d")
    expect(wait_mode(@tiles, :grab)).to eq(true)
    expect(wait_settled(@tiles) { asked > before }).to eq(true)
    expect(flashes).not_to include(MB::Sound::UI::Tiles::KEYS_UNARMED)
  end

  # (Wall-clock timing: a realtime Session and typed keys.  At 240 bpm a
  # loaded check-mode run once typed two keys a 1 s bar apart, so the
  # phrase was one note; at 120 bpm a bar is 2 s.)
  it 'plays an armed track and captures what was played into a clip, through the Session MIDI input' do
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, buffer_size: 512), transport: transport, realtime: true)
    keyboard = MB::Sound::UI::Keyboard.new(out: MB::Sound::UI::Keyboard::Link.new(session: @session, patch: nil), off_mode: :tap)
    keyboard.out.attach # (so arm doesn't warn about missing live MIDI where there is none)
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.track(:lead, q: 1) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env } }
      MB::Sound.arm(:lead)
    end
    start(keyboard: keyboard)
    @tiles.keys
    expect(@term.wait_for(' KEYS ')).to eq(true)
    expect(wait_until { @session.keys_on?(:lead) && @session.players.key?(:lead) }).to eq(true)
    @term.type('z', delay: 0.12)
    @term.type('c', delay: 0.12)
    @term.type('b', delay: 0.12)
    expect(wait_until { @session.midi_log.length >= 6 }).to eq(true), @session.midi_log.inspect
    expect(@session.midi_log.map { |r| r[3][0..1] }.select { |b| b[0] == 0x90 }.map(&:last)).to eq([48, 52, 55])

    @term.write("\r") # capture
    expect(wait_until(timeout: 6) { @session.arrangement.captures.key?(:lead_1) }).to eq(true), @term.text
    clip = @session.arrangement.captures[:lead_1]
    expect(@term.wait_for(/capture: what you played loops into :lead at \d+:\d/)).to eq(true), @term.text
    # (in phase with the timeline: a phrase typed across the loop's start
    # plays its later notes first, so the order depends on where in the bar
    # the keys landed; the played order is checked above)
    expect(clip.events.map(&:value).sort).to eq([48, 52, 55])

    # Step entry's w swaps the clip so far into the armed track (a journaled change)
    lead_changes = -> { @session.journal.changes.count { |e| e.subject == :lead } }
    before = lead_changes.call
    @tiles.keys(step: true)
    expect(@term.wait_for(' STEP ')).to eq(true)
    @term.type('v', delay: 0.15)
    @term.type('w', delay: 0.15)
    expect(wait_until { lead_changes.call > before }).to eq(true), @term.text
    expect(@keyboard.clip.to_ruby).to eq('seq(F3, key: :c).n8.loop')
    expect(@term.wait_for('swap: seq(F3, key: :c).n8.loop loops into :lead')).to eq(true), @term.text
  end
  it 'plays the loaded flow with Space in NAV (the transport toggle), as a take line' do
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false,
                                      transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.track(:sp) { |c| c.tone.sine.at(-30.db) * c.amp_env }
      MB::Sound.scene(:sp_a, sp: MB::Sound.seq(MB::Sound::C4).loop)
      MB::Sound.flow(play: false) { sp_a 2 }
    end
    session = @session
    # (what Space flashes at once while the first section builds; form-start-1)
    expect(MB::Sound::TransportMethods.start_note(@session)).to eq('starting: building 1 track, landing together ...')
    out = Object.new
    out.define_singleton_method(:target_session) { session }
    %i[note_on note_off cc].each { |m| out.define_singleton_method(m) { |*, **| nil } }
    start(keyboard: MB::Sound::UI::Keyboard.new(out: out))
    @term.write("\x1d")
    expect(@term.wait_for(' NAV ')).to eq(true)
    @term.write(' ')
    expect(wait_until { @session.arrangement.playback }).to be_truthy, @term.text
    expect(@term.wait_for(/started at 1:1; flow sp_a/)).to eq(true), @term.text
    expect(MB::Sound::TransportMethods.toggle_line(@session)).to eq('pause')
    expect(MB::Sound::TransportMethods.start_note(@session)).to be_nil
    # The second Space flashes the Status's words, not flash's own return
    # value (seen 2026-11-21 after `demo :tunnel_vision`: the status line
    # read `=> ["paused at 1:1.677; ...", :dim, 565237.19, 0]`)
    @term.write(' ')
    expect(@term.wait_for(/paused at 1:1; effects ring out/)).to eq(true), @term.text
    expect(@term.text).not_to include('=> [')
    expect(@session.transport_paused?).to eq(true)
    expect(MB::Sound::TransportMethods.toggle_line(@session)).to eq('start')
    expect(MB::Sound::TransportMethods.start_note(@session)).to be_nil # (it plays on: nothing to build)
  end
  # (ui-phase1-1, the plan's Phase 1 item 2: the first NAV Space after a
  # demo load showed nothing for 1.8 s while 8 tracks warmed up)
  it 'says "starting..." on the screen at once while a NAV Space start is still running' do
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false,
                                      transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.track(:sp) { |c| c.tone.sine.at(-30.db) * c.amp_env }
      MB::Sound.scene(:sp_a, sp: MB::Sound.seq(MB::Sound::C4).loop)
      MB::Sound.flow(play: false) { sp_a 2 }
    end
    session = @session
    out = Object.new
    out.define_singleton_method(:target_session) { session }
    %i[note_on note_off cc].each { |m| out.define_singleton_method(m) { |*, **| nil } }
    start(keyboard: MB::Sound::UI::Keyboard.new(out: out))
    seen = nil
    # (a slow start: `start` waits until the screen shows the flash, which
    # the painter draws while the key's line still runs)
    # (a flow's first start says what it builds, form-start-1's words, in
    # place of the plain "starting... (warming the tracks first)")
    allow(MB::Sound::UI).to receive(:run_line).and_wrap_original { |m, line, *rest|
      seen = @term.wait_for('starting: building 1 track, landing together ...') if line == 'start'
      m.call(line, *rest)
    }
    @term.write("\x1d")
    expect(@term.wait_for(' NAV ')).to eq(true)
    @term.write(' ')
    expect(@term.wait_for(/started at 1:1; flow sp_a/)).to eq(true), @term.text
    expect(seen).to eq(true)
  end
  # (followups-1: after the merges a resume flashed "starting... (warming
  # the tracks first)"; the instant flash now follows the state: nothing to
  # start, a flow to start, playing, paused)
  it 'flashes at once what NAV Space will do: nothing, the build, nothing on a pause, "resuming" on a resume' do
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false,
                                      transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.track(:sp) { |c| c.tone.sine.at(-30.db) * c.amp_env }
      MB::Sound.scene(:sp_a, sp: MB::Sound.seq(MB::Sound::C4).loop)
    end
    session = @session
    out = Object.new
    out.define_singleton_method(:target_session) { session }
    %i[note_on note_off cc].each { |m| out.define_singleton_method(m) { |*, **| nil } }
    start(keyboard: MB::Sound::UI::Keyboard.new(out: out))

    # Each Space's line, with the flashes shown before it ran (and, for a
    # flash expected, the screen showing it while the line still runs)
    flashes = []
    allow(@tiles).to receive(:flash).and_wrap_original { |m, text, *rest| flashes << text; m.call(text, *rest) }
    lines = []
    expect_on_screen = nil
    allow(MB::Sound::UI).to receive(:run_line).and_wrap_original { |m, line, *rest|
      seen = expect_on_screen ? @term.wait_for(expect_on_screen) : nil
      lines << [line, flashes.dup, seen]
      flashes.clear
      m.call(line, *rest)
    }
    space = lambda do |want_on_screen = nil|
      expect_on_screen = want_on_screen
      flashes.clear
      n = lines.length
      unless @tiles.router.mode == :nav # (Space keeps NAV)
        @term.write("\x1d")
        expect(wait_mode(@tiles, :nav)).to eq(true), @term.text
      end
      @term.write(' ')
      expect(wait_until { lines.length > n }).to eq(true), @term.text
      lines.last
    end

    # Idle, no flow loaded: nothing to start, no flash before the line
    line, before, = space.call
    expect([line, before]).to eq(['pause', []])
    expect(@term.wait_for(/paused at 1:1/)).to eq(true), @term.text
    # (that paused the transport: the next Space resumes it)
    line, before, seen = space.call('resuming ...')
    expect([line, before, seen]).to eq(['start', ['resuming ...'], true])
    expect(wait_until { !@session.transport_paused? }).to eq(true)

    # A loaded flow from idle: what it builds
    MB::Sound::Session.with_context(session: @session) { MB::Sound.flow(play: false) { sp_a 2 } }
    line, before, seen = space.call('starting: building 1 track, landing together ...')
    expect([line, before, seen]).to eq(['start', ['starting: building 1 track, landing together ...'], true])
    expect(@term.wait_for(/started at 1:1; flow sp_a/)).to eq(true), @term.text

    # Playing: a pause, no instant flash (its Status says it after)
    line, before, = space.call
    expect([line, before]).to eq(['pause', []])
    expect(@term.wait_for(/paused at 1:1; effects ring out/)).to eq(true), @term.text

    # Paused: a resume says so, nothing about warming
    line, before, seen = space.call('resuming ...')
    expect([line, before, seen]).to eq(['start', ['resuming ...'], true])
    expect(@term.text).not_to include('warming the tracks')
    expect(wait_until { !@session.transport_paused? }).to eq(true)
  end
  # Persona panel round 2 (2026-10-18): K16/N7 (NAV K in :studio said "K:
  # not a NAV key"), K17 (no legend for step entry's lengths), M12 (step
  # entry not driven end to end)
  it 'opens KEYS with NAV K in :studio, and builds a step clip end to end with the length legend shown' do
    @keyboard = MB::Sound::UI::Keyboard.new(out: out)
    @tiles, @term = ui_tiles(:studio, rows: 40, cols: 120, keyboard: @keyboard)
    expect(@term.wait_for('t> ')).to eq(true)
    @term.write("\x1d")
    expect(@term.wait_for(' NAV ')).to eq(true)
    @term.type('K')
    expect(wait_mode(@tiles, :grab)).to eq(true), @term.text
    expect(@tiles.tiler.layout.panes).to include(:keyboard)
    @term.write("\t") # Tab: step entry
    expect(@term.wait_for(' STEP ')).to eq(true), @term.text
    expect(@term.wait_for('1=n1 2=n2 3=n4 4=n8 5=n16 6=n32 7=n64')).to eq(true), @term.text
    expect(@term.wait_for('next note n8')).to eq(true), @term.text
    # (a length key sets the notes that follow; notes typed within
    # StepEntry::CHORD of each other join as a chord, so pause between)
    %w[z 2 x c 4 v].each do |ch|
      @term.type(ch)
      @term.read_and_settle
      sleep MB::Sound::UI::Keyboard::StepEntry::CHORD + 0.02
    end
    expect(@term.text).to include('next note n8')
    @term.write("\r")
    expect(wait_until { @keyboard.clip }).to be_truthy, @term.text
    expect(@keyboard.clip.to_ruby).to eq('seq(C3, D3.n2, E3.n2, F3, key: :c).n8')
    expect(@tiles.tiler.layout.zoom).to be_nil # (z was a note, not NAV's zoom)
    expect(@tiles.mode_problems).to eq([])
  end

  it 'reads control characters given as Strings as their keys (Key.of("\\t") is Tab)' do
    k = MB::Term::Input::Key
    expect(k.of("\t").key).to eq(:tab)
    expect(k.of("\r").key).to eq(:enter)
    expect(k.of('z').key).to eq('z')
    kb = MB::Sound::UI::Keyboard.new(out: out, clock: -> { 0.0 })
    kb.key(k.of("\t"), 0.0)
    expect(kb.entry).to eq(:step)
  end

  it 'gives the REPL half of a 120-column :session (at least 60 columns), 40 at 80' do
    expect(MB::Sound::UI::Tiles.repl_min_cols(120)).to eq(60)
    expect(MB::Sound::UI::Tiles.repl_min_cols(80)).to eq(40)
    @tiles, @term = ui_tiles(:session, rows: 40, cols: 120)
    expect(@term.wait_for('t> ')).to eq(true)
    expect(@tiles.tiler.rects[:repl].w).to be >= 60
  end
end

require_relative '../../../../support/ui_helpers'

# Round 4's panes (ux-r4-panes): the clip matrix and its keys, the clip
# detail, racks with knobs to turn, buses with meters, the keyboard
# lighting MIDI input.  Panes draw from ui_fake_snapshot (feed contract
# data); keys return console lines (PaneKeys::Run) the screen runs.
RSpec.describe('UI round 4 panes', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:snap) { ui_fake_snapshot(rack_knobs: true) }

  def draw(name, snap, state = { title_in_rule: true }, w: 60, h: 8)
    grid = MB::Term::Cells.new(w, h)
    ui.panes.fetch(name).draw(ui::Canvas.new(grid, 0, 0, w, h), snap, state)
    grid.to_text(:none).lines.map(&:rstrip)
  end

  def key(name, state, action, *args) = ui.panes.fetch(name).key_action(action, state, *args)

  describe 'the clip matrix' do
    it 'draws tracks against scenes then other slots, with playing, queued (with a countdown), stop, and keep cells' do
      lines = draw(:clips, snap, w: 70)
      expect(lines[0]).to match(/\A\s+intro\s+▶drop\s+break\s+slots\z/)
      expect(lines[1]).to match(/\A▶drums\s+■\s+▶beat_a\s+fill\z/)
      expect(lines[2]).to include('▶bass_a', '◆bass_b 2.0', 'bass_1') # (queued for 17r, now 16.5r: 2 beats)
      expect(lines[3]).to match(/\A lead\s+■\s+hook\s+·\z/)
      expect(lines[4]).to include('▶chords', '◆■')
    end

    it 'moves a cursor in its mode and launches the cell, its scene, or a stop as console lines' do
      st = { title_in_rule: true, mode: true }
      draw(:clips, snap, st)
      expect(key(:clips, st, :launch)).to eq(ui::PaneKeys::Run['stop :drums', 'stop :drums']) # (intro has drums stopped)
      key(:clips, st, :move, 1, 1) # bass, drop
      expect(key(:clips, st, :launch).code).to eq('launch :bass, 0')
      key(:clips, st, :move, 1, 0)
      expect(key(:clips, st, :launch).code).to eq('launch :bass, 1')
      expect(key(:clips, st, :scene).code).to eq('go :break')
      key(:clips, st, :move, 1, 0) # past the scenes: bass's other slot
      expect(key(:clips, st, :launch).code).to eq('launch :bass, 2')
      expect(key(:clips, st, :scene)).to include('not a scene column')
      key(:clips, st, :move, 9, 9) # clamped to the last cell
      expect(st[:cursor]).to eq([3, 3])
      expect(key(:clips, st, :launch)).to include('nothing in this cell')
      key(:clips, st, :move_to, :first)
      expect(st[:cursor]).to eq([3, 0])
      expect(key(:clips, st, :stop).code).to eq('stop :pad')
    end

    # (ui-phase1-1, the plan's Phase 1 item 15: the tracks pane's keys here)
    it 'plays or stops the cell with Space, solos and mutes the track with s and m, and auditions the cell in CUE with a' do
      run = ui::PaneKeys::Run
      st = { title_in_rule: true, mode: true }
      draw(:clips, snap, st)
      key(:clips, st, :move, 1, 0) # drums, drop: beat_a plays
      expect(key(:clips, st, :play_stop)).to eq(run['stop :drums', 'stop :drums'])
      key(:clips, st, :move, 1, 0) # drums, break: fill
      expect(key(:clips, st, :play_stop).code).to eq('launch :drums, 1')
      expect(key(:clips, st, :solo)).to eq(run['solo :drums', 'drums soloed'])
      expect(key(:clips, st, :mute)).to eq(run['mute :drums', 'drums muted'])
      expect(key(:clips, st, :cue_cell)).to eq(run['cue :drums, 1', 'fill in CUE (the phones; a again: uncue, launch :drums takes it to MAIN)'])
      flags = snap.with(parts: snap.parts.map { |p| p.name == :drums ? p.with(muted: true, soloed: true) : p }.push(ui::PartLoad.new(name: :"drums/cue", kind: :player, state: :playing, load: 0.0)).freeze)
      draw(:clips, flags, st)
      expect(key(:clips, st, :solo).code).to eq('unsolo :drums')
      expect(key(:clips, st, :mute).code).to eq('unmute :drums')
      expect(key(:clips, st, :cue_cell)).to eq(run['uncue :drums', 'drums out of CUE'])
      key(:clips, st, :move, -9, 0) # intro: drums stopped there
      draw(:clips, snap, st)
      expect(key(:clips, st, :cue_cell)).to include('nothing in this cell to audition')
      expect(key(:clips, st, :play_stop).code).to eq('stop :drums') # (a ■ cell: Enter's stop)
      km = ui::Panes::Clips.mode_keymap.entries
      { [' ', []] => :play_stop, ['s', []] => :solo, ['m', []] => :mute, ['a', []] => :cue_cell, ['S', []] => :tweak }.each do |chord, action|
        expect(km.find { |b| b.chord == chord }&.action).to eq(action), chord.inspect
      end
    end

    it 'tweaks the track\'s clip with one key per edit, refusing tracks with nothing playing' do
      st = { title_in_rule: true, mode: true }
      draw(:clips, snap, st)
      key(:clips, st, :move, 0, 1) # bass
      codes = ui::Panes::Clips::EDITS.map { |k, _, _| key(:clips, st, :tweak, k).code }
      expect(codes).to eq(['tweak :bass, transpose: 1', 'tweak :bass, transpose: -1', 'tweak :bass, transpose: 12', 'tweak :bass, transpose: -12',
                           'tweak :bass, legato: 1.0', 'tweak :bass, swing: 0.6', 'tweak :bass, quantize: 1/16r', 'tweak :bass, :double',
                           'tweak :bass, :half', 'tweak :bass, :halftime', 'tweak :bass, :doubletime', 'tweak :bass, :reverse'])
      key(:clips, st, :move, 0, 1) # lead: stopped
      expect(key(:clips, st, :tweak, '+')).to eq(':lead plays no clip to tweak')
      expect(key(:clips, st, :undo).code).to eq('undo')
    end

    it 'binds every edit and cursor key in its mode keymap, and declares its jump letter' do
      km = ui::Panes::Clips.mode_keymap
      keys = km.entries.map { |b| b.chord[0].to_s }
      expect(keys).to include('up', 'down', 'left', 'right', 'enter', 'g', 'x', *ui::Panes::Clips::EDITS.map(&:first))
      expect(keys).not_to include('escape')
      expect(ui::Panes::Clips.jump).to eq('a')
      expect(ui::Panes::Racks.jump).to eq('r')
      expect(ui::Panes::Buses.jump).to eq('b')
    end

    it 'publishes the cursor\'s clip for the detail pane, which draws its notes as a roll with marks' do
      st = { title_in_rule: true, mode: true }
      draw(:clips, snap, st)
      key(:clips, st, :move, 1, 1)
      draw(:clips, snap, st)
      expect([ui::Panes::Clips.selected[0], ui::Panes::Clips.selected[1].name]).to eq([:bass, 'bass_a'])
      lines = draw(:clip, snap, h: 10)
      expect(lines[0]).to include('bass_a', '1 bar', 'loop', 'C2..C3', 'on bass', '8 notes')
      expect(lines[1]).to start_with('seq(C2, C2, G2')
      expect(lines.find { |l| l.start_with?('C3') }).to include('█')
      expect(lines.find { |l| l.start_with?('C2') }).to include('!') # (the accent)
      ui::Panes::Clips.selected = nil
      expect(draw(:clip, snap)[0]).to include('beat_a') # (the first playing clip)
      expect(draw(:clip, ui_fake_snapshot.with(slow: ui_fake_slow.with(matrix: nil)))[0]).to start_with('no clip selected')
    ensure
      ui::Panes::Clips.selected = nil
    end

    # clip-editor-2 (the maintainer's "Newest of a chain"): a clip and its
    # tweak versions are one cell among the other slots, showing what the
    # track plays or has queued, else the newest; the slots stay.
    it 'shows one cell per edit chain: the version playing or queued, else the newest' do
      m = snap.matrix
      bass = m.tracks.find { |t| t.name == :bass }
      v = ->(name, root, i) { bass.slots[0].with(name: name, key: name, history: [root, "transpose: #{i}"].freeze) }
      slots = [*bass.slots, v.('bass_a_v2', 'bass_a', 1), v.('bass_1_v2', 'bass_1', 1), v.('bass_a_v3', 'bass_a', 2), v.('bass_a_v4', 'bass_a', 3)].freeze
      folded = ->(**lane) { snap.with(slow: snap.slow.with(matrix: m.with(tracks: m.tracks.map { |t| t.name == :bass ? t.with(slots: slots, **lane) : t }.freeze))) }

      s1 = folded.()
      t = s1.matrix.tracks.find { |l| l.name == :bass }
      expect(ui::Panes::Clips.others(s1.matrix, t)).to eq([4, 6]) # (bass_1's chain, newest bass_1_v2, where bass_1 was; then bass_a's versions, newest v4)
      line = draw(:clips, s1, w: 90)[2]
      expect(line).to include('bass_1_v2', 'bass_a_v4')
      expect(line).not_to include('bass_a_v2', 'bass_a_v3', ' bass_1 ')
      st = { title_in_rule: true, mode: true }
      draw(:clips, s1, st, w: 90)
      key(:clips, st, :move, 4, 1)
      expect(key(:clips, st, :launch).code).to eq('launch :bass, 6')

      # A version playing (an undo back to v2) stands for the chain
      s2 = folded.(playing: 3, queued: [].freeze)
      t = s2.matrix.tracks.find { |l| l.name == :bass }
      expect(ui::Panes::Clips.others(s2.matrix, t)).to eq([4, 3])
      expect(draw(:clips, s2, w: 90)[2]).to include('▶bass_a_v2')
      s3 = folded.(queued: [ui::LaunchInfo.new(seq: 11, kind: :launch, slot: 5, lands: '18:1', pos: 17r)].freeze)
      t = s3.matrix.tracks.find { |l| l.name == :bass }
      expect(ui::Panes::Clips.others(s3.matrix, t)).to eq([4, 5])
    end

    it "shows a tweak version's lineage under its name (ux-r4b)" do
      ui::Panes::Clips.selected = nil
      lane = snap.matrix.tracks.find { |t| t.name == :bass }
      base = lane.slots[0]
      ui::Panes::Clips.selected = [:bass, base.with(name: 'bass_a_v3', key: 'bass_a_v3', history: ['bass_a', 'transpose: 2', ':reverse'].freeze)]
      lines = draw(:clip, snap, h: 10)
      expect(lines[0]).to start_with('bass_a_v3')
      expect(lines[1]).to eq('bass_a → transpose: 2 → :reverse')
    ensure
      ui::Panes::Clips.selected = nil
    end

    it 'marks a playing slot ▶ in its home column and ▷ where another scene would keep it playing (gesture-curves default :will_play)' do
      expect(ui::Panes::Clips.play_marks).to eq(:will_play)
      will = draw(:clips, snap, w: 70)
      expect(will[2].scan('▶bass_a').length).to eq(1)
      expect(will[2].scan('▷bass_a').length).to eq(1) # (intro: would keep it playing)
      expect(will[2].index('▷bass_a')).to be < will[2].index('▶bass_a')
      expect(will[2]).to include('◆bass_b 2.0')
    ensure
      ui::Panes::Clips.play_marks = nil
    end

    it 'marks a slot several scene columns give in every column with :all, only its home column with :current (ux-r4b item 5)' do
      ui::Panes::Clips.play_marks = :all
      all = draw(:clips, snap, w: 70)
      expect(all[2].scan('▶bass_a').length).to eq(2) # (intro and drop)
      ui::Panes::Clips.play_marks = :current
      home = draw(:clips, snap, w: 70)
      expect(home[2].scan('▶bass_a').length).to eq(1)
      expect(home[2].index('▶bass_a')).to eq(all[2].rindex('▶bass_a')) # (drop: the current scene)
      expect(ui::Panes::Clips.home_column(snap.matrix, snap.matrix.tracks.find { |t| t.name == :bass }, 0)).to eq(1)
    ensure
      ui::Panes::Clips.play_marks = nil
    end

    it 'says how to make tracks when there are none' do
      expect(draw(:clips, ui_fake_snapshot.with(slow: ui_fake_slow.with(matrix: nil)))[0]).to start_with('no tracks yet')
    end
  end

  describe 'racks' do
    it 'draws each instance with its kind, typed ports, latency, and knobs as rows' do
      lines = draw(:racks, snap, w: 50)
      expect(lines[0]).to eq('bass/dub  effect  lat 72 smp')
      expect(lines[1]).to eq('  in sig:audio side:audio?  out audio')
      expect(lines[2]).to match(/\A  space\s+█+.*0\.60 0\.\.1\z/)
      expect(lines[3]).to match(/\A  tone\s+█+.*1800 Hz 600\.\.8000 exp\z/)
      expect(draw(:racks, ui_fake_snapshot.with(slow: ui_fake_slow.with(racks: [].freeze)))[0]).to start_with('no racks')
    end

    it 'picks knobs and turns them by position steps (Shift: fine): live previews, one commit per held gesture' do
      now = 100.0
      ui::Panes::Racks.clock = -> { now }
      pk = ui::PaneKeys
      st = { title_in_rule: true, mode: true }
      draw(:racks, snap, st)
      pane = ui.panes.fetch(:racks)
      # A press: a live preview, the commit once GAP has passed
      expect(key(:racks, st, :turn, 0.02)).to eq([pk::Preview[:"bass/dub/space", 0.62]])
      expect(pane.key_wait(st)).to be_within(1e-9).of(ui::TurnGesture::GAP)
      expect(pane.key_tick(st)).to be_nil
      now += ui::TurnGesture::GAP
      expect(pane.key_tick(st)).to eq(pk::Commit[:"bass/dub/space", 'bass/dub/space 0.62'])
      pane.lines_ran(st)
      expect(pane.key_wait(st)).to be_nil
      # A held key: repeats 40 ms apart after a 0.5 s delay, each a preview, one commit
      now += 1
      previews = [key(:racks, st, :turn, 0.02)]
      now += 0.5
      10.times { previews << key(:racks, st, :turn, 0.02); expect(pane.key_tick(st)).to be_nil; now += 0.04 }
      expect(previews.map { |p| p[0].value }).to eq((1..11).map { |i| (0.6 + 0.02 * i).round(2) })
      expect(draw(:racks, snap, st, w: 50)[2]).to include('0.82 0..1')
      now += ui::TurnGesture::GAP
      expect(pane.key_tick(st)).to eq(pk::Commit[:"bass/dub/space", 'bass/dub/space 0.82 (0.86 s held)'])
      pane.lines_ran(st)
      # Another key goes out first: picking commits a gesture, reset adds its own line
      key(:racks, st, :pick, 1)
      key(:racks, st, :turn, -0.002)
      out = key(:racks, st, :reset)
      expect(out[0]).to be_a(pk::Commit)
      expect(out[0].knob).to eq(:"bass/dub/tone")
      expect(out[1]).to eq(pk::Turn['turn :"bass/dub/tone", 2400', 'bass/dub/tone 2400'])
      pane.lines_ran(st)
      key(:racks, st, :pick, 5) # (clamped)
      expect(key(:racks, st, :turn, 1.0)).to eq([pk::Preview[:"bass/dub/tone", 8000.0, 'bass/dub/tone 8000, the end of its range']])
      expect(key(:racks, st, :pick, -1)).to eq([pk::Commit[:"bass/dub/tone", 'bass/dub/tone 8000']])
      expect(key(:racks, { snap: ui_fake_snapshot }, :turn, 0.1)).to include('no knob')
    ensure
      ui::Panes::Racks.clock = nil
    end

    it 'types a knob\'s value with Enter (the knobs pane\'s prompt): one turn line, a refused value\'s words' do
      pk = ui::PaneKeys
      st = { mode: true }
      draw(:racks, snap, st)
      key(:racks, st, :pick, 1)
      expect(key(:racks, st, :ask)).to eq([pk::Ask['turn :"bass/dub/tone", ', 1800, :typed, select: true]])
      expect(key(:racks, st, :typed, '3000.hz')).to eq(pk::Turn['turn :"bass/dub/tone", 3000.hz', 'bass/dub/tone 3000.hz'])
      expect(key(:racks, st, :typed, '3000.hzz')).to match(/numbers have no \.hzz \(did you mean \.hz\?\)/)
      expect(key(:racks, st, :typed, '  ')).to eq('nothing typed')
      expect(key(:racks, { snap: ui_fake_snapshot.with(slow: ui_fake_slow.with(racks: [].freeze)) }, :ask)).to include('no knob')
      expect(ui::Panes::Racks.mode_keymap.entries.map { |b| [b.chord[0], b.action] }).to include([:enter, :ask])
    end
  end

  describe 'buses' do
    it 'shows each bus with input and output meters and what feeds it: routed whole (to:) or by a send level with its meter' do
      lines = draw(:buses, snap, w: 60, h: 6)
      expect(lines[0]).to start_with('● verb').and include('→ master', 'reverb(:hall)')
      expect(lines[1]).to match(/in █.*-14\.0 out █.*-12\.5\z/)
      expect(lines[2]).to match(/\A ← pad\s+-12\.0 dB █.*-20\.0\z/)
      expect(lines[3]).to start_with('● drums')
      expect(lines[5]).to match(/\A ← drums\s+to:\z/)
      expect(ui.panes[:buses].needs).to eq([:buses])
    end

    it 'leaves the meter rows out until the feed sends levels, and follows send levels given as knobs' do
      s = ui_fake_snapshot.with(bus_levels: nil, send_levels: nil, slow: ui_fake_slow.with(routes: { pad: { to: :master, send: { verb: :wet } } }.freeze))
      lines = draw(:buses, s, w: 60, h: 4)
      expect(lines[1]).to match(/\A ← pad\s+follows wet\z/)
    end
  end

  describe 'the keyboard' do
    it 'lights notes from the MIDI input (not its own keys) and names their chord' do
      kb = ui::Keyboard.new(out: UIHelpers::NullKeyboardOut.new)
      base = kb.view.base
      notes = [0, 4, 7].map { |d| ui::HeldNote.new(note: base + 12 + d, velocity: 100, channel: 0, source: :input, input: nil, frame: 0, pos: 0r) } +
              [ui::HeldNote.new(note: base + 2, velocity: 90, channel: 0, source: :keyboard, input: nil, frame: 0, pos: 0r)]
      s = ui_fake_snapshot.with(notes: notes.freeze)
      expect(ui::Panes::Keyboard.input_fills(s, base)).to eq({ 12 => [100, :input], 16 => [100, :input], 19 => [100, :input] })
      text = draw(:keyboard, s, { keyboard: kb, title_in_rule: true }, w: 120, h: 12).join("\n")
      expect(text).to match(/input C4 E4 G4\s+C\b/)
      # Pressed vs sounding once a scale transform reports what sounds
      sounding = [ui::HeldNote.new(note: base + 13, velocity: 100, channel: 0, source: :input, input: nil, frame: 0, pos: 0r)].freeze
      s2 = ui_fake_snapshot.with(notes: notes.first(1).freeze, sounding: sounding)
      expect(ui::Panes::Keyboard.input_fills(s2, base)).to eq({ 12 => [100, :pressed], 13 => [100, :input] })
    end
  end

  describe 'with a real Session (Poll, the feed, the console lines the keys run)' do
    before do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    end

    after do
      @poll&.close
      @session&.close
      MB::Sound.rewind # the Session runs on the shared transport (spec/support/transport_guard.rb)
    end

    # (#live_snap takes after a few untaken buffers, which every-buffer
    # snapshots, on by default since ui-looks-1, would answer with the
    # capture pending since the first of them; a painter takes every frame)
    around do |ex|
      old = ui::Feed.every_buffer
      ui::Feed.every_buffer = false
      ex.run
    ensure
      ui::Feed.every_buffer = old
    end

    # A Snapshot of the session now (the feed's per-buffer data with Poll's
    # Slow), as the painter would see it.
    def live_snap
      @poll ||= ui::Poll.new(@session)
      feed = (@feed ||= ui::Feed.new.tap { |f| f.needs = [:buses]; @session.ui_feed = f })
      4.times { @session.process_buffer }
      slow, refs = @poll.call
      feed.knob_refs = refs
      feed.slow = slow
      feed.take
      @session.process_buffer
      s = feed.take
      s.with(slow: slow)
    end

    def run(r) = ui.run_line(r.code, @session)

    it 'launches, tweaks, goes to scenes, stops, and turns rack knobs from pane keys, journaled and undoable, the matrix following' do
      MB::Sound::Session.with_context(session: @session) do
        arr = @session.arrangement
        bass_a = MB::Sound.seq(MB::Sound::C2, MB::Sound::G2).n8.loop.named(:bass_a)
        bass_b = MB::Sound.seq(MB::Sound::F2, MB::Sound::C3).n8.loop.named(:bass_b)
        arr.track(:bass, q: :beat) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env } }
        arr.scene(:a, bass: bass_a)
        arr.scene(:b, bass: bass_b)
        @session.bus(:verb) { |sig| sig * 0.5 }
        @session.route(:bass, send: { verb: 0.5 })
        MB::Sound.instance_eval do
          arack(:dub) { |sig| sig * knob(:space, 0.35) }
          bg :drone, 110.hz.saw.at(-30.db).then(&rack(:dub))
        end

        st = { title_in_rule: true, mode: true }
        s = live_snap
        expect(draw(:clips, s, st, w: 60)[0]).to match(/\A\s+a\s+b\z/)
        # Enter on (bass, b): launch :bass, 1
        key(:clips, st, :move, 1, 0)
        r = key(:clips, st, :launch)
        expect(r.code).to eq('launch :bass, 1')
        run(r)
        s = live_snap
        30.times { @session.process_buffer } # (to the beat)
        s = live_snap
        expect(s.matrix.tracks.first.playing).to eq(1)
        expect(draw(:clips, s, st, w: 60)[1]).to include('▶bass_b')
        # A tweak: a new slot, playing
        run(key(:clips, st, :tweak, '>'))
        30.times { @session.process_buffer } # (to the beat)
        s = live_snap
        lane = s.matrix.tracks.first
        expect(lane.slots.length).to eq(3)
        expect(lane.slots[lane.playing].events.map(&:note)).to eq([MB::Sound::F3.number, MB::Sound::C4.number])
        draw(:clips, s, st, w: 60)
        expect(draw(:clip, s, h: 8)[0]).to include('bass_b')
        # The scene key and the stop key
        expect(run(key(:clips, st, :scene))).to respond_to(:lands)
        expect(run(key(:clips, st, :stop))).to respond_to(:lands)
        kinds = @session.journal.changes.map(&:kind)
        expect(kinds).to include(:scene, :stop)

        # Racks: the knob, turned
        rk = { title_in_rule: true, mode: true }
        lines = draw(:racks, s, rk, w: 50)
        expect(lines.join("\n")).to include('dub', 'space')
        prev = key(:racks, rk, :turn, 0.1)[0]
        @session.preview_turn(prev.knob, prev.value) # (as Tiles#pane_result does)
        sleep ui::TurnGesture::GAP
        c = ui.panes.fetch(:racks).key_tick(rk)
        line = @session.gesture_line(c.knob)
        expect(line).to match(/\Aturn :"(drone\/)?dub\/space", 0\.45\z/)
        ui.run_line(line, @session)
        ui.panes.fetch(:racks).lines_ran(rk)
        4.times { @session.process_buffer }
        expect(@session.knobs.values.find { |k| k.name.to_s.end_with?('dub/space') }.value).to be_within(1e-9).of(0.45)

        # Buses: a meter of the send
        expect(draw(:buses, live_snap, w: 60, h: 6).join("\n")).to include('verb', '← bass')
      end
    end

    it 'launches a clip from the keyboard: NAV, a (the matrix, in its mode), Right, Enter, the line printed in the console' do
      MB::Sound::Session.with_context(session: @session) do
        arr = @session.arrangement
        arr.track(:bass, q: :beat) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env } }
        arr.scene(:a, bass: MB::Sound.seq(MB::Sound::C2, MB::Sound::G2).n8.loop.named(:bass_a))
        arr.scene(:b, bass: MB::Sound.seq(MB::Sound::F2, MB::Sound::C3).n8.loop.named(:bass_b))
      end
      @tiles, @term = ui_tiles(:tiles, rows: 40, cols: 120, session: @session)
      stop = false
      pump = Thread.new { until stop; @session.process_buffer; sleep 0.005; end }
      expect(@term.wait_for('t> ')).to eq(true)
      @tiles.show(:clips, at: :queue)
      expect(@term.wait_for('bass_b')).to eq(true), @term.text
      @term.write("\x1d")
      expect(@term.wait_for(' NAV ')).to eq(true)
      @term.type('a')
      expect(wait_until { @tiles.router.mode == :pane && @tiles.tiler.focus == :clips }).to eq(true)
      @term.write("\e[C")
      sleep 0.1
      @term.write("\r")
      expect(@term.wait_for('launch :bass, 1')).to eq(true), @term.text
      expect(wait_until { @session.journal.changes.any? { |e| e.status == :landed && e.subject.to_s.include?('bass') } }).to eq(true)
      expect(@term.wait_for('▶bass_b')).to eq(true), @term.text
      expect(@tiles.mode_problems).to eq([])
    ensure
      stop = true
      pump&.join
      @tiles&.stop
      @term&.close
    end
  end

  describe 'a held arrow in the racks pane (ux-r4b)' do
    after do
      @tiles&.stop
      @term&.close
      @session&.close
      MB::Sound.rewind
    end

    it 'sweeps the knob live while the arrow is held, then journals one line for the gesture' do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      MB::Sound::Session.with_context(session: @session) do
        MB::Sound.instance_eval do
          arack(:dub) { |sig| sig * knob(:space, 0.3) }
          bg :drone, 110.hz.saw.at(-30.db).then(&rack(:dub))
        end
        4.times { @session.process_buffer }
      end
      @tiles, @term = ui_tiles(:tiles, rows: 40, cols: 120, session: @session)
      stop = false
      pump = Thread.new { until stop; @session.process_buffer; sleep 0.005; end }
      expect(@term.wait_for('t> ')).to eq(true)
      @tiles.show(:racks, at: :queue)
      expect(@term.wait_for(/space .*0\.30 0\.\.1/)).to eq(true), @term.text
      expect(wait_until { @session.knobs.keys.any? { |k| k.to_s.end_with?('dub/space') } }).to eq(true)
      @term.write("\x1d")
      expect(@term.wait_for(' NAV ')).to eq(true)
      @term.type('r')
      expect(wait_until { @tiles.router.mode == :pane && @tiles.tiler.focus == :racks }).to eq(true)
      turns = -> { @session.journal.changes.count { |e| e.kind == :turn } }
      before = turns.call
      repl = @tiles.send(:repl_lines)
      # A held Right: a press, then repeats 40 ms apart
      @term.write("\e[C")
      sleep 0.3
      8.times { @term.write("\e[C"); sleep 0.04 }
      expect(turns.call).to eq(before) # (nothing journaled until the keys stop)
      sp = @session.knobs.values.find { |k| k.name.to_s.end_with?('dub/space') }
      expect(wait_until { sp.value > 0.4 }).to eq(true) # (but the knob moved, heard while held)
      # (the fitted keyframes, gesture-curves, as the pane's one turn line,
      # not in the REPL pane: inspector-headers-1, the maintainer's "Too
      # much noise in the repl")
      expect(@term.wait_for(/│turn :"(drone\/)?dub\/space", 0 => 0\.32, /, timeout: 3)).to eq(true), @term.text
      expect(@tiles.instance_variable_get(:@states)[:racks][:turn_line]).to match(/\Aturn :"(drone\/)?dub\/space", 0 => 0\.32, \S+ => 0\.3\d/)
      expect(@term.text).to include("dub/space 0.48 (")
      expect(wait_until { turns.call == before + 1 }).to eq(true)
      sleep ui::TurnGesture::GAP + 0.1
      expect(turns.call).to eq(before + 1)
      expect(@tiles.send(:repl_lines)).to eq(repl), @term.text
      expect(@tiles.mode_problems).to eq([])
    ensure
      stop = true
      pump&.join
    end
  end

  describe 'running a pane key\'s line on the screen' do
    after do
      @tiles&.stop
      @term&.close
      @session&.close
    end

    it 'runs it through UI.run_line in the screen\'s session (journaled), prints the Ruby in the REPL pane, and flashes its note' do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @session.knob(:space, 0.2)
      @tiles, @term = ui_tiles(:tiles, rows: 30, cols: 100, session: @session)
      expect(@term.wait_for('t> ')).to eq(true)
      @tiles.send(:run_pane_line, ui::PaneKeys::Run['turn :space, 0.7', 'space 0.7'])
      # (the flash first, on the status row, then the REPL pane's rows:
      # Reline's reading thread prints those after the call returns, so
      # the flash, which says "turn :space, 0.7" too, may be painted first;
      # waiting for that text alone matched the flash under load)
      expect(@term.wait_for(/space 0\.7  \(turn :space, 0\.7\)/)).to eq(true), @term.text
      expect(@term.wait_for(/^# space 0\.7 .*\n^turn :space, 0\.7 /)).to eq(true), @term.text
      expect(@session.journal.changes.map(&:kind)).to include(:turn)
      @tiles.send(:run_pane_line, ui::PaneKeys::Run['turn :nope_not_a_knob, 1', 'nope'])
      expect(@term.wait_for(/^ArgumentError/)).to eq(true), @term.text
    end

    # (ux-notes-1, the maintainer's note: "Something printed a bunch of knob
    # history to the pry console": a long held key's gesture line)
    it 'prints a long gesture line shortened, while the whole line runs and is journaled' do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @session.knob(:space, 0.2)
      frames = (0...80).map { |i| "(#{i}/10r).seconds => #{(i % 50) / 50.0}" }
      line = "turn :space, #{frames.join(', ')}, curve: :linear"
      @tiles, @term = ui_tiles(:tiles, rows: 30, cols: 100, session: @session)
      expect(@term.wait_for('t> ')).to eq(true)
      @tiles.send(:run_pane_line, ui::PaneKeys::Run[line, 'space 0.58 (7.90 s held)'])
      expect(@term.wait_for('77 more keyframes')).to eq(true), @term.text
      expect(@term.text).to include('the whole line ran')
      expect(@term.text).not_to include('(40/10r)')
      turns = @session.journal.changes.select { |c| c.kind == :turn }
      expect(turns.length).to eq(1)
    end

    # (ui-phase1-1: the tracks pane's s, m, Space in the clip matrix)
    it 'solos, mutes, and stops the cursor\'s track of a playing demo from the clip matrix' do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      expect { MB::Sound::Session.with_context(session: @session) { MB::Sound.demo(:night_bus); MB::Sound.go(:groove, on: :now) } }.to output(/night_bus/).to_stdout
      8.times { @session.process_buffer }
      @tiles, @term = ui_tiles(:session, rows: 60, cols: 236, session: @session)
      stop = false
      pump = Thread.new { until stop; @session.process_buffer; sleep 0.004; end }
      @tiles.enter(:clips)
      st = @tiles.instance_variable_get(:@states)[:clips]
      expect(wait_until { st[:snap]&.matrix&.tracks&.any? && @tiles.router.mode == :pane }).to eq(true)
      name = st[:snap].matrix.tracks[0].name
      kinds = -> { @session.journal.changes.select { |e| e.subject == name }.map(&:kind) }
      @term.type('s')
      expect(wait_until { kinds.().include?(:solo) }).to eq(true)
      @term.type('m')
      expect(wait_until { kinds.().include?(:mute) }).to eq(true)
      @term.write(' ')
      expect(wait_until { (kinds.() & %i[stop swap]).any? }).to eq(true), kinds.().inspect # (a launch of the cell is a swap)
      expect(@tiles.mode_problems).to eq([])
    ensure
      stop = true
      pump&.join
      MB::Sound.rewind
    end
  end

  describe 'UI::Tiles.shown_code' do
    let(:frames) { (0...30).map { |i| "(#{i}/10r).seconds => #{i / 30.0}" } }

    it 'keeps short lines whole' do
      expect(ui::Tiles.shown_code('turn :cut, 0 => 300.hz, 1.n8 => 900.hz')).to eq('turn :cut, 0 => 300.hz, 1.n8 => 900.hz')
    end

    it 'keeps the first two and the last keyframe of a long keyframe line, its options, and counts the rest' do
      short = ui::Tiles.shown_code("turn :\"bowl/wave1\", #{frames.join(', ')}, curve: :linear")
      expect(short).to eq("turn :\"bowl/wave1\", #{frames[0]}, #{frames[1]}, … 27 more keyframes …, #{frames[29]}, curve: :linear")
      expect(short.length).to be <= ui::Tiles::SHOWN_CODE_MAX
    end

    it 'cuts any other long line' do
      short = ui::Tiles.shown_code("bg :x, #{'1 + ' * 100}1")
      expect(short.length).to eq(ui::Tiles::SHOWN_CODE_MAX + 2)
      expect(short).to end_with(' …')
    end
  end
end

RSpec.describe(MB::Sound::Form) do
  # 120 BPM at 48kHz: one bar (a whole note) is 96000 frames
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:null_output) { MB::Sound::NullOutput.new(channels: 1, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: null_output, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true) }
  let(:set) { session.arrangement }
  let(:bar) { 96000 }

  after { session.close }

  # Runs the block with +session+ as the current session.
  def within(&block)
    MB::Sound::Session.with_context(session: session, &block)
  end

  def run(frames)
    SpecBuffers.join(Array.new(frames / 800) { session.process_buffer[0].dup })
  end

  def run_bars(n)
    run(n * bar)
  end

  # Runs until timeline position +pos+ (whole notes).
  def run_to(pos)
    session.process_buffer while transport.position < pos
  end

  # Lets realtime session +s+ (on a virtual-clock NullOutput) render
  # +seconds+ more audio.  Internal.wait_audio waits for blocks handed to
  # the scheduler thread before it lets audio through (fixes-26): under
  # load that thread began a form's start block after 50 ms of audio had
  # carried the timeline past its bar ("LateChange: scene :a for 2:1 would
  # land 24 ms late", fixes-25), which wall time would not have done.
  def step_audio(s, seconds)
    MB::Sound::Internal.wait_audio(s, seconds)
  end

  # [sample index, value] where +data+ changes.
  def changes(data)
    data.to_a.each_with_index.select { |v, i| i == 0 || v != data[i - 1] }.map { |v, i| [i, v.round(3)] }
  end

  # A one-note-per-bar looping clip of note number +n+.
  def note(n)
    MB::Sound.seq(n).n1.loop
  end

  # Tracks whose output is the note number playing, and a scene per section.
  def setup_scenes(*names, numbers: nil)
    set.track(:x) { |c| c.notes.number }
    names.each_with_index do |n, i|
      set.scene(n, x: note((numbers || [])[i] || 48 + 2 * i))
    end
  end

  def flow(seed: 1, **opts, &block)
    within { MB::Sound.flow(seed: seed, on: :now, **opts, &block) }
  end

  describe 'builder' do
    let(:form) {
      described_class.build do
        fill :big, every: 16
        fill :small, every: 4, length: 1.beat, layer: true
        intro  4.bars
        label  :top
        verse  8.bars, times: 2
        chorus 8, fill: :roll
        repeat 2 do
          verse
          chorus times: 2
        end
        drop   16.bars, fill: [:riser, 4.bars], scene: :peak, fade: 1/4r
        pick   chorus: 3, drop: 1
        goto   :top, times: 1
        outro  6.beats
      end
    }

    it 'declares sections on their first call and plays them again with bare calls' do
      expect(form.sections.keys).to eq([:intro, :verse, :chorus, :drop, :outro])
      # Straight through: gotos not taken, the first option of each pick
      expect(form.steps.map(&:first)).to eq([:intro, :verse, :chorus, :verse, :chorus, :verse, :chorus, :drop, :chorus, :outro])
      expect(form.steps.map(&:last)).to eq([1, 2, 1, 2, 2, 2, 2, 1, 1, 1])
      expect(form.labels.keys).to eq([:top])
      expect(form.order.map(&:class).last(4)).to eq([MB::Sound::Form::Play, MB::Sound::Form::Pick, MB::Sound::Form::Goto, MB::Sound::Form::Play])
      expect(form.sections[:drop].fill.names).to eq([:riser])
      expect(form.sections[:drop].fill.length).to eq(4.bars)
      expect(form.sections[:drop].scene).to eq(:peak)
      expect(form.phrase_fills.map(&:name)).to eq([:big, :small])
    end

    it 'prints itself back as Ruby that builds an equal form' do
      code = form.to_ruby
      expect(code).to start_with("flow do\n  fill :big, every: 16\n  fill :small, every: 4, length: 1.beat, layer: true\n  intro 4.bars\n")
      expect(code).to include("  label :top\n  verse 8.bars, times: 2\n")
      expect(code).to include("  repeat 2 do\n    verse\n    chorus times: 2\n  end")
      expect(code).to include('drop 16.bars, fill: [:riser, 4.bars], scene: :peak, fade: 1/4r')
      expect(code).to end_with("  pick chorus: 3, drop: 1\n  goto :top, times: 1\n  outro 6.beats\nend")

      rebuilt = eval(code.sub(/\Aflow /, 'MB::Sound::Form.build '), binding, __FILE__, __LINE__) # rubocop:disable Security/Eval
      expect(rebuilt).to eq(form)
      expect(rebuilt.to_ruby).to eq(code)
      expect(form.inspect).to include(code)
    end

    it 'suggests section names for typos (did_you_mean style)' do
      expect {
        described_class.build do
          verse 8.bars
          vrese
        end
      }.to raise_error(NoMethodError, /undefined section 'vrese'.*Did you mean\?\s+verse/m)
    end

    # (fixes-20, a song writer's `flow { scenes.each { |n, b| send(n, b) } }`,
    # which took send as a section name)
    it 'builds the same form from data, or from send with names held in variables' do
      written = described_class.build { dawn 8; day 16, times: 2; dusk 8.bars, fill: :roll; dawn }
      data = described_class.build(&described_class.data_block([[:dawn, 8], [:day, 16, { times: 2 }], [:dusk, 8.bars, { fill: :roll }], [:dawn]]))
      expect(data).to eq(written)
      expect(data.to_ruby).to eq(written.to_ruby)
      scenes = { dawn: 8, day: 16 }
      expect(described_class.build { scenes.each { |n, b| send(n, b) } }).to eq(described_class.build { dawn 8; day 16 })
      expect(described_class.build { scenes.each { |n, b| public_send(n, b) } }).to eq(described_class.build(&described_class.data_block(scenes)))
      expect(described_class.build(&described_class.data_block({ dawn: [8, { times: 2 }], day: 16.bars }))).to eq(described_class.build { dawn 8, times: 2; day 16.bars })

      expect { described_class.data_block([[:dawn, 'x']]) }.to raise_error(ArgumentError, /dawn: lengths are Durations/)
      expect { described_class.data_block([['dawn', 8]]) }.to raise_error(ArgumentError, /steps are \[name, length\]/)
      expect { described_class.data_block([[:goto, 8]]) }.to raise_error(ArgumentError, /:goto is a flow step, not a section name/)
      expect { described_class.data_block([]) }.to raise_error(ArgumentError, /at least one section/)
    end

    it 'plays sections given as data with flow, as the block would' do
      setup_scenes(:dawn, :day)
      f = within { MB::Sound.flow([[:dawn, 1], [:day, 1]], seed: 1, on: :now) }
      expect(f).to eq(described_class.build { dawn 1; day 1 })
      out = run_bars(2)
      expect(changes(out).map(&:last)).to eq([48.0, 50.0])
      expect { within { MB::Sound.flow([[:dawn, 1]], on: :now) { dawn 1 } } }.to raise_error(ArgumentError, /data or a block, not both/)
    end

    it 'raises for a bare unknown name, a second declaration, and bad options' do
      expect { described_class.build { verse } }.to raise_error(NoMethodError, /give its length the first time/)
      expect { described_class.build { verse 8.bars; verse 4.bars, fill: :x } }.to raise_error(ArgumentError, /already declared with other fill:.*own name/)
      expect { described_class.build { verse 8.bars; verse fill: :x } }.to raise_error(ArgumentError, /only takes times:/)
      expect { described_class.build { verse 8.bars, then: :end } }.to raise_error(ArgumentError, /unknown options :then/)
      expect { described_class.build { verse 8.bars, fil: :x } }.to raise_error(ArgumentError, /unknown options :fil.*Did you mean\?\s+:fill/m)
      expect { described_class.build { verse 8.bars, next: :chorus } }.to raise_error(ArgumentError, /no longer take next:.*goto :label.*pick/)
      expect { described_class.build { verse 'x' } }.to raise_error(NoMethodError, /must be a length/)
    end

    describe 'per-occurrence lengths (G4)' do
      let(:form) {
        described_class.build do
          chorus 16, fill: :roll
          verse  8
          chorus 8
          chorus 16, times: 2
          pick do |p|
            p.option(1) { verse 4 }
            p.option(1) { chorus }
          end
        end
      }

      it 'plays a section again for another length, keeping its other options' do
        expect(form.plays).to eq([[:chorus, 1, 16], [:verse, 1, 8], [:chorus, 1, 8], [:chorus, 2, 16], [:verse, 1, 4]])
        expect(form.steps).to eq([[:chorus, 1], [:verse, 1], [:chorus, 1], [:chorus, 2], [:verse, 1]])
        expect(form.bars).to eq(16 + 8 + 8 + 32 + 4)
        expect(form.sections[:chorus].length).to eq(16)
        expect(form.sections[:chorus].fill.names).to eq([:roll])
        expect(form.order[2]).to eq(MB::Sound::Form::Play.new(name: :chorus, times: nil, length: 8))
      end

      it 'prints and rebuilds the lengths (Form#to_ruby round trip)' do
        expect(form.to_ruby).to eq(<<~RUBY.chomp)
          flow do
            chorus 16, fill: :roll
            verse 8
            chorus 8
            chorus times: 2
            pick do |p|
              p.option(1) { verse 4 }
              p.option(1) { chorus }
            end
          end
        RUBY
        again = MB::Sound.module_eval(form.to_ruby.sub('flow do', 'MB::Sound::Form.build do'))
        expect(again).to eq(form)
        expect(again.plays).to eq(form.plays)
      end

      it 'keeps Durations and bar counts apart (8 bars is not 8.bars)' do
        f = described_class.build { a 8; a 8.bars }
        expect(f.plays.map(&:last)).to eq([8, 8.bars])
        expect(f.to_ruby).to eq("flow do\n  a 8\n  a 8.bars\nend")
      end

      it 'refuses other options that differ from the declaration' do
        expect { described_class.build { drop 16, fill: :riser; drop 8, fill: :riser } }.not_to raise_error
        expect { described_class.build { drop 16, scene: :x; drop 8, scene: :y } }.to raise_error(ArgumentError, /already declared with other scene:/)
        expect { described_class.build { drop 16; drop 'x' } }.to raise_error(ArgumentError, /first argument must be a length/)
      end

      it 'scales play lengths with the section lengths (Genre.scale_form)' do
        short = MB::Sound::Genre.scale_form(form, 4)
        expect(short.plays.map(&:last)).to eq([4, 2, 2, 4, 1])
        expect(short.sections[:chorus].fill.length).to eq(1)
      end

      it 'plays each pass for its own length' do
        setup_scenes(:a, :b)
        t = MB::Sound::Take.new(session: session)
        flow do
          a 2
          b 1
          a 1
          b
        end
        data = run_bars(5)
        expect(changes(data).first(4)).to eq([[0, 48], [2 * bar, 50], [3 * bar, 48], [4 * bar, 50]])
        expect(set.playback.played).to eq([[:a, 2], [:b, 1], [:a, 1], [:b, 1]])
        expect(t.form.to_ruby).to eq("flow do\n  a 2\n  b 1\n  a 1\n  b\nend")
      end
    end

    it 'treats verse 8.bars * 2 as one 16-bar verse (the documented trap)' do
      f = described_class.build { verse 8.bars * 2 }
      expect(f.steps).to eq([[:verse, 1]])
      expect(f.sections[:verse].length).to eq(16.bars)
    end

    it 'plays sections declared outside the flow with bare calls' do
      set.section(:verse, 8.bars, fill: :roll)
      set.section(:bridge, 2)
      f = set.build_form do
        verse
        chorus 4
        pick :bridge, :chorus
      end
      expect(f.steps.map(&:first)).to eq([:verse, :chorus, :bridge])
      expect(f.sections[:verse].fill.names).to eq([:roll])
      expect { set.section(:x, 1, next: :y) }.to raise_error(ArgumentError, /no longer take next:/)
      expect { set.section(:x, 1, fade_in: 1) }.to raise_error(ArgumentError, /unknown options :fade_in.*Did you mean\?\s+:fade/m)
    end

    it 'builds picks from names, weights, and blocks of options, and prints each back' do
      f = described_class.build do
        a 1
        b 2
        pick :a, :b
        pick a: 2, b: 1/2r
        pick do |p|
          p.option(3) { }
          p.option { c 4, times: 2; a }
          p.option(1/3r) { b times: 3 }
        end
        pick d: 1, a: 1 # d is declared later: printed as a block that declares it
        d 1
      end
      code = f.to_ruby
      expect(code).to include("  pick :a, :b\n  pick a: 2, b: 1/2r\n")
      expect(code).to include("  pick do |p|\n    p.option(3) { }\n    p.option(1) do\n      c 4, times: 2\n      a\n    end\n    p.option(1/3r) { b times: 3 }\n  end\n")
      expect(code).to include("    p.option(1) { d 1 }\n    p.option(1) { a }\n  end\n  d\nend")
      expect(eval(code.sub(/\Aflow /, 'MB::Sound::Form.build '))).to eq(f) # rubocop:disable Security/Eval
      expect(f.steps.map(&:first)).to eq([:a, :b, :a, :a, :d, :d])
    end

    it 'builds labels and gotos (a label, weighted labels, a Proc) and checks them' do
      f = described_class.build do
        label :top
        a 1
        goto :top, times: 2
        goto top: 3, out: 1
        label :out
        goto ->(st) { st.plays(:a) > 1 ? nil : :top }
        b 1
      end
      code = f.to_ruby
      expect(code).to include("  goto :top, times: 2\n  goto top: 3, out: 1\n  label :out\n  goto ->(f) { nil } # a Proc from #{__FILE__}:")
      expect(f.labels).to eq({ top: 0, out: 4 })

      expect { described_class.build { a 1; label :x; label :x } }.to raise_error(ArgumentError, /label :x appears more than once/)
      expect { described_class.build { repeat(2) { label :x; a 1 } } }.to raise_error(ArgumentError, /inside repeat/)
      expect { described_class.build { a 1; label :a } }.to raise_error(ArgumentError, /also a section name/)
      expect { described_class.build { label :top; a 1; goto :tpo } }.to raise_error(ArgumentError, /no label :tpo/)
      expect { described_class.build { label :top; a 1; goto :a } }.to raise_error(ArgumentError, /:a is a section; put `label :a_top`/)
      expect { described_class.build { a 1; label :top; goto :top } }.to raise_error(ArgumentError, /loop forever/)
      expect { described_class.build { label :top; a 1; goto :top, times: 0 } }.to raise_error(ArgumentError, /times: must be a positive Integer/)
      expect { described_class.build { label :top; a 1; goto } }.to raise_error(ArgumentError, /goto needs a label/)
      expect { described_class.build { a 1; pick chrous: 1 } }.to raise_error(ArgumentError, /No section :chrous.*declare it/m)
      expect { described_class.build { a 1; lable :x } }.to raise_error(NoMethodError, /Did you mean\?\s+label/)
    end

    it 'keeps section names away from console methods' do
      f = described_class.build do
        play 4      # a Pry command and an MB::Sound method
        stop 4
        go 2
        bar 1
      end
      expect(f.sections.keys).to eq([:play, :stop, :go, :bar])
    end

    it 'sums its length' do
      expect(form.bars).to eq(4 + 16 + 8 + 2 * (16 + 16) + 16 + 8 + 6/4r)
    end
  end

  describe 'playback' do
    it 'launches each section\'s scene on its exact first sample, then rings out at the end' do
      setup_scenes(:intro, :verse, :outro)
      flow do
        intro 2
        verse 1.bar, times: 2
        outro 1
      end
      data = run_bars(6)
      expect(changes(data)).to eq([[0, 48], [2 * bar, 50], [4 * bar, 52]])
      expect(set.playback.history).to eq([:intro, :verse, :verse, :outro])
      expect(set.playback.ended?).to eq(true)
      landed = session.journal.changes.select { |e| e.kind == :stop }.map { |e| e.lands.pos }
      expect(landed).to eq([5r])
      expect(session.journal.changes.find { |e| e.kind == :stop }.data).to eq({ ring: true })
    end

    # (ui-phase1-1; the maintainer, 2026-11-16: "a `sections` command like `players`")
    it 'lists its sections with `sections` (the one playing, the next) and names the one playing with `section`' do
      expect(within { MB::Sound.sections }).to eq({})
      expect(within { MB::Sound.section }).to be_nil
      setup_scenes(:intro, :verse, :outro)
      f = within { MB::Sound.flow(play: false) { intro 2; verse 1.bar, times: 2; outro 1 } }
      expect(f).to be_a(MB::Sound::Form)
      expect(within { MB::Sound.sections }).to eq(intro: '2 bars', verse: '1 bar x2', outro: '1 bar') # (loaded, not playing)
      flow do
        intro 2
        verse 1.bar, times: 2
        outro 1
      end
      run(bar + 800)
      expect(within { MB::Sound.section }).to eq(:intro)
      expect(within { MB::Sound.sections }).to eq(intro: '2 bars (playing: pass 1, bar 2 of 2)', verse: '1 bar x2 (next, at 3:1, open)', outro: '1 bar')
      within { MB::Sound.loop! }
      expect(within { MB::Sound.sections }[:intro]).to end_with(', looping)')
      expect { within { MB::Sound.section(:bridge) } }.to raise_error(ArgumentError, /needs a length/)
    end

    it 'registers a :section marker for each section' do
      setup_scenes(:intro, :verse)
      flow do
        intro 2
        verse 3
      end
      run_bars(3)
      expect(session.markers[:intro].pos).to eq(0)
      expect(session.markers[:verse].pos).to eq(2)
      expect(session.markers[:verse].kind).to eq(:section)
      expect(within { MB::Sound.markers }).to eq({ intro: '1:1 (section)', verse: '3:1 (section)' })
    end

    it 'chooses weighted gotos and picks repeatably from the seed', render_budget: { seconds: 500, reason: 'twelve seeds, each rendered twice, of a looping form (offline mono, 384 s)' } do
      setup_scenes(:a, :b, :c)
      histories = (1..12).map { |seed|
        h = 2.times.map {
          s2 = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
          s2.arrangement.track(:x) { |c| c.notes.number }
          [:a, :b, :c].each_with_index { |n, i| s2.arrangement.scene(n, x: note(48 + i)) }
          MB::Sound::Session.with_context(session: s2) {
            MB::Sound.flow(seed: seed, on: :now) do
              label :top
              a 1
              b 1
              c 1
              pick :b, :c
              goto top: 1, more: 1
              label :more
              a
            end
          }
          8.times { 120.times { s2.process_buffer } }
          s2.arrangement.playback.history.tap { s2.close }
        }
        expect(h[0]).to eq(h[1]) # same seed, same choices
        h[0]
      }
      expect(histories.uniq.length).to be > 1
      expect(histories.flatten.uniq).to contain_exactly(:a, :b, :c)
    end

    it 'gives goto Procs the form state' do
      setup_scenes(:drop, :outro)
      seen = []
      flow do
        label :top
        drop 1
        goto ->(f) { seen << f.to_s; f.plays(:drop) >= 3 ? nil : :top }
        outro 1
      end
      run_bars(5)
      expect(set.playback.history).to eq([:drop, :drop, :drop, :outro])
      expect(seen.first).to eq('drop pass 1, 1 bars in (drop)')
    end

    it 'loops a section with loop! until onward' do
      setup_scenes(:a, :b)
      flow do
        a 2
        b 2
      end
      run(800)
      within { MB::Sound.loop! }
      run_bars(5)
      expect(set.playback.history).to eq([:a, :a, :a])
      d = within { MB::Sound.onward }
      expect(d.to_s).to eq('next :b at 7:1 (open)') # decided at the boundary
      run_bars(3)
      expect(set.playback.history).to eq([:a, :a, :a, :b])
    end

    it 'applies goto before the commit point to this boundary, after it to the following one' do
      setup_scenes(:a, :b, :c)
      flow do
        a 4, fill: :x # (no scene :x; the fill's start is the commit point)
        b 2
        c 2
      end
      run_bars(2)
      d = within { MB::Sound.goto(:c) }
      expect(d.to_s).to eq('next :c at 5:1 (open)')
      run_to(3 + 1/8r) # past the commit point (the fill's start)
      d = within { MB::Sound.goto(:a) } # waits for the following boundary
      expect(d.to_s).to eq('next :c at 5:1')
      run_bars(4)
      expect(set.playback.history).to eq([:a, :c, :a])
    end

    it 're-decides a commit that ran early when a control arrives before the commit point' do
      setup_scenes(:a, :b, :c)
      set.scene(:roll, x: note(70), others: :keep)
      flow do
        a 4, fill: :roll
        b 2
        c 2
      end
      run_to(3 - 1/4r) # the scheduler ran the commit block (it looks half a bar ahead)
      pb = set.playback
      expect(pb.upcoming.committed).to eq(true)
      expect(pb.upcoming.section).to eq(:b)
      expect(session.queued.map(&:kind)).to include(:scene)

      within { MB::Sound.goto(:c) }
      expect(pb.upcoming.section).to eq(:c)
      expect(transport.fills.entries.count { |e| e.name == :roll }).to eq(1)

      data = run_bars(3)
      start = (3 - 1/4r - 0) # data starts there
      expect(set.playback.history).to eq([:a, :c])
      expect(session.journal.changes.count { |e| e.kind == :scene && e.subject == :roll && e.status == :landed }).to eq(1)
      expect(data[((3 - start) * bar).to_i + 10]).to eq(70) # the roll from bar 4
      expect(data[((4 - start) * bar).to_i + 10]).to eq(52) # then c
    end

    it 'finishes with the last section, skips at the next bar line, seeks, and practices' do
      setup_scenes(:a, :b, :c, :d)
      flow do
        a 8
        b 8
        c 8
        d 1
      end
      run(800)
      within { MB::Sound.finish }
      run(bar)
      within { MB::Sound.skip }
      data = run_bars(2)
      expect(set.playback.history).to eq([:a, :d])
      expect(changes(data)).to eq([[0, 48], [bar - 800, 54]])
    end

    it 'skips to the next section at the next bar line' do
      setup_scenes(:a, :b, :c)
      flow do
        a 8
        b 8
        c 8
      end
      run(bar + 1600)
      e = within { MB::Sound.skip }
      expect(e.to_s).to eq('skip :form lands 3:1 (queued)')
      expect(set.playback.upcoming.section).to eq(:b)
      data = run(bar)
      expect(changes(data)).to eq([[0, 48], [bar - 1600, 50]])
      expect(session.journal.changes.find { |x| x.kind == :skip }.status).to eq(:landed)
      expect(session.undo_steps.map(&:label)).not_to include(match(/skip/)) # not an undo step

      e = within { MB::Sound.seek(:a) } # the timeline back to a (bar 1), now
      expect(e.to_s).to match(/\Aseek :a landed 3:1\.0\d+\z/)
      expect(transport.position).to eq(0)
      data = run_bars(2)
      expect(set.playback.history).to eq([:a, :b, :a])
      expect(changes(data)).to eq([[0, 48]])
    end

    it 'practices a section (goto and loop!)' do
      setup_scenes(:a, :b, :c)
      flow do
        a 1
        b 1
        c 1
      end
      run(800)
      within { MB::Sound.practice(:c) }
      run_bars(4)
      expect(set.playback.history).to eq([:a, :c, :c, :c, :c])
      expect(set.playback.looping?).to eq(true)
    end

    it 'jumps to labels: times: n jumps n times, then falls through and counts again' do
      setup_scenes(:a, :b, :c, :d)
      flow do
        label :top
        a 1
        label :inner
        b 1
        goto :inner, times: 1
        c 1
        goto :top, times: 1
        d 1
      end
      run_bars(3)
      ran = []
      within { MB::Sound.at_marker(:inner) { ran << session.now } } # passed; waits for the next time
      run_bars(6)
      expect(set.playback.history).to eq([:a, :b, :b, :c, :a, :b, :b, :c, :d])
      expect(ran).to eq([5r])
      expect(session.markers[:inner].kind).to eq(:label)
      expect(session.markers[:inner].pos).to eq(6)
      expect(session.markers[:top].pos).to eq(4)
      expect(within { MB::Sound.markers }).to include(top: '5:1 (label)')
    end

    it 'goes to labels live: goto, skip, and practice take labels as well as sections' do
      setup_scenes(:a, :b, :c)
      flow do
        a 2
        b 2
        label :tail
        c 2
      end
      run(800)
      d = within { MB::Sound.goto(:tail) }
      expect(d.to_s).to eq('next :c at 3:1 (open)')
      run_bars(2)
      within { MB::Sound.skip(:tail) } # c again from the next bar line
      run_bars(1)
      within { MB::Sound.practice(:tail) }
      run_bars(4)
      expect(set.playback.history).to eq([:a, :c, :c, :c, :c]) # bars 3, 4, 6, 8
      expect(set.playback.looping?).to eq(true)
    end

    it 'seeks the timeline to a label or section: where it last played or will, else its place in the form' do
      setup_scenes(:a, :b, :c)
      flow do
        a 2
        label :mid
        b 1
        c 2
      end
      run(800)
      within { MB::Sound.seek(:mid) } # not reached yet: its place in the form (bar 3)
      expect(transport.position).to eq(2)
      data = run_bars(1)
      expect(changes(data)).to eq([[0, 50]])
      expect(session.markers[:mid].kind).to eq(:label)

      # c's launch at bar 4 is already queued (the scheduler looks ahead):
      # seeking cancels it
      expect(session.queued.map(&:subject)).to include(:c)
      within { MB::Sound.seek(:a) }
      expect(transport.position).to eq(0)
      data = run_bars(5)
      expect(changes(data)).to eq([[0, 48], [2 * bar, 50], [3 * bar, 52]])
      expect(set.playback.history).to eq([:a, :b, :a, :b, :c])
    end

    it 'seeks at launch points through the change queue: exact frames at any buffer size, undoable' do
      sizes = { 800 => [800], 367 => [367, 368] }
      results = sizes.transform_values { |list|
        s2 = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
        s2.arrangement.track(:x) { |c| c.notes.number }
        [:a, :b].each_with_index { |n, i| s2.arrangement.scene(n, x: note(48 + 2 * i)) }
        out = []
        frames = 0
        k = 0
        step = ->(n) { out << s2.process_buffer(n)[0].dup; frames += n }
        MB::Sound::Session.with_context(session: s2) {
          MB::Sound.flow(seed: 1, on: :now) do
            label :top
            a 2
            b 2
          end
          step.(list[(k += 1) % list.length]) while frames < 2.5 * bar
          e = MB::Sound.seek(:top, at: MB::Sound.bar(3, beat: 4)) # inside a buffer at both sizes
          expect(e.to_s).to eq('seek :top lands 3:4 (queued)')
          step.(list[(k += 1) % list.length]) while frames < 3 * bar
          u = MB::Sound.undo(at: MB::Sound.bar(1, beat: 3), on: :now) # back to bar 3 beat 4, in b's pass
          expect(u.to_s).to eq('undo lands 1:3 (queued)')
          step.(list[(k += 1) % list.length]) while frames < 5 * bar
        }
        h = s2.arrangement.playback.history
        s2.close
        [SpecBuffers.join(out), h]
      }

      data, history = results[800]
      expect(history).to eq([:a, :b, :a]) # undo resumed b's pass (not a new pass)
      seek = (2.75 * bar).to_i
      undo = seek + bar / 2 # bar 1 beat 3 after the seek
      expect(changes(data)).to eq([[0, 48], [2 * bar, 50], [seek, 48], [undo, 50]])
      other = results[367][0]
      n = [other.length, data.length].min
      expect(changes(other[0...n])).to eq(changes(data[0...n]))
      expect((other[0...n] - data[0...n]).abs.max).to eq(0)
      expect(results[367][1]).to eq(history)
    end

    it 'carries on from weighted gotos with next: (or nil), and reserves the label :next', render_budget: { seconds: 120, reason: 'eight seeds of a looping form (offline mono, ~64 s)' } do
      setup_scenes(:a, :b)
      f = described_class.build { label :top; a 1; goto top: 1, nil => 3; b 1 }
      expect(f.order[2].target).to eq({ top: 1, next: 3 })
      expect(f.to_ruby).to include('goto top: 1, next: 3')
      expect { described_class.build { label :next; a 1 } }.to raise_error(ArgumentError, /label :next is reserved/)

      histories = (1..8).map { |seed|
        session.arrangement.playback&.stop
        flow(seed: seed) do
          label :top
          a 1
          goto top: 1, next: 1
          b 1
        end
        run_bars(4)
        set.playback.history.dup
      }
      expect(histories.map(&:first)).to all(eq(:a))
      expect(histories.map { |h| h.index(:b) }.uniq.length).to be > 1 # sometimes on at once, sometimes later
    end

    it 'previews decisions that depend on chance as open, and checks what goto Procs return' do
      setup_scenes(:a, :b, :c)
      flow do
        a 1
        pick do |p|
          p.option { b 1 }
          p.option { c 1 }
        end
      end
      run(800)
      expect(set.playback.upcoming.to_s).to eq('next ? at 2:1 (open)')
      run_to(1 + 1/8r)
      expect(set.playback.history.length).to eq(2)
      expect([:b, :c]).to include(set.playback.history.last)

      flow do
        label :top
        a 1
        goto ->(_f) { :nope }
      end
      expect { run_bars(2) }.to raise_error(ArgumentError, /A goto Proc returned :nope; return a label of the form \(:top\) or nil/)
    end

    it 'raises for undefined scenes and unknown control targets' do
      setup_scenes(:a)
      expect { flow { a 1; b 1 } }.to raise_error(ArgumentError, /launches scene :b, which isn't defined/)
      expect { flow { a 1; b 1, scene: false; label :top } }.not_to raise_error
      expect { within { MB::Sound.goto(:topp) } }.to raise_error(ArgumentError, /No section or label :topp.*labels: :top.*Did you mean\?\s+:top/m)
      expect { within { MB::Sound.seek(:bb) } }.to raise_error(ArgumentError, /No section, label, or marker :bb.*Did you mean\?\s+:b/m)
    end

    it 'shows where it is' do
      setup_scenes(:a, :b)
      flow do
        a 4
        b 4
      end
      run(bar + 800)
      expect(set.playback.to_s).to eq('▶ a pass 1/1 (bar 2 of 4), next :b at 5:1 (open)')
      expect(within { MB::Sound.flow }).to equal(set.playback)
    end
  end

  # play-ui-1: a timeline paused whenever every player ended inside a
  # section (a one-shot clip's last note, a scene that cut everything), so
  # the next section's block never came due, live or offline, and the flow
  # stopped there for good (bin/play.rb waited for a module's end forever).
  describe 'silent sections' do
    # Plays a flow of a one-shot note, a bar that cuts everything, and a
    # looping note from bar 3, on +s+; returns the first sounding frame
    # from bar 2 on (the frames written to +out+ for a realtime session).
    def silent_flow(s, out: nil, buffer_size:)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:a) { |c| c.gate * 0.5 }
        MB::Sound.scene(:one, a: MB::Sound.seq(MB::Sound::C4).n4)
        MB::Sound.scene(:gap, others: :cut)
        MB::Sound.scene(:two, a: MB::Sound.seq(MB::Sound::E4).n4.loop)
        f = s.arrangement.build_form { one 1.bars; gap 1.bars; two 1.bars }
        MB::Sound.play_form(f, warm_up: false)
        if out
          step_audio(s, 0.05) until out.written_frames > 3.5 * bar
          out.mono
        else
          SpecBuffers.join(Array.new((3.5 * bar / buffer_size).ceil) { s.process_buffer(buffer_size)[0].dup })
        end
      end
    end

    # A virtual-clock NullOutput that keeps what it writes (channel 0).
    def capture_output(buffer_size)
      Class.new(MB::Sound::NullOutput) {
        def written = @written ||= []
        def written_frames = written.sum(&:length)
        def write(data)
          written << data[0].dup
          super
        end
        def mono = SpecBuffers.join(written)
      }.new(channels: 1, sleep: :virtual, buffer_size: buffer_size)
    end

    # (fixes-26; see SchedulerDelay)
    it 'keeps time through a silent section live with a scheduler thread that starts each block 0.2 s late', :slow do
      out = capture_output(512)
      live = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, realtime: true)
      data = SchedulerDelay.with(0.2) { silent_flow(live, out: out, buffer_size: 512) }
      first = data[(bar + bar / 4)..].to_a.index { |v| v.abs > 0 }
      expect(first && first + bar + bar / 4).to eq(2 * bar)
    ensure
      live&.close
    end

    [512, 800, 367].each do |n|
      it "keeps time through a silent section and launches the next on its bar at #{n}-frame buffers (live and offline)" do
        offline = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false),
                                         transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: n, realtime: false)
        out = capture_output(n)
        live = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, realtime: true)
        [silent_flow(offline, buffer_size: n), silent_flow(live, out: out, buffer_size: n)].each do |data|
          after_gap = data[(bar + bar / 4)..]
          first = after_gap.to_a.index { |v| v.abs > 0 }
          expect(first && first + bar + bar / 4).to eq(2 * bar) # bar 3's first frame
        end
      ensure
        offline&.close
        live&.close
      end
    end
  end

  # (form-start-1, the maintainer, 2026-11-21: "The first pad note seems
  # to be skipped when I start the tunnel vision demo": a form started
  # from idle kept time while its first scene's tracks were still
  # building, so a track built late landed past 1:1 and its clip never
  # played the notes before its landing)
  describe 'starting from idle' do
    # A virtual-clock NullOutput that keeps what it writes (channel 0).
    def start_output(buffer_size)
      Class.new(MB::Sound::NullOutput) {
        def written = @written ||= []
        def written_frames = written.sum(&:length)
        def write(data)
          written << data[0].dup
          super
        end
        def mono = SpecBuffers.join(written)
      }.new(channels: 1, sleep: :virtual, buffer_size: buffer_size)
    end

    # Plays a two-bar flow whose scene starts track :fast (a quarter-level
    # gate, built at once) and :slow (a half-level gate, whose build lets
    # +build_seconds+ of audio render first, as a slow patch build does on
    # a live session: nil offline).  Returns the mix (channel 0) and the
    # journal entries of the two tracks' starts.
    def start_flow(s, buffer_size:, out: nil, build_seconds: nil, launch: {})
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:fast) { |c| c.gate * 0.25 }
        MB::Sound.track(:slow) { |c|
          out.consume(build_seconds) if build_seconds
          c.gate * 0.5
        }
        MB::Sound.scene(:a, fast: MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n4.loop, slow: MB::Sound.seq(MB::Sound::G4).n2.loop)
        f = s.arrangement.build_form { a 2.bars }
        if out
          s.ensure_running # (a render thread already running, as after `demo`)
          step_audio(s, 0.05)
          MB::Sound.play_form(f, warm_up: false, **launch)
          audio_until(s) { s.journal.changes.count { |e| e.kind == :bg && e.status == :landed } == 2 }
          land = s.journal.changes.select { |e| e.kind == :bg }.map { |e| e.lands.frame }.max
          audio_until(s) { out.written_frames > land + 2.5 * bar }
          data = out.mono
        else
          MB::Sound.play_form(f, warm_up: false, **launch)
          data = SpecBuffers.join(Array.new((3.5 * bar / buffer_size).ceil) { s.process_buffer(buffer_size)[0].dup })
        end
        [data, s.journal.changes.select { |e| e.kind == :bg }.to_h { |e| [e.subject, e] }]
      end
    end

    # Lets session +s+ render until the block is true (at most 10 s of
    # audio).
    def audio_until(s)
      200.times do
        return if yield
        step_audio(s, 0.05)
      end
      raise 'the session never got there'
    end

    def start_sessions(n)
      offline = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false),
                                       transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: n, realtime: false)
      out = start_output(n)
      live = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: n, realtime: true)
      [offline, live, out]
    end

    [512, *SlowTier.slow_tier([367, 800])].each do |n|
      it "lands the first section's tracks together, first notes included, as an offline render plays them (#{n}-frame buffers)" do
        offline, live, out = start_sessions(n)
        expected, = start_flow(offline, buffer_size: n)
        data, starts = start_flow(live, buffer_size: n, out: out, build_seconds: 0.3)

        # (the slow build delays the start; both tracks land on one frame)
        expect(starts[:fast].lands.frame).to eq(starts[:slow].lands.frame)
        land = starts[:slow].lands.frame
        expect(land).to be >= 0.3 * 48000
        expect(starts[:slow].lands.to_s).to eq('1:1')
        expect(data[0...land].abs.max).to eq(0)
        expect(data[land...(land + 2 * bar)].to_a).to eq(expected[0...(2 * bar)].to_a)
      ensure
        offline&.close
        live&.close
      end
    end

    # (fixes-26: Internal.wait_audio waits for blocks handed to the
    # scheduler thread, so a late one can't let the virtual timeline run
    # past the form's start; SchedulerDelay, spec/support/scheduler_delay.rb)
    it 'lands the first section\'s tracks together with a scheduler thread that starts each block 0.2 s late', :slow do
      offline, live, out = start_sessions(512)
      expected, = start_flow(offline, buffer_size: 512)
      data, starts = SchedulerDelay.with(0.2) { start_flow(live, buffer_size: 512, out: out, build_seconds: 0.3) }
      expect(starts[:fast].lands.frame).to eq(starts[:slow].lands.frame)
      expect(starts[:slow].lands.to_s).to eq('1:1')
      land = starts[:slow].lands.frame
      expect(data[land...(land + 2 * bar)].to_a).to eq(expected[0...(2 * bar)].to_a)
    ensure
      offline&.close
      live&.close
    end

    it 'lands the group on its launch point when the form starts on a later bar' do
      offline, live, out = start_sessions(512)
      live.transport.seek(15/16r)
      offline.transport.seek(15/16r)
      expected, = start_flow(offline, buffer_size: 512, launch: { on: :bar })
      data, starts = start_flow(live, buffer_size: 512, out: out, build_seconds: 0.3, launch: { on: :bar })
      expect(starts.values.map { |e| e.lands.to_s }).to eq(['2:1', '2:1'])
      land = starts[:slow].lands.frame
      off_land = expected.to_a.index { |v| v != 0 }
      expect(data[land...(land + 2 * bar)].to_a).to eq(expected[off_land...(off_land + 2 * bar)].to_a)
    ensure
      offline&.close
      live&.close
    end

    it 'keeps time from the start through a silent first section (nothing to hold)' do
      out = start_output(512)
      live = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 512, realtime: true)
      MB::Sound::Session.with_context(session: live) do
        MB::Sound.track(:a) { |c| c.gate * 0.5 }
        MB::Sound.scene(:gap, others: :cut)
        MB::Sound.scene(:two, a: MB::Sound.seq(MB::Sound::E4).n4.loop)
        f = live.arrangement.build_form { gap 1.bars; two 8.bars }
        live.ensure_running
        MB::Sound::Internal.wait_audio(live, 0.05)
        t0 = live.frame
        MB::Sound.play_form(f, warm_up: false)
        expect(live.form_keeps_time?).to eq(true)
        audio_until(live) { out.written_frames > t0 + 1.5 * bar }
        start = live.journal.changes.find { |e| e.kind == :bg && e.subject == :a }
        expect(start.lands.to_s).to eq('2:1')
        expect(start.lands.frame - t0).to be_between(bar - 3 * 512, bar) # (bar 2, the timeline moving from the start)
      end
    ensure
      live&.arrangement&.playback&.stop
      live&.close
    end
  end

  describe 'fills' do
    it 'plays a section\'s fill in its last bar: the fill scene and fill-marked notes' do
      set.track(:x) { |c| c.notes.number }
      groove = (MB::Sound.seq(48).n1 & MB::Sound.seq(60).n2.fill.loop).loop
      set.scene(:verse, x: groove)
      set.scene(:end_scene, x: note(40))
      set.track(:lift, 0.5.constant)
      set.scene(:lift, lift: :on, others: :keep)
      flow do
        verse 2, fill: :lift
        end_scene 1
      end
      data = run_bars(3)
      # Bar 1 plays only the 48; bar 2 (the fill) also the 60 (same start: the
      # number follows the later note-on) and the lift scene's player
      expect(data[10]).to eq(48)
      expect(data[bar + 10]).to be_within(0.001).of(60.5)
      expect(data[2 * bar + 10]).to be_within(0.01).of(40.5) # the end scene stops the lift: a drone fades
      expect(data[2 * bar + bar / 3]).to eq(40)
      expect(transport.fills.entries.map { |e| [e.name, e.from, e.to] }).to include([:lift, 1r, 2r])
    end

    it 'alternates fill names per pass and can play only when leaving' do
      setup_scenes(:a, :b)
      flow do
        a 1, times: 3, fill: [:x, :y]
        b 1, times: 2, fill: { names: [:z], on: :leave }
        a times: 1
      end
      seen = []
      6.times {
        run_bars(1)
        seen |= transport.fills.entries.map { |e| [e.name, e.from] } # (old fills are pruned)
      }
      expect(seen.sort_by(&:last)).to eq([[:x, 0r], [:y, 1r], [:x, 2r], [:z, 4r], [:x, 5r]]) # the last a is pass 1 again
    end

    it 'adds phrase fills every N bars from each section start; longest period wins, layers stack' do
      setup_scenes(:a)
      flow do
        fill :big, every: 4
        fill :small, every: 2
        fill :hat, every: 1, length: 1.beat, layer: true
        a 8
      end
      run(800)
      names = ->(bar_pos) { transport.fills.names_at(bar_pos - 1) }
      expect(names.(1.5r)).to eq([])
      expect(names.(2.5r)).to eq([:small])
      expect(names.(4.5r)).to eq([:big])
      expect(names.(4 + 7/8r)).to eq([:big, :hat])
      expect(names.(8.5r)).to eq([:big])
    end

    it 'marks steps, notes, Seqs, clips, and Kit rows' do
      s = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4.fill, MB::Sound::G4.fill(:big), MB::Sound::C5.nofill).n4
      expect(s.events.map(&:fill_mark)).to eq([nil, [:fill, nil], [:fill, :big], [:nofill, nil]])
      expect(s.fill.events.map(&:fill_mark).uniq).to eq([[:fill, nil]])
      expect(s.fill(:a).nofill.events.map(&:fill_mark).uniq).to eq([[:nofill, nil]])
      expect(s.fill(2r).events.length).to eq(8) # fill(span) still repeats to a span
      clip = MB::Sound.seq(MB::Sound::C4).n4.to_clip rescue MB::Sound.seq(MB::Sound::C4).n4
      expect(clip.events.first.to_s).not_to include('fill')
      expect(s.events[1].to_s).to include('fill')

      kit = MB::Sound.grid(4, kick: 'x...', hat: 'xxxx')
        .fill(clap: MB::Sound.grid(4, '...x', value: 39))
        .fill(:big) { MB::Sound.grid(4, kick: '..x.') }
        .nofill(:hat)
        .loop
      expect(kit.rows.keys).to eq([:kick, :hat, :clap])
      expect(kit[:kick].events.map(&:fill_mark)).to eq([nil, [:fill, :big]])
      expect(kit[:hat].events.map(&:fill_mark).uniq).to eq([[:nofill, nil]])
      expect(kit[:clap].events.map(&:fill_mark)).to eq([[:fill, nil]])
      expect(kit[:kick].looping?).to eq(true)
    end

    it 'keeps a layered fill roll a fill when the row is marked nofill afterwards' do
      # The Night Bus footgun: the roll's notes became :nofill and played in
      # every bar but the fill
      kit = MB::Sound.grid(16, clap: '....X.......X...')
        .fill(:turn, clap: MB::Sound.grid(16, '....X...x.x.xXXX', value: 39))
        .nofill(:clap, name: :turn)
      marks = kit[:clap].events.map { |e| [e.start, e.fill_mark] }
      expect(marks.count { |_, m| m == [:fill, :turn] }).to eq(7)
      expect(marks.count { |_, m| m == [:nofill, :turn] }).to eq(2)
      clip = kit[:clap].loop
      ons = ->(fills) { clip.edges(0, 1, fills: ->(_pos) { fills }).count { |_, t| t == :on } }
      expect(ons.([])).to eq(2) # plain bars: the backbeat only
      expect(ons.([:turn])).to eq(7) # the fill bar: the roll only
    end

    it 'keeps or drops fill-marked notes by the fills playing' do
      clip = MB::Sound.seq(MB::Sound::C4, MB::Sound::D4.fill, MB::Sound::E4.fill(:big), MB::Sound::F4.nofill).n4
      notes = ->(fills) { clip.edges(0, 1, fills: ->(_pos) { fills }).select { |_, t| t == :on }.map { |_, _, e| e.value } }
      c4, d4, e4, f4 = [MB::Sound::C4, MB::Sound::D4, MB::Sound::E4, MB::Sound::F4].map(&:number)
      expect(notes.([])).to eq([c4, f4])
      expect(notes.([:small])).to eq([c4, d4])
      expect(notes.([:big])).to eq([c4, d4, e4])
      expect(clip.edges(0, 1).count { |_, t| t == :on }).to eq(2) # no fill map: no fills
    end
  end

  describe 'markers' do
    it 'sets position and time markers, and at_marker runs at the next section start' do
      setup_scenes(:a, :b)
      within do
        MB::Sound.marker(:vo, at: MB::Sound.bar(2, beat: 3))
        MB::Sound.marker(:hit, at: 3.seconds)
      end
      expect(session.markers[:vo].pos).to eq(1 + 1/2r)
      expect(session.markers[:hit].kind).to eq(:time)
      expect(session.markers.position(:hit)).to eq(3/2r) # 3 s at 120 BPM

      ran = []
      within { MB::Sound.at_marker(:b) { ran << session.now } }
      flow do
        a 2
        b 2
        a 2
        b 2
      end
      run_bars(3)
      expect(ran).to eq([2r]) # once, at the first b
      wait = within { MB::Sound.at_marker(:b) { ran << session.now } }
      expect(wait.scheduled?).to eq(false) # waits for the next b
      expect(wait.to_s).to eq('at_marker :b waits for the marker')
      run_bars(4)
      expect(ran).to eq([2r, 6r])
      expect(wait.scheduled?).to eq(true)
      expect(wait.to_s).to match(/\Aat_marker :b ran /)
    end

    it 'returns a handle from at_marker that cancels a waiting or scheduled block; reset_scheduler cancels them too (gen-ux-1)' do
      setup_scenes(:a, :b)
      ran = []
      waiting = within { MB::Sound.at_marker(:b) { ran << [:waiting, session.now] } }
      cancelled = within { MB::Sound.at_marker(:b) { ran << [:cancelled, session.now] } }
      expect(cancelled.cancel).to be(cancelled)
      expect(cancelled.to_s).to eq('at_marker :b cancelled')
      flow do
        a 2
        b 2
        a 2
        b 2
      end
      run_bars(3)
      expect(ran).to eq([[:waiting, 2r]])
      expect(waiting.scheduled?).to eq(true)
      # Scheduled at the marker, then cancelled before it runs
      later = within { MB::Sound.at_marker(:vo) { ran << [:later, session.now] } }
      within { MB::Sound.marker(:vo, at: MB::Sound.bar(5)) }
      expect(later.scheduled?).to eq(true)
      later.cancel
      expect(later.schedule).to be_cancelled
      # reset_scheduler stops waiting ones
      gone = within { MB::Sound.at_marker(:hit) { ran << [:hit, session.now] } }
      expect { within { MB::Sound.reset_scheduler } }.to output(/reset_scheduler/).to_stderr
      expect(gone).to be_cancelled
      within { MB::Sound.marker(:hit, at: MB::Sound.bar(6)) }
      run_bars(4)
      expect(ran).to eq([[:waiting, 2r]])
    end

    it 'keeps markers apart from form names and warns about at_marker typos' do
      setup_scenes(:drop)
      flow do
        label :top
        drop 2
      end
      expect { within { MB::Sound.marker(:drop, at: MB::Sound.bar(3)) } }.to raise_error(ArgumentError, /:drop is a section of the song form/)
      expect { within { MB::Sound.marker(:top, at: MB::Sound.bar(3)) } }.to raise_error(ArgumentError, /:top is a label/)
      expect { within { MB::Sound.at_marker(:drpo) { } } }.to output(/no marker :drpo yet.*Did you mean\?\s+:drop/m).to_stderr
      expect { within { MB::Sound.on_marker(:later) { } } }.not_to output.to_stderr
    end

    it 'seeks the timeline to a marker that is not a section' do
      setup_scenes(:a)
      within { MB::Sound.marker(:vo, at: MB::Sound.bar(5)) }
      within { MB::Sound.seek(:vo) }
      expect(transport.position).to eq(4)
      expect { within { MB::Sound.seek(:nope) } }.to raise_error(ArgumentError, /No section, label, or marker :nope/)
    end
  end

  # The maintainer's 2026-10-18 API notes (ui-api-1)
  describe 'transport start, pause, and ending a flow' do
    it 'plays the loaded flow with start, play, or go with no arguments' do
      setup_scenes(:a, :b)
      expect { expect(within { MB::Sound.start }.state).to eq(:idle) }.not_to output.to_stdout
      within { MB::Sound.flow(play: false) { a 1; b 1 } }
      st = within { MB::Sound.play }
      expect(st.state).to eq(:started)
      expect(st.to_s).to start_with('started at 1:1; flow a b')
      expect(within { MB::Sound.go }.state).to eq(:playing) # (already playing: says so)
      # (pause-tails-1: a console-driven Session pauses; start plays on at once)
      expect(within { MB::Sound.pause }.state).to eq(:paused)
      expect(within { MB::Sound.start }.state).to eq(:resumed)
      data = run_bars(3)
      expect(changes(data)).to eq([[0, 48], [bar, 50]])
      expect(set.playback.ended?).to eq(true)
      expect(within { MB::Sound.start }.state).to eq(:started) # (again, from where the timeline is)
    end

    it 'shows the flow with no block: where it is, its sections, and how to end it' do
      setup_scenes(:a, :b)
      expect { expect(within { MB::Sound.flow }).to be_nil }.to output(/no flow yet/).to_stdout
      flow { a 2; b 1 }
      run_bars(1)
      shown = within { MB::Sound.flow }.pretty_inspect
      expect(shown).to start_with('flow ▶ a pass 1/1').and include('[a] · b').and include('end:   finish').and include('outro in: 4.bars')
      run_bars(3)
      f = nil
      expect { f = within { MB::Sound.form } }.to output(/not playing: it ended; start or play plays it/).to_stdout
      expect(f).to be_a(MB::Sound::Form)
    end

    it 'ends a playing flow with outro at the outro\'s launch point' do
      setup_scenes(:a, :b)
      flow { a 2; b 2 }
      run(bar / 2)
      expect { within { MB::Sound.outro(fade: 1, in: 1.bar) } }.to output(/outro: the flow ends at 2:3 too/).to_stdout
      data = nil
      expect { data = run_bars(4) }.not_to output(/the flow ends/).to_stdout # (once)
      expect(changes(data).map(&:last).uniq).not_to include(50) # (b never came in)
      expect(set.playback.history).to eq([:a])
      expect(set.playback.ended?).to eq(true)
    end

    it 'seeks the flow to the next section playing a scene typed during it (maintainer: "Seek within the flow")' do
      setup_scenes(:a, :b, :c)
      flow { a 2; b 2; c 2 }
      run(bar / 2)
      e = nil
      expect { e = within { MB::Sound.go :c, on: :bar } }.to output(/go :c: at 2:1 the flow seeks ahead to its section :c \(5:1\) and plays on/).to_stdout
      expect(e.kind).to eq(:seek)
      run(bar) # (to bar 2, where the seek lands: the timeline jumps to c at bar 5)
      expect(transport.position).to be_within(1/100r).of(4 + 1/2r)
      data = run_bars(3)
      expect(changes(data).map(&:last)).to eq([52])
      expect(set.playback.history).to eq([:a, :c])
      expect(set.playback.ended?).to eq(true) # (c is the last section: the flow ends after it, as written)
    end

    it 'seeks forward first, else the nearest section behind, and picks one with section:' do
      setup_scenes(:a, :b)
      flow { a 1; b 1, scene: :a; a2 1, scene: :b; b2 1, scene: :a }
      pb = set.playback
      expect(pb.sections_for_scene(:a)).to eq(%i[a b b2])
      expect(pb.section_for_scene(:a)).to eq(:b) # (forward from a)
      run(bar + bar / 4) # (in b; a pass begins up to half a bar early)
      expect(pb.section).to eq(:b)
      expect(pb.section_for_scene(:a)).to eq(:b2) # (forward)
      expect(pb.section_for_scene(:b)).to eq(:a2)
      run(2 * bar) # (in b2: nothing forward plays :b, the nearest behind is a2)
      expect(pb.section).to eq(:b2)
      expect(pb.section_for_scene(:b)).to eq(:a2)
      expect(pb.section_for_scene(:a)).to eq(:b2)
      # (fixes-15: the maintainer's `go :build` said "(101:1)", where the
      # seek lands, and he read it as where the build is; it went back)
      expect { within { MB::Sound.go(:b, on: :bar) } }.to output(/go :b: at 5:1 the flow seeks back to its section :a2 \(3:1\) and plays on/).to_stdout
      expect { within { MB::Sound.go(:a, section: :a2) } }.to raise_error(ArgumentError, /sections playing :a: :a, :b, :b2/)
      e = nil
      expect { e = within { MB::Sound.go(:a, section: :a, on: :beat) } }.to output(/seeks back to its section :a \(1:1\) .*also :b, :b2: go :a, section: :b/).to_stdout
      expect(e.kind).to eq(:seek)
    end

    it 'ends the flow where a scene typed during it lands when no section plays it, and says so' do
      setup_scenes(:a, :b, :c)
      flow { a 2; b 2 }
      run(bar / 2)
      expect { within { MB::Sound.go :c, on: :bar } }.to output(/go :c: no section of the flow plays it, so the flow ends at 2:1; you're driving/).to_stdout
      data = run_bars(4)
      expect(changes(data).map(&:last)).to eq([48, 52])
      expect(set.playback.history).to eq([:a])
    end

    it 'drops a next pass the scheduler began early when the flow ends before it' do
      setup_scenes(:a, :b)
      flow { a 1; b 1 }
      run(bar - 800 * 4) # (scene builds run up to half a bar early: b's pass is under way)
      expect(set.playback.history).to eq([:a, :b])
      expect { within { MB::Sound.stop(:all, at: MB::Sound.bar(2)) } }.to output(/stop :all: the flow ends at 2:1 too/).to_stdout
      data = run_bars(2)
      expect(changes(data).map(&:last)).not_to include(50)
      expect(set.playback.history).to eq([:a])
    end

    it 'says panic is immediate when given a launch point' do
      expect { within { MB::Sound.panic(in: 4.bars) } }.to raise_error(ArgumentError, /panic is immediate.*outro in: 4\.bars.*finish/)
    end
  end

  describe 'seek spellings' do
    {
      [17] => 16r, [2.5] => 1.5r, [11, 2] => 10 + 1/4r, ['bar(12)'] => 11r, ['bar(12, beat: 3)'] => 11 + 2/4r,
      ['12.bars'] => 12r, ['43.n16'] => 43/16r, ['32.seconds'] => 16r, ['0.seconds'] => 0r,
    }.each do |args, pos|
      it "seeks #{args.map { |a| a.is_a?(String) ? a : a.inspect }.join(', ')} to #{pos}" do
        args = args.map { |a| a.is_a?(String) ? MB::Sound.module_eval(a) : a }
        e = within { MB::Sound.seek(*args) }
        session.process_buffer
        expect(transport.position).to be_within(1/9600r).of(pos)
        expect(e.to_s).to start_with('seek')
      end
    end

    # (ux-friction-3, the maintainer: "I'd like seek 0 to still work and
    # print a gray message instead of an error"; ux-friction-1 had made it
    # an error)
    it 'seeks 0 to the start as seek 1 does, with a dim line for a line typed, and replays it from a take' do
      within { MB::Sound.seek(9) }
      session.process_buffer
      expect(transport.position).to eq(8r)
      allow(MB::Sound).to receive(:live?).and_return(true)
      allow(MB::Sound::Internal).to receive(:user_call?).and_return(true)
      e = nil
      expect { e = within { MB::Sound.seek(0) } }.to output(/\A\e\[2mseek 0: bars count from 1, so seek 0 went to the start \(seek 1; seek 0\.bars is a length from the start\)\e\[0m\n\z/).to_stdout
      session.process_buffer
      expect(transport.position).to be_within(1/9600r).of(0r)
      expect(e.to_s).to start_with('seek 1')
      expect(e.kind).to eq(:seek)
      within { MB::Sound.seek(5) }
      session.process_buffer
      expect { within { MB::Sound.seek(0.0) } }.to output(/seek 0\.0: bars count from 1/).to_stdout
      session.process_buffer
      expect(transport.position).to be_within(1/9600r).of(0r)
      expect { within { MB::Sound.seek(1) } }.not_to output.to_stdout
      # (undone as seek 1 is)
      within { MB::Sound.seek(5) }
      session.process_buffer
      within { MB::Sound.seek(0) }
      session.process_buffer
      within { MB::Sound.undo }
      session.process_buffer
      expect(transport.position).to be > 3r
    end

    it 'lists the spellings for anything else' do
      expect { within { MB::Sound.seek(-2) } }.to raise_error(ArgumentError, /seek takes a bar .*12\.bars = bar 13.*got a plain number \(-2\)/)
      expect { within { MB::Sound.seek(0.5) } }.to raise_error(ArgumentError, /seek 0.5: bars count from 1, so the start is seek 1/)
      expect { within { MB::Sound.seek(-1.seconds) } }.to raise_error(ArgumentError, /seek takes a bar/)
      expect { within { MB::Sound.seek(:drop, 2) } }.to raise_error(ArgumentError, /a beat goes with a bar number/)
    end
  end

  describe 'console names' do
    names = %i[
      flow form play_form section define_section loop! loop_section onward unloop! continue_form goto goto_section
      skip skip_section finish finish_form practice rehearse marker markers at_marker on_marker meter time_signature
    ]

    it 'are FormMethods, not Kernel or Object methods, and not Pry commands' do
      require 'pry'
      require 'mb/sound/help'
      # (pry-byebug's finish is moved to pry-finish by Help.install_pry!)
      pry_commands = Pry::Commands.keys.map(&:to_s) - MB::Sound::Help::PRY_RENAMES
      names.each do |n|
        expect(MB::Sound.method(n).owner).to eq(MB::Sound::FormMethods), "#{n} is defined by #{MB::Sound.method(n).owner}"
        expect(Object.new.respond_to?(n, true)).to eq(false), "#{n} is an Object method"
        expect(pry_commands).not_to include(n.to_s)
      end
      expect(pry_commands).not_to include('seek')
      expect(MB::Sound.method(:seek).owner).to eq(MB::Sound::SequenceMethods)
    end
  end

  describe 'takes' do
    it 'turns what was played back into a form' do
      setup_scenes(:a, :b)
      t = MB::Sound::Take.new(session: session)
      flow do
        label :top
        a 1, times: 2
        b 1
        goto :top
      end
      run_bars(5)
      f = t.form
      expect(f).to be_a(described_class)
      expect(f.to_ruby).to eq("flow do\n  a 1, times: 2\n  b 1\n  a\n  b\nend")
    end
  end
end

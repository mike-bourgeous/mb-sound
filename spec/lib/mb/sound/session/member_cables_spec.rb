# Live knobs M4 (plan.md M4): member-to-member live cables.  A per-note
# source by name patches into every voice of a track, one map node per
# lane, landing without a re-plan on the render thread (the old plans
# follow the new map nodes until the rebuild lands), and plays as the same
# cable written in code, bit for bit, once its landing span (the fade-in)
# is over.
RSpec.describe(MB::Sound::GraphNode::Knob::MemberCable, :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    @rebuilds = MB::Sound::Plan.rebuilds
    MB::Sound::Plan.rebuilds = :next_span
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # A Session playing a chord of four voices at four velocities on track
  # :lead, its voice's +target+ (:around, a stateless map node's base, or
  # :lp4, the filter's cutoff after a rest) written with a velocity cable
  # when +written+.
  def chord(target, written:)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    notes = [MB::Sound::C3, MB::Sound::E3, MB::Sound::G3, MB::Sound::B3]
    run(s) {
      clip = target == :lp4 ? seq(rest, notes).n4.loop : seq(notes).n4.loop
      track(:lead, clip) { |c|
        c.synth(voices: 4, seed: 3) { |v|
          if target == :lp4
            v.hz.saw.lp4(written ? v.velocity.around(900, 2.oct) : 900) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.1
          elsif target == :decay
            v.hz.saw.lp4(900) * v.amp_env(0.01, written ? v.velocity.around(0.1, 0.05) : 0.1, 0.2, 0.2) * 0.1
          else
            v.hz.saw * 2.hz.lfo.around(written ? v.velocity.around(0.5, 0.2) : 0.5, 0.1) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.1
          end
        }
      }
      bg :lead
    }
    s
  end

  def blocks(s, n) = n.times.map { s.process_buffer.map(&:dup) }

  # The +count+ blocks a chord (see #chord) renders, the Session alone
  # (two alive at once don't render alike), with +at+ { block index =>
  # proc(session) } run before those blocks.
  def render(target, written:, count:, at: {})
    s = chord(target, written: written)
    out = count.times.map { |i|
      at[i]&.call(s)
      s.process_buffer.map(&:dup)
    }
    s.close
    @sessions.delete(s)
    out
  end

  describe 'wire with a per-note source' do
    it 'plays as the cable written in code, bit for bit, from the block after its landing block' do
      w = render(:around, written: true, count: 61)
      path = nil
      l = render(:around, written: false, count: 61, at: { 20 => ->(s) { path = run(s) { wire :"lead/around/base", :velocity, 0.2 } } })
      expect(path).to eq(:"lead/around/base/velocity")
      expect(l[20]).not_to eq(w[20]) # (the landing block: the fade-in)
      expect(l[21..]).to eq(w[21..])
      expect(l[0...20]).not_to eq(w[0...20]) # (no cable before it lands)
    end

    it 'lands on lp4\'s cutoff before the first note and plays bit for bit with the written one throughout' do
      w = render(:lp4, written: true, count: 140)
      l = render(:lp4, written: false, count: 140, at: { 0 => ->(s) { run(s) { wire :"lead/lp4/cutoff", :velocity, 2.oct } } })
      expect(w.flatten(1).map { |c| c.abs.max }.max).to be > 0.01
      expect(l).to eq(w)
    end

    it 'never rebuilds a plan on the render thread with the old regions held unfused, and the knob holds for plans again once fused' do
      l = chord(:around, written: false)
      blocks(l, 10)
      k = l.knob_named(:"lead/around/base")
      expect(k.resting?).to eq(true)
      held = 0
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:held?).and_wrap_original { |m, *a| r = m.call(*a); held += 1 if r; r }
      urgent = 0
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a| urgent += 1; m.call(*a) }
      run(l) { wire :"lead/around/base", :velocity, 0.2 }
      blocks(l, 4)
      expect(held).to eq(0)
      expect(urgent).to eq(0)
      expect(k.resting?).to eq(true)
      expect(k.cables.first.lanes).not_to be_empty
      expect(k.cables.first.lanes.map { |ln| ln.old.follow }.compact).to be_empty
    end

    # Knobs fixes 3 (his second hardware test, cause D): a second
    # aftertouch cable on a knob made a new Notes#aftertouch, whose new
    # branches of the channel pressure Tee every fused lane already read
    # rebuilt and compiled every lane's plans on the render thread (50 ms
    # at 8 voices), and the Strip walked every Session graph (15 ms)
    it 'lands a second aftertouch cable on a knob without a rebuild on the render thread or a graph walk' do
      l = chord(:lp4, written: false)
      blocks(l, 4)
      run(l) { wire :"lead/lp4/cutoff", :aftertouch, 1.oct }
      blocks(l, 40)
      k = l.knob_named(:"lead/lp4/cutoff")
      expect(k.resting?).to eq(true)
      structural = 0
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:note_change).and_wrap_original { |m, node| structural += 1 if node.nil?; m.call(node) }
      rebuilt = 0
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:rebuild).and_wrap_original { |m, **kw| rebuilt += 1; m.call(**kw) }
      walks = 0
      # (a node set that can't follow the changes lists its graph again)
      allow(MB::Sound::GraphNode).to receive(:structure_changed_since).and_wrap_original { |m, *a| r = m.call(*a); walks += 1 if r.nil?; r }
      run(l) { wire :"lead/lp4/cutoff", :aftertouch, 0.5.oct }
      blocks(l, 4)
      expect(structural).to eq(0)
      expect(rebuilt).to eq(0)
      expect(walks).to eq(0)
      expect(k.cables.map(&:name)).to eq([:aftertouch, :"aftertouch[1]"])
      blocks(l, 40)
      expect(k.resting?).to eq(true)
    end

    # (live knobs M5, found by wiring the init voice's decay: an envelope
    # keeps a panel knob given as its time itself, not a reader of it, and
    # the knob's next span raised looking for one)
    it 'moves an envelope time that a panel knob gives, in every voice' do
      render = lambda { |wired|
        MB::Sound.rewind
        MB::Sound.seed(1)
        s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
        @sessions << s
        run(s) { track(:lead, seq(MB::Sound::C3, MB::Sound::E3).n8.loop, MB::Sound::L.inst.init); bg :lead }
        blocks(s, 10)
        run(s) { turn :"lead/sustain", 0 }
        run(s) { wire :"lead/decay", :velocity, 0.5 } if wired
        [s, blocks(s, 150)]
      }
      _, plain = render.(false)
      s, wired = render.(true)
      k = s.knob_named(:"lead/decay")
      expect(k.cables.first.lanes).not_to be_empty
      expect(k.resting?).to eq(true)
      energy = ->(bs) { bs.sum { |b| (b.first**2).sum } }
      expect(energy.(wired)).to be > energy.(plain) * 1.05 # (a longer decay)
    end

    # Knobs fixes 3 (the round's second adversarial review, finding 13):
    # an envelope time keeps its knob itself, so the cable had no reader
    # to follow and announced a structural change for every lane: each
    # lane's plans rebuilt and compiled on the render thread (`wire
    # :"lead/decay", :velocity, 0.5` on the init voice: a 29 ms block,
    # 440 urgent changes)
    it 'lands and unwires on an envelope time with its plans running fused, without a rebuild on the render thread or a graph walk' do
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) { track(:lead, seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n16.loop, MB::Sound::L.inst.init); bg :lead }
      blocks(s, 10)
      structural = 0
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:note_change).and_wrap_original { |m, node| structural += 1 if node.nil?; m.call(node) }
      rebuilt = 0
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:rebuild).and_wrap_original { |m, **kw| rebuilt += 1; m.call(**kw) }
      walks = 0
      allow(MB::Sound::GraphNode).to receive(:structure_changed_since).and_wrap_original { |m, *a| r = m.call(*a); walks += 1 if r.nil?; r }
      held = 0
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:held?).and_wrap_original { |m, *a| r = m.call(*a); held += 1 if r; r }

      run(s) { wire :"lead/decay", :velocity, 0.5 }
      k = s.knob_named(:"lead/decay")
      lanes = k.cables.first.lanes
      expect(lanes.length).to be >= 8
      # (the GM time controller's Tee: the old scaling's branch stays
      # until the plans stop reading it)
      kept = lanes.first.to_h[:kept] || []
      expect(kept).not_to be_empty
      tee = kept.first&.owner_tee
      # (each lane's writer made a branch and kept its old one)
      count = tee && tee.branches.length - lanes.sum { |l| l.kept.count { |b| b.owner_tee.equal?(tee) } }
      blocks(s, 4)
      expect([structural, rebuilt, walks, held]).to eq([0, 0, 0, 0])
      blocks(s, 40)
      expect(k.resting?).to eq(true)
      expect(lanes.map { |l| l.to_h[:kept] }.compact).to be_empty
      expect(tee&.branches&.length).to eq(count)

      run(s) { unwire :"lead/decay/velocity" }
      blocks(s, 4)
      expect([structural, rebuilt, walks, held]).to eq([0, 0, 0, 0])
      blocks(s, 40)
      expect(k.resting?).to eq(true)
      expect(tee&.branches&.length).to eq(count)
    end

    it 'plays an envelope time\'s cable as the one written in code, bit for bit, once the note it landed in has decayed' do
      w = render(:decay, written: true, count: 140)
      l = render(:decay, written: false, count: 140, at: { 20 => ->(s) { run(s) { wire :"lead/amp_env/decay", :velocity, 0.05 } } })
      expect(l[40..]).to eq(w[40..])
      expect(l[0...20]).not_to eq(w[0...20]) # (no cable before it lands)
    end

    it 'refuses a source that isn\'t per-note, and a path no voice reads' do
      l = chord(:around, written: false)
      expect { run(l) { wire :"lead/around/base", :wobble, 0.2 } }.to raise_error(ArgumentError, /isn't a per-note source.*:velocity/)
      expect { run(l) { wire :"lead/around/base", :velocity } }.to raise_error(ArgumentError, /give an amount/)
    end

    it 'prints as its wire line, and undo takes it out' do
      l = chord(:around, written: false)
      blocks(l, 4)
      run(l) { wire :"lead/around/base", :velocity, 0.2 }
      blocks(l, 4)
      text = run(l) { l.container_track(:lead).to_ruby }
      expect(text).to include('wire :"lead/around/base", :velocity, 0.2')
      k = l.knob_named(:"lead/around/base")
      run(l) { undo }
      blocks(l, 4)
      expect(k.cables).to be_empty
      expect(k.cables_state).to eq([])
    end

    # Knobs fixes 3 (found replaying his second hardware test): wire's
    # redo state was the knob's cables read after the change had added the
    # cable, plus the cable, so redo! put it back twice
    it 'comes back once at redo!, a member cable and a broadcast one, and plays as before the undo' do
      l = chord(:lp4, written: false)
      blocks(l, 4)
      run(l) { wire :"lead/lp4/cutoff", :velocity, 2.oct; wire :"lead/lp4/cutoff", 0.5.hz.lfo, 0.5.oct }
      blocks(l, 40)
      k = l.knob_named(:"lead/lp4/cutoff")
      expect(k.cables.map(&:name)).to eq([:velocity, :lfo])
      run(l) { undo; undo }
      blocks(l, 4)
      expect(k.cables).to be_empty
      run(l) { redo! }
      blocks(l, 4)
      expect(k.cables.map(&:name)).to eq([:velocity])
      run(l) { redo! }
      blocks(l, 4)
      expect(k.cables.map(&:name)).to eq([:velocity, :lfo])
      expect(k.cables.first.lanes.length).to eq(k.cables.first.lanes.uniq.length)
      run(l) { undo }
      blocks(l, 4)
      expect(k.cables.map(&:name)).to eq([:velocity])
    end

    it 'unwire fades it out: the voices play as if it were never wired, from the block after' do
      w = render(:around, written: false, count: 51)
      l = render(:around, written: false, count: 51, at: {
        10 => ->(s) { run(s) { wire :"lead/around/base", :velocity, 0.2 } },
        20 => ->(s) {
          run(s) { unwire :"lead/around/base/velocity" }
          expect(s.knob_named(:"lead/around/base").cables).to be_empty
        },
      })
      expect(l[11...20]).not_to eq(w[11...20])
      expect(l[21..]).to eq(w[21..])
    end

    it 'COMPARE switches it off and back, keeping its amount; update! keeps it; revert removes a live one' do
      l = chord(:around, written: false)
      blocks(l, 4)
      run(l) { wire :"lead/around/base", :velocity, 0.2; turn :"lead/around/base/velocity.amount", 0.3 }
      blocks(l, 4)
      k = l.knob_named(:"lead/around/base")
      cb = k.cables.first
      run(l) { compare :lead }
      blocks(l, 2)
      expect(cb.on?).to eq(false)
      expect(cb.lanes.map { |ln| ln.amount.on? }.uniq).to eq([false])
      # (the lanes read since: held at 0 for plans; an older build's lanes, never read, fade when they are)
      expect(cb.lanes.map { |ln| ln.amount.plan_param_state.to_a }).to include([1.0, 0.0])
      expect(l.knob_named(:"lead/around/base/velocity.amount").value).to be_within(1e-9).of(0.3)
      run(l) { compare :lead }
      blocks(l, 2)
      expect(cb.on?).to eq(true)
      run(l) { revert :lead }
      blocks(l, 2)
      expect(k.cables).to be_empty

      run(l) { wire :"lead/around/base", :velocity, 0.2 }
      blocks(l, 2)
      run(l) { update! :lead }
      expect(k.cables.map(&:defined)).to eq([true])
      run(l) { revert :lead }
      expect(k.cables.length).to eq(1)
    end
    it 'takes a second cable on the same knob (nested around the first), and reaches voices built after it (a re-run)' do
      l = chord(:lp4, written: false)
      blocks(l, 4)
      run(l) { wire :"lead/lp4/cutoff", :velocity, 2.oct; wire :"lead/lp4/cutoff", :keytrack, 0.5.oct }
      blocks(l, 4)
      k = l.knob_named(:"lead/lp4/cutoff")
      expect(k.cables.map(&:name)).to eq([:velocity, :keytrack])
      expect(k.cables.map { |cb| cb.lanes.length }.uniq.length).to eq(1)
      before = k.cables.first.lanes.length
      # (the same code run again: a new synth, its lanes adopted)
      run(l) {
        track(:lead) { |c|
          c.synth(voices: 4, seed: 3) { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.1 }
        }
      }
      blocks(l, 8)
      k = l.knob_named(:"lead/lp4/cutoff")
      expect(k.cables.map(&:name)).to eq([:velocity, :keytrack])
      expect(k.cables.first.lanes.length).to be > before
      live = l.container_track(:lead).synths.max_by { |syn| syn.notes.count { |n| !n.voice_idle? } }
      lp4s = live.lane_graphs.flat_map { |g| g.grep(MB::Sound::GraphNode::FourPole) }
      expect(lp4s).not_to be_empty
      expect(lp4s.map { |f| f.declared_value(:cutoff).class }.uniq).to eq([MB::Sound::GraphNode::MapNode])
    end
  end

  # gc-exact-1: a cable's sources started reading where their stream's
  # slowest reader was, or where the stream was when the cable was built.
  # After an unwire the slowest reader was the unwired cable's own until
  # the garbage collector took it, so the next cable played its source late
  # by the time between them, or not, depending on when the collector ran
  # (and the channel pressure node was the old cable's itself); a cable
  # built for a later bar played late by its wait.
  describe 'where its sources start reading' do
    # A line with note velocities and a pressure curve, with
    # +at+ as #render's; +written+ a word for a cable in the code.
    def line(count, written: nil, at: {}, voice: nil)
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) {
        clip = events([0r, 1/4r, 48, 0.75], [1/4r, 1/4r, 52, 0.5], [1/2r, 3/8r, 55, 0.9], length: 1r, controls: {
          pressure: { points: [[0r, 0.0], [1/8r, 1.0], [5/16r, 0.25], [5/8r, 0.8], [7/8r, 0.0]] },
        }).loop
        track(:lead, clip) { |c|
          c.synth(voices: 2, seed: 3) { |v|
            cut = written ? v.public_send(written).around(600, 0.5.oct) : 600
            next voice.(v, cut) if voice
            v.hz.saw.lp4(cut) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.3
          }
        }
        bg :lead
      }
      out = count.times.map { |i|
        at[i]&.call(s)
        s.process_buffer.first.dup
      }
      s.close
      @sessions.delete(s)
      out
    end

    # The largest difference between blocks +a+ and +b+ (a filter keeps
    # some 1e-5 of what a voice played before its first note after a
    # landing; a source out of time is 0.01 off).
    def off(a, b) = a.zip(b).map { |x, y| (x - y).abs.max }.max

    path = :"lead/lp4/cutoff"

    %i[velocity aftertouch].each do |word|
      it "plays a cable wired again after an unwire the same whether or not the unwired one was collected (#{word})" do
        wire = ->(s) { run(s) { wire path, word, 0.5.oct } }
        renders = [true, false].map { |collected|
          kept = nil
          line(400, at: {
            10 => wire,
            60 => ->(s) {
              # (what the collector hasn't taken yet)
              kept = s.knob_named(path).cables.first.lanes.map(&:map) unless collected
              run(s) { unwire :"#{path}/#{word}" }
            },
            140 => ->(s) {
              GC.start if collected
              wire.(s)
            },
          }).tap { expect(kept).to(collected ? be_nil : be_an(Array)) }
        }
        first = renders[0].each_index.find { |i| renders[0][i] != renders[1][i] }
        expect(first).to be_nil, "differs from block #{first}"
        # (and in time with its source: the bar after, as written in code;
        # a bar is 375 blocks)
        written = line(560, written: word)
        again = line(560, at: { 10 => wire, 60 => ->(s) { run(s) { unwire :"#{path}/#{word}" } }, 140 => wire })
        expect(again[380..]).to eq(written[380..])
        expect(again[70...140]).not_to eq(written[70...140])
      end

      it "plays a cable wired for a later bar in time with its source from its landing on (#{word})" do
        # (from bar 3 on: a voice's velocity before its first note after the
        # landing is the clip's first note's)
        written = line(960, written: word)
        later = line(960, at: { 100 => ->(s) { run(s) { at_bar(2) { wire path, word, 0.5.oct } } } })
        expect(later[200...370]).not_to eq(written[200...370]) # (not landed yet)
        expect(later[760..]).to eq(written[760..])
      end

      it "plays a cable undo and redo! took out and brought back in time with its source (#{word})" do
        written = line(560, written: word)
        redone = line(560, at: { 10 => ->(s) { run(s) { wire path, word, 0.5.oct } }, 60 => ->(s) { run(s) { undo } }, 140 => ->(s) { run(s) { redo! } } })
        expect(redone[380..]).to eq(written[380..])
        expect(redone[70...140]).not_to eq(written[70...140])
      end

      # (until the unwire's rebuild lands the running plan reads neither
      # cable, so the second one's first read comes later than its landing:
      # late by that for good, by as many blocks as the plan worker took)
      it "plays a cable wired again before the unwire's rebuild has landed in time with its source (#{word})" do
        written = line(760, written: word)
        wire = ->(s) { run(s) { wire path, word, 0.5.oct } }
        at_once = line(760, at: { 10 => wire, 140 => ->(s) { run(s) { undo }; run(s) { redo! } } })
        # (from block 570: until then a voice may play the velocity its new
        # node starts at, before its next note)
        expect(at_once[570..]).to eq(written[570..])

        # (a busy plan worker: it runs nothing from block 140 to 190)
        MB::Sound::Plan.rebuilds = :background
        jobs = []
        most = 0
        allow(MB::Sound::Plan::Worker).to receive(:submit) { |job| jobs << job }
        work = ->(_) {
          most = [most, jobs.length].max
          jobs.shift(jobs.length).each { |job| MB::Sound::Plan::Worker.send(:run, job) }
        }
        at = [*0...140, *190...760].to_h { |i| [i, work] }
        slow = line(760, at: at.merge(10 => wire, 140 => ->(s) { run(s) { unwire :"#{path}/#{word}" } }, 150 => wire))
        expect(most).to be > 0
        expect(slow[570..]).to eq(written[570..])
      end

      # (the voice's resampler reads the oscillator's notes ahead of the
      # filter beside it, so the furthest reader isn't where the lane is)
      it "plays a cable in time with its source on a voice that reads ahead (#{word})" do
        voice = ->(v, cut) { v.hz.saw.oversample(2).lp4(cut) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.3 }
        written = line(560, written: word, voice: voice)
        live = line(560, voice: voice, at: { 100 => ->(s) { run(s) { wire path, word, 0.5.oct } } })
        expect(live[380..]).to eq(written[380..])
      end
    end

    # (each asked some reader of the voice's notes where the voice was)
    {
      # a click nobody reads after 0.2 s: its trigger stays there
      'a layer that has ended' => ->(v, cut) { v.hz.saw.lp4(cut) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.3 + v.trigger.ping(3000, decay: 0.01).for(0.2).ringdown * 0.05 },
      # everything before the filter is read ahead by the resampler
      'only read-ahead nodes before the filter' => ->(v, cut) { (v.hz.saw * v.amp_env(0.01, 0.1, 0.7, 0.05) * 0.3).oversample(2).lp4(cut) },
    }.each do |what, voice|
      it "plays a cable in time on a voice with #{what}" do
        %i[velocity aftertouch].each do |word|
          written = line(760, written: word, voice: voice)
          wire = ->(s) { run(s) { wire path, word, 0.5.oct } }
          once = line(760, voice: voice, at: { 200 => wire })
          again = line(760, voice: voice, at: { 60 => wire, 200 => ->(s) { run(s) { unwire :"#{path}/#{word}" }; wire.(s) } })
          expect(off(once[570..], written[570..])).to be < 1e-4, word.to_s
          expect(off(again[570..], written[570..])).to be < 1e-4, word.to_s
        end
      end
    end

    # (a rebuild takes over the old Synth's idle bookkeeping, its frame
    # count with it: a cable on the waiting build caught up by the old
    # Synth's whole age where it landed, a dropout, and stayed ahead)
    it 'plays a cable wired while a redefined track waits for its bar in time from the bar on' do
      redefine = ->(s) {
        run(s) { track(:lead) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(600) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.25 } } }
      }
      wire = ->(s) { run(s) { wire path, :velocity, 0.5.oct } }
      read = 0
      renders = [{ 750 => wire, 800 => redefine }, { 800 => redefine, 850 => wire }].map { |at|
        line(1700, at: at.merge(1690 => ->(s) {
          # (the cable's nodes are where the voice is: none ahead)
          s.knob_named(path).cables.first.lanes.select { |l| l.synth.rendered_lately? }.each { |l|
            read += 1
            expect(l.followers.map(&:cursor).uniq).to eq([l.synth.stream_time]) if l.followers.all? { |n| n.cursor > 1 }
          }
        }))
      }
      expect(read).to be > 0
      expect(off(renders[1][1500..], renders[0][1500..])).to be < 1e-4
    end

    it 'plays two cables on one knob, both wired again before the unwires\' rebuild has landed, in time' do
      both = ->(s) { run(s) { wire path, :velocity, 0.5.oct; wire path, :keytrack, 0.3.oct } }
      again = ->(s) { run(s) { unwire :"#{path}/velocity"; unwire :"#{path}/keytrack" }; both.(s) }
      once = line(760, at: { 10 => both })
      expect(line(760, at: { 10 => both, 140 => again })[570..]).to eq(once[570..])
    end

    it 'leaves the voice\'s own pressure alone as an aftertouch cable lands' do
      voice = ->(v, cut) { v.hz.saw.lp4(cut) * v.amp_env(0.01, 0.1, 0.7, 0.2) * (v.pressure * 0.3 + 0.05) }
      plain = line(200, voice: voice)
      live = line(200, voice: voice, at: { 80 => ->(s) { run(s) { wire path, :aftertouch, 0.oct } } }) # (the pressure is held at 1 here)
      expect(live).to eq(plain)
    end
  end

  # The init voice (presets/init.mbg.rb, written as a track block), whose
  # idle lanes sleep (no lane groups: Synth#skip_lane), unlike #chord's.
  # Knobs fixes 2 (knobs-fx2-exact): under Plan.rebuilds :background a cable
  # landed before the first note said it had fused once the sleeping
  # lanes stopped reading their old readers, though no rebuild had landed,
  # and their plans then read the knob without the cable from the first
  # note on (max 0.32 off).
  INIT_VOICE = <<~'RUBY'
    track :lead, CLIP do |midi|
      wave1 = param(:wave1, (0.0..1.0).at(1.0))
      wave2 = param(:wave2, (0.0..1.0).at(1.0))
      tune2 = param(:tune2, (-24.0..24.0).at(0.07))
      mix = param(:mix, (0.0..1.0).at(0.5))
      fm = param(:fm, (0.0..4.0).at(0.0))
      am = param(:am, (0.0..1.0).at(0.0))
      sync = param(:sync, (0..1).at(0))
      cutoff = param(:cutoff, (20.0..20000.0).at(1200.0))
      reso = param(:reso, (0.0..1.0).at(0.2))
      fenv = param(:fenv, (0.0..6.0).at(2.0))
      fdecay = param(:fdecay, (0.001..10.0).at(0.4))
      attack = param(:attack, (0.001..10.0).at(0.005))
      decay = param(:decay, (0.001..10.0).at(0.3))
      sustain = param(:sustain, (0.0..1.0).at(0.7))
      release = param(:release, (0.001..10.0).at(0.3))
      glide = param(:glide, (0.0..2.0).at(0.0))
      synth(midi, voices: 8) { |v|
        f = v.hz.glide(glide)
        osc1 = f.wavetable(:basic_norm, scan: wave1).named("osc1")
        osc2 = f.transpose(tune2).wavetable(:basic_norm, scan: wave2).fm(osc1 * v.freq * fm).sync(osc1, enabled: sync).gain(1 - am + osc1 * am).named("osc2")
        oscs = osc1 * (1 - mix) + osc2 * mix
        env = v.env(0.002, fdecay, 0, release)
        amp = v.amp_env(attack, decay, sustain, release)
        oscs.lp4(env.around(v.keytrack.around(BASE, 0.5.oct), fenv), resonance: reso).named("filter") * amp * 1.8
      }.at(-5.0.db)
    end
  RUBY

  # +count+ blocks of a chord of 8 notes at 8 velocities after a rest of
  # 93.75 blocks on the init voice, the cable written in code (+written+)
  # or wired live before the first block, with Plan.rebuilds +mode+; the
  # block gets the Session after them, before it closes.
  def init_chord(written:, mode:, count: 130)
    MB::Sound.rewind
    MB::Sound::Plan.rebuilds = mode
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    code = INIT_VOICE.sub('BASE', written ? 'v.velocity.around(cutoff, 2.oct)' : 'cutoff')
    MB::Sound.with_seed(9) {
      MB::Sound::Session.with_context(session: s) {
        chord = (0...8).map { |i| 36 + 3 * i }
        vels = (0...8).map { |i| 0.3 + 0.7 * i / 7 }
        clip = MB::Sound.seq(MB::Sound.rest, chord).n4.loop
        clip = clip.velocity(vels) rescue clip
        MB::Sound.module_exec(clip) { |c| binding.tap { |b| b.local_variable_set(:clip, c) }.eval(code.sub('CLIP', 'clip')) }
        MB::Sound.bg(:lead)
      }
    }
    out = count.times.map { |i|
      run(s) { wire :"lead/cutoff", :velocity, 2.oct } if i == 0 && !written
      s.process_buffer.map(&:dup)
    }
    yield s if block_given?
    s.close
    @sessions.delete(s)
    out
  end

  describe 'on a voice whose idle lanes sleep (the init voice)' do
    it 'plays as the written cable bit for bit in every rebuild mode, and keeps following until a rebuild lands' do
      w = init_chord(written: true, mode: :next_span)
      expect(w[94..].flatten(1).map { |c| c.abs.max }.max).to be > 0.1

      %i[next_span inline background].each do |mode|
        l = init_chord(written: false, mode: mode)
        first = l.each_index.find { |i| l[i] != w[i] }
        expect(first).to be_nil, "#{mode}: differs from block #{first}"
      end

      # The worker holds its builds (a busy machine: none lands): the
      # sleeping lanes' plans still hold their old readers, so the cable
      # keeps following them, and their notes play it
      held = []
      allow(MB::Sound::Plan::Worker).to receive(:submit) { |job| held << job }
      l = init_chord(written: false, mode: :background) { |s|
        k = s.knob_named(:"lead/cutoff")
        expect(k.resting?).to eq(false)
        expect(k.cables.first.lanes.map { |ln| ln.old.follow }.compact).not_to be_empty
      }
      expect(held).not_to be_empty
      first = l.each_index.find { |i| l[i] != w[i] }
      expect(first).to be_nil, "worker held: differs from block #{first}"
    end

    it 'fuses its sleeping lanes and a build no Session plays, and the knob holds again' do
      init_chord(written: false, mode: :next_span, count: 40) { |s|
        k = s.knob_named(:"lead/cutoff")
        expect(k.resting?).to eq(true)
        expect(k.cables.first.lanes.map { |ln| ln.old.follow }.compact).to be_empty
      }
    end
  end

  # An envelope's time is scaled by a GM2 controller (CC 72, 73, 75), read
  # through a Tee's branch: a cable there replaces the scaling, branch and
  # all, in a voice that was built with the old one (cable-rest-1).
  describe 'on an envelope time of voices that rest between notes' do
    # Blocks of two short notes a bar, the decay controller moving in the
    # rests, with +at+ { block index => proc run at the console }.
    def rests(voices:, plans: true, count: 1150, at: {}, resting: true)
      enabled = MB::Sound::Plan.enabled
      MB::Sound::Plan.enabled = plans
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) {
        clip = events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 52, 0.4], length: 1r, controls: { cc75: { points: [[0r, 0.5], [1/4r, 0.7], [3/4r, 0.4]] } }).loop
        track(:lead, clip) { |c|
          c.synth(voices: voices, seed: 3) { |v|
            # (the proc keeps the lanes out of lane groups, which never sleep)
            v.hz.saw.lp4(v.env(0.002, 0.1, 0, 0.05).around(500, 2.oct)).proc { |b| b } * v.amp_env(0.002, 0.15, 0.1, 0.05) * 0.3
          }
        }
        bg :lead
      }
      asleep = 0
      out = count.times.map { |i|
        if at[i]
          asleep += 1 if s.container_track(:lead).synths.any? { |y| y.skipped_lanes.length == y.lanes.length }
          run(s, &at[i])
        end
        s.process_buffer.map(&:dup)
      }
      expect(asleep).to eq(at.length) if resting # (each in a rest)
      s.close
      @sessions.delete(s)
      out
    ensure
      MB::Sound::Plan.enabled = enabled
    end

    # (before, the first rest after the landing stopped the track:
    # "BranchDestroyedError: Branch 2 has been destroyed")
    [[1, true], [3, true], [3, false]].each do |voices, plans|
      it "plays on, in step with the controller, through wire, unwire, undo, and redo in rests (#{voices == 1 ? 'one voice' : "#{voices} voices"}#{', plans off' unless plans})" do
        plain = rests(voices: voices, plans: plans)
        [:"lead/amp_env/decay", :"lead/lp4/cutoff/env/decay"].each do |path|
          # (a cable whose amount is 0 changes nothing)
          at = {
            150 => proc { wire path, :velocity, 0 }, 330 => proc { unwire :"#{path}/velocity" }, 520 => proc { undo }, 710 => proc { redo! },
            900 => proc { wire path, :aftertouch, 0 },
          }
          got = rests(voices: voices, plans: plans, at: at)
          diff = got.zip(plain).map { |a, b| a.zip(b).map { |x, y| (x - y).abs.max }.max }
          first = diff.index { |d| d > 0 }
          expect(first).to be_nil, "#{path}: differs from block #{first}, by #{diff.max} at most"
        end
      end
    end

    # (until the plan's rebuild lands, it reads the controller through the
    # old branch and nothing reads the new one, which then stayed behind)
    it 'keeps the controller on time after a cable that landed or left while a note sounds, on one voice' do
      plain = rests(voices: 1)
      [190, 194, 202].each do |on|
        at = { on => proc { wire :"lead/amp_env/decay", :velocity, 0 }, on + 375 => proc { unwire :"lead/amp_env/decay/velocity" } }
        got = rests(voices: 1, at: at, resting: false)
        [(on + 100)...(on + 375), (on + 475)...1150].each do |later|
          expect(later.find { |i| got[i] != plain[i] }).to be_nil, "wired at block #{on}: blocks #{later} differ"
        end
      end
    end

    # (the voice sleeps, its plan not rebuilt yet: the old branch, which
    # that plan reads when a note wakes it, has to keep up too)
    it 'plays a note right that starts before the worker has rebuilt the plan' do
      plain = rests(voices: 3, count: 400)
      MB::Sound::Plan.rebuilds = :background
      held = []
      allow(MB::Sound::Plan::Worker).to receive(:submit) { |job| held << job }
      # (the controller moves at block 375, with the note)
      got = rests(voices: 3, count: 400, at: { 270 => proc { wire :"lead/amp_env/decay", :velocity, 0 } })
      expect(held).not_to be_empty
      expect(got.each_index.find { |i| got[i] != plain[i] }).to be_nil
    end

    # (each held the cable's nodes for as long as the voice lived)
    it 'lets go of the branches of cables taken out, on a voice that never sleeps' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      in_s = ->(&b) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&b) } }
      in_s.() {
        track(:held, events([0r, 1/8r, 45, 0.5], length: 1/2r).loop) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.5, 0.05, gm: true) } }
        bg :held
      }
      alive = -> { GC.start; ObjectSpace.each_object(MB::Sound::GraphNode::MapNode).count }
      rounds = ->(n) {
        n.times do
          in_s.() { wire :"held/amp_env/decay", :velocity, 0.1 }
          4.times { s.process_buffer }
          in_s.() { unwire :"held/amp_env/decay/velocity" }
          4.times { s.process_buffer }
        end
      }
      rounds.(5)
      before = alive.()
      rounds.(50)
      # (two voices, a map node each a round: 100 when all were held)
      expect(alive.() - before).to be < 20
    ensure
      s&.close
    end

    # (the same with voices that share the controller, every one of them
    # with the cable: once the old branches were gone, the controller itself
    # stayed behind, by what of a buffer the voices had slept)
    it 'keeps the controller on time after a cable that landed as a voice falls asleep inside a buffer, on two voices' do
      render = ->(at) {
        MB::Sound.rewind
        MB::Sound.seed(1)
        s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
        @sessions << s
        run(s) {
          clip = events(
            [0r, 1/16r, 48, 0.9], [3/16r, 1/16r, 72, 0.4], [1/2r, 1/16r, 50, 0.4], [9/16r, 1/16r, 74, 0.6], length: 1r,
            controls: { cc75: { points: [[0r, 0.5], [1/4r, 0.8], [3/4r, 0.3]] }, cc74: { points: [[0r, 0.2], [1/2r, 0.8]] }, pressure: { points: [[0r, 0.0], [7/16r, 0.9], [5/8r, 0.1]] } }
          ).loop
          track(:lead, clip) { |c|
            c.synth(voices: 2) { |v|
              (v.hz.saw.proc { |b| b }.lp4(v.cc(74).at(300..3000), resonance: 0.3) * (v.mod * 0.2 + 0.5) * v.amp_env(0.001, 0.1, 0.0, 0.05) * v.pressure.at(0.2..0.4)).pan(v.mod * 0.5)
            }
          }
          bg :lead
        }
        out = 470.times.map { |i|
          run(s) { wire :"lead/amp_env/decay", :velocity, 0 } if i == at
          s.process_buffer[0].dup
        }
        s.close
        @sessions.delete(s)
        out
      }
      plain = render.call(nil)
      [95, 140, 164].each do |at|
        got = render.call(at)
        first = (187...470).find { |i| (got[i] - plain[i]).abs.max > 1e-4 }
        expect(first).to be_nil, "wired at block #{at}: differs from block #{first}"
      end
    end

    # (a cable's own branches stayed on the list of what a sleeping voice
    # reads once it was unwired: about four seconds on, "Read of Branch 4
    # of 8" overflowed its Tee and stopped the track; and an envelope's
    # sustain or a filter's drive, read through a Tee, kept the unwired
    # cable's nodes, so a second wire found no voice reading the knob)
    it 'plays on for seconds after every knob of the voice was wired, unwired, and wired again' do
      [1, 2].each do |voices|
        plain = rests(voices: voices, count: 1700)
        knobs = %w[lp4/cutoff lp4/resonance lp4/drive lp4/cutoff/env/attack lp4/cutoff/env/sustain amp_env/attack amp_env/decay amp_env/sustain amp_env/release].map { |k| :"lead/#{k}" }
        each = ->(&block) { proc { knobs.each { |k| instance_exec(k, &block) } } }
        got = rests(voices: voices, count: 1700, at: {
          150 => each.call { |k| wire k, :aftertouch, k.to_s.end_with?('cutoff') ? 0.oct : 0 },
          330 => each.call { |k| unwire :"#{k}/aftertouch" },
          520 => each.call { |k| wire k, :aftertouch, k.to_s.end_with?('cutoff') ? 0.oct : 0 },
        })
        diff = got.zip(plain).map { |a, b| a.zip(b).map { |x, y| (x - y).abs.max }.max }
        first = diff.index { |d| d > 1e-6 }
        expect(first).to be_nil, "#{voices} voices: differs from block #{first}, by #{diff.max} at most"
      end
    end

    # A session playing two short notes a bar on track :lead, its voice from
    # the block.
    def two_notes(voices, &voice)
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) {
        track(:lead, events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 60, 0.4], length: 1r).loop) { |c| c.synth(voices: voices, seed: 3, &voice) }
        bg :lead
      }
      s
    end

    # (a glide reads its time itself, asleep too; listed on its own as well,
    # the knob was read twice as fast)
    it 'leaves a glide its knob after a cable on its time has come and gone' do
      moved = [false, true].map { |cabled|
        s = two_notes(1) { |v| v.hz.glide(0.02).saw.proc { |b| b } * v.amp_env(0.002, 0.15, 0.3, 0.05) * 0.3 }
        out = 1000.times.map { |i|
          run(s) { wire :"lead/glide/time", :velocity, 0 } if cabled && i == 60
          run(s) { unwire :"lead/glide/time/velocity" } if cabled && i == 120
          run(s) { turn :"lead/glide/time", 0.25, over: 2.bars } if i == 150
          s.process_buffer[0].dup
        }
        s.close
        @sessions.delete(s)
        out
      }
      expect(moved[1].each_index.find { |i| moved[1][i] != moved[0][i] }).to be_nil
    end

    # (the voices built with a cable on kept its map node in their graph
    # once it was unwired, and the next cable went into that one too)
    it 'puts a cable only where the voice reads the knob, in voices built with one that is gone' do
      voice = proc { |v| v.hz.saw.lp4(700).proc { |b| b } * v.amp_env(0.002, 0.15, 0.3, 0.05) * 0.3 }
      s = two_notes(2, &voice)
      steps = {
        60 => proc { wire :"lead/lp4/cutoff", :aftertouch, 0.5.oct }, 120 => proc { track(:lead) { |c| c.synth(voices: 2, seed: 3, &voice) } },
        450 => proc { unwire :"lead/lp4/cutoff/aftertouch" }, 500 => proc { wire :"lead/lp4/cutoff", :aftertouch, 0.5.oct },
      }
      520.times do |i|
        run(s, &steps[i]) if steps[i]
        s.process_buffer
      end
      lanes = s.knob_named(:"lead/lp4/cutoff").cables.first.lanes
      expect(lanes.map { |l| l.node.class }.uniq).to eq([MB::Sound::GraphNode::FourPole])
      expect(lanes.map { |l| [l.synth, l.stream.index] }.uniq.length).to eq(lanes.length)
    end

    # (on trunk the sleeping voices never read the pressure they share with
    # the one that plays, so it overflowed their branches of its Tee)
    it 'plays an aftertouch cable while one voice holds a note and the others sleep through it, plans off' do
      enabled = MB::Sound::Plan.enabled
      MB::Sound::Plan.enabled = false
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) {
        clip = events([0r, 5/8r, 48, 0.9], [1/16r, 1/16r, 60, 0.5], [1/8r, 1/16r, 64, 0.5], [13/16r, 1/16r, 60, 0.5], length: 1r, controls: { pressure: { points: [[0r, 0.0], [1/2r, 0.5], [7/8r, 0.1]] } }).loop
        track(:lead, clip) { |c| c.synth(voices: 3) { |v| v.hz.saw.proc { |b| b }.lp4(700) * v.amp_env(0.002, 0.1, 0.5, 0.05) * 0.3 } }
        bg :lead
      }
      out = 900.times.map { |i|
        run(s) { wire :"lead/lp4/cutoff", :aftertouch, 0.3.oct } if i == 100
        s.process_buffer[0].dup
      }
      expect(out[750..770].map { |b| b.abs.max }.max).to be > 0.05
    ensure
      MB::Sound::Plan.enabled = enabled
    end

    # (a build finds its lanes' graphs, plans them, and only then what they
    # read asleep; a cable may land in between, from another thread)
    it 'keeps up with a change that lands while the voices are being built' do
      play = ->(late) {
        MB::Sound.rewind
        clip = MB::Sound.events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 52, 0.4], length: 1r, controls: { cc75: { points: [[0r, 0.5], [1/4r, 0.7], [3/4r, 0.4]] } }).loop
        envs = []
        if late
          allow_any_instance_of(MB::Sound::Synth).to receive(:setup_idle_skipping).and_wrap_original { |m, *args|
            envs.each_with_index { |e, i| m.receiver.rewire_lane(i, e) { e.decay = 0.25 } }
            m.call(*args)
          }
        end
        syn = clip.synth(voices: 2, spares: 0) { |v|
          envs << (e = v.amp_env(0.002, late ? 0.1 : 0.25, 0, 0.05))
          v.hz.saw.proc { |b| b }.lp4(v.env(0.002, 0.1, 0, 0.05).around(500, 2.oct)) * e
        }
        out = 1000.times.map { syn.sample(256).dup }
        [out, syn.skipped_lanes.length]
      }
      # (plans hand the lanes the controllers they share themselves)
      enabled = MB::Sound::Plan.enabled
      MB::Sound::Plan.enabled = false
      late, asleep = play.call(true)
      expect(asleep).to eq(2)
      expect(late).to eq(play.call(false)[0])
    ensure
      MB::Sound::Plan.enabled = enabled
    end

    # Blocks of a track of short notes whose envelope times follow moving
    # controllers, with +at+ { block index => proc run at the console }: the
    # cables have amounts of 0, so they change nothing.
    def controlled(at = {}, count:, notes: [[0r, 48, 0.9], [1/2r, 55, 0.6]], voices: 3, size: 256, decay: [[0r, 0.3], [1/4r, 0.8], [1/2r, 0.2], [3/4r, 0.9]], &voice)
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size)
      @sessions << s
      run(s) {
        clip = events(*notes.map { |on, note, vel| [on, 1/16r, note, vel] }, length: 1r, controls: {
          cc75: { points: decay }, cc72: { points: [[0r, 0.4], [1/3r, 0.7], [7/8r, 0.45]] },
          cc73: { points: [[0r, 0.6], [1/2r, 0.4]] }, pressure: { points: [[0r, 0.0], [7/16r, 0.9], [5/8r, 0.1]] }
        }).loop
        track(:lead, clip) { |c| c.synth(voices: voices, seed: 3, &voice) }
        bg :lead
      }
      count.times.map { |i|
        at[i]&.then { |op| run(s, &op) }
        s.process_buffer[0].dup
      }
    end

    def expect_unchanged(got, plain, label = nil)
      expect(plain.last(plain.length * 3 / 4).map { |b| b.abs.max }.max).to be > 0.01
      first = got.each_index.find { |i| got[i] != plain[i] }
      expect(first).to be_nil, "#{label}: differs from block #{first}"
    end

    sleeper = proc { |v| v.hz.saw.lp4(v.env(0.001, 0.1, 0, 0.05, gm: true).around(500, 2.oct)).proc { |b| b } * v.amp_env(0.001, 0.1, 0.0, 0.05, gm: true) * 0.3 }

    # (stopped the track, about three seconds after the last: a branch
    # replaced by a cable was kept in step only while its voice slept)
    it 'plays on after many cables on envelope times that follow controllers' do
      at = {
        63 => proc { wire :"lead/lp4/cutoff/env/attack", :velocity, 0 }, 136 => proc { wire :"lead/amp_env/release", :velocity, 0 },
        156 => proc { wire :"lead/amp_env/decay", :velocity, 0 }, 158 => proc { undo; redo! },
        343 => proc { wire :"lead/lp4/cutoff/env/release", :aftertouch, 0 }, 425 => proc { wire :"lead/lp4/cutoff/env/decay", :velocity, 0 },
        625 => proc { wire :"lead/amp_env/decay", :aftertouch, 0 }
      }
      notes = [[0r, 48, 0.9], [3/16r, 72, 0.4], [1/2r, 50, 0.4], [9/16r, 74, 0.6]]
      expect_unchanged(controlled(at, count: 1350, notes: notes, &sleeper), controlled(count: 1350, notes: notes, &sleeper))
    end

    # (the note then began with the controller's value of a block or more
    # before: the new branch was brought up to time only once the rebuilt
    # plan was reading it)
    it 'has the controller on time in a note that starts as a cable lands' do
      voice = proc { |v| v.hz.saw.lp4(900) * v.amp_env(0.002, 0.15, 0.0, 0.05, gm: true) * 0.4 }
      plain = controlled(count: 700, &voice)
      # (the note starts at block 562.5)
      (560..564).each { |on| expect_unchanged(controlled({ on => proc { wire :"lead/amp_env/decay", :velocity, 0 } }, count: 700, &voice), plain, "wired at #{on}") }
    end

    # (played with its controller 7 ms early from the last on: once a Tee has
    # one branch left, that reads the source itself, and the frames others
    # had buffered for it are not still to come)
    it 'has the controller on time after a cable that lands as the one voice falls asleep' do
      voice = proc { |v| v.hz.saw.proc { |b| b }.lp4(900) * v.amp_env(0.001, 0.1, 0.0, 0.05, gm: true) * v.pressure.at(0.2..0.4) }
      opts = { count: 600, voices: 1, size: 512, notes: [[0r, 48, 0.9], [3/16r, 72, 0.4], [1/2r, 50, 0.4], [9/16r, 74, 0.6]] }
      at = {
        38 => proc { wire :"lead/amp_env/release", :velocity, 0 }, 45 => proc { wire :"lead/amp_env/decay", :aftertouch, 0 },
        93 => proc { wire :"lead/amp_env/attack", :velocity, 0 }, 219 => proc { wire :"lead/amp_env/release", :aftertouch, 0 },
        296 => proc { unwire :"lead/amp_env/decay/aftertouch" }, 329 => proc { wire :"lead/amp_env/decay", :aftertouch, 0 }
      }
      expect_unchanged(controlled(at, **opts, &voice), controlled(**opts, &voice))
    end

    # Runs for #controlled: a cable of amount 0 on +path+ at block +on+, the
    # plan worker held back from then until block +release+.
    def wired_with_late_worker(path, on, release)
      MB::Sound::Plan.rebuilds = :background
      held = []
      hold = -> { allow(MB::Sound::Plan::Worker).to receive(:submit) { |job| held << job } }
      let_go = -> {
        expect(held).not_to be_empty
        allow(MB::Sound::Plan::Worker).to receive(:submit).and_call_original
        held.each { |job| MB::Sound::Plan::Worker.submit(job) }
      }
      at = { on => proc { hold.call; wire path, :velocity, 0 }, release => proc { let_go.call } }
      (1..20).each { |i| at[release + i] = proc { sleep 0.01 } } # (blocks render faster than the worker builds)
      at
    end

    # (the controller, which the voices share, stayed behind for good by what
    # of that buffer they had slept)
    it 'has the controller on time after a cable that lands as every voice falls asleep' do
      voice = proc { |v| v.hz.saw.proc { |b| b }.lp4(900) * v.amp_env(0.001, 0.1, 0.0, 0.05, gm: true) * v.pressure.at(0.2..0.4) }
      opts = { count: 500, size: 512, notes: [[0r, 48, 0.9], [3/16r, 72, 0.4], [1/2r, 50, 0.4], [9/16r, 74, 0.6]] }
      plain = controlled(**opts, &voice)
      [266, 326].each { |on| expect_unchanged(controlled(wired_with_late_worker(:"lead/amp_env/decay", on, on + 5), **opts, &voice), plain, "wired at #{on}") }
    end

    # A voice that never sleeps; those that do, falling asleep and waking
    # inside a buffer; and a layer that sleeps while its voice rings on.
    late = {
      never: [3, 256, :"lead/amp_env/decay", proc { |v| v.hz.saw.lp4(500) * v.amp_env(0.002, 0.15, 0.3, 0.05, gm: true) * 0.3 }],
      'one voice' => [1, 256, :"lead/amp_env/decay", sleeper],
      sleepers: [3, 800, :"lead/amp_env/decay", sleeper],
      layer: [1, 800, :"lead/lp4/cutoff/env/decay", proc { |v|
        MB::Sound::GraphNode::SubLane.new(sleeper.call(v), notes: v, wake: ->(e) { e.type != :note_on || e.note > 45 }).outputs[0] + v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 2.5) * 0.1
      }],
    }
    late.each do |label, (voices, size, path, voice)|
      # (the first stopped the Session: the new branch had overflowed)
      it "plays on, the controller on time, when the plan worker is more than a second late (#{label})" do
        block = ->(n) { (n * 256.0 / size).round }
        notes = [[0r, 40, 0.9], [3/16r, 72, 0.4], [1/2r, 43, 0.4], [9/16r, 74, 0.6], [13/16r, 76, 0.8]]
        opts = { count: block.(900), notes: notes, voices: voices, size: size, decay: 64.times.map { |i| [Rational(i, 64), i.even? ? 0.1 : 0.9] } }
        plain = controlled(**opts, &voice)
        # (375 blocks of 256 are 2 s)
        at = wired_with_late_worker(path, block.(100), block.(475))
        expect_unchanged(controlled(at, **opts, &voice), plain, label)
      end
    end

    it 'ends as it would without a cable where an input the voices share ends as the cable lands' do
      # (the level ends inside block 469, with every voice)
      voice = -> {
        level = 3.hz.lfo.at(0.4..1.0).for(2.503)
        proc { |v| v.hz.saw.lp4(700) * v.amp_env(0.002, 0.15, 0.2, 0.05, gm: true) * level * 0.3 }
      }
      notes = [[0r, 48, 0.9], [1/4r, 72, 0.4], [7/16r, 50, 0.7], [15/32r, 74, 0.6]]
      plain = controlled(count: 520, notes: notes, &voice.call)
      expect(plain[460..468].map { |b| b.abs.max }.max).to be > 0.004
      expect(plain.last(40).map { |b| b.abs.max }.max).to eq(0)
      [439, 467, 468, 469, 470].each do |on|
        at = { on => proc { wire :"lead/amp_env/decay", :velocity, 0 } }
        expect_unchanged(controlled(at, count: 520, notes: notes, &voice.call), plain, "wired at #{on}")
      end
    end

    it 'plays a new instrument swapped in while a cable is on' do
      swap = proc { track(:lead) { |c| c.synth(voices: 1) { |v| v.hz.square.proc { |b| b } * v.amp_env(0.002, 0.15, 0.1, 0.05) * 0.2 } } }
      out = rests(voices: 1, at: { 150 => proc { wire :"lead/amp_env/decay", :velocity, 0.2 }, 330 => swap })
      peak = ->(range) { out[range].flatten(1).map { |c| c.abs.max }.max }
      expect(peak.(930..960)).to be > 0.01
      expect(peak.(1120..1149)).to be > 0.01
    end
  end
end

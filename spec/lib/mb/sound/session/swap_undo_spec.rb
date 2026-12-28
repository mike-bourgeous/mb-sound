# Undo of a track's new instrument or patch brings the sound before it back
# whole: each knob's value, and beside it its kind (seconds or a tempo
# length), range, and the numbers the code wrote.  acid and house_bass both
# have an amp envelope decay at :"lead/env/decay", acid's in seconds,
# house_bass's a tempo length; after acid, house_bass, `undo`, acid's 0.671 s
# was a tempo length, `turn :"lead/env/decay", 2.0` was refused, and `ruby
# :lead` printed the bass's 0.1875 as acid's own.
RSpec.describe('undo of an instrument swap', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  # Runs each line, then past the next bar.
  def run(s, *lines)
    lines.each do |l|
      l = "track :lead, seq(C3).n4.loop, L.inst.#{l}" if %w[acid house_bass].include?(l)
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(l) } }.to output(/.*/).to_stdout
      130.times { s.process_buffer }
    end
  end

  # Every cell of :lead: [value, kind, range, written, defined].
  def cells(s)
    s.container_track(:lead).knobs.select(&:cell).to_h { |k|
      [k.name, [k.latest_value, k.spec.param.type, k.spec.param.magnitude_range, k.cell.written, k.cell.defined]]
    }
  end

  def ruby(s) = MB::Sound::Session.with_context(session: s) { MB::Sound.ruby(:lead) }

  { 'while it plays' => ['bg :lead'], 'while it does not' => [] }.each do |how, start|
    %w[acid house_bass].permutation.each do |a, b|
      it "brings #{a} back whole after #{b}, #{how}, and redo #{b}" do
        fresh = session
        run(fresh, b, *start)
        s = session
        run(s, a, *start)
        was = cells(s)
        run(s, b)
        after = cells(s)
        # (the swap itself: what the new sound is alone, for the cells it reads)
        cells(fresh).each { |n, c| expect(after[n].values_at(0, 1, 3)).to eq(c.values_at(0, 1, 3)), "#{n}: #{after[n].inspect}, alone #{c.inspect}" }
        2.times do
          run(s, 'undo')
          expect(cells(s).slice(*was.keys)).to eq(was)
          expect(s.container_track(:lead).knobs.select { |k| k.cell && s.knob_named(k.name).equal?(k) && k.edited? }).to eq([])
          run(s, 'redo!')
          expect(cells(s).slice(*after.keys)).to eq(after)
        end
        run(s, 'undo')
        run(s, a == 'acid' ? 'turn :"lead/env/decay", 2.0' : 'turn :"lead/env/decay", 1.n8')
        expect(s.knob_named(:"lead/env/decay").latest_value).to eq(a == 'acid' ? 2.0 : 0.125)
      end
    end
  end

  it 'prints the plain instrument again, and keeps a turn made before the swap' do
    s = session
    run(s, 'acid', 'bg :lead', 'house_bass', 'undo')
    expect { ruby(s) }.to output(/track :lead, lead, :acid\n/).to_stdout
    s = session
    run(s, 'acid', 'bg :lead', 'turn :"lead/env/decay", 2.0', 'house_bass', 'undo')
    k = s.knob_named(:"lead/env/decay")
    expect([k.latest_value, k.spec.param.type, k.cell.written, k.cell.defined]).to eq([2.0, :seconds, 0.671, 0.671])
    run(s, 'undo')
    expect([k.latest_value, k.edited?]).to eq([0.671, false])
  end

  # (the numbers a redefined block changed were turned after its undo step
  # had closed: undo put the code back and left 900 playing)
  it "turns a redefined patch block's numbers back too, playing or not" do
    block = ->(cut, decay) { "track(:lead, seq(C3).n4.loop) { |c| c.synth { |v| v.hz.saw.lp4(#{cut}) * v.amp_env(0.01, #{decay}, 0.5, 0.2) } }" }
    [['bg :lead'], []].each do |start|
      s = session
      run(s, block.(800, '1.n8'), *start)
      was = cells(s)
      run(s, block.(900, '0.4'))
      after = cells(s)
      expect(after[:"lead/lp4/cutoff"].first).to eq(900)
      run(s, 'undo')
      expect(cells(s)).to eq(was)
      run(s, 'redo!')
      expect(cells(s)).to eq(after)
    end
  end

  it 'leaves the cells as they were when the new patch is refused' do
    s = session
    run(s, 'acid')
    was = cells(s)
    live = MB::Sound.live?
    expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval('track(:lead) { |c| c.synth { |v| v.hz.saw * v.env(0.1, 1.n8, 0.2, 0.3) }.no_such_method }') } }.to raise_error(StandardError)
    expect(cells(s)).to eq(was)
  ensure
    MB::Sound.live = live unless live.nil?
  end

  # Runs each line, then +blocks+ buffers (one: well inside its bar).
  def quick(s, *lines, blocks: 1)
    lines.each do |l|
      l = "track :lead, seq(C3).n4.loop, L.inst.#{l}" if l.match?(/\A\w+\z/) && l != 'undo'
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(l) } }.to output(/.*/).to_stdout
      blocks.times { s.process_buffer }
    end
  end

  def values(s) = cells(s).transform_values(&:first)

  # (a line that follows another before its bar builds on the numbers that
  # one queued, not on those still playing)
  describe 'lines typed before the last one landed' do
    let(:block) { 'track(:lead) { |c| c.synth { |v| v.hz.saw.lp4(500) * v.env(0.05, 0.1, 0.7, 0.2) } }' }

    def alone(*lines)
      s = session
      run(s, *lines)
      values(s)
    end

    it 'undoes the second of two like lines back to the first' do
      want = alone('track :lead, seq(C3).n4.loop, L.inst.ladder_lead', 'bg :lead')
      s = session
      run(s, 'acid', 'bg :lead', block)
      quick(s, 'ladder_lead', 'ladder_lead')
      run(s, 'undo')
      expect(values(s).slice(*want.keys)).to eq(want)
    end

    it 'undoes a block back to the instrument queued before it' do
      want = alone('acid', 'bg :lead')
      s = session
      run(s, 'house_bass', 'bg :lead')
      quick(s, 'ladder_lead', 'acid', block)
      130.times { s.process_buffer }
      run(s, 'undo')
      expect(values(s).slice(*want.keys)).to eq(want)
    end

    it "keeps the new instrument's panel when its line is typed twice" do
      %w[init ladder_lead acid].each do |name|
        want = alone("track :lead, seq(C3).n4.loop, L.inst.#{name}", 'bg :lead')
        s = session
        run(s, 'track :lead, seq(C3).n4.loop, L.inst.pulse_bass', 'bg :lead')
        quick(s, name, name)
        130.times { s.process_buffer }
        expect(values(s).slice(*want.keys)).to eq(want)
      end
    end

    it 'turns nothing early: the sound playing keeps its numbers to the bar' do
      s = session
      run(s, 'acid', 'bg :lead')
      quick(s, 'ladder_lead', 'ladder_lead')
      heard = -> { s.heard_view { s.knob_named(:"lead/env/decay") }.value }
      expect(heard.()).to eq(0.671)
      130.times { s.process_buffer }
      expect(heard.()).to eq(0.4)
    end
  end

  it 'lands at once when nothing plays, stopped inside a bar' do
    s = session
    run(s, 'acid', 'bg :lead')
    quick(s, 'stop :lead, at: :now', blocks: 40)
    100.times { s.process_buffer }
    expect(s.idle?).to eq(true)
    expect(s.now % 1).not_to eq(0)
    was = cells(s)
    quick(s, 'house_bass', 'undo', blocks: 3)
    expect(cells(s)).to eq(was)
    expect(MB::Sound::GraphIO.dump(s.arrangement, name: 'stopped')).to match(/^track :lead, .*:acid$/)
  end

  it 'plays a sound changed while stopped at its numbers from the first note' do
    heard = [%w[ladder_lead], %w[acid ladder_lead acid ladder_lead]].map { |names|
      s = session
      MB::Sound.seed(1)
      quick(s, *names, blocks: 0) # (none rendered: a glide would be heard)
      MB::Sound.seed(1)
      quick(s, 'bg :lead', blocks: 0)
      Numo::DFloat.hstack(Array.new(20) { s.process_buffer[0].dup })
    }
    expect(heard[0].abs.max).to be > 0.01
    expect(heard[1]).to eq(heard[0])
  end

  it "forgets a redefined block's old routes: an ending finds the new one" do
    s = session
    run(s, 'track(:lead, seq(C3).n4.loop) { |c| c.synth { |v| v.hz.saw * v.env(0.01, 0.1, 0.7, 0.2) } }', 'bg :lead')
    run(s, 'track(:lead) { |c| c.synth { |v| v.hz.saw.lp4(v.env(0.01, 0.1, 0.7, 0.2) * 900 + 200) } }')
    run(s, 'turn :"lead/env/attack", 0.2')
    expect(s.knob_named(:"lead/lp4/cutoff/env/attack").latest_value).to eq(0.2)
  end

  # The track's line in the saved set.
  def saved(s) = MB::Sound::GraphIO.dump(s.arrangement, name: 'swap_undo')[/^track :lead.*/]

  it 'prints an instrument plain when it is put on again after an undo' do
    [['bg :lead'], []].each do |start|
      s = session
      run(s, 'track :lead, seq(C3).n4.loop, L.inst.acid', *start)
      2.times { run(s, 'track :lead, seq(C3).n4.loop, L.inst.ladder_lead', 'undo') }
      run(s, 'track :lead, seq(C3).n4.loop, L.inst.ladder_lead')
      expect(saved(s)).to end_with(':ladder_lead')
      k = s.knob_named(:"lead/cutoff")
      expect([k.latest_value, k.cell.written, k.cell.defined]).to eq([700.0, 700.0, 700.0])
    end
  end

  it 'gives lines typed after an undo, in its bar, their own numbers' do
    block = 'track(:lead) { |c| c.synth { |v| v.hz.saw.lp4(500) * v.env(0.05, 0.1, 0.7, 0.2) } }'
    [[%w[ladder_lead], [block], %w[undo init acid], 'acid'], [%w[acid], %w[ladder_lead], %w[undo ladder_lead], 'ladder_lead'],
     [%w[acid], %w[house_bass], %w[undo house_bass], 'house_bass']].each do |first, landed, typed, last|
      fresh = session
      run(fresh, "track :lead, seq(C3).n4.loop, L.inst.#{last}", 'bg :lead')
      s = session
      run(s, "track :lead, seq(C3).n4.loop, L.inst.#{first[0]}", 'bg :lead')
      run(s, *landed.map { |l| l.include?('(') ? l : "track :lead, seq(C3).n4.loop, L.inst.#{l}" })
      quick(s, *typed)
      130.times { s.process_buffer }
      expect(values(s).slice(*values(fresh).keys)).to eq(values(fresh)), typed.inspect
    end
  end

  it "keeps a kit's edit through its line typed again in a scene without that voice, and undo" do
    s = session
    run(s, "track :lead, grid(16, kick: 'x...', snare: '..x.').loop, L.kit.tr909", "scene :a, lead: grid(16, kick: 'x...').loop", "scene :b, lead: grid(16, kick: 'x...', snare: '..x.').loop",
        'go :b', 'turn :"lead/snare/env[1]/sustain", 0.8', 'go :a')
    run(s, "track :lead, grid(16, kick: 'x...').loop, L.kit.tr909", 'undo')
    expect(s.knob_named(:"lead/snare/env[1]/sustain").latest_value).to eq(0.8)
  end

  # (the line's undo waits for its bar; the turn's, right after it, landed
  # before it and was overwritten)
  describe 'undo of a turn right after the undo of the line that followed it' do
    ladder = 'track :lead, seq(C3).n4.loop, L.inst.ladder_lead'
    acid = 'track :lead, seq(C3).n4.loop, L.inst.acid'
    block = ->(a) { "track(:lead, seq(C3).n4.loop) { |c| c.synth { |v| v.hz.saw * v.env(#{a}, 0.1, 0.7, 0.2) } }" }
    {
      'the same instrument again' => [ladder, ladder, 0.003],
      'another instrument' => [ladder, acid, 0.003],
      'a redefined block' => [block.(0.01), block.(0.02), 0.01],
    }.each do |what, (first, second, want)|
      it "puts the turn back too, and redo brings both: #{what}" do
        s = session
        run(s, first, 'bg :lead', 'turn :"lead/env/attack", 0.05', second)
        after = values(s)
        quick(s, 'undo', 'undo')
        130.times { s.process_buffer }
        k = s.knob_named(:"lead/env/attack")
        expect(k.latest_value).to eq(want)
        expect(k.edited?).to eq(false)
        expect(saved(s).to_s).not_to include('with(')
        quick(s, 'redo!', 'redo!')
        130.times { s.process_buffer }
        expect(values(s)).to eq(after)
      end
    end
  end
end

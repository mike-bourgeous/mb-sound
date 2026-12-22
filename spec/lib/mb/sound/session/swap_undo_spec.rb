# Undo of a track's new instrument or patch brings the sound before it back
# whole: each knob's value, and beside it its kind (seconds or a tempo
# length), range, and the numbers the code wrote.  acid and house_bass both
# have an amp envelope decay at :"lead/env/decay", acid's in seconds,
# house_bass's a tempo length; after acid, house_bass, `undo`, acid's 3.5 s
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
    expect([k.latest_value, k.spec.param.type, k.cell.written, k.cell.defined]).to eq([2.0, :seconds, 3.5, 3.5])
    run(s, 'undo')
    expect([k.latest_value, k.edited?]).to eq([3.5, false])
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
end

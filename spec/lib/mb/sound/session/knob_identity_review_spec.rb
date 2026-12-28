# K40's second adversarial review (knobs fixes 3, review-2.md): each
# finding taken here replayed as an example that failed before its fix.
RSpec.describe('inner knob identity (K40): review 2', :aggregate_failures) do
  R2_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)

  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after do
    @sessions&.each(&:close)
    MB::Sound.rewind
  end

  def session(channels: 1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: channels, sleep: false), realtime: false, buffer_size: 512, channels: channels)
    (@sessions ||= []) << s
    s
  end

  def run(s, blocks = 4, &block)
    MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) } if block
    blocks.times { s.process_buffer }
  end

  def load(text)
    s = session
    MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s) }
    4.times { s.process_buffer }
    s
  end

  def dump(s) = MB::Sound::GraphIO.dump(s.arrangement, name: 'r2')

  # The cell knob of track +name+ whose code wrote +written+ at a path
  # ending +leaf+.
  def cell_written(s, name, leaf, written)
    c = s.container?(name)
    c.entries.values.map(&:knob).compact.uniq.find { |k| k.cell&.container.equal?(c) && k.name.to_s.end_with?(leaf) && k.cell.written == written }
  end

  it '1: assign binds a path no knob has yet, as before' do
    s = session
    run(s) { track(:a, R2_RIFF) { |v| v.hz.saw.lp4(800) * 0.3 } }
    b = MB::Sound::Session.with_context(session: s) { s.assign(:"a/later/cutoff", cc: 74) }
    expect(b.target).to eq(:"a/later/cutoff")
  end

  it '1: assign on an ambiguous ending raises naming the full routes' do
    s = session
    run(s) {
      track(:a, R2_RIFF) { |v|
        vib = v.env(0.5, 0.5, 1, 0.5)
        f = v.env(0.01, 0.3, 0.2, 0.4)
        (v.hz + vib * 3).tone.saw.lp4(f.around(800.hz, 2.oct)).named('filter') * v.amp_env(0.02, 0.1, 0.7, 0.25) * 0.5
      }
      bg :a
    }
    expect { MB::Sound::Session.with_context(session: s) { s.assign(:"a/env/attack", cc: 74) } }.to raise_error(ArgumentError, /a\/filter\/env\/attack.*a\/filter\/cutoff\/env\/attack/)
  end

  # Unnamed envelopes whose call order and route order disagree, so a load
  # renaming one line at a time swapped or lost them: two at the output
  # whose old keys swap (env <-> env[1]); three whose old keys chain (env[2]
  # -> env -> env[1] -> the filter's env).
  R2_SWAP = proc { |v|
    e1 = v.env(0.01, 0.1, 0.7, 0.2)                   # old env, new env[1]
    e2 = v.env(0.02, 0.1, 0.7, 0.2)                   # old env[1], new env
    v.hz.saw * e2 * e1 * 0.3
  }
  R2_CHAIN = proc { |v|
    top1 = v.env(0.01, 0.1, 0.7, 0.2)                 # old env, new env[1]
    cut = v.env(0.02, 0.3, 0.2, 0.4)                  # old env[1], new filter/cutoff/env
    top2 = v.env(0.03, 0.1, 0.7, 0.2)                 # old env[2], new env
    v.hz.saw.lp4(cut.around(800.hz, 2.oct)).named('filter') * top2 * top1 * 0.3
  }

  it '3: a scene or section value typed as an ending saves as its full route' do
    s = session
    run(s) {
      track(:a, R2_RIFF) { |v|
        f = v.env(0.01, 0.3, 0.2, 0.4)
        v.hz.saw.lp4(f.around(800.hz, 2.oct)).named('filter') * v.amp_env(0.02, 0.1, 0.7, 0.25) * 0.5
      }
      scene :b, a: R2_RIFF, "a/env/attack": 0.2
      scene :c, a: { clip: R2_RIFF, "env/attack": 0.25 }
      section :x, 4.bars, "a/env/sustain": 0.3
    }
    expect(s.arrangement.scenes[:b].values.keys).to include(:"a/filter/cutoff/env/attack")
    expect(s.arrangement.scenes[:c].values.keys).to include(:"a/filter/cutoff/env/attack")
    text = dump(s)
    expect(text).not_to match(/"(a\/)?env\/(attack|sustain)"/)
    expect(text.scan('filter/cutoff/env/attack').length).to be >= 2
    expect(text).to include('filter/cutoff/env/sustain')
  end

  it '5: with takes the shortest unique ending, and an unknown path suggests full routes' do
    s = session
    run(s) { track :lead, R2_RIFF, MB::Sound::L.inst.init.with(env: { attack: 0.03 }); bg :lead }
    expect(s.knobs[:"lead/filter/cutoff/env/attack"].cell.defined).to be_within(1e-12).of(0.03)
    t = session
    expect {
      run(t) { track :lead, R2_RIFF, MB::Sound::L.inst.init.with(env: { atack: 0.03 }) }
    }.to raise_error(/filter: \{ cutoff: \{ env: \{ attack:/)
  end

  describe '14: a strip read before it folds' do
    # (built as at the console, where sums are strips: a named player's
    # graph is a container)
    def build(read_first)
      s = session
      was = MB::Sound.instance_variable_get(:@live)
      MB::Sound.live = true
      run(s, 2) {
        mix = 110.hz.saw * 0.3 + 165.hz.square * 0.2
        early = mix * 2 if read_first
        plus = mix + 1
        early ||= mix * 2
        bg :x, plus * 0.1 + early * 0.1
      }
      s
    ensure
      MB::Sound.live = was
    end

    [true, false].each do |rf|
      it "keeps one knob per wire, and its turn reaches both sums and the printed code (read first: #{rf})" do
        s = build(rf)
        c = s.container?(:x)
        saws = c.entries.keys.grep(/saw\.level/)
        expect(saws.length).to eq(1), saws.inspect
        MB::Sound::Session.with_context(session: s) { s.turn(:"x/#{saws.first}", 0.9, smooth: 0) }
        2.times { s.process_buffer }
        code = MB::Sound::Session.with_context(session: s) { c.to_ruby }
        expect(code).to include('0.9')
        expect(code).not_to include('* 0.3')
      end
    end
  end
end

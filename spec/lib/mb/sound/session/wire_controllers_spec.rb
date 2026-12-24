# `wire :"lead/cutoff", :modwheel, 2.oct`: the controllers of a track's own
# notes as cable sources by name or number, and `unwire :"lead/cutoff"` taking
# every cable of a parameter off (his notes of 2026-12-22, the first evening on
# knobs-own-1).
RSpec.describe('wiring controllers and unwiring a parameter', :aggregate_failures) do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.live = false
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256).tap { |s| @sessions << s }
  end

  # A held chord while controller +number+ rises and falls, its lp4's cutoff
  # moved by +written+ in the code or as +wire+ says; the blocks.
  def played(number: 1, written: nil, blocks: 400, &wire)
    s = session
    run(s) {
      clip = events([0r, 1r, 48, 0.9], [0r, 1r, 55, 0.5], length: 1r, controls: { "cc#{number}": { points: [[1/16r, 0.0], [1/4r, 0.9], [3/4r, 0.2]] } }).loop
      track(:lead, clip) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(written ? written.call(v) : 500) * v.amp_env } }
      bg :lead
    }
    run(s, &wire) if wire
    [Array.new(blocks) { s.process_buffer.map(&:dup) }, s]
  end

  { modwheel: 1, breath: 2, sustain: 64 }.each do |word, number|
    it "plays wire's #{word.inspect} as controller #{number} written in code, bit for bit" do
      code, = played(number: number, written: ->(v) { v.cc(number).around(500, 2.oct) })
      plain, = played(number: number)
      wired, s = played(number: number) { wire :'lead/lp4/cutoff', word, 2.oct }
      expect(wired).to eq(code)
      expect(wired).not_to eq(plain)
      expect(s.knob_named(:'lead/lp4/cutoff').cables.map(&:name)).to eq([word])
    end
  end

  it 'takes any controller as cc(n), and says so when it is given a range' do
    code, = played(number: 74, written: ->(v) { v.cc(74).around(500, 2.oct) })
    wired, s = played(number: 74) { wire :'lead/lp4/cutoff', cc(74), 2.oct }
    expect(wired).to eq(code)
    expect(s.knob_named(:'lead/lp4/cutoff').cables.map(&:name)).to eq([:cc74])
    expect { run(s) { wire :'lead/lp4/cutoff', cc(74, 0.2..0.5), 2.oct } }.to raise_error(ArgumentError, /the amount says how far cc\(74\) moves it/)
    # (it said "No track :"lead/lp4/cutoff" to wire")
    expect { run(s) { wire :'lead/lp4/cutoff', 'nonsense', 2.oct } }.to raise_error(ArgumentError, /give the source/)
  end

  it 'takes every cable of a parameter off by its path, one undo step, and says when it has none' do
    _, s = played(blocks: 4) { wire :'lead/lp4/cutoff', :key, 1.oct; wire :'lead/lp4/cutoff', :key, 2.oct; wire :'lead/lp4/cutoff', 0.3.hz.lfo, 1.oct }
    k = s.knob_named(:'lead/lp4/cutoff')
    names = k.cables.map(&:name)
    expect(names.length).to eq(3)
    amounts = -> { s.knobs.keys.grep(/amount\z/).sort }
    had = amounts.call
    run(s) { unwire :'lead/lp4/cutoff' }
    4.times { s.process_buffer }
    expect(k.cables).to be_empty
    expect(amounts.call).to be_empty
    run(s) { undo }
    4.times { s.process_buffer }
    expect(k.cables.map(&:name)).to match_array(names)
    expect(amounts.call).to eq(had)

    run(s) { undo; undo; undo }
    4.times { s.process_buffer }
    # (it said "No stream is wired into :"lead/lp4/cutoff"")
    expect { run(s) { unwire :'lead/lp4/cutoff' } }.to raise_error(ArgumentError, /is a parameter, not a cable; it has no cables/)
  end
end

# Live per-note cables (GraphNode::Knob::MemberCable) in voices with a part
# inside `.oversample`: what a change gives a node there to read runs at that
# node's rate and starts where the others at that rate are.  Before, wiring
# there was refused, and unwiring gave the envelope a controller at the
# session's rate: read twice as fast as the others, it stopped the track.
RSpec.describe('live cables inside .oversample', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    @rebuilds = MB::Sound::Plan.rebuilds
    @enabled = MB::Sound::Plan.enabled
    MB::Sound::Plan.rebuilds = :next_span
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    MB::Sound::Plan.enabled = @enabled
    @sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  # (a decay scaled by CC 75, which the filter's envelope reads too)
  voices = {
    envelope: ->(v, x) { v.hz.saw.lp4(v.env(0.001, 0.1, 0, 0.05, gm: true).around(500, 2.oct)) * v.amp_env(0.001, 0.1, 0.1, 0.05, gm: true).oversample(x) * 0.3 },
    voice: ->(v, x) { (v.hz.saw.lp4(v.env(0.001, 0.1, 0, 0.05, gm: true).around(500, 2.oct)) * v.amp_env(0.001, 0.1, 0.1, 0.05, gm: true) * 0.3).oversample(x) },
  }.freeze

  # +count+ blocks of a track, its controller stepping on every note, with
  # +at+ { block => what to do then }; the first bar starts at block 0 and
  # each is 187.5 blocks.
  def play(voice, at = {}, count: 560, from: voice)
    MB::Sound.rewind
    MB::Sound.bpm(240)
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    run = ->(&b) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&b) } }
    notes = [[0r, 1/8r, 45, 0.9], [3/16r, 1/16r, 60, 0.4], [1/2r, 1/8r, 50, 0.6], [11/16r, 1/16r, 64, 0.8]]
    clip = MB::Sound.events(*notes, length: 1r, controls: { cc75: { points: notes.each_with_index.map { |n, i| [n[0], [0.2, 0.8, 0.5, 0.3][i]] } } }).loop
    run.() { track(:lead, clip) { |c| c.synth(voices: 2, seed: 3, &from) }; bg :lead }
    count.times.map { |i|
      op = at[i]
      op == :rerun ? run.() { track(:lead) { |c| c.synth(voices: 2, seed: 3, &voice) } } : (run.(&op) if op)
      s.process_buffer[0].dup
    }
  end

  def off(got, want, from = 0)
    got[from..].zip(want[from..]).map { |a, b| (a - b).abs.max }.max
  end

  on = proc { wire :"lead/amp_env/decay", :velocity, 0 }
  gone = proc { unwire :"lead/amp_env/decay/velocity" }

  # (the reader an unwire puts back was at the session's rate, and no cable
  # could follow it)
  it 'comes back with undo where no controller moves its parameter' do
    voice = proc { |v| (v.hz.saw.lp4(700) * v.amp_env(0.001, 0.1, 0.2, 0.05) * 0.3).oversample(2) }
    plain = proc { |v| v.hz.saw.lp4(700) * v.amp_env(0.001, 0.1, 0.2, 0.05) * 0.3 }
    cable = proc { wire :"lead/lp4/cutoff", :velocity, 0.oct }
    at = { 20 => cable, 40 => :rerun, 230 => proc { unwire :"lead/lp4/cutoff/velocity" }, 280 => proc { undo } }
    expect(off(play(voice, at, count: 400, from: plain), play(voice, { 40 => :rerun }, count: 400, from: plain))).to be < 1e-6
    expect(@sessions[-2].knob_named(:"lead/lp4/cutoff").cables.length).to eq(1)
  end

  voices.each do |name, voice|
    tags = name == :voice ? { slow: true } : {}
    it "changes nothing with an amount of 0, wired, unwired, undone, and again (#{name})", **tags do
      over = proc { |v| voice.(v, 2) }
      want = play(over)
      expect(want.map { |b| b.abs.max }.max).to be > 0.02
      expect(off(play(over, { 60 => on }), want)).to be < 1e-6
      expect(off(play(over, { 60 => on, 150 => gone, 260 => proc { undo }, 400 => proc { redo! } }), want)).to be < 1e-6
    end

    # (each change once started the controller a little further ahead)
    it "changes nothing over twenty changes, nor with plans off (#{name})", slow: true do
      over = proc { |v| voice.(v, 2) }
      want = play(over)
      many = 20.times.to_h { |i| [60 + i * 12, i.even? ? on : gone] }
      expect(off(play(over, many), want)).to be < 1e-6
      MB::Sound::Plan.enabled = false
      expect(off(play(over, { 60 => on, 150 => gone, 260 => proc { undo } }), play(over))).to be < 1e-6
    end

    it "sounds as one the track was run again with (#{name})", **tags do
      over = proc { |v| voice.(v, 2) }
      loud = proc { wire :"lead/amp_env/decay", :velocity, 0.4 }
      carried = play(over, { 20 => loud, 40 => :rerun })
      expect(off(play(over, { 40 => :rerun, 60 => loud }), carried, 380)).to be < 1e-4
      expect(off(play(over), carried, 380)).to be > 0.01
    end

    it "is unwired in time after the track is run again with it (#{name})", **tags do
      over = proc { |v| voice.(v, 2) }
      plain = proc { |v| voice.(v, 1) }
      # (before the new voices play, and after)
      want = play(over, { 40 => :rerun }, from: plain)
      expect(off(play(over, { 20 => on, 40 => :rerun, 120 => gone }, from: plain), want)).to be < 1e-6
      expect(off(play(over, { 20 => on, 40 => :rerun, 260 => gone }, from: plain), want)).to be < 1e-6
    end
  end
end

# A track whose code is run again (Session::Carry) with `.oversample` put
# around part of its voice, or taken away: the voice's Notes nodes took the
# old graph's sample rate with its held notes, so the new one read its clip
# at twice or half the speed, and after an undo most notes were silent.
RSpec.describe('a track run again with another rate inside its voice', :aggregate_failures) do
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

  # Voices with the part named oversampled +x+ times (1: not at all).
  over = ->(node, x) { x == 1 ? node : node.oversample(x) }
  voices = {
    envelope: ->(v, x) { v.hz.saw.lp4(900) * over.(v.amp_env(0.001, 0.1, 0.2, 0.05), x) * 0.3 },
    'GM2 envelope' => ->(v, x) { v.hz.saw.lp4(900) * over.(v.amp_env(0.001, 0.1, 0.2, 0.05, gm: true), x) * 0.3 },
    voice: ->(v, x) { over.(v.hz.saw.lp4(v.env(0.001, 0.1, 0, 0.05).around(500, 2.oct)) * v.amp_env(0.001, 0.1, 0.2, 0.05) * 0.3, x) },
    'smoothed controller' => ->(v, x) { v.hz.saw.lp4(900) * v.amp_env(0.001, 0.1, 0.2, 0.05) * over.(v.cc(74).at(0.1..0.4), x) },
  }.freeze

  # Blocks of a track of short notes in the voice +from+, with +at+ { block
  # => a voice to run the track with again, or :undo or :redo! }.
  def play(from, at = {}, voices: 2, count: 940, notes: [[0r, 1/16r, 48, 0.9], [3/16r, 1/16r, 60, 0.5], [1/2r, 1/8r, 50, 0.7], [9/16r, 1/16r, 67, 0.6]], cc74: [[0r, 0.2], [1/2r, 0.9]])
    MB::Sound.rewind
    MB::Sound.bpm(240)
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    run = ->(&b) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&b) } }
    synth = ->(c, voice) { c.synth(voices: voices, seed: 3, &voice) }
    clip = MB::Sound.events(*notes, length: notes.sum { |n| n[1] } > 1 ? 4r : 1r, controls: { cc74: { points: cc74 }, cc75: { points: [[0r, 0.4], [1/2r, 0.6]] } }).loop
    run.() { track(:lead, clip) { |c| synth.(c, from) }; bg :lead }
    count.times.map { |i|
      case (op = at[i])
      when :undo then run.() { undo }
      when :redo! then run.() { redo! }
      when Proc then run.() { track(:lead) { |c| synth.(c, op) } }
      end
      s.process_buffer[0].dup
    }
  end

  # (bars are 187.5 blocks; a rebuild lands at the next bar, and the first
  # notes after it can differ a little, as after any)
  def expect_same(got, want, from, label)
    diff = got[from..].zip(want[from, got.length - from]).map { |a, b| (a - b).abs.max }.max
    expect(want[from..].map { |b| b.abs.max }.max).to be > 0.02
    expect(diff).to be < 1e-3, "#{label}: #{diff} off"
  end

  voices.each do |name, voice|
    [2, 4].each do |x|
      tags = x == 4 || name.to_s.start_with?('GM2') ? { slow: true } : {}
      it "plays as one built that way, and as before after an undo (#{name}, x#{x})", **tags do
        plain = proc { |v| voice.(v, 1) }
        fast = proc { |v| voice.(v, x) }
        want = play(plain, count: 850)
        want_fast = play(fast, count: 1130)
        expect_same(play(plain, { 50 => fast }, count: 570), want_fast, 380, 'run again')
        expect_same(play(plain, { 50 => fast, 250 => :undo }, count: 850), want, 660, 'undone')
        # (the redone graph reads 0.3 ms ahead for its .oversample and joins the
        # note on its bar there, which was silent; the voice that played it
        # starts its next note from another phase, so all settle a bar later)
        redone = play(plain, { 50 => fast, 200 => :undo, 385 => :redo! }, count: 1130)
        expect(redone[564..575].map { |b| b.abs.max }.max).to be > 0.02, 'the note on the bar'
        expect_same(redone, want_fast, 1037, 'redone')
      end
    end
  end

  # (the old voice had read the note on the bar ahead, for its resampler: the
  # new one missed it in the nodes that hadn't, so it was silent, or stayed at
  # the last note's pitch, for the whole note, and later ones could too)
  parts = {
    envelope: ->(v, x) { v.hz.sine * over.(v.amp_env(0.005, 0.1, 0.5, 0.05), x) * 0.3 },
    oscillator: ->(v, x) { over.(v.hz.sine, x) * v.amp_env(0.005, 0.1, 0.5, 0.05) * 0.3 },
    voice: ->(v, x) { over.(v.hz.sine * v.amp_env(0.005, 0.1, 0.5, 0.05) * 0.3, x) },
  }
  parts.each do |name, voice|
    [[2, 2], [2, 1], [4, 2]].each do |from, to|
      it "plays the note on the bar where it lands, and those after (#{name}, x#{from} to x#{to})", **(from == 4 ? { slow: true } : {}) do
        a, b = [from, to].map { |x| proc { |v| voice.(v, x) } }
        notes = [[0r, 1/4r, 48, 0.9], [1/4r, 1/8r, 60, 0.6], [1/2r, 1/4r, 55, 0.5], [3/4r, 1/8r, 67, 0.7]]
        [1, 2].each do |voices|
          got, want = [play(a, { 100 => b }, voices: voices, count: 570, notes: notes), play(b, voices: voices, count: 570, notes: notes)].map { |x| Numo::SFloat.concatenate(x) }
          # Each note's level and pitch (its upward zero crossings) in the two
          # bars from the rebuild on, 60 to 120 ms into it (past the release of the last)
          heard = ->(x) {
            [1, 2].product([0, 1/4r, 1/2r, 3/4r]).map { |bar, pos|
              s = x[(((bar + pos) * 48_000).to_i + 2880)...(((bar + pos) * 48_000).to_i + 5760)]
              [s.abs.max, ((s[0...-1] <= 0) & (s[1..] > 0)).count]
            }
          }
          heard.(got).zip(heard.(want)).each_with_index do |((level, waves), (level2, waves2)), i|
            expect(level).to be_within(0.05 * level2 + 1e-4).of(level2), "note #{i}, #{voices} voices: level #{level}, not #{level2}"
            expect(waves).to be_within(1).of(waves2), "note #{i}, #{voices} voices: #{waves} waves, not #{waves2}"
          end
        end
      end
    end
  end

  it 'plays on in time with plans off, and on one voice' do
    plain = proc { |v| voices[:voice].(v, 1) }
    fast = proc { |v| voices[:voice].(v, 2) }
    expect_same(play(plain, { 50 => fast, 250 => :undo }, voices: 1, count: 850), play(plain, voices: 1, count: 850), 660, 'one voice')
    MB::Sound::Plan.enabled = false
    expect_same(play(plain, { 50 => fast, 250 => :undo }, count: 850), play(plain, count: 850), 660, 'plans off')
  end

  # (an attack over the bar ended early, or late)
  {
    'a note envelope' => ->(v) { v.amp_env(1.4, 0.2, 0.5, 0.2) },
    'an envelope of its own' => ->(v) { 1.constant.adsr(1.4, 0.2, 0.5, 0.2, gate: v.gate) },
  }.each do |name, level|
    it "goes on with #{name} in progress" do
      pad = ->(x) { proc { |v| v.hz.sine * over.(level.(v), x) * 0.3 } }
      opts = { notes: [[0r, 7/2r, 48, 0.9]], count: 341 }
      heard = ->(blocks) { blocks[200..340].each_slice(10).map { |l| l.map { |b| b.abs.max }.max } }
      want = heard.(play(pad.(1), **opts))
      expect(want.max - want.min).to be > 0.03
      [[1, 2], [2, 1]].each do |from, to|
        got = heard.(play(pad.(from), { 50 => pad.(to) }, **opts))
        expect(got.zip(want).map { |a, b| (a - b).abs }.max).to be < 0.015, "x#{from} to x#{to}: #{got.map { |l| l.round(3) }}, for #{want.map { |l| l.round(3) }}"
      end
    end
  end

  # (it jumped to where it was going, 5 dB)
  it 'goes on from where a smoothed controller was' do
    own = ->(v) { v.cc(74, smooth: 1.0) }
    opts = { notes: [[0r, 7/2r, 48, 0.9]], cc74: [[0r, 0.0], [3/4r, 1.0]], count: 420 }
    # (a node brings its own smoother to its rate as it is first read; with
    # plans off so does the region)
    [[->(v) { v.cc(74).smooth(1.0) }, 1, 2, true], [own, 1, 2, true], [own, 2, 1, true], [own, 1, 2, false]].each do |smoothed, from, to, plans|
      MB::Sound::Plan.enabled = plans
      pad = ->(x) { proc { |v| v.hz.sine * over.(smoothed.(v), x) * 0.3 } }
      # (the bar is block 187)
      level = play(pad.(from), { 50 => pad.(to) }, **opts).each_slice(5).map { |l| l.map { |b| b.abs.max }.max }
      expect(level[38..43].each_cons(2).map { |a, b| (b - a).abs }.max).to be < 0.02, "x#{from} to x#{to}: #{level[34..46].map { |l| l.round(3) }}"
      expect(level[38]).to be_between(0.03, 0.12)
      expect(level.last).to be > 0.35
    end
  end

  # (a glide counts its samples: at the old rate's count it ended in half
  # or twice the time)
  it 'keeps the place of a glide and of a fade in progress' do
    { glide: ->(v, x) { over.(v.hz.glide(0.5).saw, x) }, fade: ->(v, x) { over.(v.lfo(5, delay: 0.5), x) } }.each do |name, voice|
      nodes = ->(rate) {
        stream = MB::Sound.events([0r, 1/8r, 48, 0.9], [1/8r, 1r, 60, 0.9], length: 2r).stream
        notes = stream.respond_to?(:notes) ? stream.notes : MB::Sound::Notes.new(stream)
        voice.(notes, 1).graph(include_tees: true).grep(name == :glide ? MB::Sound::Notes::Glide : MB::Sound::Notes::FadeIn).first.tap { |n| n.sample_rate = rate }
      }
      old = nodes.(48000)
      new = nodes.(96000)
      want = nodes.(96000)
      old.sample(12_000 + 4800)
      want.sample(24_000 + 9600)
      MB::Sound::Session::Carry.restore_carried(new, old.plan_snapshot, chase: true)
      new.plan_reader.cursor = old.plan_reader.cursor
      expect(new.sample_rate).to eq(96000)
      expect((new.sample(4000) - want.sample(4000)).abs.max).to be < 1e-3, name.to_s
    end
  end
end

# The master trim (console-answers-1, the maintainer's 2026-12-06 "add
# pre-fx trim now", for a demo whose master chain saturated): the knob
# :"master/trim", right before the master chain, made by its first turn.
RSpec.describe(MB::Sound::Session::Master, '#master_trim_knob') do
  def new_session(post: false)
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(
      master_gain: 1, master_gain_post: post, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      channels: 1, buffer_size: 800, realtime: false, raise_errors: true
    ).tap { |s| @sessions << s }
  end

  before { @sessions = [] }
  after { @sessions.each(&:close) }

  # Runs the block in +s+'s context, then renders +frames+ frames in
  # buffers of +sizes+ (cycled); returns the first channel of the mix.
  def run(s, frames, sizes = [800])
    MB::Sound::Session.with_context(session: s) do
      yield s if block_given?
      out = []
      left = frames
      sz = sizes.cycle
      while left > 0
        n = [sz.next, left].min
        out << s.process_buffer(n)[0].dup
        left -= n
      end
      SpecBuffers.join(out)
    end
  end

  def saw_through_softclip(s, trim: nil)
    s.master { |mix| mix.softclip(0.1, 0.4) }
    s.add(110.hz.saw * 0.9, name: :a, on: :now)
    MB::Sound.turn(:"master/trim", trim) if trim
  end

  it 'is not there until turned, and nulls at unity (1.0 and 0 dB) through a chain' do
    plain = new_session
    a = run(plain, 9600) { |s| saw_through_softclip(s) }
    expect(plain.master_trim_knob).to be_nil
    expect(plain.knobs.keys).to all(start_with('master/softclip/'))

    [1.0, 0.db].each do |unity|
      s = new_session
      b = run(s, 9600) { |x| saw_through_softclip(x, trim: unity) }
      expect(s.master_trim_knob.value).to eq(1.0)
      expect(b).to eq(a)
    end
  end

  it 'turns the mix down going into the chain, whichever side the master gain is on' do
    # A hard clip at 0.3 as the chain: 0.5 in clips; the trim at 0.5 makes
    # it 0.25, under the clip (a trim after the chain would give 0.15).
    # Then the master gain at 0.5 and the trim at 2: before the chain
    # (pre) they give 0.5 going in, clipped to 0.3; after it (post) the
    # trim alone gives 1.0 going in, clipped to 0.3, times 0.5.
    [false, true].each do |post|
      s = new_session(post: post)
      d = run(s, 4800) { |x|
        x.master { |mix| mix.aclip(-0.3, 0.3) }
        x.add(0.5.constant, name: :a, on: :now)
        MB::Sound.turn(:"master/trim", 0.5)
      }
      expect(d[-1]).to be_within(1e-7).of(0.25)
      s.master_gain = 0.5
      expect(run(s, 1600) { MB::Sound.turn(:"master/trim", 2) }[-1]).to be_within(1e-7).of(post ? 0.15 : 0.3)
    end
  end

  it 'is a gain on the mix without a chain, ramps at any buffer size, and undoes' do
    data = [[800], [367, 368], [64]].map { |sizes|
      s = new_session
      d = run(s, 96000, sizes) { |x|
        x.add(0.5.constant, name: :a, on: :now)
        MB::Sound.turn(:"master/trim", -6.db, over: 1/4r)
      }
      expect(d[-1]).to be_within(1e-6).of(0.5 * -6.db)
      expect(s.knob_info[:"master/trim"]).to include('fader')
      MB::Sound::Session.with_context(session: s) { MB::Sound.undo }
      expect(run(s, 1600)[-1]).to eq(0.5)
      d
    }
    expect(data[1]).to eq(data[0])
    expect(data[2]).to eq(data[0])
  end

  it 'saves in set documents as a knob line, which loads it back' do
    s = new_session
    run(s, 4800) { |x|
      MB::Sound.track(:pad, 1.constant)
      MB::Sound.scene(:a, pad: :on)
      MB::Sound.go(:a, on: :now)
      MB::Sound.turn(:"master/trim", 0.25)
    }
    text = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO::SetWriter.new(s.arrangement).to_s }
    expect(text.lines.map(&:strip)).to include('knob :"master/trim", (0.0..4.0).at(0.25), curve: :fader')
    s2 = new_session
    d = run(s2, 4800) { |x| MB::Sound::GraphIO.load(text, session: x); MB::Sound.go(:a, on: :now) }
    expect(d[-1]).to be_within(1e-7).of(0.25)
  end
end

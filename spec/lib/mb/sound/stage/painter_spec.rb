RSpec.describe MB::Sound::Stage::Painter do
  let(:session) { MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_size: 800) }
  let(:board) { MB::Sound::Stage::Board.of(session) }
  let(:painter) { described_class.new(board) }

  after { session.close }

  def on(&block) = MB::Sound::Session.with_context(session: session) { MB::Sound.instance_exec(&block) }
  def at(seconds, bpm: 120.0) = MB::Sound::Stage::Moment.new(seconds: seconds, beat: seconds * bpm / 60, bpm: bpm)
  def paint(seconds = 0.0, with: painter, data: nil) = with.paint(90, 24, at(seconds), data).light.dup

  # Turns a knob and lets it land.
  def set(name, v)
    on { turn name, v, smooth: 0 }
    2.times { session.process_buffer }
  end

  # The middle of what is lit, [across, down] in parts of the picture.
  def middle(light)
    l = light.max(axis: 2)
    w = l.sum
    [(l.sum(axis: 0) * Numo::SFloat.new(l.shape[1]).seq).sum / w / l.shape[1], (l.sum(axis: 1) * Numo::SFloat.new(l.shape[0]).seq).sum / w / l.shape[0]]
  end

  it 'puts a title in the middle, and x, y, size, and light move it by parts of the picture' do
    on { big :title, 'ooo' }
    x, y = middle(paint)
    expect(x).to be_within(0.02).of(0.5)
    expect(y).to be_within(0.06).of(0.5)
    set(:"title/x", 20)
    set(:"title/y", 10)
    x2, y2 = middle(paint)
    expect([x2 - x, y2 - y]).to match([be_within(0.02).of(0.2), be_within(0.02).of(-0.1)])
    whole = paint.max(axis: 2).gt(0.5).count
    set(:"title/size", 0.5)
    expect(paint.max(axis: 2).gt(0.5).count).to be_within(whole * 0.1).of(whole / 4.0)
    set(:"title/light", 0.5)
    expect(paint.max).to be_within(0.01).of(0.5)
    set(:"title/light", 0)
    expect(paint.max).to eq(0)
  end

  it 'chases: each letter is where the one before it was a moment ago' do
    on { big :title, 'oooo' }
    allow(board).to receive(:value).and_wrap_original { |m, e, w| w == :chase ? @chase : m.call(e, w) }
    heights = 60.times.map { |i|
      @chase = 20 * Math.sin(i / 60.0 * 2 * Math::PI)
      l = paint(i / 30.0).max(axis: 2)
      l.shape[1].times.each_slice(l.shape[1] / 4).map { |c| part = l[true, c[0]..c[-1]]; (part.sum(axis: 1) * Numo::SFloat.new(96).seq).sum / part.sum }
    }
    # (a third of a beat at 120 bpm: 5 pictures at 30 a second; the letters'
    # edges reach a little into the next quarter)
    expect(heights[45][1]).to be_within(4).of(heights[40][0])
    expect(heights[45][3]).to be_within(4).of(heights[30][0])
    expect((heights[45][0] - heights[30][0]).abs).to be > 15
  end

  it 'draws two lines, the console\'s line, and the sound' do
    on { big :title, "one\ntwo and" }
    expect(paint.max(axis: [1, 2])[20..75].gt(0.5).count).to be > 25
    MB::Sound::UI.typed_line = "C2.saw\n"
    on { big :title, :off; big :line, :typed }
    expect(paint.max).to be > 0.7
    on { big :line, :off; big_scope :wave }
    loud = paint(0.0, data: [Numo::SFloat[*Array.new(4096) { |i| Math.sin(i / 60.0) * 0.9 }]])
    expect(loud.max(axis: [1, 2]).gt(0.5).count).to be > 40
    expect(paint.max(axis: [1, 2]).gt(0.5).count).to be < 8
  ensure
    MB::Sound::UI.typed_line = nil
  end

  describe 'effects' do
    let(:steps) { %i[fuzz tear crumble echo ring] }

    before { on { big :title, 'Hello' } }

    it 'leave the picture as it is at 0, and change it above' do
      plain = paint
      steps.each do |s|
        on { fx :title, ->(pic) { pic.public_send(s) } }
        expect(paint(5.0)).to eq(plain), s.to_s
        next if s == :echo # (of what moves: below)

        set(:"title/#{s}", 1)
        expect((paint(5.0) - plain).abs.max).to be > 0.3, s.to_s
      end
    end

    it 'show the same dots at the same time, whatever was drawn before' do
      on { fx :title, ->(pic) { pic.fuzz(1, seed: 3).tear(0.8, seed: 4).crumble(0.4, seed: 5).ring(0.5) } }
      40.times { |i| paint(i / 30.0) }
      expect(paint(7.3)).to eq(paint(7.3, with: described_class.new(board)))
      expect(paint(7.5)).not_to eq(paint(7.3))
    end

    it 'keep a letter readable under fuzz: what was lit stays as it was' do
      plain = paint
      on { fx :title, ->(pic) { pic.fuzz(1, seed: 3) } }
      fuzzed = paint(2.0)
      lit = plain.gt(0.4).where
      expect(fuzzed[lit]).to eq(plain[lit])
      expect(fuzzed.gt(0.3).count).to be > plain.gt(0.3).count
    end

    it 'echo what was there a while ago, fainter, and forget it when time jumps back' do
      on { fx :title, ->(pic) { pic.echo(1, time: 0.25) } }
      allow(board).to receive(:value).and_wrap_original { |m, e, w| w == :x ? @x : m.call(e, w) }
      @x = -30
      12.times { |i| paint(10 + i / 30.0) }
      @x = 30
      5.times { |i| paint(10.4 + i / 30.0) }
      left = paint(10.6)[true, 0..40, true]
      expect(left.max).to be_between(0.5, 0.95)
      expect(paint(3.0)[true, 0..40, true].max).to be < 0.1
      # (at a lower rate too)
      slow = described_class.new(board)
      @x = -30
      6.times { |i| paint(20 + i / 12.0, with: slow) }
      @x = 30
      expect(paint(20.5, with: slow)[true, 0..40, true].max).to be_between(0.5, 0.95)
    end

    it 'tear in new places at most five times a second (two and a half flashes, there and back), at any tempo' do
      { 90.0 => 3.01, 120.0 => 4.01, 150.0 => 5.01, 180.0 => 3.01 }.each do |bpm, most|
        seen = Array.new(240) { |i| MB::Sound::Stage::Effects.tear(MB::Sound::Stage::Picture.new(4, 4).tap { |p| p.light.fill(1) }, 1.0, at(i / 60.0, bpm: bpm), {}, { seed: 1 }).light.to_a }
        changes = seen.each_cons(2).count { |a, b| a != b }
        expect(changes / 4.0).to be <= most
      end
    end
  end

  it 'paints a changed board: gone things leave nothing, and a new size starts over' do
    on { big :title, 'Hello' }
    paint
    on { big :title, :off }
    expect(paint.max).to eq(0)
    expect(painter.paint(20, 5, at(0)).columns).to eq(20)
  end
end

# A redefinition queued for a later bar doesn't change what plays until it
# lands: the new code's number is a turn that lands with its graph
# (SoundEdits#turn_with_sound), not a write to the cell that the sound still
# playing reads.  undo_spec has these examples with `.filter`, whose cutoff was
# no cell; with lp4 it is one in every track.
RSpec.describe('a redefinition queued for a later bar') do
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:null_output) { MB::Sound::NullOutput.new(channels: 1, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: null_output, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true) }

  after { session.close }

  def within(&block) = MB::Sound::Session.with_context(session: session, &block)

  describe 'one step back after quick redefinitions' do
    # (the cutoffs of the graphs playing as :t)
    def playing
      session.instance_variable_get(:@players).values.select { |p| p.name == :t && p.current? }.map { |p|
        # (the filter's cutoff, a knob in every track since live knobs M5)
        p.input.graph.grep(MB::Sound::GraphNode::FourPole).map { |f| f[:cutoff].value.round }
      }.flatten
    end

    def bars(n)
      to = session.frame + (n * 96000).to_i
      session.process_buffer while session.frame < to
    end

    def define(cutoff, q: 1)
      MB::Sound.track(:t, q: q) { |clip| clip.hz.ramp.at(-20.db).lp4(cutoff, quality: 2) }
    end

    before do
      within do
        define(1200)
        MB::Sound.bg(:t, MB::Sound.seq(MB::Sound::A2).n1.loop)
      end
      bars(1.5) # (mid-bar: the redefinitions wait for their launch points)
    end

    after { MB::Sound.rewind }

    it 'lands the last of several redefinitions queued behind one for an earlier launch point, and undoes one at a time' do
      # (1201 lands on the next beat, 1202 and 1203 on bar 3: 1202 follows
      # 1201, carrying from its graph, and 1203, superseding 1202, follows
      # 1201 too; before, 1203 carried from 1200, which 1201 replaced
      # first, so it was dropped and 1201 played on)
      bars(1/8r) # (between beats)
      within do
        define(1201, q: 1/4r)
        expect(session.queued(:t).length).to eq(1)
        define(1202)
        define(1203)
      end
      bars(1)
      expect(playing).to eq([1203])

      within { MB::Sound.undo }
      bars(2)
      expect(playing).to eq([1202])
      within { MB::Sound.undo }
      bars(2)
      expect(playing).to eq([1201])
      within { 2.times { MB::Sound.redo! } }
      bars(2)
      expect(playing).to eq([1203])
    end

    [800, 367].each do |size|
      context "at #{size}-frame buffers" do
        let(:buffer_size) { size }

        before { within { [1201, 1202, 1203].each { |c| define(c) } } }

        it 'undoes and redoes one queued redefinition at a time before any lands' do
          expect(session.queued(:t).length).to eq(1) # (each superseded the one before)
          expect(session.undo_steps.map(&:label).last(3)).to eq(['track :t redefined'] * 3)

          within { MB::Sound.undo }
          expect(session.queued(:t).length).to eq(1)
          bars(0.25)
          expect(playing).to eq([1200])

          within { MB::Sound.undo }
          within { MB::Sound.redo! }
          bars(1)
          expect(playing).to eq([1202]) # (1203, undo 1202, undo 1201, redo 1202)
          expect(session.journal.changes.last(2).map(&:to_s)).to match([/bg :t landed 3:1/, /turn :"t\/lp4\/cutoff" landed 3:1/]) # (the re-queued rebuild, carrying from 1200, and its number)

          within { MB::Sound.undo }
          bars(2)
          expect(playing).to eq([1201])
          within { MB::Sound.undo }
          bars(2)
          expect(playing).to eq([1200])
          within { 3.times { MB::Sound.redo! } }
          bars(2)
          expect(playing).to eq([1203])
        end

        it 'undoes one redefinition at a time after the last one landed, and redoes them' do
          bars(2)
          expect(playing).to eq([1203])

          [1202, 1201, 1200].each do |want|
            within { MB::Sound.undo }
            bars(2)
            expect(playing).to eq([want])
          end
          [1201, 1202, 1203].each do |want|
            within { MB::Sound.redo! }
            bars(2)
            expect(playing).to eq([want])
          end
        end
      end
    end
  end

  # Three cutoffs nudged quickly gave the first one's sound at the second, and
  # an undo of the third went to it: once in a few hundred suites
  # (sound_nudge_spec), only on a busy machine.  A warm-up had held the first
  # line past its bar and let it go right on the second line's, and in the
  # moment before the next buffer another change landed what was due: both
  # starts, the second line's numbers, and then the first line's over them.
  describe 'a line whose warm-up ends on the next line\'s bar' do
    let(:binding_) { MB::Sound::Take.console_binding }
    let(:take) { MB::Sound::Take.new(session: session) }
    let(:heard) { [] }

    # The console's lines, typed into a take
    def type(line) = within { take.line(line, binding_) }

    def track(n, q: 1) = type("track(:t, q: #{q}, send: { verb: #{level(n)} }) { |c| c.hz.ramp.at(-20.db).lp4(#{n}, quality: 2) }")

    # (each line's send says which it is, too)
    def level(n) = (n - 1200) / 100.0 + 0.1

    def render_to(bar)
      heard << session.process_buffer[0].dup while session.transport.position < bar - 1
    end

    # The cutoff and the send playing, as the number of the line they are of
    def playing
      players = session.instance_variable_get(:@players).values.select { |p| p.name == :t && p.current? }
      cutoff = players.flat_map { |p| p.input.graph.grep(MB::Sound::GraphNode::FourPole) }.map { |f| f[:cutoff].value.round }
      send = session.send(:send_row, :t, :verb).level.latest_value
      [*cutoff, ((send - 0.1) * 100).round + 1200]
    end

    before do
      type('bus(:verb) { |x| x.lp4(5000) }')
      track(1200)
      type('bg :t, seq(A2).n1.loop')
      render_to(2.5r)
      @hold = MB::Sound::Session::Warming::WarmHold.new
      allow(session).to receive(:warm_graph).and_return(@hold, nil)
      track(1201) # (for bar 3, held)
      render_to(3.5r)
    end

    after { MB::Sound.rewind }

    def let_go
      expect(session.transport.position).to eq(3) # (bar 4, between two buffers)
      session.send(:release_warm_hold, @hold)
    end

    # What comes between the first line's start let go and the next buffer
    {
      "the second line's own number" => ->(s) {
        go = -> { s.render_to(4); s.let_go }
        allow(s.session).to receive(:turn_with_sound).and_wrap_original { |m, *a, **o| go&.call; go = nil; m.call(*a, **o) }
        s.track(1202)
      },
      'a fader' => ->(s) { s.track(1202); s.render_to(4); s.let_go; s.type('level :t, -1.db') },
      'nothing' => ->(s) { s.track(1202); s.render_to(4); s.let_go },
    }.each do |what, order|
      it "plays the second line's numbers and send, and an undo of a third goes back to them (#{what})" do
        instance_exec(self, &order)
        render_to(5.5r)
        expect(playing).to eq([1202, 1202])
        expect(session.queued).to eq([])

        track(1203)
        render_to(7)
        expect(playing).to eq([1203, 1203])
        type('undo')
        render_to(9)
        expect(playing).to eq([1202, 1202])

        # (a take plays what was heard)
        again = []
        take.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [800], tail: 0) { |mix| again << mix[0].dup }
        live, again = [heard, again].map { |list| SpecBuffers.join(list) }
        bar = 96_000
        [4.3r, 6.3r, 8.3r].each { |b| # (from bars 4, 6, and 8: 1202, 1203, and 1202 again)
          at = ((b - 1) * bar).to_i...((b - 0.6r) * bar).to_i
          expect((live[at] - again[at]).abs.max).to be < 1e-5
        }
      end
    end

    it 'leaves a number turned by hand after it as it was turned' do
      render_to(4)
      let_go
      type('turn :"t/lp4/cutoff", 1500')
      render_to(5)
      expect(playing).to eq([1500, 1201])
    end
  end

  it "lands a superseded line's send before that of the line that took its place, for a sooner launch point" do
    row = -> { session.send(:send_row, :t, :verb).level.latest_value }
    line = ->(level, q) { MB::Sound.track(:t, q: q, send: { verb: level }) { |c| c.hz.ramp.at(-20.db).lp4(1200) } }
    to = ->(bar) { session.process_buffer while session.transport.position < bar - 1 }
    within do
      MB::Sound.bus(:verb) { |x| x.lp4(5000) }
      line.(0.1, 1)
      MB::Sound.bg(:t, MB::Sound.seq(MB::Sound::A2).n1.loop)
      to.(2.3r)
      line.(0.2, 1)    # (for bar 3)
      line.(0.3, 1/4r) # (for the next beat, in its place)
      to.(2.7r)
      expect(row.call).to be_within(1e-6).of(0.3)
      to.(3.5r)
      expect(row.call).to be_within(1e-6).of(0.3) # (0.2 before)
      MB::Sound.undo
      to.(5)
      expect(row.call).to be_within(1e-6).of(0.2)
    end
  ensure
    MB::Sound.rewind
  end

  # A stop takes a waiting line's start off the queue.  Its numbers and its send
  # stay the track's (dropped, the next start played the line before), but were
  # left to wait, and landed over what was typed after the stop.
  describe 'a line that a stop kept from landing' do
    def heard
      players = session.instance_variable_get(:@players).values.select { |p| p.name == :t && p.current? }
      [*players.flat_map { |p| p.input.graph.grep(MB::Sound::GraphNode::FourPole) }.map { |f| f[:cutoff].value.round }, session.send(:send_row, :t, :verb).level.latest_value.round(6)]
    end

    def line(cutoff, level) = MB::Sound.track(:t, q: 1, send: { verb: level }) { |c| c.hz.ramp.at(-20.db).lp4(cutoff, quality: 2) }

    def to(bar)
      session.process_buffer while session.transport.position < bar - 1
    end

    # (:u keeps the timeline moving)
    before do
      within do
        MB::Sound.bus(:verb) { |x| x.lp4(5000) }
        MB::Sound.bg(:u, 0.01.constant)
        line(1200, 0.1)
        MB::Sound.bg(:t, MB::Sound.seq(MB::Sound::A2).n1.loop)
        to(3.5r)
        line(1201, 0.2)
        MB::Sound.stop(:t)
      end
    end

    after { MB::Sound.rewind }

    it 'is what the next start plays, and undone a step at a time' do
      within { MB::Sound.bg(:t) }
      to(5.5r)
      expect(heard).to eq([1201, 0.2])
      within { 3.times { MB::Sound.undo } }
      to(7.5r)
      expect([session.queued, session.send(:send_row, :t, :verb).level.latest_value.round(6)]).to eq([[], 0.1])
    end

    it 'lands before a line typed after the stop' do
      within do
        line(1202, 0.3)
        MB::Sound.bg(:t)
      end
      to(5.5r)
      expect(heard).to eq([1202, 0.3])
    end

    it 'lands before a line typed while the next start waits for its bar' do
      within { MB::Sound.bg(:t, on: 4.bars) }
      to(4.5r)
      within { line(1202, 0.3) }
      to(9.5r)
      expect(heard).to eq([1202, 0.3])
    end
  end
end

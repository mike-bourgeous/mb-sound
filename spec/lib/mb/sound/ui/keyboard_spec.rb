require_relative '../../../../support/ui_helpers'

# The virtual keyboard's model (UI::Keyboard): rows, note-off modes with a
# fake clock (legacy autorepeats, kitty releases), no stuck notes, and step
# entry.
RSpec.describe(MB::Sound::UI::Keyboard, :aggregate_failures) do
  # Records what the keyboard sends (as a MIDI::VirtualInput would get it).
  class KeyboardRecorder
    attr_reader :log

    def initialize = @log = []
    def note_on(n, v, channel: 0, time: nil) = @log << [:on, n, (v * 127).round, channel, time&.round(4)]
    def note_off(n, _v = nil, channel: 0, time: nil) = @log << [:off, n, channel, time&.round(4)]
    def cc(i, v, channel: 0, time: nil) = @log << [:cc, i, v, channel, time&.round(4)]

    # Notes sounding after everything logged.
    def sounding
      @log.each_with_object({}) { |(kind, n, *), h| kind == :on ? h[n] = true : kind == :off ? h.delete(n) : nil }.keys
    end
  end

  let(:key) { MB::Term::Input::Key }
  let(:out) { KeyboardRecorder.new }
  let(:kb) { MB::Sound::UI::Keyboard.new(out: out, clock: -> { 0.0 }, tempo: -> { 2.0 }) }

  def press(ch, t, *mods, type: :press) = kb.key(key.of(ch, *mods, type: type), t)

  # Holds +ch+ from +t+ to +up+ as a legacy terminal sends it: a press,
  # then after +delay+ a press every +interval+ while held.
  def hold(ch, t, up, delay: 0.5, interval: 0.035)
    press(ch, t)
    r = t + delay
    while r < up
      press(ch, r)
      kb.tick(r)
      r += interval
    end
  end

  describe 'the note-off mode key' do
    # (maintainer, 2026-10-18: "tap, legato, tap, release, hold, tap ... tap
    # should not appear twice": :auto showed as its resolved :tap)
    it 'names :auto as auto (resolved) and cycles each mode once, without :release where key-ups never come' do
      kb.activate if kb.respond_to?(:activate)
      seen = [kb.off_mode_label]
      4.times { press('`', 0.0); seen << kb.off_mode_label }
      expect(seen).to eq(['auto (tap)', 'hold', 'tap', 'legato', 'auto (tap)'])
      expect(kb.cycle_modes).to eq(%i[auto hold tap legato])
      kb.instance_variable_set(:@releases, true)
      expect(kb.off_mode_label).to eq('auto (release)')
      expect(kb.cycle_modes).to eq(described_class::OFF_MODES)
    end
  end

  describe 'rows' do
    it 'plays jack-keyboard rows from C3 (z) and C4 (q), with octave, velocity, and channel keys' do
      kb.releases = true
      %w[z s / q 2 \\].each { |c| press(c, 0.0); press(c, 0.0, type: :release) }
      expect(out.log.select { |e| e[0] == :on }.map { |e| e[1] }).to eq([48, 49, 64, 60, 61, 81])

      out.log.clear
      press(:right, 0.0)
      press(:right, 0.0)
      press(:up, 0.0)
      press(:end, 0.0)
      press('z', 0.0)
      press('Z', 0.0) # Shift: accent
      press('<', 0.0) # Shift-, on a US layout
      press('c', 0.0, :ctrl) # soft (legacy Ctrl-letters decode the same)
      expect(out.log.select { |e| e[0] == :on }.map { |e| e[1..3] }).to eq([[72, 104, 1], [72, 127, 1], [84, 127, 1], [76, 40, 1]])
      expect(kb.view.base).to eq(72)
      expect(kb.view.channel).to eq(1)
      press(:left, 0.0)
      expect(kb.base).to eq(60)
      expect(out.sounding).to be_empty # moving the octave ended the notes
    end

    # (the maintainer, 2026-12-24: "shift changes velocity, so -+ probably
    # can't be octave keys unless _ becomes octave up (but arrows are fine)")
    it 'moves octaves with the arrows alone: Shift-= is an accented =, and - is no key' do
      kb.releases = true
      press('=', 0.0)
      press('+', 0.0)
      press('=', 0.0, :shift)
      expect(out.log.select { |e| e[0] == :on }.map { |e| e[1..2] }).to eq([[78, 96], [78, 127], [78, 127]])
      expect(press('-', 0.0)).to eq(false)
      expect(press('_', 0.0)).to eq(false)
      expect(kb.base).to eq(48)
      expect([MB::Sound::UI::Panes::Keyboard::ACTIVE_HINT, MB::Sound::UI::Tiles::HINTS[:grab]]).to all(match(%r{Left/Right octave}))
    end

    it 'says which keys are not its own' do
      expect(press('k', 0.0)).to eq(false)
      expect(press(:f5, 0.0)).to eq(false)
      expect(out.log).to be_empty
    end
  end

  describe 'with key releases (kitty protocol)' do
    before { kb.releases = true }

    it 'ends notes on release, ignores repeats, and strikes again on a press without a release' do
      expect(kb.resolved_mode).to eq(:release)
      press('z', 0.0)
      press('z', 0.5, type: :repeat)
      press('z', 0.6, type: :repeat)
      press('z', 0.7, type: :release)
      press('x', 1.0)
      press('x', 1.2) # a lost release
      press('x', 1.3, type: :release)
      expect(out.log).to eq([[:on, 48, 96, 0, 0.0], [:off, 48, 0, 0.7], [:on, 50, 96, 0, 1.0], [:off, 50, 0, 1.2], [:on, 50, 96, 0, 1.2], [:off, 50, 0, 1.3]])
    end

    it 'holds the sustain pedal while Space is down' do
      press(' ', 0.0)
      press(' ', 0.4, type: :repeat)
      press(' ', 1.0, type: :release)
      expect(out.log).to eq([[:cc, 64, 1.0, 0, 0.0], [:cc, 64, 0.0, 0, 1.0]])
    end
  end

  describe 'without key releases (legacy terminals)' do
    it 'plays fixed-length notes by default (maintainer, 2026-10-16)' do
      expect(kb.off_mode).to eq(:auto)
      expect(kb.resolved_mode).to eq(:tap)
      press('z', 0.0)
      kb.tick(0.25)
      expect(out.log).to eq([[:on, 48, 96, 0, 0.0], [:off, 48, 0, 0.25]])
    end

    it 'holds a key while it autorepeats and ends it 2.5 intervals after the last repeat' do
      kb.off_mode = :hold
      expect(kb.resolved_mode).to eq(:hold)
      hold('z', 1.0, 2.0)
      last = 1.0 + 0.5 + 0.035 * 14 # the last repeat before 2.0
      expect(kb.wait(last)).to be_within(1e-9).of(0.035 * 2.5 + 0.03)
      kb.tick(last + 0.035 * 2.5 + 0.03 - 1e-6)
      expect(out.sounding).to eq([48])
      kb.tick(last + 0.035 * 2.5 + 0.03)
      expect(out.log).to eq([[:on, 48, 96, 0, 1.0], [:off, 48, 0, (last + 0.035 * 2.5 + 0.03).round(4)]])
    end

    it 'ends a tap after the repeat delay and a little more, and strikes again when tapped quickly' do
      kb.off_mode = :hold
      press('z', 0.0)
      press('z', 0.2) # faster than any autorepeat delay: a new strike
      kb.tick(0.86)
      kb.tick(0.88)
      expect(out.log).to eq([[:on, 48, 96, 0, 0.0], [:off, 48, 0, 0.2], [:on, 48, 96, 0, 0.2], [:off, 48, 0, 0.87]])
    end

    it 'learns the repeat delay and interval, even a delay outside the first window (retriggering at most once)' do
      kb.off_mode = :hold
      hold('z', 0.0, 1.5, delay: 0.3, interval: 0.03)
      kb.tick(5)
      tracker = kb.instance_variable_get(:@tracker)
      expect(tracker.delay).to be_within(1e-9).of(0.3) # from the strike that the repeats after it showed was the delay
      expect(tracker.interval).to be_within(0.002).of(0.03)
      expect(out.log.count { |e| e[0] == :on }).to eq(2)
      out.log.clear
      hold('z', 10.0, 11.5, delay: 0.3, interval: 0.03)
      kb.tick(20)
      expect(out.log.count { |e| e[0] == :on }).to eq(1) # learned: one note
    end

    # Konsole 23.08 on KDE (ux-1 round 3 item 9): held keys retriggered in
    # every mode.  Each OS timing (KDE's default, X11's, GNOME's, a vim
    # user's short delay, macOS) in each mode: one note per hold once the
    # delay is known (at most one extra on the very first hold), and
    # quick taps still strike.
    {
      kde: [0.6, 0.04], x11: [0.66, 0.04], gnome: [0.5, 0.033], short: [0.25, 0.033], mac: [0.375, 0.03], slow_rate: [0.6, 0.07],
    }.each do |name, (delay, interval)|
      %i[tap hold legato].each do |mode|
        it "never retriggers a held key in :#{mode} with #{name} repeat timing (#{(delay * 1000).round} ms, #{(1 / interval).round}/s)" do
          kb.off_mode = mode
          ons = ->(t0, t1) { out.log.count { |e| e[0] == :on && e[4] >= t0 && e[4] < t1 } }
          hold('z', 0.0, 2.0, delay: delay, interval: interval)
          kb.tick(4.0)
          expect(ons.(0, 3)).to be <= 2
          # (batched reads: two repeats at the same instant)
          press('z', 10.0)
          r = 10.0 + delay
          while r < 12.0
            press('z', r)
            press('z', r + 1e-5) if (r * 100).round.even?
            kb.tick(r)
            r += interval
          end
          kb.tick(14.0)
          expect(ons.(10, 13)).to eq(1)
          # Quick taps of one key (6 per second) are notes
          6.times { |i| press('z', 20.0 + i / 6.0); kb.tick(20.0 + i / 6.0 + 0.1) }
          kb.tick(30)
          expect(ons.(20, 22)).to eq(6)
          # An arpeggio whose keys come around again after exactly the
          # repeat delay (learned by now) plays every strike (keys-tap-1)
          12.times { |i| press('zcb'[i % 3], 40.0 + i * delay / 3); kb.tick(40.0 + i * delay / 3) }
          kb.tick(50)
          expect(ons.(40, 45)).to eq(12)
        end
      end
    end

    it 'walks every per-key (state, event) pair of the hold tracker' do
      tr = MB::Sound::UI::Keyboard::HoldTracker
      expect(tr::TRANSITIONS.keys.map(&:first).uniq.sort).to eq(tr::STATES.sort)
      t = tr.new
      expect(t.press(:a, 0.0)).to eq(:new)
      expect(t.state(:a, 0.0)).to eq(:pressed)
      expect(t.press(:a, 0.05)).to eq(:repeat) # short gap
      expect(t.state(:a, 0.05)).to eq(:repeating)
      expect(t.press(:a, 0.09)).to eq(:repeat)
      expect(t.press(:a, 0.25)).to eq(:new) # its record ran out: a new press
      expect(t.press(:a, 0.25 + tr::DELAY)).to eq(:repeat) # about the delay
      expect(t.learned?).to eq(true)
      expect(t.press(:b, 5.0)).to eq(:new)
      expect(t.press(:b, 5.2)).to eq(:strike)
      expect(t.press(:b, 5.2, repeat: true)).to eq(:repeat) # reported (kitty)
      expect(t.press(:b, 5.3)).to eq(:strike) # a gap that isn't a repeat ends the repeating
      expect(t.state(:c, 0)).to eq(:idle)
      expect(t.press(:c, 6.0, repeat: true)).to eq(:repeat)
      # Another key since this key's last event: a strike, from either state
      expect(t.press(:d, 8.0)).to eq(:new)
      expect(t.press(:e, 8.2)).to eq(:new)
      d = 8.0 + t.delay
      expect(t.press(:d, d)).to eq(:strike) # (pressed, other_key; a delay gap without :e)
      expect(t.press(:d, d + 0.05)).to eq(:repeat) # (nothing between: short gap)
      t.other_key # (a key the tracker does not classify)
      expect(t.state(:d, d + 0.07)).to eq(:repeating)
      expect(t.press(:d, d + 0.07)).to eq(:strike) # (repeating, other_key)
      expect(t.press(:d, d + 0.07, repeat: true)).to eq(:repeat) # (a reported repeat still wins)
      expect(t.press(:e, d + 5.0)).to eq(:strike) # (idle, other_key: a record ran out, another key since)
      expect(t.press(:f, d + 5.1)).to eq(:new) # (idle, never pressed)
      expect(t.press(:f, d + 7.0)).to eq(:new) # (idle, nothing between)
    end

    # keys-tap-1 (the maintainer, 2026-12-02, Konsole, no key-ups: "I'm
    # getting dropped notes when I try to play a fast arpeggio"): each key
    # was classified by its own last event, so a key coming around again
    # about the repeat delay later was dropped as the first autorepeat.
    # The OS repeats only the last key pressed.
    describe 'fast arpeggios' do
      ons = ->(log) { log.select { |e| e[0] == :on }.map { |e| e[1] } }

      # Plays +keys+ +cycles+ times at +rate+ notes a second from +t0+.
      def arpeggio(keys, rate, cycles, t0 = 0.0)
        (keys.length * cycles).times do |i|
          t = t0 + i / rate.to_f
          press(keys[i % keys.length], t)
          kb.tick(t)
        end
      end

      %i[tap legato hold].each do |mode|
        it "plays every strike of C E G at 6 a second and C E G C at 8 a second in :#{mode}" do
          kb.off_mode = mode
          arpeggio('zcb', 6, 4)
          kb.tick(10)
          expect(ons.(out.log)).to eq([48, 52, 55] * 4)
          out.log.clear
          arpeggio('zcb,', 8, 4, 20.0)
          kb.tick(30)
          expect(ons.(out.log)).to eq([48, 52, 55, 60] * 4)
          expect(out.sounding).to be_empty if mode != :legato
        end
      end

      it 'restrikes the returning key in :hold, and a held chord still sustains through repeats of its last key' do
        kb.off_mode = :hold
        arpeggio('zcb', 6, 2)
        expect(out.log.count { |e| e[0] == :off && e[1] == 48 }).to eq(1) # (C ended by its restrike, not cut short)
        kb.tick(5)
        out.log.clear
        press('z', 10.0)
        press('c', 10.02)
        hold('b', 10.04, 12.0)
        expect(out.sounding.sort).to eq([48, 52, 55])
        expect(ons.(out.log).length).to eq(3)
        kb.tick(12.2)
        expect(out.sounding).to be_empty
      end

      # His phrase from a take (synthetic timings): A4 C5 A4 C5 G5 C5 G5 C5
      # A4 C5 A4 C5, slow (250 ms a note: each key back after about 0.5 s)
      # and fast (105 ms: back after about 210 ms), after the tracker had
      # learned a short delay; the fast one lost a note in three.
      [nil, 0.21, 0.26, 0.5].each do |delay|
        it "plays every note of a slow and a fast phrase with a learned delay of #{delay.inspect}" do
          kb.repeat_delay = delay if delay
          phrase = ['y', 'i', 'y', 'i', ']', 'i', ']', 'i', 'y', 'i', 'y', 'i'] # (A4 C5 G5)
          [[0.25, 0.0], [0.105, 10.0], [0.125, 20.0]].each do |step, t0|
            phrase.each_with_index { |c, i| press(c, t0 + i * step); kb.tick(t0 + i * step) }
          end
          kb.tick(40)
          expect(ons.(out.log)).to eq([69, 72, 69, 72, 79, 72, 79, 72, 69, 72, 69, 72] * 3)
        end
      end

      it 'learns intervals of at most 0.1 s, so a slowing one-key tremolo cannot widen the short-gap window past 0.18 s' do
        tr = MB::Sound::UI::Keyboard::HoldTracker.new
        now = 0.0
        gap = 0.06
        tr.press(:a, now)
        80.times do
          now += gap
          tr.press(:a, now)
          gap *= 1.1 if gap < tr.repeat_gap * 0.98
        end
        expect(tr.interval).to be <= 0.1
        expect(tr.repeat_gap).to be <= 0.18
      end

      it 'restrikes a chord note in :hold when its key comes back while the chord holds' do
        kb.off_mode = :hold
        press('z', 0.0)
        press('c', 0.02)
        hold('b', 0.04, 1.2)
        out.log.clear
        press('c', 1.2) # (the c record ran out at 0.69; the chord still holds)
        expect(out.log).to eq([[:off, 52, 0, 1.2], [:on, 52, 96, 0, 1.2]])
        kb.all_off(2)
      end

      # keys-tap-2: the systems' own repeat ranges (terminal_ui.md, Key
      # repeats).  Three holds of 3 s each; the first may retrigger once
      # while the timing is learned.
      describe 'at the bounds of OS repeat settings' do
        def holds(delay, rate)
          3.times.map do |h|
            n = out.log.count { |e| e[0] == :on }
            hold('z', h * 10.0, h * 10.0 + 3.0, delay: delay, interval: 1.0 / rate)
            kb.tick(h * 10.0 + 6)
            out.log.count { |e| e[0] == :on } - n
          end
        end

        {
          'KDE fastest delay (100 ms)' => [0.1, 25], 'a fast macOS delay (150 ms)' => [0.15, 30], 'the longest Windows and console delay (1 s)' => [1.0, 25],
          '30 per second (Windows, console fastest)' => [0.25, 30], '60 per second (the macOS floor)' => [0.25, 60], '200 per second (KDE fastest)' => [0.25, 200],
        }.each do |name, (delay, rate)|
          %i[tap hold].each do |mode|
            it "plays one note per hold in :#{mode} at #{name}, once learned" do
              kb.off_mode = mode
              first, *rest = holds(delay, rate)
              expect(first).to be <= 2
              expect(rest).to eq([1, 1])
              tr = kb.instance_variable_get(:@tracker)
              expect(tr.delay).to be_within(0.005).of(delay)
              expect(tr.interval).to be_between(described_class::HoldTracker::MIN_INTERVAL, described_class::HoldTracker::MAX_INTERVAL)
            end
          end
        end

        # The documented trade: rates slower than the 90 ms short-gap
        # window are never learned (their repeats look like strikes)
        it 'retriggers a held key at 2 per second in :tap (slower than the short-gap window)' do
          kb.off_mode = :tap
          expect(holds(0.5, 2).min).to be > 1
          expect(kb.instance_variable_get(:@tracker).interval).to be <= described_class::HoldTracker::MAX_INTERVAL
        end
      end

      it 'still plays one note for an autorepeat stream of one held key in :tap' do
        kb.off_mode = :tap
        hold('z', 0.0, 2.0) # (a press, then after 0.5 s one every 35 ms)
        kb.tick(3)
        expect(ons.(out.log)).to eq([48])
      end

      it 'counts keys that are not notes: a strike after one is never a repeat' do
        press('z', 0.0)
        press('k', 0.25) # (not the keyboard's: the screen's key)
        press('z', 0.5)
        press('`', 1.0) # (the note-off mode key: hold)
        press('z', 1.5)
        kb.tick(5)
        expect(ons.(out.log)).to eq([48, 48, 48])
      end

      # Random walks: distinct consecutive keys at any gap from 60 ms to
      # 1.3 s, in every legacy mode, after any learned delay: one note-on
      # per strike.
      it 'plays every strike of seeded random arpeggios in every legacy mode' do
        keys = %w[z x c v b n m , s d]
        rng = Random.new(1202)
        %i[tap legato hold].each do |mode|
          [nil, 0.25, 0.5, 0.66].each do |delay|
            kb.off_mode = mode
            kb.repeat_delay = delay if delay
            out.log.clear
            t = 100.0
            last = nil
            strikes = 60.times.map do
              k = (keys - [last]).sample(random: rng)
              t += 0.06 + rng.rand * 1.24
              press(k, t)
              kb.tick(t)
              last = k
            end
            kb.all_off(t + 10)
            expect(out.log.count { |e| e[0] == :on }).to eq(strikes.length), "#{mode} delay #{delay.inspect}"
          end
        end
      end
    end

    it 'holds a chord as long as its last key repeats (the OS repeats only that one)' do
      kb.off_mode = :hold
      press('z', 0.0)
      press('c', 0.02)
      hold('b', 0.04, 2.0)
      expect(out.sounding.sort).to eq([48, 52, 55])
      kb.tick(2.2)
      expect(out.sounding).to be_empty
      offs = out.log.select { |e| e[0] == :off }.map(&:last).uniq
      expect(offs.length).to eq(1) # all three at once
    end

    it 'plays fixed lengths in :tap mode without retriggering on autorepeat' do
      kb.off_mode = :tap
      kb.tap = 0.2
      hold('z', 0.0, 1.0)
      kb.tick(2)
      expect(out.log).to eq([[:on, 48, 96, 0, 0.0], [:off, 48, 0, 0.2]])
    end

    it 'holds each note until the next one in :legato mode, the new note first' do
      kb.off_mode = :legato
      press('z', 0.0)
      press('x', 0.3)
      press('x', 0.8) # an autorepeat
      kb.tick(5)
      expect(out.log).to eq([[:on, 48, 96, 0, 0.0], [:on, 50, 96, 0, 0.3], [:off, 48, 0, 0.301]])
      expect(out.sounding).to eq([50])
      kb.all_off(6.0)
      expect(out.sounding).to be_empty
    end

    it 'toggles the sustain pedal with Space, and Esc turns everything off' do
      press(' ', 0.0)
      press('z', 0.1)
      press(:escape, 0.2)
      expect(out.log).to eq([[:cc, 64, 1.0, 0, 0.0], [:on, 48, 96, 0, 0.1], [:off, 48, 0, 0.2], [:cc, 64, 0.0, 0, 0.2], [:cc, 123, 0.0, 0, 0.2]])
      expect(kb.view.sustain).to eq(false)
    end
  end

  it 'never leaves notes sounding: all_off in every mode' do
    %i[release hold tap legato].each do |mode|
      kb.off_mode = mode
      kb.releases = mode == :release
      %w[z c b q].each_with_index { |c, i| press(c, 10 + i * 0.01) }
      kb.all_off(11)
      expect(out.sounding).to be_empty, mode.to_s
      expect(kb.held).to be_empty
    end
  end

  describe 'step entry' do
    before { kb.entry = :step }

    def type(keys, t = 0.0)
      keys.each { |k| press(k, t += 1) }
      t
    end

    it 'builds a Seq from notes, lengths, rests, ties, dots, triplets, and marks, which prints itself back as Ruby' do
      type(%w[z x 3 c r 4 8 v 8 t 9 5 b 9 Z a ` 1 n])
      clip = kb.step.clip
      text = clip.to_ruby
      expect(text).to eq('seq(C3, D3, E3.n4, Rest.n4, F3.n8.d, Tie, G3.n16.t, C3.n16.slide, A3.n1, key: :c).n8')
      expect(MB::Sound.module_eval(text).events).to eq(clip.events)
      expect(kb.view.step.count).to eq(9)

      press(:backspace, 20)
      expect(kb.step.clip.to_ruby).to eq('seq(C3, D3, E3.n4, Rest.n4, F3.n8.d, Tie, G3.n16.t, C3.n16.slide, key: :c).n8')
    end

    it 'joins notes played together into a chord, by time or (with releases) while a key is held' do
      press('z', 1.0)
      press('c', 1.05)
      press('b', 1.07)
      press('x', 3.0)
      expect(kb.step.clip.to_ruby).to eq('seq(C3.n8 & E3.n8 & G3.n8, D3, key: :c).n8')

      kb.step.clear
      kb.releases = true
      press('z', 5.0)
      press('c', 5.5) # z still down
      press('z', 5.6, type: :release)
      press('c', 5.7, type: :release)
      press('v', 6.0)
      expect(kb.step.clip.to_ruby).to eq('seq(C3.n8 & E3.n8, F3, key: :c).n8')
    end

    it 'sounds each note for its length, plays the clip with p, and hands the clip over on Enter' do
      finished = nil
      kb.on_finish = ->(c) { finished = c }
      press('2', 0.0) # half notes: 1 s at 2 s per whole note
      press('z', 1.0)
      expect(out.log).to eq([[:on, 48, 96, 0, 1.0]])
      expect(kb.wait(1.0)).to eq(1.0)
      kb.tick(2.0)
      expect(out.sounding).to be_empty

      press('x', 3.0)
      kb.tick(4.0)
      out.log.clear
      press('p', 10.0)
      [10.0, 11.0, 12.0].each { |t| kb.tick(t) }
      expect(out.log).to eq([[:on, 48, 95, 0, 10.0], [:off, 48, 0, 11.0], [:on, 50, 95, 0, 11.0], [:off, 50, 0, 12.0]])

      press(:enter, 13.0)
      expect(finished.to_ruby).to eq('seq(C3, D3, key: :c).n2')
      expect(kb.clip).to equal(finished)
      expect(kb.step.clip).to be_nil
    end

    it 'swaps the clip so far, looping, with w or Shift-Enter, keeping the steps' do
      swapped = []
      kb.on_swap = ->(c) { swapped << c }
      type(%w[z x])
      press('w', 10)
      press(:enter, 11, :shift)
      expect(swapped.map(&:to_ruby)).to eq(['seq(C3, D3, key: :c).n8.loop'] * 2)
      expect(swapped.first.looping?).to eq(true)
      expect(kb.view.step.count).to eq(2)
      expect(kb.step.clip).not_to be_nil
      expect(kb.clips.length).to eq(2)
    end

    it 'leaves the upper row quiet and goes back to playing with Tab' do
      press('w', 1.0)
      expect(out.log).to be_empty
      expect(kb.message).to match(/lower row/)
      press(:tab, 2.0)
      expect(kb.entry).to eq(:play)
      press('w', 3.0)
      expect(out.log.first[1]).to eq(62)
    end
  end

  describe MB::Sound::UI::Panes::Keyboard do
    it 'draws the strip with the held keys, the octave, the mode, and the step clip' do
      kb.releases = true
      press('z', 0.0)
      press('e', 0.0)
      grid = MB::Term::Cells.new(60, 8)
      c = MB::Sound::UI::Canvas.new(grid, 0, 0, 60, 8)
      pane = MB::Sound::UI::Panes::Keyboard.new(kb)
      pane.draw(c, nil, {})
      lines = grid.to_text(:none).lines.map(&:rstrip)
      # (:auto names itself, ui-api-1; nothing armed: the arm hint's shortest form, ux-friction-3)
      expect(lines[0]).to eq('KEYBOARD C3-A5  vel 96  ch 1  auto (release)  arm :name')
      # Scaled (3 columns per white key at 60 wide, 5 rows): letters in the
      # keys, black keys' on their lowest row, C names above the white ones
      expect(lines[3]).to eq(' s  d     g  h  j     l2 ;3    5  6  7     9  0     =')
      expect(lines[4]).to eq('C3                   C4                   C5')
      expect(lines[5]).to eq('z  x  c  v  b  n  m  ,q .w /e r  t  y  u  i  o  p  [  ]  \\')
      expect(lines[6]).to eq('played C3 E4')
      # Held keys fill from the bottom by velocity (96 of 127: 4 of 5 rows)
      armed = "38;2;#{MB::Term::Themes.rgb(:armed).join(';')}"
      colored = grid.lines(:truecolor).map { |l| l.include?(armed) }
      expect(colored[1..5]).to eq([false, true, true, true, true])
      # A narrow pane falls back to the compact strip
      small = MB::Term::Cells.new(36, 8)
      pane.draw(MB::Sound::UI::Canvas.new(small, 0, 0, 36, 8), nil, {})
      expect(small.to_text(:none).lines.map(&:rstrip)[4]).to eq('zsxdc vgbhnjm ,l.;/')

      kb.entry = :step
      %w[z x].each_with_index { |k, i| press(k, 1.0 + i); press(k, 1.0 + i, type: :release) }
      pane.draw(c, nil, {})
      lines = grid.to_text(:none).lines.map(&:rstrip)
      expect(lines[5]).to eq('next note n8  steps 2  0.25 whole notes')
      expect(lines[6]).to start_with('1=n1 2=n2 3=n4') # (the length legend, panel round 2 K17)
      expect(lines.join("\n")).to include('seq(C3, D3, key: :c).n8')
    end

    # It draws at the target rate as a live pane: on ui :wall at 122 fps its
    # piano's Strings and Arrays were 90k objects a second, more than half
    # the process's garbage (2026-11-17: 957 objects a draw at 137x8, now
    # under 100)
    it 'draws the piano without making Strings and Arrays per key' do
      %w[z c b].each { |k| press(k, 0.0) }
      grid = MB::Term::Grid.new(137, 8)
      c = MB::Sound::UI::Canvas.new(grid, 0, 0, 137, 8)
      pane = MB::Sound::UI::Panes::Keyboard.new(kb)
      snap = ui_fake_snapshot
      state = {}
      10.times { pane.draw(c, snap, state) }
      before = GC.stat(:total_allocated_objects)
      50.times { pane.draw(c, snap, state) }
      expect((GC.stat(:total_allocated_objects) - before) / 50.0).to be < 200
    end

    it 'fills a zoomed pane by its sections: taller keys, the chord held, a roll of recent notes, the armed tracks (ux-1 r3 item 31)' do
      kb.releases = true
      %w[z c b].each { |k| press(k, 0.0) } # C3 E3 G3
      grid = MB::Term::Cells.new(100, 36)
      c = MB::Sound::UI::Canvas.new(grid, 0, 0, 100, 36)
      pane = MB::Sound::UI::Panes::Keyboard.new(kb)
      state = {}
      snap = ui_fake_snapshot
      pane.draw(c, snap, state)
      lines = grid.to_text(:none).lines.map(&:rstrip)
      parts = MB::Sound::UI::Sections.allocate(pane.sections(false), 36)
      expect(parts.keys).to eq(%i[header piano chord played roll armed])
      expect(parts[:piano]).to eq(14)
      expect(lines.join("\n")).to include('held C3 E3 G3  C', 'last 4 s', 'armed lead', 'Enter: capture what you played into :lead')
      roll = lines.index { |l| l.start_with?('last 4 s') }
      expect(lines[roll + 1, 3].map { |l| l[0, 3] }).to eq(%w[G3 E3 C3])
      # At its usual 8 rows only the header, piano, and played lines
      expect(MB::Sound::UI::Sections.allocate(pane.sections(false), 8)).to eq(header: 1, piano: 5, played: 2)
    end
    # (ux-friction-3, the maintainer at a 103x8 keyboard pane: "the message
    # about arming should be shown on smaller keyboard sizes whenever
    # possible.  I keep forgetting that \"arm\" is a thing.")
    it 'says arm :name at every size with room for it, and names the armed tracks instead' do
      none = Struct.new(:armed).new([])
      lead = Struct.new(:armed).new(%i[lead])
      pane = MB::Sound::UI::Panes::Keyboard.new(kb)
      draw = ->(w, h, snap) {
        grid = MB::Term::Cells.new(w, h)
        pane.draw(MB::Sound::UI::Canvas.new(grid, 0, 0, w, h), snap, {})
        grid.to_text(:none).lines.map(&:rstrip)
      }
      # His pane: 103 wide, 8 rows (no room for the armed rows): the
      # header's longest form
      lines = draw.(103, 8, none)
      expect(lines[0]).to eq('KEYBOARD C3-A5  vel 96  ch 1  auto (tap) (no key-up)  nothing armed: arm :name plays a track')
      expect(lines[7]).to eq('NAV K (or ui.keys, F2): play the keyboard')
      # Narrower: shorter forms, down to the command alone
      expect(draw.(80, 8, none)[0]).to end_with('(no key-up)  arm :name plays a track')
      expect(draw.(64, 8, none)[0]).to end_with('(no key-up)  arm :name')
      # No room in the header: it leads the keys' hint row
      lines = draw.(50, 8, none)
      expect(lines[0]).not_to include('arm')
      expect(lines[7]).to start_with('arm :name plays a track  NAV K')
      # Ten rows: the armed rows themselves (above the chord and the roll),
      # and the header keeps to the keyboard
      lines = draw.(103, 10, none)
      expect(lines[0]).not_to include('arm')
      expect(lines[8]).to start_with('nothing armed: the default patch plays; arm :name to play a track')
      expect(MB::Sound::UI::Sections.allocate(pane.sections(false), 10)).to eq(header: 1, piano: 5, played: 2, armed: 2)
      # Armed: the header names the track, the hint row is the keys' own
      lines = draw.(103, 8, lead)
      expect(lines[0]).to end_with('(no key-up)  -> lead')
      expect(lines[7]).to eq('NAV K (or ui.keys, F2): play the keyboard')
      expect(draw.(103, 10, lead)[8]).to eq('armed lead')
    end
  end

  describe MB::Sound::UI::Sections do

    it 'gives sections their preferred rows in priority order, then grows them, never past the height' do
      sec = MB::Sound::UI::Sections::Section
      secs = [sec.new(name: :a, min: 1, priority: 0), sec.new(name: :b, min: 2, pref: 3, max: 6, priority: 1), sec.new(name: :c, min: 4, pref: 4, max: 9, priority: 2)]
      expect(described_class.allocate(secs, 3)).to eq(a: 1, b: 2)
      expect(described_class.allocate(secs, 8)).to eq(a: 1, b: 3, c: 4)
      expect(described_class.allocate(secs, 30)).to eq(a: 1, b: 6, c: 9)
      100.times do |h|
        got = described_class.allocate(secs, h)
        expect(got.values.sum).to be <= h
        got.each { |n, r| s = secs.find { |x| x.name == n }; expect(r).to be_between(s.min, s.max) }
      end
    end
  end

  describe MB::Sound::UI::ChordName do
    it 'names chords from held notes, inversions with their bass' do
      expect(described_class.of([60, 64, 67])).to eq('C')
      expect(described_class.of([57, 60, 64, 67])).to eq('Am7')
      expect(described_class.of([64, 67, 72])).to eq('C/E')
      expect(described_class.of([55, 62])).to eq('G5')
      expect(described_class.of([60])).to eq('C')
      expect(described_class.of([60, 61])).to be_nil
    end
  end
end

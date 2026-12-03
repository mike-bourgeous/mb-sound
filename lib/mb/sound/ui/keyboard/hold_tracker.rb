module MB
  module Sound
    module UI
      class Keyboard
        # Tells presses from autorepeats for terminals that send no key
        # releases (legacy encoding): a held key sends one press, then
        # after the OS repeat delay (X11 660 ms, KDE 600 ms, GNOME 500 ms,
        # macOS often 375 ms or less, many vim users 200-300 ms) a press
        # every repeat interval (25-40 ms); a key released sends nothing.
        #
        # Each key is a small state machine (STATES, TRANSITIONS; specs
        # walk every pair):
        #
        # - :idle (no record, or its time ran out) --press--> :pressed
        #   (returns :new; :strike after another key's event if the key
        #   has a record, so :hold restrikes a note its chord still holds)
        # - :pressed --press after a short gap (<= #repeat_gap: no person
        #   strikes one key that fast) or about the learned repeat delay
        #   (within #tolerance)--> :repeating (:repeat); any other gap is a
        #   new strike, staying :pressed (:strike)
        # - :repeating --press after a short gap--> :repeating (:repeat);
        #   a longer gap --> :pressed (:strike)
        # - :pressed or :repeating --press after another key's event
        #   (:other_key)--> :pressed (:strike), whatever the gap
        # - any --terminal-reported repeat (kitty)--> :repeating (:repeat)
        #
        # Operating systems repeat only the key pressed last, so a press is
        # an autorepeat only if no other key (a note key or any other key
        # the keyboard sees, #other_key) came since this key's last event:
        # an arpeggio key coming around again after about the repeat delay
        # (C E G at 6 notes a second, C E G C in 16ths at 120 BPM) is a
        # strike (keys-tap-1: those strikes were dropped as first repeats).
        # Only a key struck again with nothing in between is classified by
        # its gap.
        #
        # Learning: the interval from repeats; the delay from the gap
        # before the first repeat, including retroactively: a press counted
        # as a strike (or a new press soon after the key's last event) that
        # is followed by a short-gap repeat was the OS delay all along, so
        # the next hold is recognized (Konsole, ux-1 round 3 item 9: with
        # delays outside the old fixed window every repeat looked like a
        # strike and retriggered, in every note-off mode).
        #
        # Deadlines (#deadlines): until the first repeat, the delay plus
        # FIRST_SLACK after the press; after a repeat, 2.5 intervals plus
        # REPEAT_SLACK after it.  Operating systems repeat only the last key
        # pressed, so keys pressed within CHORD seconds of each other form a
        # chord that holds as long as any of them repeats.
        #
        # Only the times of key events count (no wall clock), so specs
        # drive it with made-up times.
        class HoldTracker
          # Repeat delay and interval (seconds) assumed until measured
          # (between GNOME's 500 ms and KDE's 600 ms).
          DELAY = 0.55
          INTERVAL = 0.035

          # How far from the delay a first repeat may arrive: before the
          # delay is learned (covers 470-630 ms), and after.
          TOLERANCE = 0.08
          LEARNED_TOLERANCE = 0.04

          # Gaps at most this long are always repeats (about 11 per second:
          # faster than anyone re-strikes one key).
          REPEAT_GAP = 0.09

          # Extra time after the expected first repeat, and after a repeat.
          FIRST_SLACK = 0.12
          REPEAT_SLACK = 0.03

          # Keys pressed within this many seconds hold together.
          CHORD = 0.06

          # Bounds of what the tracker learns, from the systems' own ranges
          # (design/notes/terminal_ui.md, Key repeats: X11/XKB, KDE Plasma,
          # GNOME, the Linux console, macOS, Windows; keys-tap-2).
          #
          # Delays (seconds): MIN_DELAY is the short-gap window (KDE allows
          # 100 ms, macOS 225 ms in its settings and less by `defaults`;
          # anything shorter is a repeat by its gap anyway); MAX_DELAY covers
          # the longest slider settings of Windows and the console (1 s) with
          # room for jitter.  Gaps longer than this are never a repeat delay.
          MIN_DELAY = REPEAT_GAP
          MAX_DELAY = 1.2

          # Intervals (seconds): MIN_INTERVAL is KDE's fastest rate (200 per
          # second; macOS floors at 1/60 s); events of one key closer than
          # that with nothing between are still repeats (no one restrikes a
          # key that fast), they only teach nothing (batched reads arrive
          # microseconds apart).  MAX_INTERVAL: at most 10 per second, so
          # #repeat_gap stays under 0.18 s (keys-tap-1: a one-key tremolo
          # slowing step by step taught intervals up to the old 0.2 s bound,
          # a short-gap window of 0.36 s that ate same-key restrikes up to
          # almost 3 a second).  Every system's default (25-30 per second)
          # and the fastest settings fit; OS rates slower than the 90 ms
          # window (below about 11 per second: slow Windows, console, and
          # KDE settings) are never learned at all, since their first
          # repeats look like strikes, and retrigger in :tap and :hold.
          MIN_INTERVAL = 0.005
          MAX_INTERVAL = 0.1

          # The last key (#other_key) when it was not one the tracker
          # classifies.
          OTHER = Object.new.freeze

          # Per-key states and what a press does in each ([result, next]).
          STATES = %i[idle pressed repeating].freeze
          TRANSITIONS = {
            [:idle, :press] => %i[new pressed],
            [:pressed, :short_gap] => %i[repeat repeating],
            [:pressed, :delay_gap] => %i[repeat repeating],
            [:pressed, :other_gap] => %i[strike pressed],
            [:pressed, :reported_repeat] => %i[repeat repeating],
            [:pressed, :other_key] => %i[strike pressed],
            [:repeating, :short_gap] => %i[repeat repeating],
            [:repeating, :delay_gap] => %i[strike pressed],
            [:repeating, :other_gap] => %i[strike pressed],
            [:repeating, :reported_repeat] => %i[repeat repeating],
            [:repeating, :other_key] => %i[strike pressed],
            [:idle, :reported_repeat] => %i[repeat repeating],
            [:idle, :other_key] => %i[strike pressed],
          }.freeze

          # The repeat delay and interval (learned).
          attr_reader :delay, :interval

          # True once the delay was measured from a repeat.
          def learned? = @learned

          def initialize(delay: DELAY, interval: INTERVAL)
            @delay = delay
            @interval = interval
            @learned = false
            @keys = {}
            @group = 0
            @last_key = nil
          end

          # Sets the repeat delay (seconds) outright, as learned.
          def delay=(seconds)
            @delay = seconds.to_f
            @learned = true
          end

          # Gaps at most this long are repeats.
          def repeat_gap = [REPEAT_GAP, @interval * 1.8].max

          # How far from the delay a first repeat may come.
          def tolerance = @learned ? LEARNED_TOLERANCE : TOLERANCE

          # The state of +key+ at +now+ (:idle, :pressed, :repeating).
          def state(key, now)
            s = @keys[key]
            s.nil? || now > expires(s) ? :idle : s[:state]
          end

          # A key event for +key+ at +now+: :new (a first press), :strike
          # (pressed again, not a repeat), or :repeat.  +repeat: true+ when
          # the terminal says it is a repeat.
          def press(key, now, repeat: false)
            s = @keys[key]
            state = s.nil? || now > expires(s) ? :idle : s[:state]
            gap = s && now - s[:last]
            others = @last_key != key # (another key's event since this key's last)
            @last_key = key
            event = classify(state, gap, repeat, others)
            result, nxt = TRANSITIONS.fetch([state, event])
            # (a gap with other keys in it is never the OS repeat delay)
            maybe = gap && !others && gap <= MAX_DELAY ? gap : nil

            case result
            when :new
              # (a key struck again soon after its record ran out: that gap
              # may still turn out to be the repeat delay)
              @keys[key] = { state: nxt, at: now, last: now, repeats: 0, group: group_for(now), maybe_delay: maybe }
            when :strike
              s.merge!(state: nxt, at: now, last: now, repeats: 0, maybe_delay: maybe)
              s[:group] = group_for(now, s) if state == :idle # (its old chord is long gone)
            when :repeat
              s ||= (@keys[key] = { state: nxt, at: now, last: now, repeats: 0, group: group_for(now), maybe_delay: nil })
              learn(s, gap, event) if gap
              s[:state] = nxt
              s[:repeats] += 1
              s[:last] = now
              s[:maybe_delay] = nil
            end
            result
          end

          # When each of +keys+ should end ({key => time}), chords taking
          # their latest member's time.
          def deadlines(keys)
            times = {}
            groups = Hash.new(-Float::INFINITY)
            keys.each do |k|
              s = @keys[k] or next
              t = expires(s)
              times[k] = t
              groups[s[:group]] = t if t > groups[s[:group]]
            end
            times.to_h { |k, _| [k, groups[@keys[k][:group]]] }
          end

          # Records an event of a key the tracker does not classify (an
          # octave or mode key, a key of another pane): the OS would repeat
          # that key now, so the next press of any tracked key is a strike.
          def other_key
            @last_key = OTHER
          end

          # Forgets every key.
          def clear
            @keys.clear
            @last_key = nil
          end

          private

          # The event class of a press in +state+ after +gap+ seconds.
          def classify(state, gap, reported, others)
            return :reported_repeat if reported
            return :other_key if others && gap
            return :press if state == :idle
            return :short_gap if gap <= repeat_gap
            return :delay_gap if (gap - @delay).abs <= tolerance
            :other_gap
          end

          # The time after which +s+'s key counts as released.
          def expires(s)
            if s[:state] == :pressed
              s[:at] + @delay + [FIRST_SLACK, tolerance].max
            else
              s[:last] + @interval * 2.5 + REPEAT_SLACK
            end
          end

          # Joins a chord of keys pressed within CHORD seconds (not yet
          # repeating), else starts a group.
          def group_for(now, own = nil)
            near = @keys.each_value.find { |s| !s.equal?(own) && s[:repeats] == 0 && (now - s[:at]).abs <= CHORD }
            near ? near[:group] : (@group += 1)
          end

          # Follows the OS's repeat timing from the gaps between events.
          # Only presses of the last key pressed with no other key between
          # get here as :short_gap or :delay_gap (or carry a maybe_delay), so
          # other keys never teach; delays are learned within
          # MIN_DELAY..MAX_DELAY, intervals within MIN_INTERVAL..MAX_INTERVAL.
          def learn(s, gap, event)
            if s[:repeats] == 0 && event == :delay_gap
              learn_delay(gap)
            elsif s[:repeats] == 0 && s[:maybe_delay]
              # The press before this short-gap repeat was the OS's first repeat
              learn_delay(s[:maybe_delay])
            end
            @interval = (@interval * 0.8 + gap * 0.2).clamp(MIN_INTERVAL, MAX_INTERVAL) if event == :short_gap && s[:repeats] > 0 && gap.between?(MIN_INTERVAL, MAX_INTERVAL)
          end

          def learn_delay(gap)
            return unless gap.between?(MIN_DELAY, MAX_DELAY)
            @delay = @learned ? (@delay * 0.5 + gap * 0.5) : gap
            @learned = true
          end
        end
      end
    end
  end
end

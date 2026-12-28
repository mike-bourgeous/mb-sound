module MB
  module Sound
    # Console methods for buses and sends (see Session::Buses and
    # design/notes/buses.md): named effect buses that tracks send to, group
    # buses that tracks play into, and sidechains that read a bus or track
    # by name.  MB::Sound extends itself with this module.
    #
    # Example (bin/sound.rb):
    #     bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }
    #     bus(:echo, to: :verb) { |sig| sig.delay(1.n8.dotted, feedback: 0.4, mix: 1) }
    #     bg :keys, 220.hz.triangle.at(-20.db), send: { verb: -12.db, echo: -18.db }
    #     feed :keys, :verb, -6.db, over: 2.bars    # change a send (journaled, undoable)
    #     feed :keys, :echo, :space                 # a send following knob :space
    #     track(:lead, pre_send: { verb: -6.db }) { |c| ... }   # pre-fader: level 0 still sends
    #     track(:pad, pre_mute_send: { verb: -6.db }) { |c| ... } # pre-mute: muted, still sends
    #     feed :lead, :verb, -6.db, pre: true       # switch a send live (pre: :mute, pre: false)
    #     track(:kick, to: :drums) { |k| tr808(k) } # a track's main out into a bus
    #     bg :bass, bass_line.duck(:drums, only: :kick)   # sidechain from a drum voice
    #     mute :verb; solo :keys                    # buses are strip names (a solo keeps its buses)
    #     buses                                     # what each bus does
    module BusMethods
      # With a block (or +to:+), defines bus +name+: the block builds its
      # effect chain from the bus input like a master chain (one parameter
      # gets every channel as a bundle; no block passes it through), and
      # its output goes to +to:+ (:master, the default, or another bus).
      # Defining it again swaps the chain at the launch point (+on:+,
      # +in:+, +at:+) with the old chain's tails spilling over, or over a
      # +fade:+ in bars (0 cuts).  Returns the journal entry.
      #
      # Without a block or +to:+, returns a node that reads bus (or track)
      # +name+ in a graph: a bundle of the session's channels, or with
      # +only:+ the node of that name inside the track's graph (a drum
      # voice, or a node given `.named(:x)`), one channel.
      #
      #     bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }
      #     pad.compress(sidechain: bus(:drums))
      def bus(name = nil, *rest, to: nil, only: nil, at: nil, on: nil, in: nil, fade: nil, &block)
        if name.nil?
          # (`bus` alone, from the take; omnibus15)
          raise ArgumentError, 'bus needs a name: `bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }` makes one, ' \
                               '`track :keys, send: { verb: -12.db }` feeds it, `bus(:verb)` alone reads it, `buses` lists them'
        end
        unless rest.empty?
          raise ArgumentError, "bus takes its effects as a block (bus(#{name.inspect}) { |sig| sig.reverb(:hall, mix: 1) }), got #{rest.map(&:inspect).join(', ')}; unbus #{name.inspect} takes the bus out"
        end
        point = LaunchPoint.of(binding) or return nil
        if block.nil? && to.nil?
          raise ArgumentError, 'Pass a block or to: to define a bus (bus(:name) alone reads it)' if point.given? || !fade.nil?
          return Session.current.bus_tap(name, only: only)
        end
        raise ArgumentError, 'only: is for reading a bus or track (bus(:drums, only: :kick)), not for defining one' if only

        session_command(name, label: "bus #{name.inspect}", kind: :bus) { |s, time|
          s.bus(name, to: to || :master, at: point, fade: fade, start_time: point.given? ? nil : time, &block)
        }
      end

      # Lists the buses: name => "verb: reverb (to master)".
      def buses
        Session.current.bus_info
      end

      # Changes the send from player or track +name+ into bus +bus+ to
      # +level+ (a linear gain like `-6.db`, 0 for off, or a knob name or
      # node to follow): now with a 5 ms glide, at a launch point (+on:+,
      # +in:+, +at:+), or over +over:+ (bars, a Duration, or a Length;
      # linear in gain, shaped by +curve:+, from where it is or +from:+).
      # Returns the journal entry; undoable.  Also available as
      # #send_level and #fx_send (`send` is every Ruby object's method-call
      # method).
      #
      # +pre: true+ makes the send pre-fader (like `pre_send:` on a
      # track): it hears the track after its fades and before its level,
      # so `level :lead, 0` silences the dry sound while the bus still gets
      # it (a reverb lead-in); a muted track sends nothing.  +pre: :mute+
      # makes it pre-mute (like `pre_mute_send:`): a muted track keeps
      # feeding it too.  +pre: false+ makes it post-fader again; the level
      # may be left out to switch only where it taps.
      #
      #     feed :keys, :verb, -6.db, over: 2, on: :bar
      #     feed :lead, :verb, -6.db, pre: true
      #     feed :lead, :verb, pre: false
      def feed(name, bus, level = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil, pre: nil)
        point = LaunchPoint.of(binding) or return nil
        name = player_name(name)
        session_command(name, label: "feed #{name.inspect}, #{bus.inspect}", kind: :send) { |s, time|
          s.feed(name, bus, level, at: point, over: over, curve: curve, from: from, smooth: smooth, pre: pre, start_time: point.given? ? nil : time)
        }
      end
      alias send_level feed
      alias fx_send feed

      # Takes sends out: from track, `bg` name, or bus +name+ into +buses+, or
      # every one with none named, now with a 5 ms glide or at a launch point
      # (+on:+, +in:+, +at:+).  One undo step.  A send turned to 0 (`feed :pad,
      # :echo, 0`) stays, silent, for a fader; `mute :"pad>echo"` keeps its
      # level.  Returns the buses.
      #
      #     unfeed :pad, :echo
      #     unfeed :pad
      def unfeed(name, *buses, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        name = player_name(name)
        session_command(buses, label: "unfeed #{name.inspect}") { |s, time|
          s.unfeed(name, *buses, at: point.given? ? point : nil, start_time: point.given? ? nil : time)
        }
      end

      # Takes bus +name+ out: its sound fades over 5 ms, what feeds it goes with
      # it (a track whose main out it was plays where the bus went), and its
      # name is free again.  One undo step, which brings it all back.  `mute
      # :echo` silences a bus that stays.  A track or player of that name goes
      # as #untrack takes it.
      #
      # +at:+, +on:+, and +in:+ (LaunchPoint) take it out there, as #untrack.
      #
      #     unbus :echo
      #     undo               # it's back, with its sends
      #     unbus :echo, at: bar(33)
      def unbus(name, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        name = player_name(name)
        return take_out('unbus', name, point) if point.given?
        session_command(name, label: "unbus #{name.inspect}", kind: :unbus) { |s, time| s.arrangement.untrack(name, word: 'unbus', start_time: time) }
      end

      # The routing of every player name: name => { to:, send: { bus =>
      # level } }, pre-fader and pre-mute sends under +pre_send:+ and
      # +pre_mute_send:+.
      def routes
        Session.current.routes
      end
    end
  end
end

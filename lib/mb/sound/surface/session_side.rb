module MB
  module Sound
    module Surface
      # What the mapping layer does to a Session, through the commands and
      # Session methods that exist (never a parallel engine): the inspected
      # track's params by inspector section (UI::Inspect), knob positions
      # 0..1 (each knob's own range and curve), a live move while a control
      # moves (Session#preview_turn) and one journaled console line when it
      # stops (Session#gesture_line run as the console runs a pane's line:
      # one undo step), the listening level (Session.monitor_gain), and the
      # library (Library::TrackSound: entry, diff, revert, save, step;
      # `track`, `audition`).  The mapper calls it; specs give the mapper a
      # stand-in with the same methods.
      class SessionSide
        # One param on a column: +knob+ (the Session knob's name), +label+
        # (the param's name, as the inspector shows it), +param+ (its
        # name on the track's library entry, for revert; nil when it is not
        # an entry param).
        Binding = Data.define(:knob, :label, :param) do
          include OneLinePrint

          def inspect = "#<Surface::Binding #{knob}>"
        end

        # Listening level positions: 0 is silence, else -48 dB..0 dB evenly
        # in dB.
        LEVEL_FLOOR_DB = -48.0

        # +session+: a Session (default: the current one, read at each call).
        def initialize(session = nil)
          @session = session
          @gatherer = UI::Inspect::Gatherer.new
        end

        def session = @session || Session.current

        # The track the inspector shows (its target), or nil.
        def inspected_track
          t = UI::Inspect.target
          t && t[:track]
        end

        # { section => [Binding, ...] } of track +track+'s params the
        # inspector shows, in its order (sections in signal order: source,
        # filter, amp, mod, fx; params a knob drives only).
        def sections(track)
          info = @gatherer.call(session, { track: track })
          return {} unless info && info.track == track

          entry_params = begin
            Library::TrackSound.values(track, session: session).keys
          rescue ArgumentError
            []
          end
          out = Hash.new { |h, k| h[k] = [] }
          seen = {}
          info.nodes.each do |n|
            next unless n.section && UI::Inspect::SECTIONS.include?(n.section)

            n.params.values.each_key do |pname|
              kn = n.knob_of(pname) or next
              next if seen[kn]

              seen[kn] = true
              leaf = (Session::Name[kn].leaf rescue nil) || kn
              out[n.section] << Binding.new(knob: kn, label: leaf.to_s, param: entry_params.include?(leaf.to_sym) ? leaf.to_sym : nil)
            end
          end
          UI::Inspect::SECTIONS.to_h { |s| [s, out[s].freeze] }.reject { |_, v| v.empty? }
        end

        # Knob +name+'s position 0..1, or nil (no such knob).
        def position(name)
          k = session.knobs[name] or return nil
          v = k.value
          return nil unless v.is_a?(Numeric)

          k.spec.position(v.to_f).to_f.clamp(0.0, 1.0)
        end

        # Knob +name+'s value as text ("2400 Hz"), or nil.
        def value_text(name)
          k = session.knobs[name] or return nil
          k.respond_to?(:value_string) ? k.value_string : GraphNode::Knob.number(k.value).to_s
        end

        # Moves knob +name+ to position +pos+ live (unjournaled, a gesture
        # step).  Returns the value.
        def preview(name, pos)
          k = session.knobs[name] or return nil
          session.preview_turn(name, k.spec.value(pos.to_f.clamp(0.0, 1.0)))
        end

        # Ends knob +name+'s gesture: its one console line (journaled, one
        # undo step), run as the screen runs a pane's line.  Returns the
        # line, or nil when there was no gesture.
        def commit(name)
          code = session.gesture_line(name) or return nil
          UI.run_line(code, session)
          code
        end

        # The listening level as a position (see LEVEL_FLOOR_DB).
        def level_position
          g = Session.monitor_gain.to_f
          return 0.0 if g <= 0

          db = 20 * Math.log10(g)
          ((db - LEVEL_FLOOR_DB) / -LEVEL_FLOOR_DB).clamp(0.0, 1.0)
        end

        # Sets the listening level from position +pos+.
        def level_position=(pos)
          pos = pos.to_f.clamp(0.0, 1.0)
          Session.monitor_gain = pos <= 0 ? 0.0 : 10**((LEVEL_FLOOR_DB * (1 - pos)) / 20.0)
        end

        # The library entry track +track+ plays, or nil.
        def entry(track) = Library::TrackSound.entry(track, session: session)

        # { param => [saved, now] } (empty as saved, nil when the track's
        # sound can't be compared: not a library document).
        def diff(track)
          Library::TrackSound.diff(track, session: session)
        rescue ArgumentError
          nil
        end

        # Turns +params+ (all when none) back to the saved values.
        def revert(track, *params) = Library::TrackSound.revert(track, *params, session: session)

        # Saves the track's sound: a new entry (bump) or over the loaded one
        # (+replace+).  Returns the path; raises ArgumentError with why not.
        def save(track, replace: false) = Library::TrackSound.save(track, replace: replace, bump: !replace, session: session)

        # Loads the entry +by+ steps along the shelf (1 next, -1 previous)
        # onto the track.  Returns the entry, or nil.
        def step(track, by)
          e = entry(track) or raise ArgumentError, "track #{track.inspect} plays no library instrument to step from"
          nxt = Library::TrackSound.step(e, by)
          return e if nxt.equal?(e)

          Session.with_context(session: session) { MB::Sound.track(track, nxt) }
          nxt
        end

        # Auditions the track's library entry.
        def audition(track)
          e = entry(track) or raise ArgumentError, "track #{track.inspect} plays no library instrument to audition"
          Session.with_context(session: session) { MB::Sound.audition(e) }
        end

        # Live positions of every knob in +names+ (for compare: { name =>
        # value }), and setting them back (unjournaled).
        def values(names) = names.to_h { |n| [n, session.knobs[n]&.value] }

        def restore(values)
          values.each { |n, v| session.preview_turn(n, v) if v.is_a?(Numeric) }
        end

        # The saved values of track +track+'s entry params as knob values
        # ({ knob => value }), for compare.
        def saved_values(track)
          d = diff(track) or return {}
          d.to_h { |param, (saved, _)| [Session::Name.param(track.to_sym, param), saved] }
        end
      end
    end
  end
end

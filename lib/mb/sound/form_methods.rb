module MB
  module Sound
    # Console methods for song forms, performing them, markers, and meter
    # changes (see Form, Form::Playback, Session::Markers, and
    # design/notes/arrangement.md).  MB::Sound extends itself with this
    # module.
    #
    # Example (bin/sound.rb, after defining scenes :intro, :verse, ...):
    #     flow do
    #       intro  4.bars
    #       label  :top
    #       verse  8.bars, times: 2
    #       pick   chorus: 3, drop: 1
    #       goto   :top, times: 1
    #       outro  8.bars
    #     end
    #     loop!            # stay in this section...
    #     onward           # ...then move on
    #     goto :chorus     # what plays after this section (or goto :top, a label)
    #     skip             # leave at the next bar line
    #     finish           # the outro next
    #     practice :drop   # go to the drop and stay there
    #     seek :verse      # move the timeline to the verse and play on from there
    #     marker :vo, at: bar(5, beat: 2); at_marker(:vo) { bg :vox, vox }
    #     meter 7, 8       # 7/8 from the next bar line
    module FormMethods
      # With a block, builds a song form (see Form::Builder) and plays it
      # from its launch point (+on:+, +in:+, +at:+; the next bar while
      # something plays, else now), unless +play: false+.  +seed:+ seeds
      # chance (weighted gotos and picks).  +warm_up: false+ skips the
      # tracks' warm-up before a form starts in an idle realtime session
      # (see Arrangement#warm_up).  Returns the Form (its inspect prints the
      # block back).  Without a block, returns the form playing
      # (Form::Playback; the console shows where it is, its sections with
      # the one playing in brackets, what comes next, and how to steer and
      # end it), else the loaded flow (`demo`'s, or the last one built; the
      # Form, printed as its block, after a line saying `start` plays it),
      # else nil.  Also available as #form.
      #
      # Given a section chain (+source+: an L.flow entry or what it built,
      # or any markov or lsystem with +bars:+), plays the flow `generate
      # source, bars:, length:` over this session's scenes (one scene per
      # section name; `genre(:techno).setup` makes the techno chain's), the
      # entry's bars by default; +loop: true+ starts it over when it ends,
      # forever:
      #
      #     flow L.flow.techno_chain
      #     flow L.flow.techno_chain(seed: 4), loop: true
      #
      # Given sections as data (+source+ an Array of [name, length] or
      # [name, length, { times: 2 }] steps, or a Hash of name => length;
      # see Form.data_block), plays them in order, the same as writing them
      # out in a block:
      #
      #     flow [[:dawn, 8], [:day, 16, { times: 2 }], [:dusk, 8]]
      #     flow({ dawn: 8, day: 16, dusk: 8 })
      def flow(source = nil, bars: {}, length: nil, loop: false, play: true, seed: nil, warm_up: :auto, at: nil, on: nil, in: nil, &block)
        arrangement = Session.current.arrangement
        if source.is_a?(Array) || source.is_a?(Hash)
          raise ArgumentError, 'flow takes sections as data or a block, not both' if block
          block = Form.data_block(source)
          source = nil
        end
        if source
          raise ArgumentError, 'flow takes a section chain or a block, not both' if block
          src = source
          lengths = bars
          arc = length
          block = loop ? proc { label :top; generate src, bars: lengths, length: arc; goto :top } : proc { generate src, bars: lengths, length: arc }
        end
        unless block
          pb = arrangement.playback
          return pb if pb && !pb.ended?
          if (f = TransportMethods.loaded_flow(arrangement))
            puts "\e[2mflow (not playing#{pb ? ': it ended' : ''}; start or play plays it):\e[0m" unless Session.context&.time
            return f
          end
          puts "\e[2mno flow yet: flow do intro 8; verse 8 end builds and plays one (help :flow)\e[0m" unless Session.context&.time
          return pb
        end

        point = LaunchPoint.of(binding) or return nil
        f = arrangement.build_form(&block)
        arrangement.play_form(f, at: point, seed: seed, warm_up: warm_up) if play
        f
      end
      alias form flow

      # Plays a Form (built with `flow(play: false) { }` or Form.build, or
      # from `take.form`).  See #flow.  Returns the Form::Playback.
      def play_form(form, seed: nil, warm_up: :auto, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        Session.current.arrangement.play_form(form, at: point, seed: seed, warm_up: warm_up)
      end

      # Declares a section outside a flow block, so `flow do ... end` can
      # play it with a bare call (see Arrangement#section): `section
      # :verse, 8.bars, fill: :roll`.  Also available as #define_section.
      # With no arguments, returns the section of the form playing (a
      # Symbol), or nil.
      def section(name = nil, length = nil, **options)
        if name.nil? && length.nil? && options.empty?
          pb = Session.current.arrangement.playback
          return pb && !pb.ended? ? pb.section : nil
        end
        raise ArgumentError, "section #{name.inspect} needs a length (section #{name.inspect}, 8.bars)" if length.nil?
        Session.current.arrangement.section(name, length, **options)
      end
      alias define_section section

      # Lists the sections of the form playing, like #players lists
      # players (the maintainer, 2026-11-16: "a `sections` command like
      # `players`"): section name => its lengths and passes ("8 bars x2"),
      # the one playing marked with its pass and bar, the next one with
      # where it starts, in the order they first play.  Without a form
      # playing, the loaded flow's (`demo`'s, or the last one built), else
      # an empty Hash.  The form pane on the tiled screen steers them (NAV
      # Enter on it; help :ui).
      def sections
        arrangement = Session.current.arrangement
        pb = arrangement.playback
        if pb.nil? || pb.ended?
          f = TransportMethods.loaded_flow(arrangement)
          return {} unless f
          return Form::Playback.rows_of(f).to_h { |name, text| [name, text] }
        end
        nxt = pb.upcoming
        t = arrangement.session.transport
        pb.section_rows.to_h do |name, text|
          if name == pb.section
            bars = (t.bar_at(pb.boundary) - t.bar_at(pb.pass_start)).to_r
            bars = bars.denominator == 1 ? bars.to_i : bars.to_f.round(2)
            bar = (t.bar_at(Session.current.now) - t.bar_at(pb.pass_start)).floor + 1
            [name, "#{text} (playing: pass #{pb.pass}, bar #{bar} of #{bars}#{', looping' if pb.looping?})"]
          elsif name == nxt.section
            [name, "#{text} (next, at #{nxt.at}#{nxt.committed ? '' : ', open'})"]
          else
            [name, text]
          end
        end
      end

      # Repeats the section playing now until #onward (from the next
      # boundary that hasn't been decided yet).  Returns where it applies.
      # Also available as #loop_section.
      def loop!
        form_playback.loop!
      end
      alias loop_section loop!

      # Ends #loop!: the form moves on at the next undecided boundary.  Also
      # available as #unloop! and #continue_form.
      def onward
        form_playback.onward
      end
      alias unloop! onward
      alias continue_form onward

      # Goes to +name+ next (at the next undecided boundary): a label of the
      # form (the flow carries on from there), or a section (its next
      # appearance in the play order).  Also available as #goto_section.
      def goto(name)
        form_playback.goto(name)
      end
      alias goto_section goto

      # Leaves the section playing now at the next bar line (or a launch
      # point: +on:+, +in:+, +at:+), for what follows it in the flow (or
      # +name+, a section or label as in #goto).  Returns the :skip journal
      # entry (skips aren't undo steps).  Also available as #skip_section.
      def skip(name = nil, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        pb = form_playback
        c = pb.skip(name, at: point)
        Session.current.journal[c.seq] || c.entry
      end
      alias skip_section skip

      # Goes to the form's last section (the ending) at the next undecided
      # boundary.  Also available as #finish_form.
      def finish
        form_playback.finish
      end
      alias finish_form finish

      # Goes to +name+ (a section or label, as in #goto) next and repeats
      # it until #onward (#goto and #loop!).  Also available as #rehearse.
      def practice(name)
        form_playback.practice(name)
      end
      alias rehearse practice

      # Sets marker +name+ (see Session::Markers) at a bar position (+at:
      # bar(5, beat: 2)+, a :position marker that follows the tempo) or an
      # absolute time (+at: 12.5.seconds+ or another Length, a :time marker
      # that doesn't move with the tempo).  Returns the marker.
      def marker(name, at:)
        session = Session.current
        pb = session.arrangement.playback
        if pb && !pb.ended? && (pb.form.sections.key?(name) || pb.form.labels.key?(name))
          kind = pb.form.sections.key?(name) ? 'section' : 'label'
          raise ArgumentError, "#{name.inspect} is a #{kind} of the song form playing (the form moves that marker); give your marker another name"
        end
        case at
        when LaunchPoint::Bar
          session.markers.set(name, kind: :position, pos: session.transport.bar_position(at.bar) + (at.beat.to_r - 1) / 4)
        when Length
          session.markers.set(name, kind: :time, seconds: at.to_seconds)
        else
          raise ArgumentError, "marker at: takes bar(n) or bar(n, beat: b) (a bar position), or a Length like 12.5.seconds (an absolute time); got #{at.inspect}"
        end
      end

      # Lists the markers (sections, labels, positions, times): name =>
      # where.
      def markers
        Session.current.markers.info
      end

      # Runs the block at marker +name+ (like #at_bar): now if the marker is
      # ahead, else the next time it is set (e.g. when a song form next
      # reaches section or label +name+).  Commands inside land exactly at the
      # marker.  Returns a handle with #cancel (a Session::Markers::Wait:
      # `drop = at_marker(:drop) { ... }; drop.cancel`; #scheduled? is true
      # once the marker was reached; `reset_scheduler` cancels it too).
      # Warns (with
      # suggestions) for a name that is neither a marker yet nor a section
      # or label of the form playing, which is often a typo.  Also
      # available as #on_marker.
      def at_marker(name, &block)
        raise ArgumentError, 'Pass a block to run at the marker' unless block
        session = Session.current
        pb = session.arrangement.playback
        known = session.markers.to_h.keys
        known += pb.form.sections.keys + pb.form.labels.keys if pb
        unless known.include?(name)
          hint = Form.suggest(name, known.uniq)
          warn "at_marker: no marker #{name.inspect} yet; the block runs when one is set#{hint}" unless hint.empty?
        end
        label = "at_marker #{name.inspect}"
        wait = Session::Markers::Wait.new(session.markers, name, label, block) { |_m, pos, seq|
          session.schedule(pos, description: "marker #{name.inspect}", label: label, seq: seq || false, &block)
        }
        session.markers.on(name, wait)
        wait
      end
      alias on_marker at_marker

      # Changes the meter to +beats+ beats of 1/+unit+ notes (`meter 7, 8`
      # for 7/8, `meter 3` for 3/4) from the next bar line (or the launch
      # point +on:+, +in:+, +at:+, aligned to a bar line), keeping every bar
      # number before it (see Sequence::Transport#meter).  With no
      # arguments, returns the meter map.  Also available as
      # #time_signature.
      def meter(beats = nil, unit = 4, at: nil, on: nil, in: nil)
        session = Session.current
        transport = session.transport
        return transport.meters.map(&:to_s) if beats.nil?

        raise ArgumentError, "meter needs a positive Integer number of beats (got #{beats.inspect})" unless beats.is_a?(Integer) && beats > 0
        raise ArgumentError, "meter's note value must be a power of two like 4 or 8 (got #{unit.inspect})" unless unit.is_a?(Integer) && unit > 0 && (unit & (unit - 1)).zero?

        point = LaunchPoint.of(binding) or return nil
        time = session.send(:launch_time, point, [], default: :bar)
        time = transport.next_bar_line(time)
        transport.meter(Rational(beats, unit), at: time)
      end
      alias time_signature meter

      private

      # The form playing, or an error.
      def form_playback
        pb = Session.current.arrangement.playback
        raise 'No song form is playing (start one with flow do ... end)' if pb.nil? || pb.ended?
        pb
      end
    end
  end
end

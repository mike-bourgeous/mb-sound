module MB
  module Sound
    class Session
      # Knobs that move together (console `link`, live knobs M6; notes:
      # params.md, "Links"):
      #
      #     link :"keys/dub/space", :"pad/dub/space"   # the second plays the first one's value
      #     link :bright, "pad/filter/cutoff" => 400.hz..8000.hz, "pad/amp_env/release" => 0.2..1.5
      #
      # A link is a follow (GraphNode::Knob#follow) whose map is a Link, so
      # it lives in the knob that follows: each knob keeps its own value,
      # undo and takes see an ordinary change, and a turn of the knob that
      # follows takes that one out of the link.
      module Links
        # How a linked knob reads the one it follows: as it is, or with
        # +ends+ ([low, high], in the follower's unit) across that range,
        # evenly in the follower's scale (octaves for a cutoff).
        class Link
          attr_reader :ends

          # The ends within the follower's range as it is now.
          def now = (tune; @now)

          # Knob +to+ follows knob +from+ (nil for one still to be made, of
          # 0..1).
          def initialize(from, to, ends = nil)
            @ends = ends
            @from = from
            @to = to
            tune
          end

          # The follower's values for the leader's, +x+ (a Numo::DFloat).
          def call(x)
            tune
            x = @scale.value(@lead.position(x).clip(0.0, 1.0) * (@high - @low) + @low) if @ends
            x.clip(@least, @most)
          end

          # #call for one number the leader holds (kept: it is asked every block).
          def number(x)
            tune
            return @number if @held == x

            @held = x
            x = @scale.value(@lead.position(x).clamp(0.0, 1.0) * (@high - @low) + @low) if @ends
            @number = x.clamp(@least, @most).to_f
          end

          # Where the leader has to be for the follower to be at +v+.
          def leader_at(v)
            p = @high == @low ? 0.0 : (@scale.position(v) - @low) / (@high - @low)
            @lead.value(p.clamp(0.0, 1.0))
          end

          private

          # Reads the two knobs' scales, again where one was given another range.
          def tune
            return if @specs && @specs[0].equal?(@from&.spec) && @specs[1].equal?(@to.spec)

            @specs = [@from&.spec, @to.spec]
            @lead = @from ? @from.spec.scale : Param::Scale.new(lo: 0, hi: 1)
            @scale = @to.spec.scale
            range = @to.spec.range
            @now = @ends&.map { |v| v.clamp(*range.minmax) }
            @low, @high = @now ? @now.map { |v| @scale.position(v) } : [0.0, 1.0]
            @least, @most = (@now || range.minmax).minmax
            @held = nil
          end
        end

        # Links knobs: +others+ follow knob +name+ as it is, or each path of
        # +ranges+ ({ path => low..high }) follows it across its range.  A new
        # name with +ranges+ makes a knob of 0..1 that starts where the first
        # path is, so that one doesn't jump and the rest move to match.  Two
        # sections (`link :"keys/dub", :"pad/dub"`) link each parameter both
        # have.  Returns a line saying what follows.
        def link(name, *others, at: nil, start_time: nil, **ranges)
          raise ArgumentError, 'link takes the knobs that follow (link :"keys/dub/space", :"pad/dub/space") or ranges (link :bright, "pad/filter/cutoff" => 400.hz..8000.hz)' if others.empty? && ranges.empty?
          raise ArgumentError, "link takes knobs or ranges, not both: use two lines" unless others.empty? || ranges.empty?

          time = start_time ? start_time.to_r : (at ? launch_time(at, [], default: nil) : nil)
          pairs = ranges.empty? ? equal_links(name, others) : range_links(name, ranges, time)
          pairs.each { |lead, k, _| check_link(lead, k) }
          command("link #{name.inspect}") {
            note_made_knobs([pairs[0][0].name]) if ranges.any? && @link_made.equal?(pairs[0][0])
            pairs.each { |lead, k, ends| land_link(lead, k, ends, time) }
          }
          leads = pairs.group_by(&:first)
          # (sections: by their number)
          return "#{pairs.length} parameters of #{others.map(&:inspect).join(', ')} follow #{name.inspect}" if leads.length > 1

          leads.map { |lead, list| "#{list.map { |_, k, ends| "#{k.name.inspect}#{" (#{link_range(k, ends)})" if ends}" }.join(', ')} #{list.length == 1 ? 'follows' : 'follow'} #{lead.name.inspect}" }.join('; ')
        ensure
          @link_made = nil
        end

        # The knob that knob +k+ is linked to and the Link, once what is
        # queued has landed; nil without one.
        def link_of(k)
          lead, map = k.follow_source
          map.is_a?(Link) && lead.is_a?(GraphNode::Knob) ? [lead, map] : nil
        end

        # What follows what (console `links`), once what is queued has landed:
        # { leader => what a `link` line has after it }.
        def links
          knobs.each_value.filter_map { |k| (l = link_of(k)) && [l[0].name, k, l[1].now] }.group_by(&:first).transform_values { |rows|
            rows.map { |_, k, ends| ends ? "#{k.name.to_s.inspect} => #{link_range(k, ends)}" : k.name.inspect }.join(', ')
          }
        end

        # The set's `link` lines, for the knobs +list+: a leader's equal ones
        # together, and its ranges together.
        def link_lines(list)
          list.filter_map { |k| (l = link_of(k)) && [l[0], k, l[1].now] }.group_by { |lead, _, ends| [lead.name, ends.nil?] }.map { |(name, equal), rows|
            "link #{name.inspect}, #{rows.map { |_, k, ends| equal ? k.name.inspect : "#{k.name.to_s.inspect} => #{link_range(k, ends)}" }.join(', ')}"
          }
        end

        private

        # Both ends as Ruby that reads back as exactly them (a set's line):
        # typed_text rounds to six digits.
        def link_range(k, ends)
          ends.map { |v| exact_text(k, v) }.join('..')
        end

        # Value +v+ of knob +k+ as Ruby that reads back as exactly it.
        def exact_text(k, v)
          if k.cell&.literal? && k.spec.param&.type == :duration
            return RubyValue.text(Sequence::Duration.new(Rational(v).rationalize(Rational(1, 1_000_000))))
          end
          t = k.typed_text(v)
          return t if k.spec.choices? || t.to_f == v || (t.end_with?('.db') && Param.implied_unit(k.spec, k.name) != 'dB')

          t.sub(/\A-?\d+(\.\d+)?(e[-+]?\d+)?/, v.to_f.inspect)
        end

        # [[leader, follower, nil], ...] of `link a, b, c`.
        def equal_links(name, others)
          lead = begin
            param_knob(name)
          rescue ArgumentError
            nil
          end
          return others.map { |o| [lead, param_knob(o), nil] } if lead

          section_links(name, others) || section_or_param!(name)
        end

        # The same for sections: each parameter that is in both.  Nil where
        # +name+ is no section.
        def section_links(name, others)
          mine = section_knobs(name)
          return nil if mine.empty?

          others.flat_map { |o|
            theirs = section_knobs(o)
            both = mine.keys & theirs.keys
            raise ArgumentError, "link #{name.inspect}, #{o.inspect}: they have no parameter in common" if both.empty?

            # (a number read as the sound is built can't follow: left alone)
            both.map { |rest| [mine[rest], theirs[rest], nil] }.uniq { |_, k, _| k.name }.reject { |_, k, _| read_as_built?(k) }
          }
        end

        # { path below +path+ => knob } of a track, section, or rack use: each
        # parameter there, with the knob that turns it, which may be the panel's
        # (the init voice's `filter/cutoff` is `pad/cutoff`).
        def section_knobs(path)
          full = Container.normal(path).to_s
          owner, rest = full.split('/', 2)
          here = rest && container?(owner.to_sym)&.current(rest) # (a section by its name before format 44)
          full = "#{owner}/#{here}" if here
          prefix = "#{full}/"
          found = knobs.filter_map { |n, k| [n.name.delete_prefix(prefix), k] if n.name.start_with?(prefix) }.to_h
          owner, rest = full.split('/', 2)
          return found if rest.nil?

          (sound_container(owner.to_sym)&.paths || []).each do |p|
            next unless p.name.start_with?("#{rest}/")
            k = begin
              param_knob(Name.join(owner, p))
            rescue ArgumentError
              nil # (written with a source: it has no number of its own)
            end
            found[p.name.delete_prefix("#{rest}/")] ||= k if k
          end
          found
        end

        # The knob +path+ names, or an error that says which sections its
        # track has.
        def section_or_param!(path)
          param_knob(path)
        rescue ArgumentError => e
          owner = path.to_s.split('/', 2).first
          c = sound_container(owner.to_sym) or raise e
          has = c.paths.filter_map { |p| p.name[%r{\A[^/]+(?=/)}] }.uniq
          raise ArgumentError, "#{e.message}#{"; #{owner.inspect} has the sections #{has.map { |x| Name.join(owner, x).inspect }.join(', ')}" unless has.empty?}"
        end

        # [[leader, follower, [low, high]], ...] of `link name, path => range`.
        def range_links(name, ranges, time)
          rows = ranges.map { |path, r|
            k = param_knob(path)
            raise ArgumentError, "link #{name.inspect}: #{path.inspect} takes a range (#{path.inspect} => #{k.typed_text(k.spec.range.begin)}..#{k.typed_text(k.spec.range.end)}), got #{r.inspect}" unless r.is_a?(Range) && r.begin && r.end

            ends = [r.begin, r.end].map { |v| knob_value(k, v) }
            raise ArgumentError, "link #{name.inspect}: #{r.inspect} isn't a range for #{path.inspect}" unless ends.all? { |v| v.is_a?(Numeric) && v.real? }
            raise_as_built(name, k) if read_as_built?(k) # (before a new knob is made for it)
            low, high = k.spec.range.minmax
            # (a number printed short may be a hair outside)
            ends = ends.map { |v| (v - v.clamp(low, high)).abs <= 1e-5 * v.abs ? v.clamp(low, high) : v }
            if ends.any? { |v| v < low || v > high }
              raise ArgumentError, "link #{name.inspect}: #{path.inspect} goes from #{k.typed_text(low)} to #{k.typed_text(high)} (got #{r.inspect})"
            end
            [k, ends]
          }
          lead = begin
            param_knob(name)
          rescue ArgumentError
            macro_knob(name, *rows[0], time)
          end
          rows.map { |k, ends| [lead, k, ends] }
        end

        # A new knob +name+ (0..1) at the place where +k+ is in +ends+.
        def macro_knob(name, k, ends, time)
          if !name.is_a?(Symbol) || name.name.match?(%r{[/>]}) || names.kind(name)
            kind = name.is_a?(Symbol) && names.kind(name)
            raise ArgumentError, "link #{name.inspect}: #{kind ? "#{name.inspect} is a #{kind}" : 'there is no such knob'}; a new knob takes a plain name of its own (link :bright, ...)"
          end
          # (a turn that waits for a later bar isn't where it is yet)
          later = waiting_turn(k)&.[](1)&.then { |t| t > (time || now) }
          @link_made = knob(name, Link.new(nil, k, ends).leader_at(later ? k.target || k.value : edit_value(k)), range: 0.0..1.0)
        end

        # Refuses a link that can't play: a loop, or a number read only as the
        # sound is built.
        def check_link(lead, k)
          x = lead
          seen = {}.compare_by_identity
          while x.is_a?(GraphNode::Knob) && !seen[x]
            seen[x] = true
            raise ArgumentError, "link #{lead.name.inspect}, #{k.name.inspect}: #{x.equal?(lead) ? 'it is the same knob' : "#{lead.name.inspect} follows it already"}" if x.equal?(k)
            x = x.follow_source&.first
            # (one of a sound that another waits to replace: what follows it goes
            # on by name to the new one's; a loop there stopped the player at the bar)
            x = knob_named(x.name) || x if x.is_a?(GraphNode::Knob)
          end
          if read_as_built?(k)
            raise_as_built(lead.name, k)
          end
        end

        def raise_as_built(name, k)
          raise ArgumentError, "link #{name.inspect}, #{k.name.inspect}: #{k.name.inspect} is read as its sound is built, so it can't follow; turn it"
        end

        def read_as_built?(k) = !!@arrangement&.build_knob?(k.name) && !@arrangement.build_knob_tracks(k.name).empty?

        def land_link(lead, k, ends, time)
          map = Link.new(lead, k, ends)
          hold_send(k, time)
          knob_change(k, time, { link: lead.name, across: ends && link_range(k, ends) }.compact) { |kn, frame, t|
            kn.follow(lead, frame: frame, map: map, time: t, transport: @transport)
          }
        end
      end
    end
  end
end

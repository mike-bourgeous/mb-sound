module MB
  module Sound
    module Sequence
      # Drum notes written back as grids (drum-grid-1; the maintainer: "I
      # want to be able to play a sequence designed on [his workstation] and edit
      # it as a grid, with marks for early/late, detected global swing,
      # etc."): Clip#to_grid and Kit#to_grid read a clip's drum notes (a
      # capture, a take, a MIDI file's kit) into one MB::Sound#grid per
      # bar, rows named by a drum map (Sequence::DrumMap), as Ruby to paste
      # and edit:
      #
      #     seq(
      #       grid(16,
      #         kick:       '9.....7...9.....',
      #         snare:      '....9.......9..5',
      #         closed_hat: '7.5.7.5.7.5<7.5.',
      #         61 =>       '...............4',  # note 61: not on the :gm map
      #       ),
      #       grid(16, ...),
      #     ).swing(0.56).loop
      #
      # - Velocities are digits (Grid::DIGIT_OF; x is the default 0.75, X
      #   an accent).
      # - Swing: the offbeats' median place (Feel.detect_swing) prints as
      #   a trailing `.swing(amount)` (+swing: :auto+; a number to say it,
      #   nil for none), and the notes are read against the grid with it
      #   taken out (Feel.unswing).
      # - What is left off a step after that prints as nudge marks, `<`
      #   early and `>` late, Grid::NUDGE of a step each (up to
      #   Grid::MAX_NUDGE; +nudges: false+ for none).
      # - Notes between steps: when many need two or more marks, a comment
      #   says which finer step (twice as fine, or triplets) holds more of
      #   them (#suggestion).
      # - Rows are named by the map in its order, notes it doesn't name by
      #   their number with a comment; a map's labels print as comments.
      #   Two hits of one drum on one step keep the louder (a comment
      #   counts them).
      #
      # #kit is the Kit the text builds (made with the same calls, so it
      # prints as that code too), and grids round-trip: the notes of
      # `clip.to_grid.kit` are the clip's drum notes on their steps, swung
      # and nudged within an eighth of a step.
      class DrumGrid
        # Hits needing this much of a step or more to reach a step count as
        # between steps (two or more nudge marks).
        BETWEEN = 3/16r

        # The share of hits between steps that suggests a finer step.
        BETWEEN_SHARE = 0.2

        # The Ruby text (comments included).
        attr_reader :text

        # The Kit the text builds.
        attr_reader :kit

        # Steps per whole note (16 for sixteenths).
        attr_reader :division

        # The swing printed (a Float), or nil.
        attr_reader :swing

        # The drum map naming the rows.
        attr_reader :map

        # The bars: one Hash of row name => grid String each.
        attr_reader :bars

        # A finer division that would put more hits on steps, or nil.
        attr_reader :suggestion

        # How many hits were between steps (see BETWEEN), and how many hits
        # there were.
        attr_reader :between, :hits

        # How many hits landed on a step another hit of the same drum had.
        attr_reader :merged

        # Reads +events+ (Sequence::Events) over +length+ whole notes (a
        # loop if +loop+) into grids of +division+ steps per whole note on
        # drum map +map+ (anything DrumMap.of takes), bars of +bar+ whole
        # notes (the transport's bar by default).  See DrumGrid.
        def initialize(events, length:, loop:, division: 16, map: :gm, swing: :auto, nudges: true, bar: nil)
          raise ArgumentError, "to_grid takes steps per whole note, a positive Integer like 16 or 32 (got #{division.inspect})" unless division.is_a?(Integer) && division > 0
          @division = division
          @map = DrumMap.of(map)
          step = 1r / division
          bar = Duration.whole_notes(bar || Sequence.current_transport.bar_length).to_r
          per_bar = bar * division
          raise ArgumentError, "A bar of #{RubyValue.to_ruby(bar)} whole notes isn't a whole number of 1/#{division} steps; try another step" unless per_bar.denominator == 1 && per_bar > 0
          @per_bar = per_bar.to_i
          @loop = loop

          skipped = 0
          notes = events.select { |e|
            ok = e.value.is_a?(Integer)
            skipped += 1 unless ok
            ok
          }
          starts = notes.map(&:start)
          @swing = case swing
                   when :auto then Feel.detect_swing(starts, step)
                   when nil, false then nil
                   when Numeric then Feel.check_swing(swing) && swing.to_f
                   else raise ArgumentError, "to_grid's swing: is :auto, a swing amount (0.5 straight), or nil (got #{swing.inspect})"
                   end
          amount = @swing && Feel.check_swing(@swing)

          placed = notes.map { |e|
            u = amount ? Feel.unswing(e.start.to_r, amount, step) : e.start.to_r
            k = (u / step).round
            dev = u / step - k
            [e, k, dev]
          }
          # Steps: the clip's length (a shorter last bar when it isn't
          # whole bars, so a loop keeps its length); a one-shot's hit
          # played late past its end adds a bar
          total = MB::M.max((Rational(length) * division).ceil, 1)
          last = placed.map { |_, k, _| k }.max
          total = ((last / @per_bar) + 1) * @per_bar if !loop && last && last >= total
          @bar_steps = Array.new((total + @per_bar - 1) / @per_bar) { |b| MB::M.min(@per_bar, total - b * @per_bar) }.freeze
          bars = @bar_steps.length

          @hits = placed.length
          @between = placed.count { |_, _, dev| dev.abs >= BETWEEN }
          @merged = 0
          cells = {} # row name => { step index => [char, nudge, velocity] }
          placed.each do |e, k, dev|
            k = loop ? k % total : MB::M.clamp(k, 0, total - 1)
            n = nudges ? (dev / Grid::NUDGE).round.clamp(-Grid::MAX_NUDGE, Grid::MAX_NUDGE) : 0
            name = @map.name_of(e.value) || e.value
            row = (cells[name] ||= {})
            if (old = row[k])
              @merged += 1
              next if old[2] >= e.velocity
            end
            row[k] = [Grid.hit_char(e), n, e.velocity]
          end

          @cells = cells
          @widths = {}
          order = @map.names
          names = cells.keys.sort_by { |n| n.is_a?(Symbol) ? [0, order.index(n) || order.length, n.to_s] : [1, n, ''] }
          @bars = Array.new(bars) { |b| names.to_h { |name| [name, bar_text(cells[name], b)] } }.freeze
          @suggestion = suggest(notes, step)
          @kit = build_kit
          @text = format_text(skipped).freeze
          freeze
        end

        def to_s = @text

        # The Ruby text (the same as #text: its comments are Ruby comments).
        def to_ruby = @text

        def inspect
          "#<#{self.class.name} #{@bars.length} #{@bars.length == 1 ? 'bar' : 'bars'} of 1/#{@division} steps, " \
            "#{@bars.first&.length || 0} rows#{", swing #{@swing}" if @swing}, map #{@map.name.inspect}>"
        end

        # Pry prints the text itself.
        def pretty_print(q)
          q.text(@text)
        end

        private

        # Bar +b+ of a row's cells as a grid String, columns padded with
        # spaces (ignored by the grid) so nudge marks keep the columns of
        # every row lined up.
        def bar_text(row, b)
          widths = column_widths(b)
          (0...@bar_steps[b]).map { |j|
            c = row && row[b * @per_bar + j]
            w = widths[j]
            if c
              char, n, = c
              marks = n < 0 ? '<' * -n : '>' * n
              ' ' * (w - marks.length) + marks + char
            else
              ' ' * w + '.'
            end
          }.join
        end

        # The most nudge marks at each step of bar +b+ (over every row).
        def column_widths(b)
          @widths[b] ||= Array.new(@bar_steps[b], 0).tap { |w|
            @cells.each_value { |row|
              (0...@bar_steps[b]).each { |j|
                c = row[b * @per_bar + j]
                w[j] = MB::M.max(w[j], c[1].abs) if c
              }
            }
          }
        end

        # A finer division holding more hits on its steps, when many hits
        # are between this grid's steps, or nil.
        def suggest(notes, step)
          return nil if @hits == 0 || @between < 2 || @between < @hits * BETWEEN_SHARE

          on = ->(div) { notes.count { |e| d = e.start.to_r * div; (d - d.round).abs < Grid::NUDGE / 2 } }
          here = @hits - @between
          best = [@division * 2, @division * 3 / 2r, @division * 3].select { |d| d.denominator == 1 }.map(&:to_i).max_by { |d| [on.(d), -d] }
          best && on.(best) > here ? best : nil
        end

        # The Kit the text makes, through the same calls (recorded, so it
        # prints as that code).
        def build_kit
          map = @map.gm? ? {} : { map: @map }
          kits = @bars.each_with_index.map { |rows, b| MB::Sound.grid(@division, **map, **(rows.empty? ? { kick: '.' * @bar_steps[b] } : rows)) }
          kit = kits.length == 1 ? kits[0] : MB::Sound.seq(*kits)
          kit = kit.swing(@swing, *(@division == Feel::GRID ? [] : [@division])) if @swing
          @loop ? kit.loop : kit
        end

        # The Ruby text: comments, then one grid per bar.
        def format_text(skipped)
          head = []
          if @suggestion
            head << "# #{@between} of #{@hits} hits fall between 1/#{@division} steps; to_grid(#{@suggestion}) puts more of them on steps"
          end
          head << "# #{@merged} #{@merged == 1 ? 'hit' : 'hits'} on a step another hit of the same drum had (the louder kept)" if @merged > 0
          head << "# #{skipped} #{skipped == 1 ? 'note' : 'notes'} without a note number left out" if skipped > 0
          return (head + ['# (no drum notes)', "grid(#{@division}, #{@map.gm? ? '' : "map: #{@map.to_ruby}, "}kick: '#{'.' * @bar_steps[0]}')#{'.loop' if @loop}"]).join("\n") if @bars.first.empty?

          keys = @bars.first.keys.to_h { |n| [n, n.is_a?(Symbol) ? "#{n}:" : "#{n} =>"] }
          kw = keys.values.map(&:length).max
          one = @bars.length == 1
          ind = one ? '  ' : '    '
          grids = @bars.each_with_index.map { |rows, b|
            lines = ["#{one ? '' : '  '}grid(#{@division},#{@map.gm? ? '' : " map: #{@map.to_ruby},"}"]
            rows.each do |name, str|
              comment = b == 0 ? row_comment(name) : nil
              lines << "#{ind}#{keys[name].ljust(kw)} '#{str}',#{"  # #{comment}" if comment}"
            end
            lines << "#{one ? '' : '  '})"
            lines.join("\n")
          }
          body = one ? grids[0] : "seq(\n#{grids.map { |g| "#{g}," }.join("\n")}\n)"
          body += ".swing(#{@swing}#{", #{@division}" unless @division == Feel::GRID})" if @swing
          body += '.loop' if @loop
          (head + [body]).join("\n")
        end

        # The comment for row +name+: a map label, or why a note has no
        # name.
        def row_comment(name)
          return "note #{name}: not on the #{@map.name.inspect} map" if name.is_a?(Integer)
          @map.label(@map.note(name))
        end
      end

      class Clip
        # This clip's drum notes as grids to paste and edit: one
        # MB::Sound#grid per bar of +steps+ steps per whole note (16 for
        # sixteenths, 32, 24 for sixteenth triplets), rows named by drum map
        # +map:+ (:gm, a map file's name, or a DrumMap), velocities as
        # digits, a detected swing as a trailing `.swing(...)` (+swing:+
        # :auto, a number, or nil), and what is left off a step as nudge
        # marks (`<` early, `>` late; +nudges: false+ for none).  Loops read
        # their first cycle.  Returns a Sequence::DrumGrid (Pry prints the
        # Ruby; #kit is the Kit it builds).
        #
        #     captures[:drums_1].to_grid
        #     captures[:drums_1].to_grid(16, map: :studio)
        #     midi_kit('beat.mid').to_grid(32)
        def to_grid(steps = 16, map: :gm, swing: :auto, nudges: true)
          events = looping? ? events_for(0) : @events
          DrumGrid.new(events, length: @length, loop: looping?, division: steps, map: map, swing: swing, nudges: nudges)
        end
      end

      class Kit
        # The kit's drum notes as grids to paste and edit, rows named by
        # the drum map's names for the notes they play (see Clip#to_grid).
        # Looping rows are read over the length they line up in.
        #
        #     midi_kit('beat.mid').to_grid
        #     beat.to_grid(16, map: :studio)
        def to_grid(steps = 16, map: :gm, swing: :auto, nudges: true)
          clips = @rows.values
          raise ArgumentError, 'This kit has no rows' if clips.empty?
          clip = clips.all?(&:looping?) ? to_clip : clips.reduce(:&)
          clip.to_grid(steps, map: map, swing: swing, nudges: nudges)
        end
      end
    end
  end
end

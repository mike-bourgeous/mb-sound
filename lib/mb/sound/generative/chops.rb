module MB
  module Sound
    module Generative
      # Break-chop phrases (MB::Sound#chops): a generator that re-sequences
      # a drummer, a bar at a time, the way a jungle producer chops a
      # sampled break.  The source is a drum pattern (a grid, a drum clip,
      # a `beats` clip's first cycle) or the slices of a break
      # (Sample::Slices); each bar is a list of chop steps in the
      # Sample::Slices#chop syntax (step numbers, [step, semitones], [step,
      # 0, rev: true], T, R), played through Sequence::Chop for drummers
      # and Slices#chop_events for slices, so a chop sounds the same
      # whether it was written or generated.
      #
      # A phrase is +phrase+ bars (8 by default).  Bars walk the source's
      # bars in turn (a two-bar record plays a, b, a, b, ...), each a
      # "plain" chop of its source bar drawn once per seed (ties after the
      # big hits, a ghost moved here and there; it comes back every time
      # that source bar does), with edits placed by the energy (EDITS:
      # a reversed snare sucked back in, a snare a sixteenth early, a double
      # kick, a stutter, snares climbing in pitch, ghosts moved around) and
      # a fill on the phrase's last bar (FILLS: a pitched snare roll, or at
      # higher energy the rising roll).  Pitched steps climb by degrees of
      # the session key's scale (following key changes) or of +scale+.
      #
      # Everything is counter-based (Dice): a bar is a pure function of the
      # seed, the bar number, the energy, and the scale, so any bar comes
      # out the same computed cold or in order.  Raising the energy only
      # adds edits (draws are fixed per phrase and bar).
      class Chops
        # Edits a bar may get (name => weight).
        EDITS = { reverse: 1.0, displace: 1.0, double_kick: 1.0, stutter: 1.0, climb: 0.7, ghosts: 1.0 }.freeze

        # Fills for the last bar of a phrase.
        FILLS = %i[roll rise].freeze

        # A roll's scale degrees (the last four steps; in a major key 0, 2,
        # 4, and 7 semitones), a climb's (four snares from the middle of the
        # bar: 2, 4, 5, 7), and the rising roll's (the last eight steps:
        # four semitones, then degrees, 0 1 2 3 5 7 9 12 in major); [:st, n]
        # is n semitones whatever the scale.
        ROLL = [0, 1, 2, 4].freeze
        CLIMB = [1, 2, 3, 4].freeze
        RISE = [[:st, 0], [:st, 1], [:st, 2], [:st, 3], 3, 4, 5, 7].freeze

        # The chance of a tie after a kick or snare, and of a plain bar's
        # weak step taking a ghost from elsewhere.
        TIE = 0.6
        GHOST = 0.12

        # The chance a bar gets one edit, and a second, at energy 0.5
        # (Beats.energize moves them: none at 0, more toward 1); the
        # chance of the rising roll at 0.5.
        ONE_EDIT = 0.4
        TWO_EDITS = 0.15
        RISE_CHANCE = 0.3

        attr_reader :steps, :step, :length, :phrase, :total, :seed

        # +source+ is a Sample::Slices, a Sequence::Kit (a grid), or a Clip;
        # the options as MB::Sound#chops.
        def initialize(source, steps:, step:, phrase:, energy:, fill:, edits:, reverse:, pitch:, roles:, seed:)
          @source = source
          @steps = steps
          @step = step
          @length = step * steps
          @phrase = phrase
          @energy = energy
          @fill = fill
          @edits = edits
          @reverse = reverse
          @pitch = pitch
          @seed = seed
          @slices = source.is_a?(Sample::Slices) ? source : nil
          @table = nil
          if @slices
            @total = @slices.length
          else
            events, len = Chops.drummer_events(source)
            @table = Sequence::Chop.by_step(events, len, step)
            @total = @table.length
          end
          raise ArgumentError, "chops' source is #{@total} steps long, not whole bars of #{steps} steps" unless @total % steps == 0
          @bars = @total / steps
          role_list = Chops.roles_of(roles || (@table ? @table : nil), @total, step, steps, @slices)
          @kick = Array.new(@total, false)
          @snare = Array.new(@total, false)
          @ghost = Array.new(@total, false)
          role_list[:kick].each { |k| @kick[k] = true }
          role_list[:snare].each { |k| @snare[k] = true }
          role_list[:ghost].each { |k| @ghost[k] = true unless @snare[k] || @kick[k] }
          @ghosts = (0...@total).select { |k| @ghost[k] }.freeze
          @snares = (0...@total).select { |k| @snare[k] }.freeze
          @kicks = (0...@total).select { |k| @kick[k] }.freeze
          @plain = {}
          @mutex = Mutex.new
        end

        # The roles of the source steps: { kick: [...], snare: [...],
        # ghost: [...] } (step numbers).
        def roles
          { kick: @kicks, snare: @snares, ghost: @ghosts }
        end

        # The notes the chops may play: a drummer's (and the toms of
        # +pitch: :toms+), or every key of the slices' keymap from C2.
        def values
          if @slices
            n = @slices.chop_list.length * 2
            (36...[36 + n, 128].min).to_a
          else
            Sequence::Chop.values_of(@table.flat_map { |l| l.map { |_, e| e.value } }.uniq, @pitch)
          end
        end

        # The chop steps of bar +cycle+ at +energy+ (0..1), pitched in
        # +scale+: an Array in the Slices#chop syntax, which prints as Ruby
        # to paste into a `chop(...)`.
        def bar(cycle, energy: @energy, scale: MB::Sound.scale)
          e = energy_of(energy, cycle)
          p = cycle % @phrase
          pass = cycle.div(@phrase)
          b = p % @bars
          base = b * @steps
          list = plain(b).dup
          if @fill && p == @phrase - 1
            fill_bar(list, base, fill_kind(e, pass), scale)
          else
            edit_bar(list, base, Dice.new(@seed, :edit, pass, p), e, scale)
          end
          list
        end

        # The events of bar +cycle+ (Generator rows as Sequence::Events);
        # +energy+ and +key+ (the scale, resolved for the bar) come decided
        # when they are steered.
        def events(cycle, _dice = nil, energy: @energy, key: nil)
          list = bar(cycle, energy: energy, scale: key || MB::Sound.scale)
          if @slices
            @slices.chop_events(list, per: @step)
          else
            Sequence::Chop.events(@table, list, per: @step, reverse: @reverse, pitch: @pitch)
          end
        end

        # The edit weights for MB::Sound#chops' +edits+: :all (EDITS), an
        # Array of edit names, a Hash of weights, or [] / false for none.
        def self.edits_of(edits)
          case edits
          when :all, true then EDITS
          when false, nil then {}
          when Symbol then edits_of([edits])
          when Array
            edits.each { |k| check_edit(k) }
            EDITS.slice(*edits)
          when Hash
            edits.each do |k, w|
              check_edit(k)
              raise ArgumentError, "chops' edit weight for #{k.inspect} is a number from 0 up (got #{w.inspect})" unless w.is_a?(Numeric) && w >= 0
            end
            edits.select { |_, w| w > 0 }.transform_values(&:to_f)
          else
            raise ArgumentError, "chops' edits: is :all, an Array of #{EDITS.keys.map(&:inspect).join(', ')}, or a Hash of weights (got #{edits.inspect})"
          end.freeze
        end

        def self.check_edit(k)
          return if EDITS.key?(k)
          hint = k.is_a?(Symbol) ? DidYouMean::SpellChecker.new(dictionary: EDITS.keys).correct(k).first : nil
          raise ArgumentError, "No chop edit #{k.inspect}#{hint ? " (did you mean #{hint.inspect}?)" : ''}; edits are #{EDITS.keys.map(&:inspect).join(', ')}"
        end

        # The source events of a drummer and its length: a grid's rows
        # stacked, a clip's first cycle.
        def self.drummer_events(source)
          case source
          when Sequence::Kit
            len = source.rows.values.map(&:length).max
            raise ArgumentError, "chops' grid has no rows" if len.nil?
            [source.rows.values.flat_map(&:events), len]
          when Sequence::Clip
            [source.events, source.length]
          else
            raise ArgumentError, "chops chops a drummer (a grid or drum clip) or the slices of a break (got #{source.inspect})"
          end
        end

        # Step roles from +given+ (a Hash { kick:, snare:, ghost: } of step
        # numbers, a drummer's step table, or a drummer grid or clip played
        # into the slices), else the shipped break's own drummer, else a
        # backbeat guess (kick on each bar's first step, snares on its
        # second and fourth beats).
        def self.roles_of(given, total, step, steps, slices)
          case given
          when Hash
            unknown = given.keys - %i[kick snare ghost]
            raise ArgumentError, "chops' roles: are kick:, snare:, and ghost: (got #{unknown.map(&:inspect).join(', ')})" unless unknown.empty?
            out = %i[kick snare ghost].to_h { |r|
              list = Array(given[r])
              raise ArgumentError, "chops' roles: #{r}: is an Array of step numbers from 0 to #{total - 1} (got #{given[r].inspect})" unless list.all? { |k| k.is_a?(Integer) && k.between?(0, total - 1) }
              [r, list]
            }
            return out
          when Array
            return roles_of_table(given)
          when Sequence::Kit, Sequence::Clip
            events, len = drummer_events(given)
            table = Sequence::Chop.by_step(events, len, step)
            raise ArgumentError, "chops' roles: drummer is #{table.length} steps long, but the source has #{total}" unless table.length == total
            return roles_of_table(table)
          when nil
            if slices && step == 1/16r && (rows = SamplerMethods.break_drummer(slices))
              events = rows.flat_map { |name, pattern| Sequence::Grid.parse(16, pattern, value: Sequence::Grid.row_value(name)).events }
              t = Sequence::Chop.by_step(events, Rational(rows.values.first.delete('|').length, 16), 1/16r)
              return roles_of_table(t) if t.length == total
            end
          else
            raise ArgumentError, "chops' roles: is a Hash like { kick: [0, 16], snare: [4, 12] }, or the drummer grid the break was played from (got #{given.inspect})"
          end
          bars = total / steps
          {
            kick: Array.new(bars) { |b| b * steps },
            snare: Array.new(bars) { |b| [b * steps + steps / 4, b * steps + steps * 3 / 4] }.flatten.uniq,
            ghost: [],
          }
        end

        # Roles from a drummer's step table (Sequence::Chop.by_step): kicks
        # (GM 35 and 36), snares (side stick, snare, clap, electric snare)
        # at grid digit 5's velocity and up (Grid::DIGIT_VELOCITY), and
        # quieter snares (digits 1-4) as ghosts.
        # Snares under this velocity are ghosts: halfway between grid digits
        # 4 and 5 (Sequence::Grid::DIGIT_VELOCITY).
        GHOST_BELOW = Sequence::Grid::DIGIT_VELOCITY.(4.5)

        def self.roles_of_table(table)
          kick = []
          snare = []
          ghost = []
          table.each_with_index do |list, k|
            notes = list.map(&:last)
            kick << k if notes.any? { |e| Sequence::Chop::KICKS.include?(e.value) }
            sn = notes.select { |e| Sequence::Chop::SNARES.include?(e.value) }
            if sn.any? { |e| e.velocity >= GHOST_BELOW }
              snare << k
            elsif sn.any?
              ghost << k
            end
          end
          { kick: kick, snare: snare, ghost: ghost }
        end

        private

        def energy_of(energy, cycle)
          (energy.respond_to?(:call) ? energy.call(cycle) : energy).to_f.clamp(0.0, 1.0)
        end

        def strong?(k)
          @kick[k] || @snare[k]
        end

        # The plain chop of source bar +b+ (drawn once per seed and bar).
        def plain(b)
          @mutex.synchronize { @plain[b] } || begin
            base = b * @steps
            d = Dice.new(@seed, :plain, b)
            list = Array.new(@steps) { |i| base + i }
            (1...@steps).each do |i|
              k = base + i
              if list[i - 1].is_a?(Integer) && strong?(list[i - 1]) && !strong?(k) && !@ghost[k] && d.rand(:tie, i) < TIE
                list[i] = MB::Sound::Tie
              elsif !@ghosts.empty? && !strong?(k) && !@ghost[k] && d.rand(:ghost, i) < GHOST
                list[i] = d.pick(@ghosts, :which, i)
              end
            end
            list.freeze
            @mutex.synchronize { @plain[b] ||= list }
          end
        end

        # Semitones of scale degree +d+ ([:st, n] is n semitones).
        def semis(scale, d)
          return d[1] if d.is_a?(Array)
          x = scale.interval(d).semitones.to_f
          x == x.round ? x.round : x
        end

        def pitched(k, n)
          n == 0 ? k : [k, n]
        end

        # The snare a roll or climb hits: the last strong snare in source
        # bar +base+, else the source's last, else its last kick, or nil.
        def roll_snare(base)
          (base...(base + @steps)).reverse_each { |k| return k if @snare[k] }
          @snares.last || @kicks.last
        end

        def fill_kind(e, pass)
          return @fill if @fill.is_a?(Symbol)
          Dice.new(@seed, :fill, pass).rand < Beats.energize(RISE_CHANCE, e) ? :rise : :roll
        end

        def fill_bar(list, base, kind, scale)
          snare = roll_snare(base) or return
          degrees = kind == :rise ? RISE : ROLL
          n = [degrees.length, @steps / 2].min
          degrees.last(n).each_with_index { |d, j| list[@steps - n + j] = pitched(snare, semis(scale, d)) }
        end

        # Applies up to two edits (by the energy) to +list+, trying kinds in
        # an order drawn by weight until one fits the bar.
        def edit_bar(list, base, d, e, scale)
          count = 0
          count += 1 if d.rand(:one) < Beats.energize(ONE_EDIT, e)
          count += 1 if count == 1 && d.rand(:two) < Beats.energize(TWO_EDITS, e)
          return if count == 0

          kinds = @edits.keys.sort_by.with_index { |k, i| -(d.rand(:order, i)**(1.0 / @edits[k])) }
          kinds.each do |kind|
            break if count == 0
            count -= 1 if edit(kind, list, base, d[kind], scale)
          end
        end

        # Applies edit +kind+ to +list+ (source bar at +base+), true if it
        # fit.
        def edit(kind, list, base, d, scale)
          s = @steps
          pos = ->(i) { base + i }
          case kind
          when :reverse
            # (a reversed snare two steps before a snare or the next bar)
            spots = (0...s).select { |t| @snare[pos.(t)] && t >= 2 } + [s]
            spots.select! { |t| !strong?(pos.(t - 2)) }
            return false if spots.empty? || (sn = roll_snare(base)).nil? || !@snare[sn]
            t = d.pick(spots, :where)
            src = t < s ? pos.(t) : sn
            list[t - 2] = [src, 0, { rev: true }]
          when :displace
            spots = (1...(s - 1)).select { |t| @snare[pos.(t)] && !@kick[pos.(t - 1)] }
            return false if spots.empty?
            t = d.pick(spots, :where)
            list[t - 1] = pos.(t)
            list[t] = MB::Sound::Tie
            list[t + 1] = d.pick(@ghosts, :ghost) unless @ghosts.empty? || strong?(pos.(t + 1))
          when :double_kick
            spots = (0...(s - 1)).select { |t| @kick[pos.(t)] && !@snare[pos.(t + 1)] }
            return false if spots.empty?
            t = d.pick(spots, :where)
            list[t + 1] = pos.(t)
          when :stutter
            spots = ((s / 2)...(s - 1)).select { |t| strong?(pos.(t)) && list[t].is_a?(Integer) && !strong?(pos.(t + 1)) }
            return false if spots.empty?
            t = d.pick(spots, :where)
            list[t + 1] = list[t]
            # (a snare's stutter may echo a third up)
            list[t + 2] = pitched(list[t], semis(scale, 2)) if t + 2 < s && @snare[pos.(t)] && !strong?(pos.(t + 2)) && d.rand(:echo) < 0.5
          when :climb
            sn = roll_snare(base)
            return false if sn.nil? || !@snare[sn] || s < 8
            at = [s * 5 / 8, s * 3 / 4, s * 7 / 8, s - 1]
            at.each_with_index { |i, j| list[i] = pitched(sn, semis(scale, CLIMB[j])) }
            list[s * 5 / 8 + 1] = MB::Sound::Tie if s * 5 / 8 + 1 < s * 3 / 4
          when :ghosts
            spots = (1...s).select { |t| !strong?(pos.(t)) && list[t].is_a?(Integer) && !@ghost[list[t]] }
            return false if @ghosts.empty? || spots.empty?
            d.shuffle(spots).first(2).each_with_index { |t, j| list[t] = d.pick(@ghosts, :which, j) }
          else
            raise ArgumentError, "Unknown chop edit #{kind.inspect}"
          end
          true
        end
      end
    end
  end
end

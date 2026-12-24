module MB
  module Sound
    class Session
      class Container
        # The words a player would use, in place of the ones that came from a
        # class or from plumbing (format 44; the maintainer, 2026-12-23: K104,
        # "rename now"): a filter on a stereo sound was :"pad/sample_wrapper/cutoff",
        # since its call is recorded on the bundle and Container.route_word
        # looks at the node; it is :"pad/filter/cutoff".
        #
        # Routes and Container.source_word go on naming everything as they did
        # (format 38's names), and #rename puts the new word in where one of
        # OLD stands.  Every other name stays exactly as it was: a new word
        # takes the first number that none of them has (a mono filter beside
        # it keeps :"filter", the stereo one is :"filter[1]").  So an old name
        # never means another number, whatever wrote it: a set, a take, a
        # `with`, or a hand, and Container#current finds what it names.
        class PlayerWords
          # The words that go.
          OLD = %w[sample_wrapper shaper keyed_tone sampler_voice node_sequence variable with_phase []].freeze

          # A name with one of them in it.
          ANY = %r{(?:\A|/)(?:#{OLD.map { |w| Regexp.escape(w) }.join('|')})(?:\[\d+\])?(?:[/.]|\z)}

          # The filters SampleWrapper wraps that go by a word of their own.
          FILTERS = { 'Delay' => 'delay', 'Smooth' => 'smooth' }.freeze

          # The words of classes the library makes with no call recorded (a
          # kit's voices).
          CLASSES = { 'keyed_tone' => 'tone', 'sampler_voice' => 'sampler', 'node_sequence' => 'sequence', 'variable' => 'feedback' }.freeze

          EMPTY_TOPS = {}.freeze
          private_constant :EMPTY_TOPS

          # The word of node +n+ in place of +word+.
          def self.of(n, word)
            return word unless OLD.include?(word)

            called = call_word(n)
            return called if called

            case word
            when 'sample_wrapper' then FILTERS.fetch(n.base_filter.class.name.to_s.split('::').last, 'filter')
            when 'shaper' then n.mode.to_s # (:softclip, :clip, :quantize)
            when 'with_phase', '[]' then (w = Container.word_of(n)) == word ? w : of(n, w)
            else CLASSES.fetch(word)
            end
          end

          # The DSL word that made +n+, or its bundle, where a player wrote
          # one; else nil.
          def self.call_word(n)
            call = Arrangement::LiteralBinding.own_call_of(n)
            call = Arrangement::LiteralBinding.bundle_call_of(n) if call.nil? || call.name == :[]
            # (`x.saw.with_phase(0.1)`: the saw)
            call = Arrangement::LiteralBinding.own_call_of(call.receiver) while call&.name == :with_phase
            w = call&.name.to_s
            w if w.match?(/\A[a-z]\w*\z/) && !OLD.include?(w)
          end

          # The new names of one build's nodes.  +lists+ are its keys
          # ([[[node, key], ...], ...]), and +places+ those of every node that
          # takes a word, keyed or not ([{ node => key }, ...]; Routes#places).
          def initialize(lists, places)
            nodes = {}
            lists.each { |l| l.each { |n, k| nodes[k] ||= n } }
            places.each { |h| h.each { |n, k| nodes[k] ||= n } }
            @new = {}
            @olds = {}
            return unless nodes.each_key.any? { |k| k.match?(ANY) }

            taken = Set.new
            # (from the top, and at each place the names that stay first)
            # (and the new ones in the order of their old numbers)
            sorted = nodes.map { |k, n| [k, word_for(k, n)] }.each_with_index.sort_by { |(k, w), i| [k.count('/'), w ? 1 : 0, w ? k[/\[(\d+)\]\z/, 1].to_i : 0, i] }.map(&:first)
            sorted.each do |k, w|
              head, _, leaf = k.rpartition('/')
              at = head.empty? ? '' : "#{name(head)}/"
              leaf = PlayerWords.free(w) { |x| taken.include?(at + x) }.tap { |x| @olds[at + x] = leaf } if w
              taken << (@new[k] = at + leaf)
            end
          end

          # { new name => the old word in its last place } of what was renamed.
          attr_reader :olds

          # The first of `word`, `word[1]`, ... that the block doesn't refuse.
          def self.free(word)
            i = 0
            i += 1 while yield(i.zero? ? word : "#{word}[#{i}]")
            i.zero? ? word : "#{word}[#{i}]"
          end

          # Key +key+ as it is called now.
          def name(key)
            return key if @olds.empty? && @new.empty?
            return @new[key] if @new.key?(key)

            head, _, leaf = key.rpartition('/')
            head.empty? ? key : "#{name(head)}/#{leaf}"
          end

          private

          # The word node +n+ takes in place of the one its key +key+ ends in,
          # or nil where that stays.
          def word_for(key, n)
            word = key[%r{[^/]+\z}].sub(/(?<=.)\[\d+\]\z/, '')
            return nil if !OLD.include?(word) || Container.anchor_name(n, EMPTY_TOPS) == word # (a name the code gave)

            w = PlayerWords.of(n, word)
            w unless w == word
          end

          # The names of the wires into one number (`cutoff/lfo`,
          # `mix/filter.level`), in order.
          class Wires
            def initialize
              @counts = Hash.new(0)
              @taken = Set.new
            end

            # Says which sources come next, so that those whose word stays keep
            # its number.
            def expect(sources)
              counts = @counts.dup
              sources.each do |s|
                old = Container.source_word(s, old: true)
                i = counts[old]
                counts[old] += 1
                @taken << numbered(old, i) if Container.source_word(s) == old
              end
              self
            end

            # [name, old name] of the wire from +source+.
            def name(source)
              old = Container.source_word(source, old: true)
              i = @counts[old]
              @counts[old] += 1
              was = numbered(old, i)
              word = Container.source_word(source)
              return [was, was] if word == old

              now = PlayerWords.free(word) { |x| @taken.include?(x) }
              @taken << now
              [now, was]
            end

            private

            def numbered(word, i) = i.zero? ? word : "#{word}[#{i}]"
          end
        end

        # Has this container know the names of +words+ (a PlayerWords).
        def renamed!(words)
          return if words.olds.empty?

          @lock.synchronize { @olds = (@olds || {}).merge(words.olds) }
        end

        # Notes that the wire named +now+ into +path+ was +was+.
        def wire_renamed!(path, now, was)
          return if now == was

          @lock.synchronize { @olds = (@olds || {}).merge("#{Container.normal(path)}/#{now}." => was) }
        end

        # +path+ (relative, as it is named now) as sets before format 44 named
        # it; itself where that is the same.
        def old_path(path)
          olds = @lock.synchronize { @olds } or return path
          at = +''
          Name[path.to_sym].parts.map { |seg|
            word, dot, leaf = seg.partition('.')
            was = dot.empty? ? olds[at + seg] || olds["#{at}#{seg}."] : olds["#{at}#{word}."]
            at << seg << '/'
            was ? "#{was}#{dot}#{leaf}" : seg
          }.join('/')
        end

        # Relative path +rest+ of a set before format 44, a node, a number, or
        # a cable's, or the ending of one, as it is named now; nil where it has
        # none of the old words or names nothing here.
        def current(rest)
          rest = Container.normal(rest)
          return nil unless @lock.synchronize { @olds } && rest.match?(PlayerWords::ANY)

          want = rest.split('/')
          list = route_paths.map { |p| [p.split('/'), old_path(p).split('/')] }
          want.length.downto(1) do |n|
            now, = list.find { |_, was| was.first(n) == want.first(n) }
            return (now.first(n) + want.drop(n)).join('/') if now && was_word?(want.first(n))
          end
          ends = list.select { |_, was| was.length > want.length && was.last(want.length) == want }.map(&:first).uniq
          ends.length == 1 ? ends[0].join('/') : nil
        end

        private

        # True if the last of the old words in +segs+ or one before it is there
        # (a beginning without one says nothing: `filter` of
        # `filter/sample_wrapper/cutoff`).
        def was_word?(segs) = segs.join('/').match?(PlayerWords::ANY)

        # The knob of an old set's line for the number now at +path+, renamed
        # +kname+; or nil.
        #
        # Renaming a knob renames the amounts of the cables on it, so those of
        # a parameter renamed before are looked for with its new beginning too.
        def old_word_line(path, kname)
          was = old_path(path)
          return nil if was == path

          now = path.split('/')
          old = was.split('/')
          from = @lock.synchronize {
            name = (0...now.length).lazy.map { |i| Name.join(@name, (now.first(i) + old.drop(i)).join('/')).to_s }.find { |n| @saved.include?(n) } or return nil
            @saved = @saved.to_set { |n| n == name || n.start_with?("#{name}/") ? "#{kname}#{n[name.length..]}" : n }
            @saved_written&.transform_keys! { |n| n == name || n.start_with?("#{name}/") ? "#{kname}#{n[name.length..]}" : n }
            name
          }
          @session.knob_named(from.to_sym)&.tap { |k| @session.rename_knob(k, kname.to_sym, quiet: true) }
        end
      end
    end
  end
end

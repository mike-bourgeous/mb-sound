require_relative 'legato_step'

module MB
  module Sound
    module GraphIO
      # One change of what saved words mean: how a file of the format before it
      # is brought to the next (bin/convert_saved.rb, GraphIO::Converter).  A
      # branch that raises the format adds one to LIST:
      #
      #     Step.new(graph: 54, library: 12, reader: 'abc123def', about: 'cutoffs say hz',
      #              change: ->(text, _kind) { text.gsub(/lp4\((\d+)\)/, 'lp4(\1.hz)') })
      #
      # +graph+ and +library+ are the formats it starts from (nil for one that
      # stayed), +reader+ the last commit that reads those (the one the branch
      # started from: Converter plays the file there, and here once changed), and
      # +change+ gives the file's new text.  With a nil +change+ the format only
      # gained words: files before it load as they are.
      Step = Data.define(:graph, :library, :reader, :about, :change) do
        # The format of +kind+ (:library, or anything else for graph documents,
        # racks, and sets) this starts from, or nil.
        def from(kind) = kind == :library ? library : graph
      end

      class Step
        # The steps since formats FIRST, oldest first.
        LIST = [
          Step.new(graph: 53, library: 11, reader: '34b84576e', about: 'the words for how notes meet', change: LegatoStep.method(:call)),
        ].freeze

        # The formats that LAST_READER converts every older one to.
        FIRST = { graph: 53, library: 11 }.freeze

        class << self
          # The format written now.
          def current(kind) = kind == :library ? Library::FORMAT : FORMAT

          # The format of +kind+ that the steps start from.
          def first(kind) = FIRST[kind == :library ? :library : :graph]

          # The oldest format that loads: what the last step with a change
          # gives.
          def oldest(kind)
            step = of(kind).reverse.find(&:change) or return first(kind)
            kind == :library ? step.library + 1 : FORMATS.keys.select { |f| f > step.graph }.min
          end

          # The commit that still reads format +format+ of +kind+.
          def reader(kind, format)
            of(kind).find { |s| s.from(kind) == format }&.reader || LAST_READER
          end

          # +text+ of format +format+ brought to today's, its first line's
          # number too.
          def bring(text, kind, format)
            of(kind).each { |s| text = s.change.call(text, kind) if s.change && s.from(kind) >= format }
            text.sub(/^(\s*#{kind == :library ? 'library' : 'graph'}[\s(]\s*)\d+/) { "#{$1}#{current(kind)}" }
          end

          # What LIST lacks, in words: a format that rose without a step from
          # the one before, or a step from a format there never was.
          def problems
            written = { graph: FORMATS.keys.select { |f| f >= FIRST[:graph] }.sort, library: (FIRST[:library]..Library::FORMAT).to_a }
            written.flat_map { |kind, formats|
              froms = of(kind).map { |s| s.from(kind) }
              formats[0...-1].reject { |f| froms.include?(f) }.map { |f| "#{kind} format #{f} has no step to the next: add a GraphIO::Step (lib/mb/sound/graph_io/step.rb)" } +
                (froms - formats[0...-1]).map { |f| "a step starts from #{kind} format #{f}, and no format follows it" } +
                (froms == froms.sort.uniq ? [] : ["the steps from #{kind} formats #{froms.join(', ')} aren't in order"])
            }
          end

          private

          def of(kind) = LIST.select { |s| s.from(kind) }
        end
      end
    end
  end
end

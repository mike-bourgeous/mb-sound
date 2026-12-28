module MB
  module Sound
    class Session
      # The words that numbers inside a sound had before set format 44, for what
      # somebody types and for a take's lines (Container::PlayerWords): one of
      # them still finds its number.  A set of then isn't read
      # (GraphIO::Step.oldest).
      class Container
        # +path+ (relative, as it is named now) as it was called before
        # format 44; itself where that is the same.
        def old_path(path)
          olds = @lock.synchronize { @olds } or return path
          at = +''
          Name[path.to_sym].parts.map { |seg|
            word, leaf = Name.cable_leaf(seg)
            was = leaf.nil? ? olds[at + seg] || olds["#{at}#{seg}."] : olds["#{at}#{word}."]
            at << seg << '/'
            was ? [was, leaf].compact.join('.') : seg
          }.join('/')
        end

        # Relative path +rest+ in the words of before format 44, a node, a number, or
        # a cable's, or the ending of one, as it is named now; nil where it has
        # none of the old words or names nothing here.
        def current(rest)
          rest = Container.normal(rest)
          return nil unless @lock.synchronize { @olds } && rest.match?(PlayerWords::ANY)

          want = Name.segments(rest)
          list = route_paths.map { |p| [Name.segments(p), Name.segments(old_path(p))] }
          want.length.downto(1) do |n|
            now, = list.find { |_, was| was.first(n) == want.first(n) }
            return (now.first(n) + want.drop(n)).join('/') if now && was_word?(want.first(n))
          end
          ends = list.select { |_, was| was.length > want.length && was.last(want.length) == want }.map(&:first).uniq
          ends.length == 1 ? ends[0].join('/') : nil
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

        private

        # True if the last of the old words in +segs+ or one before it is there
        # (a beginning without one says nothing: `filter` of
        # `filter/sample_wrapper/cutoff`).
        def was_word?(segs) = segs.join('/').match?(PlayerWords::ANY)
      end
    end
  end
end

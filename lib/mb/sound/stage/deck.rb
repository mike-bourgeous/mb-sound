module MB
  module Sound
    module Stage
      # Slides: named blocks of console lines, each saying all that its slide
      # shows and plays (StageMethods#slides).  A Show puts them on the whole
      # terminal.
      class Deck
        # One slide: its +name+, its +block+, +keep+, true where the sound of
        # the slide before goes on, and +home+, the object whose methods the
        # deck was written among.
        Slide = Data.define(:name, :block, :keep, :home)

        attr_reader :name, :slides

        # The decks by name, for this process.
        def self.all = @all ||= {}

        # The deck called +name+, or nil; :sample is the one that comes with
        # the library.
        def self.[](name)
          require_relative 'sample_deck' if name == :sample && !all.key?(:sample)
          all[name]
        end

        def initialize(name, &block)
          raise ArgumentError, "a deck's name is a Symbol (got #{name.inspect})" unless name.is_a?(Symbol)

          @name = name
          @slides = Builder.new.read(block)
          raise ArgumentError, "slides #{name.inspect} has no slides (slide(:title) { big :title, 'Hello' })" if @slides.empty?
          Deck.all[name] = self
        end

        # The place of slide +name+ (or number from 1), from 0.
        def index(name)
          i = name.is_a?(Integer) ? name - 1 : @slides.index { |s| s.name == name }
          return i if i&.between?(0, @slides.length - 1)

          raise ArgumentError, "slides #{@name.inspect} has no slide #{name.inspect}#{GraphIO.suggest(name, @slides.map(&:name))}"
        end

        def inspect = "#<slides #{@name.inspect}: #{@slides.map { |s| s.name.inspect }.join(', ')}>"
        alias to_s inspect

        def pretty_print(q) = q.text(inspect)

        # What a deck's block is run on: `slide`, and nothing else.
        class Builder < BasicObject
          def read(block)
            @slides = []
            @home = block.binding.receiver
            instance_exec(&block)
            @slides.freeze
          end

          def slide(name = nil, keep: false, &block)
            ::Kernel.raise ::ArgumentError, 'slide takes a block of what it shows (slide(:title) { big :title, \'Hello\' })' unless block

            name ||= :"slide_#{@slides.length + 1}"
            ::Kernel.raise ::ArgumentError, "a slide's name is a Symbol (got #{name.inspect})" unless ::Symbol === name
            ::Kernel.raise ::ArgumentError, "two slides are called #{name.inspect}" if @slides.any? { |s| s.name == name }

            @slides << Slide.new(name: name, block: block, keep: keep, home: @home)
            nil
          end

          def method_missing(name, *, **)
            ::Kernel.raise ::NoMethodError, "a deck holds slides (slide(:title) { ... }); #{name} goes inside one"
          end

          def respond_to_missing?(*) = false
        end

        # The code in +block+, as written: from its file, or from the lines
        # typed at the console.  +word+ is the method it was given to (more
        # than one block may start on a line).
        def self.code_of(block, word)
          file, line = block.source_location
          text = if File.file?(file.to_s) then File.read(file)
                 elsif defined?(::Pry) && file == '(pry)' then ::Pry.line_buffer.drop(1).join
                 end
          raise ArgumentError, "#{word} can't read its code (from #{file}): write the deck in a file that starts with require 'mb/sound/dsl', and `load` it" if text.nil?

          found = nil
          walk = ->(n) {
            return if found || n.nil?
            found = n.block if n.is_a?(Prism::CallNode) && n.name == word && n.block.is_a?(Prism::BlockNode) && n.block.location.start_line == line
            n.compact_child_nodes.each(&walk) unless found
          }
          walk.call(Prism.parse(text).value)
          body = found&.body or return ''
          lines = body.slice.lines
          ([lines.first] + lines.drop(1).map { |l| l.sub(/^ {0,#{body.location.start_column}}/, '') }).join.rstrip
        end
      end
    end
  end
end

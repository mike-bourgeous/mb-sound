module MB
  module Sound
    module Surface
      # What a page of a focus puts on the controls (the mapping layer;
      # control_surface.md).  A page is either generated (+kind+ :section:
      # the inspected track's params of one inspector section, +section+,
      # by the column rule: column N's fader and encoder turn param N, the
      # fader coarse and the encoder fine; pressed again, the same page
      # wide: faders params 1-7, encoders params 8-14) or written out
      # control by control (+kind+ :free: +faders+ and +encoders+ name
      # knobs by control number, +pushes+ actions).  +eight+ true lets the
      # page have column 8 too (the master column's fader, encoder, and
      # push; its keys 40 and 48 stay the master's).
      Page = Data.define(:name, :kind, :section, :eight, :wide, :faders, :encoders, :pushes) do
        include OneLinePrint

        def initialize(name:, kind: :free, section: nil, eight: false, wide: false, faders: {}.freeze, encoders: {}.freeze, pushes: {}.freeze)
          super
        end

        def free? = kind == :free

        def inspect = "#<Surface::Page #{name}#{' eight' if eight}#{" #{section}" if section}>"

        # The page as mapping Ruby (Mappings.parse reads it back).
        def to_ruby(indent = '  ')
          if kind == :section
            opts = []
            opts << "section: #{RubyValue.to_ruby(section)}" if section && section != name
            opts << 'eight: true' if eight
            opts << 'wide: true' if wide
            return "#{indent}section #{RubyValue.to_ruby(name)}#{opts.empty? ? '' : ", #{opts.join(', ')}"}\n"
          end
          opts = []
          opts << 'eight: true' if eight
          opts << 'wide: true' if wide
          lines = ["#{indent}page #{RubyValue.to_ruby(name)}#{opts.empty? ? '' : ", #{opts.join(', ')}"} do\n"]
          faders.each { |n, k| lines << "#{indent}  fader #{n}, #{RubyValue.to_ruby(k)}\n" }
          encoders.each { |n, k| lines << "#{indent}  encoder #{n}, #{RubyValue.to_ruby(k)}\n" }
          pushes.each { |n, a| lines << "#{indent}  push #{n}, #{RubyValue.to_ruby(a)}\n" }
          lines << "#{indent}end\n"
          lines.join
        end
      end

      # A focus: a named mapping of the whole surface (+pages+, and
      # +keys+: what the buttons outside the frame do, { control id =>
      # action }, +shift_keys+ the same while SHIFT is held, +holds+ {
      # control id => [seconds, action] } for keys that act when held, and
      # +shift_holds+), paired with a UI layout (+ui+, the `ui` screen it
      # goes with).  Actions are Symbols the mapper knows (Mapper::ACTIONS).
      Focus = Data.define(:name, :ui, :pages, :keys, :shift_keys, :holds, :shift_holds) do
        include OneLinePrint

        def initialize(name:, ui: nil, pages: [].freeze, keys: {}.freeze, shift_keys: {}.freeze, holds: {}.freeze, shift_holds: {}.freeze)
          super
        end

        def inspect = "#<Surface::Focus #{name} (#{pages.length} pages)>"

        # The focus as mapping Ruby (Mappings.parse reads it back).
        def to_ruby
          out = ["focus #{RubyValue.to_ruby(name)}#{ui ? ", ui: #{RubyValue.to_ruby(ui)}" : ''} do\n"]
          pages.each { |p| out << p.to_ruby }
          keys.each { |id, a| out << "  key #{RubyValue.to_ruby(id)}, #{RubyValue.to_ruby(a)}\n" }
          shift_keys.each { |id, a| out << "  key #{RubyValue.to_ruby(id)}, #{RubyValue.to_ruby(a)}, shift: true\n" }
          holds.each { |id, (s, a)| out << "  hold #{RubyValue.to_ruby(id)}, #{RubyValue.to_ruby(a)}, seconds: #{RubyValue.to_ruby(s)}\n" }
          shift_holds.each { |id, (s, a)| out << "  hold #{RubyValue.to_ruby(id)}, #{RubyValue.to_ruby(a)}, seconds: #{RubyValue.to_ruby(s)}, shift: true\n" }
          out << "end\n"
          out.join
        end
      end

      # Mappings as Ruby: the DSL that builds Focuses (also what a saved
      # mapping file holds, read back without eval by MB::Term::DataFile):
      #
      #     focus :design, ui: :sound do
      #       section :source
      #       section :filter
      #       page :drawbars, eight: true do
      #         fader 1, :"organ/16"
      #         encoder 1, :"organ/drive"
      #         push 2, :revert
      #       end
      #       key :lower1, :prev
      #       hold :lower7, :save, seconds: 1
      #       hold :lower7, :save_over, seconds: 1, shift: true
      #     end
      module Mappings
        # The calls a mapping file may hold, by the call they are inside.
        CALLS = { nil => %i[focus], focus: %i[section page key hold], page: %i[fader encoder push] }.freeze

        # The default DESIGN focus (the decided layout's DESIGN: pages from
        # the inspector's sections, upper keys revert their column's param,
        # the lower row the preset row; layout-decided.md section 7).
        DESIGN = <<~RUBY.freeze
          focus :design, ui: :sound do
            section :source
            section :filter
            section :amp
            section :mod
            section :fx
            key :upper1, :revert
            key :upper2, :revert
            key :upper3, :revert
            key :upper4, :revert
            key :upper5, :revert
            key :upper6, :revert
            key :upper7, :revert
            key :lower1, :prev
            key :lower2, :next
            key :lower3, :compare
            key :lower4, :audition
            key :lower5, :revert_all
            key :lower6, :ab
            hold :lower7, :save, seconds: 1
            hold :lower7, :save_over, seconds: 1, shift: true
          end
        RUBY

        # Builds Focuses from the DSL (the console's block or a file's calls).
        class Builder
          attr_reader :focuses

          def initialize
            @focuses = []
          end

          def focus(name, ui: nil, &block)
            f = FocusBuilder.new(name.to_sym, ui&.to_sym)
            block ? f.instance_exec(&block) : nil
            @focuses << f.build
            @focuses.last
          end
        end

        # (Builder) One focus's calls.
        class FocusBuilder
          def initialize(name, ui)
            @name = name
            @ui = ui
            @pages = []
            @keys = {}
            @shift_keys = {}
            @holds = {}
            @shift_holds = {}
          end

          # A generated page of the inspected track's +section+ params.
          def section(name, section: nil, eight: false, wide: false)
            @pages << Page.new(name: name.to_sym, kind: :section, section: (section || name).to_sym, eight: eight, wide: wide)
          end

          # A page written out control by control (block: fader, encoder, push).
          def page(name, eight: false, wide: false, &block)
            pb = PageBuilder.new
            pb.instance_exec(&block) if block
            @pages << Page.new(name: name.to_sym, kind: :free, eight: eight, wide: wide,
                               faders: pb.faders.freeze, encoders: pb.encoders.freeze, pushes: pb.pushes.freeze)
          end

          def key(id, action, shift: false)
            (shift ? @shift_keys : @keys)[id.to_sym] = action.to_sym
          end

          def hold(id, action, seconds: 1, shift: false)
            (shift ? @shift_holds : @holds)[id.to_sym] = [seconds, action.to_sym]
          end

          def build
            Focus.new(name: @name, ui: @ui, pages: @pages.freeze, keys: @keys.freeze, shift_keys: @shift_keys.freeze,
                      holds: @holds.freeze, shift_holds: @shift_holds.freeze)
          end
        end

        # (Builder) One free page's controls.
        class PageBuilder
          attr_reader :faders, :encoders, :pushes

          def initialize
            @faders = {}
            @encoders = {}
            @pushes = {}
          end

          def fader(n, knob) = check(n) && (@faders[n] = knob.to_sym)
          def encoder(n, knob) = check(n) && (@encoders[n] = knob.to_sym)
          def push(n, action) = check(n) && (@pushes[n] = action.to_sym)

          private

          def check(n)
            raise ArgumentError, "controls of a page are 1..8 (got #{n.inspect})" unless n.is_a?(Integer) && n.between?(1, 8)

            true
          end
        end

        module_function

        # The Focuses a block of the DSL builds.
        def build(&block)
          b = Builder.new
          b.instance_exec(&block)
          b.focuses
        end

        # The Focuses in mapping Ruby +text+ (read as data: MB::Term::DataFile).
        def parse(text, path = '(mapping)')
          calls = MB::Term::DataFile.parse(text, path, calls: CALLS)
          b = Builder.new
          MB::Term::DataFile.replay(b, calls, path)
          b.focuses
        end

        # The Focuses in the mapping file at +path+.
        def load(path) = parse(File.read(path), path)

        # Mapping Ruby for +focuses+.
        def to_ruby(focuses) = Array(focuses).map(&:to_ruby).join("\n")

        # The default focuses (DESIGN; PERFORM and MIX/CUE come later).
        def defaults = parse(DESIGN, '(default design focus)')
      end
    end
  end
end

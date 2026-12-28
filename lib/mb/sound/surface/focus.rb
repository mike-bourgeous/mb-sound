module MB
  module Sound
    module Surface
      # What a page of a focus puts on the controls (the mapping layer;
      # control_surface.md).  A page is either generated (+kind+ :section:
      # the inspected track's params of one inspector section, +section+,
      # by the column rule: column N's fader and encoder turn param N, the
      # fader coarse and the encoder fine) or written out control by control
      # (+kind+ :free: +faders+ and +encoders+ name knobs by control number,
      # +pushes+ actions).  +eight+ and +wide+ are read from older mapping
      # files and change nothing: column 8 is a column like the others in
      # DESIGN, and a section's further pages took the wide view's place
      # (live knobs M5).
      #
      # In a track focus (Focus +kind+ :tracks) a page (+kind+ :tracks) is
      # what the encoders do to the bank's tracks (+section+ names it:
      # :pan, :send_a, :send_b, :key, :macro_a, :macro_b); the faders are
      # always the tracks' levels.
      #
      # +rings+: a free page's encoder ring kinds by encoder number
      # (`encoder 3, :"bass/pan", ring: :pan`; Surface::RingStyle kinds),
      # first in a ring's resolution order (Surface::Restyler).
      Page = Data.define(:name, :kind, :section, :eight, :wide, :faders, :encoders, :pushes, :rings) do
        include OneLinePrint

        def initialize(name:, kind: :free, section: nil, eight: false, wide: false, faders: {}.freeze, encoders: {}.freeze, pushes: {}.freeze,
                       rings: {}.freeze)
          super
        end

        def free? = kind == :free

        def inspect = "#<Surface::Page #{name}#{' eight' if eight}#{" #{section}" if section}>"

        # The page as mapping Ruby (Mappings.parse reads it back).
        def to_ruby(indent = '  ')
          return "#{indent}encoders #{RubyValue.to_ruby(section)}\n" if kind == :tracks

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
          encoders.each { |n, k| lines << "#{indent}  encoder #{n}, #{RubyValue.to_ruby(k)}#{", ring: #{RubyValue.to_ruby(rings[n])}" if rings[n]}\n" }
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
      #
      # +kind+: :design (columns are params of one track) or :tracks
      # (columns are the tracks of a bank of seven: PERFORM, MIX/CUE).
      Focus = Data.define(:name, :ui, :kind, :pages, :keys, :shift_keys, :holds, :shift_holds) do
        include OneLinePrint

        def initialize(name:, ui: nil, kind: :design, pages: [].freeze, keys: {}.freeze, shift_keys: {}.freeze, holds: {}.freeze, shift_holds: {}.freeze)
          super
        end

        def tracks? = kind == :tracks

        def inspect = "#<Surface::Focus #{name} (#{pages.length} pages)>"

        # The focus as mapping Ruby (Mappings.parse reads it back).
        def to_ruby
          out = ["focus #{RubyValue.to_ruby(name)}#{ui ? ", ui: #{RubyValue.to_ruby(ui)}" : ''}#{kind == :design ? '' : ", kind: #{RubyValue.to_ruby(kind)}"} do\n"]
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
      #     ring_styles :pages
      #     rings bass: { cutoff: :highpass, q: :quality }, pad: { width: :width }
      #
      # `ring_styles` is when encoders change ring styles (RingStyle::SETTINGS;
      # written only when not :design), `rings` the set's own ring kinds by
      # track and param (the knob's leaf), second in a ring's resolution
      # order after a page's `ring:` (Surface::Restyler).
      module Mappings
        # The calls a mapping file may hold, by the call they are inside.
        CALLS = { nil => %i[focus ring_styles rings], focus: %i[section page encoders key hold], page: %i[fader encoder push] }.freeze

        # A mapping file's whole content: its Focuses, its ring kinds by
        # track and param ({ track => { param => kind } }), and when rings
        # change (a RingStyle::SETTINGS key; nil when the file does not say).
        Mapping = Data.define(:focuses, :rings, :ring_styles) do
          def initialize(focuses:, rings: {}.freeze, ring_styles: nil)
            super
          end
        end

        # What a track focus's encoder pages can be.
        TRACK_PAGES = %i[pan send_a send_b key macro_a macro_b legato].freeze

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
            key :upper8, :revert
            key :lower1, :prev
            key :lower2, :next
            key :lower3, :compare
            key :lower4, :audition
            key :lower5, :revert_all
            key :lower6, :ab
            key :lower6, :before, shift: true
            hold :lower7, :save, seconds: 1
            hold :lower7, :save_over, seconds: 1, shift: true
          end
        RUBY

        # PERFORM and MIX/CUE (layout-decided.md section 7): the bank's seven
        # tracks and the master; faders their levels.
        TRACKS = <<~RUBY.freeze
          focus :perform, ui: :studio, kind: :tracks do
            encoders :macro_a
            encoders :macro_b
            encoders :send_a
            encoders :pan
          end

          focus :mix, ui: :mixer, kind: :tracks do
            encoders :pan
            encoders :send_a
            encoders :send_b
            encoders :key
          end
        RUBY

        # Builds Focuses from the DSL (the console's block or a file's calls).
        class Builder
          attr_reader :focuses

          attr_reader :rings, :ring_styles

          def initialize
            @focuses = []
            @rings = {}.freeze
            @ring_styles = nil
          end

          # Ring kinds by track and param (see Mappings).
          def rings(table = nil, **tracks)
            return @rings if table.nil? && tracks.empty?

            @rings = Mappings.check_rings((table || {}).merge(tracks))
          end

          # When encoders change ring styles (RingStyle::SETTINGS).
          def ring_styles(setting = nil)
            return @ring_styles if setting.nil?

            @ring_styles = Mappings.check_ring_styles(setting)
          end

          def focus(name, ui: nil, kind: :design, &block)
            raise ArgumentError, "focus kinds are :design and :tracks (got #{kind.inspect})" unless %i[design tracks].include?(kind)

            f = FocusBuilder.new(name.to_sym, ui&.to_sym, kind)
            block ? f.instance_exec(&block) : nil
            @focuses << f.build
            @focuses.last
          end
        end

        # (Builder) One focus's calls.
        class FocusBuilder
          def initialize(name, ui, kind = :design)
            @name = name
            @ui = ui
            @kind = kind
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
            @pages << Page.new(name: name.to_sym, kind: :free, eight: eight, wide: wide, rings: pb.rings.freeze,
                               faders: pb.faders.freeze, encoders: pb.encoders.freeze, pushes: pb.pushes.freeze)
          end

          # A track focus's encoder page (Mappings::TRACK_PAGES).
          def encoders(what)
            raise ArgumentError, "a track focus's encoder pages are #{TRACK_PAGES.map(&:inspect).join(', ')} (got #{what.inspect})" unless TRACK_PAGES.include?(what.to_sym)

            @pages << Page.new(name: what.to_sym, kind: :tracks, section: what.to_sym)
          end

          def key(id, action, shift: false)
            (shift ? @shift_keys : @keys)[Mappings.key_id(id)] = action.to_sym
          end

          def hold(id, action, seconds: 1, shift: false)
            (shift ? @shift_holds : @holds)[Mappings.key_id(id)] = [seconds, action.to_sym]
          end

          def build
            Focus.new(name: @name, ui: @ui, kind: @kind, pages: @pages.freeze, keys: @keys.freeze, shift_keys: @shift_keys.freeze,
                      holds: @holds.freeze, shift_holds: @shift_holds.freeze)
          end
        end

        # (Builder) One free page's controls.
        class PageBuilder
          attr_reader :faders, :encoders, :pushes, :rings

          def initialize
            @faders = {}
            @encoders = {}
            @pushes = {}
            @rings = {}
          end

          def fader(n, knob) = check(n) && (@faders[n] = knob.to_sym)

          # Encoder +n+ turns +knob+; +ring+ the ring's kind (a RingStyle
          # kind: :pan, :level, :width, ...) instead of the param's own.
          def encoder(n, knob, ring: nil)
            check(n)
            @rings[n] = RingStyle.check(ring) if ring
            @encoders[n] = knob.to_sym
          end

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
        def parse(text, path = '(mapping)') = read(text, path).focuses

        # Everything in mapping Ruby +text+ (a Mapping).
        def read(text, path = '(mapping)')
          calls = MB::Term::DataFile.parse(text, path, calls: CALLS)
          b = Builder.new
          MB::Term::DataFile.replay(b, calls, path)
          Mapping.new(focuses: b.focuses, rings: b.rings, ring_styles: b.ring_styles)
        end

        # The Focuses in the mapping file at +path+.
        def load(path) = parse(File.read(path), path)

        # Everything in the mapping file at +path+ (a Mapping).
        def load_all(path) = read(File.read(path), path)

        # Mapping Ruby for +focuses+, with +rings+ and +ring_styles+ (see
        # Mappings) when given.
        def to_ruby(focuses, rings: nil, ring_styles: :design)
          text = Array(focuses).map(&:to_ruby).join("\n")
          text += "\nring_styles #{RubyValue.to_ruby(ring_styles)}\n" unless ring_styles.nil? || ring_styles == :design
          text += "\n#{rings_ruby(rings)}\n" unless rings.nil? || rings.empty?
          text
        end

        # `rings track: { param: kind }` for +rings+.
        def rings_ruby(rings)
          parts = rings.map { |t, ps| "#{RubyValue.to_ruby(t.to_sym)[1..]}: { #{ps.map { |pn, k| "#{RubyValue.to_ruby(pn.to_sym)[1..]}: #{RubyValue.to_ruby(k)}" }.join(', ')} }" }
          "rings #{parts.join(', ')}"
        end

        # +table+ ({ track => { param => kind } }) checked and frozen, Symbol
        # keys, kinds checked (RingStyle.check).
        def check_rings(table)
          raise ArgumentError, "rings are { track => { param => kind } } (got #{table.inspect})" unless table.is_a?(Hash)

          table.to_h { |t, ps|
            raise ArgumentError, "rings for #{t.inspect} are { param => kind } (got #{ps.inspect})" unless ps.is_a?(Hash)

            [t.to_sym, ps.to_h { |pn, k| [pn.to_sym, RingStyle.check(k)] }.freeze]
          }.freeze
        end

        # Keys a mapping names, by group and position (left to right; page
        # and user keys left to right, then top to bottom).
        KEY_ID = /\A(upper[1-8]|lower[1-8]|push[1-8]|page[1-4]|user[1-4])\z/

        # Key +id+ checked: a position (:lower7), never a device's own
        # button number (those stay in its profile).
        def key_id(id)
          return id.to_sym if (id.is_a?(Symbol) || id.is_a?(String)) && id.to_s.match?(KEY_ID)

          raise ArgumentError, "keys are named by group and position: :upper1-:upper8 and :lower1-:lower8 (the rows under the encoders, left to right), " \
                               ":push1-:push8, :page1-:page4 and :user1-:user4 (each 2x2 group left to right, then top to bottom); " \
                               "never a device's own number (got #{id.inspect}; `surface.map` shows them)"
        end

        # +setting+ checked (a RingStyle::SETTINGS key).
        def check_ring_styles(setting)
          s = setting.respond_to?(:to_sym) ? setting.to_sym : setting
          return s if RingStyle::SETTINGS.key?(s)

          raise ArgumentError, "ring_styles are #{RingStyle::SETTINGS.map { |k, v| "#{k.inspect} (#{v})" }.join(', ')} (got #{setting.inspect})"
        end

        # The default focuses, in the focus keys' order: DESIGN, PERFORM,
        # MIX/CUE.
        def defaults = parse(DESIGN, '(default design focus)') + parse(TRACKS, '(default track focuses)')
      end
    end
  end
end

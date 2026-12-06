module MB
  module Sound
    module UI
      # What plot panes share (the scope, the spectrum, the plot pane, the
      # sound-design screen's preview and render; ui-looks-1): #plot? for
      # `ui.look` and the painter's `look:`, a NAV key cycling the look
      # (`l` while the pane is focused: the screen's #look, kept in the
      # layout's pane options, so `ui.save` keeps it), and the `look:`
      # placement option (`ui.show :scope, look: :braille`).
      #
      #     class Scope < Pane
      #       include PlotLook
      #     end
      module PlotLook
        # The looks `ui.look` and the key cycle through, Braille first.
        CYCLE = %i[braille quad blocks mosaic spark ascii].freeze

        # The key that cycles the look of a focused plot pane: a pane key,
        # so it shadows NAV `l` (the library picker's jump) only while a
        # plot pane is focused, as the mixer's and knobs' `l` do (the
        # maintainer, 2026-12-06: "Could `l` be a key of the scope pane
        # itself rather than the nav layer?").
        KEY = 'l'

        def self.included(base)
          base.keys do
            group 'Plot'
            on KEY, :cycle_look, help: "next look (#{CYCLE.join(', ')}; ui.look)"
          end
        end

        # The look to draw for look option +look+ (nil or :auto: .auto_look;
        # an alias: its look) in a +w+ x +h+ rectangle.
        def self.resolve(look, w = nil, h = nil)
          look.nil? || look == :auto ? Panes::Scope.auto_look(w, h) : Plot::Text.look_name(look)
        end

        # A look option's canonical form (Strings and aliases resolved), or
        # raises ArgumentError naming the looks.
        def self.canonical!(look)
          return :auto if look == :auto || look == 'auto'
          name = Plot::Text.look_name(look)
          return name if Plot::Text::LOOKS.key?(name)
          raise ArgumentError, "Unknown look #{look.inspect} (:auto, #{Plot::Text.look_names_text})#{MB::Sound::UI::PlotLook.suggest(look)}"
        end

        # " Did you mean :x?" for a mistyped look, else "".
        def self.suggest(look)
          names = [:auto, *Plot::Text::LOOKS.keys, *Plot::Text::LOOK_ALIASES.keys].map(&:to_s)
          near = DidYouMean::SpellChecker.new(dictionary: names).correct(look.to_s).first
          near ? " Did you mean :#{near}?" : ''
        end

        # The look option's description beside the other placement
        # options (Pane#placement_options).
        LOOK_OPTION = "a Plot look (:auto, #{CYCLE.map(&:inspect).join(', ')}; :scope is :braille)".freeze

        def plot?
          true
        end

        # A plot pane's placement options: Pane's and +look:+.
        def placement_options = super.merge(look: LOOK_OPTION)

        # Checks placement option +key+'s +value+ (Pane#placement_value!):
        # looks are made canonical (`look: :scope` gives :braille).
        def placement_value!(key, value)
          key == :look ? PlotLook.canonical!(value) : super
        end

        # `l` on the focused pane: the screen's next look for this pane (Tiles#look, which
        # flashes it).
        def key_cycle_look(_state) = MB::Term::Input::Action.of(:look)
      end
    end
  end
end

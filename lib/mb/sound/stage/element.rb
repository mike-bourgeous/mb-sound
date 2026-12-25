module MB
  module Sound
    module Stage
      # One thing on the stage, as its line made it: its +name+, its +kind+
      # (:big, a line of large letters; :big_scope, the sound as a thick line; :code,
      # a slide's line of Ruby as if typed),
      # its +text+ (:typed for the console line run last; nil for a big_scope),
      # its +color+ (a theme's role or [r, g, b]), and its effects +fx+ (an
      # Effects::Chain).  Frozen: a new line makes a new one.
      #
      # Where it is and how much of each effect it has are Session knobs under
      # its name (KNOBS, and one for each effect).
      Element = Data.define(:name, :kind, :text, :color, :fx) do
        # The knobs of each kind: { word => [start, range, unit, what it is] }.
        # Places are percents of the picture, so that a slide made at home is
        # the same on any screen.
        def knobs
          own = Element::KNOBS.reject { |k, _| k == :chase && kind != :big }
          own.merge(fx.words.zip(fx.steps).to_h { |w, s| [w, [s.amount, 0.0..1.0, nil, "how much #{s.name}"]] })
        end

        # The Session's name of its knob +word+.
        def knob(word) = Session::Name.join(name, word)

        # The line that makes it, without its effects and knobs.
        def to_ruby
          args = [name.inspect, (text.inspect unless kind == :big_scope), ("color: #{RubyValue.text(color)}" if color != Element::COLORS[kind])].compact
          "#{kind} #{args.join(', ')}"
        end

        def fx_ruby = "fx #{name.inspect}, #{fx.to_ruby}"

        def inspect = "#<#{to_ruby}#{"; #{fx_ruby}" unless fx.empty?}>"
        alias_method :to_s, :to_ruby

        def pretty_print(q) = q.text(inspect)
      end

      Element::KNOBS = {
        x: [0.0, -100.0..100.0, '%', 'how far right of the middle, in percent of the width'],
        y: [0.0, -100.0..100.0, '%', 'how far above the middle, in percent of the height'],
        size: [1.0, 0.1..4.0, nil, 'how large (1 fits the picture)'],
        light: [1.0, 0.0..1.0, nil, 'how bright'],
        chase: [0.0, -100.0..100.0, '%', 'letters up and down, each a little behind the one before it'],
      }.freeze

      # The color a kind has when none is given.
      Element::COLORS = { big: :key, big_scope: :ok, code: :text }.freeze
    end
  end
end

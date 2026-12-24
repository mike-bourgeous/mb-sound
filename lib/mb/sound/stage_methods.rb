module MB
  module Sound
    # Console commands for pictures in the terminal (Stage;
    # design/notes/stage.md): large letters and a thick scope that move by the
    # same knobs and cables as sound.
    #
    #     ui :stage                                  # shows them over the console
    #     big :title, 'Sample title'
    #     wire :"title/x", 4.bars.lfo, 20            # sways a fifth of the width
    #     wire :"title/chase", 2.bars.lfo, 10        # letters after each other
    #     fx :title, ->(pic) { pic.fuzz(0.1).tear }  # a knob each: title/fuzz, title/tear
    #     turn :"title/fuzz", 1, over: 2
    #     big_scope :wave, y: -25
    #     big :title, :off
    module StageMethods
      # Puts +text+ on the stage as picture +name+, in letters that fill the
      # width ("\n" for a new line; :typed for the console line run last), or
      # changes the text of the one there.  +color:+ is a theme's color (:key)
      # or [red, green, blue]; the other options are its knobs' values:
      # +x:+ and +y:+ (percent of the picture right of and above the middle),
      # +size:+ (1 fits), +light:+ (0..1), +chase:+ (percent up and down, each
      # letter a little behind the one before it).  Each is a knob of the
      # Session's (:"title/x"), so `turn`, `wire`, `learn`, `link`, `snap`, and
      # `undo` work, and a saved set has them.  :off takes it away.  Without a
      # text, returns the picture.  See it with `ui :stage`; effects are `fx`.
      #
      #     big :title, 'Sample title', y: 10
      #     wire :"title/x", 4.bars.lfo, 20
      #     big :line, :typed
      def big(name, text = nil, color: nil, **knobs)
        stage_picture(:big, name, text, color, knobs)
      end

      # Puts the sound on the stage as picture +name+: one thick line that
      # reads from across a room, standing still on a steady note.  Options
      # and knobs as for #big, without a text and +chase:+.  :off takes it
      # away.
      #
      #     big_scope :wave, y: -25, color: :ok
      def big_scope(name, off = nil, color: nil, **knobs)
        return MB::Sound.live_error(ArgumentError.new("big_scope takes a name and options (big_scope :wave, y: -25); got #{off.inspect}")) unless off.nil? || off == :off

        stage_picture(:big_scope, name, off, color, knobs)
      end

      # Makes the deck +name+ of the slides in its block, or without one shows
      # it on the whole terminal, from its first slide or +from:+ (a name or a
      # number).  Each `slide` holds console lines that say all it shows: its
      # pictures replace those of the slide before, and what the last slide
      # played stops at the next bar unless this one plays it too (or says
      # `keep: true`).  `type { ... }` writes its lines in large letters as if
      # typed, then runs them.
      #
      # Keys: Space, Right, or PageDown (a clicker) forward, Left or PageUp
      # back, b blank, Home the first slide, q out; no other does anything.
      # They work while a slide is still building, and after one raised: what
      # went wrong prints when the show is over, never on a slide.  A slide's
      # `ui :tiles` ends the show there and opens that screen.
      #
      #     slides :talk do
      #       slide :title do
      #         big :title, 'Sample title'
      #         wire :"title/x", 4.bars.lfo, 10
      #       end
      #       slide :code do
      #         type { bg :a, C2.saw.lp4(2.hz.lfo.at(100..1500)).at(-12.db) }
      #         big_scope :wave, y: -25
      #       end
      #     end
      #     slides :talk                # or slides :sample, which is there already
      def slides(name, from: nil, &block)
        return Stage::Deck.new(name, &block) if block

        d = Stage::Deck[name] or raise ArgumentError, "no slides are called #{name.inspect}#{GraphIO.suggest(name, Stage::Deck.all.keys | [:sample])}; slides #{name.inspect} do slide(:title) { big :title, 'Hello' } end makes one"
        d.index(from) if from
        return d if Session.context&.replaying? # (a take's line: nobody is at the keys)
        raise ArgumentError, 'slides needs a terminal to show on' unless $stdin.tty? && $stdout.tty?
        raise ArgumentError, 'a screen is up: `ui off` first, then slides' if UI.screen || UI.tiles&.hidden?

        show = Stage::Show.new(d, Session.current, from: from)
        begin
          after = show.run
        ensure
          said = show.log.string.lines
          puts "\e[2mdeck #{name.inspect}, while they were up:\e[0m", said.last(20) unless said.empty?
        end
        after&.call
        d
      rescue ArgumentError => e
        MB::Sound.live_error(e)
      end

      private

      def stage_picture(kind, name, text, color, knobs)
        board = Stage::Board.of(Session.current)
        return board.remove(name) && nil if text == :off
        if text.nil? && color.nil? && knobs.empty?
          return board.elements[name] if board.elements.key?(name)
          raise ArgumentError, "big #{name.inspect} needs its text: big #{name.inspect}, 'Hello'" if kind == :big
        end
        raise ArgumentError, "big takes a text, or :typed for the line run last (got #{text.inspect})" unless text.nil? || text.is_a?(String) || text == :typed

        Stage.check_color(color) if color
        board.put(name, kind, text: text.is_a?(String) ? Stage.text(text) : text, color: color, knobs: knobs)
      rescue ArgumentError => e
        MB::Sound.live_error(e)
      end
    end
  end
end

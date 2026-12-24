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
    #     scope :wave, y: -25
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
      #     scope :wave, y: -25, color: :ok
      def scope(name, off = nil, color: nil, **knobs)
        return MB::Sound.live_error(ArgumentError.new("scope takes a name and options (scope :wave, y: -25); got #{off.inspect}")) unless off.nil? || off == :off

        stage_picture(:scope, name, off, color, knobs)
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
        board.put(name, kind, text: text.is_a?(String) ? text.dup.freeze : text, color: color, knobs: knobs)
      rescue ArgumentError => e
        MB::Sound.live_error(e)
      end
    end
  end
end

module MB
  module Sound
    module UI
      class << self
        # The console line run last, as typed (set before each line by the
        # hook from .install_pry!), for the :typed pane.
        attr_accessor :typed_line
      end

      module Panes
        # Panes whose cells come from a Stage::Picture (large letters, a thick
        # scope; design/notes/stage.md): the picture fills the pane, made for
        # its size and kept with the placement.
        module PicturePane
          # The placement's picture, and whether it is a new one.
          def picture(c, state)
            pic = state[:picture]
            return [pic, false] if pic && pic.columns == c.w && pic.rows == c.h

            [state[:picture] = Sound::Stage::Picture.new(c.w, c.h), true]
          end

          # Too small for letters anybody could read.
          def tiny?(c) = c.w < 8 || c.h < 2
        end

        # What is on the stage (`big :title, 'Hello'`, `scope :wave`; help
        # :stage): Stage::Painter's picture of the Session's Board, moving also
        # while nothing plays.
        class Stage < Pane
          include PicturePane

          def initialize = super(:stage, rate: 30, height: 24, width: 100, needs: [:long_scope], min_height: 2, description: 'pictures: large letters and a thick scope moved by knobs and cables (big :title, \'Hello\'; scope :wave; fx :title, ->(pic) { pic.fuzz(0.2) })')

          def draw(c, s, state)
            session = Session.existing
            board = session && Sound::Stage::Board.of(session)
            if tiny?(c) || board.nil? || board.elements.empty?
              c.clear
              return c.text_fit(0, 0, "nothing on the stage yet: big :title, 'Hello'", c.w, :dim)
            end

            painter = state[:painter]
            painter = state[:painter] = Sound::Stage::Painter.new(board) unless painter&.board.equal?(board)
            painter.paint(c.w, c.h, board.tick, s&.long_scope || s&.scope).draw(c.grid, x: c.x, y: c.y)
          end
        end

        # The console line run last, in large letters colored as Ruby: for
        # people watching while he plays (`ui :stage`, `ui.show :typed`).
        class Typed < Pane
          include PicturePane

          def initialize = super(:typed, rate: 10, height: 10, width: 80, min_height: 2, description: 'the console line run last, in letters large enough to read from across a room')

          def draw(c, _s, state)
            line = UI.typed_line.to_s.rstrip
            if tiny?(c)
              c.clear
              return c.text(0, 0, line.lines.first.to_s.chomp, :key)
            end
            pic, new = picture(c, state)
            if new || state[:line] != line || state[:theme] != MB::Term::Themes.current
              state[:line] = line
              state[:theme] = MB::Term::Themes.current
              Typed.write(pic.clear, line)
            end
            pic.draw(c.grid, x: c.x, y: c.y)
          end

          # The most rows of a block shown.
          ROWS = 8

          # Writes +line+ (Ruby, one line or a block) into +pic+ as large as
          # it goes, up to +typed+ characters of it.
          def self.write(pic, line, typed: line.length)
            text = line.gsub("\t", '  ')
            if text.include?("\n")
              lines = text.lines.map(&:chomp)
              w, h = Sound::Stage::Letters.fit(lines.first(ROWS).join("\n"), pic.width, pic.height, part: 0.94, tall: 0.9)
              at = 0
              rows = lines.map { |l| [at, l, 0].tap { at += l.length + 1 } }.first(ROWS)
            else
              rows, (w, h) = Sound::Stage::Letters.lay(text, pic.width, pic.height)
            end
            left = pic.width * 0.03
            top = (pic.height - h * rows.length) / 2
            roles = text.lines.flat_map { |l| Sound::Stage::Letters.ruby_roles(l) }
            rows.each_with_index do |(start, part, indent), i|
              shown = part[0, [typed - start, 0].max]
              pic.write(shown, left + indent * w, top + i * h, w, h, roles: roles[start, part.length])
            end
            pic
          end
        end

        # A scope whose trace is as thick as a hand, for the back row: no
        # axes, the wave standing still, magnified when quiet.
        class BigScope < Pane
          include PicturePane

          def initialize = super(:big_scope, rate: 30, height: 14, width: 80, needs: [:long_scope], min_height: 2, description: 'the master mix as one thick line that reads from across a room (three cycles, standing still, magnified when quiet)')

          def draw(c, s, state)
            return c.clear if tiny?(c)

            pic, = picture(c, state)
            wave = (state[:wave] ||= Sound::Stage::Wave.new)
            pic.clear
            pic.trace(wave.of(s&.long_scope || s&.scope), pen: BigScope.pen(pic.height), rgb: Sound::Stage.rgb(:ok))
            pic.draw(c.grid, x: c.x, y: c.y)
          end

          # The trace's thickness in dots for a scope +height+ dots tall: at
          # least two rows of half a cell.
          def self.pen(height) = (height / 18.0).clamp(3.0, 14.0)
        end
      end
    end
  end
end

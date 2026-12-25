module MB
  module Sound
    # Pictures made of light in the terminal: large letters, a thick scope,
    # and effects on them, whose places and amounts are the Session's knobs,
    # so a title moves by the same `wire` as a filter (design/notes/stage.md).
    #
    # A Picture is light on square dots.  An Element (a line of large letters,
    # a scope) paints one from its knobs' values, once a picture, and its
    # Effects take a picture and return one.  Only the last step knows about
    # characters (the light_cells kernel).
    module Stage
    end
  end
end

require_relative 'stage/light'
require_relative 'stage/picture'
require_relative 'stage/letters'
require_relative 'stage/wave'
require_relative 'stage/effects'
require_relative 'stage/element'
require_relative 'stage/board'
require_relative 'stage/painter'
require_relative 'stage/deck'
require_relative 'stage/show'

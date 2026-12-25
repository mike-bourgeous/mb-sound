# The deck `slides :sample` shows: one slide for each thing a slide can do.
# All its text is filler.
module MB
  module Sound
    slides :sample do
      slide :title do
        big :title, 'Sample title'
        wire :"title/x", 4.bars.lfo, 5
        wire :"title/chase", 2.bars.lfo, 8
      end

      slide :code do
        type { bg :a, C2.saw.lp4(2.hz.lfo.at(100..1500)).at(-18.db) }
        big_scope :wave, y: -25
      end

      slide :fuzz, keep: true do
        big :title, 'Swells'
        fx :title, ->(pic) { pic.fuzz(0.1, seed: 3) }
        wire :"title/fuzz", seq(C2).n4.loop.env(0.03, 1.1, 0, 0.3), 0.8
      end

      slide :glitch do
        big :title, 'Slips and rings'
        fx :title, ->(pic) { pic.tear(seed: 4).ring }
        wire :"title/tear", 4.bars.lfo.at(-1..1), 0.5
        wire :"title/ring", 2.bars.lfo.at(-1..1), 0.4
      end

      slide :end do
        big :title, 'The end'
        fx :title, ->(pic) { pic.crumble(1, seed: 5) }
        turn :"title/crumble", 0, over: 3
      end
    end
  end
end

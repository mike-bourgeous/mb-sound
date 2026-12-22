# A redefinition queued for a later bar must not change what plays until it
# lands.  It does: the build writes the new code's number to the track's cell
# at once, and the sound still playing reads the same cell.  undo_spec has
# these examples with `.filter`, whose cutoff was no cell; with lp4 they fail
# on master-ai since every track's inner numbers became cells (live knobs M3b),
# 5 of 5 on dd1b6095a, 2 of 5 on the declaration contract (aa8126df4).
#
# For knobs-swap-holes: a sound that owns its definition and its knobs passes.
RSpec.describe('a redefinition queued with lp4 (failing, for knobs-swap-holes)') do
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:null_output) { MB::Sound::NullOutput.new(channels: 1, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: null_output, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true) }

  after { session.close }

  def within(&block) = MB::Sound::Session.with_context(session: session, &block)

  describe 'one step back after quick redefinitions' do
    # (the cutoffs of the graphs playing as :t)
    def playing
      session.instance_variable_get(:@players).values.select { |p| p.name == :t && p.current? }.map { |p|
        # (the filter's cutoff, a knob in every track since live knobs M5)
        p.input.graph.grep(MB::Sound::GraphNode::FourPole).map { |f| f[:cutoff].value.round }
      }.flatten
    end

    def bars(n)
      to = session.frame + (n * 96000).to_i
      session.process_buffer while session.frame < to
    end

    def define(cutoff, q: 1)
      MB::Sound.track(:t, q: q) { |clip| clip.hz.ramp.at(-20.db).lp4(cutoff, quality: 2) }
    end

    before do
      within do
        define(1200)
        MB::Sound.bg(:t, MB::Sound.seq(MB::Sound::A2).n1.loop)
      end
      bars(1.5) # (mid-bar: the redefinitions wait for their launch points)
    end

    after { MB::Sound.rewind }

    it 'lands the last of several redefinitions queued behind one for an earlier launch point, and undoes one at a time' do
      # (1201 lands on the next beat, 1202 and 1203 on bar 3: 1202 follows
      # 1201, carrying from its graph, and 1203, superseding 1202, follows
      # 1201 too; before, 1203 carried from 1200, which 1201 replaced
      # first, so it was dropped and 1201 played on)
      bars(1/8r) # (between beats)
      within do
        define(1201, q: 1/4r)
        expect(session.queued(:t).length).to eq(1)
        define(1202)
        define(1203)
      end
      bars(1)
      expect(playing).to eq([1203])

      within { MB::Sound.undo }
      bars(2)
      expect(playing).to eq([1202])
      within { MB::Sound.undo }
      bars(2)
      expect(playing).to eq([1201])
      within { 2.times { MB::Sound.redo! } }
      bars(2)
      expect(playing).to eq([1203])
    end

    [800, 367].each do |size|
      context "at #{size}-frame buffers" do
        let(:buffer_size) { size }

        before { within { [1201, 1202, 1203].each { |c| define(c) } } }

        it 'undoes and redoes one queued redefinition at a time before any lands' do
          expect(session.queued(:t).length).to eq(1) # (each superseded the one before)
          expect(session.undo_steps.map(&:label).last(3)).to eq(['track :t redefined'] * 3)

          within { MB::Sound.undo }
          expect(session.queued(:t).length).to eq(1)
          bars(0.25)
          expect(playing).to eq([1200])

          within { MB::Sound.undo }
          within { MB::Sound.redo! }
          bars(1)
          expect(playing).to eq([1202]) # (1203, undo 1202, undo 1201, redo 1202)
          expect(session.journal.changes.last.to_s).to match(/bg :t landed 3:1/) # (the re-queued rebuild, carrying from 1200)

          within { MB::Sound.undo }
          bars(2)
          expect(playing).to eq([1201])
          within { MB::Sound.undo }
          bars(2)
          expect(playing).to eq([1200])
          within { 3.times { MB::Sound.redo! } }
          bars(2)
          expect(playing).to eq([1203])
        end

        it 'undoes one redefinition at a time after the last one landed, and redoes them' do
          bars(2)
          expect(playing).to eq([1203])

          [1202, 1201, 1200].each do |want|
            within { MB::Sound.undo }
            bars(2)
            expect(playing).to eq([want])
          end
          [1201, 1202, 1203].each do |want|
            within { MB::Sound.redo! }
            bars(2)
            expect(playing).to eq([want])
          end
        end
      end
    end
  end
end

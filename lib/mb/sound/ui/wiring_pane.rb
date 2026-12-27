module MB
  module Sound
    module UI
      # The wiring diagram of the inspected track's voice for the wiring
      # pane (design/notes/drawing.md): a copy of the voice as the RENDER
      # pane makes it (PatchRender, unplanned; its note, its knobs' values),
      # read into a Plot::Wiring::Snapshot on a PatchRender::Worker, in the
      # windows after the live render thread's buffers.
      module WiringRender
        # A finished reading: +snapshot+, or +error+ (text).
        Result = Data.define(:seq, :key, :track, :snapshot, :ms, :error)

        # One copy of the job's voice playing its note, for the reader.
        class VoiceCopy
          attr_reader :outputs, :frequency

          def initialize(job, pace, scopes)
            @copy = PatchRender.build(job, PatchRender::RATES.last, pace, scopes, plan: false, turned: true)
            raise Plot::Wiring::CopyError, @copy.error if @copy.error

            PatchRender.restore(@copy)
            PatchRender.set_knobs(@copy, job)
            @copy.feed.play(job.input.note, job.input.velocity, job.input.hold || Plot::Wiring::Reader::NOTE * 0.75)
            @outputs = @copy.outputs
            @frequency = (job.source.tuning || Tuning.default).frequency_of(job.input.note).to_f
          end

          def run = Internal.strictly { yield }

          def close = @copy.close
        end

        # Reads +job+ (a PatchRender::Job).  Never raises.
        def self.render(job, cache: {}, pace: false)
          t0 = PatchRender.now
          src = job.source
          Thread.current[:mb_sound_preview_frames] = pace ? src.frames : nil
          UI::Yielding.follow(src.thread&.call) if pace
          PatchRender.slack(src.frames, pace)
          raise Plot::Wiring::CopyError, src.note || 'no voice to copy' if src.synth.nil?

          reader = Plot::Wiring::Reader.new(pace: -> { PatchRender.rest(pace) }, key: ToneCycle.method(:key_of)) { VoiceCopy.new(job, pace, cache[:scopes] ||= {}) }
          Result.new(seq: job.seq, key: job.key, track: src.track, snapshot: reader.snapshot.fold_copies, ms: ((PatchRender.now - t0) * 1000).round(1), error: nil)
        rescue Exception => e # rubocop:disable Lint/RescueException (a patch's SystemStackError is its result too)
          raise if e.is_a?(Interrupt) || e.is_a?(SystemExit)

          Result.new(seq: job.seq, key: job.key, track: src&.track, snapshot: nil, ms: 0, error: e.message.to_s.lines.first.to_s.chomp.freeze)
        end
      end

      module Panes
        # The wiring pane (`ui.show :wiring` beside `design :lead`): the
        # inspected track's voice as modules that are plots, the whole map
        # when it fits the pane, else the picked box with its neighbors.  It
        # follows the inspector's row; in the pane's mode arrows move from
        # box to box along the cables and Enter opens the lens (and closes
        # it).  Keys only change the view.
        #
        # It is read again when the voice, its note, or a knob it reads
        # changes, and drawn again when that, the size, or the pick changes,
        # both on workers: a frame only copies cells.
        class Wiring < Pane
          mode_keys do
            group 'Wiring'
            on :right, :step, :right, help: 'the box this one feeds', label: 'arrows'
            on :left, :step, :left, help: 'the box that feeds this one', label: 'arrows'
            on :up, :step, :up, help: 'the box above', label: 'arrows'
            on :down, :step, :down, help: 'the box below', label: 'arrows'
            on :enter, :lens, help: 'the picked box large, and back', label: 'Enter'
            on 'n', :near, help: 'the picked box with its neighbors, or the whole map'
          end

          def initialize = super(:wiring, rate: 8, height: 20, width: 90, needs: [:inspect, :render], title: 'wiring', min_height: 6,
                                          description: "the inspected voice as modules that are plots: what each puts out while a copy plays the clip's note")

          def draw_body(c, s, state)
            src = s&.render_source
            return c.text_fit(0, 0, src ? src.note || 'no voice to copy' : 'nothing to draw (play a track: bg :bass, clip; design :bass)', c.w, :dim) unless src&.synth

            driver = (state[:driver] ||= PatchRender::Driver.new(worker: PatchRender.inline ? PatchRender::InlineWorker.new(WiringRender) : PatchRender::Worker.new(WiringRender)))
            driver.tick(src, s.knobs, s.inspector&.knobs || [].freeze)
            r = driver.shown
            r = nil if r && r.track != src.track
            return c.text_fit(0, 0, r&.error || 'listening...', c.w, r ? :warn : :dim) unless r&.snapshot

            follow(state, r, s.inspector&.selected)
            box = state[:box]
            show = state[:show]
            want = [r.snapshot.__id__, box, show].freeze
            worker = (state[:chart_worker] ||= ChartWorker.new)
            look = MB::Term::Themes.current
            cells = worker.draw(want, c.w, c.h, look, c.grid.class, src, wait: false) { Wiring.picture(r.snapshot, box, show, state, c.w, c.h) }
            cells ? c.grid.blit(cells, c.x, c.y) : c.text_fit(0, 0, 'drawing...', c.w, :dim)
          end

          # The Drawing of +snap+ with box +i+ picked, in +w+ x +h+ cells:
          # +show+ nil for the map where it fits, else :near or :lens.  Keeps
          # the map's boxes' places in +state+ for the up and down keys.
          def self.picture(snap, i, show, state, w, h)
            d = Plot::Wiring::Map.draw(snap, w, h, picked: i, less: true) if show.nil?
            state[:places] = [snap, d&.places].freeze
            return d if d && d.places[i] # (a picked box the map leaves out: its neighborhood)

            near = snap.near(i)
            d = Plot::Wiring::Map.draw(near, w, h, picked: near.parts.index { |p| p.equal?(snap.parts[i]) }) unless show == :lens
            d || Plot::Wiring::Lens.draw(snap, i, w, h)
          rescue StandardError => e
            Plot::Wiring::Canvas.new(w, h).tap { |g| g.text(0, 0, "can't draw it: #{e.class}: #{e.message.lines.first}", :hot, w) }.drawing
          end

          # Picks the inspector's row when it changes, and keeps the box
          # through a new reading of the same voice.
          def follow(state, r, node)
            parts = r.snapshot.parts
            if node && state[:row] != [r.track, node.recipe_key]
              state[:row] = [r.track, node.recipe_key].freeze
              found = node.recipe_key && parts.rindex { |p| p.key == node.recipe_key }
              state[:box] = found if found
            end
            state[:snapshot] = r.snapshot
            state[:box] = parts.length - 1 unless state[:box]&.between?(0, parts.length - 1)
          end

          def key_step(state, way)
            snap = state[:snapshot] or return 'nothing drawn yet'
            of, places = state[:places]
            places = nil unless of.equal?(snap) # (the map of the voice before)
            state[:box] = Plot::Wiring::View.neighbor(snap, state[:box], way, places)
            snap.parts[state[:box]].title
          end

          def key_lens(state)
            state[:show] = state[:show] == :lens ? nil : :lens
            nil
          end

          def key_near(state)
            state[:show] = state[:show] == :near ? nil : :near
            nil
          end
        end
      end
    end
  end
end

module MB
  module Sound
    class Session
      class Container
        # A voice's list run by the voice's plan (a trial: Run.fused).
        #
        # A voice runs what it holds from Ruby (Run#run_held).  Once everything
        # on its list is in step with it, and one region reads all its knobs
        # here, it asks for that region's program with the list in it
        # (Plan::Region#with_steps), made where plans are rebuilt.  From the
        # next piece on the program runs the list, and the voice only counts
        # its frames.  The one rule for what happens meanwhile: whoever asks in
        # Ruby gets Ruby (#from_ruby), and once the list is another, the next
        # piece runs from Ruby.
        class Fused
          # The region, the list's key when it was made (Voice#steps_key), its
          # Sources in order, and the VoiceKnobs moved.
          attr_reader :region, :key, :sources, :knobs, :timed

          def initialize(voice, region, key, sources, readers)
            @region = region
            @key = key
            @sources = sources
            @here = readers.to_h { |r| [r, voice.knob_here(r.knob)] }.compare_by_identity
            @knobs = @here.values.uniq(&:__id__)
            @knobs.each { |k| k.placed.each { |x| @knobs << x.amount if x.amount.is_a?(VoiceKnob) && !@knobs.include?(x.amount) } }
            @timed = sources.select(&:timeline?)
            nodes = (@knobs + sources + sources.flat_map(&:graph)).uniq(&:__id__).select { |n| Fused.step?(n) }
            @voice = voice
            @steps = region.with_steps(self, nodes)
          end

          def self.step?(n)
            return true if n.is_a?(Source) || n.is_a?(VoiceKnob)
            n.is_a?(Plan::Describing) && n.is_a?(GraphNode) && !Plan.observed?(n) && n.plan_unsupported_reason.nil?
          end

          def made? = !@steps.nil?

          # Puts the program beside the region's own.
          def land = @region.take_steps(@steps)

          # What the region's program reads for +node+: for a reader of one of
          # the knobs, the voice's.
          def node_here(node) = @here[node] || node

          def plan_dropped = @voice.plan_dropped(self)

          # They all ran up to frame +frame+.
          def at_frame(frame)
            @sources.each { |s| s.at_frame(frame) }
            @knobs.each { |k| k.at_frame(frame) }
          end

          # Making one where plans are rebuilt (Plan::Deferral takes it as a
          # Plan::Rebuild).
          class Job
            attr_reader :deferral, :seconds, :error, :fused
            attr_accessor :later

            def initialize(voice, deferral)
              @voice = voice
              @deferral = deferral
              @cancelled = false
            end

            def installation = @voice
            def batch_key = @voice.synth
            def cancel = @cancelled = true
            def cancelled? = @cancelled

            def run(slicer = nil, _cores = nil)
              slicer&.call
              @fused = @voice.fuse # (the list as it is now: it may be another than when asked)
            rescue StandardError => e
              @error = e
            end
          end
        end

        class Voice
          attr_reader :fused

          # True while the voice's plan runs its list for the piece that plays.
          def by_plan? = @by_plan

          # Someone reads what is held here in Ruby: this piece runs from Ruby.
          def from_ruby
            return unless @by_plan
            @by_plan = @fused.region.by_steps = false
            @fused.at_frame(@frame_here)
            run_held(@frame_here, @next_here - @frame_here)
          end

          # The plan met what it can't do (the end of a source): from Ruby,
          # until the list or the timeline is another.
          def plan_dropped(fused)
            from_ruby
            @fused = nil if @fused.equal?(fused)
          end

          # A program with the list as it is now in it (a Fused), or nil.
          def fuse
            return unless can_go_over?
            readers = @readers.select { |r| !r.by_name? && !r.knob.wires_in(self).empty? }
            region = Plan.holding_region(readers[0])
            return unless region&.settled? && readers.all? { |r| region.member?(r) && r.sample_rate.to_f == sample_rate.to_f }
            Fused.new(self, region, steps_key, @running, readers)
          end

          # Takes the program +job+ made (Plan::Deferral#apply).
          def adopt(job)
            return false unless job.equal?(@job)
            @job = nil
            if job.error
              # (once a list: it goes on from Ruby)
              warn "Session: no plan for what a voice holds: #{job.error.class}: #{job.error.message}"
              return false
            end
            f = job.fused
            # (the list may be another by now, or have rested)
            return false if f && !f.made?
            unless f&.region&.settled? && can_go_over? && f.key == steps_key
              @asked = nil
              return false
            end
            f.land
            @fused = f
            true
          end

          private

          # True if the plan runs the list for the next +count+ frames.
          def by_plan(_count)
            f = @fused
            if @running_version != Run.wire_changes
              running
              return leave_plan unless steps_key == f.key
            end
            return leave_plan unless f.region.steps_current?
            f.timed.each(&:follow_seek) unless f.timed.empty?
            @by_plan = f.region.by_steps = true
          end

          # The list or the region is another: from Ruby until there is a program
          # for it.
          def leave_plan
            @fused.at_frame(@frame_here)
            @fused.region.by_steps = false
            @fused = @asked = nil
            @by_plan = false
          end

          # Asks for a program with the list in it, once a list, when it can go
          # on from here.
          def ask_for_plan
            return if @job&.cancelled? == false || @held.nil?
            now = [@running_version, @session_here&.generation_here]
            return if @asked == now || !can_go_over?
            readers = @readers.reject { |r| r.knob.wires_in(self).empty? }
            region = Plan.holding_region(readers[0])
            # (read by two regions, by name, or at another rate: from Ruby)
            return @asked = now unless readers.none?(&:by_name?) && readers.all? { |r| Plan.holding_region(r).equal?(region) && r.sample_rate.to_f == sample_rate.to_f }
            return unless region&.settled?
            @asked = now
            d = Plan.deferral
            @job = Fused::Job.new(self, d)
            return d.submit(@job) if d
            @job.run
            adopt(@job)
          end

          # True if a program can go on from where the list is.
          def can_go_over?
            running if @running_version != Run.wire_changes
            !@running.empty? && @running.all? { |s| s.in_step?(@next_here) } && @placed.each_value.all?(&:settled?)
          end

          # What a program is made of: another list, another key.
          def steps_key
            seen = {}
            add = ->(k) {
              next if seen[k.__id__]
              seen[k.__id__] = [k.spec.__id__, k.wires_in(self).map { |w| [w.__id__, w.on?] }]
              k.wires_in(self).each { |w| add.(w.amount) if w.amount.is_a?(GraphNode::Knob) }
            }
            @readers.each { |r| add.(r.knob) unless r.knob.wires_in(self).empty? }
            seen
          end
        end
      end
    end
  end
end

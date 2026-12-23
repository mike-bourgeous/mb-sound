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
          attr_reader :region, :key, :sources, :knobs

          def initialize(voice, region, key, sources, readers)
            @region = region
            @recompiles = region.recompiles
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

          def by_plan? = @voice.fused.equal?(self) && @voice.by_plan?

          def plan_dropped = @voice.plan_dropped(self)

          # False once the region changes, or is another.
          def current?
            i = @region.installation
            @region.installed? && !@region.disabled && @recompiles == @region.recompiles && !i.stale_here? && i.job.nil?
          end

          def follow_seeks = @timed.empty? || @timed.each(&:follow_seek)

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

            def initialize(voice, deferral, args)
              @voice = voice
              @deferral = deferral
              @args = args
              @cancelled = false
            end

            def installation = @voice
            def batch_key = @voice.synth
            def cancel = @cancelled = true
            def cancelled? = @cancelled

            def run(slicer = nil, _cores = nil)
              slicer&.call
              @fused = Fused.new(@voice, *@args)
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
            @by_plan = false
            @fused.at_frame(@frame_here)
            run_held(@frame_here, @next_here - @frame_here)
          end

          # The plan met what it can't do (the end of a source): from Ruby,
          # until the list or the timeline is another.
          def plan_dropped(fused)
            from_ruby
            @fused = nil if @fused.equal?(fused)
          end

          # Takes the program +job+ made (Plan::Deferral#apply).
          def adopt(job)
            return false unless job.equal?(@job)
            @job = nil
            warn "#{self.class}: #{job.error.full_message}" if job.error && $VERBOSE
            f = job.fused
            return false unless f&.made? && f.current?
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
              return @fused = @by_plan = nil unless steps_key == f.key
            end
            return @fused = @asked = @by_plan = nil unless f.current?
            f.follow_seeks
            @by_plan = true
          end

          # Asks for a program with the list in it, once a list, when it can go
          # on from here.
          def ask_for_plan
            return if @job&.cancelled? == false || @held.nil?
            now = [@running_version, @session_here&.generation_here]
            return if @asked == now || @running.empty? || @running.any? { |s| !s.in_step?(@next_here) }
            readers = @readers.select { |r| !r.by_name? && !r.knob.wires_in(self).empty? }
            return if @placed.each_value.any? { |x| !x.settled? }
            @asked = now
            region = Plan.holding_region(readers[0]) or return @asked = nil
            return unless readers.all? { |r| region.member?(r) && r.sample_rate.to_f == sample_rate.to_f }
            return @asked = nil if region.installation.stale_here? || region.installation.job || region.recompile_requested?
            d = Plan.deferral
            @job = Fused::Job.new(self, d, [region, steps_key, @running, readers])
            return d.submit(@job) if d
            @job.run
            adopt(@job)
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

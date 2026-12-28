module MB
  module Sound
    module GraphNode
      # Methods for connecting graph nodes to inputs, branches, other nodes,
      # and custom processing blocks.  Included in GraphNode.
      module RoutingMethods
        # Returns an input object (GraphNodeInput) whose #read samples this
        # node.
        #
        # See MB::Sound::GraphNode::GraphNodeArrayMixin#as_input for a method of
        # combining multiple nodes into a readable input.
        def as_input(num_channels = 1, buffer_size: nil)
          MB::Sound::GraphNodeInput.new(self, channels: num_channels, buffer_size: buffer_size)
        end

        # Returns +n+ (default 2) fan-out readers for creating branching signal
        # graphs.  This is useful because the #sample method can only be called
        # once per frame because it updates the internal state of signal nodes.
        # Each fan-out reader gets a copy of the input buffer, so downstream
        # nodes can call #sample (once per cycle!) on their branch of the tee and
        # modify the resulting buffer without affecting parallel branches of the
        # graph.
        #
        # Note that teeing should not be necessary in most cases, as most graph
        # nodes will call #get_sampler to get an implicit tee now.
        #
        # Example (for bin/sound.rb):
        #     # AM and tremolo added together for some reason
        #     a, b = 120.hz.tee ; nil
        #     c = a * 150.hz.at(0.5..1) + b * 0.5.hz.at(0.25..1) ; nil
        #     play c
        def tee(n = 2)
          Tee.new(get_sampler, n).branches
        end

        # The rate a reader of this node has: its own, or where a container took it
        # (`.oversample`) the rate outside that, where a line typed later plays.
        private def reader_rate = @internal_tee&.container&.outer_rate || sample_rate

        # Creates and returns a tee branch from this node.  This is used by
        # consumers of upstream graph nodes like Tone, SampleWrapper, etc. to
        # allow implicit branching of node outputs.
        #
        # If you need to call this outside of mb-sound internal code or your own
        # custom GraphNode implementations, that's _probably_ a bug in mb-sound.
        def get_sampler
          # TODO: maybe rename to #get_branch to match Tee's naming??
          # TODO: find and fix places where branches get abandoned (e.g.
          # bin/flanger.rb) instead of ignoring late readers in
          # circular_buffer.rb
          @internal_tee ||= Tee.new(self, 0)
          @internal_tee.add_branch
        end

        # Puts a tween on a clock: tempo, ratio, seconds, or name.
        # (See Sequence::Clocked.)
        #
        # It takes what a clip's `clocked` takes; nil is back on the song.  A
        # length of seconds (and a clock that is one) is from the first value to
        # the last, or all of a loop.  A clock keeps its own time: a seek leaves
        # it alone.  Returns a new tween, and leaves this one as it was.  Only a
        # tween (MB::Sound#tween, Clip#tween) takes a clock this way; `bg`,
        # `track`, and scenes take `clock:` for all the clips of a graph.
        #
        # Example (bin/sound.rb):
        #     knob :flow, 1.0, range: 0.25..4
        #     clock :tide, 20.seconds, speed: :flow
        #     bg :pad, 110.hz.saw.at(-16.db).lp4(tween([200.hz, 3000.hz], 8.bars, loop: 16.bars).clocked(:tide))
        #     bg :rise, 55.hz.saw.at(-16.db).lp4(tween([200.hz, 3000.hz], 4.bars).clocked(3/2r))  # there in 4 bars of a tempo half as fast again
        def clocked(clock)
          unless is_a?(Sequence::Tween)
            raise ArgumentError, "clocked puts a clip or a tween on a clock (tween([0, 1], 8.bars).clocked(#{RubyValue.text(clock) || ':tide'})); this is a #{self.class.name.split('::').last}.  For every clip in a graph: bg :x, graph, clock: #{RubyValue.text(clock) || ':tide'}"
          end
          on_clock(clock)
        end

        # Adds a Ruby block to a processing chain.  The block will be called with
        # a Numo::NArray containing samples to be modified.  Note that this can
        # be very slow compared to the built-in algorithms implemented in C.
        def proc(sources = {}, type_name: nil, &block)
          ProcNode.new(self, extra_sources: sources, sample_rate: reader_rate, type_name: type_name, &block)
        end

        # Marks this node's output as a length in samples (Length::Samples).
        # E.g. for a delay time that changes every sample:
        # `sig.delay(lfo.at(10..20).samples)`.
        def samples
          Length::Samples.new(self)
        end

        # Marks this node's output as a phase in cycles (a Phase).  Plain nodes
        # are already cycles where a method takes a phase, so this only
        # documents the unit: `110.hz.pm(330.hz.at(0..0.4).cycles)`.  Also
        # available as #cyc.
        def cycles
          Phase.new(self)
        end
        alias cyc cycles

        # Marks this node's output as a phase in radians (a Phase of this / 2
        # pi).  E.g. a modulator whose level is a PM index in radians:
        # `110.hz.pm(330.hz.at(2.4).radians)`.  Also available as #rad.  Not for
        # a knob or param over phases (`knob :i, (0.radians..6.radians).at(2.4
        # .radians)`), which gives cycles already: `110.hz.pm(mod, knob(:i))`.
        def radians
          Phase.radians(self)
        end
        alias rad radians

        # Marks this node's output as a length in seconds (Length::Seconds).
        # Plain nodes are already seconds where a method counts in seconds.
        def seconds
          Length::Seconds.new(self)
        end

        # Marks this node's output as a number of bars, read live (an LFO rate).
        # A Sequence::NodeDuration of 1.bar (of the current transport) times
        # this node: a tempo LFO rate (`v.lfo(lfo_bars.bars)`) or tempo pitch
        # (`lfo_bars.bars.hz`) that follows a param, knob, or other node
        # while playing, with no phase jump, and plays like the Duration
        # while the node holds still.  Graph export prints `lfo_bars.bars`.
        def bars
          Sequence::NodeDuration.new(self, 1.bar, :bars)
        end

        # Plays +sources+ (other graph nodes) after this node runs out of data.
        # This node (or its inputs) must have a finite length of audio data
        # available (e.g. a sound file).
        #
        # A library effect given here is an error naming #then (ux-friction-9:
        # the maintainer's `master { it.reverb(:space).and_then(L.fx.barberpole) }`
        # printed a backtrace from deep in NodeSequence).
        def and_then(*sources)
          if sources.empty?
            raise ArgumentError, 'and_then plays sources after this node ends: sig.and_then(other_sound) ' \
                                 '(sig.and_then(MB::Sound.silence(2)) adds two seconds for tails); an effect goes on with then: sig.then(&L.fx.hall)'
          end
          sources.each do |s|
            if s.is_a?(Library::Entry)
              how = %i[effect master].include?(s.kind) ? "to run this signal through #{s.head_path}: sig.then(&#{s.head_path})" : "#{s.head_path} is a library #{s.kind}"
              raise ArgumentError, "and_then plays graph nodes after this node ends, not library entries; #{how}"
            end
            next if s.is_a?(Numo::NArray) || s.is_a?(Array) || s.respond_to?(:get_sampler)
            raise ArgumentError, "and_then plays graph nodes (or sound arrays) after this node ends (got #{s.class})"
          end
          MB::Sound::GraphNode::NodeSequence.new([self, *sources])
        end

        # Returns a node that plays this node for +length+ (seconds, or a
        # musical Duration like `2.bars` that follows the tempo), then ends,
        # cutting it off (see TimeLimit).  Oscillators play forever, so this
        # gives a sound a fixed length; for a musical ending, multiply by an
        # envelope instead (see #adsr).
        #
        # Example (bin/sound.rb):
        #     play 220.hz.saw.at(-6.db).until(2)
        #     bg 220.hz.saw.at(-6.db).until(2.bars)
        #
        # Alias #for (`220.hz.saw.for(2.bars)`); recipes and graph documents
        # print the official name, #until (Recipe.official_name).
        def until(length)
          MB::Sound::GraphNode::TimeLimit.new(self, length)
        end
        alias for until

        # A gate that is 1 while this node makes sound (GraphNode::Sounding).
        # It is 1 above -90 dB, stays open for +hold+ after the node falls
        # silent, then fades to 0 over +fade+ (seconds or Lengths); it starts
        # closed and ends after this node ends, once its fade is done, so
        # whatever it gates ends with the sound.  The same at any buffer size.
        #
        # Example (bin/sound.rb): a hiss that runs only while the music does
        #     tune = 220.hz.triangle.at(-12.db) * adsr(0.01, 0.4, 0, 0.1, hold: 1)
        #     play tune + noise(:pink).at(-40.db) * tune.sounding(hold: 0.5, fade: 0.3)
        def sounding(hold: 1, fade: 0.5)
          MB::Sound::GraphNode::Sounding.new(self, hold: hold, fade: fade)
        end

        # Plays this node, then silence forever so effects ring out (Ringdown).
        # On a multichannel node, each channel gets its own Ringdown.
        def ringdown
          MB::Sound::GraphNode::Ringdown.new(self)
        end

        # Concatenates +times+ calls of #sample(+count+) into one array.
        def multi_sample(count, times)
          raise "Count must be a positive Integer (got #{count.inspect})" unless count.is_a?(Integer) && count > 0
          raise "Times must be a positive Integer (got #{count.inspect})" unless times.is_a?(Integer) && times > 0

          ret = nil
          endidx = 0

          times.times do
            idx = endidx

            d = sample(count)
            break if d.nil? || d.empty?

            ret ||= d.class.zeros(count * times)

            endidx = idx + d.length
            ret[idx...endidx] = d
          end

          ret[0...endidx] if ret
        end

        # Appends a BufferAdapter that samples this node in +length+ chunks.
        # When downstream nodes sample the adapter, the adapter will sample the
        # upstream node in +length+-sized chunks.  This allows running a node
        # graph with a shorter internal buffer size than the sound card input or
        # output buffer size, for example.  Plain numbers are samples; other
        # lengths (e.g. `5.ms`) are rounded to samples at this node's rate.
        def with_buffer(length)
          length = MB::Sound::Length.samples(length, sample_rate: reader_rate).round if length.is_a?(MB::Sound::Length)
          MB::Sound::GraphNode::BufferAdapter.new(upstream: self, upstream_count: length)
        end
      end
    end
  end
end

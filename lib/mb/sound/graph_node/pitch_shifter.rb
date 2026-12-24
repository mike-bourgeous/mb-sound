module MB
  module Sound
    module GraphNode
      # A pitch shifter: every frequency times the same ratio, the length
      # unchanged, so chords stay in tune (#freq_shift adds Hz instead, and
      # they don't).  Made by GraphNode#pitch_shift.  This is mode :splice; for
      # :spectral and :voice see SpectralLink.
      #
      # One delay tap reads the input at the speed of the shift.  Reading
      # faster (up) it runs out of input, reading slower (down) it falls
      # behind; there it jumps by the lag, up to +window+, whose waveform
      # matches best, and crossfades; it takes a good match a little before it
      # has to, so a change of note finds it with room to spare.  So a note keeps its exact pitch between
      # jumps, a steady tone splices without a seam, and a chord's splices
      # are as good as the best common period within the window.  Formants
      # move with the pitch.
      #
      # What stays true:
      # - You hear the interval given, at every note and at any size of buffer.
      # - An attack plays once, #latency samples (LATE) after it came in, at
      #   any shift, moving or not: just before it is due the tap jumps to
      #   where it plays on time.  A roll's hits keep apart down to 20 ms, and a
      #   flam's; a clap's bursts, closer still, play as one sound, stretched.
      #   But copies of one sample less than 42 ms apart (55 for a kick or tom;
      #   1/32 notes are 54 at 140 bpm) are heard as the low tone they also are,
      #   and smear: a bass must never keep its old pitch.
      #   A hat over a louder sound may lie up to 3 ms off, where the louder
      #   sound matches; there, hits closer than about 50 ms can be missed
      #   (under a loud saw bass, some further apart, so shift drums and bass
      #   apart), and going up a scrap of a hat may come again.
      #   A hit that hardly stands out over the last one's ring (an 808 kick on
      #   1/8 notes) isn't heard as one.  Sounds without an attack trail the
      #   input by up to a window.
      # - Every channel jumps together, so a stereo image holds still.
      # - Resting at 0, the output is the input #latency samples later, sample
      #   for sample (the tap goes home within REST_MAX).
      # - +mix+ crossfades with the input delayed by #latency, so hits line up
      #   and 0 semitones sounds the same at any mix.
      # - A crossfade adds at most 3 dB (where the two places don't match), on
      #   top of the little that reading between samples adds to a peak.
      #
      # One node per channel; the nodes of a bundle share a Link, which runs
      # the kernel for all of them.  Kernel: FastDelay.pitch_shift
      # (mb_pitch_shift.h), Ruby mirror RubyKernel.  See
      # design/notes/pitch_shift.md.
      class PitchShifter
        include GraphNode
        include SampleRateHelper
        # (its rings hold the last window of sound; the state moves to a
        # rebuilt shifter with the link: #carry_adopt)
        node_traits memory: :long, idle_check: :sleep_ready?, carry: :adopt

        # The largest shift either way, in semitones (the sinc that reads the
        # input keeps out aliases up to 4 times the speed).
        LIMIT = 24.0

        # How far a jump may reach, in seconds, unless given, and the range
        # of +window:+.
        WINDOW = 0.05
        WINDOWS = (0.01..0.1)

        # The ways of shifting (+mode:+; see SpectralLink for the last two).
        MODES = %i[splice spectral voice].freeze

        # How long :spectral and :voice look at once, in seconds, unless given
        # (rounded to a power of two samples: 4096 at 48 kHz), and the range.
        SPECTRAL_WINDOW = 0.085
        SPECTRAL_WINDOWS = (0.04..0.2)

        # How far apart the envelope of a voice is taken, in Hz either way.
        VOICE_REACH = 250.0

        # How late an attack plays, in seconds.
        LATE = 0.012

        # The longest rest at 0 before the tap goes home, in seconds.
        REST_MAX = 0.25

        # The sample rates it can run at (384000: 48 kHz oversampled 8 times).
        RATES = (1000..400_000)

        # The kernel's state and settings, by index (enum mb_ps_state and
        # mb_ps_settings in mb_pitch_shift.h, where each is described).  A
        # state name with a size is a list, at its first value's index.
        STATE_SIZES = {
          n: 1, delay: 1, old: 1, fade: 1, fade_inc: 1, rho: 1, edge: 1, wide: 7, high: 7, high_held: 1, seen: 1, before: 1, steep: 1, leapt: 1, rises: 12, attack: 4, light: 4,
          waiting: 1, placed: 1, rest: 1, loud: 1, end: 1, jumps: 1, attacks: 1,
        }.freeze
        STATE = STATE_SIZES.keys.zip(STATE_SIZES.values.each_with_object([0]) { |n, at| at << at[-1] + n }).to_h.freeze
        SETTINGS = %i[
          window late xfade min_lag min_fade decimate template fine level_coeff grid fall apart one watch pulses dull bright alike wobble near pre
          hit_fade rest_time rest_max home_fade max_delay quiet early soon look long
        ].each_with_index.to_h.freeze

        # The same for the spectral modes' own (enum mb_ss_state and
        # mb_ss_settings in mb_spectral_shift.h).  The last states are lists.
        SPECTRAL_HITS = 8
        SPECTRAL_LISTS = %i[hits places left pres even].freeze
        SPECTRAL_STATE = %i[still last known far heard begun kind frame ratio before hit].each_with_index.to_h.then { |h| h.merge(SPECTRAL_LISTS.each_with_index.to_h { |name, i| [name, h.length + i * SPECTRAL_HITS] }) }.freeze
        SPECTRAL_SETTINGS = %i[size reach spread hop keep pre post].each_with_index.to_h.freeze

        include Declared
        param :semitones, -> { (-LIMIT..LIMIT).at(0.0) }, role: :pitch, place: 0, unit: 'st',
          description: 'Shift in semitones: up if positive, down if negative'
        param :mix, -> { (0.0..1.0).at(1.0) }, role: :mix, description: 'Crossfade from the input (0) to the shifted sound (1)'
        exempt :window, 'the size of its rings and frames, read once'
        exempt :mode, 'how it shifts, by its name in the call'
        exempt :index, 'its channel in its link'

        # The input (a sampler branch), and this node's channel in its link.
        attr_reader :input, :index

        # The kernel run shared by a bundle's nodes (Link).
        attr_reader :link

        # The jumps' reach, or the spectral modes' window, in seconds.
        attr_reader :window

        # How it shifts: one of MODES.
        attr_reader :mode

        # The shift and the mix: numbers, or the nodes read every sample.
        # Given a value, they say where it goes instead (Declared.reader_given).
        def semitones(*given) = given.empty? ? @semitones : Declared.reader_given(self, :semitones, given)
        def mix(*given) = given.empty? ? @mix : Declared.reader_given(self, :mix, given)

        # Shifters for +inputs+ (one node per channel), jumping together.
        def self.linked(inputs, semitones, window: nil, mix: 1.0, mode: :splice)
          nodes = inputs.each_with_index.map { |input, i| new(input, semitones, window: window, mix: mix, mode: mode, index: i) }
          link = Link.for(nodes)
          nodes.each { |n| n.join(link) }
        end

        # Returns +rate+ if a shifter can run at it, else raises.
        def self.check_rate(rate)
          return rate if RATES.cover?(rate)
          raise ArgumentError, "pitch_shift runs at #{RATES.begin} to #{RATES.end} samples a second (got #{rate}; inside .oversample, up to 8 times)"
        end

        # A shifter moving +input+ by +semitones+ (a number, an Interval, or a
        # node of semitones).  See .linked for more than one channel.
        def initialize(input, semitones, window: nil, mix: 1.0, mode: :splice, index: nil)
          raise ArgumentError, "pitch_shift mode: is #{MODES.map(&:inspect).join(', ')} (got #{mode.inspect})" unless MODES.include?(mode)
          raise ArgumentError, "pitch_shift needs a graph node to shift (got #{input.inspect})" unless input.respond_to?(:sample)

          @input = input.get_sampler
          @sample_rate = self.class.check_rate(@input.sample_rate).to_f
          @index = index || 0
          @mode = mode
          @window = self.class.window_seconds(window, mode)
          @semitones = setting(semitones, nil, "semitones from #{-LIMIT.to_i} to #{LIMIT.to_i} (7), an interval (7.st, -1.oct), or a node of semitones", -LIMIT..LIMIT)
          @mix = setting(mix, 'mix: ', '0 (the input) to 1 (the shifted sound), or a node', 0.0..1.0)
          @last = { semitones: 0.0, mix: 1.0 }
          @link = nil
          @node_type_name = 'PitchShifter'
          join(Link.for([self])) if index.nil?
        end

        # +value+ (seconds, a length, or nil for the usual) as +mode+'s window
        # in seconds.
        def self.window_seconds(value, mode = :splice)
          usual, range = mode == :splice ? [WINDOW, WINDOWS] : [SPECTRAL_WINDOW, SPECTRAL_WINDOWS]
          return usual if value.nil?
          value = GraphNode.build_setting(value) # (a param or knob: its number, read once)
          s = Length.seconds(value) if value.is_a?(Numeric) || value.is_a?(Length)
          return s.to_f if s.is_a?(Numeric) && s.real? && range.cover?(s)

          raise ArgumentError, "pitch_shift window: is #{range.begin} to #{range.end} seconds#{" in mode #{mode.inspect}" unless mode == :splice} (window: #{usual}, #{(usual * 1000).round}.ms; got #{value.inspect})"
        end

        # Called by .linked: the link running this node's channel.
        def join(link)
          @link = link
        end

        def sample(count)
          @link.sample(count, @index)
        end

        # How late an attack plays, in samples (GraphNode#blend delays its dry
        # side by this).
        def latency
          @link.latency
        end

        # NodeTraits' idle check: true when nothing the taps can still reach
        # is louder than -90 dB.
        def sleep_ready?
          @link.quiet?
        end

        # NodeTraits' adoption: true if +old+ is the same channel of a link
        # of as many channels with the same window and rate.
        def carry_fits?(old)
          old.class == self.class && old.index == @index && @link.fits?(old.link)
        end

        # Takes over shifter +old+'s sound (the first channel's node moves
        # the whole link's).
        def carry_adopt(old)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          @link.adopt(old.link) if @index == 0
        end

        # (the settings' last values, for a setting node that ended)
        ADOPT_IVARS = %i[@last].freeze

        def sample_rate=(rate)
          self.class.check_rate(rate)
          super
          @sample_rate = @sample_rate.to_f
          @link.rate_changed
          self
        end
        alias at_rate sample_rate=

        # Forgets everything that came in.
        def reset
          @link.reset
          self
        end

        def sources
          s = { input: @input }
          s[:semitones] = @semitones unless @semitones.is_a?(Float)
          s[:mix] = @mix unless @mix.is_a?(Float)
          s
        end

        def params
          {
            semitones: @semitones.is_a?(Float) ? @semitones : GraphNode.climb_tee_tree(@semitones),
            mix: @mix.is_a?(Float) ? @mix : GraphNode.climb_tee_tree(@mix),
          }
        end

        # #params with their declared ranges (see Traversable#param_info).
        def param_info
          params.to_h { |name, v| [name, Traversable.describe_param(v, param_range(name))] }.freeze
        end

        def param_range(name)
          declared[name]&.param&.range
        end

        def to_s
          st = @semitones.is_a?(Float) ? "#{'+' if @semitones > 0}#{MB::M.sigfigs(@semitones, 4)} st" : 'moving'
          mix = @mix.is_a?(Float) ? (@mix == 1 ? '' : ", mix #{MB::M.sigfigs(@mix, 3)}") : ', mix moving'
          "PitchShifter #{"#{@mode} " unless @mode == :splice}#{st}#{mix}, #{MB::M.sigfigs(@mode == :splice ? @window * 1000 : @link.window * 1000, 3)} ms window"
        end

        # Do not use directly: the +count+ samples of this channel's input,
        # or nil once it ended (Link).
        def read_input(count)
          data = @input.sample(count)
          return nil if data.nil? || data.empty?
          data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex) ? data.real : data
        end

        # Do not use directly: setting +name+ (:semitones or :mix) for +count+
        # samples: a number, or per-sample values.  A node that ends keeps its
        # last value, as the filters' do (Link).
        def read_setting(name, count)
          value = name == :mix ? @mix : @semitones
          return value if value.is_a?(Float)

          # (a knob at rest as the number it holds: Held)
          data = Held.read(value, count)
          return @last[name] = data.to_f if data.is_a?(Numeric)
          return @last[name] if data.nil? || data.empty?
          data = data.real if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
          @last[name] = data[-1].to_f
          return data if data.length == count
          return data[0...count] if data.length > count

          padded = Numo::SFloat.new(count).fill(@last[name])
          padded[0...data.length] = data
          padded
        end

        private

        def setting(value, name, takes, range)
          value = value.to_semitones if value.is_a?(Interval)
          value = GraphNode.build_setting(value) unless value.respond_to?(:sample) || value.is_a?(Numeric)
          written = value.is_a?(Pitch) && !value.is_a?(Tone) # (C4, a note)
          return value.get_sampler if !written && value.respond_to?(:sample) && !value.is_a?(Array)
          return value.to_f if value.is_a?(Numeric) && value.real? && range.cover?(value.to_f)

          hint = if written then '; a shift is an interval, not a note: pitch_shift(7) is a fifth up'
                 elsif range.end == LIMIT && value.is_a?(Numeric) && value.real? then '; for more, shift twice: pitch_shift(24).pitch_shift(12)'
                 end
          raise ArgumentError, "pitch_shift takes #{name}#{takes} (got #{written ? value : value.inspect})#{hint}"
        end

        # Runs the kernel for the nodes of one bundle: the first node read in
        # a frame reads every channel's input and settings and shifts them
        # all; each node then hands out its own channel.
        class Link
          # How late an attack plays, in samples.
          attr_reader :latency

          # The nodes, one per channel.
          attr_reader :nodes

          # The link for +nodes+, by their mode.
          def self.for(nodes) = (nodes[0].mode == :splice ? Link : SpectralLink).new(nodes)

          def initialize(nodes)
            @nodes = nodes
            @taken = Array.new(nodes.length, true)
            @ins = Array.new(nodes.length)
            @buffers = [nil, nil]
            @flip = 0
            @outs = nil
            @valid = 0
            configure
            reset
          end

          # Works out the settings for the nodes' rate and window.
          def configure
            rate = @nodes[0].sample_rate.to_f
            window = splice_window * rate
            late = (LATE * rate).round
            decimate = [(rate / 12000.0).round, 1].max
            fine = (0.008 * rate / 4).ceil * 4
            grid = [(0.002 * rate).round, 1].max
            near = 0.003 * rate
            pulses = 0.084 * rate
            dull = 0.110 * rate
            alike = (0.003 * rate / 8).ceil * 8
            wobble = (0.0035 * rate).round
            watch = (0.0015 * rate).round
            guard = (DelayLine::SINC_HALF * DelayLine::SINC_MAX_RATE).ceil + 2
            xfade = [0.008, 0.2 * splice_window].min * rate
            long = (0.036 * rate / decimate / 4).ceil * 4 # (a period of 28 Hz)
            template = (0.012 * rate / decimate).round.clamp(4, 1024)
            # (past the longest delay a jump starts from: what a crossfade
            # falls further behind, or the last of an ended sound played at a
            # quarter of the speed; and an attack's place at the fastest shift)
            max_delay = ([window + guard, 4.0 * (late + near)].max + 2 * xfade + guard + 3.5 * late).ceil
            values = {
              window: window, late: late, xfade: xfade, min_lag: 0.002 * rate, min_fade: [0.001 * rate, 1.0].max,
              decimate: decimate, template: template, fine: fine,
              level_coeff: [1.0 / (0.001 * rate), 1.0].min, grid: grid, fall: Math.exp(-grid / (0.018 * rate)), apart: 0.008 * rate, one: 0.0125 * rate, watch: watch, pulses: pulses, dull: dull, bright: (2.0 * Math::PI * 500 / rate)**2, alike: alike, wobble: wobble,
              near: near, pre: 0.001 * rate, hit_fade: 0.003 * rate,
              rest_time: (0.020 * rate).round, rest_max: (REST_MAX * rate).round, home_fade: 0.030 * rate, max_delay: max_delay, quiet: QuietRun::QUIET_LOUD,
              early: 0.4 * window, soon: 0.1 * rate, look: (0.0015 * rate).round, long: long,
            }
            @settings = Numo::DFloat[*SETTINGS.each_key.map { |k| values.fetch(k).to_f }]
            taps = 6 * decimate
            fir = Array.new(taps) { |i| 0.5 - 0.5 * Math.cos(2.0 * Math::PI * (i + 0.5) / taps) }
            sum = fir.sum
            @fir = Numo::DFloat[*fir.map { |v| v / sum }]
            @latency = late
            @ring_size = 1 << [max_delay + [fine, template * decimate].max + guard + taps, dull.ceil + alike + 2 * wobble + watch + guard + 4].max.bit_length
            @copy_size = 1 << (max_delay / decimate + [template, long].max + 4).bit_length
          end

          # Forgets everything that came in.
          def reset
            @ring = Numo::SFloat.zeros(@nodes.length * @ring_size)
            @copy = Numo::SFloat.zeros((@nodes.length + 1) * @copy_size)
            @state = Numo::DFloat.zeros(STATE_SIZES.values.sum)
            { delay: @latency, old: @latency, fade: 1.0, seen: -1.0, rises: -1.0, attack: -1.0, loud: -1.0, end: -1.0 }.each { |name, v|
              STATE_SIZES[name].times { |i| @state[STATE[name] + i] = v.to_f }
            }
            @done = false
          end

          def rate_changed
            configure
            reset
          end

          # Channel +index+'s next +count+ samples.
          def sample(count, index)
            run(count) if @taken[index]
            @taken[index] = true
            return nil if @valid == 0
            out = @outs[index]
            @valid < out.length ? out[0...@valid] : out
          end

          # A state value by name (a list's first; for specs and measurements).
          def [](name)
            @state[STATE.fetch(name)]
          end

          # True if nothing the taps can still reach is louder than silence.
          def quiet?
            self[:n] - self[:loud] > @settings[SETTINGS[:max_delay]] + DelayLine::MARGIN
          end

          def fits?(other)
            other.class == self.class && other.nodes.length == @nodes.length && other.settings == settings
          end

          # Swaps sound and state with link +other+.
          def adopt(other)
            NodeTraits.swap_ivars(self, other, self.class::ADOPT_IVARS)
          end

          ADOPT_IVARS = %i[@ring @copy @state @done].freeze

          protected

          attr_reader :settings

          private

          def run(count)
            i = 0
            while i < @taken.length
              @taken[i] = false
              i += 1
            end
            return @valid = 0 if @done

            n = read_inputs(count)
            first = @nodes[0]
            amount = first.read_setting(:semitones, n)
            mix = first.read_setting(:mix, n)
            # (every channel's node reads its own branch of the same settings,
            # so they stay together)
            i = 1
            while i < @nodes.length
              node = @nodes[i]
              node.read_setting(:semitones, n)
              node.read_setting(:mix, n)
              i += 1
            end

            @outs = next_buffers(n)
            @valid = shift(amount, mix)
            @done = @valid < n
          end

          def shift(amount, mix)
            Kernels.pitch_shift(@outs, @ins, amount, mix, @ring, @copy, @state, @settings, @fir, DelayLine::SINC_KERNEL)
          end

          # The jumps' reach in seconds.
          def splice_window = @nodes[0].window

          # Reads every channel's input into @ins (nil: silence) and returns
          # the block's length.  Once every channel ended, silence goes in
          # until the taps have played what came in before.
          def read_inputs(count)
            return count if self[:end] >= 0

            longest = 0
            i = 0
            while i < @nodes.length
              data = @nodes[i].read_input(count)
              @ins[i] = data
              longest = data.length if data && data.length > longest
              i += 1
            end
            longest = count if longest > count

            i = 0
            while i < @ins.length
              data = @ins[i]
              if data && data.length != longest
                @ins[i] = data.length > longest ? data[0...longest] : padded(data, longest)
              end
              i += 1
            end
            return longest if longest > 0

            @state[STATE[:end]] = self[:n]
            @ins.fill(nil)
            count
          end

          def padded(data, length)
            out = Numo::SFloat.zeros(length)
            out[0...data.length] = data
            out
          end

          # Output buffers from two sets in turn, so a Tee still sharing a
          # channel's last buffer never sees it change (Dynamics::Framed).
          def next_buffers(n)
            @flip = 1 - @flip
            set = @buffers[@flip]
            return set if set && set[0].length == n
            @buffers[@flip] = Array.new(@nodes.length) { Numo::SFloat.zeros(n) }
          end
        end

        # Runs the spectral kernel: modes :spectral and :voice.  It looks at the
        # last window of input eight times a window, moves each partial (with what
        # lies around it) to its new pitch, and plays the newer half of what
        # comes out, so the sound is a little over half a window late (51 ms).  :voice also puts
        # the spectrum's envelope back where it was, so a vowel stays the vowel.
        # Attacks on their own (:spectral) are the input itself, resampled.  The
        # attack detector is the splicer's.
        class SpectralLink < Link
          def configure
            super
            rate = @nodes[0].sample_rate.to_f
            size = 1 << [Math.log2(@nodes[0].window * rate).round, 5].max
            reach = size / 2
            voice = @nodes[0].mode == :voice
            pre = voice ? 0.0 : [0.015 * rate, reach - 0.003 * rate].min.clamp(0.0, nil)
            spread = 3 * (reach / 16)
            values = { size: size, reach: reach, spread: spread, hop: reach / 4, keep: voice ? [(VOICE_REACH * size / rate).round, 1].max : 0, pre: pre, post: [0.025 * rate, 75.0 / 32 * (reach / 4)].max } # (until the frames from before a hit are gone)
            @spectral_settings = Numo::DFloat[*SPECTRAL_SETTINGS.each_key.map { |k| values.fetch(k).to_f }]
            @latency = reach + spread
            room = [@latency + 3 * pre + values[:post] + DelayLine::MARGIN, size + spread].max.ceil
            @ring_size = [@ring_size, 1 << room.bit_length].max
            @reach_back = room
            @sums_size = 1 << (reach + 1).bit_length
            @tables = self.class.tables(size, reach, values[:hop])
          end

          # The analysis window, which rises over most of +size+ samples and
          # falls over the last quarter; the synthesis window over the last
          # +reach+, so that the two together are a Hann window +hop+ samples
          # apart from the next; and the transform's cosines and sines.
          # (The same for every shifter with such frames, so made once.)
          def self.tables(size, reach, hop)
            (@tables ||= {})[[size, reach, hop]] ||= make_tables(size, reach, hop)
          end

          def self.make_tables(size, reach, hop)
            math = Numo::DFloat::Math
            hann = ->(at) { 0.5 - 0.5 * math.cos(at * Math::PI) }
            rise = size - reach / 2
            at = Numo::DFloat.new(size).seq + 0.5
            at[0...rise] = at[0...rise] / rise
            at[rise..] = (at[rise..] - rise) / (reach / 2) + 1.0
            weigh = hann.(at)**0.7
            play = hann.((Numo::DFloat.new(reach).seq + 0.5) * 2.0 / reach) / weigh[(size - reach)..] * (2.0 * hop / reach)
            turn = Numo::DFloat.new(size).seq * (2.0 * Math::PI / size)
            Numo::DFloat.hstack([weigh, play, math.cos(turn), math.sin(turn)]).freeze
          end

          def reset
            super
            channels = @nodes.length
            bins = @spectral_settings[0].to_i / 2 + 1
            @copy = nil # (it doesn't search)
            @sums = Numo::DFloat.zeros(channels * @sums_size)
            @turn = Numo::DFloat.zeros(bins * (1 + 2 * channels))
            @work = Room.new(Numo::DFloat.zeros(bins * (4 * channels + 5) + 6 * (bins - 1) + 5))
            @spectral_state = Numo::DFloat.zeros(SPECTRAL_STATE[:even] + SPECTRAL_HITS)
            @spectral_state[SPECTRAL_STATE[:hits]...SPECTRAL_STATE[:left]] = -1.0
            { still: 1e6, last: 1.0, begun: -1.0 }.each { |name, v| @spectral_state[SPECTRAL_STATE[name]] = v }
          end

          # The window in seconds, as rounded.
          def window = @spectral_settings[0] / @nodes[0].sample_rate

          # A frame the C kernel is working on.
          Room = Struct.new(:values)

          def quiet?
            self[:n] - self[:loud] > @reach_back + @latency + DelayLine::MARGIN
          end

          ADOPT_IVARS = %i[@ring @state @done @sums @turn @work @spectral_state].freeze

          protected

          def settings = [@settings, @spectral_settings]

          private

          def shift(amount, mix)
            Kernels.spectral_shift(@outs, @ins, amount, mix, @ring, @sums, @state, @settings, @spectral_state, @spectral_settings, @turn, @tables, @work, DelayLine::SINC_KERNEL)
          end

          def splice_window = WINDOW
        end
      end
    end
  end
end

require_relative 'pitch_shifter/ruby_kernel'
require_relative 'pitch_shifter/spectral_kernel'

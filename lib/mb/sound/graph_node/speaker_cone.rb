module MB
  module Sound
    module GraphNode
      # The moving part of a loudspeaker: a mass-spring model of the cone's
      # excursion driven by the input, with signal event detectors
      # (SignalEvents::Detector) on the cone's displacement and velocity
      # that turn its motion into the impulse trains and control signals a
      # damaged speaker's sounds are made from.  GraphNode#torn_woofer
      # builds the whole damaged speaker from it (TornWoofer: the driver's
      # tone and one damage voice per output, all library nodes); build your
      # own from the outputs:
      #
      #     c = SpeakerCone.new(55.hz.saw.lp4(300), drive: 1.5, flaps: [{ threshold: 0.2 }])
      #     play c.cone + c.flaps[0].ping(900, decay: 0.01) + c.pops.ping(220, decay: 0.03)
      #
      # The model, in units of the driver's xmax (x = 1 is full rated
      # travel): x'' = w^2 (Bl(x) drive input - k(x) x) - (w / q) d(x) x',
      # with w = 2 pi +fs+, a suspension that stiffens toward its limits,
      # k(x) = 1 + +stiffen+ x^2 (big bass compresses), a force factor that
      # falls as the voice coil leaves the magnet's gap, Bl(x) = 1 / (1 +
      # +bl+ x^2), and the electrical share of the damping following Bl^2
      # (DAMPING_ELECTRICAL), integrated per sample (semi-implicit Euler).
      # Below +fs+ the cone follows the input; above it, excursion falls 12
      # dB per octave.  Past +limit+ the cone hits its stop: it stays at the
      # limit and bounces back with +bounce+ of its speed.
      #
      # Intermodulation (how a woofer's bass motion distorts its highs):
      # the force factor makes the highs' level follow the excursion (they
      # dip on every big swing, twice per bass cycle: amplitude
      # modulation), and +doppler+ (samples of delay per xmax of travel;
      # about 1.7 for a 12 mm xmax at 48 kHz) moves the radiated sound's
      # source with the cone (phase modulation of the highs by the bass).
      #
      # Outputs (read together; every one delayed by #latency samples so
      # the events land at their true times):
      # - +cone+: the radiated sound, the cone's acceleration (flat above
      #   +fs+, falling 12 dB per octave below, with the resonance's bump),
      #   scaled to equal the input well above +fs+ (by the drive), with
      #   the Doppler shift;
      # - +excursion+: displacement in xmax units;
      # - +velocity+: velocity in xmax * 2 pi fs per second (1 for a sine at
      #   +fs+ swinging a full xmax);
      # - +wind+: air through holes, max(0, |velocity| -
      #   +wind_threshold+)^2, largest at mid-travel;
      # - +stop+: impulses where the cone hits its stop, height =
      #   tanh(impact speed);
      # - +pops+: impulses at every turnaround (a local extreme of the
      #   excursion, from the displacement detector) beyond +pop_start+ of
      #   the way to the stop: the surround snapping at the end of every
      #   big swing; height = the square root of how far past (0 at
      #   +pop_start+, 1 at the stop);
      # - +chuffs+: impulses at the fastest point of each swing (a local
      #   extreme of the velocity, from the velocity detector) faster than
      #   +chuff_threshold+, height = the excess speed (at most 1);
      # - +rub+: stick-slip impulses of a voice coil scraping its gap: one
      #   slip each time the coil travels one +winding+ (the wire pitch, in
      #   xmax units) past the contact (a ladder of level crossings of the
      #   excursion), so the slip rate follows the cone's speed over the
      #   winding pitch; height = the contact force, from +rub_floor+ (a
      #   coil that rubs everywhere) rising to 1 from +rub_start+ to the
      #   stop (nil +rub_start+ and 0 +rub_floor+: no rub);
      # - +screech+: stick-slip impulses of torn paper edges grinding: the
      #   flaps lag the cone by its acceleration, so the slip rate is
      #   +screech_rate+ per second per unit of acceleration (xmax * w^2),
      #   about flat across the notes above +fs+ (so every note screeches,
      #   not only the high ones); height = the acceleration^0.7;
      # - +flaps+: one impulse train per flap in +flaps+ (an Array of
      #   Hashes; FLAP_DEFAULTS): at each turnaround, a flap whose +slack+
      #   the swing since the last turn used up and whose +threshold+ the
      #   turnaround's acceleration exceeds slaps +delay+ seconds later with
      #   height +level+ * the excess acceleration ^ 0.6.
      #
      # Slip and flap heights vary by +jitter+ (seeded, counter-based, so
      # one seed renders the same).  Impulses are band-limited at
      # sub-sample times (SignalEvents::ImpulseRing) unless +impulses:+
      # :sample.  An event known later than the latency allows lands as
      # early as it can and is counted (#stats :late).  The same output at
      # any buffer size.  Ends +tail+ seconds after its input ends.
      class SpeakerCone
        include MultiOutput
        include SampleRateHelper
        # (the cone's motion, the detectors, the pending impulses)
        node_traits memory: :short, random: :blocks, fresh: 'the cone at rest and fresh detectors, as a speaker switched on again'

        # One output of a SpeakerCone.
        class Output
          include GraphNode
          include NodeOutput
          node_traits memory: :none

          # The output's name (:cone, :excursion, ... :flap0, ...).
          attr_reader :name

          def initialize(core, index, name)
            @owner = core
            @core = core
            @index = index
            @name = name
            @graph_node_name = "Speaker #{name}"
          end

          def sources
            { speaker_cone: @core }
          end

          def sample_rate
            @core.sample_rate
          end

          def sample(count)
            @core.internal_sample(@index, count)
          end

          def to_s
            "SpeakerCone #{@name}"
          end
        end

        # Forwards one detector's events to the cone.
        class Sink
          def initialize(cone, which)
            @cone = cone
            @which = which
          end

          def signal_event(kind, n, idx, t, value, amplitude, slope, accel)
            @cone.cone_event(@which, kind, n, t, value, accel)
          end
        end

        # How far (xmax units) the cone must come back from its stop before
        # reaching it again counts as a new hit (hysteresis: while the drive
        # holds it against the stop it rests there, with no new hits).
        REARM = 0.02

        # The share of the damping that is electrical (back EMF, following
        # Bl(x)^2); the rest is the suspension's own.
        DAMPING_ELECTRICAL = 0.85

        # The most screech slips per sample (a rate cap: a quarter of the
        # sample rate).
        MAX_SLIP_STEP = 0.25

        # Output names before the flaps.
        NAMES = %i[cone excursion velocity wind stop pops chuffs rub screech].freeze

        # The first impulse train's output index (stop).
        FIRST_TRAIN = 4

        # Flap settings and their defaults.
        FLAP_DEFAULTS = { slack: 0.05, threshold: 0.1, delay: 0.0008, level: 1.0, jitter: 0.2 }.freeze

        # The detectors (+events:+): :turns (the displacement's: flaps and
        # pops) and :speed (the velocity's: chuffs); a speaker that plays
        # none of their parts leaves them out (each costs about a quarter
        # of the cone's time).
        EVENTS = %i[turns speed].freeze

        # Seeded jitter values per stream (counter-based: the n-th event of
        # a stream reads entry n of its table).
        JITTER_TABLE = 4096

        attr_reader :input, :sources, :outputs, :fs, :q, :drive, :stiffen, :limit, :bounce, :bl, :doppler, :hysteresis,
          :flap_settings, :wind_threshold, :chuff_threshold, :pop_start, :rub_start, :rub_floor, :winding,
          :screech_rate, :jitter, :latency, :seed

        # See the class description.  +drive+ is a number or a node (read
        # per sample: an amplifier level that moves); +latency+ in seconds
        # (or a Length; raised to hold the Doppler shift's travel); +tail+
        # seconds after the input ends; +events+ the detectors to run
        # (EVENTS).
        def initialize(input, fs: 45, q: 0.7, drive: 1.0, stiffen: 0.4, limit: 1.8, bounce: 0.3, bl: 0.0, doppler: 0.0,
            hysteresis: 0.01, flaps: [], wind_threshold: 0.05, chuff_threshold: 0.3, pop_start: 0.3,
            rub_start: nil, rub_floor: 0.0, winding: 0.04, screech_rate: 0.0, jitter: 0.3,
            latency: 0.002, impulses: :bandlimited, tail: 0.25, events: EVENTS, seed: nil, sample_rate: nil)
          raise ArgumentError, "SpeakerCone input must be a graph node (got #{input.inspect})" unless input.respond_to?(:sample)
          raise ArgumentError, "SpeakerCone impulses: is :bandlimited or :sample (got #{impulses.inspect})" unless %i[bandlimited sample].include?(impulses)

          @input = input.get_sampler
          @sample_rate = (sample_rate || input.sample_rate).to_f
          @fs = positive(fs, :fs)
          @q = positive(q, :q)
          drive = GraphNode.build_setting(drive)
          if drive.respond_to?(:sample)
            @drive = drive
            @drive_input = drive.get_sampler
          else
            @drive = number(drive, :drive)
            @drive_input = nil
          end
          @stiffen = number(stiffen, :stiffen)
          @limit = positive(limit, :limit)
          @bounce = number(bounce, :bounce)
          @bl = number(bl, :bl)
          raise ArgumentError, "SpeakerCone bl must be >= 0 (got #{bl.inspect})" if @bl < 0
          @doppler = number(doppler, :doppler)
          @hysteresis = number(hysteresis, :hysteresis)
          @wind_threshold = number(wind_threshold, :wind_threshold)
          @chuff_threshold = number(chuff_threshold, :chuff_threshold)
          @pop_start = number(pop_start, :pop_start)
          raise ArgumentError, "SpeakerCone pop_start must be from 0 to 1 (got #{pop_start.inspect})" unless (0.0...1.0).cover?(@pop_start)
          @rub_start = rub_start.nil? ? nil : number(rub_start, :rub_start)
          @rub_floor = number(rub_floor, :rub_floor)
          @winding = positive(winding, :winding)
          @screech_rate = number(screech_rate, :screech_rate)
          raise ArgumentError, "SpeakerCone screech_rate must be >= 0 (got #{screech_rate.inspect})" if @screech_rate < 0
          @jitter = number(jitter, :jitter)
          @seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          dice = Generative::Dice.new(@seed)

          @flap_settings = Array(flaps).map.with_index { |f, i|
            raise ArgumentError, "Flap #{i} must be a Hash of #{FLAP_DEFAULTS.keys.inspect} (got #{f.inspect})" unless f.is_a?(Hash)
            bad = f.keys - FLAP_DEFAULTS.keys
            raise ArgumentError, "Flap #{i}: unknown settings #{bad.inspect} (known: #{FLAP_DEFAULTS.keys.inspect})" unless bad.empty?
            FLAP_DEFAULTS.merge(f).transform_values { |v| GraphNode.build_setting(v).to_f }.freeze
          }.freeze

          lat = Integer(Length.samples(latency, sample_rate: @sample_rate).round)
          raise ArgumentError, "SpeakerCone latency must be >= 0 (got #{latency.inspect})" if lat < 0
          # (the Doppler read reaches doppler * limit samples either side
          # of the latency, plus the cubic's two neighbors)
          lat = MB::M.max(lat, (@doppler.abs * @limit).ceil + 3) if @doppler != 0
          @latency = lat
          @impulse_mode = impulses
          events = Array(events)
          bad = events - EVENTS
          raise ArgumentError, "SpeakerCone events: names #{EVENTS.map(&:inspect).join(' and ')} (got #{bad.map(&:inspect).join(', ')})" unless bad.empty?
          @turn_events = events.include?(:turns)
          @speed_events = events.include?(:speed)
          @tail_samples = Integer(Length.samples(tail, sample_rate: @sample_rate).round)

          # Jitter tables (one per stream: flap heights and delays, rub,
          # screech heights and spacings)
          streams = 4 + 2 * @flap_settings.length
          @jit = Array.new(streams) { |s| dice[:jitter, s].rands(JITTER_TABLE).map { |u| 2.0 * u - 1.0 }.freeze }.freeze

          names = NAMES + @flap_settings.length.times.map { |i| :"flap#{i}" }
          @outputs = names.each_with_index.map { |n, i| Output.new(self, i, n) }.freeze
          @sources = (@drive_input ? { input: @input, drive: @drive_input } : { input: @input }).freeze
          @graph_node_name = 'SpeakerCone'

          @results = Array.new(@outputs.length)
          @read = Array.new(@outputs.length, -1)
          @frame = -1
          @count = 0
          @done = false
          @inbuf = nil
          @drivebuf = nil
          @last_drive = nil
          @drive_held = nil
          @xs = nil
          @vs = nil
          @outsets = nil
          @outbufs = nil
          @ring_cap = 1
          # (the Doppler read reaches back the latency plus its travel)
          @ring_cap <<= 1 while @ring_cap < 2 * @latency + 8
          @ring_mask = @ring_cap - 1
          reset_state
        end

        def sample_rate
          @sample_rate
        end

        # The radiated sound (see the class description).
        def cone = @outputs[0]
        # Displacement in xmax units.
        def excursion = @outputs[1]
        # Velocity (normalized; see the class description).
        def velocity = @outputs[2]
        # Air through the holes (velocity squared above a threshold).
        def wind = @outputs[3]
        # Impulses where the cone hits its stop.
        def stop = @outputs[4]
        # Impulses at big turnarounds: the surround popping.
        def pops = @outputs[5]
        # Impulses at fast mid-travel moments.
        def chuffs = @outputs[6]
        # Stick-slip impulses of the voice coil rubbing.
        def rub = @outputs[7]
        # Stick-slip impulses of torn edges grinding.
        def screech = @outputs[8]
        # One impulse train per flap.
        def flaps = @outputs[NAMES.length..]

        # Event counts so far (Hash: :turns, :flaps (per flap), :stops,
        # :pops, :chuffs, :rub, :screech slips, :late impulses).
        def stats
          {
            turns: @turns, flaps: @flap_counts.dup, stops: @stop_count, pops: @pop_count, chuffs: @chuff_count,
            rub: @rub_count, screech: @screech_count, late: @late,
          }
        end

        # Do not use directly: called by each Output.  The first output read
        # in a frame runs the model for every output.
        def internal_sample(index, count)
          if @read[index] == @frame || @frame < 0
            return nil if @done
            run(count)
          elsif count != @count
            raise ArgumentError, "SpeakerCone outputs must be read together with the same count (#{@outputs[index].name} asked #{count}, the frame is #{@count})"
          end
          @read[index] = @frame
          @results[index]
        end

        # Do not use directly: an event from the displacement (+which+ :x)
        # or velocity (:v) detector (see SignalEvents::Detector).
        def cone_event(which, kind, n, t, value, accel)
          return unless kind == :local_peak || kind == :local_trough
          lat = @latency
          if which == :x
            @turns += 1
            mag = value.abs
            ps = @pop_start * @limit
            if mag > ps
              # (a square-root ramp: every big swing pops, the biggest
              # not much louder)
              h = Math.sqrt((mag - ps) / (@limit - ps))
              place(@trains[1], n, t + lat, h > 1.2 ? 1.2 : h)
              @pop_count += 1
            end

            an = accel.abs / @w2
            swing = @dx.last_swing
            # (a while loop: each_with_index allocates per call)
            k = -1
            while (k += 1) < @flap_settings.length
              f = @flap_settings[k]
              next if swing < f[:slack]
              excess = an - f[:threshold]
              next if excess <= 0
              c = @flap_counts[k]
              jit = f[:jitter]
              h = f[:level] * (excess > 2.0 ? 2.0 : excess)**0.6 * (1.0 + jit * @jit[4 + 2 * k][c & (JITTER_TABLE - 1)])
              dl = f[:delay] * (1.0 + 0.5 * jit * @jit[5 + 2 * k][c & (JITTER_TABLE - 1)])
              place(@trains[5 + k], n, t + dl * @sample_rate + lat, h)
              @flap_counts[k] = c + 1
            end
          else
            excess = value.abs - @chuff_threshold
            if excess > 0
              place(@trains[2], n, t + lat, excess > 1.0 ? 1.0 : excess)
              @chuff_count += 1
            end
          end
        end

        def to_s
          "SpeakerCone fs #{MB::M.sigfigs(@fs, 3)} Hz, q #{MB::M.sigfigs(@q, 3)}, #{@flap_settings.length} flaps"
        end

        private

        def positive(v, name)
          v = GraphNode.build_setting(v)
          v = v.frequency if v.respond_to?(:frequency) && !v.is_a?(Numeric)
          raise ArgumentError, "SpeakerCone #{name} must be a positive number (got #{v.inspect})" unless v.is_a?(Numeric) && v.real? && v > 0
          v.to_f
        end

        def number(v, name)
          v = GraphNode.build_setting(v)
          raise ArgumentError, "SpeakerCone #{name} must be a real number (got #{v.inspect})" unless v.is_a?(Numeric) && v.real?
          v.to_f
        end

        def reset_state
          @w = 2.0 * Math::PI * @fs
          @w2 = @w * @w
          @x = 0.0
          @v = 0.0
          @away = true
          @n = 0
          @ended_at = nil
          @rub_level = @rub_start.nil? ? nil : (@rub_start / @winding).floor # (the winding the contact is on)
          @slip_phase = 0.0
          @slip_next = 1.0
          @rings = Array.new(4) { Array.new(@ring_cap, 0.0) } # (cone, excursion, velocity, wind histories)
          @dx = SignalEvents::Detector.new(Sink.new(self, :x), hysteresis: @hysteresis, sample_rate: @sample_rate, turns: true)
          @dv = SignalEvents::Detector.new(Sink.new(self, :v), hysteresis: 0.02, sample_rate: @sample_rate, turns: true)
          # stop, pops, chuffs, rub, screech, flaps...
          @trains = Array.new(5 + @flap_settings.length) { SignalEvents::ImpulseRing.new }
          @turns = 0
          @stop_count = 0
          @pop_count = 0
          @chuff_count = 0
          @rub_count = 0
          @screech_count = 0
          @late = 0
          @flap_counts = Array.new(@flap_settings.length, 0)
        end

        def buffers(count)
          return if @count == count && @xs
          @count = count
          @inbuf = Numo::SFloat.zeros(count)
          @drivebuf = @drive_input ? Numo::SFloat.zeros(count) : nil
          @xs = Array.new(count, 0.0)
          @vs = Array.new(count, 0.0)
          # (two sets, alternating by frame: a Tee sharing an output's last
          # buffer still holds it unchanged after another output started the
          # next frame; graph_nodes.md)
          @outsets = Array.new(2) { Array.new(@outputs.length) { Numo::SFloat.zeros(count) } }
        end

        # Reads +count+ samples of +src+ into +buf+ (zeros past its end);
        # returns how many it had.
        def read_into(src, buf, count)
          data = src.sample(count)
          got = data.nil? ? 0 : data.length
          got = count if got > count
          BufferHelper.zero(buf) if got < count
          if got > 0
            data = data.real if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
            unless Kernels.copy_range(buf, 0, data, 0, got)
              buf[0...got] = got == data.length ? data : data[0...got]
            end
          end
          got
        end

        def run(count)
          buffers(count)
          @frame += 1
          @outbufs = @outsets[@frame & 1]

          if @ended_at.nil?
            got = read_into(@input, @inbuf, count)
            @ended_at = @n + got if got < count
          else
            BufferHelper.zero(@inbuf)
          end
          if @drive_input
            got = read_into(@drive_input, @drivebuf, count)
            # (a drive that ends holds its last value)
            BufferHelper.fill(@drivebuf, got > 0 ? @drivebuf[got - 1] : @last_drive || 0.0, got, count) if got < count
            @last_drive = @drivebuf[count - 1]
            @drive_held = got >= count ? Held.exact_value(@drive_input) : nil # (a knob at rest: its number)
          end

          model(count)
          @dx.run(@xs, count) if @turn_events
          @dv.run(@vs, count) if @speed_events

          FIRST_TRAIN.upto(@outputs.length - 1) do |i|
            @trains[i - FIRST_TRAIN].render(@outbufs[i], count)
          end
          @outputs.length.times { |i| @results[i] = @outbufs[i] }

          @n += count
          @done = true if @ended_at && @n >= @ended_at + @latency + @tail_samples
        end

        # Places an impulse of height +h+ at output position +c+ (late
        # ones, known at input sample +n+, as early as they can land).
        def place(ring, n, c, h)
          if @impulse_mode == :bandlimited
            w = SignalEvents::ImpulseRing::HALF_WIDTH
            if c - w < n
              c = (n + w).to_f
              @late += 1
            end
            ring.add_sinc(c, h)
          else
            pos = c.ceil
            if pos < n
              pos = n
              @late += 1
            end
            ring.add_at(pos, h)
          end
        end

        # The excursion model, the stick-slip trains, and the continuous
        # outputs, per sample.
        def model(count)
          w = @w
          w2 = @w2
          damp = w / @q
          de = DAMPING_ELECTRICAL
          dm = 1.0 - de
          dt = 1.0 / @sample_rate
          drive = @drive_input ? @drive_held : @drive
          drivebuf = @drivebuf && Finite.clean(@drivebuf)
          stiff = @stiffen
          bl = @bl
          limit = @limit
          bounce = @bounce
          wth = @wind_threshold
          x = @x
          v = @v
          away = @away
          inbuf = Finite.clean(@inbuf) # (the model's floor and ceil take no NaN; see Finite)
          xs = @xs
          vs = @vs
          lat = @latency
          base = @n
          stop = @trains[0]

          # Rub
          rub_on = !@rub_level.nil? || @rub_floor > 0
          rs = @rub_start || limit
          rspan = limit - rs
          rspan = 1e-9 if rspan <= 0
          rfloor = @rub_floor
          pitch = @winding
          rlevel = @rub_level || (x / pitch).floor
          rub = @trains[3]
          jrub = @jit[0]

          # Screech
          srate = @screech_rate * dt
          sph = @slip_phase
          snext = @slip_next
          screech = @trains[4]
          jsh = @jit[1]
          jsp = @jit[2]
          jitter = @jitter
          jmask = JITTER_TABLE - 1

          # Delay rings (continuous outputs)
          rcone, rx, rv, rwind = @rings
          mask = @ring_mask
          dop = @doppler
          ocone = @outbufs[0]
          ox = @outbufs[1]
          ov = @outbufs[2]
          owind = @outbufs[3]

          i = 0
          while i < count
            d = drive || drivebuf[i]
            u = inbuf[i] * d
            b = bl > 0 ? 1.0 / (1.0 + bl * x * x) : 1.0
            a = w2 * (b * u - (1.0 + stiff * x * x) * x) - damp * (dm + de * b * b) * v
            v += a * dt
            xn = x + v * dt
            if xn > limit || xn < -limit
              side = xn > 0 ? limit : -limit
              if away
                # (the fraction of the step before the stop)
                frac = (side - x) / (xn - x)
                place(stop, base + i, base + i - 1 + frac + lat, Math.tanh((v / w).abs))
                @stop_count += 1
                v = -bounce * v
                away = false
              else
                v = 0.0 # (still against the stop: it rests there)
              end
              xn = side
            elsif !away && xn.abs < limit - REARM
              away = true
            end

            if rub_on
              lv = (xn / pitch).floor
              if lv != rlevel
                # One slip per winding crossed, at its interpolated time
                step = lv > rlevel ? 1 : -1
                while lv != rlevel
                  edge = (step > 0 ? rlevel + 1 : rlevel) * pitch
                  rlevel += step
                  ax = edge.abs
                  over = ax - rs
                  force = over > 0 ? rfloor + (1.0 - rfloor) * (over > rspan ? 1.0 : over / rspan) : rfloor
                  next unless force > 0
                  frac = xn == x ? 1.0 : (edge - x) / (xn - x)
                  c = @rub_count
                  place(rub, base + i, base + i - 1 + frac + lat, force * (1.0 + jitter * jrub[c & jmask]))
                  @rub_count = c + 1
                end
              end
            end

            an = (a / w2).abs
            if srate > 0
              step = srate * (an > 2.0 ? 2.0 : an)
              step = MAX_SLIP_STEP if step > MAX_SLIP_STEP
              if step > 0
                prev = sph
                sph += step
                if sph >= snext
                  frac = (snext - prev) / step
                  c = @screech_count
                  h = (an > 2.0 ? 2.0 : an)**0.7 * (1.0 + jitter * jsh[c & jmask])
                  place(screech, base + i, base + i - 1 + frac + lat, h)
                  @screech_count = c + 1
                  sph -= snext
                  snext = 1.0 + 0.5 * jitter * jsp[c & jmask]
                end
              end
            end

            x = xn
            vn = v / w
            xs[i] = x
            vs[i] = vn

            # Continuous outputs, delayed by the latency
            pos = base + i
            k = pos & mask
            rcone[k] = d == 0 ? 0.0 : a / (w2 * d)
            rx[k] = x
            rv[k] = vn
            av = vn.abs
            wd = av - wth
            rwind[k] = wd > 0 ? wd * wd : 0.0

            r = pos - lat
            kr = r & mask
            if r >= 0
              xd = rx[kr]
              ox[i] = xd
              ov[i] = rv[kr]
              owind[i] = rwind[kr]
              if dop == 0
                ocone[i] = rcone[kr]
              else
                # (the source moves with the cone: out toward the listener
                # is less delay)
                p = r + dop * xd
                p0 = p.floor
                f = p - p0
                y0 = p0 - 1 >= 0 ? rcone[(p0 - 1) & mask] : 0.0
                y1 = p0 >= 0 ? rcone[p0 & mask] : 0.0
                y2 = p0 + 1 >= 0 ? rcone[(p0 + 1) & mask] : 0.0
                y3 = p0 + 2 >= 0 ? rcone[(p0 + 2) & mask] : 0.0
                # (4-point cubic Hermite)
                c1 = 0.5 * (y2 - y0)
                c2 = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3
                c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
                ocone[i] = ((c3 * f + c2) * f + c1) * f + y1
              end
            else
              ocone[i] = 0.0
              ox[i] = 0.0
              ov[i] = 0.0
              owind[i] = 0.0
            end
            i += 1
          end
          @x = x
          @v = v
          @away = away
          @rub_level = rlevel if rub_on
          @slip_phase = sph
          @slip_next = snext
        end
      end
    end
  end
end

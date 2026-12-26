module MB
  module Sound
    module GraphNode
      # One channel of a sampler voice (see Sampler::Instrument#play and
      # design/notes/sampler.md): at every note-on (a sample of +trigger+
      # above 0, valued at the velocity) it picks the instrument's region for
      # the note +number+ and velocity and plays it from that exact sample,
      # pitched by key (root, keytrack, tune, +transpose+) and by +freq+ (a
      # node of Hz relative to the note's own frequency: bends and glides),
      # looping as the sample's loop mode says (+gate+ ends release loops),
      # with the sample's fades, reverse, and start offset (+start+: a 0..1
      # fraction read at each note-on), and +shift+ semitones higher (the
      # note's pitch mark, read at each note-on: chop hits).  The
      # instrument's split key, if any, plays the last region chromatically
      # above it.  A re-struck note fades out over
      # +declick+ samples under the new one.
      #
      # +choke+ (Notes#choke, for instruments with choke groups: SF2
      # exclusive classes, SFZ group/off_by; see Instrument#region) stops the
      # sounding note Envelope::CHOKE_TIME after a nonzero sample without a
      # note-on, fading it out linearly over that time when +choke_fade+ is
      # true (like Drums::ChokeGate; for instruments without an envelope,
      # whose envelope would fade it otherwise), so a choked voice falls
      # idle on the exact sample.  +choke_time+ (seconds) changes that time
      # (Instrument#play's +steal_fade+ length).
      #
      # +resume+ (the voice's Notes, whose #trigger is +trigger+): at a
      # content jump inside a note that sounded before it (a seek;
      # Notes#resumes?), the voice starts that note where an uninterrupted
      # run would be: its seconds since it started into its sample at the
      # note's speed then (a note-on on the same sample wins), forward loops
      # wrapped into the loop.  The voice checks the stream's generation
      # once per buffer (no node to read).  Instrument#play turns it on for
      # one-shot instruments without an envelope (regions-1).
      #
      # Playback reads the samples' band-limited levels (sample-mode
      # Wavetable levels, +mips+ apart, +interpolation+ Sampler::INTERPOLATION), so
      # pitching up doesn't alias; `interpolation: :none, mips: false` is
      # the old drop-sample sound.  Left nil, each sample reads as it says
      # (Sample#read_as: the lofi presets read drop-sample with no levels),
      # else Sampler::INTERPOLATION at the instrument's #mips.  The kernel is MB::Sound::FastSampler.play
      # (exact Ruby mirror Sampler::KernelRuby.play); output is the same at
      # any buffer size.  Never ends (like other voices), except with +once+
      # (Sample#node): one note at the first sample, ending when it does.
      #
      # +reach+ (a Sampler::Reach: a drum kit built for a clip) builds
      # tables only for the regions on the keys it covers; others read a
      # silent stand-in until the Reach covers them (a swap's clip).
      #
      # Playback levels by pitch reach (sampler-reach-2): a sample's table
      # holds only the levels the voice can read (Wavetable#kernel_spec's
      # +reach+, Instrument#kernel_tables's +up+), so the output is the
      # same as with every level.  A voice whose pitch nothing moves after
      # the build (no +freq+, a numeric +shift+) builds the levels of its
      # regions' keys and +transpose+ (a kit's tune knob rebuilds the
      # voice).  Others follow bends, glides, tunings, and pitch marks that
      # no build can bound, so a voice built for a realtime Session, or in
      # live mode, builds every level (#prime_render grows one built
      # elsewhere when a realtime Session adds it); one built for a render
      # (a non-realtime Session, scripts' renders, specs) starts from its
      # keys, transpose, and Sampler::Reach::HEADROOM, and when a note
      # would read faster than its tables reach, the kernel stops before
      # keeping anything (FastSampler.play) and the voice builds the levels
      # that speed needs, then plays the buffer again (#grow_reach): the
      # same samples, a build inside a buffer nobody hears in real time.
      #
      # A plan boundary for now.
      class SamplerVoice
        include GraphNode
        include SampleRateHelper
        # (round robins are drawn at note-ons)
        # (its playing note, round robins, and random stream move to a
        # rebuilt voice of the same instrument: #carry_adopt)
        node_traits memory: :short, idle_check: :idle?, random: :events, carry: :adopt

        # (what the kernel reads at a note or a choke; the sound's own tune,
        # level, and ends are its Instrument's and Sample's)
        include Declared
        param :start, -> { (0.0..1.0).at(0.0) }, role: :shape, tier: :note, deliver: true, description: 'Where in the sound notes start (0..1)',
          read: -> { @start }, write: ->(v) { @start = v.is_a?(Numeric) ? v.to_f : Held.source(v, @sample_rate) }
        param :declick, -> { (0..2000).at(Sampler::DECLICK) }, role: :time, deliver: true, description: 'Samples a new note fades the last one over',
          write: ->(v) { @declick = v.round; @config = nil }
        param :choke_time, -> { (0.0005.seconds..1.0.seconds).at(MB::Sound::Envelope::CHOKE_TIME.seconds) }, role: :time, deliver: true, description: 'Time a choked note takes to end',
          read: -> { @choke && @choke_time }, write: ->(v) { @choke_time = v.to_f; @config = nil }
        option :choke_fade, [true, false], role: :shape, description: 'A choked note fades instead of ringing until it is cut',
          read: -> { @choke && @choke_fade }, write: ->(v) { @choke_fade = v; @config = nil }
        # (more pitch, or another way to read the sound, needs its levels
        # built)
        param :transpose, -> { (-48.0..48.0).at(0.0) }, role: :pitch, tier: :swap, description: 'Semitones', read: -> { nil }
        option :interpolation, -> { MB::Sound::Wavetable::INTERPOLATIONS.keys }, role: :tone, tier: :swap, description: 'How samples are read between points'
        param :taps, -> { (4..64).at(16) }, role: :tone, tier: :swap, description: 'Taps of the sinc read', read: -> { nil }
        option :mips, [:default, true, false, :raw], role: :tone, tier: :swap, description: 'Whether high notes read band-limited copies'
        exempt :trigger, :number, :freq, :gate, :shift, :choke, "a note's signals"
        exempt :instrument, :channel, 'what is played, not a number'
        exempt :once, :resume, :reach, 'how the library wires it, not a setting'
        exempt :seed, 'a new seed is a new take'

        # The instrument played.
        attr_reader :instrument

        # The channel of the instrument's samples played.
        attr_reader :channel

        # True for a voice that plays its sample once by itself, with no
        # notes.
        def once? = @once

        # Semitones added to every note.
        def semitones = @transpose

        # The random seed for round robins.
        attr_reader :seed

        def initialize(instrument, channel: 0, trigger: nil, number: nil, freq: nil, gate: nil, shift: nil, start: nil, transpose: 0, declick: Sampler::DECLICK,
                       interpolation: nil, mips: nil, taps: nil, seed: nil, once: false, choke: nil, choke_fade: true, choke_time: nil, resume: nil, reach: nil, sample_rate: 48000)
          raise ArgumentError, "A sampler voice plays a Sampler::Instrument (got #{instrument.inspect})" unless instrument.is_a?(Sampler::Instrument)
          @instrument = instrument
          @reach = once ? nil : reach
          @holes = nil # (regions reading the Reach's stand-in table; see #check_reach)
          @up = nil # (semitones of pitch reach above the regions' keys, nil for every level; see #reach_up)
          @grows = 0 # (buffers played again after building levels; see #grow_reach)
          @channel = Integer(channel)
          @once = !!once
          if @once
            first = instrument.regions.first
            trigger = 1.0
            number = first.keytrack == 0 ? first.keys[0] : (first.root || first.sample.root)
          end
          raise ArgumentError, 'A sampler voice needs a trigger and a note number' if trigger.nil? || number.nil?

          @trigger = input(trigger)
          @number = input(number)
          @freq = freq.nil? ? nil : input(freq)
          @gate = gate.nil? ? nil : input(gate)
          @start = start.nil? ? 0.0 : input(start)
          @shift = shift.nil? ? 0.0 : input(shift)
          @choke = choke.nil? ? nil : input(choke)
          raise ArgumentError, "A sampler voice resumes the notes of a voice's Notes (got #{resume.inspect})" unless resume.nil? || resume.is_a?(MB::Sound::Notes)
          @resume = resume.nil? || @once ? nil : resume
          @resume_generation = @resume&.stream&.generation
          @resume_chase = nil
          @resume_elapsed = nil
          @resume_velocity = nil
          lane = @resume&.stream
          lane.allocator.resume_notes! if lane.is_a?(MIDI::Allocator::Lane)
          @choke_fade = !!choke_fade
          @choke_time = choke_time.nil? ? MB::Sound::Envelope::CHOKE_TIME : Float(choke_time)
          raise ArgumentError, "The choke time is seconds above 0 (got #{choke_time.inspect})" unless @choke_time > 0
          @transpose = Interval.semitones(transpose).to_f
          @declick = Integer(declick)
          raise ArgumentError, "Declick is a number of samples, 0 or more (got #{declick})" if @declick < 0
          @interpolation = interpolation&.to_sym
          @mips = mips
          @taps = taps
          @seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          @sample_rate = sample_rate.to_f
          @node_type_name = 'SamplerVoice'
          @buf = nil
          @inputs = Array.new(7)
          build_tables
          reset
        end

        # Silences the voice and restarts its round robins.
        def reset
          @state = Numo::DFloat.zeros(Sampler::KernelRuby::STATE_LENGTH)
          @state[Sampler::KernelRuby::LAST_REGION] = -1
          @counters = Numo::DFloat.zeros(128)
          @rng = Numo::UInt64[@seed & Tone::MASK64]
          @started = false
          self
        end

        def sample_rate=(rate)
          return if rate.to_f == @sample_rate
          @sample_rate = rate.to_f
          build_tables
        end

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # voice +old+ plays the same regions (the same instrument channel at
        # this rate, so its state's region and position fit).
        #
        # A fitting voice whose tables reach less than +old+'s builds every
        # level here, on the thread matching the rebuild: the note it takes
        # over may play faster than its own notes could (a lower transpose
        # after a kit's tune knob turned down), and nothing should be built
        # where it lands (see the class description).
        def carry_fits?(old)
          return false unless old.class == self.class && old.instance_variable_get(:@channel) == @channel
          r = old.instance_variable_get(:@regions)
          fits = r.shape == @regions.shape && r.to_a == @regions.to_a
          build_tables(full: true) if fits && @up && (old.up.nil? || old.up > @up)
          fits
        end

        # Takes over voice +old+'s playing note (the kernel state), round
        # robin counters, and random stream.
        def carry_adopt(old)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
        end

        ADOPT_IVARS = %i[@state @counters @rng @started].freeze

        # Ends the sounding note and its declick tail at once, leaving the
        # voice #idle? with its round robins and random stream as they are
        # (Notes#end_voice!: a voice heard only through a volume envelope
        # that has finished, so nothing audible is cut).
        def end_note!
          k = Sampler::KernelRuby
          @state[0...k::LAST_REGION] = 0
          @state[k::CHOKE_LEFT] = 0
          self
        end

        # True when no note is sounding (Notes#register uses this, so a
        # synth keeps one-shot voices until their samples end).
        def idle?
          @state[0] == 0 && @state[Sampler::KernelRuby::VOICE] == 0
        end

        # True if the sounding note can't stop without a new input event (a
        # note-on, gate-off, or choke): it loops (forward, ping-pong, or a
        # release loop before its release), with no declick tail or choke
        # fading.  Synth sub-lanes skip checking for sleep while it holds.
        def sustaining?
          k = Sampler::KernelRuby
          return false if @state[0] == 0 || @state[k::VOICE] != 0 || @state[k::CHOKE_LEFT] > 0

          r = @state[1].to_i
          return false unless @regions[r, k::LOOP_END] > @regions[r, k::LOOP_START]

          mode = @regions[r, k::LOOP_MODE].to_i
          modes = Sampler::LOOP_MODES
          mode == modes[:forward] || mode == modes[:ping_pong] || (mode == modes[:release] && @state[8] == 0)
        end

        # The kernel's inputs for +count+ samples, or nil when an input ended.
        def sample(count)
          if @once
            return nil if @started && idle?
            trig = @started ? 0.0 : first_trigger(count)
            @started = true
            num = @number
          else
            trig = read(@trigger, count) or return nil
            count = trig.length if trig.is_a?(Numo::NArray)
            num = read(@number, count) or return nil
          end
          freq = @freq && (read(@freq, count) or return nil)
          gate = @gate && (read(@gate, count) or return nil)
          start = read(@start, count) or return nil
          shift = read(@shift, count) or return nil
          choke = @choke && (read(@choke, count) or return nil)
          if @resume && (at = resume_offset(count))
            trig, start = resume_note(at, trig, num, freq, start, shift, count)
          end

          @buf = Numo::SFloat.zeros(count) if @buf.nil? || @buf.length != count
          # (one reused Array: a new one per voice per buffer was a third of
          # a SoundFont kit's allocations, sf2-cost-1)
          inputs = @inputs
          inputs[0] = trig
          inputs[1] = num
          inputs[2] = freq
          inputs[3] = gate
          inputs[4] = start
          inputs[5] = shift
          inputs[6] = choke
          out = Kernels.sampler_play(@buf, @specs, @regions, @state, @counters, @rng, inputs, config)
          while out.is_a?(Array)
            # (a note would read past its table's levels: build them and
            # play the buffer again, the state as it was; see #grow_reach)
            grow_reach(out[0], out[1])
            out = Kernels.sampler_play(@buf, @specs, @regions, @state, @counters, @rng, inputs, config)
          end
          check_reach if @holes
          out
        end

        # Buffers this voice played again after building playback levels a
        # note reached past (see the class description; 0 for voices with
        # every level).
        attr_reader :grows

        # Semitones of pitch reach above the regions' keys the voice's
        # tables were built for, or nil for every level (see the class
        # description).
        attr_reader :up

        # Session#add's preparation on the thread adding the graph
        # (GraphNodeInput#prime): a realtime Session's voices build every
        # level the voice's pitch inputs may need there, not inside a
        # buffer of the render thread (see the class description).
        def prime_render
          return nil unless Thread.current[:mb_sound_prime_realtime] && @up && !exact_pitch?
          build_tables(full: true)
          nil
        end

        def sources
          s = { trigger: @trigger, number: @number }
          s[:freq] = @freq if @freq
          s[:gate] = @gate if @gate
          s[:start] = @start unless @start.is_a?(Numeric)
          s[:shift] = @shift unless @shift.is_a?(Numeric)
          s[:choke] = @choke if @choke
          s.reject { |_, v| v.is_a?(Numeric) }
        end

        def plan_unsupported_reason
          'sampler voices are a plan boundary for now'
        end

        def to_s
          "SamplerVoice #{@instrument}#{" ch#{@channel}" if @instrument.channel_count > 1}"
        end

        private

        # The kernel's config, made again only when the tuning's A4 changes.
        # (Tuning.current, not MB::Sound.tuning: its keyword splat made a
        # Hash per voice per buffer, sf2-cost-1)
        def config
          a4 = Tuning.current.frequency_of(69).to_f
          return @config if @config && @config[0] == a4

          # (every region carries its own interpolation code; the sinc kernel
          # goes along whenever a region reads with it)
          interp = @interpolation || Sampler::INTERPOLATION
          code = MB::Sound::Wavetable::INTERPOLATIONS.fetch(interp) { raise ArgumentError, "Unknown interpolation #{interp.inspect}" }
          sinc = interp == :sinc || @sinc ? MB::Sound::Wavetable::SINC_KERNEL : nil
          choke = MB::M.max(1, (@choke_time * @sample_rate).round)
          @config = [a4, @declick, @instrument.split || -1, code, sinc, @transpose, choke, @choke_fade ? 1 : 0].freeze
        end

        # Tells the Reach when the sounding note plays a region whose table
        # is still its stand-in (Sampler::Reach#missed: the rest of the kit
        # is built off the render thread, so the next hit sounds).
        def check_reach
          return if @state[0] == 0
          r = @state[1].to_i
          @reach.missed(@instrument, r) if r >= 0 && @holes[r]
        end

        def build_tables(full: false)
          @up = full ? nil : reach_up
          if @reach
            @specs, @regions, @holes = @reach.tables(@instrument, @channel, @sample_rate, mips: @mips, interpolation: @interpolation, taps: @taps, up: @up)
          else
            @specs, @regions = @instrument.kernel_tables(@channel, @sample_rate, mips: @mips, interpolation: @interpolation, taps: @taps, up: @up)
          end
          sinc = MB::Sound::Wavetable::INTERPOLATIONS[:sinc]
          @sinc = @regions[true, Sampler::KernelRuby::INTERP].to_a.include?(sinc.to_f)
          @config = nil
        end

        # True if nothing moves the voice's pitch after its build: no
        # +freq+ and a numeric +shift+ (the regions' keys and the
        # transpose bound every speed).
        def exact_pitch?
          @freq.nil? && @shift.is_a?(Numeric)
        end

        # The semitones above the regions' keys the tables reach (see the
        # class description), or nil for every level.
        def reach_up
          base = @transpose + (@shift.is_a?(Numeric) ? @shift : 0.0)
          return base if exact_pitch?
          Sampler::Reach.growable? ? base + Sampler::Reach::HEADROOM : nil
        end

        # Builds the levels table +index+ needs for reads at +speed+ (and a
        # semitone faster, so a bend creeping up doesn't build every
        # buffer), putting its spec into the voice's specs (shared with the
        # other voices of its instrument or Reach).  Called with the state
        # as it was before the buffer (see #sample).  On a realtime render
        # thread (a voice no realtime Session#add prepared) the build is
        # what a full build would have done at the start, now inside a
        # buffer: said once (Internal.warn_once_per_site).
        def grow_reach(index, speed)
          @grows += 1
          spec = @specs[index]
          raise ArgumentError, "Sampler table #{index} read at #{speed} has no reach limit" unless spec.respond_to?(:reach_limit)
          if speed <= spec.reach_limit
            return # (another voice grew the shared spec already)
          end
          if Thread.current.name == 'MB::Sound::Session'
            Internal.warn_once_per_site(:sampler_render_build, "#{@instrument.name || 'sampler'}: building playback levels on the render thread (a voice no realtime Session#add prepared)")
          end
          @specs[index] = spec.table.kernel_spec(spec.sample_rate, spec.interpolation, reach: speed * 2.0**(1 / 12.0))
        end

        def input(x)
          case x
          when Numeric then x.to_f
          when MB::Sound::Pitch then x.oscillator_frequency.then { |f| f.is_a?(Numeric) ? f.to_f : f.get_sampler }
          else
            raise ArgumentError, "Sampler inputs are numbers or nodes (got #{x.inspect})" unless x.respond_to?(:sample)
            x.get_sampler
          end
        end

        def read(x, count)
          return x if x.is_a?(Numeric)
          b = x.sample(count)
          return nil if b.nil? || b.empty?
          raise ArgumentError, 'Sampler inputs must give the buffer size asked for' if b.length != count
          b
        end

        # The offset in this block of the content jump whose note this
        # voice resumes (Notes#resumes?), or nil: the stream's generation is
        # checked each block, and a jump's chase waits for the block holding
        # its time (the voice's trigger node has read this block, so its
        # cursor is the block's end).
        def resume_offset(count)
          stream = @resume.stream
          g = stream.generation
          unless g == @resume_generation
            @resume_generation = g
            c = stream.chase
            @resume_chase = c && c.generation == g && @resume.resumes?(c) ? c : nil
          end
          c = @resume_chase or return nil

          to = @resume.trigger.cursor
          return nil unless c.time < to

          @resume_chase = nil
          @resume_elapsed = c.resume.to_f
          v = c.event.velocity.to_f
          @resume_velocity = v > 1 ? 1.0 : v
          rate = @sample_rate.to_r
          off = ((c.time - (to - Rational(count) / rate)) * rate).floor
          off < 0 ? 0 : (off >= count ? count - 1 : off)
        end

        # The trigger and start inputs with a note-on at sample +i+ for the
        # resumed note (Chase#resume seconds since it started, its
        # velocity), its start where the note's sample would be: those
        # seconds at the speed of the region the kernel will pick (round
        # robin and random draws as of this block's start), forward and
        # release loops wrapped (ping-pong loops are entered going
        # forward).  A note-on on the same sample wins.
        def resume_note(i, trig, num, freq, start, shift, count)
          k = Sampler::KernelRuby
          t = @resume_elapsed
          v = @resume_velocity
          return [trig, start] unless (trig.is_a?(Numeric) ? trig : trig[i]) <= 0 && v > 0

          cfg = config
          regs = Array.new(@regions.shape[0]) { |r| @regions[r, true].to_a }
          ctx = { specs: @specs, regions: regs, split: Integer(cfg[2]), interp: cfg[3], last: @state[k::LAST_REGION].to_i }
          fr = (start.is_a?(Numeric) ? start : start[i]).to_f
          n = num.is_a?(Numeric) ? num : num[i]
          note = k::Voice.new(false, nil)
          k.note_on(ctx, note, 0, n.to_f, v, fr, (shift.is_a?(Numeric) ? shift : shift[i]).to_f, @counters.dup, [@rng[0].to_i], cfg[0], cfg[5])
          return [trig, start] if note.region.nil?

          sp = note.base
          sp *= (freq.is_a?(Numeric) ? freq : freq[i]) / note.nhz if freq && note.nhz > 0
          r = regs[note.region]
          len = r[k::STOP] - r[k::START]
          return [trig, start] unless len > 0

          off = r[k::OFFSET] + fr * len + t * @sample_rate * sp.abs
          off = loop_offset(r, off) if r[k::LOOP_END] > r[k::LOOP_START] && r[k::REVERSE] == 0
          trig = trig.is_a?(Numeric) ? Numo::SFloat.new(count).fill(trig) : trig.dup
          start = start.is_a?(Numeric) ? Numo::SFloat.new(count).fill(start) : start.dup
          trig[i] = v
          start[i] = (off - r[k::OFFSET]) / len
          [trig, start]
        end

        # Offset +off+ (source samples from the region's start) of a note
        # that has played on through region +r+'s loop, wrapped into it.
        def loop_offset(r, off)
          k = Sampler::KernelRuby
          ls = r[k::LOOP_START] - r[k::START]
          le = r[k::LOOP_END] - r[k::START]
          return off if off < le

          ls + MB::Sound::Wavetable::KernelRuby.fwrap(off - ls, le - ls)
        end

        def first_trigger(count)
          t = Numo::SFloat.zeros(count)
          t[0] = 1.0
          t
        end
      end
    end
  end
end

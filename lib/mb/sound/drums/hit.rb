module MB
  module Sound
    module Drums
      # What a kit voice's block builds its sound from (see Drums::Machine
      # and DrumMethods#kit): the voice's accented trigger (#trigger, #t),
      # its knobs (one reader per knob, e.g. #tune, #decay; or #[]), and
      # layers played by the trigger, each at the hit's velocity:
      #
      # - #body (alias #ping): a struck resonator (a decaying sine) with
      #   optional pitch sweep, the kick, tom, and snare head;
      # - #noise: filtered noise under a decay envelope (snares, claps,
      #   shakers);
      # - #click: a short lowpassed tick (the beater);
      # - #metal: a bank of square oscillators at inharmonic ratios (808
      #   hats and cymbals), to filter and multiply by an #env;
      # - #sample: a MB::Sound::Sample played from the start on every hit
      #   (sampler-style, pitched by +tune+ semitones);
      # - #fm: a two-operator FM tone (bells, zaps, FM toms);
      # - #boom: a cinematic boom (MB::Sound::Boom's voice, without its
      #   reverb tail);
      # - #env (decay envelopes), #sweep (pitch envelopes), #velocity
      #   (the hit's velocity, held), #bursts (repeated hits: claps),
      #   #repeats (the hit again at given delays), #mix.
      #
      # Per-hit pitch and reverse (chop-gen-2): when the kit's source may
      # carry pitch marks (a drummer chop's `[k, 2]`, Drums.pitched?),
      # #body, #fm, #boom, and #sample follow each hit's mark (#pitch_mark:
      # semitones, held from the hit), so climbing snares climb; #noise,
      # #click, and #metal keep their pitch.  When it may carry reverse
      # marks (Drums.reversed?), #sample plays reverse-marked hits
      # backwards; a voice without a #sample plays them as a swell
      # (MIDI::Transform::Swell; see Machine#build_voice).
      #
      # The whole kit's tune (kit-tune-1, 2026-12-13: `L.kit.tr909.tune(-6)`,
      # the track knob :"drums/tune"; #kit_tune, semitones) moves the same
      # layers by the same rule, on top of each voice's own tune: #body,
      # #fm, and #boom multiply their Hz by 2 ** (semitones / 12), #sample
      # adds the semitones, and #metal (an 808 hat's bank) multiplies its
      # Hz too (#retuned); #noise and #click keep theirs.  At 0 the layers
      # are built exactly as before.
      #
      # Layers are graph nodes, so they mix with + and scale with *, and
      # every other DSL method works on them too:
      #
      #     voice :kick, tune: 50, decay: 0.5 do |h|
      #       h.body(h.tune, decay: h.decay, sweep: 3, sweep_time: 25.ms).softclip(0.7) + h.click(0.4)
      #     end
      #
      # A block without parameters runs on the Hit itself, so the same
      # voice is also
      #
      #     voice :kick, tune: 50, decay: 0.5 do
      #       body(tune, decay: decay, sweep: 3, sweep_time: 25.ms).softclip(0.7) + click(0.4)
      #     end
      class Hit
        # Layer and helper names, which knobs may not use.
        METHODS = [
          :trigger, :t, :velocity, :env, :sweep, :body, :ping, :noise, :click, :metal, :sample, :fm, :bursts, :repeats, :mix, :boom,
          :knobs, :name, :machine, :hz, :pitch_mark, :pitched, :sampled?, :kit_tune, :retuned,
        ].freeze

        # The voice name.
        attr_reader :name

        # The machine name.
        attr_reader :machine

        # The voice's knob values (a frozen Hash).
        attr_reader :knobs

        # Made by Drums::Machine for each voice of a kit: +trigger+ is the
        # accented trigger, +knobs+ the voice's knob values.  +pitch+ and
        # +reverse+ (nodes, or nil when the source carries no such marks)
        # are the hits' pitch marks (semitones) and reverse marks (0 or 1),
        # held from each hit: Taps the Voice fills from its Notes
        # (Notes#pitch_mark, #reverse_mark), like the trigger.
        #
        # +kit_tune+ is the whole kit's tune in semitones (a number; see
        # Machine#kit's +tune:+).
        def initialize(trigger, knobs:, name:, machine:, pitch: nil, reverse: nil, kit_tune: 0)
          @trigger = trigger
          @kit_tune = Drums.kit_tune(kit_tune)
          @kit_ratio = Drums.tune_ratio(@kit_tune)
          @knobs = knobs.dup.freeze
          @name = name
          @machine = machine
          @pitch = pitch
          @reverse = reverse
          @pitch_used = false # (#pitch_used?)
          @reverse_used = false # (#reverse_used?)
          @ratio = nil # (#pitched: 2 ** (pitch / 12), made once)
          @sampled = false # (#sampled?)
          @knobs.each_key do |k|
            define_singleton_method(k) { @knobs[k] }
          end
        end

        # The hit's pitch mark in semitones (a node held from each hit, from
        # the source's marks: a drummer chop's `[k, 2]`), or 0 when the
        # kit's source carries none.
        def pitch_mark
          return 0 unless @pitch
          @pitch_used = true
          @pitch
        end

        # +freq+ (Hz, a Pitch, or a node) raised by each hit's #pitch_mark: a
        # tonal layer of your own following the marks (#body and #fm do).
        def pitched(freq)
          f = retuned(freq)
          return f unless @pitch
          @ratio ||= Drums.exp2(pitch_mark * (1 / 12.0))
          f * @ratio
        end

        # The whole kit's tune in semitones (0 unless the kit was tuned:
        # Machine#kit's +tune:+), for layers of your own.
        def kit_tune
          @kit_tune
        end

        # +freq+ (Hz, a Pitch, or a node) moved by the whole kit's tune
        # (#kit_tune; 2 ** (semitones / 12)), not by the hits' pitch marks:
        # for layers that follow the kit but not each hit (#metal does).
        # +freq+ itself (as Hz) at a kit tune of 0.
        def retuned(freq)
          f = Drums.hz(freq)
          @kit_ratio == 1 ? f : f * @kit_ratio
        end

        # True if the voice's layers read the hits' pitch marks (#pitch_mark;
        # the Voice then fills its pitch Tap).
        def pitch_used?
          @pitch_used
        end

        # True if the voice's layers read the hits' reverse marks (a
        # #sample of a source with reverse marks).
        def reverse_used?
          @reverse_used
        end

        # True once the voice's block has played a #sample: its reversed
        # hits play backwards (a voice without one swells instead).
        def sampled?
          @sampled
        end

        # The value of knob +k+.
        def [](k)
          @knobs.fetch(k) { raise KeyError, "No knob #{k.inspect} on the #{@name} (knobs: #{@knobs.keys.map(&:inspect).join(', ')})" }
        end

        # The voice's trigger signal: an impulse at every hit, valued at the
        # accented velocity (see Drums.accented).  Alias #t.
        def trigger
          @trigger
        end
        alias t trigger

        # The velocity of the last hit, held until the next (0 before the
        # first), e.g. to scale a layer without an envelope.
        def velocity
          @trigger.sample_hold(@trigger)
        end

        # A decay envelope on every hit, peaking at the velocity (unless
        # +velocity: false+): rises over +attack+ (0.5 ms) and falls 60 dB
        # (+curve+) over +decay+ (seconds, a Length, or a node).  +trigger+
        # (default the voice's own, #t) plays it from another trigger
        # signal instead, such as #bursts or #repeats (fit-patch-2: a
        # clap's burst and tail envelopes, written with params).
        def env(decay, attack: 0.0005, curve: 60, velocity: true, trigger: @trigger)
          Drums.decay_env(trigger, decay, attack: attack, curve: curve, velocity: velocity)
        end

        # A pitch envelope (a multiplier for a frequency): 1 + +amount+ at
        # every hit, falling back to 1 over +time+ along a +curve+ dB
        # exponential.  `body(50, sweep: 3)` is `body(50 * sweep(3, 30.ms))`.
        def sweep(amount, time = 0.03, curve: 60)
          return 1 if amount.is_a?(Numeric) && amount == 0
          Drums.decay_env(@trigger, time, velocity: false, curve: curve) * amount + 1
        end

        # A struck resonator (GraphNode::Resonator): every hit rings as a
        # sine at +freq+ (Hz, a Pitch, or a node) falling 60 dB in +decay+,
        # at the hit's velocity.  +sweep+ bends the pitch up by that ratio
        # at the strike, falling over +sweep_time+ (a kick's punch: 3 starts
        # at 4x the pitch); +drop+ and +drop_time+ add a second, slower
        # bend (a tom's droop).  Alias #ping.
        def body(freq, decay: 0.3, sweep: 0, sweep_time: 0.03, drop: 0, drop_time: 0.1, phase: 0)
          f = pitched(freq)
          bend = mult(self.sweep(sweep, sweep_time), self.sweep(drop, drop_time, curve: 30))
          @trigger.ping(one?(bend) ? f : bend * f, decay: decay, phase: phase)
        end
        alias ping body

        # Noise through optional filters (+highpass+, +lowpass+, +bandpass+
        # cutoffs in Hz, numbers or nodes; +quality+ for each) under a decay
        # envelope (#env with +decay+, +attack+, +curve+).  +color+ :white
        # (default) or a node to use instead of white noise.
        def noise(decay: 0.2, attack: 0.0005, curve: 60, highpass: nil, lowpass: nil, bandpass: nil, quality: 0.7, color: :white)
          n = color == :white ? MB::Sound.noise : color
          n = n.filter(:highpass, cutoff: Drums.hz(highpass), quality: quality) if highpass
          n = n.filter(:bandpass, cutoff: Drums.hz(bandpass), quality: quality) if bandpass
          n = n.filter(:lowpass, cutoff: Drums.hz(lowpass), quality: quality) if lowpass
          n * env(decay, attack: attack, curve: curve)
        end

        # The beater's click: the trigger itself (one sample at the
        # velocity) through a lowpass whose cutoff +tone+ (0..1) moves from
        # 400 Hz to 6.4 kHz, at +level+ (0 for none: returns 0).
        def click(level = 0.5, tone: 0.5)
          return 0 if level.is_a?(Numeric) && level == 0
          (@trigger * level).filter(:lowpass, cutoff: Drums.exp2(tone * 4) * 400, quality: 0.7)
        end

        # A bank of naive square oscillators (the 808's six at 205.3 Hz and
        # up by default), lowest at +tune+ (Hz, a Pitch, or a node), the
        # others at the ratios of +freqs+, mixed to about 1.  Free running
        # (not reset by hits): filter it and multiply by an #env.
        def metal(tune = TR808::METAL[0], freqs: TR808::METAL)
          TR808.metal(retuned(tune), freqs: freqs)
        end

        # Plays +sample+ (a MB::Sound::Sample; a Sampler::Instrument plays
        # its first region's key) from its start on every hit, +tune+
        # semitones up (a number, or a node read at each hit), at the hit's velocity: under a
        # decay envelope (#env) of +decay+ if given, else held at the
        # velocity until the next hit.  +interpolation+ and +mips+ as for
        # Sampler::Instrument#play (`interpolation: :none, mips: false` is
        # the grainy drop-sample read).
        def sample(sample, tune: 0, decay: nil, curve: 60, interpolation: MB::Sound::Sampler::INTERPOLATION, mips: nil)
          @sampled = true
          inst = sample.is_a?(MB::Sound::Sampler::Instrument) ? sample : sample.to_instrument(keytrack: 0)
          tune = (tune.is_a?(MB::Sound::Interval) ? tune.semitones : tune) + pitch_mark if @pitch
          tune = (tune.is_a?(MB::Sound::Interval) ? tune.semitones : tune) + @kit_tune unless @kit_tune == 0
          root = inst.regions.first&.root || inst.regions.first&.sample&.root || 60
          options = { trigger: @trigger, number: root, interpolation: interpolation }
          options[:mips] = mips unless mips.nil?
          if tune.is_a?(Numeric) || tune.is_a?(MB::Sound::Interval)
            options[:transpose] = tune
          else
            # A node (a knob, a clip's notes, an LFO) is read at each hit
            # as the sampler's +shift+ (semitones added like +transpose+),
            # so a knob at a number plays the same samples as the number
            # (kit-live-1: the frequency path, Hz relative to the key's own
            # frequency in float32, moved a 909 hat by 1e-6 and a crash by
            # -74 dBFS); a ringing hit keeps its pitch
            options[:shift] = tune
          end
          amp = decay.nil? ? velocity : env(decay, curve: curve)
          return inst.play(**options) * amp unless @reverse

          # Reverse-marked hits on the instrument's reversed regions (the
          # hit's first sixteenth, backwards), held at the velocity: the
          # decay envelope shapes forward hits only
          @reverse_used = true
          r = @reverse
          back = inst.reversed(MB::Sound::Sampler::Instrument.reverse_samples).play(**options.merge(trigger: @trigger * r))
          inst.play(**options.merge(trigger: @trigger * (1.0 - r))) * amp + back * velocity
        end

        # A two-operator FM tone restarted by every hit: a sine carrier at
        # +freq+ (Hz, a Pitch, or a node) phase-modulated by a sine at
        # +ratio+ × +freq+ with +index+ (cycles) falling to nothing over
        # +index_decay+ (the brightness of the strike), under a decay
        # envelope of +decay+.  +sweep+ and +sweep_time+ bend the pitch as
        # for #body.
        def fm(freq, ratio: 1.4, index: 0.5, decay: 0.3, index_decay: nil, sweep: 0, sweep_time: 0.03)
          f = pitched(freq)
          bend = self.sweep(sweep, sweep_time)
          f = bend * f unless one?(bend)
          fnode = f.is_a?(Numeric) ? f.constant : f
          mod = (fnode * ratio).tone.sine.reset(@trigger)
          idx = index_decay ? env(index_decay, velocity: false) * index : index
          carrier = fnode.tone.sine.pm(mod, idx).reset(@trigger)
          carrier * env(decay)
        end

        # A cinematic boom (MB::Sound::Boom) of preset +name+ on every hit:
        # its body falls onto +tune+ (Hz, a Pitch, or a node; the preset's
        # note by default), with the preset's click, sub, noise, and drive,
        # at the hit's velocity.  Kits are mono and dry, so the preset's
        # reverb tail is left out (put the kit on a reverb or a bus).
        # Settings override the preset's (`h.boom(:impact, decay: 0.8)`;
        # knob readers work: `h.boom(:impact, decay: h.decay)`).
        #
        #     kit { voice(:boom, gm: 49) { |h| h.boom(:impact) }; tr909 except: :crash }
        def boom(name = :cinematic, tune: nil, **settings)
          s = MB::Sound::Boom.settings(name, **settings)
          MB::Sound::Boom.voice(@trigger, pitched(tune.nil? ? MB::Sound::Boom.home_note(name).frequency : tune), s.slice(*MB::Sound::Boom::VOICE_KEYS))
        end

        # The trigger repeated +count+ times +spacing+ apart (seconds or a
        # Length), each repeat +falloff+ times the last (Drums::Repeats): a
        # clap's bursts.  `bursts(4, 9.ms)` hits at 0, 9, 18, and 27 ms.
        # +spacing+ and +falloff+ may be params or knobs, read while the
        # graph builds (a track's knob rebuilds the voice when turned);
        # +count+ is a number (the copies, counted against a document's
        # limits).
        def bursts(count, spacing, falloff: 1.0)
          s = MB::Sound::Length.seconds(spacing)
          f = GraphNode.build_setting(falloff)
          Repeats.new(@trigger, Array.new(Integer(count)) { |i| [i * s, f**i] })
        end

        # The trigger (or +trigger+) played again at each of +taps+'
        # delays, scaled by its gain: [[delay, gain], ...] (seconds or
        # Lengths; numbers, params, or knobs; 0 for the hit itself), as
        # Drums::Repeats: `h.env(0.5, trigger: h.repeats([[22.ms, 1.0]]))`
        # is a tail starting 22 ms after the hit.
        def repeats(taps, trigger: @trigger)
          Repeats.new(trigger, taps)
        end

        # Sums nodes (numbers of 0 are skipped) into one node that lasts as
        # long as its longest input (see Drums.mix).
        def mix(*nodes)
          Drums.mix(*nodes)
        end

        # Hz from a number, Pitch, or node (see Drums.hz).
        def hz(value)
          Drums.hz(value)
        end

        def to_s
          "#{@machine} #{@name} hit (#{@knobs.keys.join(', ')})"
        end

        def inspect
          "#<#{self.class.name} #{to_s}>"
        end

        private

        # (genre-dnb-kicks-9: `tween` in a voice block without parameters,
        # which runs on the Hit, raised "undefined method 'tween' for
        # Hit"): a console command says to name the block's parameter, so
        # the block's self is the kit block again, where console commands
        # work (Internal::ForwardCommands)
        def method_missing(name, *args, **kwargs, &block)
          return super unless MB::Sound.respond_to?(name)

          ::Kernel.raise ::NoMethodError.new(
            "undefined method '#{name}' for #{self}: a voice block without parameters runs on the hit, where console commands " \
            "aren't in reach; name the hit and #{name} works: voice(#{@name.inspect}) { |h| ... #{name}(...) ... } " \
            '(layers and knobs then read h.body, h.click, h.tune, ...)', name
          )
        end

        def mult(a, b)
          return b if one?(a)
          return a if one?(b)
          a * b
        end

        def one?(x)
          x.is_a?(Numeric) && x == 1
        end
      end
    end
  end
end

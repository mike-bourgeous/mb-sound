module MB
  module Sound
    module Drums
      # A drum machine design: named voices, each a block building its
      # sound from a Drums::Hit (layers played by the voice's trigger), with
      # knobs, General MIDI notes, aliases, and choke groups.  #kit plays it
      # from a grid, clip, or any MIDI source, as a Drums::Kit (or separate
      # outputs).  Made by DrumMethods#kit (`kit { voice ... }`) or
      # Drums.machine; TR909 is one.
      #
      #     zap = kit do
      #       voice :kick, tune: 48, decay: 0.6 do |h|
      #         h.body(h.tune, decay: h.decay, sweep: 3) + h.click(0.3)
      #       end
      #       voice :snare, tune: 190, snappy: 0.6 do |h|
      #         h.body(h.tune, decay: 0.12) * 0.5 + h.noise(decay: 0.18, highpass: 1500) * h.snappy
      #       end
      #       voice :hat, decay: 0.05, gm: [42, 44] do |h|
      #         h.metal.filter(:highpass, cutoff: 7000) * h.env(h.decay) * 3
      #       end
      #       voice :open_hat, decay: 0.4 do |h|
      #         h.metal.filter(:highpass, cutoff: 7000) * h.env(h.decay) * 2
      #       end
      #       choke :open_hat, by: :hat
      #     end
      #     bg :beat, zap.kit(grid(16, kick: 'X...x...', snare: '....X...', hat: 'x.x.x.x.', oh: '..x...x.').loop)
      #
      # Every voice also has a +level+ knob (1 unless its defaults say
      # otherwise), applied after its block, and takes +accent:+,
      # +velocity_curve:+, and +flam:+ in its knob Hash (see #kit).
      class Machine
        # One voice of a design.
        VoiceSpec = Struct.new(:name, :defaults, :block, :gm, :aliases, :silent, :params, :note_level, keyword_init: true)

        # The decay (seconds) of a silent voice without a block: a key
        # pulse at the hit's velocity, falling linearly to 0, long enough
        # that a duck with a 1 ms attack follows it (a one-sample impulse
        # barely moves it; see Builder#voice).
        TRIGGER_PULSE = 0.03

        # Knobs every voice takes besides its own (see #kit).
        COMMON_KNOBS = [:accent, :velocity_curve, :flam].freeze

        # Kit output modes (see #kit).
        OUTPUTS = [:mix, :separate, :individual].freeze

        # The default flam spacing (seconds; see #kit).
        DEFAULT_FLAM = 0.016

        # The machine's name (e.g. :tr909, or :kit).
        attr_reader :name

        # The voices (VoiceSpecs by name, in definition order).
        attr_reader :voices

        # Chokes: the voices whose hits cut each voice off, by voice name.
        attr_reader :chokes

        # Creates a design named +name+; the block defines voices and chokes
        # (see Builder).  A block without parameters runs on the Builder.
        def initialize(name = :kit, &block)
          @name = name.to_sym
          @voices = {}
          @chokes = Hash.new { |h, k| h[k] = [] }
          @aliases = {}
          if block
            b = Builder.new(self)
            block.arity == 0 ? b.instance_exec(&block) : block.call(b)
          end
          raise ArgumentError, "A #{@name} needs at least one voice" if @voices.empty?
          @chokes.default_proc = nil
          @chokes.each_value(&:freeze)
          @chokes.freeze
          @voices.freeze
          @aliases.freeze
        end

        # Adds a voice (see Builder#voice).
        def add_voice(name, defaults, block, gm: nil, aliases: [], silent: false, params: nil, note_level: nil)
          name = name.to_sym
          raise ArgumentError, "The #{@name} already has a #{name.inspect} voice" if @voices.key?(name)
          bad = defaults.keys & Hit::METHODS
          raise ArgumentError, "Knob #{bad.first.inspect} of the #{name} has the name of a Hit method; pick another" unless bad.empty?
          bad = defaults.keys & COMMON_KNOBS
          raise ArgumentError, "#{bad.first.inspect} is set per kit or per voice when playing, not as a knob default" unless bad.empty?
          raise ArgumentError, "The #{name} needs a block that builds its sound" unless block

          gm = gm.nil? ? default_gm(name) : Array(gm).map { |n| Sequence::Grid.row_value(n) }
          # Ranged defaults (`decay: (0.1..2.0).at(0.47)`) declare the knob's
          # range (a Param: bind ranges, library entry params); the voice
          # reads the default
          params = (params || {}).dup
          defaults = defaults.to_h { |k, v|
            next [k, v] unless v.is_a?(MB::Sound::Param::Ranged) || v.is_a?(MB::Sound::Param)
            param = v.is_a?(MB::Sound::Param) ? v : MB::Sound::Param.new(name: k, default: v)
            params[k] = param
            [k, param.default]
          }
          defaults = { level: 1.0 }.merge(defaults)
          @voices[name] = VoiceSpec.new(name: name, defaults: defaults.freeze, block: block, gm: gm.freeze, aliases: Array(aliases).map(&:to_sym).freeze, silent: !!silent,
                                        params: params.freeze, note_level: note_level)
          Array(aliases).each { |a| @aliases[a.to_sym] = name }
          self
        end

        # Has the voice +name+ play its GM +notes+ at +gain+ times the level
        # of its others (the modeled closed hat's shaker and tambourine),
        # whatever the voice's own level.
        # For mb-sound's own designs: `kit { ... }` has no word for it.
        def level_notes(name, notes, gain)
          @voices.fetch(key!(name)).note_level = [notes.dup.freeze, gain.to_f].freeze
          self
        end

        # Makes every voice of +names+ cut off the others (or with +by+,
        # makes +by+'s hits cut off +names+).
        def add_choke(names, by: nil)
          names = names.map { |n| key!(n) }
          if by
            Array(by).map { |n| key!(n) }.each { |b| names.each { |n| @chokes[n] |= [b] unless n == b } }
          else
            raise ArgumentError, 'A choke group needs two or more voices (or by:)' if names.length < 2
            names.each { |n| @chokes[n] |= names - [n] }
          end
          self
        end

        # Copies voices +names+ (all if empty) of +other+ (a Machine) with
        # their chokes among the copied voices; +knobs+ changes defaults by
        # voice name (see Builder#tr909).
        def add_from(other, names, knobs = {}, except: nil)
          known = ->(n) { other.voice_name(n) || raise(ArgumentError, "Unknown #{other.name} voice #{n.inspect} (voices: #{other.names.map(&:inspect).join(', ')})") }
          keys = names.empty? ? other.names : names.map(&known).uniq
          keys -= Array(except).map(&known)
          raise ArgumentError, "except: leaves no #{other.name} voices to add" if keys.empty?
          taken = keys.select { |k| @voices.key?(k) }
          unless taken.empty?
            raise ArgumentError, "The #{@name} already has a #{taken.first.inspect} voice; leave one out " \
              "(`#{other.name} except: #{taken.first.inspect}`, or except: on the other)"
          end
          knobs = knobs.to_h { |n, k|
            key = other.voice_name(n)
            raise ArgumentError, "No #{n.inspect} among the #{other.name} voices added (#{keys.join(', ')})" unless keys.include?(key)
            raise ArgumentError, "Knobs for the #{key} must be a Hash (got #{k.inspect})" unless k.is_a?(Hash)
            [key, k]
          }
          keys.each do |k|
            spec = other.voices.fetch(k)
            changed = knobs.fetch(k, {})
            Drums.knobs(k, spec.defaults, changed)
            add_voice(k, spec.defaults.merge(changed), spec.block, gm: spec.gm, aliases: spec.aliases.reject { |a| @aliases.key?(a) || @voices.key?(a) }, silent: spec.silent,
                      params: spec.params, note_level: spec.note_level)
          end
          keys.each do |k|
            (other.chokes[k] || []).each { |by| add_choke([k], by: by) if keys.include?(by) }
          end
          keys
        end

        # A grid (see MB::Sound#grid) whose rows may also name this
        # machine's own voices and aliases (`zap: 'x...'`), not only GM
        # drums: rows play the voice they name in #kit.
        #
        #     m = kit { voice(:zap) { |h| h.fm(800, index: 3, decay: 0.1) } }
        #     bg :zaps, m.kit(m.grid(16, zap: 'x..x..x.').loop)
        def grid(division, map: {}, **rows)
          map = rows.keys.to_h { |r|
            next [r, map[r]] if map.key?(r)
            v = voice_name(r)
            [r, v ? (gm_notes(v).first || 0) : nil]
          }.compact
          # (fixes-20: a typo of one of this kit's own voice names, which
          # the GM row names can't suggest)
          rows.each_key do |r|
            next if map.key?(r) || !r.is_a?(Symbol) || Sequence::Grid::GM_DRUMS.key?(r) || Sequence::Grid::ROW_ALIASES.key?(r)

            hint = Form.suggest(r, names + @aliases.keys)
            raise ArgumentError, "Grid row #{r.inspect} doesn't name a #{@name} voice (voices: #{names.join(', ')})#{hint}" unless hint.empty?
          end
          MB::Sound.grid(division, map: map, **rows).played_by(self)
        end

        # The voice names.
        def names
          @voices.keys
        end

        # The names of the silent voices (see Builder#voice): played, read
        # by sidechains (`duck(:drums, only: :trigger)`), never mixed.
        def silent_names
          @voices.each_value.select(&:silent).map(&:name)
        end

        # The voice name for +name+ (a voice, an alias, or a GM drum name or
        # note number playing one of the voices), or nil.
        def voice_name(name)
          case name
          when Symbol
            return name if @voices.key?(name)
            return @aliases[name] if @aliases.key?(name)
            gm = Sequence::Grid::GM_DRUMS[name] || Sequence::Grid::ROW_ALIASES[name]
            gm && gm_voice(gm)
          when Numeric
            gm_voice(name)
          end
        end

        # A Drums::Kit of this machine's voices played by +source+:
        # - a grid Kit (`grid(16, kick: 'x...', snare: '....x...')`): each
        #   row plays the voice it names (a voice, an alias, or a GM drum
        #   name), each row keeping its own loop;
        # - anything else MIDI (a Clip or Seq, a Notes such as `midi`, a
        #   MIDI file or Stream): notes go to voices by their +gm:+ notes
        #   (+map:+ adds or replaces voice => notes entries); every voice
        #   with notes unless +only:+ lists some (for a clip, only the voices
        #   its notes play).
        #
        # Knobs per voice as Hashes (`kick: { tune: 45 }`; aliases work;
        # numbers, Lengths, or nodes), each voice's own knobs plus +level+,
        # +accent+, +velocity_curve+, and +flam+.  For the whole kit:
        # - +accent:+ how much louder (6.db) a grid X is than an x (or MIDI 127 than 64;
        #   see Drums.accented), +velocity_curve:+ :grid or :midi (:source,
        #   the default, by what plays);
        # - +shuffle:+ swing for grid and clip sources: 0..6 like a TR-909
        #   (each step delays every second 16th by 1/48 of a beat; 4 is
        #   about a triplet feel) or a Float swing amount (see Clip#swing);
        # - +flam:+ the spacing of flam-marked notes without their own
        #   (`snare.flam`, 'f' in a grid; see Seq::Step#flam): a grace
        #   stroke (Flams::GRACE of the velocity), then the hit this much
        #   later (seconds or a Length; DEFAULT_FLAM, 16 ms);
        # - +outputs:+ :mix (a Kit) or :separate (alias :individual: a
        #   Channels bundle of the voices, named, in definition order,
        #   adding up to the mix exactly; silent voices are left out);
        # - +seed:+ the random seed (voice i, in definition order, is built
        #   in MB::Sound.with_seed(seed + 1 + i));
        # - +skip_idle:+ as for Voice;
        # - +tune:+ the whole kit's tune in semitones (kit-tune-1; a number,
        #   an Interval, or a param or knob read while the kit builds; see
        #   Drums.kit_tune), on top of each voice's own: tonal layers in Hz
        #   move by 2 ** (semitones / 12), samples by the semitones (see
        #   Hit).  At 0 (the default) the voices build exactly as before.
        def kit(source, accent: DEFAULT_ACCENT, velocity_curve: nil, only: nil, map: {}, skip_idle: true, outputs: :mix, seed: nil,
                shuffle: nil, flam: DEFAULT_FLAM, tune: 0, **settings)
          unless OUTPUTS.include?(outputs)
            raise ArgumentError, "Unknown outputs: #{outputs.inspect} (outputs: #{OUTPUTS.map(&:inspect).join(', ')})"
          end

          settings = settings.to_h { |name, k|
            raise ArgumentError, "Knobs for the #{name} must be a Hash (got #{k.inspect})" unless k.is_a?(Hash)
            [key!(name), k]
          }

          source = Machine.shuffled(source, shuffle) if shuffle
          # A clip's voices share one stream: its flams play early (see
          # Drums.hits) when every voice uses the same spacing
          spacings = settings.each_value.map { |k| k.fetch(:flam, flam) }
          early = Drums.flams?(source) && spacings.all? { |f| f == flam } ? flam : nil
          sources = voice_sources(source, only: only, map: map, early_flam: early, velocity_curve: velocity_curve)
          if sources.empty?
            raise SourceMismatch, "Nothing in #{source} plays a #{@name} voice (voices: #{names.join(', ')})"
          end

          seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          kit_tune = Drums.kit_tune(tune)
          flams = Drums.flams?(source)
          pitched = Drums.pitched?(source)
          reversed = Drums.reversed?(source)
          velocity_curve = nil if velocity_curve == :source
          curve = velocity_curve || Drums.velocity_curve(source)
          accents = AccentCurve.for(accent, velocity_curve, Drums.velocity_curve(source))
          voices = {}
          @voices.each_value.with_index do |spec, idx|
            next unless sources.key?(spec.name)

            knobs = settings.fetch(spec.name, {})
            chokers = (@chokes[spec.name] || []).flat_map { |c| Array(sources[c]) }
            voices[spec.name] = MB::Sound.with_seed(seed + 1 + idx) {
              build_voice(
                spec, sources[spec.name], chokers,
                accent: accent, velocity_curve: curve, accents: accents, flam: flam, flams: flams,
                pitched: pitched, reversed: reversed, skip_idle: skip_idle, kit_tune: kit_tune, **knobs
              )
            }
          end

          for_keys = Drums.take_for_keys!(voices)
          silent = voices.keys & silent_names
          if outputs == :mix
            clip_notes = Drums.clip_notes(source, voices.keys, ->(v) { gm_notes(v, map) })
            k = Kit.new(voices, machine: @name, clip_notes: clip_notes, velocity_curve: velocity_curve.nil? && !source.is_a?(Sequence::Kit) ? Drums.velocity_curve(source) : nil, flams: flams,
                                pitched: pitched, reversed: reversed, silent: silent, design_voices: names, tune: tune, accent_curve: accents, for_keys: for_keys)
            # (a copy for the RENDER pane: the same design, knobs, and seeds
            # from another source; hand-tune-1)
            k.copier = ->(src, names) {
              kit(src, accent: accent, velocity_curve: velocity_curve, only: names, map: map, skip_idle: false, outputs: :mix, seed: seed, flam: flam, tune: kit_tune,
                       **settings)
            }
            k
          else
            heard = voices.except(*silent)
            raise SourceMismatch, "Nothing in #{source} plays a voice that is heard (silent: #{silent.join(', ')})" if heard.empty?
            GraphNode::Channels.new(heard.values, names: heard.keys).named("#{@name} outputs")
          end
        end
        alias call kit

        # Builds one Drums::Voice for +spec+ played by +source+ (one or an
        # Array of sources) with +chokers+ (sources whose hits choke it).
        # +flams+ is true if the source may carry flam marks (see
        # Drums.flams?), +flam+ their default spacing.  +pitched+ and
        # +reversed+ say whether it may carry pitch and reverse marks
        # (Drums.pitched?, .reversed?): the Hit then follows each hit's
        # pitch, plays reversed hits of its #sample backwards, and a voice
        # without a sample hears reversed hits as a swell
        # (MIDI::Transform::Swell).  Marks need one Notes source (a voice
        # several grid rows play keeps its pitch and plays forwards).
        # +kit_tune+ is the whole kit's tune in semitones (see #kit).
        def build_voice(spec, source, chokers, accent:, velocity_curve:, flam:, flams: false, pitched: false, reversed: false, skip_idle: true, kit_tune: 0,
                        accents: nil, **knobs)
          own = knobs.slice(*COMMON_KNOBS)
          k = Drums.knobs(spec.name, spec.defaults, knobs.except(*COMMON_KNOBS))
          accent = own.fetch(:accent, accent)
          velocity_curve = own.fetch(:velocity_curve, velocity_curve)
          flam = own.fetch(:flam, flam)

          notes = []
          # (each source as [its Notes or nil, the source])
          played = (source.is_a?(Array) ? source : [source]).map { |s| [Drums.notes_for(s), s] }
          triggers = ->(list, with_flams, swell: false) {
            list.map { |n, s|
              n = Drums.swelled(n) if n && swell
              notes << n if n
              n ? Drums.hits(n, with_flams ? flam : nil, early: s.is_a?(Sequence::Clip)) : s
            }
          }

          tap = Voice::Tap.new('trigger')
          trigger = Drums.accented(tap, accent, curve: velocity_curve, shared: accents)
          # (the hits' marks reach the graph through Taps the voice fills,
          # like the trigger: one Notes source only)
          marks = played.length == 1 ? played[0][0] : nil
          pitch_tap = pitched && marks ? Voice::Tap.new('pitch') : nil
          reverse_tap = reversed && marks ? Voice::Tap.new('reverse') : nil

          choke_tap = chokers.empty? ? nil : Voice::Tap.new('choke')

          # (notes with a level of their own: see #level_notes)
          soft, soft_gain = spec.note_level
          loud_tap = soft && played.any?(&:first) ? Voice::Tap.new('loud notes') : nil

          # Branches made while building (unread ones don't keep a sleeping
          # voice reading; see Voice#boundary)
          graph = nil
          hit = nil
          built = GraphNode::Tee.collect_branches {
            hit = Hit.new(trigger, knobs: k, name: spec.name, machine: @name, pitch: pitch_tap, reverse: reverse_tap, kit_tune: kit_tune)
            b = spec.block
            graph = b.arity == 0 ? hit.instance_exec(&b) : b.call(hit)
            graph = Drums.mix(graph.flatten) if graph.is_a?(Array)
            unless graph.respond_to?(:sample)
              raise ArgumentError, "The #{spec.name} block returned #{graph.inspect}, not a graph node"
            end
            level = k[:level]
            graph = graph * level unless level.is_a?(Numeric) && level == 1
            graph = graph * NoteLevel.new(tap, loud_tap, soft_gain) if loud_tap
            graph = graph * ChokeGate.new(tap, choke_tap) if choke_tap
            graph = graph.named("#{@name} #{spec.name}")
          }

          # (a voice that played no sample hears reversed hits as a swell)
          swell = reversed && !hit.sampled?
          inputs = [[Drums.mix(triggers.(played, flams, swell: swell)), tap]]
          inputs << [Drums.mix(triggers.(chokers.map { |c| o = own_notes(c); [Drums.notes_for(o), o] }, false)), choke_tap] if choke_tap
          if loud_tap
            # (the same hits read again, without those notes)
            loud = (0..127).to_a - soft
            inputs << [Drums.mix(played.filter_map { |n, s|
              next unless n
              n = Drums.swelled(n) if swell
              Drums.hits(MB::Sound::Notes.new(n.stream.keys(*loud), sustain: false), flams ? flam : nil, early: s.is_a?(Sequence::Clip))
            }), loud_tap]
          end
          inputs << [marks.pitch_mark, pitch_tap, :held] if hit.pitch_used?
          inputs << [marks.reverse_mark, reverse_tap, :held] if hit.reverse_used?

          Voice.new(
            graph, name: spec.name, machine: @name, inputs: inputs, notes: notes,
            knobs: k.merge(accent: accent, velocity_curve: velocity_curve), params: spec.params || {}, skip_idle: skip_idle, built: built
          )
        end

        # The notes that play voice +v+ with +map+ (see #kit).
        def gm_notes(v, map = {})
          map.each { |k, notes| return Array(notes).map { |n| Sequence::Grid.row_value(n) } if voice_name(k) == v }
          @voices.fetch(v).gm
        end

        # Sources by voice name for #kit (see there).
        # +early_flam+ (seconds) makes a Clip's flam-marked notes play early
        # by that spacing (MIDI::ClipSource#play_flams_early; grid rows get
        # theirs from Drums.hits).
        def voice_sources(source, only:, map:, early_flam: nil, velocity_curve: nil)
          only = only && Array(only).map { |v| key!(v) }

          if source.is_a?(Sequence::Kit)
            groups = Drums.row_groups(source, only: only, label: @name, voices: names, names: names + @aliases.keys) { |r| voice_name(r) }
            return Drums.rows_for_keys(groups, only || names, ->(v) { gm_notes(v, map) }, velocity_curve)
          end

          gm = names.to_h { |v| [v, @voices[v].gm] }
          map.each { |v, notes| gm[key!(v)] = Array(notes).map { |n| Sequence::Grid.row_value(n) } }
          voices = (only || gm.keys).reject { |v| gm[v].empty? }
          if source.is_a?(Sequence::Clip) && !source.performed?
            values = source.values
            own = voices.select { |v| gm.fetch(v).any? { |n| values.include?(n) } }
            # (a track's keys play every drum)
            if !(b = Session::Hands.building) || own.empty? then voices = own
            else b.for_keys.concat(voices - own)
            end
          end
          Drums.clip_for_keys(source, velocity_curve)
          stream = MB::Sound::MIDI::Stream.for(source)
          stream.source.play_flams_early(early_flam) if early_flam && source.is_a?(Sequence::Clip) && stream.source.is_a?(MIDI::ClipSource)
          voices.to_h { |v| [v, MB::Sound::Notes.new(stream.keys(*gm.fetch(v)), sustain: false)] }
        end

        def to_s
          "#{@name} (#{names.join(', ')})"
        end

        def inspect
          "#<#{self.class.name} #{to_s}>"
        end

        # +source+ (a grid Kit or Clip) with +shuffle+ (see #kit).
        def self.shuffled(source, shuffle)
          amount = shuffle.is_a?(Integer) ? Rational(24 + 2 * shuffle, 48) : shuffle
          return source if amount == 0.5 || shuffle == 0
          unless shuffle.is_a?(Numeric) && amount > 0 && amount < 1 && (!shuffle.is_a?(Integer) || (0..12).cover?(shuffle))
            raise ArgumentError, "Shuffle is 0..6 (TR-909 steps) or a swing amount between 0 and 1 (got #{shuffle.inspect})"
          end

          case source
          when Sequence::Kit
            # (unnamed rows: a swap replaces the given rows and swings the new ones)
            Sequence::Kit.new(source.rows.transform_values { |c| c.swing(amount, 16) }, row_names: false)
          when Sequence::Clip
            source.swing(amount, 16)
          else
            raise ArgumentError, "Shuffle works on grids and clips (got #{source.class})"
          end
        end

        private

        def key!(name)
          voice_name(name) || raise(ArgumentError, "Unknown #{@name} voice #{name.inspect} (voices: #{names.map(&:inspect).join(', ')})")
        end

        def gm_voice(note)
          @voices.each_value { |s| return s.name if s.gm.include?(note) }
          nil
        end

        def default_gm(name)
          n = Sequence::Grid::GM_DRUMS[name] || Sequence::Grid::ROW_ALIASES[name]
          n ? [n] : []
        end

        # A choke source with its own reader (Notes read their streams
        # themselves).
        def own_notes(s)
          s.is_a?(MB::Sound::Notes) ? MB::Sound::Notes.new(s.stream, sustain: false) : s
        end
      end

      # The block of DrumMethods#kit and Drums.machine (see Machine): defines
      # voices and chokes.  Console commands work in it too (`tween`,
      # `knob`, `seq`; Internal::ForwardCommands).
      class Builder
        include Internal::ForwardCommands

        # Builder methods, for suggestions.
        METHODS = %i[voice choke tr909 tr808 borrow].freeze

        def initialize(machine)
          @machine = machine
        end

        # Adds the voice +name+ whose block builds its sound from a Hit
        # (`|h| h.body(...) + h.click`; a block without parameters runs on
        # the Hit, so `body(tune) + click`).  Keyword arguments are its
        # knobs with their defaults (read as `h.tune` or `h[:tune]`); +gm:+
        # its General MIDI notes (by default the GM note of its name, if
        # it's one: kick 36, snare 38, closed_hat 42, ...); +as:+ other
        # names for grid rows and knobs.
        #
        # Given a Sample instead of a block, the voice plays it (knobs
        # +tune+ in semitones and +decay+, nil for the sample's own).
        #
        # +silent: true+ makes a trigger voice: it plays (a sidechain reads it,
        # `duck(:drums, only: :trigger)`) but is never mixed into the kit, so a
        # line of closed hats or a dedicated trigger row can pump the bass
        # without being heard.  Without a block it plays a trigger pulse per
        # hit (Machine::TRIGGER_PULSE: the hit's velocity falling linearly to 0
        # over 30 ms, so a duck with a 1 ms attack follows it); it has no
        # GM note unless given +gm:+ (grid rows and kit grids name it).
        #
        #     voice :trigger, silent: true
        #     voice(:ghost, silent: true) { |h| h.body(55, decay: 0.3) }
        def voice(name, sample = nil, gm: nil, as: [], silent: false, **defaults, &block)
          if silent && block.nil? && sample.nil?
            block = proc { |h| h.env(Machine::TRIGGER_PULSE, attack: 0, curve: 0) }
          end
          if sample
            raise ArgumentError, "Give the #{name} a sample or a block, not both" if block
            s = sample
            defaults = { tune: 0, decay: nil }.merge(defaults)
            block = proc { |h| h.sample(s, tune: h.tune, decay: h.decay) }
          end
          @machine.add_voice(name, defaults, block, gm: gm, aliases: as, silent: silent)
          name.to_sym
        end

        # A choke group: a hit of any voice in +names+ cuts off the others
        # (3 ms ramp).  With +by:+ only those voices' hits cut off +names+:
        # `choke :open_hat, by: :closed_hat`.
        def choke(*names, by: nil)
          @machine.add_choke(names, by: by)
          names
        end

        # Adds TR-909 voices (by name or alias; all of them without names,
        # or all but +except+), with their knobs, GM notes, aliases, and the
        # hat choke when both hats are added: `tr909 :kick, :clap`,
        # `tr909 except: :kick`.  Keyword arguments change their knob
        # defaults by voice: `tr909 :kick, kick: { decay: 1.2 }`.
        def tr909(*names, except: nil, **knobs)
          @machine.add_from(TR909.machine, names, knobs, except: except)
        end

        # Adds TR-808 voices (by name or alias; all of them without names,
        # or all but +except+) with their knobs, GM notes, and aliases (see
        # Drums::TR808), each with its own metal bank; the open hat is
        # choked by the closed hat when both are added.  `tr808 :cowbell,
        # cowbell: { decay: 0.6 }`.
        def tr808(*names, except: nil, **knobs)
          @machine.add_from(TR808.machine, names, knobs, except: except)
        end

        # Adds the voices of another kit design (Drums.design: a shipped
        # kit's name such as :fit909_kick, :tr909, :tr808, a library kit
        # entry, or a Drums::Machine), like #tr909: by name (all without
        # names, or all but +except+), knob defaults changed by voice.  The
        # 909 with the fitted kick, the kick first so every voice keeps the
        # seed it has in tr909:
        #
        #     kit(grid(16, kick: 'X...X...X...X...', clap: '....X.......X...')) { borrow :fit909_kick; tr909 except: :kick }
        def borrow(design, *names, except: nil, **knobs)
          @machine.add_from(Drums.design(design), names, knobs, except: except)
        end

        def to_s
          "kit builder for #{@machine.name}"
        end
        alias inspect to_s

        private

        # (a voice's name called as a method, `kick { ... }`, or a typo:
        # say what a kit block takes)
        def command_missing(name)
          hint = Form.suggest(name, METHODS, symbols: false)
          ::Kernel.raise ::NoMethodError.new(
            "undefined method '#{name}' in a kit block: it defines voices with voice(#{name.to_sym.inspect}) { |h| ... }, " \
            "adds a machine's voices with tr909, tr808, or borrow, and chokes with choke#{hint}", name
          )
        end
      end

      # A Drums::Machine named +name+ from the block (see Machine).
      def self.machine(name = :kit, &block)
        Machine.new(name, &block)
      end

      # The shipped kit designs (Drums::Machine) by name, for
      # Builder#borrow: the drum machines, the fitted voices
      # (Drums::Fits::DESIGNS), the genre family models (DnbKick::DESIGNS),
      # and the modeled acoustic kit (Modeled::DESIGNS).
      def self.designs
        { tr909: -> { TR909.machine }, tr808: -> { TR808.machine } }.merge(Fits::DESIGNS, DnbKick::DESIGNS, Modeled::DESIGNS)
      end

      # The kit design +design+ (a Drums::Machine, or the name of a shipped
      # one; see .designs), raising with the names otherwise.
      def self.design(design)
        return design if design.is_a?(Machine)
        design = design.name if design.is_a?(MB::Sound::Library::Entry)
        d = designs
        make = design.respond_to?(:to_sym) && d[design.to_sym]
        unless make
          names = d.keys
          hint = DidYouMean::SpellChecker.new(dictionary: names.map(&:to_s)).correct(design.to_s).first
          raise ArgumentError, "No kit design #{design.inspect} (#{names.map(&:inspect).join(', ')})#{"\nDid you mean?  :#{hint}" if hint}"
        end
        make.call
      end
    end
  end
end

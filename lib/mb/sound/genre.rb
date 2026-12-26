require 'monitor'

module MB
  module Sound
    # Genre templates: what a genre is (tempo, meter, phrase lengths, a song
    # form, drum grids and fills, track roles with suggested patches and
    # levels, scenes, knobs, mix targets, and tips), as the library's own
    # objects, ready to compose, print, and play.  See design/notes/genres.md.
    #
    #     t = genre(:dnb)                      # a Genre::Template
    #     t.form; t.kits[:drop]; t.scene(:drop); t.tips
    #     genre(:dnb, tempo: 170)              # override any field (Data#with)
    #     genre(:dnb) { role :bass, :jungle_reese, level: -2.db }   # or with the builder
    #     genre(:dnb).short.play               # set it up and play its form, about a minute long
    #     puts genre(:dnb).to_ruby             # Genre.template :dnb, ... do ... end
    #
    # Templates are registered with Genre.define and built on first use (see
    # lib/mb/sound/genre/ for the shipped ones).
    module Genre
      # A track role: the +patch+ that plays it (a preset name, else an
      # MB::Sound method taking a MIDI source, like :tr808), its +level+ (a
      # gain, written in dB; nil for none), preset +params+ (numbers, or
      # Symbols naming template knobs: the preset's param reads the knob), a knob
      # name whose value drives a lowpass on the output (+filter+), a ducking
      # +amount+ keyed by the template's sidechain (+duck+: the kick voice
      # of the drums track, read through the Session's buses), the track's
      # launch quantization +q+ and launch +fade+, a few words +about+ it,
      # the template bus its main out feeds (+to+, nil for the master), and
      # its +sends+ to template buses ({ bus => gain or knob name }; the
      # keyword is +send:+, as for tracks, but the member is #sends: a
      # #send would hide Object#send; omnibus14's guard in
      # data_member_names_spec.rb), and its pre-fader and pre-mute sends
      # +pre_sends+ and +pre_mute_sends+ (keywords +pre_send:+ and
      # +pre_mute_send:+, as for tracks; Session::Buses#route).
      Role = Data.define(:patch, :level, :params, :filter, :duck, :q, :fade, :about, :to, :sends, :pre_sends, :pre_mute_sends) do
        def initialize(patch:, level: nil, params: {}, filter: nil, duck: nil, q: nil, fade: nil, about: nil, to: nil, send: {}, sends: nil,
                       pre_send: {}, pre_sends: nil, pre_mute_send: {}, pre_mute_sends: nil)
          send = sends unless sends.nil? # (Data#with passes the member)
          pre_send = pre_sends unless pre_sends.nil?
          pre_mute_send = pre_mute_sends unless pre_mute_sends.nil?
          raise ArgumentError, "A role's patch is a preset or method name (got #{patch.inspect})" unless patch.is_a?(Symbol)
          unless params.is_a?(Hash) && params.values.all? { |v| v.is_a?(Numeric) || v.is_a?(Symbol) }
            raise ArgumentError, "params: must be a Hash of numbers or knob names (got #{params.inspect})"
          end
          raise ArgumentError, "filter: names a knob (got #{filter.inspect})" unless filter.nil? || filter.is_a?(Symbol)
          raise ArgumentError, "to: names a template bus (got #{to.inspect})" unless to.nil? || to.is_a?(Symbol)
          groups = { send: send, pre_send: pre_send, pre_mute_send: pre_mute_send }
          groups.each do |kw, h|
            unless h.is_a?(Hash) && h.all? { |k, v| k.is_a?(Symbol) && ((v.is_a?(Numeric) && v.real? && v >= 0) || v.is_a?(Symbol)) }
              raise ArgumentError, "#{kw}: must be a Hash from bus name to a gain (-12.db) or a knob name (got #{h.inspect})"
            end
          end
          groups.keys.combination(2).each do |a, b|
            both = groups[a].keys & groups[b].keys
            raise ArgumentError, "A role sends to #{both.map(&:inspect).join(', ')} in both #{a}: and #{b}: (one send per bus)" unless both.empty?
          end
          super(
            patch: patch, level: level, params: params.dup.freeze, filter: filter, duck: duck, q: q, fade: fade,
            about: about&.dup&.freeze, to: to, sends: send.dup.freeze, pre_sends: pre_send.dup.freeze,
            pre_mute_sends: pre_mute_send.dup.freeze
          )
        end

        # The keyword options that rebuild this role (for Template#to_ruby).
        def options
          h = to_h.except(:patch, :sends, :pre_sends, :pre_mute_sends)
          h[:send] = sends
          h[:pre_send] = pre_sends
          h[:pre_mute_send] = pre_mute_sends
          h.reject { |k, v| v.nil? || (%i[params send pre_send pre_mute_send].include?(k) && v.empty?) }
        end
      end

      # A template bus (see Session::Buses): its effect chain as +steps+
      # [preset or GraphNode method name, args, params] like Mix#master's
      # (none: a plain group), and the bus its output feeds (+to+, nil for
      # the master).
      Bus = Data.define(:steps, :to) do
        def initialize(steps: [], to: nil)
          raise ArgumentError, "A bus's to: names another bus (got #{to.inspect})" unless to.nil? || to.is_a?(Symbol)
          super(steps: steps.dup.freeze, to: to)
        end

        # The steps as the builder writes them: [name, *args, params].
        def step_ruby
          steps.map { |n, a, o| Genre.ruby([n, *a, *([o] unless o.empty?)]) }
        end
      end

      # Mix targets: integrated +loudness+ in LUFS (a number or a Range),
      # +true_peak+ ceiling (dBTP, as Decibels), the frequency below which
      # the low end stays mono (+mono_below+, Hz), the +master+ chain as an
      # Array of steps [preset or GraphNode method name, args, params]
      # applied in order (empty for none), and the master bus +gain+ (nil to
      # keep the Session's).  +measure+ is what the template's mastering
      # preset measures in renders, as preset options ({ measure: :loudest,
      # loudest_bars: 16 }, { measure: :integrated }, { measure: :bars,
      # percentile: 0.25 }; see Mastering::MEASURES), or nil for the
      # preset's own default (bench-fixes-1, 2026-10-18: the maintainer's
      # picks, dnb on its loudest 16 bars, house on the whole song).
      Mix = Data.define(:loudness, :true_peak, :mono_below, :master, :gain, :measure) do
        def initialize(loudness: nil, true_peak: nil, mono_below: nil, master: [], gain: nil, measure: nil)
          super(loudness: loudness, true_peak: true_peak, mono_below: mono_below, master: master.dup.freeze, gain: gain, measure: measure&.dup&.freeze)
        end

        # The template's #measure line as Ruby arguments (`:loudest, bars:
        # 16`), or nil.
        def measure_ruby
          return nil unless measure
          [measure[:measure].inspect, *("bars: #{measure[:loudest_bars]}" if measure[:loudest_bars]),
           *("percentile: #{measure[:percentile]}" if measure[:percentile])].join(', ')
        end

        # A one-line summary (e.g. "-8..-6 LUFS, -0.5 dBTP, mono below 120 Hz,
        # master dnb_master").
        def summary
          parts = []
          parts << "#{loudness} LUFS" if loudness
          parts << "#{true_peak.to_db.round(2)} dBTP" if true_peak
          parts << "mono below #{mono_below} Hz" if mono_below
          parts << "master #{master.map(&:first).join(' -> ')}" unless master.empty?
          parts << "master gain #{gain.to_db.round(2)} dB" if gain
          parts.join(', ')
        end

        # Compares a Loudness::Result (or anything with #integrated and
        # #true_peak in dB) with the targets, and with +data+ (the audio, an
        # Array of channels) the side below 120 Hz (or #mono_below) against
        # the mid.  Returns lines of text.
        def report(result, data = nil)
          lines = []
          lufs = result.integrated
          if loudness
            lo, hi = loudness.is_a?(Range) ? [loudness.begin, loudness.end] : [loudness, loudness]
            verdict = lufs < lo - 0.5 ? 'quiet' : lufs > hi + 0.5 ? 'loud' : 'on target'
            lines << format('loudness %.1f LUFS (target %s: %s)', lufs, loudness, verdict)
          else
            lines << format('loudness %.1f LUFS', lufs)
          end
          tp = result.true_peak
          if true_peak
            ceiling = Decibels.db_of(true_peak, 'true_peak')
            lines << format('true peak %.2f dBTP (ceiling %.1f: %s)', tp, ceiling, tp > ceiling + 0.1 ? 'over' : 'ok')
          else
            lines << format('true peak %.2f dBTP', tp)
          end
          if data && (side = Genre.low_side_db(data, frequency: mono_below || 120))
            hz = mono_below || 120
            text = side.finite? ? format('%.1f dB', side) : '-inf dB'
            verdict = mono_below ? (side < -30 ? ': mono' : ': not mono') : ''
            lines << "side below #{hz} Hz #{text} re mid (#{mono_below ? "mono_below #{hz}" : 'no mono_below'}#{verdict})"
          end
          lines
        end
      end

      # A template's generative form (G4; Builder#generator): +source+ (a
      # markov or lsystem over the template's section names), +bars+
      # (section => length spec: bars, a Range of bars, or an Array drawn
      # per occurrence), +sections+ (how many Template#generative plays
      # when the source doesn't end by itself), +use+ (material swaps in
      # every scene for the generated form: `{ drone: :drone_walk }` plays
      # a clip :drone_walk wherever a scene plays :drone), +scenes+
      # (values added to scenes: `{ bloom: { space: 0.7 } }`), and +length+
      # (bars, a Duration, or seconds like 480.seconds; nil for none: how
      # long one arc of the source runs before it heads for its end, see
      # Template#endless).
      Generator = Data.define(:source, :bars, :sections, :use, :scenes, :length) do
        def initialize(source:, bars: {}, sections: nil, use: {}, scenes: {}, length: nil)
          unless source.respond_to?(:form_next) && source.respond_to?(:reseed)
            raise ArgumentError, "generator needs a markov(...) or lsystem(...) over section names (got #{source.inspect})"
          end
          bars.each { |n, spec| Form.check_length_spec(n, spec) }
          raise ArgumentError, "generator sections: must be a positive Integer or nil (got #{sections.inspect})" unless sections.nil? || (sections.is_a?(Integer) && sections > 0)
          Genre.check_arc_length(length, 'generator')
          super(source: source, bars: bars.dup.freeze, sections: sections, use: use.dup.freeze, scenes: scenes.transform_values { |v| v.dup.freeze }.freeze,
                length: length)
        end

        # The builder line (see Builder#generator): a library chain's bars
        # and sections only where they differ from its entry's.
        def ruby
          from = Library::Generators.origin(source)&.entry
          parts = [source.to_ruby]
          parts << "bars: #{Genre.ruby(bars)}" unless from && bars == Library::Generators.bars(from)
          parts << "sections: #{sections}" if sections && sections != from&.settings&.[](:sections)
          parts << "length: #{Genre.ruby(length)}" if length
          parts << "use: #{Genre.ruby(use)}" unless use.empty?
          parts << "scenes: #{Genre.ruby(scenes)}" unless scenes.empty?
          "generator #{parts.join(', ')}"
        end
      end

      # Scene keys that are scene options rather than tracks or knobs.
      SCENE_OPTIONS = [:q, :fade, :others].freeze

      # Scene values that a track may take besides kit and clip names.
      SCENE_LITERALS = [:on, :off, :cut, :keep, nil].freeze

      @definitions = {}
      @built = {}
      @lock = Monitor.new # reentrant: a template built on first use may start `like` another

      class << self
        # Registers a template +name+ built from the +block+ (see Builder) on
        # first use.  Redefining a name replaces it.  Returns +name+.
        def define(name, title = nil, &block)
          raise ArgumentError, "Genre names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
          raise ArgumentError, 'Genre.define needs a block' unless block
          @lock.synchronize do
            @definitions[name] = [title, block]
            @built.delete(name)
          end
          name
        end

        # The registered template +name+ (built on first use).
        def [](name)
          name = name.to_sym if name.is_a?(String)
          @lock.synchronize do
            return @built[name] if @built.key?(name)
            title, block = @definitions[name]
            unless block
              raise ArgumentError, "No genre #{name.inspect} (genres: #{@definitions.keys.map(&:inspect).join(', ')})#{Form.suggest(name, @definitions.keys)}"
            end
            @built[name] = template(name, title, &block)
          end
        end

        # The registered genre names.
        def names
          @lock.synchronize { @definitions.keys }
        end

        # Builds a template named +name+ from the +block+ (see Builder),
        # starting from +base+ (a Template) if given.  Not registered.
        def template(name, title = nil, base: nil, &block)
          Builder.build(name, title, base: base, &block)
        end

        # Ruby code for a template value (MB::Sound::RubyValue: Decibels as
        # -6.db, Ranges, Rationals as 3/4r, Durations, Hashes with Symbol
        # keys), else its inspect.
        def ruby(value)
          RubyValue.text(value) { |v| ruby(v) } || value.inspect
        end

        # Raises unless +length+ is a generated form's arc length: nil,
        # bars, a Duration, or seconds (Length::Seconds).
        def check_arc_length(length, what)
          return if length.nil?
          return if length.is_a?(Length::Seconds) && length.to_seconds > 0
          return if Form.length?(length) && length.to_r > 0
          raise ArgumentError, "#{what}: is how long one arc of the generator runs: bars, a Duration, or seconds like 480.seconds (got #{length.inspect})"
        end

        # +hash+ as keyword arguments (`a: 1, b: :x`).
        def kwargs(hash)
          RubyValue.kwargs(hash) { |v| ruby(v) }
        end

        # The node a role's +patch+ makes from +source+ (a clip, kit, or
        # other MIDI source): a preset's graph (with +params+), else the
        # Genre::Patches or MB::Sound method of that name called with the
        # source.
        def build_patch(patch, source, params = {}, knob_names = nil)
          if GraphIO.find_preset(patch)
            MB::Sound.preset(patch, midi: source, **params) # (knob names bind there; see GraphIO's Loader)
          elsif Patches.respond_to?(patch)
            # (on a track, the settings the role leaves out become its
            # knobs, :"bass/cutoff", as a preset's params do: TrackKnobs)
            given = knob_params(params, knob_names)
            entry = Library.index.lookup(:genre_patch, patch, note: false)
            free = entry ? (Arrangement::TrackKnobs.entry_params(entry) || []) - given.keys : []
            all = { **Arrangement::TrackKnobs.entry_knobs(entry, free), **given }
            Arrangement::TrackKnobs.declaring(all) { Patches.public_send(patch, source, **all) }
          elsif MB::Sound.respond_to?(patch)
            MB::Sound.public_send(patch, source, **knob_params(params, knob_names))
          else
            names = GraphIO.presets.values.flatten
            raise ArgumentError, "No preset or method #{patch.inspect} for a genre role#{Form.suggest(patch, names)}"
          end
        end

        # +params+ with Symbol values replaced by those knobs' nodes (for
        # methods; presets take knob names themselves): every Symbol, or
        # only those in +knob_names+ if given (so `only: :kick` stays a
        # name).
        def knob_params(params, knob_names = nil)
          params.transform_values { |v| v.is_a?(Symbol) && (knob_names.nil? || knob_names.include?(v)) ? MB::Sound.knob(v) : v }
        end

        # Side (L - R) power below +frequency+ Hz relative to mid (L + R)
        # power there, in dB, for a stereo pair of Numo arrays (-Float::INFINITY
        # for identical channels; nil for one channel or a silent low end).
        def low_side_db(data, frequency: 120, sample_rate: 48000)
          return nil if data.length < 2
          l, r = Numo::DFloat.cast(data[0]), Numo::DFloat.cast(data[1])
          bins = (frequency.to_f * l.length / sample_rate).floor
          return nil if bins < 1
          power = ->(x) { (Numo::Pocketfft.rfft(x.dup)[1..bins].abs**2).sum }
          mid = power.((l + r) * 0.5)
          side = power.((l - r) * 0.5)
          return nil if mid <= 0
          side <= 0 ? -Float::INFINITY : 10 * Math.log10(side / mid)
        end

        # The master chain for +mix+ (a node or bundle) from Mix#master steps
        # [name, args, params]: each a mastering preset (:club, :streaming,
        # :quiet, :vinyl; see Mastering, params its options), else an
        # effect preset with an :input, else a GraphNode method of that
        # name, else a Genre::Patches method taking the input first (bus
        # effects like :hiss).  Template buses' chains (Bus#steps) are
        # built the same way.
        # Symbol params name knobs (all of them, or those in +knob_names+).
        def master_chain(mix, steps, knob_names = nil)
          steps.reduce(mix) { |m, (name, args, params)|
            if Mastering.preset?(name)
              m.master(name, *args, **params)
            elsif GraphIO.find_preset(name)
              MB::Sound.preset(name, input: m, **params)
            elsif Patches.respond_to?(name) && !m.respond_to?(name)
              Patches.public_send(name, m, *args, **knob_params(params, knob_names))
            else
              m.public_send(name, *args, **knob_params(params, knob_names))
            end
          }
        end

        # +buses+ (name => Bus) in an order where every bus comes after the
        # bus its output feeds (Session#bus checks that the destination
        # exists).
        def bus_order(buses)
          done = {}
          visit = ->(n, path) {
            next if done[n]
            raise ArgumentError, "Template buses feed each other in a loop (#{(path + [n]).join(' -> ')})" if path.include?(n)
            to = buses[n]&.to
            visit.(to, path + [n]) if to && buses.key?(to)
            done[n] = true
          }
          buses.each_key { |n| visit.(n, []) }
          done.keys
        end

        # A copy of +form+ with every plain-number section, play, fill, and
        # phrase fill length divided by +divisor+ (rounded, at least 1 bar; phrase
        # fills at least every 2 bars).
        def scale_form(form, divisor)
          return form if divisor == 1
          shrink = ->(len, min = 1) { len.is_a?(Numeric) ? [(len.to_r / divisor).round, min].max : len }
          scaled = form.map_lengths { |len, what| what == :every ? shrink.(len, 2) : shrink.(len) }
          # (fills no longer than their sections)
          sections = scaled.sections.transform_values { |s|
            next s unless s.fill && s.fill.length.is_a?(Numeric) && s.length.is_a?(Numeric)
            s.with(fill: s.fill.with(length: [s.fill.length, s.length].min))
          }
          Form.new(sections: sections, order: scaled.order, phrase_fills: scaled.phrase_fills)
        end
      end

      # A genre template (see Genre and design/notes/genres.md): a frozen
      # value; #with (or Genre.template with +base:+) makes changed copies.
      Template = Data.define(
        :name, :title, :about, :tempo, :tempo_range, :meter, :phrases, :key, :form,
        :kits, :clips, :roles, :scenes, :knobs, :buses, :sidechain, :mix, :tips, :generator
      ) do
        # Data#with, plus an optional builder block applied on top:
        # `t.with(tempo: 170) { role :bass, :jungle_reese }`.
        def with(**changes, &block)
          t = changes.empty? ? self : super(**changes)
          block ? Genre.template(name, title, base: t, &block) : t
        end

        # The Scale of the template's key (nil without one).
        def scale
          key && MB::Sound.scale(*key)
        end

        # A bar's length in whole notes.
        def bar_length
          Rational(meter[0], meter[1])
        end

        # The form's length in bars, played straight through (a form with
        # generate steps: its first GENERATED_BARS_PASSES planned passes, or
        # to its end).
        def bars
          return form.bars(bar_length: bar_length) unless form.generative?
          form.plan(seed: 0, bar_length: bar_length).first(GENERATED_BARS_PASSES).sum { |p| p.stop - p.start } / bar_length
        end

        # Passes of a generated form #bars (and so #seconds and #short)
        # count.
        GENERATED_BARS_PASSES = 64

        # A copy whose form the template's generator writes as it plays
        # (G4): its source's sections one at a time (a word to its end, a
        # chain until it ends, or +sections+ of them: the generator's own
        # count by default), with lengths drawn per occurrence, keeping the
        # form's section options (fills) and phrase fills, and the
        # generator's material swaps and scene values.  +seed+ reseeds the
        # source (another song from the same grammar).
        #
        # +length+ (bars, a Duration, or seconds like 480.seconds; the
        # generator's own by default) bounds the song: past it the source
        # heads for its end the shortest way (see #endless).
        #
        #     genre(:dnb).generative.play
        #     genre(:dnb).generative(seed: 3).short.play
        def generative(seed: nil, sections: nil, length: :default)
          g, src, lengths, fills = generated_parts(seed)
          count = sections || g.sections
          arc = arc_length(length == :default ? g.length : length)
          f = Form.build {
            fills.each { |pf| fill pf.name, every: pf.every, length: pf.length, layer: pf.layer }
            generate src, bars: lengths, sections: count, length: arc
          }
          with(form: f, scenes: generated_scenes(g))
        end

        # A copy whose form plays the template's generator forever (G4):
        # `label :top; generate source, bars: ...; goto :top`; a chain that
        # ends starts over (a new song each time), a word grows again (new
        # words with an lsystem's vary: true).  See #generative.
        #
        # +length+ (the chain length knob; bars, a Duration, or seconds
        # like 480.seconds, converted at the template's tempo and meter;
        # the generator's own by default, nil for none) bounds how long one
        # run of the source plays before its shape repeats: once its
        # sections reach it, a chain heads for its end by the shortest way
        # (choosing among the closest next sections by their weights; a
        # chain with no end, like ambient's moods, heads back to its start
        # state), a word plays its last section, and the next arc starts.
        #
        #     genre(:ambient).endless.play
        #     genre(:techno).endless(length: 600.seconds).play   # a new set about every 10 minutes
        def endless(seed: nil, length: :default)
          g, src, lengths, fills = generated_parts(seed)
          arc = arc_length(length == :default ? g.length : length)
          f = Form.build {
            fills.each { |pf| fill pf.name, every: pf.every, length: pf.length, layer: pf.layer }
            label :top
            generate src, bars: lengths, length: arc
            goto :top
          }
          with(form: f, scenes: generated_scenes(g))
        end

        # A generated form's arc length (Form::Generate#length) for a
        # generator +length+: bars and Durations as they are, seconds as
        # whole bars at the template's tempo and meter (rounded up).
        def arc_length(length)
          Genre.check_arc_length(length, 'length')
          return length unless length.is_a?(Length::Seconds)
          (length.to_seconds / (bar_length * 4 * 60 / tempo.to_r)).ceil
        end
        private :arc_length

        # The form's length in seconds at the template's tempo.
        def seconds
          bars * bar_length * 4 * 60 / tempo.to_r
        end

        # [generator, source (reseeded), lengths (with the form's section
        # options), phrase fills] for #generative and #endless.
        def generated_parts(seed)
          g = generator or raise ArgumentError, "Genre #{name.inspect} has no generator (give it one: generator markov(...) or lsystem(...), bars: { ... })"
          src = seed.nil? ? g.source : g.source.reseed(Integer(seed))
          names = (src.form_states.reject { |n| src.nonterminal?(n) && !g.bars.key?(n) } + g.bars.keys).uniq
          lengths = names.to_h { |n|
            sec = form.sections[n]
            spec = g.bars.fetch(n) { sec&.length or raise ArgumentError, "Genre #{name.inspect}: generator section #{n.inspect} has no length (bars: { #{n}: 8 })" }
            opts = sec ? sec.options.except(:times) : {}
            [n, opts.empty? ? spec : { length: spec, **opts }]
          }
          [g, src, lengths, form.phrase_fills]
        end
        private :generated_parts

        # The scenes with the generator's material swaps and values.
        def generated_scenes(g)
          return scenes if g.use.empty? && g.scenes.empty?
          scenes.to_h { |n, values|
            swapped = values.to_h { |k, v|
              next [k, v] if SCENE_OPTIONS.include?(k)
              next [k, v.merge(Arrangement::TRACK_HASH_CLIP => g.use.fetch(v[Arrangement::TRACK_HASH_CLIP], v[Arrangement::TRACK_HASH_CLIP]))] if v.is_a?(Hash) && v[Arrangement::TRACK_HASH_CLIP].is_a?(Symbol)
              [k, v.is_a?(Symbol) ? g.use.fetch(v, v) : v]
            }
            [n, swapped.merge(g.scenes.fetch(n, {}))]
          }
        end
        private :generated_scenes

        # The values of scene +name+ for Arrangement#scene: kit and clip
        # names resolved to the template's Kits and Clips; knob values and
        # scene options passed on.
        def scene(name)
          values = scenes.fetch(name) { raise ArgumentError, "No scene #{name.inspect} in genre #{self.name.inspect}#{Form.suggest(name, scenes.keys)}" }
          resolve = ->(k, v) {
            v = material(v) if v.is_a?(Symbol) && !Genre::SCENE_LITERALS.include?(v)
            k == sidechain&.first ? keyed_kit(v) : v
          }
          out = values.to_h { |k, v|
            next [k, v] if Genre::SCENE_OPTIONS.include?(k) || knobs.key?(k)
            # (a track hash, drums: { clip: :peak, energy: 0.8 }: its clip:
            # resolved like a role's value, its knob values passed on)
            next [k, v.key?(Arrangement::TRACK_HASH_CLIP) ? v.merge(Arrangement::TRACK_HASH_CLIP => resolve.(k, v[Arrangement::TRACK_HASH_CLIP])) : v] if v.is_a?(Hash)
            [k, resolve.(k, v)]
          }
          # A trigger track (`sidechain :pump, clip`) plays its line under every
          # scene that doesn't name it (a scene stops what it doesn't name)
          if (k = trigger_track) && !values.key?(k) && values[:others] != :keep
            out[k] = material(sidechain[2])
          end
          out
        end

        # The trigger track's name when the sidechain is a trigger line
        # (`sidechain :pump, clip`; see Builder#sidechain), else nil.
        def trigger_track
          sidechain && sidechain[2] ? sidechain[0] : nil
        end

        # +kit+ with an empty row for the sidechain's node (sidechain[1])
        # if it has none, so the drums track always has the voice that
        # roles' ducks read (a hats-only breakdown kit keeps a silent kick
        # voice: no "no node named :kick" warning, and the ducks rest).
        # Other values pass through.
        def keyed_kit(kit)
          row = sidechain&.[](1)
          return kit unless row && kit.is_a?(Sequence::Kit) && !kit.rows.key?(row)
          rows = kit.rows.merge(row => MB::Sound.grid(16, row => '.' * 16)[row].loop(align: :launch))
          # (recorded as user code would be, so set documents print it)
          GraphNode::Recipe.call(Sequence::Kit, :new, [rows], {}, nil) { Sequence::Kit.new(rows) }
        end

        # The Kit or Clip named +name+.
        def material(name)
          kits.fetch(name) { clips.fetch(name) { raise ArgumentError, "No kit or clip #{name.inspect} in genre #{self.name.inspect}#{Form.suggest(name, kits.keys + clips.keys)}" } }
        end

        # A copy whose form is scaled to about +seconds+ long: every section
        # (and fill) divided by the power of two that comes closest (at
        # least 1 bar each; never longer than the full form).  Role params
        # named +bars+ (a riser's sweep, sized to its fill) scale too.
        def short(seconds = 60)
          divisor = 2**[Math.log2(self.seconds.to_f / seconds.to_f).round, 0].max
          return self if divisor == 1
          scaled = roles.transform_values { |r|
            next r unless r.params[:bars].is_a?(Numeric)
            r.with(params: r.params.merge(bars: [r.params[:bars].to_r / divisor, 1].max))
          }
          with(form: Genre.scale_form(form, divisor), roles: scaled)
        end

        # The graph for role +name+ playing +source+: the patch, a lowpass
        # driven by the role's filter knob, its level, and ducking keyed by
        # the sidechain (`duck(:drums, only: :kick)`: the drums track's kick
        # voice itself, read by the Session's buses on the exact sample, so
        # only real kicks duck; Session::Buses, design/notes/buses.md).
        def patch(name, source)
          r = roles.fetch(name) { raise ArgumentError, "No role #{name.inspect} in genre #{self.name.inspect}#{Form.suggest(name, roles.keys)}" }
          node = Genre.build_patch(r.patch, source, r.params, knobs.keys)
          node = node.filter(:lowpass, cutoff: MB::Sound.knob(r.filter), quality: 0.7) if r.filter
          node = node * r.level if r.level
          node = node.duck(sidechain[0], **(sidechain[1] ? { only: sidechain[1] } : {}), amount: r.duck, release: 1.n16) if r.duck
          node
        end

        # The chain of template bus +name+ on +input+ (the bus's input, a
        # bundle).  A step keyed by :sidechain (`[:duck, :sidechain, {
        # amount: -6.db }]`) reads the template's sidechain, as roles'
        # duck: amounts do: `duck(:drums, only: :kick)`, or the trigger
        # track with `sidechain :pump, :pump` (ux-fix-1: the maintainer's
        # "follow the pump" for dnb's :hall).
        def bus_chain(name, input)
          b = buses.fetch(name) { raise ArgumentError, "No bus #{name.inspect} in genre #{self.name.inspect}#{Form.suggest(name, buses.keys)}" }
          steps = b.steps.map { |n, args, params|
            next [n, args, params] unless args.first == :sidechain
            raise ArgumentError, "bus #{name.inspect}: #{n} :sidechain, but genre #{self.name.inspect} has no sidechain" unless sidechain
            [n, [sidechain[0], *args.drop(1)], sidechain[1] ? { only: sidechain[1] }.merge(params) : params]
          }
          # (a template is as new as this library, inside an old take too)
          GraphNode::Reverb.with_makeup(true) { Genre.master_chain(input, steps, knobs.keys) }
        end

        # Sets the template up on the current Session: tempo, the key (its
        # clips are written in it), meter, launch
        # quantization (1 bar), knobs, the master chain and gain, the buses,
        # a track per role (built with #patch, routed with its to: and
        # send:), and the scenes.  Returns self.
        def setup
          MB::Sound.bpm(tempo)
          # (the key its clips are written in: they play as written, and
          # follow `key` changes from here; Sequence::Keyed)
          MB::Sound.key(key[1], key[0]) if key
          MB::Sound.transport.bar_length = bar_length unless meter == [4, 4]
          MB::Sound.quant(1)
          knobs.each { |n, (default, options)| MB::Sound.knob(n, default, **options) }
          setup_master
          template = self
          Genre.bus_order(buses).each { |n| MB::Sound.bus(n, to: buses[n].to || :master) { |sig| template.bus_chain(n, sig) } }
          MB::Sound.sidechain(trigger_track, shape: sidechain[3]) if trigger_track
          setup_roles
        end

        # The master gain and chain of #setup (the template's knobs must
        # exist): the template's mono_below and measure go into its
        # mastering preset, and a last mastering preset is the master
        # call's own (see below).
        def setup_master
          MB::Sound.master_gain(mix.gain) if mix.gain
          unless mix.master.empty? && !mix.mono_below
            chain = mix.master
            mono = mix.mono_below
            # A mastering preset makes the low end mono itself (at the
            # template's frequency)
            if mono && (i = chain.index { |n, _a, _p| Mastering.preset?(n) })
              name, args, params = chain[i]
              chain = chain.dup
              chain[i] = [name, args, { mono: mono }.merge(params)]
              mono = nil
            end
            # What the template's preset measures (its phrase length, or the
            # whole song)
            if mix.measure && (i = chain.index { |n, _a, _p| Mastering.preset?(n) })
              name, args, params = chain[i]
              chain = chain.dup
              chain[i] = [name, args, mix.measure.merge(params)]
            end
            # A last mastering preset is the master call's own preset (the
            # chain's end), so a script's --master or a render's master:
            # replaces it rather than following it (fixes-1030: --master
            # streaming on ambient ran :quiet then :streaming, two loudness
            # targets, and the trim was found approximately)
            if chain.last && Mastering.preset?(chain.last[0])
              name, args, params = chain.last
              raise ArgumentError, "master #{name.inspect} takes options only (got #{args.inspect})" unless args.empty?
              rest = chain[0...-1]
              if rest.empty? && !mono
                MB::Sound.master(name, **params)
              else
                MB::Sound.master(name, **params) { |m| Genre.master_chain(mono ? m.mono_below(mono) : m, rest) }
              end
            else
              MB::Sound.master { |m| Genre.master_chain(mono ? m.mono_below(mono) : m, chain) }
            end
          end
        end

        # The tracks and scenes of #setup.
        def setup_roles
          template = self
          roles.each { |n, r|
            MB::Sound.track(n, q: r.q, fade: r.fade, to: r.to, send: (r.sends unless r.sends.empty?), pre_send: (r.pre_sends unless r.pre_sends.empty?),
                            pre_mute_send: (r.pre_mute_sends unless r.pre_mute_sends.empty?)) { |c| template.patch(n, c) }
          }
          scenes.each_key { |s| MB::Sound.scene(s, **scene(s)) }
          self
        end

        # #setup, then plays the form (see FormMethods#play_form; options go
        # there).  Returns the Form::Playback.
        def play(**options)
          setup
          MB::Sound.play_form(form, **options)
        end

        # Ruby code that builds this template again (Genre.template ... do
        # ... end; Genre.define takes the same block to register one).
        def to_ruby
          l = ["Genre.template #{name.inspect}, #{title.inspect} do"]
          l << "  about #{about.inspect}" if about
          l << "  tempo #{Genre.ruby(tempo)}#{", range: #{Genre.ruby(tempo_range)}" if tempo_range}"
          l << "  meter #{meter.join(', ')}"
          l << "  phrases #{phrases.join(', ')}" unless phrases.empty?
          l << "  key #{key.map(&:inspect).join(', ')}" if key
          form.to_ruby.each_line(chomp: true) { |line| l << "  #{line}" }
          l << "  #{generator.ruby}" if generator
          kits.each { |n, k| l << "  kit #{n.inspect}, #{k.to_ruby}" }
          clips.each { |n, c| l << "  clip #{n.inspect}, #{c.to_ruby}" }
          knobs.each { |n, (d, o)| l << "  knob #{n.inspect}, #{Genre.ruby(d)}#{", #{Genre.kwargs(o)}" unless o.empty?}" }
          roles.each { |n, r|
            opts = r.options
            l << "  role #{n.inspect}, #{r.patch.inspect}#{", #{Genre.kwargs(opts)}" unless opts.empty?}"
          }
          scenes.each { |n, v| l << "  scene #{n.inspect}#{", #{Genre.kwargs(v)}" unless v.empty?}" }
          buses.each { |n, b| l << "  bus #{[n.inspect, *b.step_ruby, *("to: #{b.to.inspect}" if b.to)].join(', ')}" }
          l << "  sidechain #{[sidechain[0].inspect, *(sidechain[2].inspect if sidechain[2]), *("only: #{sidechain[1].inspect}" if sidechain[1]), *("shape: #{sidechain[3].inspect}" if sidechain[3])].join(', ')}" if sidechain
          call = ->(m, v) { text = Genre.ruby(v); text.start_with?('-') ? "  #{m}(#{text})" : "  #{m} #{text}" } # (-1 alone warns)
          l << call.(:loudness, mix.loudness) if mix.loudness
          l << call.(:true_peak, mix.true_peak) if mix.true_peak
          l << call.(:mono_below, mix.mono_below) if mix.mono_below
          l << "  measure #{mix.measure_ruby}" if mix.measure
          mix.master.each { |n, a, o|
            l << "  master #{[n.inspect, *a.map { |v| Genre.ruby(v) }, (Genre.kwargs(o) unless o.empty?)].compact.join(', ')}"
          }
          l << call.(:master_gain, mix.gain) if mix.gain
          tips.each { |t| l << "  tip #{t.inspect}" }
          l << 'end'
          l.join("\n")
        end
        alias_method :to_s, :to_ruby

        def ==(other)
          other.is_a?(Template) && to_ruby == other.to_ruby
        end
        alias_method :eql?, :==

        def hash
          to_ruby.hash
        end

        # A summary: tempo, meter, key, form, roles, mix, and the first tip.
        def summary
          secs = seconds.to_f
          lines = []
          lines << "genre #{name.inspect}: #{title}"
          lines << "  #{Genre.ruby(tempo)} BPM#{" (#{tempo_range})" if tempo_range}, #{meter.join('/')}" \
                   "#{", #{key[1].to_s.capitalize.sub('s', '#')} #{key[0]}" if key}, phrases of #{phrases.join('/')} bars"
          plays = form.generative? ? form.plan(seed: 0, bar_length: bar_length).first(8).map { |p| [p.section, 1, p.length] } : form.plays
          lines << "  form#{' (generated as it plays; first passes)' if form.generative?}: " \
                   "#{plays.map { |n, t, len| "#{n} #{len}#{" x#{t}" if t > 1}" }.join(', ')}#{' ...' if form.generative?} " \
                   "(#{Genre.ruby(bars)} bars, #{(secs / 60).floor}:#{format('%02d', secs.round % 60)})"
          lines << "  generator: #{generator.source.class.name.split('::').last.downcase} over #{generator.source.form_states.length} sections (.generative, .endless)" if generator && !form.generative?
          lines << "  roles: #{roles.map { |n, r| "#{n} (#{r.patch}#{", #{r.level.to_db.round(1)} dB" if r.level}#{', ducked' if r.duck})" }.join(', ')}"
          lines << "  kits: #{kits.keys.join(', ')}" unless kits.empty?
          lines << "  buses: #{buses.map { |n, b| "#{n}#{" (to #{b.to})" if b.to}" }.join(', ')}" unless buses.empty?
          lines << "  mix: #{mix.summary}" unless mix.summary.empty?
          lines << "  #{tips.length} tips (.tips): #{tips.first}" unless tips.empty?
          lines.join("\n")
        end

        def inspect
          "#<#{summary}>"
        end

        def pretty_print(q)
          q.text(inspect)
        end
      end

      # The block builder for templates (Genre.define, Genre.template,
      # Template#with): one method per part.  Other calls (grid, seq, chord,
      # events, scale, ...) go to MB::Sound, so kits and clips use the usual
      # DSL.  Re-declaring a kit, clip, role, knob, or scene replaces it.
      class Builder
        # Builds a Template named +name+ from the +block+, starting from
        # +base+ (a Template) if given.
        def self.build(name, title = nil, base: nil, &block)
          b = new(name, title, base)
          # (seqs in the block are written in the template's key, its root;
          # the maintainer, 2026-12-14: "Key them"; #setup sets that key, so
          # they play as written there and follow later key changes;
          # Sequence::Keyed.  Atonal until a key line, whatever the session
          # key: see #key)
          Sequence::Keyed.implying(b.written_key) { b.instance_exec(&block) } if block
          b.__template__
        end

        def initialize(name, title, base)
          @name = name
          @title = title
          @tempo_range = nil
          @meter = [4, 4]
          @phrases = []
          @kits = {}
          @clips = {}
          @roles = {}
          @scenes = {}
          @knobs = {}
          @buses = {}
          @sidechain = nil
          @mix = {}
          @tips = []
          @generator = nil
          like(base) if base
          @title = title if title
        end

        # Starts from another template (a name or a Template): copies every
        # part (later calls change them).
        def like(template)
          t = template.is_a?(Template) ? template : Genre[template]
          @title ||= t.title
          @about, @tempo, @tempo_range, @meter, @phrases, @key, @form, @sidechain =
            t.about, t.tempo, t.tempo_range, t.meter, t.phrases, t.key, t.form, t.sidechain
          @kits, @clips, @roles, @scenes, @knobs, @buses = t.kits.dup, t.clips.dup, t.roles.dup, t.scenes.dup, t.knobs.dup, t.buses.dup
          @mix = t.mix.to_h.compact
          @tips = t.tips.dup
          @generator = t.generator
          Sequence::Keyed.imply!(written_key)
          nil
        end

        # The template's title (a few words).
        def title(text)
          @title = text
        end

        # What the template is (a sentence or two; where it came from stays
        # in the comment above its Genre.define).
        def about(text)
          @about = text
        end

        # The default tempo (BPM) and the genre's usual +range+.
        def tempo(bpm, range: nil)
          raise ArgumentError, "tempo must be a positive number (got #{bpm.inspect})" unless bpm.is_a?(Numeric) && bpm > 0
          @tempo = bpm
          @tempo_range = range if range
        end

        # The time signature (e.g. `meter 7, 8`).
        def meter(beats, unit = 4)
          @meter = [beats, unit]
        end

        # Phrase lengths in bars (e.g. `phrases 8, 16, 32`).
        def phrases(*bars)
          @phrases = bars
        end

        # The key the template's material is written in: a mode and a root
        # (as for MB::Sound.scale: `key :minor, :f`).
        def key(mode, root)
          @key = [mode, root]
          Sequence::Keyed.imply!(written_key)
        end

        # The key the template's seqs are written in (Sequence::WrittenKey:
        # its root), or nil without a key.
        def written_key
          @key && Sequence::WrittenKey.of(@key[1])
        end

        # The song form: a `flow` block (see Form::Builder).
        def flow(&block)
          @form = Form.build(&block)
        end
        alias form flow

        # The template's generative form (G4; see Generator,
        # Template#generative, and Template#endless): a markov or lsystem
        # over the form's section names, each section's length per
        # occurrence (+bars+, or keywords; sections of the form left out
        # keep their length), +sections+ for Template#generative when the
        # source doesn't end by itself, material swaps (+use+) and scene
        # values (+scenes+) for the generated form.  `generator nil`
        # removes it.
        #
        #     generator lsystem(%i[intro body outro], body: { %i[build drop body] => 1, %i[build drop] => 2 }, generations: 3, seed: 1),
        #               bars: { intro: 16, build: 8, drop: [16, 32], outro: 16 }
        #
        # +source+ may be a section chain from the library (an L.flow entry
        # or what it built: `generator L.flow.techno_chain`,
        # `generator L.flow.techno_chain(seed: 4)`): its bars and sections
        # are the defaults, +bars+ and +sections+ change them.
        def generator(source, bars: {}, sections: nil, use: {}, scenes: {}, length: nil, **more)
          return @generator = nil unless source
          from = source.is_a?(Library::Entry) ? source : Library::Generators.origin(source)&.entry
          source = Library::Generators.source(source)
          bars = (Library::Generators.bars(from) || {}).merge(bars).merge(more)
          sections ||= from&.settings&.[](:sections)
          @generator = Generator.new(source: source, bars: bars, sections: sections, use: use, scenes: scenes, length: length)
        end

        # A drum Kit (e.g. `kit :drop, grid(16, kick: 'X.........X.....')`).
        def kit(name, kit)
          raise ArgumentError, "kit #{name.inspect}: needs a Sequence::Kit (got #{kit.class})" unless kit.is_a?(Sequence::Kit)
          @kits[name] = kit
        end

        # A Clip of material (a riff, chords, a hook).
        def clip(name, clip)
          raise ArgumentError, "clip #{name.inspect}: needs a Sequence::Clip (got #{clip.class})" unless clip.is_a?(Sequence::Clip)
          @clips[name] = clip
        end

        # A track role played by +patch+ (a preset name, or an MB::Sound
        # method taking a MIDI source); options as Genre::Role.  A nil patch
        # removes the role.
        def role(name, patch, **options)
          return @roles.delete(name) && nil if patch.nil?
          @roles[name] = Role.new(patch: patch, **options)
        end

        # A knob the scenes turn and roles' filter: options read (as
        # MB::Sound.knob: `knob :cut, (150.hz..8000.hz).at(2400.hz)`).
        def knob(name, default, **options)
          @knobs[name] = [default, options.freeze].freeze
        end

        # A scene: role names to kit or clip names (or :on, :off, :cut,
        # :keep, nil), knob values, and scene options (q:, fade:, others:).
        # `scene :x, nil` removes one.
        def scene(name, values = :none, **kwargs)
          return @scenes.delete(name) && nil if values.nil?
          @scenes[name] = kwargs.freeze
        end

        # One scene per layer for a looper's build-up: each scene named
        # after the track it adds, holding every layer so far (`layers beat:
        # :beat, bass: :bass_a, keys: :keys_a`).
        def layers(**track_material)
          so_far = {}
          track_material.each do |track, material|
            so_far[track] = material
            scene track, **so_far
          end
        end

        # A bus (Session::Buses) with its effect chain as steps, each an
        # Array [preset or GraphNode method name, *args, params] (like
        # #master's: `bus :hall, [:reverb, :hall, { mix: 1 }]`; none for a
        # plain group), feeding +to+ (another bus; the master by default).
        # Roles reach it with `to:` (all of their sound) or `send:` (a
        # level).  `bus :hall, nil` removes one.
        def bus(name, *steps, to: nil)
          raise ArgumentError, "Bus names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
          return @buses.delete(name) && nil if steps == [nil]
          list = steps.map { |st|
            unless st.is_a?(Array) && st[0].is_a?(Symbol)
              raise ArgumentError, "bus #{name.inspect}: each step is [method or preset name, *args, params] (got #{st.inspect})"
            end
            params = st.length > 1 && st[-1].is_a?(Hash) ? st[-1] : nil
            args = params ? st[1...-1] : st[1..]
            [st[0], args.freeze, (params || {}).freeze].freeze
          }
          @buses[name] = Bus.new(steps: list, to: to)
        end

        # What roles' duck: amounts key from: a track (a role's name) and,
        # with +only:+, the node of that name inside its graph (a drum voice
        # like :kick, or a silent trigger row), as `duck(:drums, only: :kick)`
        # reads it.
        #
        # With a +line+ (a clip, or a clip name), a trigger track instead
        # (SidechainMethods#sidechain): #setup makes track +track+, heard
        # only by the ducks, playing the line under every scene that
        # doesn't name it (`scene :breakdown, pump: :off` rests it; a
        # scene may give it another clip), keyed by +shape+ (:gate, the
        # default, or :impulse).  A clip given here joins the clips under
        # the track's name.  Declaring a sidechain again replaces it.
        #
        #     sidechain :drums, only: :kick
        #     sidechain :pump, grid(16, 'X.........X.....').loop(align: :launch)
        #     sidechain :pump, :pump_line, shape: :impulse
        def sidechain(track, line = nil, only: nil, shape: nil)
          raise ArgumentError, "sidechain names a track (got #{track.inspect})" unless track.is_a?(Symbol)
          raise ArgumentError, "only: names a node in the track (got #{only.inspect})" unless only.nil? || only.is_a?(Symbol)
          raise ArgumentError, 'A trigger line (sidechain :pump, clip) is its own track; only: is for reading a node in a role\'s track' if line && only
          raise ArgumentError, 'shape: is for a trigger line (sidechain :pump, clip, shape: :impulse)' if shape && !line
          unless shape.nil? || SidechainMethods::SHAPES.include?(shape)
            raise ArgumentError, "A template trigger line's shape: is #{SidechainMethods::SHAPES.map(&:inspect).join(' or ')} (got #{shape.inspect})"
          end
          if line && !line.is_a?(Symbol)
            unless line.is_a?(Sequence::Clip) || line.is_a?(Sequence::Kit)
              raise ArgumentError, "A trigger line is a clip or a clip name (got #{line.inspect})"
            end
            @clips[track] = line
            line = track
          end
          @sidechain = (line ? [track, only, line, shape] : [track, only]).freeze
        end
        alias pump sidechain

        # Target integrated loudness in LUFS (a number or a Range).
        def loudness(lufs)
          @mix[:loudness] = lufs
        end

        # True-peak ceiling (e.g. `true_peak -1.db`).
        def true_peak(db)
          @mix[:true_peak] = db
        end

        # Makes the low end mono below +hz+ (GraphNode#mono_below, the first
        # stage of the master chain): an option for club systems and vinyl,
        # not for headphone or ambient mixes.  `mono_below nil` removes it.
        def mono_below(hz)
          @mix[:mono_below] = hz
        end

        # Adds a step to the master chain: a mastering preset (`master
        # :club, lufs: -9`; see Mastering), an effect preset (`master
        # :dnb_master`), or a GraphNode method with its arguments (`master
        # :limit, ceiling: -1.db`).  Steps run in order; `master nil` clears
        # the chain.
        def master(name, *args, **params)
          return @mix[:master] = [] if name.nil?
          @mix[:master] = [*@mix[:master], [name, args.freeze, params.freeze].freeze]
        end

        # What the template's mastering preset measures in renders (see
        # Mastering::MEASURES): `measure :loudest, bars: 16` (the loudest
        # phrase), `measure :integrated` (the whole song), `measure :bars,
        # percentile: 0.25` (the bars' loudness distribution); `measure
        # nil` for the preset's own default.
        def measure(kind, bars: nil, percentile: nil)
          return @mix[:measure] = nil if kind.nil?
          unless Mastering::MEASURES.include?(kind)
            raise ArgumentError, "measure is #{Mastering::MEASURES.map(&:inspect).join(', ')} (got #{kind.inspect})#{Form.suggest(kind, Mastering::MEASURES)}"
          end
          raise ArgumentError, 'bars: goes with measure :loudest' if bars && kind != :loudest
          raise ArgumentError, 'percentile: goes with measure :bars' if percentile && kind != :bars
          @mix[:measure] = { measure: kind, loudest_bars: bars, percentile: percentile }.compact.freeze
        end

        # The master bus gain (e.g. `master_gain 0.db`).
        def master_gain(gain)
          @mix[:gain] = gain
        end

        # A practical tip (a sentence).
        def tip(text)
          @tips << text.dup.freeze
        end

        # Removes parts by name: `without roles: [:pluck], scenes: [:pullup]`.
        # Removed roles leave the scenes too.
        def without(roles: [], kits: [], clips: [], scenes: [], knobs: [], buses: [])
          roles.each { |n| @roles.delete(n) }
          @scenes = @scenes.transform_values { |v| v.except(*roles).freeze } unless roles.empty?
          kits.each { |n| @kits.delete(n) }
          clips.each { |n| @clips.delete(n) }
          scenes.each { |n| @scenes.delete(n) }
          knobs.each { |n| @knobs.delete(n) }
          buses.each { |n| @buses.delete(n) }
          nil
        end

        BUILDER_METHODS = [
          :like, :title, :about, :tempo, :meter, :phrases, :key, :flow, :form, :kit, :clip, :role, :knob,
          :scene, :layers, :bus, :sidechain, :pump, :loudness, :true_peak, :mono_below, :master, :master_gain, :tip, :without,
          :generator,
        ].freeze

        # (console commands work in the block: Internal::ForwardCommands)
        include Internal::ForwardCommands

        def inspect
          "#<MB::Sound::Genre::Builder #{@name.inspect}>"
        end

        # The finished Template (checked; see #__check__).
        def __template__
          raise ArgumentError, "Genre #{@name.inspect} needs a tempo" unless @tempo
          raise ArgumentError, "Genre #{@name.inspect} needs a flow" unless @form
          t = Template.new(
            name: @name, title: (@title || @name.to_s).dup.freeze, about: @about&.dup&.freeze,
            tempo: @tempo, tempo_range: @tempo_range, meter: @meter.dup.freeze, phrases: @phrases.dup.freeze,
            key: @key&.dup&.freeze, form: @form, kits: @kits.dup.freeze, clips: @clips.dup.freeze,
            roles: @roles.dup.freeze, scenes: @scenes.dup.freeze, knobs: @knobs.dup.freeze,
            buses: @buses.dup.freeze, sidechain: @sidechain,
            mix: Mix.new(**@mix), tips: @tips.dup.freeze, generator: @generator
          )
          __check__(t)
          t
        end

        private

        # (Internal::ForwardCommands: neither a builder method nor a
        # console command)
        def command_missing(name)
          raise NoMethodError, "Unknown genre template method #{name}#{Form.suggest(name, BUILDER_METHODS)}"
        end

        # Raises for scenes naming unknown roles, kits, or clips, form
        # sections without a scene, a missing sidechain track, buses and
        # routes that name no bus (or loop), a role filter that
        # isn't a knob, or a tempo outside its range.
        def __check__(t)
          where = "Genre #{t.name.inspect}"
          if t.tempo_range && !t.tempo_range.cover?(t.tempo)
            raise ArgumentError, "#{where}: tempo #{t.tempo} is outside its range #{t.tempo_range}"
          end
          t.scenes.each do |s, values|
            values.each do |k, v|
              next if SCENE_OPTIONS.include?(k) || t.knobs.key?(k)
              unless t.roles.key?(k) || k == t.trigger_track
                raise ArgumentError, "#{where}: scene #{s.inspect} names #{k.inspect}, which is neither a role nor a knob#{Form.suggest(k, t.roles.keys + t.knobs.keys)}"
              end
              # (a track hash's clip: names a kit or clip too: form-knobs-1)
              v = v[Arrangement::TRACK_HASH_CLIP] if v.is_a?(Hash)
              next unless v.is_a?(Symbol) && !SCENE_LITERALS.include?(v)
              next if t.kits.key?(v) || t.clips.key?(v)
              raise ArgumentError, "#{where}: scene #{s.inspect} plays #{v.inspect} on #{k.inspect}, which is no kit or clip#{Form.suggest(v, t.kits.keys + t.clips.keys)}"
            end
          end
          t.form.sections.each_value do |sec|
            next if sec.scene == false
            scene = sec.scene || sec.name
            raise ArgumentError, "#{where}: form section #{sec.name.inspect} has no scene #{scene.inspect}#{Form.suggest(scene, t.scenes.keys)}" unless t.scenes.key?(scene)
          end
          if (g = t.generator)
            g.source.form_states.each do |n|
              next if g.source.nonterminal?(n) && !g.bars.key?(n)
              scene = t.form.sections[n]&.scene
              next if scene == false
              scene ||= n
              raise ArgumentError, "#{where}: generator section #{n.inspect} has no scene #{scene.inspect}#{Form.suggest(scene, t.scenes.keys)}" unless t.scenes.key?(scene)
              unless g.bars.key?(n) || t.form.sections.key?(n)
                raise ArgumentError, "#{where}: generator section #{n.inspect} has no length (bars: { #{n}: 8 }, or a section of the form)"
              end
            end
            g.use.each do |from, to|
              [from, to].each do |m|
                raise ArgumentError, "#{where}: generator use: names #{m.inspect}, which is no kit or clip#{Form.suggest(m, t.kits.keys + t.clips.keys)}" unless t.kits.key?(m) || t.clips.key?(m)
              end
            end
            g.scenes.each_key do |s|
              raise ArgumentError, "#{where}: generator scenes: names #{s.inspect}, which is no scene#{Form.suggest(s, t.scenes.keys)}" unless t.scenes.key?(s)
            end
          end
          if (k = t.trigger_track)
            if t.roles.key?(k) || t.knobs.key?(k) || t.buses.key?(k)
              raise ArgumentError, "#{where}: trigger track #{k.inspect} is named like a #{t.roles.key?(k) ? 'role' : t.knobs.key?(k) ? 'knob' : 'bus'} (tracks, buses, and knobs share names)"
            end
            line = t.sidechain[2]
            raise ArgumentError, "#{where}: trigger line #{line.inspect} is no clip or kit#{Form.suggest(line, t.kits.keys + t.clips.keys)}" unless t.kits.key?(line) || t.clips.key?(line)
          elsif t.sidechain && !t.roles.key?(t.sidechain[0])
            raise ArgumentError, "#{where}: sidechain #{t.sidechain[0].inspect} must be a role's track#{Form.suggest(t.sidechain[0], t.roles.keys)}"
          end
          if t.roles.any? { |_, r| r.duck } && !t.sidechain
            raise ArgumentError, "#{where}: roles duck, but there is no sidechain (sidechain :drums, only: :kick)"
          end
          t.buses.each do |n, b|
            if t.roles.key?(n) || t.knobs.key?(n)
              raise ArgumentError, "#{where}: bus #{n.inspect} is named like a #{t.roles.key?(n) ? 'role' : 'knob'} (tracks, buses, and knobs share names)"
            end
            next unless b.to
            raise ArgumentError, "#{where}: bus #{n.inspect} feeds #{b.to.inspect}, which is no bus#{Form.suggest(b.to, t.buses.keys)}" unless t.buses.key?(b.to)
          end
          Genre.bus_order(t.buses) # (raises for loops)
          t.roles.each do |n, r|
            [*([r.to] if r.to), *r.sends.keys, *r.pre_sends.keys, *r.pre_mute_sends.keys].each do |b|
              next if t.buses.key?(b)
              raise ArgumentError, "#{where}: role #{n.inspect} routes to #{b.inspect}, which is no bus#{Form.suggest(b, t.buses.keys)}"
            end
            [*r.sends.values, *r.pre_sends.values, *r.pre_mute_sends.values].each do |v|
              next unless v.is_a?(Symbol) && !t.knobs.key?(v)
              raise ArgumentError, "#{where}: role #{n.inspect} sends at #{v.inspect}, which is no knob#{Form.suggest(v, t.knobs.keys)}"
            end
          end
          t.roles.each do |n, r|
            r.params.each do |k, v|
              next unless v.is_a?(Symbol) && !t.knobs.key?(v)
              raise ArgumentError, "#{where}: role #{n.inspect} param #{k}: names #{v.inspect}, which is no knob#{Form.suggest(v, t.knobs.keys)}"
            end
            next unless r.filter
            raise ArgumentError, "#{where}: role #{n.inspect} filters with #{r.filter.inspect}, which is no knob#{Form.suggest(r.filter, t.knobs.keys)}" unless t.knobs.key?(r.filter)
          end
        end
      end
    end
  end
end

require_relative 'genre/patches'
require_relative 'genre/dnb'
require_relative 'genre/jungle'
require_relative 'genre/ambient'
require_relative 'genre/funk'
require_relative 'genre/house'
require_relative 'genre/techno'

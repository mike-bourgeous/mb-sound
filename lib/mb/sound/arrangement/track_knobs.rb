module MB
  module Sound
    class Arrangement
      # Preset params become knobs on tracks (library-instruments-1, item 2;
      # the maintainer, 2026-10-28: "Params become knobs + curated"): when a
      # track's patch loads a graph document (`track :bass, :dnb_reese`, or
      # `preset :dnb_reese, midi: clip` inside a patch block), each of the
      # document's params that the patch doesn't give becomes the Session
      # knob :"bass/cutoff", at the param's value with its range and curve
      # (its Param), and the graph reads it (as `preset ..., cutoff:
      # knob` would), so the samples are the same until it is turned.
      # Turn, learn, scenes (`"bass/cutoff": 3000`), snapshots, undo,
      # takes, and set documents work on it like any knob.
      #
      # Params the patch gives (`preset :x, cutoff: 800`, a knob name, a
      # node) and params `bind` made follow a knob are not knobs.  Each
      # track has its own (two tracks playing dnb_reese: :"bass/cutoff" and
      # :"bass2/cutoff").  `preset` outside a track's patch (plain graphs,
      # scripts) makes none: the params stay numbers, until a named `bg`
      # player plays the graph (.follow_params: :"pad/cutoff").
      #
      # The track's name and Session reach `preset` through the patch's
      # build (Arrangement.counted wraps every track patch in .building).
      module TrackKnobs
        # Library entry families whose params a track playing one gets as
        # knobs, with the params that can be (read as nodes), by entry:
        # struck instruments' decay (Struck::KNOB_PARAMS), genre patches'
        # settings (Genre::PATCH_KNOBS; library-2, the maintainer
        # 2026-10-31: "Genre patches now"), generators' steering params
        # (gen-knobs-1, 2026-11-02: "Yes").  Other families' params stay
        # numbers (SQ-80's later, once its ban lifts; graph documents' are
        # all knobs, above).
        ENTRY_PARAMS = {
          struck: ->(_entry) { MB::Sound::Struck::KNOB_PARAMS },
          # (booms' voice settings and tail level; boom-1)
          boom: ->(_entry) { MB::Sound::Boom::KNOB_PARAMS },
          # (the melodic 808's voice settings; melodic-808-1)
          bass808: ->(_entry) { MB::Sound::Bass808::KNOB_PARAMS },
          genre_patch: ->(entry) { MB::Sound::Genre::PATCH_KNOBS.fetch(entry.name, {}).keys },
          # (generators' ranged params, read for each unit they steer; the clip, not the
          # patch, reads them: Library::Generators.track_clip; gen-knobs-1)
          generator: ->(entry) { MB::Sound::Library::Generators.knob_params(entry) },
          beat: ->(entry) { MB::Sound::Library::Generators.knob_params(entry) },
          # (kits by kind: the SoundFont kit's tune, read while the kit
          # builds, so a turn rebuilds the track; ux-friction-4)
          installed: ->(_entry) { %i[tune] },
          # (drum machines and fitted kits: the whole kit's tune and each
          # voice's settings, :"drums/tune" and :"drums/kick/decay"; the
          # voices read them live, the tune while the kit builds; values
          # given on the creation line, L.kit.tr909.tune(-6), are where they
          # start: Library::KitEntry.params; kit-tune-1)
          machine: ->(entry) { entry.params.keys },
        }.freeze

        # Params a family's effect presets don't give that are read as
        # knobs from the start on a track's insert (.insert_specs, mode
        # :pass): the declared default is what every shipped preset of the
        # family plays (measured: the knob at that value plays the preset's
        # samples, and turning it changes them; fx-knobs-2, 2026-12-13).
        INSERT_LIVE = {
          shape_db: %i[mix],
          flanger: %i[phase],
          phaser: %i[phase],
          torn_woofer: %i[cone flaps cap wind chuffs port rub screech pops damage fs q drive stiffen xmax intermod tear hole misalign winding
                          rub_tone screech_rate screech_tone pop_start pop_tone port_tone box],
        }.freeze

        # Start values of params whose preset value isn't a number on the
        # knob's scale ({ family => { param => ->(preset value) { number } } }):
        # a barber pole's :up and :down, the size of a reverb's Range or
        # Array of shifts (INSERT_SHAPE).
        INSERT_START = {
          phaser: { direction: ->(v) { { up: 1.0, down: -1.0 }.fetch(v, 1.0) } },
          reverb: { shift: ->(v) { GraphNode::Reverb.shift_size(v) }, diffusion_shift: ->(v) { GraphNode::Reverb.shift_size(v) } },
        }.freeze

        # The value a moved knob gives in place of a preset's Range or Array
        # ({ family => { param => ->(preset value, number) { value } } }):
        # the same shape at another size (the :rise reverb's 14..26 turned
        # from 20 to 10 is 7..13, still all up).
        INSERT_SHAPE = {
          reverb: { shift: ->(v, x) { GraphNode::Reverb.shift_at(v, x) }, diffusion_shift: ->(v, x) { GraphNode::Reverb.shift_at(v, x) } },
        }.freeze

        # Families whose presets give wet:/dry: levels and whose mix: param
        # applies a mix law on them ({ family => [law, ->(settings) { [dry,
        # wet] }] }; reverb-mix-1, the maintainer: "Derive initial mix from
        # wet/dry and vice versa depending on which was specified, so knobs
        # bound to either don't jump").  On a preset without mix:, the mix
        # knob starts at the mix that plays its wet/dry balance on the law
        # (BlendMethods.mix_of: the mix and a scale), and a turn gives the
        # effect wet: and dry: along the law times that scale instead of
        # mix: (BlendMethods.levels), so the first move steps the balance by
        # the move, not to the law's middle (a classic hall's first turn
        # dropped the output about 6 dB).  A preset that gives mix: keeps
        # its knob at that mix, as before.
        INSERT_MIX = {
          reverb: [GraphNode::Reverb::MIX_LAW, ->(set) { GraphNode::Reverb.preset_levels(set) }],
        }.freeze

        # What a moved knob's convert gives in place of its own setting
        # (other settings by name: a mix knob's wet: and dry:; INSERT_MIX).
        Settings = Data.define(:values)

        # The value a moved knob of a count gives its effect ({ family => {
        # param => ->(number) { value } } }); other counts (Integer
        # defaults or settings) round.
        INSERT_COERCE = {
          phaser: { stages: ->(x) { (x / 2.0).round.clamp(1, 16) * 2 }, lanes: ->(x) { x.round.clamp(1, 8) } },
        }.freeze

        # What a moved knob's setting needs beside it ({ family => { param
        # => rules } }), so a turn builds instead of raising: +with+ gives
        # other params too, at their knobs' values (a phaser's whistle
        # level needs oscillate:); +clear+ gives others nil, taking back
        # the preset's own (a barber pole's direction: goes when lanes:
        # turn); +drop+ leaves others' knobs out (a phaser's center: when
        # the whistle's pitch: sets it); +numbers+ gives others as numbers read while it builds
        # instead of live knobs (a flanger's :linear law takes fixed
        # delay: and range:); +unless_zero+ leaves it out while that
        # param's knob is at 0 (a flanger's noise rides its feedback).
        INSERT_RULES = {
          phaser: {
            level: { with: %i[oscillate] },
            pitch: { with: %i[oscillate], drop: %i[center] },
            lanes: { clear: %i[direction] },
            lean: { clear: %i[direction] },
            direction: { clear: %i[lanes lean] },
          },
          flanger: { law: { numbers: %i[delay range] }, noise: { unless_zero: :feedback } },
        }.freeze

        # Params that get no knob on a preset that sets one of the listed
        # settings, which the effect refuses beside them ({ family => {
        # param => [settings] } }): a reverb's damping beside the lofi's
        # lowpass.
        INSERT_CONFLICTS = {
          reverb: { damping: %i[lowpass] },
        }.freeze

        # How an effect's param is a knob on a track's insert (.insert_specs):
        # +name+, the knob's +param+ (a Param at the +start+ value), +mode+
        # (:pass gives the knob to the effect, which reads it live or while
        # it builds; :moved gives nothing while the knob is at +start+, so
        # the preset plays as it is, and the knob's value, read while the
        # effect builds, once it was turned: a turn rebuilds the track),
        # and +convert+ (a Proc making a moved knob's number the effect's
        # value: a choice, a musical length, a count; nil for the number).
        InsertParam = Data.define(:name, :param, :mode, :start, :convert)

        # One link of a track's effect insert building (Fx.call_link): the
        # library effect +entry+, the knob names its params take (+names+:
        # { param => knob name }, .insert_names), and their InsertParams
        # (+specs+: { param => InsertParam }).
        InsertLink = Data.define(:entry, :names, :specs)

        module_function

        # The params of library Entry +entry+ that a track playing it gets
        # as knobs (ENTRY_PARAMS), or nil for families without.
        def entry_params(entry)
          ENTRY_PARAMS[entry.family]&.call(entry)
        end

        # How each declared param of library effect +entry+ (an Entry, or a
        # composed effect's entry) is a knob when it is a link of a track's
        # effect insert (InsertParams, in declaration order; fx-knobs-2, the
        # maintainer, 2026-12-13: "numbers in a track's fx chain become
        # knobs the way an instrument preset's params do", then "Really
        # things should be fully tunable"): every one, starting where the
        # preset plays, so the insert sounds the same until a knob turns.
        # - A graph or rack document's params and knob lines: :pass (the
        #   knob reads at the document's value), as a track's instrument
        #   documents give theirs.
        # - A family preset's (L.fx.vintage) numeric params its settings
        #   give as numbers, and the family's INSERT_LIVE: :pass, at the
        #   preset's value.
        # - Every other one (a family default the preset may not play: a
        #   classic hall's mix and room_size; a musical length, 3.n16; a
        #   Symbol, :up; a count; a choice, :sine): :moved, its knob at the
        #   preset's value where it has one (a choice's index, a length in
        #   whole notes), else the declared default (INSERT_START).
        # A session rack's entry has the params of the library rack
        # document of its name that it was placed from (`fx :pad,
        # :dub_echo` places the dub_echo rack in the Session, whose entry
        # then answers to the name), else none: a rack the session defined
        # keeps its knobs, :"glue/drive", as `rack(:glue)` gives them.
        def insert_specs(entry)
          entry = entry.entry if entry.is_a?(Library::Composed)
          return [] unless entry.is_a?(Library::Entry) && entry.kind == :effect
          if entry.shelf&.name == :session
            return insert_spec_cache[entry] ||= (placed = placed_entry(entry)) ? insert_specs(placed) : [].freeze
          end
          # (kept per entry: every build of a track's chain names its knobs)
          insert_spec_cache[entry] ||= specs_of(entry).freeze
        end

        # Each entry's InsertParams (.insert_specs), weak by entry.
        def insert_spec_cache
          @insert_spec_cache ||= ObjectSpace::WeakKeyMap.new
        end

        # .insert_specs, made.
        def specs_of(entry)
          ps = entry.params
          if entry.family == :preset
            return ps.filter_map { |n, q| InsertParam.new(name: n, param: q, mode: :pass, start: q.default, convert: nil) if q.numeric? }
          end
          set = entry.settings || {}
          conflicts = INSERT_CONFLICTS.fetch(entry.family, {})
          ps.filter_map { |n, q| insert_spec(entry.family, n, q, set) unless conflicts.fetch(n, []).any? { |c| set.key?(c) } }
        end

        # The names of .insert_specs.
        def insert_params(entry)
          insert_specs(entry).map(&:name)
        end

        # The InsertParam of param +n+ (declared +q+) of a +family+ preset
        # with settings +set+, or nil when no knob can stand for it.
        def insert_spec(family, n, q, set)
          given = set.key?(n)
          v = set[n]
          if q.choices?
            i = q.range.index(given ? v : q.default) or return nil
            choices = q.range.dup.freeze
            kp = MB::Sound::Param.declare(n, i, range: 0..(choices.length - 1), description: "#{q.description || n} (#{choices.join(', ')})")
            return InsertParam.new(name: n, param: kp, mode: :moved, start: i, convert: ->(x) { choices[x.round.clamp(0, choices.length - 1)] })
          end
          return nil unless q.numeric?

          count = INSERT_COERCE.dig(family, n) || (q.stepped? ? ->(x) { x.round } : nil)
          plain = given && !v.is_a?(Sequence::Duration) && !v.is_a?(Symbol) && same_value?(v, q.default)
          if count.nil? && (plain || (!given && INSERT_LIVE.fetch(family, []).include?(n)))
            return InsertParam.new(name: n, param: q, mode: :pass, start: q.default, convert: nil)
          end

          if v.is_a?(Sequence::Duration)
            wn = v.whole_notes.to_f
            kp = MB::Sound::Param.declare(n, wn, range: [1 / 64.0, wn].min..[4.0, wn].max, curve: :exp,
                                               description: "#{q.description || n} (whole notes)")
            return InsertParam.new(name: n, param: kp, mode: :moved, start: wn, convert: ->(x) { Sequence::Duration.new(x) })
          end
          if n == :mix && !given && (law, levels = INSERT_MIX[family])
            dry, wet = levels.call(set)
            m0, scale = GraphNode::BlendMethods.mix_of(dry, wet, law)
            kp = MB::Sound::Param.declare(n, m0, range: q.bounded? ? q.range : nil, unit: q.unit, description: q.description)
            even = family == :reverb && !set[:makeup].equal?(GraphNode::Reverb::OldLevels::OWN)
            return InsertParam.new(name: n, param: kp, mode: :moved, start: m0, convert: ->(x) {
              d, w = even ? GraphNode::Reverb.balance(x, m0, dry, wet) : GraphNode::BlendMethods.levels(x, scale, law)
              Settings.new(values: { dry: d, wet: w })
            })
          end
          start = INSERT_START.dig(family, n)&.call(v)
          start ||= v if given && !v.is_a?(Symbol)
          start = q.default if start.nil?
          start = default_start(q) if start.nil?
          return nil if start.nil?
          kp = begin
            MB::Sound::Param.declare(n, start, range: q.bounded? ? q.range : nil, curve: q.curve == q.default_curve ? nil : q.curve, unit: q.unit,
                                               description: q.description)
          rescue ArgumentError, MB::Sound::Param::Error
            return nil
          end
          shape = INSERT_SHAPE.dig(family, n) if v.is_a?(Range) || v.is_a?(Array)
          InsertParam.new(name: n, param: kp, mode: :moved, start: MB::Sound::Param.magnitude(kp.default).to_f,
                          convert: shape ? ->(x) { shape.call(v, x) } : count)
        end

        # True if +a+ and +b+ are the same value (as numbers in their
        # base units).
        def same_value?(a, b)
          return false if a.nil? || b.nil?
          MB::Sound::Param.magnitude(a).to_f == MB::Sound::Param.magnitude(b).to_f
        rescue StandardError
          false
        end

        # A start for declared param +q+ without a default: 0 when its
        # range holds it, else the range's start (nil without a range).
        def default_start(q)
          return nil unless q.bounded?
          r = q.magnitude_range
          r.cover?(0.0) ? q.typed(0.0) : q.range.begin
        end

        # The library rack document a session rack's +entry+ was placed
        # from (an Entry of the same name on another shelf), or nil.
        def placed_entry(entry)
          Library.index.entries(kind: :effect, family: :preset, shadowed: true).find { |e| e.name == entry.name && e.shelf&.name != :session }
        end

        # { param => knob or value } for link +link+ (an InsertLink) of a
        # track's insert building (.inserting) of a family preset: :pass
        # params' knobs, and :moved params' values once their knobs left
        # their start (read while the effect builds: GraphNode.build_value,
        # so a turn rebuilds the track).
        def insert_values(link)
          track, session = current
          return {} unless track && session
          knobs = link.specs.to_h { |n, sp| [n, knob_for(session, track, sp.param)] }
          number = ->(m) {
            w = link.specs[m]
            x = GraphNode.build_value(knobs[m]).to_f
            w.mode == :moved && (x - w.start).abs <= 1e-9 * [w.start.abs, 1.0].max ? nil : (w.convert ? w.convert.call(x) : w.param.typed(x))
          }
          out = {}
          moved = []
          link.specs.each do |n, sp|
            k = knobs[n] or next
            if sp.mode == :pass
              out[n] = k
            else
              x = GraphNode.build_value(k).to_f
              next if (x - sp.start).abs <= 1e-9 * [sp.start.abs, 1.0].max
              v = sp.convert ? sp.convert.call(x) : sp.param.typed(x)
              v.is_a?(Settings) ? out.merge!(v.values) : out[n] = v
              moved << n
            end
          end
          rules = INSERT_RULES.fetch(link.entry.family, {})
          moved.each do |n|
            r = rules[n] or next
            if (z = r[:unless_zero]) && knobs[z] && GraphNode.build_value(knobs[z]).to_f == 0
              out.delete(n)
              next
            end
            Array(r[:with]).each { |m| out[m] = link.specs[m].mode == :pass ? knobs[m] : (number.(m) || link.specs[m].param.typed(link.specs[m].start)) if knobs[m] && !moved.include?(m) }
            Array(r[:numbers]).each { |m| out[m] = link.specs[m].param.typed(GraphNode.build_value(knobs[m]).to_f) if knobs[m] && link.specs[m].mode == :pass }
            Array(r[:clear]).each { |m| out[m] = nil unless moved.include?(m) }
            Array(r[:drop]).each { |m| out.delete(m) unless moved.include?(m) }
          end
          out
        end

        # The knob names of each link of effect chain +chain+ on track
        # +track+ (an Array by link: an InsertLink for a library effect with
        # params, nil for others): :"pad/fx/mix" (Session::Name.insert_param),
        # then :"pad/fx/mix2", ... for the next link with a param of that
        # name, skipping names the chain's bound blocks use (fx-recipes-1's
        # LiteralBinding.insert_knob_name), so each build names them alike.
        def insert_names(track, chain)
          used = {}
          (chain || []).each { |f| f.literal_bindings.each { |_, kn| used[kn] = true } if f.respond_to?(:literal_bindings) }
          (chain || []).map { |f|
            specs = insert_specs(f)
            next nil if specs.empty?
            names = specs.to_h { |sp|
              n = sp.name
              kn = Session::Name.insert_param(track, n)
              i = 1
              while used.key?(kn)
                i += 1
                kn = Session::Name.insert_param(track, :"#{MB::Sound::Param.full_name(n)}#{i}")
              end
              used[kn] = true
              [n, kn]
            }
            InsertLink.new(entry: f.is_a?(Library::Composed) ? f.entry : f, names: names.freeze, specs: specs.to_h { [_1.name, _1] }.freeze)
          }
        end

        # Runs the block as link +link+ (an InsertLink) of track +track+'s
        # effect insert building in +session+: library entries and the
        # documents they load make their params the knobs +link+ names
        # (.knob_for), and settings read while it builds are the track's
        # build knobs (GraphNode.build_value: turning one rebuilds the
        # track).  Reused knobs reset only when .insert_resetting names
        # them (a new effect in that place), never for a new instrument.
        def inserting(track, session, link, &block)
          reset = Thread.current[:mb_sound_insert_reset]
          Internal.with_local(:mb_sound_knob_reset, nil) {
            Session.with_context_fields(patch_track: [track, session, link, reset], &block)
          }
        end

        # The InsertLink of the effect insert link building on this
        # thread (.inserting), or nil.
        def insert_link
          Session.context&.patch_track&.[](2)
        end

        # Runs the block with the insert knobs in +names+ (knob names)
        # taking their params' values when reused (a new effect in that
        # place of a track's chain: Arrangement#fx).
        def insert_resetting(names)
          Internal.with_local(:mb_sound_insert_reset, names) { yield }
        end

        # The insert knob names of +new_chain+ on track +track+ whose link
        # isn't the same effect in +old_chain+ (see .insert_resetting).
        def insert_resets(track, old_chain, new_chain)
          was = insert_names(track, old_chain).compact.flat_map { |l| l.names.values.map { |kn| [kn, l.entry] } }.to_h
          insert_names(track, new_chain).compact.flat_map { |l| l.names.values.reject { |kn| was[kn] == l.entry } }
        end

        # The Session knob for knob +name+ of rack +rack+ (a knob line of
        # a rack document) while +rack+ is the library effect a track's
        # effect insert link applies (.inserting): the link's knob for that
        # param (.knob_for), or nil (the rack names its knob as usual).
        def rack_knob(rack, name)
          link = insert_link or return nil
          return nil unless rack.name && rack.name == link.entry.name && link.names.key?(name)
          param = link.specs[name]&.param or return nil
          track, session = current
          knob_for(session, track, param)
        end

        # { param => GraphNode::Knob } for the +names+ params of library
        # Entry +entry+ in the building track (see .knob_for), or {}
        # outside a track's patch build.
        def entry_knobs(entry, names)
          return names.filter_map { |n| (p = entry.params[n]) && [n, saved_number(p)] }.to_h if saving?
          track, session = current
          return {} unless track && session
          names.each_with_object({}) do |name, h|
            param = entry.params[name] or next
            k = knob_for(session, track, param)
            h[name] = k if k
          end
        end

        # Runs the block, which builds an instrument given +params+ ({ name =>
        # value }), and returns its value: what reads a knob among them in the
        # graph built says which params of the instrument it is
        # (GraphNode::Knob::Reader#declares; UI::Inspect puts the instrument's
        # cutoff on FILTER's first fader).
        def declaring(params)
          outer = Thread.current[:mb_sound_declaring]
          here = {}.compare_by_identity
          here.merge!(outer) if outer
          params.each { |name, k| here[k] = [*here[k], name].freeze if k.is_a?(GraphNode::Knob) }
          Thread.current[:mb_sound_declaring] = here
          yield
        ensure
          Thread.current[:mb_sound_declaring] = outer
        end

        # The params that knob +k+ is of the instrument building now
        # (.declaring), or nil.
        def declared_as(k) = Thread.current[:mb_sound_declaring]&.[](k)

        # The keywords library instrument Entry +entry+ is called with
        # (Entry#call): +kwargs+, plus the track's knobs for its
        # ENTRY_PARAMS the call doesn't give, when it is called while a
        # track's patch builds (take-friction-2: `track :bass do
        # L.inst.house_bass(it) end`, or inside a synth's voices, reads
        # :"bass/cutoff" as `track :bass, L.inst.house_bass` does; before,
        # the block's call built plain numbers, and knobs an earlier form
        # of the track made turned unheard).  +kwargs+ unchanged outside a
        # track's build and for other kinds (generators' knobs are read by
        # their clips; kits by kind through Instrument.patch).
        def call_kwargs(entry, kwargs)
          return kwargs unless entry.kind == :instrument && (current || saving?)
          names = entry_params(entry) or return kwargs
          free = names.reject { |n| kwargs.key?(n) }
          free.empty? ? kwargs : entry_knobs(entry, free).merge(kwargs)
        end

        # Runs the block as track +name+'s patch build in +session+ (see
        # .current).
        def building(name, session, &block)
          Session.with_context_fields(patch_track: [name, session], &block)
        end

        # [track name, Session] of the track patch building on this thread,
        # or nil.  The Session is the context's (a rehearsal sandbox's
        # copies), else the track's.
        def current
          name, session = Session.context&.patch_track
          return nil unless name
          [name, Session.context.session || session]
        end

        # Notes that the building track's patch read knob +knob+ while
        # building (GraphNode.build_value; see Arrangement::BuildKnobs), so
        # turning it rebuilds the track.  A read by the track's effect insert
        # is noted for its chain (Fx.for_track): it counts while the track has
        # those effects.  Nothing outside a track's build.
        def note_build_read(knob)
          track, session, chain = Thread.current[:mb_sound_insert_build]
          if track
            (Session.context&.session || session).arrangement.note_insert_knob(track, chain, knob.name) if knob.name
            return
          end
          track, session = current
          return unless track && session && knob.name
          session.arrangement.note_build_knob(track, knob.name)
        end

        # { param => GraphNode::Knob } for the params of graph Document
        # +doc+ (parsed) that +given+ (the params the patch gave) leaves
        # out, made or found in the building track's Session (see .knob_for);
        # {} outside a track's patch build.
        def params_for(doc, given)
          track, session = current
          return {} unless (saving? || (track && session)) && !doc.params.empty?
          decl = doc.declarations rescue (return {})
          doc.params.keys.each_with_object({}) do |name, h|
            next if given.key?(name)
            param = decl[name]
            next unless param.is_a?(MB::Sound::Param) && param.numeric?
            k = saving? ? saved_number(param) : knob_for(session, track, param)
            h[name] = k if k
          end
        end

        # True while a track's own code builds to be saved
        # (Library::TrackSound.save_code): what would be the track's knobs
        # are numbers named after their params, which the document writes as
        # its own `param` lines.
        def saving? = !Session.context&.params_declared.nil?

        # The number node for Param +decl+ while saving, at the track's value.
        def saved_number(decl) = number_node(decl, Session.context.params_declared.call(decl))

        # +value+ as the node a param outside a track is.
        def number_node(decl, value)
          v = value.to_f
          (decl.unit ? v.constant(unit: decl.unit) : v.constant).named(decl.name.to_s)
        end

        # A named player's knobs for the graph documents in +nodes+ (bg
        # presets get param knobs like tracks; the maintainer, 2026-10-30:
        # "Yes"): `bg :pad, preset(:dnb_pad, midi: clip)` makes each
        # document param the load left to its value the Session knob
        # :"pad/cutoff" (see .knob_for), and the param's Constants follow it
        # (GraphNode::Constant#follow): the same samples until it is turned.
        # Params given to `preset` (numbers, nodes, knob names), knob lines,
        # params the graph read while building (a knob couldn't change
        # them; GraphNode.build_value), and params already following are
        # left alone.  A player given another document's graph starts its
        # reused knobs at the new params' values ("Always reset", as a
        # track's new instrument does); the same document again keeps
        # turned ones.  While +name+ plays, reused knobs' new values are
        # collected instead ({ knob => value }, returned) for the new
        # graph's landing (see .land); otherwise they are set now and {} is
        # returned.  Nothing for unnamed players, outside a Session, or for
        # names with a "/" (CUE's :"acid/cue").
        def follow_params(session, name, nodes)
          return {} unless session && name.is_a?(Symbol) && !Session::Name.path?(name)
          found = GraphNode.graphs(Array(nodes))
          docs = found.grep(GraphNode::Constant).filter_map(&:param_of).uniq(&:object_id) # (also inside other nodes: preset(...).at(-6.db))
          return {} if docs.empty?

          free = docs.flat_map { |doc|
            decl = (doc.declarations rescue nil) or next []
            doc.params.filter_map { |pname, spec|
              next if spec[:given] || spec[:bound] || spec[:knob]
              param = decl[pname]
              next unless param.is_a?(MB::Sound::Param) && param.numeric?
              consts = (doc.knob_nodes[pname] || []).grep(GraphNode::Constant)
              next if consts.empty? || consts.any? { |c| c.following || c.build_read? }
              [param, consts]
            }
          }
          return {} if free.empty?

          paths = docs.map { |d| (d.path || d.name).to_s }.sort
          seen = (player_documents[session] ||= {})
          same = seen[name] == paths
          seen[name] = paths
          landings = {}
          build = -> {
            free.each { |param, consts|
              k = knob_for(session, name, param) or next
              consts.each { |c| c.follow(k) }
            }
          }
          deferred = session.players.key?(name) ? -> { deferring(landings) { build.call } } : build
          same ? deferred.call : resetting { deferred.call }
          landings
        end

        # Turns the knobs in +landings+ (from .follow_params, .deferring) to
        # their values at whole note +time+ (the new graph's landing; +after+
        # its start: Session#turn_with_sound), each journaled in the command
        # running now.
        def land(session, landings, time, after: nil)
          landings.each { |k, v| session.turn_with_sound(k, v, time, after: after) unless v == standing_value(k) }
        end

        # The number build knob +k+ has in the sound being built
        # (GraphNode.build_value): a turn of it, what the new patch gives it
        # (.deferring), what a line before it queued to land, or its own.
        # (init's sync on, then the init voice given again with other settings:
        # the knob went to 0 at the bar, over a voice built synced.)
        def build_number(k)
          return k.build_value if k.build_turned?
          (pending = Thread.current[:mb_sound_knob_landings]) && pending[k] || k.session&.landing_turn(k)&.first || k.build_value
        end

        # The documents each named player's knobs were made for ({ Session
        # => { name => [paths] } }, weak), so a player given another
        # document's graph resets its knobs.
        def player_documents
          @player_documents ||= ObjectSpace::WeakKeyMap.new
        end

        # The Session knob :"track/param" for +param+ (a document param's
        # Param), made at the param's value, or reused when the track had
        # one of that name (its instrument built again, or a new instrument
        # with a param of that name: the library picker's loads,
        # ui-scaffold-1).  A reused knob takes the new range and curve, and:
        # - left where its last instrument put it (untouched since
        #   TrackKnobs set it): the new param's value, so each instrument
        #   loaded sounds as designed (dnb_sub's 110 Hz cutoff doesn't
        #   carry into dnb_reese);
        # - turned (or set by a scene, a snapshot, a set document's knob
        #   line): keeps its value when the new range holds it, else the
        #   param's value.
        # While .deferring (a playing track given a new instrument), the
        # values are collected for its launch point instead of set now (the
        # old instrument plays on until then).  Nil if the name is taken by
        # something else.
        def knob_for(session, track, param)
          kname = knob_name(track, param.name) or return nil
          Thread.current[:mb_sound_knobs_made]&.<<(kname) # (.collecting)
          # (what the track's patch makes is its sound's, Session::Sounds; an
          # effect's and a clip's knobs are the track's: they stay while
          # instruments change)
          sound = insert_link ? nil : Session::Container.current
          sound = nil unless sound&.session.equal?(session) && sound.name == track
          existing = session.knob_named(kname)
          existing = sound.usable(kname, existing) if sound
          # (a knob the loading document's knob line made keeps its line's
          # value and spec: .owning)
          if existing && owned?(kname)
            sound ? sound.wants(existing) : existing.of_track = existing.sound.nil?
            return existing
          end
          default = knob_default(param)
          opts = { curve: curve_of(param), description: param.description, clamp: param.clamp }
          opts[:unit] = param.unit if param.unit # (a plain param's unit, 'oct': a map node's amount picks its curve by it)
          spec = GraphNode::Knob::Spec.new(name: kname, default: default, **opts)
          unless existing
            k = session.knob(kname, default, own: sound, **opts) or return nil
            k.of_track = sound.nil?
            preset_values[k] = spec.default
            written_values[k] = spec.default
            return k
          end
          note_written(existing, spec.default)

          pending = Thread.current[:mb_sound_knob_landings]
          reset = Thread.current[:mb_sound_knob_reset] || Session.context&.patch_track&.[](3)&.include?(kname)
          carry = !reset && !pending&.key?(existing) && !untouched?(existing) && (stands = standing_value(existing)).is_a?(Numeric) &&
                  spec.range.cover?(stands)
          had = session.sound_spec(existing)
          # (range: nil: the default's range replaces the old one)
          k = if had.range == spec.range && had.curve == spec.curve then existing
              elsif existing.implicit then session.knob(kname, default, range: nil, **opts) or return nil
              else session.respec_sound(existing, default: default, range: nil, **opts)
              end
          if pending&.key?(k)
            # (the same build again: its value was decided)
          elsif carry
            place(k, stands) if pending # (noted, so a second build of the patch keeps it)
          else
            place(k, spec.default)
            preset_values[k] = spec.default
          end
          k
        end

        # The knob name of param +pname+ for track +track+: an insert link's
        # (.inserting: :"pad/fx/mix2", nil for a param it doesn't name), else
        # the patch's (:"pad/mix", Session::Name.param).
        def knob_name(track, pname)
          link = insert_link
          link ? link.names[pname] : Session::Name.param(track, pname)
        end

        # Runs the block with knobs +names+ owned by the user (a set
        # document's knob lines, while it loads; take-friction-3, after the
        # set-load check of train 85 found its own knobs dropped by a
        # second track line, and its turned cutoff moved to an instrument's
        # default): .knob_for gives such a knob as it is, value and spec
        # untouched, and a track's new patch never drops one
        # (Arrangement#unread_track_knobs).  Nested loads add their names.
        def owning(names)
          outer = Thread.current[:mb_sound_owned_knobs]
          Internal.with_local(:mb_sound_owned_knobs, ((outer || []) + names).uniq.freeze) { yield }
        end

        # True if knob +name+ is owned by the user in the running load
        # (.owning).
        def owned?(name)
          Thread.current[:mb_sound_owned_knobs]&.include?(name) || false
        end

        # +run+ (a command that a scheduled block queues to run after it), as part
        # of the load that queues it, if one does: a set loaded at a bar.
        def in_load(run)
          names = Thread.current[:mb_sound_owned_knobs] or return run
          -> { Internal.with_local(:mb_sound_owned_knobs, names) { run.call } }
        end

        # True while a set document loads (.owning).
        def loading? = !Thread.current[:mb_sound_owned_knobs].nil?

        # Runs the block collecting into +list+ (an Array, returned) the
        # names of the knobs .knob_for makes or reuses in it: a track's
        # patch's own knobs, read or not by the graph it builds (a drum
        # machine's per-drum knobs for drums its clip doesn't play yet;
        # Arrangement#unread_track_knobs keeps them).
        def collecting(list = [])
          Internal.with_local(:mb_sound_knobs_made, list) { yield }
          list
        end

        # Runs the block with every reused knob .knob_for gives taking the
        # param's value, turned or not (a player given another document's
        # graph, a tuned patch opened afresh; the maintainer, 2026-10-30:
        # "Always reset"; a track's new instrument has knobs of its own:
        # Session::Sounds).
        def resetting
          Internal.with_local(:mb_sound_knob_reset, true) { yield }
        end

        # Runs the block collecting the values .knob_for gives reused knobs
        # into +list+ ({ knob => value }, yielded) instead of setting them
        # (see Arrangement#change_instrument, which turns them at the
        # track's launch point).
        def deferring(list = {})
          Internal.with_local(:mb_sound_knob_landings, list) { yield list }
        end

        # The value the instrument's code wrote for knob +k+ (its param's
        # default in the latest build), or nil (live knobs M1a: a panel
        # param's baseline; Session::Container).
        def written_value(k)
          written_values[k]
        end

        # What each knob's instrument wrote ({ knob => value }, weak; see
        # .written_value).
        def written_values
          @written_values ||= ObjectSpace::WeakKeyMap.new
        end

        # Notes that the latest build of +k+'s instrument wrote +value+: a
        # panel cell's re-run sees the code's new number (the code wins).
        def note_written(k, value)
          old = written_values[k]
          written_values[k] = value
          c = k.cell
          # (against what the cell has: undo of an instrument puts the cell's
          # number back and not this table's, so the same instrument again
          # looked unchanged, and a set printed its cutoff as an edit)
          old = c.written if c && c.written.is_a?(Numeric)
          c.next_written = value if c && !old.nil? && (old - value).abs > 1e-9 * [old.abs, 1.0].max
        end

        # The values TrackKnobs gave its knobs ({ knob => value }, weak), so
        # .knob_for can tell a knob left where an instrument put it from a
        # turned one.
        def preset_values
          @preset_values ||= ObjectSpace::WeakKeyMap.new
        end

        # What this module noted for the knobs named under track +name+ ({
        # knob => [.written_value, its .preset_values number] }), for
        # .restore_noted: part of the sound a refused line or an undo puts
        # back (Session::Container#sound_state).
        def noted(session, name)
          session.knobs.each_value.with_object({}.compare_by_identity) { |k, h| h[k] = [written_values[k], preset_values[k]] if Session::Name.under?(k.name, name) }
        end

        # Puts back +notes+ (.noted).
        def restore_noted(notes)
          notes.each { |k, (written, preset)|
            written.nil? ? written_values.delete(k) : written_values[k] = written
            preset.nil? ? preset_values.delete(k) : preset_values[k] = preset
          }
        end

        # True if knob +k+ is where TrackKnobs last put it.
        def untouched?(k)
          v = preset_values[k]
          now = standing_value(k)
          return false if v.nil? || !now.is_a?(Numeric)
          (now.to_f - v.to_f).abs <= 1e-9 * [v.to_f.abs, 1.0].max
        end

        # The value knob +k+ has in the sound a new build follows: the one a
        # line before it queued to land with its own
        # (Session::SoundEdits#landing_turn), else its latest value (the same
        # instrument's line twice in a bar carried the cutoff of the sound
        # still playing).
        def standing_value(k)
          # (an edit COMPARE has aside is the knob's value here, as without it)
          GraphNode::Knob.as_edited { k.session&.sound_number(k) || k.latest_value }
        end

        # Gives knob +k+ +value+: now (its next frame), or into the
        # .deferring list (which turns only values that differ).
        def place(k, value)
          pending = Thread.current[:mb_sound_knob_landings]
          if pending
            pending[k] = value
          elsif value != k.latest_value
            k.set(value, frame: k.next_frame)
          end
        end

        # The knob curve for +param+: its own, except that a plain-number
        # param whose name the Param names table types as a frequency or a
        # time (cutoff, attack, decay, release, ...; graph documents
        # saved from script options have plain numbers) turns on the
        # table's :exp curve when its range stays above 0, so a cutoff
        # moves evenly in pitch.
        def curve_of(param)
          c = param.curve
          return c unless c == :linear && param.type == :number && param.range && param.bounded?
          e = MB::Sound::Param.name_entry(param.name) or return c
          r = e[:range]
          exp = e[:curve] == :exp || (r && r.begin.is_a?(MB::Sound::Pitch))
          exp && MB::Sound::Param.magnitude(param.range.begin).to_f > 0 ? :exp : c
        end

        # A ranged default for +param+: its own range at its value (typed as
        # declared), else Param.for_value's range for its name around the
        # value.
        def knob_default(param)
          if param.range && param.bounded?
            param.range.at(param.default)
          else
            Param.for_value(param.name, param.default)
          end
        end
      end
    end
  end
end

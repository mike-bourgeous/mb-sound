require 'prism'

module MB
  module Sound
    module Library
      # A library entry written out as code to paste, run, and change (the
      # console's `ruby L.inst.acid`; the maintainer, 2026-12-24: "how to
      # inspect the source of a library preset, so personas can build their
      # own sounds from them"; design/notes/library.md, A sound's code).
      #
      # An instrument or kit prints as a `track :mine, clip, level: ... do
      # |midi|` that plays by itself, an effect as the `fx :mine` of that
      # track.  Settings a track has as knobs are `param` lines, the others
      # plain numbers; the rest is the code that builds the sound, read from
      # where it lives, never kept twice:
      #
      # - graph documents (`preset :x`): the document's own text
      # - genre patches: the method's body (Genre::Patches), its keywords
      #   as lines at its top
      # - struck instruments: their synth and `resonate`
      # - other class presets (reverbs, booms, drum machines): the call with
      #   every setting the preset gives written out
      #
      # What can't be written out (a sample's audio, a modal table, a
      # voice built by one word) stays a word, and a comment says so.
      module Source
        # The track the printed code makes, and its level (library
        # instruments play at -12 LUFS at unity).
        TRACK = :mine
        LEVEL = '-12.db'

        # What each role plays (Bench.role_of), as code.
        CLIPS = {
          bass: 'seq(A1, A1, R, A2, R, A1, C2, R, A1, R, G1, R, E1, R, G1, A1).n16.loop',
          lead: 'seq(A4, C5, E5, D5, C5, E5, G5.n4, F5, E5, D5, C5, B4.n4, A4.n4).n8.loop',
          pad: 'seq([A3, C4, E4], [F3, A3, C4], [C4, E4, G4], [G3, B3, D4]).n1.loop',
          keys: 'seq(R, [A3, C4, E4], R, [A3, C4, E4], R, [G3, B3, D4], [G3, B3, D4], R).n8.loop',
          drums: "grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', closed_hat: 'x.x.x.x.x.x.x.xx').to_clip",
          texture: 'seq(A3).n1.loop',
          boom: 'seq(G1, R, E1, R).n1.loop',
        }.freeze

        # Clips for sounds whose point their role's clip misses: a 303 line
        # needs its slides (~), its accents (!), and the gaps that `acid`
        # leaves between the others, where the filter closes.
        OWN_CLIPS = {
          funk_perc: "grid(16, maracas: 'x.xxx.xxx.xxx.xx', low_conga: 'x..x......x..x..', cowbell: '....x.......x...').to_clip",
          acid: 'acid(A1, A1, !C2, A1, R, E2, ~A2, A1, !G1, A1, R, A1, ~E2, C2, !A1, R).loop',
        }.freeze

        # Words in printed code whose insides stay inside: [pattern, comment].
        INSIDE = [
          [/\bresonate\(:(\w+)/, ->(m) { "the :#{m[1]} resonator is a table of partials; ruby L.inst.#{m[1]} writes it out" }],
          [/\bsq80\(/, ->(_) { 'the voice itself is the sq80 command; its settings are what you change' }],
          [/\b(tr808|tr909)\(/, ->(m) { "the drum voices are the #{m[1]} command's; their settings are what you change" }],
          [/\bwavetable\(:(\w+)/, ->(m) { "the :#{m[1]} wavetable stays a name" }],
          [%r{Sample\["(?:[^"]*/)?assets/}, ->(_) { 'its sound is the recording in this file; any other Sample goes in its place' }],
        ].freeze

        # What a printed entry has: +params+ and +body+ (lines inside it), +input+ (the
        # block's argument), +notes+ (comments above), and +after+ (lines
        # below it).
        Parts = Data.define(:params, :body, :input, :notes, :after) do
          def initialize(params: [], body:, input: 'midi', notes: [], after: []) = super
        end

        module_function

        # The code of +entry+ (a Library::Entry, or a Composed: an effect
        # with more after it).  Kinds with no graph of their own to write
        # out (generators, envelopes, masters, sets) print the line that
        # uses them.
        def text(entry)
          if entry.is_a?(Composed)
            return "# (#{entry.entry.head_path} with more after it; ruby #{entry.entry.head_path} writes that one out)\nfx #{TRACK.inspect}, #{entry.to_ruby}"
          end
          kind = entry.kind
          return kit(entry) if kind == :kit
          unless WRITTEN.include?(entry.family) && %i[instrument effect].include?(kind) && (entry.family != :preset || document?(entry) || entry.source)
            return "# #{entry.head_path}#{": #{entry.about}" if entry.about}\n# (a #{kind}: this line uses it; help #{entry.head_path} has its settings)\n#{entry.to_ruby}"
          end
          parts = parts_of(entry)
          block(entry, parts, open_line(entry, parts)).join("\n")
        end

        # The lines of +entry+'s +parts+ as the block that +open+ begins, what
        # it is and what stays inside as comments above.
        def block(entry, parts, open)
          effect = entry.kind == :effect
          code = [*parts.params, *([''] unless parts.params.empty?), *parts.body]
          inside = INSIDE.filter_map { |re, about| (m = code.join("\n").match(re)) && about.(m) }
          [
            "# #{entry.head_path}#{": #{entry.about}" if entry.about}".gsub(/\s*\n\s*/, ' '),
            *("# (#{TRACK.inspect} is the track it goes on)" if effect),
            *[*parts.notes, *inside].map { |n| "# (#{n})" },
            open,
            *code.map { |l| l.empty? ? l : "  #{l}" },
            effect ? '}' : 'end',
            *parts.after,
          ]
        end

        # The line that opens the block.
        def open_line(entry, parts)
          return "fx #{TRACK.inspect}, ->(#{parts.input}) {" if entry.kind == :effect
          "track #{TRACK.inspect}, #{clip(entry)}, level: #{LEVEL} do |#{parts.input}|"
        end

        # The clip +entry+ plays, as code.
        def clip(entry)
          return OWN_CLIPS[entry.name] if entry.shelf.shipped? && OWN_CLIPS.key?(entry.name)
          return kit_clip(entry) if entry.kind == :kit
          return struck_clip(entry) if entry.family == :struck
          CLIPS.fetch(Bench.role_of(entry))
        end

        # The demo beat on the voices +entry+ has.
        def kit_clip(entry)
          rows = Audition.kit_rows(entry, Audition::KIT_DEMO)
          "grid(16, #{rows.map { |k, v| "#{k}: '#{v}'" }.join(', ')})#{'.to_clip' if entry.family == :installed}"
        end

        # An arpeggio near the resonator's own pitch.
        def struck_clip(entry)
          up = ((Struck.home_note(entry.name).number - 60) / 12.0).round.clamp(-2, 2)
          "seq(#{%w[C4 E4 G4 C5].map { |n| "#{n[0]}#{n[1].to_i + up}" }.join(', ')}).n8.loop"
        end

        # The Parts of +entry+, by where its code lives.
        def parts_of(entry)
          parts =
            if entry.family == :genre_patch then PatchMethod.parts(entry)
            elsif entry.family == :preset && document?(entry) then DocumentText.parts(entry)
            elsif entry.family == :preset && entry.source then DocumentText.statement(entry)
            elsif entry.family == :struck then struck(entry)
            else call(entry)
            end
          inner = Variants.split(entry)[1]
          return parts if inner.empty?
          parts.with(after: [*parts.after, *inner.map { |k, v| "turn #{Session::Name.join(TRACK, k).inspect}, #{RubyValue.text(v) || v.inspect}" }])
        end

        def document?(entry)
          entry.settings.is_a?(Hash) && entry.settings[:document] && entry.location && File.file?(document_path(entry))
        end

        def document_path(entry) = File.expand_path(entry.location.to_s)

        # `cutoff = param :cutoff, (40.0..4000.0).at(300.0), ...` for Param +p+.
        def param_line(p, name = p.name) = "#{name} = #{p.with(name: name.to_sym).to_ruby}"

        def struck(entry)
          s = entry.settings
          res = s[:resonator] || entry.name
          p = entry.params
          preset = GraphNode::ModalResonator.from_preset(res)
          opts = { decay: 'decay', beat: value(MB::Sound::Param.magnitude(p[:beat].default)), spread: (value(s[:spread]) if s[:spread]), **glide(preset) }.compact
          level = s[:level] || Struck::LEVELS.fetch(entry.name) { Struck::LEVELS.fetch(res, 1.0) }
          Parts.new(
            params: [param_line(p[:decay])],
            body: [*modes_lines(preset), '', "synth(midi, voices: #{p[:voices].default}) { |v|",
                   "  v.trigger.resonate(modes, v.freq, #{opts.map { |k, v| "#{k}: #{v}" }.join(', ')})", "} * #{value(level)}"]
          )
        end

        # A resonator preset's glide settings, where it has them.
        def glide(preset)
          return {} if preset.glide.nil? || preset.glide == 0
          { glide: value(preset.glide), glide_time: value(preset.glide_time) }
        end

        # `modes = [...]`, a line for each of the resonator's partials.
        def modes_lines(preset)
          ["# each partial: [times the pitch, level, ring time (times decay), beat (times beat; nil: none)#{', how slowly it swells in' if preset.modes.any? { |m| m.length > 4 }}]", 'modes = [', *preset.modes.map { |m| "  #{m.map { |x| value(x) }.join(', ').then { |t| "[#{t}]" }}," }, ']']
        end

        # The word that applies each family's presets.
        WORDS = {
          reverb: :reverb, chorus: :chorus, squeeze: :squeeze, flanger: :flanger, rotary: :rotary, smash: :room_smash, torn_woofer: :torn_woofer,
          shape_db: :shape_db, chebyshev: :chebyshev, phaser: :phaser, delay: :tape_echo, resonator: :resonate, boom: :boom, bass808: :bass808,
        }.freeze

        # Families written out (documents that are sets print their line).
        WRITTEN = [*WORDS.keys, :preset, :genre_patch, :struck].freeze

        # A class preset as its call with every setting it gives written
        # out: a sound's as `param`s where a track has knobs.
        def call(entry)
          word = WORDS[entry.family] or raise ArgumentError, "#{entry.head_path} (#{entry.family}) can't be written out yet; its line is #{entry.to_ruby}"
          return effect(entry, word) if entry.kind == :effect

          mod = Library.families[entry.family].owner
          knobs = mod::KNOB_PARAMS
          all = mod.settings(entry.name)
          params = entry.params
          Parts.new(
            params: all.keys.select { |k| knobs.include?(k) }.map { |k| param_line(params[k]) },
            body: call_lines("#{word}(midi, ", entry.name.inspect, all.to_h { |k, v| [k, knobs.include?(k) ? k.to_s : value(v)] }),
            notes: ["the voice itself is the #{word} command; its settings are what you change"]
          )
        end

        # An effect preset's call.  A squeeze's bands and a chorus's tables
        # aren't options of theirs: the options that say the same go in.
        def effect(entry, word)
          s = entry.settings.to_h
          notes = []
          name = entry.name.inspect
          case entry.family
          when :chorus
            notes << 'its two LFOs run at 0.513 and 0.863 Hz; rate: sets the first and scales the other' if s[:rates].length > 1
            s = { rate: (s[:rates][0] if s[:rates].length == 1), depth: 1, delay: "#{value((s[:min] * 1000).round(4))}.ms..#{value((s[:max] * 1000).round(4))}.ms", dry: 1, wet: 1 }.compact
          when :squeeze
            notes << 'its three bands\' thresholds and ratios stay inside; sig.bands(120, 2500) { |lo, mid, hi| ... } with a compress on each builds your own'
            s = { depth: s[:depth], time: 1.0, upward: 1.0, downward: 1.0, split: s[:split] }
          when :reverb
            # (one from before set format 50, at its network's own level)
            if s[:makeup].equal?(GraphNode::Reverb::OldLevels::OWN)
              s = s.except(:makeup)
              s = GraphNode::Reverb::OldLevels.leveled(s, GraphNode::Reverb::OldLevels.level(entry.name, s))
            end
          when :shape_db
            name = value(s[:points])
            s = s.except(:points)
          when :resonator
            notes << "it rings at one pitch, whatever goes in; #{Struck.entry_for(entry)&.head_path || 'struck(clip, name)'} plays it from notes"
            preset = GraphNode::ModalResonator.from_preset(entry.name)
            body = [*modes_lines(preset), '', "sig.resonate(modes, #{value(preset.pitch)}, decay: #{value(preset.decay)}, beat: #{value(preset.beat)}#{glide(preset).map { |k, v| ", #{k}: #{v}" }.join})"]
            return Parts.new(input: 'sig', notes: notes, body: body)
          when :torn_woofer, :phaser, :delay
            notes << "a track reads #{entry.head_path}'s settings through its knobs: these are the same numbers, the sound the same to within -100 dB"
          end
          Parts.new(input: 'sig', notes: notes, body: call_lines("sig.#{word}(", name, s.transform_values { |v| v.is_a?(String) ? v : value(v) }))
        end

        # A kit: its voices' settings, one line each, on the entry (the
        # voices are blocks of drum code, their own files).
        #
        # +head+ is the line's start, before the kit, +tail+ what comes after it.
        def kit(entry, head: "track #{TRACK.inspect}, #{kit_clip(entry)}", tail: ", level: #{LEVEL}")
          voices = {}
          tune = nil
          entry.params.each do |k, p|
            v = MB::Sound::Param.magnitude(p.default)
            voice, setting = Session::Name.split(k)
            setting ? (voices[voice] ||= {})[setting] = v : tune = v
          end
          # (what else it was given: `shuffle: 2`, a node inside a drum)
          own = {}
          entry.given.except(*KitEntry::OWN).each do |k, v|
            if v.is_a?(Hash) then v.each { |x, y| (voices[k.to_s] ||= {})[x] = y unless entry.params.key?(Session::Name.join(k, x).to_sym) }
            elsif !entry.params.key?(k) then own[k] = v
            end
          end
          args = ["tune: #{value(tune)}", *own.map { |k, v| "#{k}: #{value(v)}" }, *voices.map { |n, h| "#{n}: { #{h.map { |k, v| "#{k}: #{value(v)}" }.join(', ')} }" }]
          bare = entry.given.empty? ? entry : entry.copy(given: {})
          where = entry.family == :installed ? 'it plays recordings, which stay inside; a sampler plays yours (help :sampler)' : 'the voices are drum code of their own, in lib/mb/sound/drums/; kit { voice(:kick) { |h| ... } } makes one (help :drums)'
          head = "#{head}, #{bare.head_path}.with("
          moved = ".transpose(#{entry.given[:transpose]})" if entry.given[:transpose]
          return ["# #{entry.head_path}: #{entry.about}", "# (#{where})", "#{head}#{args[0]})#{moved}#{tail}"].join("\n") if args.length == 1
          ["# #{entry.head_path}#{": #{entry.about}" if entry.about}", "# (#{where})",
           head, *args.map { |a| "  #{a}," }, ")#{moved}#{tail}"].join("\n")
        end

        # `sig.reverb(:hall, decay: 3.5, ...)`, on lines of about 100
        # characters.
        def call_lines(open, name, settings)
          args = settings.map { |k, v| v == k.to_s ? "#{k}:" : "#{k}: #{v}" }
          one = "#{open}#{[name, *args].join(', ')})"
          return [one] if one.length <= 100
          rows = args.each_with_object([+'']) { |a, r| r.last.length + a.length > 96 ? r << +"#{a}, " : r.last << "#{a}, " }
          ["#{open}#{name},", *rows.map { |r| "  #{r.rstrip}" }].tap { |l| l.last.delete_suffix!(',') } << ')'
        end

        def value(v) = RubyValue.text(v) || v.inspect
      end
    end
  end
end

require_relative 'source/patch_method'
require_relative 'source/document_text'
require_relative 'source/turned'

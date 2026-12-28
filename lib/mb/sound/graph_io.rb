require 'pathname'

module MB
  module Sound
    # Graph documents: saving graphs as `.mbg.rb` files and loading them
    # back without running them as Ruby (design/notes/graph_io.md, phase 2).
    #
    # A document is the Ruby that GraphNode#to_ruby prints, after a short
    # header:
    #
    #     # mb-sound graph document: ...
    #     graph 2, name: "dark_hall", kind: :effect, saved: "2026-10-11T14:02:11Z", mb_sound: "0.12.0"
    #     inputs :input
    #     param :mix, 0.4, range: 0.0..1.0
    #
    #     input.reverb(:hall, mix: mix).softclip
    #
    # Loading parses it with Prism and walks the syntax tree (Loader):
    # literals, unit methods (.hz .db .ms .n8 .oct ...), Note constants,
    # the library's node classes, local variables, build blocks (synth
    # lanes, feedback loops, delay inserts), per_voice/per_channel, and DSL
    # calls checked against the recorded surface (Registry) and made with
    # public_send.  No if/case/loops/def/class, globals, instance
    # variables, backticks, send, eval, or const_get; anything else is a
    # GraphIO::LoadError naming the line, with a did_you_mean hint.
    #
    # Runtime blocks (`proc { |buf| buf * 0.5 }`) load when their bodies
    # stay within a safe subset (arithmetic and math on their own
    # parameters), else from named procs (`&named_proc(:fold)`, registered
    # with MB::Sound.named_proc), else only with `trust: :code`.
    #
    # Console (bin/sound.rb): `save :dark_hall, graph`, `preset :dark_hall,
    # input: mic, mix: 0.6`, `presets`, `ruby node` (to_ruby).
    module GraphIO
      # The document format version written by GraphIO.dump; documents of
      # newer versions don't load.  Format 2 (2026-10-13) marks seeds drawn
      # when the graph was built as `seed: drawn_seed(N)`; seeds: :fresh
      # redraws only those, keeping seeds the code gave (in format 1
      # documents, and in text without a header, every seed counts as
      # drawn).  Format 3 (2026-10-14) reads bare numbers given to
      # dynamics levels, gains, and compander points as linear gains, like
      # gains everywhere else (dB is written -12.db); older documents load
      # with their old meaning (bare levels at 0 and below and every bare
      # gain or point in dB, warning once; see
      # GraphNode::DynamicsMethods.from_old_document).  Format 4
      # (2026-10-17) marks two changes made together: sums ring until every
      # input ends (omnibus8, GraphNode#ring; graphs of older documents are
      # built with sums ending with their first input, as they were saved,
      # GraphNode::Mixer.with_ring(:first); set documents' graphs and track
      # patches too, also when patches build later at launch (omnibus9),
      # and their recipes print .ring(:first), so saving them again as
      # format 4 keeps the ending), and typed inputs (racks R2: `inputs
      # sig: :audio, side: :audio`; `inputs :midi` still loads, as notes,
      # other names as audio), `outputs :audio`, and rack documents (`graph
      # 4, kind: :effect, rack: :arack`, whose knob lines are the rack's
      # knobs); graphs using named racks carry their definitions.  Format 5
      # (param-1, 2026-10-24) writes `param` and `knob` lines as
      # MB::Sound::Params print them: typed values (2400.hz, -12.db) and
      # ranged defaults (`knob :cut, (150.hz..8000.hz).at(2400.hz)`), plus
      # `clamp: false`; older documents' `range:` lines still load.  Format
      # 6 (parity-1, 2026-10-30) gives clips' (and Seqs') #shift its own
      # meaning: it moves notes without wrapping (dropping those that leave
      # the clip), where it was an alias of #rotate (wrapping); `.shift(`
      # calls on clips in older documents load as `.rotate(`.  Format 7
      # (printers-1, 2026-10-30) prints every value through
      # MB::Sound::RubyValue: Rationals as `3/4r` and whole ones as `3r`
      # (forms, tempo maps, and genre values printed whole Rationals as
      # Integers), rack `using` knob values exactly; older documents load
      # as before (`3r/4` and `3/4r` are the same Rational, and their
      # Integers stay Integers).  Format 8 (lib-gen-1, 2026-10-31) calls
      # the library's generators: a clip or chain an L.gen or L.flow entry
      # built prints as that call (`L.gen.beat.techno(seed: 3)`,
      # `L.flow.techno_chain.()`), which older mb-sound can't read (it
      # stops at the format line instead of an unknown name `L`).  Format
      # 9 (tempo-3, 2026-11-01; "bpm = base, tempo = live") writes a
      # scene's or section's tempo as `tempo:` (a change where it lands)
      # and a scene block's tempo change as `tempo`; `bpm` sets the song's
      # base tempo.  Older documents' scene and section `bpm:` values and
      # scene blocks' `bpm` lines load as `tempo:` and `tempo`.  Format 10
      # (prefader-sends-1, 2026-11-10) writes pre-fader and pre-mute sends
      # as `track :lead, pre_send: { verb: -12.db }` and `pre_mute_send:`,
      # which older mb-sound doesn't know (it stops at the format line
      # instead).  Format 11 (metadata-2, 2026-11-11; the maintainer chose
      # the bump) carries descriptive metadata: a `meta: { ... }` keyword
      # on the `graph` line, `.note(...)` calls, and inline comments read
      # as notes (GraphIO::Comments); older documents' comments stay
      # comments.  Format 15 (form-knobs-1, 2026-11-22) prints a scene's
      # or section's knob values of a track as its track hash (`drums: {
      # clip: beat, energy: 0.8 }` for `drums: beat, "drums/energy": 0.8`),
      # and `over: :section` ramps, which older mb-sound reads as a track
      # given a Hash (it stops at the format line instead); older
      # documents' quoted keys load as before.  (Numbered 15 after
      # drum-gen-1's 14, :beat_family, by the 2026-11-22 merge train.)
      # Format 16 (midi-one-based-1, 2026-11-22; the maintainer's "yes"
      # to channels and programs counted from 1 everywhere a person types
      # or sees them): MIDI channel arguments print counted from 1
      # (`riff.stream(channel: 2)`, `.channel(10)`, `cc(1, channel: 2)`);
      # older documents' 0-based ones load shifted by one (Loader
      # #old_midi_arguments; MIDI::Channel).  Format 17 (fixes-21,
      # 2026-12-01; the maintainer: "tween" as a word doesn't imply
      # looping): `tween` plays once by default, so looping tweens print
      # `loop: true`; older documents' tweens without `loop:` load with
      # `loop: true` (Loader#old_tween_arguments), which since tween-loop-1
      # (2026-12-27) starts over at the last value, not a step later.
      # The same format raised the :hot mastering preset's softclipper 3 dB
      # (the maintainer, 2026-12-03); older documents' `:hot` without
      # `clip_limit:` load with `clip_limit: 0.db` (Loader#old_hot_arguments).
      # Format 18 (chop-gen-1, 2026-12-03): event rows may carry a
      # reverse mark (`[0r, 1/16r, 38, 1.0, { reverse: true }]`,
      # Sequence::Event#reverse), which older mb-sound refuses as an
      # unknown mark; nothing older changes.
      # Format 19 (voice-ends-1, 2026-12-05; the maintainer's Bench
      # verdict on piano-voices-1): sampler instruments end voices with
      # their sound by default (Sampler::Instrument::DEFAULT_ENDS
      # :envelope), so instruments print `ends: :sample` when they keep
      # the earlier behavior and nothing by default; older documents'
      # `sf2(...)` (with a preset), `sfz(...)`, `Sampler::Instrument.new`
      # and `.layered` calls without `ends:` load with `ends: :sample`, as
      # they played then (Loader#old_ends_arguments).
      # Format 22 (sf2-dc-1, 2026-12-07; the maintainer's decision of
      # 2026-12-06): SoundFont instruments remove DC by default (a 10 Hz
      # one-pole highpass after their voices sum; Sampler::Instrument::DC),
      # so they print `dc: :keep` when they keep it and nothing by default;
      # older documents' `sf2(...)` calls with a preset and without `dc:`
      # load with `dc: :keep`, as they played then (Loader#old_dc_arguments).
      # Format 23 (fx-entries-1, 2026-12-09; the maintainer's "Chain on
      # entries"): a library effect followed by DSL methods (a
      # Library::Composed) prints as written in set documents, as a
      # track's `fx: L.fx.room_smash.limit` (alone or in a list) and as
      # `master L.fx.room_smash.limit(ceiling: -1.db)`; documents walk
      # L.fx and L.master to those (Registry::EFFECT_HEADS), which older
      # mb-sound refuses as an unknown call; nothing older changes.
      # Format 24 (ux-friction-11, 2026-12-09; the maintainer: "Release on
      # note off by default, option for one-shot"): a Sample on the keys
      # (`Sample[...].instrument`) ends each note at its note-off with a
      # short release, prints as written (`.instrument(one_shot: true)` for
      # the earlier behavior; before, it printed as an Instrument.new
      # block), and older documents' `Sample#instrument` calls without
      # `one_shot:` load with `one_shot: true`, as they played then
      # (Loader#old_release_arguments).
      # Format 25 (clip-editor-2, 2026-12-12; the maintainer's "seq when
      # possible"): a clip without a recipe (a note edit, a capture, a
      # Clip.new) prints as `seq(C3, E3, G3.n4).n8.loop` when its notes fit
      # a seq (Sequence::SeqLiteral), else as events(...) with note names
      # for note numbers (`[0r, 1/8r, C3, 0.75]`; Event.from_row reads a
      # Note as its number); older documents' numbers load as before.
      # Format 26 (midi-params-1, 2026-12-12; the maintainer's "NRPN and
      # MSB/LSB support"): a knob's controller may be an RPN or NRPN by
      # its 14-bit number (`cc: { nrpn: 151 }`, `cc: { rpn: 0 }`; the
      # MSB:LSB halves `{ nrpn: [1, 23] }` load too and print back as the
      # number: the maintainer's "14-bit, halves beside", 2026-12-12) or a
      # 14-bit controller pair (`cc: [1, 33]`; MIDI::ParamNumber#to_ruby), and a plain controller may be pinned
      # to 7 bits (`cc: 1, bits: 7`; a controller 0..31 otherwise follows
      # its pair once detected), which older mb-sound refuses; nothing
      # older changes.
      # Format 27 (fx-recipes-1, 2026-12-13; the maintainer's "Print as
      # Ruby" for a track's effects): a track's effect blocks save as
      # lambdas built on a stand-in input (`fx: ->(sig) { sig.lp4(900) }`,
      # alone or in a list beside effect names; GraphIO::SetWriter
      # #fx_value), which the loader builds like patch blocks
      # (Loader#fx_lambdas); blocks written with `it` or `_1` print as
      # written (`-> { it.lp4(900) }`, `track(:pad) { it.synth { ... } }`).
      # Older mb-sound refuses those (a lambda calling DSL methods is
      # outside its runtime subset; `it` was refused); older documents had
      # no effect blocks (a set holding one couldn't be saved), so nothing
      # older changes.
      # Format 28 (kit-tune-1, 2026-12-13): a track playing a kit entry
      # given settings its knobs don't hold saves the entry as Ruby
      # (`track :drums, drums, L.kit.tr909.transpose(2)`; the tune and
      # voice settings save as the track's knob lines, so a plain
      # `L.kit.tr909.tune(-6)` still saves as :tr909); older mb-sound
      # refuses L.kit in documents, and older documents had no such
      # entries, so nothing older changes.
      # Format 29 (seq-key-1, 2026-12-14; the maintainer: "seq(...) takes
      # the current session key ... seq(..., key: :f) is in key F", and for
      # documents "Use consistent behavior, no special cases for sets
      # here"): clips carry the key they are written in (Sequence::Keyed)
      # and play transposed into the session key.  A seq of notes without
      # key: is written in the key where it is read, in a document as in
      # the console, so a seq of notes always prints its key
      # (`seq(F3, A3, key: :f)`, `key: :c`, `key: nil` for an atonal one,
      # `events(..., key: :f)`, `.key(:f, :major)`).  Older documents read
      # the same way (no special case), so they play as they did in the key
      # they are loaded in.  Older mb-sound refuses key:.
      # Format 30 (seq-key-2, 2026-12-14; the maintainer: "Real keys after
      # A/B"): set documents say the session key (`key :a, :minor`
      # after `bpm`, `key :c, :major` too: "Always write it"), since their clips are written
      # in keys and move into the session's; older mb-sound refuses `key`
      # in sets, and older sets start in whatever key the session has.
      #
      # Format 33 (live knobs M3b, his K14, 2026-12-19: "the saved document
      # prints each value's definition (what update! set) into the code
      # and keeps the live value on its knob line"): a set's track code
      # holds each inner number's definition, and a knob line carries a
      # track's inner number only where its live value differs (or a
      # controller, a cable, or a move holds it); a cell without a line
      # loads at its definition.  Older sets load as before: their code's
      # numbers the definitions, their knob lines the live values (a set
      # saved with a designed track had a line for every cell), and the
      # tracks with inner knob lines open designed.
      # Format 34 (knobs fixes 2, his hardware test's note 14, 2026-12-20:
      # a drive following an LFO saved as one sampled number): set
      # documents hold `turn` lines after the tracks and wires for knobs
      # following a node (`turn :"wah/lp4/drive", 3.beats.hz.lfo.at(0..1)`;
      # SetWriter#follow_lines), and such a knob's line holds its
      # definition or default; older mb-sound refuses `turn` in sets, and
      # older sets saved the sampled value, which still loads as a value.
      # Format 35 (knobs fixes 2, his hardware test: "The clip I recorded
      # from the keyboard UI did not show up in the clips list after
      # loading the set"): set documents keep the session's captures, each
      # a clip variable, and a `captures lead_1: lead_1, ...` line puts
      # them back in `captures`; older mb-sound refuses `captures`, and
      # older sets had none.
      # Format 36 (knobs fixes 2, his "sets save their playing state",
      # 2026-12-20, after his reloaded set played nothing): set documents
      # end with a `playing :wah, :drums` line naming the tracks playing
      # when saved (none while a flow plays: the flow is saved); a loaded
      # set starts nothing until the next start (`play`, `start`, `go`,
      # NAV Space), which starts them.  Older mb-sound refuses `playing`;
      # older sets load stopped, as before.
      # Format 37 (knobs fixes 3, K40 C + E, decided on his delegation
      # 2026-12-21): a set's knob line for a track's inner cell carries
      # `written:`, the number the code wrote at that path when it was
      # saved; a load whose code writes another number there lists the
      # line and plays the code's number (Session::Container#mismatches).
      # And inner paths route from names (Session::Container#keys_for:
      # `lead/filter/cutoff/env/attack`, `drums/kick/mix/resonator.level`,
      # where the rule before named them by call order, `lead/env/attack`,
      # `drums/sum[1]/...`).  Older mb-sound refuses `written:`; older sets
      # load unchecked, their inner paths in knob, wire, assign, and turn
      # lines, scene and section values, and a library track's `with`
      # read by the old rule against the loaded build and given their
      # routes (Container#legacy!, Loader#legacy_paths), so they save again
      # in the new form.
      # Format 38 (live knobs M5, 2026-12-21): what a builder wires inside is
      # its own section (`lead/flanger/depth`), where format 37 named the
      # inner nodes; and a knob line may hold a choice (`knob
      # :"lead/lp4/mode", :hp4, range: [...], written: :lp4`).  Older
      # mb-sound refuses a knob holding a choice; format 37's paths are given
      # their new ones at load as format 36's are (Container#legacy!), and a
      # line for a node now inside a builder is listed, not applied.  And a
      # track's second synth has names of its own (`lead/lp4[1]/cutoff`),
      # where older sets' lines for a name both had move both
      # (Session::Container#twins).
      # Format 39 (his K100, 2026-12-22): a library instrument with numbers
      # bound to knobs (`bind :lead, saw: :phase`) saves as its name with a
      # `bind` line after its track line, so it loads as the library's sound
      # with its panel; before, it saved as its code, its panel's knobs
      # moving nothing.  Older mb-sound refuses `bind`; nothing older changes.
      #
      # Format 44 (his K104, 2026-12-23): numbers inside a sound have a
      # player's words, `lead/filter/cutoff` where 38 to 42 had
      # `lead/sample_wrapper/cutoff` (Session::Container::PlayerWords).  Older
      # mb-sound refuses these sets; the old names go on being read, in sets
      # and takes, and save again as the new.
      #
      # Format 45 (his GK2, 2026-12-24): a set has its snapshots, each a
      # `snap :dark, "pad/cutoff" => 400.0.hz, ...` line (Session::Snaps).
      # Older mb-sound refuses these sets; older sets have none.
      #
      # Format 46 (filter-drive-output-1, 2026-12-24; the maintainer: "I
      # want the positive drive arrangement for both diode and lp4 (the
      # output instead of input)"): the drive of lp4 and the diode saturates after the filter
      # unless given `drive_mode:`, so they print `drive_mode: :input` when
      # they keep it before the filter; older documents' calls with a drive
      # and no drive_mode: load with `drive_mode: :input`, and older sets'
      # tracks keep it for the library sounds on them
      # (Loader#old_drive_arguments, Session::Container#drive_mode).
      #
      # Format 47 (stage-1, a proposal): what is on the stage, a `big` or
      # `scope` line for each picture and an `fx` line for its effects
      # (MB::Sound::Stage); older mb-sound refuses them.
      #
      # Format 48 (his RV2, 2026-12-24): the :shimmer reverb makes its
      # octaves once, before the network.  Older documents'
      # `reverb(:shimmer)` loads with the settings it had then, and saves
      # again with them (Loader#old_shimmer_arguments).
      #
      # Format 49 (his answer, 2026-12-24) was a rule for notes that touch
      # which format 54 replaced; nothing asks for it.
      #
      # Format 54 (the maintainer, 2026-12-26: "legato 1.0 (touching) and
      # above, and overlapping midi notes, would be considered legato"): notes
      # that touch are legato, a written note sounds for 0.99 of its length
      # and says it (events rows' `legato:`), and what a part does with a
      # legato and a struck note is `legato: true` or false and `retrigger:`
      # from 0 to 1.  Older documents play by the new rule ("Breaking old
      # files is fine"); the words they had for it load as those that mean
      # it now (Loader.legato_word).
      #
      # Format 50 (2026-12-25; the maintainer: "I do think it's worth
      # normalizing the wet level across reverb presets"): a reverb's
      # `mix:` and `wet:` count from the dry sound's own loudness
      # (GraphNode::Reverb::Makeup), and a `mix:` takes the place of the
      # preset's own balance.  Older documents' reverbs keep the levels they
      # had, and when saved again the `graph` line says which sounds do:
      # `reverbs: { pad: 49 }` (GraphNode::Reverb::OldLevels).
      #
      # Format 51 (2026-12-26; the maintainer: "Delay was originally a pure
      # primitive with no mix or feedback, but now that it's a full effect,
      # dry on by default makes sense"): a `delay` with `feedback:` plays the
      # note it repeats too unless given `dry:` or `mix:`.  Older documents'
      # load with `dry: 0`, the echoes alone they had, and save again with it
      # (Loader#old_delay_arguments).
      #
      # Format 53 (his pick, 2026-12-19: point curves as a Hash of x to
      # value): curves drawn by their points, `Curve[0 => 0, 0.2 => 1, 1 =>
      # 0]`, wherever a curve goes, and tremolo's drawn shapes as the same
      # (`shape: Curve[0 => 1, 0.25 => [1, -1], 1 => -1]`), which were rows
      # of [x, y].  Older documents' rows load as the curve
      # (Loader#old_shape_arguments); older mb-sound refuses these.
      #
      # FORMATS names the change each version made, so loaders gate on a
      # name (GraphIO.since?) and branches adding versions touch only this
      # table.
      FORMATS = {
        2 => :seed_marks,
        3 => :linear_gains,
        4 => :ring_all_typed_inputs,
        5 => :typed_params,
        6 => :clip_shift,
        7 => :ruby_values,
        8 => :library_calls,
        9 => :tempo_live,
        10 => :prefader_sends,
        11 => :metadata,
        12 => :following_scales,
        13 => :rack_slots,
        14 => :beat_family,
        15 => :track_hashes,
        16 => :midi_one_based,
        17 => :tween_one_shot,
        18 => :reverse_marks,
        19 => :voice_ends,
        20 => :sf2_transpose,
        21 => :track_strip_options,
        22 => :sf2_dc,
        23 => :effect_chains,
        24 => :sample_release,
        25 => :seq_literals,
        26 => :midi_params,
        27 => :fx_blocks,
        28 => :kit_entries,
        29 => :clip_keys,
        30 => :set_keys,
        31 => :entry_variants,
        32 => :controller_bindings,
        33 => :saved_definitions,
        34 => :knob_follows,
        35 => :set_captures,
        36 => :playing_state,
        37 => :route_paths,
        38 => :builder_paths,
        39 => :saved_binds,
        41 => :send_rows, # (40 is gen-harmony-2's)
        42 => :links,
        44 => :player_words, # (43 is unused)
        45 => :snapshots,
        46 => :drive_after_filter,
        47 => :pictures,
        48 => :spectral_shimmer,
        49 => :touching_strikes,
        50 => :even_reverbs,
        51 => :echoes_keep_dry,
        53 => :point_curves, # (52 is unused)
        54 => :legato_notes,
      }.freeze
      FORMAT = FORMATS.keys.max

      # Whether documents of format +version+ have the change named
      # +feature+ (a FORMATS value).
      def self.since?(version, feature)
        first = FORMATS.key(feature) or raise KeyError, "no format change named #{feature.inspect}"
        version >= first
      end

      # The file extension of graph documents.
      EXTENSION = '.mbg.rb'

      # Resource limits for loading (override per load with +limits:+):
      # document bytes, syntax nodes, nesting depth, DSL calls made, build
      # time, delay times (positional, seconds:, max_delay:), silence and
      # until lengths, with_buffer sizes, oversampling factors, synth
      # voices, unison/swarm copies, and clip repeat counts, and the text of
      # one call's metadata (`meta:`, `.with_meta(...)`, `.note(...)`,
      # `meta :name, ...`; bytes of source).
      LIMITS = {
        bytes: 1_000_000,
        nodes: 250_000,
        depth: 400,
        calls: 100_000,
        build_seconds: 30,
        delay_seconds: 60,
        render_seconds: 600,
        buffer_samples: 1 << 20,
        oversample: 16,
        sample_rate: 768_000,
        voices: 64,
        copies: 64,
        repeats: 4096,
        steps: 4096,
        wavetable_size: 1 << 16,
        meta_bytes: 65_536,
      }.freeze

      # A document that can't be loaded: syntax outside the subset, an
      # unknown method or name, a missing input, or a limit.  +line+ is the
      # line in the document (nil for whole-document problems).
      class LoadError < StandardError
        attr_reader :path, :line

        def initialize(message, path: nil, line: nil)
          super(message)
          @path = path
          @line = line
        end
      end

      # A graph that can't be saved (yet): +problems+ are the writer's
      # FIXMEs, +code+ what it printed.
      class DumpError < StandardError
        attr_reader :problems, :code

        def initialize(message, problems: [], code: nil)
          super(message)
          @problems = problems
          @code = code
        end
      end

      @procs = {}
      @rack_documents = ObjectSpace::WeakMap.new
      @rack_conflict_handler = ->(conflict) { $stdin.tty? ? conflict.ask : nil }

      class << self
        # Named procs for runtime blocks outside the safe subset (see
        # MB::Sound.named_proc).
        attr_reader :procs

        # Builds the graph a document describes.  +source+ is a path (a
        # Pathname, or a String naming an existing file), or the document
        # text.  +inputs+ binds the document's inputs by name (missing ones
        # raise, extra ones warn); +params+ overrides its param defaults;
        # +trust: :code+ runs runtime blocks outside the safe subset as
        # Ruby (off by default; warns); +limits+ overrides LIMITS;
        # +base_dir+ is where relative file names point for text documents.
        #
        #     GraphIO.load('presets/dark_hall.mbg.rb', inputs: { input: mic }, params: { mix: 0.6 })
        #     GraphIO.load(220.hz.saw.softclip.to_ruby)
        #
        # A set document (kind: :set, see SetWriter) loads into +session+
        # (the current one by default) and returns its Document.
        #
        # +seeds: :fresh+ leaves out every seed the save drew
        # (`seed: drawn_seed(N)`), so noise, random phases, and chance draw
        # new numbers (from the root random generator) instead of the saved
        # ones; a set's patches then draw anew each time a scene builds
        # them, like the set they were saved from.  Seeds the code gave
        # (e.g. `chance(0.5, seed: 7)`) stay.  Format 1 documents and text
        # without a header don't mark drawn seeds, so :fresh leaves out
        # every `seed:` they give.  The default, :saved, plays the same
        # every time.
        #
        # +racks:+ settles a named rack whose definition in the document
        # differs from the session's rack of that name: :session keeps the
        # session's, :saved replaces it with the document's (undoable),
        # :rename loads the document's as :dub_2 (the next free name) for
        # this document only.  Without it, a conflict asks
        # .rack_conflict_handler in live mode and raises elsewhere (see
        # MB::Sound.live_error).
        def load(source, inputs: {}, params: {}, trust: nil, limits: {}, base_dir: nil, session: nil, seeds: :saved, racks: nil, text: nil)
          read, path = read_source(source)
          loader = Loader.new(text || read, path: path, inputs: inputs, params: params, trust: trust, limits: limits, base_dir: base_dir, session: session, seeds: seeds, racks: racks)
          graph = loader.load
          loader.document.input_objects = inputs.transform_keys(&:to_sym).slice(*loader.document.inputs)
          graph
        end

        # Reads a document's header (format, metadata, inputs, params)
        # without building its graph.  Returns a Document.  (+text+: #load's.)
        def parse(source, text: nil)
          read, path = read_source(source)
          loader = Loader.new(text || read, path: path)
          loader.read_document
        end

        # The document text for +graph+ (a node, bundle, Synth, or Array of
        # nodes): a header (name, kind, saved time, mb-sound version, the
        # script it came from, baked script +options+), `inputs`, and a
        # `param` line for each of +params+ the graph uses as a knob (a
        # Constant named after the param with its value), a `knob` line for
        # each GraphNode::Knob in the graph (its held value; a moving knob
        # saves its current value after a comment), then the graph
        # as GraphNode#to_ruby prints it, with seeds.  +inputs+ names free
        # inputs ({ midi: notes }).  A loaded graph keeps its Document, so
        # its name, inputs, and params carry over.  Raises DumpError if
        # part of the graph can't be written yet.
        #
        # +assets+ (an Assets) names files for tables and sound or MIDI
        # files the graph reads (bundles; see .save); without it they raise
        # DumpError (tables) or keep their paths (file names).  +stand_ins+
        # (racks only) are options for the rack's stand-in build (see
        # Rack#build_on_stand_ins and Session::MasterRack).
        #
        # For sets, +without+ names tracks to leave out, and +leave_out: true+
        # also leaves out those that can't be written as code.  +left_out+ (a
        # Hash) gets every track the text is without: { name => why }.
        #
        # Knobs that COMPARE has at their definition are written as the
        # edits it put aside (GraphNode::Knob.as_edited): a save keeps what
        # was made, not what is listened to just then.
        def dump(graph, **options) = GraphNode::Knob.as_edited { GraphNode::Reverb::OldLevels.in_document { dump_text(graph, **options) } }

        private def dump_text(graph, name: nil, kind: nil, inputs: {}, params: {}, options: {}, from: nil, meta: {}, assets: nil, stand_ins: nil, without: nil, leave_out: false, left_out: nil)
          # (values that set a set up save as that set: Tracker::Set)
          graph = graph.to_arrangement if graph.respond_to?(:to_arrangement)
          if graph.is_a?(Rack)
            unless inputs.empty? && params.empty? && options.empty? && kind.nil?
              raise ArgumentError, 'rack documents take their inputs from the rack\'s ports (no inputs, params, options, or kind)'
            end
            return RackWriter.new(graph, name: name, from: from, meta: meta, assets: assets, stand_ins: stand_ins || {}).to_s
          end
          raise ArgumentError, 'stand_ins: goes with racks (how a rack document builds its body)' if stand_ins
          raise ArgumentError, 'without: goes with sets (the tracks to leave out)' unless without.nil? || graph.is_a?(Arrangement)
          if graph.is_a?(Arrangement)
            unless inputs.empty? && params.empty? && options.empty? && kind.nil?
              raise ArgumentError, 'set documents take no inputs, params, options, or kind'
            end
            w = SetWriter.new(graph, name: name, meta: meta, assets: assets, from: from, without: without, leave_out: leave_out)
            text = w.to_s
            left_out&.merge!(w.left_out)
            w.warnings.uniq.each { |m| warn "#{name || 'set'}: #{m}" } unless assets&.entries&.any?(&:sha256)
            return text
          end
          Writer.new(graph, name: name, kind: kind, inputs: inputs, params: params, options: options, from: from, meta: meta, assets: assets).to_s
        end

        # Writes +graph+'s document to +target+ (a preset name, saved in
        # .presets_dir, or a path ending in .mbg.rb).  Returns the path of
        # the document.
        #
        # A graph that reads files (wavetables and samples that aren't
        # library tables, MIDI files, sound files) is saved as a bundle: a
        # directory `name.mbg/` with `name.mbg.rb` and the files in
        # `assets/` (see Assets), replacing a plain document of the same
        # name and the other way around.  +bundle: true+ always makes a
        # bundle, +false+ never (raising DumpError if the graph reads
        # files).
        #
        # In live mode a set with tracks that can't be written as code is saved
        # without them (his K102; a script raises DumpError), unless the
        # document it would replace has one of them: then it raises DumpError
        # and changes nothing.  `without: :lead` leaves a track out on purpose,
        # that one's too, and `leave_out: false` never leaves one out.
        # +left_out+ (a Hash) gets { name => why }.
        def save(target, graph, bundle: nil, left_out: {}, **opts)
          opts[:leave_out] = MB::Sound.live? if !opts.key?(:leave_out) && (graph.is_a?(Arrangement) || graph.respond_to?(:to_arrangement))
          require 'fileutils'
          path = target_path(target)
          name = opts.delete(:name) || File.basename(path).delete_suffix(EXTENSION)
          assets = Assets.new
          text = dump(graph, name: name, assets: assets, left_out: left_out, **opts)
          dir = bundle_dir(path)
          keep_unreadable!(path)
          keep_tracks!(name, path, left_out.reject { |_, why| why == SetWriter::ASKED })

          if assets.empty? && bundle != true
            FileUtils.mkdir_p(File.dirname(path))
            Internal.replace_file(path, text)
            remove_bundle(dir)
            return path
          end
          if bundle == false
            raise DumpError.new("#{name} reads files (#{assets.entries.map { |e| File.basename(e.name) }.join(', ')}), which only a bundle can hold (save with bundle: true or nil)")
          end

          # Files first, in a new directory that replaces the old bundle
          # (whose files may be the sources)
          # (The sums go into the text there is: printed again, a patch that
          # makes its sample as it builds, `sampler(clip, Sample[...])`, makes
          # another, which would be a file of its own that nothing wrote.)
          stage = "#{dir}.saving-#{Process.pid}"
          FileUtils.rm_rf(stage)
          begin
            sums = assets.write(stage).to_h { |e| ["asset #{e.name.inspect}", e.sha256] }
            text = text.lines.map { |l| (sum = sums.delete(l.chomp)) ? "#{l.chomp}, sha256: #{sum.inspect}\n" : l }.join
            File.write(File.join(stage, File.basename(path)), text)
            swap_bundle(stage, dir)
          ensure
            FileUtils.rm_rf(stage)
          end
          FileUtils.rm_f(path)
          File.join(dir, File.basename(path))
        end

        # Raises +error+ if the document at +path+ (or its bundle) is there and
        # can't be read (a typo, half a file, a newer mb-sound's): a save in
        # its place would lose what it holds without a word (fit-keep-1).
        def keep_unreadable!(path, error: DumpError)
          [path, bundle_document(bundle_dir(path))].compact.each { |old| Internal.readable!(old, error: error) { parse(old) } }
        end

        # Raises DumpError if the set document at +path+ (or its bundle) has one
        # of the tracks +lost+ ({ name => why }) that a save in its place would
        # leave out.
        def keep_tracks!(name, path, lost)
          return if lost.empty?
          old = File.file?(path) ? path : bundle_document(bundle_dir(path))
          return unless old && File.file?(old)
          text = File.read(old)
          had = lost.select { |n, _| text.match?(/^(?:track|sidechain)[ (]#{Regexp.escape(n.inspect)}(?=[,) ]|$)/) }
          return if had.empty?
          names = had.keys.map(&:inspect)
          raise DumpError.new(
            "the saved #{name} has track#{'s' if had.length > 1} #{names.join(', ')}, which this save would lose: " \
            "#{had.map { |n, why| "#{n.inspect} can't be written as code (#{why})" }.join('; ')}. " \
            "Another name keeps both; without: #{names.length == 1 ? names[0] : "[#{names.join(', ')}]"} replaces it anyway"
          )
        end

        # The bundle directory for document path +path+ (x.mbg.rb -> x.mbg).
        def bundle_dir(path)
          path.delete_suffix('.rb')
        end

        # The document inside bundle directory +dir+: dir/<name>.mbg.rb,
        # else its only .mbg.rb file, else nil.
        def bundle_document(dir)
          own = File.join(dir, "#{File.basename(dir).delete_suffix('.mbg')}#{EXTENSION}")
          return own if File.file?(own)
          docs = Dir[File.join(dir, "*#{EXTENSION}")]
          docs.length == 1 ? docs[0] : nil
        end

        # The Document of a graph built by .load, or nil.
        def document_of(graph)
          return nil unless graph.instance_variable_defined?(:@graph_io_document)
          graph.instance_variable_get(:@graph_io_document)
        end

        # The directory presets are saved to: $MB_SOUND_PRESETS, else the
        # project's presets/ (see .project_dir), else the user data
        # directory (~/Library/Application Support/mb-sound/presets on
        # macOS, $XDG_DATA_HOME/mb-sound/presets or
        # ~/.local/share/mb-sound/presets elsewhere).
        def presets_dir
          env = ENV['MB_SOUND_PRESETS']
          return File.expand_path(env) unless env.to_s.empty?
          project = project_dir
          return File.join(project, 'presets') if project
          user_presets_dir
        end

        # The user data directory for presets (the user shelf):
        # $MB_SOUND_USER_PRESETS, else the platform's data directory.
        def user_presets_dir
          env = ENV['MB_SOUND_USER_PRESETS']
          return File.expand_path(env) unless env.to_s.empty?
          Internal.user_data_dir('presets')
        end

        # The song or album project around the working directory: the
        # nearest directory up with a Gemfile naming mb-sound (other than
        # the mb-sound checkout itself), or nil.
        #
        # Remembered per directory (the walk reads the file system up to
        # the root, about 0.25 ms, and the library's lookups ask often);
        # Library.reload! (after saves) forgets.
        def project_dir(from = Dir.pwd)
          dir = File.expand_path(from)
          memo = (@project_dirs ||= {})
          return memo[dir] if memo.key?(dir)
          memo.clear if memo.length > 64
          memo[dir] = find_project_dir(dir)
        end

        # Forgets the remembered project directories (see .project_dir).
        def forget_project_dirs
          @project_dirs = {}
        end

        private def find_project_dir(dir)
          loop do
            gemfile = File.join(dir, 'Gemfile')
            if File.file?(gemfile) && !File.exist?(File.join(dir, 'mb-sound.gemspec')) &&
                File.read(gemfile).match?(/^\s*gem\s+['"]mb-sound['"]/)
              return dir
            end
            parent = File.dirname(dir)
            return nil if parent == dir
            dir = parent
          end
        end

        # The presets that come with mb-sound (the checkout's or gem's
        # presets/ folder: the persona panel's patches and others made from
        # bin/ scripts with --save), searched after the user's own.
        def library_presets_dir
          File.expand_path('../../../presets', __dir__)
        end

        # The presets folder of the lesson running in this console
        # (Help::LessonRunner#presets_dir), or nil.  While a lesson runs,
        # saves go there and it is searched first (the lesson shelf), so a
        # lesson's `save` never writes to your own shelf.
        def lesson_presets_dir
          defined?(MB::Sound::Help::LessonRunner) ? MB::Sound::Help::LessonRunner.active&.presets_dir : nil
        end

        # The directory saves go to: the lesson shelf while a lesson runs
        # (.lesson_presets_dir), else .presets_dir.
        def save_dir
          lesson_presets_dir || presets_dir
        end

        # Directories searched for presets, in order (a running lesson's
        # folder, the save directory, then the user directory, then
        # mb-sound's own presets).
        def preset_dirs
          [lesson_presets_dir, presets_dir, user_presets_dir, library_presets_dir].compact.uniq
        end

        # The file of preset +name+ (the first found in .preset_dirs), or
        # nil.
        def find_preset(name)
          file = "#{name}#{EXTENSION}"
          preset_dirs.each do |d|
            plain = File.join(d, file)
            return plain if File.file?(plain)
            bundle = bundle_dir(plain)
            return bundle_document(bundle) if File.directory?(bundle) && bundle_document(bundle)
          end
          nil
        end

        # Preset names by directory ({ dir => [names] }), plain documents
        # and bundles alike.
        def presets
          preset_dirs.to_h { |d|
            plain = Dir[File.join(d, "*#{EXTENSION}")].select { |p| File.file?(p) }
            bundles = Dir[File.join(d, '*.mbg')].select { |p| File.directory?(p) && bundle_document(p) }
            names = plain.map { |p| File.basename(p).delete_suffix(EXTENSION) } + bundles.map { |p| File.basename(p).delete_suffix('.mbg') }
            [d, names.uniq.sort.map(&:to_sym)]
          }
        end

        # " (did you mean ...?)" for +name+ among +candidates+, or "".
        # How to use +name+ when it is a setting of a family of presets (a
        # chorus's :lush, a reverb's :hall) or a family's name, from the
        # Library index: "`:lush` is a chorus setting: `it.chorus(:lush)`
        # (L.fx.chorus.lush)"; nil otherwise.
        def family_hint(name)
          name = name.to_sym
          all = Library.index.entries.reject { |e| e.family == :preset }
          if (e = all.find { |x| x.name == name })
            use = GraphNode.method_defined?(e.family) ? "`it.#{e.family}(#{name.inspect})` in a chain or patch (#{e.head_path})" : e.head_path
            return "#{name.inspect} is a #{e.family} setting: #{use}"
          end
          fam = all.select { |x| x.family == name }
          return nil if fam.empty?
          example = GraphNode.method_defined?(name) ? "`it.#{name}(#{fam.first.name.inspect})`" : fam.first.head_path
          "#{name.inspect} is a family of #{fam.first.kind} settings (#{fam.map(&:name).first(6).join(', ')}#{fam.length > 6 ? ', ...' : ''}): #{example}, " \
            "or `L.#{Library::HEADS.key(fam.first.kind) || 'all'}.#{name}` lists them"
        rescue StandardError
          nil
        end

        # The console's line after `preset` loads set document +doc+: its
        # tracks and scenes, and what starts them (his hardware test,
        # 2026-12-20: "Loaded set hw_test_1: tracks wah", then `play`
        # said "nothing to start"): the tracks the next start plays, as
        # saved (format 36), else TransportMethods.what_to_start.
        def loaded_set_line(doc)
          arr = doc.session.arrangement
          scenes = arr.scenes.keys
          start = arr.start_tracks
          how = if !start.empty? then "play starts #{start.map(&:inspect).join(', ')}, as saved"
                elsif doc.form then 'play starts its flow'
                elsif !arr.tracks.empty? then "stopped: #{TransportMethods.what_to_start(arr).sub(/; or build a flow.*\z/, '')}"
                end
          "Loaded set #{doc.name}: tracks #{arr.tracks.keys.join(', ')}#{"; scenes #{scenes.join(', ')}" unless scenes.empty?}#{"; #{how}" if how}"
        end

        # How a document's body reads the knob its header's `knob` line
        # defines as +name+: the bare name, or knob(:"t1/release") for a
        # name that isn't a Ruby identifier (a track's panel knob, a bound
        # literal's :"bass/resonance"; the loader reads both).
        def knob_reference(name)
          name.to_s.match?(/\A[a-z_][A-Za-z0-9_]*\z/) ? name.to_s : "knob(#{name.to_sym.inspect})"
        end

        def suggest(name, candidates)
          require 'did_you_mean'
          found = DidYouMean::SpellChecker.new(dictionary: candidates.map(&:to_s)).correct(name.to_s)
          found.empty? ? '' : " (did you mean #{found.first(3).join(', ')}?)"
        rescue NameError, LoadError
          ''
        end

        # The `inputs` header line for +types+ ({ name => type, or [type,
        # default text] for an optional port }).
        def inputs_line(types)
          "inputs #{types.map { |n, t|
            key = n.to_s.match?(/\A[a-z_][a-zA-Z0-9_]*\z/) ? "#{n}:" : "#{n.to_s.inspect}:"
            t.is_a?(Array) ? "#{key} [#{t[0].inspect}, #{t[1] || 'nil'}]" : "#{key} #{t.inspect}"
          }.join(', ')}"
        end

        # The port type of free input +obj+ of a graph.
        def input_type(obj)
          case obj
          when MIDI::Stream, MB::Sound::Notes, Sequence::Clip, MIDI::Source then :notes
          when GraphNode::Constant, GraphNode::Knob, GraphNode::Knob::Reader then :control
          else
            t = GraphNode::Traversable.port_type_of(obj) rescue nil
            t == :notes ? :notes : :audio
          end
        end

        # `graph N, ...` with the metadata +parts+ (texts), on several lines
        # when long.
        # What a save writes on the `graph` line beside its own fields:
        # structural keys (Document::STRUCTURE_KEYS, top-level; a loaded
        # document +doc+ keeps its description: and tags:) and descriptive
        # metadata (a Meta::Value, written as `meta: { ... }`; +doc+'s kept,
        # less the stamps a save writes anew).  +meta+ is the caller's Hash:
        # structural keys go top-level, `meta:` and other keys to the
        # metadata, so a description given as metadata never becomes the
        # library's index word unless it is the top-level description:.
        def header_split(doc, meta)
          given = meta.to_h
          index = (doc ? doc.header.slice(:description, :tags) : {}).merge(given.slice(*Document::STRUCTURE_KEYS))
          described = doc ? doc.meta.without(*Document::STAMP_KEYS) : MB::Sound::Meta::EMPTY
          described = described.merge(given.except(*Document::STRUCTURE_KEYS, *Document::STAMP_KEYS, :meta)).merge(given[:meta] || {})
          [index, described]
        end

        def graph_line(parts)
          line = "graph #{FORMAT}, #{parts.join(', ')}"
          return line if line.length <= 120

          "graph #{FORMAT},\n  #{parts.join(",\n  ")}"
        end

        # Defines named rack +saved+ (a rack from a document) in +session+:
        # where the session has no rack of its name, defines it; where the
        # session's prints the same definition, returns the session's; else
        # a conflict (Rack::Conflict) settled by +racks+ (:session keeps
        # the session's rack, :saved replaces it with +saved+ (one undo
        # step; later applications everywhere use it), :rename defines
        # +saved+ under the next free name, :dub_2, ...), else the choice a
        # replaying take recorded, else .rack_conflict_handler in live mode,
        # else MB::Sound.live_error (raising the error the block makes from
        # a message; live without an answer, :session).  The choice is
        # recorded in the console's take.  Returns the rack to use.
        def place_rack(session, saved, racks: nil, source: nil)
          name = saved.name
          existing = session.racks[name]
          if existing.nil?
            Session.with_context(session: session) { session.racks.define(saved) }
            return saved
          end
          return existing if existing.equal?(saved) || same_rack_definition?(existing, saved)

          conflict = Rack::Conflict.new(name: name, session_rack: existing, saved_rack: saved, source: source.to_s, rename_to: session.racks.free_name(name))
          choice = racks || Take.replay_choice(:rack, name)
          choice = rack_conflict_handler&.call(conflict) if choice.nil? && MB::Sound.live?
          if choice.nil?
            msg = "#{conflict}; load with racks: :session (keep the session's), :saved (replace it), or :rename (load it as #{conflict.rename_to.inspect})"
            MB::Sound.live_error(block_given? ? yield(msg) : ArgumentError.new(msg))
            choice = :session
          end
          raise ArgumentError, "racks: must be :session, :saved, or :rename (got #{choice.inspect})" unless Rack::Conflict::CHOICES.include?(choice)
          Take.note_choice(:rack, name, choice)

          case choice
          when :saved
            session.racks.replace(name, saved, label: "rack #{name.inspect} from #{File.basename(source.to_s)}")
            saved
          when :rename
            r = saved.renamed(conflict.rename_to)
            Session.with_context(session: session) { session.racks.define(r) }
            puts "Rack #{name.inspect} from #{source} differs from the session's; loaded as #{r.name.inspect}"
            r
          else
            existing
          end
        end

        # True if racks +a+ and +b+ print the same definition (see
        # RubyWriter.rack_definition).
        def same_rack_definition?(a, b)
          GraphNode::Recipe::RubyWriter.rack_definition(a)[0] == GraphNode::Recipe::RubyWriter.rack_definition(b)[0]
        rescue StandardError
          false
        end

        # What settles a rack conflict in live mode (see .load's racks:): a
        # callable given a Rack::Conflict, returning :session, :saved,
        # :rename, or nil (no answer: MB::Sound.live_error, then :session).
        # The default asks on the console (Rack::Conflict#ask) when input
        # is a terminal; a UI picker can replace it.
        attr_accessor :rack_conflict_handler

        # The Document of rack +rack+ if it was loaded from a rack
        # document, else nil.
        def rack_document(rack)
          @rack_documents[rack]
        end

        # Remembers +doc+ as rack +rack+'s Document (Loader).
        def remember_rack_document(rack, doc)
          @rack_documents[rack] = doc
        end

        # mb-sound's version, with the commit it was loaded from when the
        # library is a checkout (Internal::LOADED_COMMIT).
        def library_version
          @library_version ||= begin
            commit = Internal::LOADED_COMMIT&.slice(0, 7)
            commit ? "#{MB::Sound::VERSION} (#{commit})" : MB::Sound::VERSION
          end
        end

        private

        # [text, path] for a load source.
        def read_source(source)
          case source
          when Pathname
            read_source(source.to_s)
          when String
            if !source.include?("\n") && File.directory?(source)
              doc = bundle_document(source)
              raise LoadError.new("no graph document in #{source} (a bundle holds name.mbg.rb)", path: source) unless doc
              [File.read(doc), doc]
            elsif !source.include?("\n") && source.end_with?('.rb') && File.file?(source)
              [File.read(source), source]
            elsif !source.include?("\n") && source.end_with?('.rb')
              raise LoadError.new("no graph document at #{source}", path: source)
            else
              [source, nil]
            end
          else
            raise ArgumentError, "GraphIO.load takes a path or document text (got #{source.class})"
          end
        end

        # Removes bundle directory +dir+ if it is one (a document and
        # assets/ only); raises for other directories.
        def remove_bundle(dir)
          FileUtils.rm_rf(dir) if check_bundle(dir)
        end

        # True if +dir+ is a bundle directory, false if there is nothing
        # there; raises for other directories.
        def check_bundle(dir)
          return false unless File.directory?(dir)
          extra = Dir.children(dir) - [Assets::DIR] - Dir.children(dir).grep(/#{Regexp.escape(EXTENSION)}\z/)
          raise DumpError.new("#{dir} holds other files (#{extra.first(3).join(', ')}); not replacing it") unless extra.empty?
          true
        end

        public

        # Puts the new bundle +stage+ in +dir+'s place (see #remove_bundle):
        # the old one is only renamed until the new one stands there.  With
        # +any+, whatever else the old one holds goes too.
        def swap_bundle(stage, dir, any: false)
          return File.rename(stage, dir) unless any ? File.exist?(dir) : check_bundle(dir)
          old = "#{dir}.replaced-#{Process.pid}"
          FileUtils.rm_rf(old)
          File.rename(dir, old)
          begin
            File.rename(stage, dir)
          rescue SystemCallError
            File.rename(old, dir)
            raise
          end
          FileUtils.rm_rf(old)
        end

        # The file GraphIO.save writes for +target+ (a preset name, in
        # .save_dir, or a path).
        def target_path(target)
          t = target.to_s
          if t.include?('/') || t.end_with?('.rb')
            t = "#{t}#{EXTENSION}" unless t.end_with?(EXTENSION)
            File.expand_path(t)
          else
            raise ArgumentError, "preset names are words (got #{target.inspect})" unless t.match?(/\A[\w.-]+\z/) && !t.start_with?('.')
            File.join(save_dir, "#{t}#{EXTENSION}")
          end
        end
      end
    end

    # The console's save, preset, presets, and named_proc (bin/sound.rb).
    module GraphIOMethods
      # Saves +graph+ as preset +name+ (a Symbol; or a path ending in
      # .mbg.rb) on the save shelf (Library.save_shelf: $MB_SOUND_PRESETS,
      # else the project's presets/, else the user shelf) and prints where.
      # Returns the path, or nil when nothing was saved.  Never replaces a
      # preset: when +name+ exists it warns and saves nothing (#save!
      # replaces it; +bump: true+ saves the next free version, :name_v2,
      # :name_v3, ...).  +tags:+ (words: adjectives and roles) and
      # +about:+ (one line) describe it for Library find and the heads.
      # Knobs the graph reads become knob lines (params); other options as
      # for GraphIO.dump (inputs:, params:, ...).  Saves to the user shelf
      # commit there (a git repository it makes on first use).
      #
      #     save :dark_hall, input.reverb(:hall).softclip, tags: %i[dark big], about: 'A hall, clipped'
      #     save :dark_hall, g, bump: true     # => :dark_hall_v2
      def save(name, graph, bump: false, tags: nil, about: nil, **opts)
        Library::Saving.save(name, graph, replace: false, bump: bump, tags: tags, about: about, **opts)
      end

      # Saves like #save, replacing preset +name+ if it exists (the user
      # shelf's git history keeps the old one), unless its file can't be read
      # (a typo, half a file, a newer mb-sound's): then it says why and
      # changes nothing.
      #
      #     save! :dark_hall, g
      def save!(name, graph, tags: nil, about: nil, **opts)
        Library::Saving.save(name, graph, replace: true, bump: false, tags: tags, about: about, **opts)
      end

      # Loads preset +name+ (from GraphIO.preset_dirs; or a path) with the
      # document's inputs and param overrides given as keywords, e.g.
      # `preset :dark_hall, input: mic, mix: 0.6`.  +trust: :code+ allows
      # runtime blocks outside the safe subset.
      #
      # The document's knobs join +session+ right away (the session console
      # commands use, if one exists; false for none; see
      # Session::Knobs#adopt_knobs), so `turn :cut` works before the graph
      # plays; a knob with a MIDI controller (`cc:`) listens to live input.
      # An override of a knob that joins an existing Session knob turns
      # the shared knob now (a journaled, undoable turn, as `turn :cut,
      # 900` would).
      #
      # A set document (`save :gig, set`) loads into +session+ (the current
      # Session by default): its tempo, knobs, master chain, tracks,
      # scenes, mute groups, and flow, returning the Document (`play_form
      # doc.form`, or `go :intro`).
      #
      # +seeds: :fresh+ draws new random seeds instead of the saved ones
      # (see GraphIO.load; seeds the code gave stay).
      #
      # A rack document (`save :dub, rack(:dub)`) gives the Rack, defined in
      # the Session under its name (`preset :dub` then `bass.then(&rack(:dub))`),
      # or with its main input given, the rack applied to it (`preset :dub,
      # sig: mic, side: :drums`).
      #
      # +racks:+ (:session, :saved, :rename) settles named racks whose saved
      # definitions differ from the session's (see GraphIO.load); live, the
      # console asks instead.
      #
      # A library file's instrument or chain (`instrument :keys do |midi|
      # ... end` on a shelf; see Library::FileLoader) loads like a rack
      # document.  Names resolve through the shelves in search order (see
      # Library.shelves).
      #
      # A library entry works as its name (`preset L.set.knobs_test`, as
      # `preset :knobs_test`); a document's entry loads that very file, even
      # when another shelf's document of its name comes first.
      def preset(name, trust: nil, session: nil, seeds: :saved, racks: nil, **inputs_and_params)
        if name.is_a?(Library::Entry)
          entry = name
          unless entry.family == :preset
            raise ArgumentError, "preset loads documents, racks, and library instruments; #{entry.head_path} is a :#{entry.family} entry, used where a #{entry.family} goes"
          end
          name = entry.name
          entry_path = entry.location if entry.location && File.file?(entry.location)
        end
        # (a take replay keeps what its skipped saves would have written,
        # first in search order, as the save came last: Take::Replay::Saves)
        kept = Take::Replay.saves_for(Session.existing)&.document(name)
        if kept
          path = kept
        elsif entry_path
          path = entry_path
        elsif name.to_s.include?('/') || name.to_s.end_with?('.rb')
          path = name.to_s
        else
          kind, found = Library.index.preset_target(name)
          if kind == :entry
            Library.index.note_use(found)
            session = Session.existing if session.nil?
            rack = GraphIO.place_rack(session || Session.current, Library.rack_of(found), racks: racks, source: found.location)
            return rack if inputs_and_params.empty?
            return apply_preset_rack(rack, name, session || Session.current, session, inputs_and_params)
          end
          path = found
        end
        unless path
          names = GraphIO.presets.values.flatten + Library.index.entries(family: :preset, documents: false).map(&:name)
          if (hint = GraphIO.family_hint(name))
            # (`bus(:chorus) { preset :lush }`: a setting of an effect
            # family, not a document; omnibus15, from the take)
            raise GraphIO::LoadError, "no preset #{name}: #{hint}"
          end
          raise GraphIO::LoadError, "no preset #{name}#{Library::Heads.renamed_hint(nil, name)}#{GraphIO.suggest(name, names)} (looked in #{GraphIO.preset_dirs.join(', ')})"
        end
        Library.index.note_path(path) unless kept
        source = kept ? "#{name.inspect} (saved earlier in this replay)" : path

        # (a library sound tuned again since: its old text, where an older set,
        # take, or file plays it)
        text = Library::Former.document(path) unless kept
        doc = GraphIO.parse(path, text: text)
        if doc.kind == :set
          raise ArgumentError, "a set takes no inputs (got #{inputs_and_params.keys.join(', ')})" unless inputs_and_params.empty?
          # (what its bindings need is said once: #open_bound_inputs)
          doc = Internal.with_local(:mb_sound_loading_set, true) { GraphIO.load(path, trust: trust, session: session || Session.current, seeds: seeds, racks: racks) }
          puts GraphIO.loaded_set_line(doc)
          open_bound_inputs(doc.session)
          return doc
        end
        if doc.rack?
          # A rack document: the Rack (defined in the Session under the
          # document's name), or applied when its inputs are given
          session = Session.existing if session.nil?
          target = session || Session.current
          rack = GraphIO.load(path, trust: trust, seeds: seeds, racks: racks)
          rack = GraphIO.place_rack(target, rack, racks: racks, source: source) if rack.name
          return rack if inputs_and_params.empty?

          return apply_preset_rack(rack, name, target, session, inputs_and_params)
        end

        params = inputs_and_params.select { |k, _| doc.params.key?(k) }
        inputs = inputs_and_params.reject { |k, _| doc.params.key?(k) }
        # (params a live literal bound to knobs: Arrangement::LiteralBinding)
        bound = Arrangement::LiteralBinding.document_params(doc.name)
        params = params.merge(bound.slice(*doc.params.keys)) if bound
        # (in a track's patch, the params left become the track's knobs: Arrangement::TrackKnobs)
        params = params.merge(Arrangement::TrackKnobs.params_for(doc, params))
        load = -> { GraphIO.load(path, inputs: inputs, params: params, trust: trust, seeds: seeds, racks: racks, text: text) }
        # (an instrument's, not an effect's)
        graph = doc.input_types.value?(:notes) ? Arrangement::TrackKnobs.declaring(params, &load) : load.call

        session = Session.existing if session.nil?
        if session
          before = session.knobs
          session.adopt_clocks(graph)
          joined = session.adopt_knobs(graph)
          attach_knob_midi(session, joined)
          joined.each do |n, _k|
            next unless before[n] && params[n].is_a?(Numeric) # (knob names and nodes bind; see Loader#bound_param)
            if Session.context&.session.equal?(session)
              turn(n, params[n])
            else
              Session.with_context(session: session) { turn(n, params[n]) }
            end
          end
        end

        graph
      end

      # Applies a preset's +rack+ to the inputs in +inputs_and_params+ (its
      # main input by name, other ports and params as keywords) in
      # +target+ (a Session), joining its knobs to +session+ (if any).
      private def apply_preset_rack(rack, name, target, session, inputs_and_params)
        main = rack.input.name
        raise ArgumentError, "preset #{name} needs its main input #{main}: (#{rack.input.type}) to apply it, or nothing for the Rack" unless inputs_and_params.key?(main)
        graph = Session.with_context(session: target) { rack.call(inputs_and_params[main], **inputs_and_params.except(main)) }
        if session && (graph.is_a?(GraphNode) || graph.is_a?(GraphNode::Channels))
          attach_knob_midi(session, session.adopt_knobs(graph))
        end
        graph
      end

      # Lists the presets by directory (names with their inputs and params).
      # Returns the names.
      def presets
        all = GraphIO.presets
        all.each do |dir, names|
          puts "#{dir}:"
          puts '  (none)' if names.empty?
          names.each do |n|
            doc = GraphIO.parse(File.join(dir, "#{n}#{GraphIO::EXTENSION}")) rescue nil
            extra = []
            extra << "rack #{doc.kind}" if doc&.rack?
            extra << "inputs: #{doc.inputs.map { |i| doc.input_types[i] ? "#{i} (#{doc.input_types[i]})" : i }.join(', ')}" if doc && !doc.inputs.empty?
            extra << "knobs: #{doc.params.keys.join(', ')}" if doc&.rack? && !doc.params.empty?
            extra << "params: #{doc.param_values.map { |k, v| "#{k} #{v}" }.join(', ')}" if doc && !doc.params.empty? && !doc.rack?
            puts "  #{n}#{"  (#{extra.join('; ')})" unless extra.empty?}"
          end
        end
        all.values.flatten.uniq
      end

      # The set of the current Session (its Arrangement: tracks, scenes,
      # knobs, flow), for `save :gig, set`.  Also available as
      # #current_set.
      def set
        Session.current.arrangement
      end
      alias current_set set

      # Registers a runtime block under +name+ for graph documents
      # (`sig.proc(&named_proc(:fold))` saves and loads as that name), or
      # returns the registered block without one.
      #
      #     fold = named_proc(:fold) { |buf| (buf * 3).sin }
      #     220.hz.saw.proc(&fold)
      def named_proc(name, &block)
        name = name.to_sym
        if block
          GraphIO.procs[name] = block
        else
          GraphIO.procs.fetch(name) { raise ArgumentError, "no named proc #{name.inspect}#{GraphIO.suggest(name, GraphIO.procs.keys)}" }
        end
      end
    end
    extend GraphIOMethods
  end
end

require_relative 'graph_io/registry'
require_relative 'graph_io/number_only'
require_relative 'graph_io/document'
require_relative 'graph_io/loader'
require_relative 'graph_io/comments'
require_relative 'graph_io/old_decibels'
require_relative 'graph_io/trusted_code'
require_relative 'graph_io/file_guard'
require_relative 'graph_io/assets'
require_relative 'graph_io/set_writer'
require_relative 'graph_io/rack_writer'
require_relative 'graph_io/read_back'

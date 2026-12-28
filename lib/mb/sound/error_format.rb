# The un- words' table (MB::Sound::Opposites) loads with ErrorFormat: help
# itself loads only on first use (HelpAutoload), and must not load here.
require_relative 'opposites'

module MB
  module Sound
    # One way to print errors for people (ux-fix-1, 2026-10-18), used by the
    # console's exception handler (bin/sound.rb) and the script runner:
    #
    #     NoMethodError: undefined method 'plya' (did you mean play?)
    #
    # A typo at the prompt or an error mb-sound raised on purpose (a bad
    # argument, a missing file, no sound card) is one line plus its
    # suggestions; errors that usually mean a bug when raised inside the
    # library (NoMethodError, TypeError, ...) keep their backtrace, without
    # Pry's and bin/sound.rb's frames.  In the console, Pry's `wtf?` shows
    # the last error's full backtrace.
    module ErrorFormat
      # Error classes that point to a bug when raised inside mb-sound or a
      # gem (KeyError and StopIteration are lookups, not bugs).
      BUG_CLASSES = [
        NameError, TypeError, ZeroDivisionError, FloatDomainError, FrozenError, NotImplementedError,
        SystemStackError, NoMatchingPatternError, LocalJumpError, ThreadError, IndexError, RangeError,
      ].freeze

      # Never treated as bugs (subclasses of BUG_CLASSES).
      NOT_BUGS = [KeyError, StopIteration].freeze

      # Backtrace frames of the console itself, left out of traces.
      CONSOLE_FRAMES = %r{/pry-[^/]*/lib/pry|/bin/sound\.rb:|<internal:|/reline|/irb}

      LIB_DIR = File.expand_path('..', __dir__)

      module_function

      # The error's message without "Did you mean?" blocks and Ruby's
      # "for module MB::Sound" receiver (the console's own), plus its
      # suggestions: [message, [suggestion, ...]].
      def message_and_suggestions(e)
        message = e.message.to_s
        suggestions = []
        message = message.gsub(/\n\s*Did you mean\?\s+(.*?)(?=\n\S|\z)/m) {
          suggestions.concat($1.split(/\s*\n\s*/).map(&:strip).reject(&:empty?))
          ''
        }
        if e.respond_to?(:corrections)
          begin
            suggestions.concat(Array(e.corrections).map(&:to_s))
          rescue StandardError
            nil
          end
        end
        console = e.is_a?(NameError) && (e.receiver.equal?(MB::Sound) rescue false)
        if console && CLEAR_WORDS.include?(e.name)
          # (bare words and calls alike: `clear_all`, `new_set(...)`)
          suggestions.replace([e.name == :reset ? "#{CLEAR_SET}, or pry-reset (Pry's reset of the console itself)" : CLEAR_SET])
        elsif console && !e.is_a?(NoMethodError) && e.name == :session
          # (`session.clear`, `session.reset`: the console has no
          # `session` variable)
          suggestions.replace(["Session.current (the console's session; clear_set empties its set: #{CLEAR_SET[/\((.*)\)/, 1]})"])
        elsif console && !e.is_a?(NoMethodError) && (hint = CONSTANT_GUESSES[e.name])
          suggestions.replace([hint])
        elsif console && !e.is_a?(NoMethodError) && (hint = session_name_hint(e.name))
          suggestions.unshift(hint)
        elsif e.is_a?(NoMethodError) && (e.receiver.is_a?(Symbol) rescue false) && MB::Sound.respond_to?(e.name) && !Symbol.method_defined?(e.name)
          # (ux-notes-1: the maintainer's `swap :growl. seq(...)`, a period
          # for a comma after a name)
          suggestions.replace(["#{e.receiver.inspect}, #{e.name}(...) (a comma after #{e.receiver.inspect}, not a period)"])
        elsif e.is_a?(NoMethodError) && (hint = REMOVED[e.name])
          suggestions.replace([hint])
        elsif console && e.is_a?(NoMethodError) && (hint = GUESSES[e.name])
          # (Ruby's spelling suggestions for these, write and collect, lead
          # nowhere)
          suggestions.replace([hint.call(*e.args.first(1))])
        elsif console && (hint = word_guess(e.name))
          # (bare words and calls alike: `devices`, `unarm :ride`)
          suggestions.replace([hint.call(*(e.is_a?(NoMethodError) ? e.args.first(1) : []))])
        elsif e.is_a?(NoMethodError) && (hint = node_guess(e) || entry_guess(e) || master_guess(e) || sample_guess(e) || grid_tune_guess(e) || value_guess(e))
          suggestions.replace([hint])
        elsif e.instance_of?(ArgumentError) && (hint = arity_guess(e) || command_keyword_guess(e))
          suggestions.replace([hint])
        elsif (hint = load_entry_guess(e))
          suggestions.replace([hint])
        end
        message = message.sub(/ for module MB::Sound\z/, '').sub(/ for module MB::Sound(?=\n)/, '')
        [message.rstrip, suggestions.uniq]
      end

      # `load L.set.knobs_test` (hardware test 2 of live knobs M4): Ruby's
      # own Kernel#load refuses a library entry; preset loads it.
      def load_entry_guess(e)
        return nil unless e.is_a?(TypeError) && e.message.include?('of MB::Sound::Library::Entry into String')
        return nil unless (e.backtrace_locations || []).first(3).any? { |l| l.label.to_s.match?(/(?:\A|#)load\z/) }

        'preset L.set.name (preset loads a library entry: sets, graphs, racks; load is Ruby\'s own file loader)'
      end

      # Console guesses with no method of that name, and what they meant
      # (ux-notes-1: the maintainer's `wire :bowl, clip` and `connect
      # :bowl, clip`, after swap refused a stream; `wire`/`connect` are
      # commands since wire-1, refusing a clip with the same hint):
      # name => Proc of the first argument giving the suggestion.
      CLIP_ON_TRACK = ->(name = :bass, *) {
        n = name.is_a?(Symbol) ? name.inspect : ':bass'
        "swap #{n}, clip (a clip on #{n}'s instrument, at its next launch point; bg #{n}, clip starts a stopped track) " \
          "or wire #{n}, stream (a MIDI stream into #{n}'s instrument)"
      }
      # (sd-ux-fixes-1, the review's #19: `note :lead, "..."` to keep a
      # note with a track's sound; no command by that name, by choice)
      NOTE_ON_TRACK = ->(name = :lead, *) {
        n = name.is_a?(Symbol) ? name.inspect : ':lead'
        "meta #{n}, notes: '...' (kept with #{n}, saved with the set), about: '...' when you save a graph, " \
          "or ui.note '...' (a note about what you hear, with the screen)"
      }
      # (track-strip-1: a track's fader is `level`, one word for it; the
      # mixer words people reach for point there)
      FADER_ON_TRACK = ->(name = :pad, *) {
        n = name.is_a?(Symbol) ? name.inspect : ':pad'
        "level #{n}, -6.db (the track's fader: it stays through a new instrument; pan #{n}, 0.3 places it; " \
          'master_gain -6.db is the whole mix)'
      }
      # (ux-friction-10: the maintainer's `sample 'take.flac'`, wanting to
      # load a recording and play it backward; no console command is named
      # sample, since #sample is every graph node's own method)
      SAMPLE_FILE = ->(path = 'take.flac', *) {
        p = path.is_a?(String) ? path.inspect : "'take.flac'"
        "Sample[#{p}] (the file as a Sample: play it; .reverse plays it backward, .slices(16) cuts it, " \
          "track :keys, Sample[#{p}].instrument puts it on a track's keys)"
      }
      # (ux-friction-12: the maintainer's `bake :a`, then `bounce :a`, to
      # turn what track :a plays into audio; no console command is named
      # bake, since Clip#bake writes MIDI transforms into a clip)
      BAKE_TRACK = ->(*) {
        'capture_audio(4.bars, on: :bar) (records what plays, the master bus, into a Sample), ' \
          'bounce(graph, 4.bars) (renders a graph offline into a Sample), or clip.bake(echo(...)) (a transform\'s notes written into a clip)'
      }
      # (live knobs M3 removed mod_scale and mod_sum: their slots are
      # `around` cables; ux-test of live knobs M3, friction 2, where Ruby
      # suggested mod_samples): name => what replaced it.  Any receiver (a
      # voice's `v.mod_scale`, the console's, a node's); help says it too.
      MOD_SCALE = 'mod_scale is now around: env.around(300, 2.oct) (300 Hz moved up to 2 octaves by env; help :around)'
      MOD_SUM = 'mod_sum is now around: lfo.around(0.5, 0.2) (0.5 moved by lfo times 0.2), or arithmetic, lfo * 0.2 + 0.5 (help :around)'
      REMOVED = { mod_scale: MOD_SCALE, mod_octaves: MOD_SCALE, mod_sum: MOD_SUM, modulation_sum: MOD_SUM }.freeze

      GUESSES = {
        bake: BAKE_TRACK, freeze_track: BAKE_TRACK,
        attach: CLIP_ON_TRACK, note: NOTE_ON_TRACK, gain: FADER_ON_TRACK, trim: FADER_ON_TRACK, volume: FADER_ON_TRACK, vol: FADER_ON_TRACK, fader: FADER_ON_TRACK,
        sample: SAMPLE_FILE, load_sample: SAMPLE_FILE, read_sample: SAMPLE_FILE,
      }.freeze

      # Constants typed at the prompt that live elsewhere, and where
      # (ux-friction-12: the maintainer's `YJIT.stat` suggested
      # MB::Sound::JIT): name => suggestion.
      CONSTANT_GUESSES = {
        YJIT: 'RubyVM::YJIT (RubyVM::YJIT.runtime_stats; MB::Sound::JIT is mb-sound\'s switch that turns it on)',
      }.freeze

      # Console words (bare or called) with no command, and what they meant
      # (sf2-friction-1, the maintainer's take of 2026-12-06: `devices`,
      # then `unarm :ride` twice before `disarm`): name => Proc of the
      # first argument giving the suggestion.  No console command lists
      # audio devices; the hint says where they are listed.
      DEVICES = ->(*) {
        'midi_ports (MIDI devices; ui.show :midi_ports keeps them on screen), latency (the audio output in use), ' \
          'or from a shell bin/audio_check.rb --list (the audio devices)'
      }
      # (`unarm` is disarm's alias since desktop-notes-5; the un- words
      # that aren't commands come from Help::Opposites)
      # (his hardware test, 2026-12-20: `clips` twice after `capture
      # :larp`, looking for the captured clip)
      CLIPS = ->(*) {
        'captures (the clips capture and rec made: captures[:lead_2], to play with bg :name, captures[:lead_2]), ' \
          'tracks (each track and its clip), or ui.show :clips (the clip matrix)'
      }
      # (his take of 2026-12-23: `cables`, with two links on)
      CABLES = ->(*) { 'wires (what `wire` made: streams into tracks, cables on parameters), or links (knobs that follow one another)' }
      # (his take of 2026-12-27: `master_level 0.db`, then `level 0.db`)
      MASTER_GAIN = ->(value = nil, *) { "master_gain#{" #{RubyValue.text(value) || value.inspect}" if value}" }
      WORD_GUESSES = {
        devices: DEVICES, audio_devices: DEVICES, clips: CLIPS, cables: CABLES,
        master_level: MASTER_GAIN, master_volume: MASTER_GAIN,
      }.freeze

      # The word guess for console word +name+ (WORD_GUESSES, then
      # Help::Opposites' un- words), or nil.
      def word_guess(name)
        WORD_GUESSES[name] || Opposites.word_guesses[name]
      end

      # Console words for emptying the set, and what does it (ux-friction-3:
      # the maintainer tried `clear`, `reset`, `session.clear`, `clear
      # :form`, `Session.clear`, "a few others", then asked "How do I
      # clear everything in form/track/bg/etc.?").  Also the methods
      # people call on a Session for it (#value_guess).
      CLEAR_SET = 'clear_set (stops everything and takes out the tracks, scenes, flow, knobs, buses, and racks; ' \
                  'tempo, key, and master gain stay; undo puts it back)'
      CLEAR_WORDS = %i[
        reset clear_session clear_all clear_everything clear_tracks clear_form clear_flow clear_players reset_session
        reset_all reset_set new_set new_session empty_set start_over wipe wipe_set clearset
      ].freeze
      SESSION_CLEAR = %i[clear reset clear_set clear_all reset_all empty wipe new_set clear!].freeze

      # Method names people reach for on graph nodes, and what they meant
      # (feedback-api-guesses: the omnibus19 name test's runners-up for
      # derivative and integral; Kez's `transpose` on a tone after `.fm`,
      # where Ruby suggested "transients"): name => suggestion, or a Proc of
      # the receiver giving one (nil to keep Ruby's).
      SLOPE = 'derivative (the slope of a signal; aliases slope, differentiate)'
      SUM = 'integral (the running sum of a signal; aliases integrate, accumulate)'
      NODE_GUESSES = {
        delta: SLOPE, diff: SLOPE, difference: SLOPE, deriv: SLOPE, ddt: SLOPE,
        cumsum: SUM, running_sum: SUM, accum: SUM, sum: SUM, integ: SUM,
        # (ux-friction-1: the maintainer's `fx :pluck, ->{ it.echo }`)
        echo: 'delay(0.375, feedback: 0.4) (an echo; also tape_echo, ping_pong, dual_delay, or the library\'s L.fx.dub_echo)',
        # (ux-friction-1 round 2: the maintainer's `2.bars.lfo.ramp.exp`
        # for a cutoff sweep, his note "exponential lfo?", then
        # `.unipolar` and `.freerun` on the same LFO)
        exp: EXP_SWEEP = 'at(D3.number..B6.number).freq (an LFO swept in notes, even steps in pitch, as a filter sweep wants) ' \
                         'or 150 * 2 ** lfo.at(0..Math.log2(2000 / 150.0)) (150 to 2000 Hz, exponential)',
        exponential: EXP_SWEEP, expo: EXP_SWEEP,
        unipolar: UNIPOLAR = 'at(150..2000) (it maps the whole -1..1 swing onto 150..2000, so no unipolar step is needed; .at(0..1) for 0 to 1)',
        bipolar: UNIPOLAR,
        freerun: FREERUN = 'freewheel (a bar-synced LFO running free of the timeline: 2.bars.lfo.freewheel; ' \
                           'a Hz LFO like 0.2.hz.lfo already runs free, and free only stops synth voices key-syncing a tone)',
        free_run: FREERUN, freerunning: FREERUN, free_running: FREERUN,
        # (ux-friction-9: the maintainer's `fx :drums, ->{it.crush}`, where
        # Ruby suggested chorus, then `it.crusher` and `it.smash`; crush and
        # bitcrush are node methods since fx-entries-1)
        crusher: CRUSH = 'crush (a bitcrusher: crush(bits: 8, rate: 8000), alias bitcrush), aquantize(8.bits) (fewer bits only), ' \
                         'decimate(8000) (a lower sample rate only), or the library\'s L.fx.lofi (a crushed lo-fi preset)',
        bitcrusher: CRUSH, bitcrushing: CRUSH, crushing: CRUSH,
        smash: SMASH = 'room_smash (drum smash: a wet room, a deep compressor, a softclip; room_smash(:slow_smash) lets more punch through; ' \
                       'also L.fx.room_smash and L.fx.slow_smash)',
        smasher: SMASH,
        transpose: ->(node) {
          next nil unless node.is_a?(Tone)

          'v.hz.transpose(7).fm(...) (transpose the pitch first: .fm, .saw, and the like make it a Tone, ' \
            'which has no transpose) or v.hz.vibrato(5.5, depth: 30.cents) (vibrato that stays a pitch)'
        },
      }.freeze

      # Methods called without the argument they need, by the method's
      # name and the end of its file's path, and what was meant (Ruby's
      # "wrong number of arguments (given 0, expected 1)" names neither
      # the method nor what goes in): [name, path pattern] => suggestion.
      # (ux-friction-3: the maintainer's `kit = sf2(path).sampler(voices:
      # 8)`, then `help sampler` and four show-docs to find its arguments)
      # (Procs: Playable may load after this file)
      SAMPLER_SOURCE = -> {
        'kit.sampler(clip, voices: 8) (sampler plays a source: a clip, midi, or a MIDI file); ' \
          "on a track, track :drums, kit already plays the kit's clips on #{Playable::VOICES} voices, " \
          'and track(:drums) { |c| kit.sampler(c, voices: 4) } picks the voices'
      }
      # (sf2-friction-1: the maintainer's `launch :bell, :bell_1, :now`)
      LAUNCH_POINT = -> {
        'launch :bell, :bell_1, on: :now (the launch point is a keyword: on: :now, :beat, :bar, or bars; in: 2.bars; at: a bar)'
      }
      # (desktop-notes-5: the maintainer's `loop :breakdown` while a demo's
      # flow played, which reached Ruby's Kernel#loop)
      LOOP_SECTION = -> {
        'practice :breakdown (goes to that section of the playing flow next and repeats it until onward), ' \
          'or loop! (repeats the section playing now)'
      }
      # (ux-friction-9: the maintainer's `master { it.reverb(:space).then(L.fx.barberpole) }`;
      # Ruby's Object#then takes a block, and a library Entry's own #then
      # names the chain the same way)
      THEN_BLOCK = -> {
        'sig.then(&L.fx.hall) (then takes a block: the & makes a library effect one), as in master { it.reverb(:space).then(&L.fx.hall) }; ' \
          'on a track: fx :track, [:space, L.fx.hall] (a list chains effects in order); and_then plays another sound after this one ends'
      }
      # (fx-entries-1: crush takes its settings by name, so `crush(4)` and
      # `crush(4, 6000)` say which is which)
      CRUSH_KEYWORDS = -> {
        'crush(bits: 4, rate: 6000) (the bit depth and the hold rate in Hz, by name; crush alone is 8 bits at 8000 Hz)'
      }
      # [name, path pattern (nil: Ruby's own Kernel method), arguments
      # given (nil: any)] => suggestion.
      ARITY_GUESSES = {
        [:sampler, %r{/sampler/(?:sf2|instrument)\.rb\z}, 0] => SAMPLER_SOURCE,
        [:launch, %r{/(?:cue|arrangement)_methods\.rb\z}, 3] => LAUNCH_POINT,
        [:loop, nil, nil] => LOOP_SECTION,
        [:then, nil, nil] => THEN_BLOCK,
        [:crush, %r{/distortion_methods\.rb\z}, nil] => CRUSH_KEYWORDS,
      }.freeze

      # (ux-friction-9: the maintainer's `fadeout :bass, over: 4.bars, curve:
      # :cubic`, then the same on stop; session fades are straight gain
      # ramps, and the fader's ramps take a curve)
      FADE_CURVE = -> {
        'level :bass, 0, over: 4.bars, curve: :cubic (a shaped fade moves the track\'s fader; fadeout and stop fade in straight gain ramps), ' \
          'then stop :bass, in: 4.bars (and level :bass, 0.db before it plays again)'
      }
      # Keywords console commands don't take, by the keyword, the command's
      # file, and the commands, and what was meant (Ruby's "unknown
      # keyword: :curve" names neither the command nor what works):
      # [keyword, path pattern, command names] => suggestion.
      COMMAND_KEYWORDS = {
        [:curve, %r{/playback_methods\.rb\z}, %i[fadeout fadein stop outro]] => FADE_CURVE,
      }.freeze

      # The COMMAND_KEYWORDS suggestion for Ruby's unknown keyword
      # ArgumentError +e+ (raised at the command's def line), or nil.
      def command_keyword_guess(e)
        word = e.message[/\Aunknown keyword: :(\w+)\z/, 1] or return nil
        loc = e.backtrace_locations&.first or return nil
        COMMAND_KEYWORDS.each do |(key, path, names), hint|
          return hint.call if key == word.to_sym && loc.path.to_s.match?(path) && names.include?(loc.base_label.to_s.to_sym)
        end
        nil
      end

      # The ARITY_GUESSES suggestion for Ruby's arity ArgumentError +e+
      # (raised at the called method's def line), or nil.
      def arity_guess(e)
        given = e.message[/\A(?:\w+[!?]?: )?wrong number of arguments \(given (\d+), expected/, 1] or return nil # (a recorded DSL method's error starts with its name)

        loc = e.backtrace_locations&.first or return nil
        ARITY_GUESSES.each do |(name, path, n), hint|
          next unless n.nil? || n == given.to_i
          found = path ? loc.base_label == name.to_s && loc.path.to_s.match?(path) : loc.label == "Kernel##{name}"
          return hint.call if found
        end
        nil
      end

      # The NODE_GUESSES suggestion for NoMethodError +e+ on a graph node,
      # or nil.
      def node_guess(e)
        node = e.receiver
        return nil unless node.is_a?(GraphNode) || node.is_a?(GraphNode::Channels)

        hint = NODE_GUESSES[e.name]
        hint.respond_to?(:call) ? hint.call(node) : hint
      rescue StandardError
        nil
      end

      # Names tried on a Sample to play it or put it on the keys
      # (ux-friction-10: the maintainer's `z.sample`; a Sample has no
      # #sample, which would make it look like a graph node to everything
      # that asks).
      SAMPLE_PLAYS = %i[sample samples to_sample keys keymap to_synth synth patch].freeze

      # For NoMethodError +e+ on a Sample (SAMPLE_PLAYS), or on audio data
      # as #read gives it (a Sample method on an Array of channels or a
      # Numo array: `d.slices(16)`), the working form; else nil.
      def sample_guess(e)
        r = e.receiver
        if r.is_a?(Sample) && SAMPLE_PLAYS.include?(e.name)
          'sample.instrument (the sample on the keys from its root: track :keys, sample.instrument, then arm :keys), ' \
            'sample.node (a graph playing it once), or play sample'
        elsif SamplerMethods.audio_channels?(r) && Sample.method_defined?(e.name) && !%i[[] length size].include?(e.name)
          "Sample[d].#{e.name}#{"(#{e.args.map { |a| RubyValue.text(a) rescue a.inspect }.join(', ')})" unless e.args.empty?} " \
            '(read gives an Array of channels; Sample[d] makes it a Sample, and Sample["file"] reads the file as one)'
        end
      rescue StandardError
        nil
      end

      # Methods people call on what `master` shows to change the chain
      # (desktop-notes-5: the maintainer's `master.chain`, wanting "to inject
      # a volume level change before the master pipeline because
      # everything is saturating").
      # (String methods such as prepend, insert, and << are the View's own.)
      MASTER_EDITS = %i[chain append unshift push before after pre post gain volume level trim fx effects].freeze

      # What turns the mix down before the master chain, and how a chain
      # changes, for NoMethodError +e+ on a MasterRack::View, or nil.
      def master_guess(e)
        return nil unless e.receiver.is_a?(Session::MasterRack::View) && MASTER_EDITS.include?(e.name)

        'master_gain -16.db (the master gain comes before the master chain: it turns the mix down going in; -10 dB by default, ' \
          'post: true moves it after), turn :"master/trim", -6.db (a knob always right before the chain: ramps, launch points, learn), ' \
          'or master { |mix| ... } (a new chain; master alone shows the one playing)'
      rescue StandardError
        nil
      end

      # Operators people reach for to chain library effects (ux-friction-1:
      # the maintainer's `L.fx.cabinet | L.fx.asymmetric`, `&`, `+`), and
      # the list that chains them.
      ENTRY_CHAIN = %i[| & + >> << chain pipe compose].freeze

      # The ENTRY_CHAIN suggestion for NoMethodError +e+ on a library
      # Entry, or nil.
      def entry_guess(e)
        entry = e.receiver
        return nil unless entry.is_a?(Library::Entry) || entry.is_a?(Library::Composed)
        return kit_tune_guess(entry, e) if entry.kind == :kit && KIT_TUNE.include?(e.name)
        if GraphNode.method_defined?(e.name) && !ENTRY_CHAIN.include?(e.name)
          # (DSL methods compose on effects since fx-entries-1; what is
          # left is what can't: Library::Composing::EXCLUDED, and entries
          # that aren't effects)
          return effect_entry_guess(entry, e) if %i[effect master].include?(entry.kind)
          return non_effect_guess(entry, e) unless %i[generator clip].include?(entry.kind) && Sequence::Clip.method_defined?(e.name)
        end
        return clip_entry_guess(entry, e) unless ENTRY_CHAIN.include?(e.name)

        other = e.args.first
        b = other.is_a?(Library::Entry) || other.is_a?(Library::Composed) ? other.head_path : 'L.fx.hall'
        Library::Entry.chain_hint(entry.head_path, b)
      rescue StandardError
        nil
      end

      # How to follow effect +entry+ (an Entry or a Library::Composed) with
      # a DSL method that doesn't compose on it (Library::Composing::
      # EXCLUDED: operators, plumbing, methods taking blocks), named by
      # NoMethodError +e+: an operator's level spelling, else the track's
      # list or the graph spelling, with the arguments given.  (Until
      # fx-entries-1 every DSL method gave this: ux-friction-9, the
      # maintainer's `L.fx.room_smash.limit.limit`, which composes now.)
      def effect_entry_guess(entry, e)
        call = "#{e.name}#{call_args(e.args)}"
        path = entry.head_path
        if ARITHMETIC_OPERATORS.include?(e.name)
          operand = e.args.empty? ? 'x' : call_args(e.args)[1...-1]
          return "#{path}.at(0.5) (scales the effect's output; operators on library effects don't chain them), " \
                 "or in a graph: sig.then(&#{path}) #{e.name} #{operand}"
        end
        "fx :track, [#{path}, ->{ it.#{call} }] (a list chains effects in order), or in a graph: sig.then(&#{path}).#{call}"
      end

      # Signal arithmetic people try on a library effect (#effect_entry_guess).
      ARITHMETIC_OPERATORS = %i[* / - **].freeze

      # What a DSL node method on a library entry that isn't an effect (an
      # instrument, a kit, a generator) means instead (fx-entries-1: node
      # methods compose on effects only): the track's insert, with the
      # arguments given.
      def non_effect_guess(entry, e)
        call = "#{e.name}#{call_args(e.args)}"
        k = entry.kind.to_s.tr('_', ' ')
        "#{entry.head_path} is #{k.match?(/\A[aeiou]/) ? 'an' : 'a'} #{k}, not an effect: node methods chain on library effects " \
          "(L.fx.room_smash.limit); on a track playing it, fx :track, ->{ it.#{call} }"
      end

      # +args+ (a NoMethodError's arguments) as Ruby for a call: "" or
      # "(800, quality: 2)".
      def call_args(args)
        list = args.dup
        kw = list.last.is_a?(Hash) && list.last.keys.all?(Symbol) ? list.pop : {}
        text = ->(v) { RubyValue.text(v) rescue v.inspect }
        parts = list.map(&text) + kw.map { |k, v| "#{k}: #{text.(v)}" }
        parts.empty? ? '' : "(#{parts.join(', ')})"
      end

      # Methods people call on a kit entry to pitch it (ux-friction-4, the
      # maintainer's take of 2026-11-21: `track :drums,
      # L.kit.jazz.transpose(-3)`, then `.tune(-3)`; since kit-tune-1 kit
      # entries take .tune and .transpose themselves: Library::KitEntry).
      KIT_TUNE = %i[pitch detune retune semitones shift].freeze

      # How to pitch kit entry +entry+ (NoMethodError +e+ named a KIT_TUNE
      # method), with the value given: .tune (every drum, in semitones),
      # and .transpose for moving the rhythms onto other drums.
      def kit_tune_guess(entry, e)
        v = e.args.first
        v = v.semitones if v.is_a?(Interval)
        v = v.is_a?(Numeric) ? v : -3
        text = RubyValue.text(v.is_a?(Float) && v == v.round ? v.round : v)
        "track :drums, #{entry.head_path}.tune(#{text}) (every drum #{text} semitones, each key still the same drum; on the track, " \
          "the knob :\"drums/tune\"); #{entry.head_path}.transpose(#{text}) moves the rhythms #{text} keys instead, onto other drums"
      end

      # Methods people call on a drum grid or clip to pitch its drums
      # (kit-tune-1: the maintainer's `grid(kick: 'x...x...').loop.tune(-6)`):
      # a grid has notes, not pitch; the kit has the tune.
      GRID_TUNE = %i[tune pitch detune retune semitones].freeze

      # How to tune the drums a grid or drum clip plays (NoMethodError +e+
      # on a Sequence::Kit or Clip named a GRID_TUNE method), or nil.
      def grid_tune_guess(e)
        r = e.receiver
        return nil unless GRID_TUNE.include?(e.name) && (r.is_a?(Sequence::Kit) || r.is_a?(Sequence::Clip))
        v = e.args.first
        v = v.semitones if v.is_a?(Interval)
        text = v.is_a?(Numeric) ? RubyValue.text(v.is_a?(Float) && v == v.round ? v.round : v) : '-6'
        "track :drums, L.kit.tr909.tune(#{text}) (the kit pitches its drums, #{text} semitones; any kit: L.kit.tr808.tune(#{text}), " \
          "kit(:acoustic, tune: #{text})), then bg :drums, your grid; .transpose(#{text}) on a grid moves its rhythms onto other drums"
      rescue StandardError
        nil
      end

      # A clip method (transpose, echo, ...) on a generator or clip entry
      # that hasn't been called (the maintainer's take, 2026-11-21: `bg
      # :drums, L.gen.beat.techno.transpose(4)` said "undefined method
      # 'transpose' for an instance of MB::Sound::Library::Entry", and
      # `L.gen.beat.techno.call.transpose(1)` worked): the call that makes
      # the clip, or nil.
      def clip_entry_guess(entry, e)
        return nil unless %i[generator clip].include?(entry.kind) && Sequence::Clip.method_defined?(e.name)

        "#{entry.head_path}.call.#{e.name}#{call_args(e.args)} (a library #{entry.kind} gives its clip when called; " \
          "#{entry.head_path}(...) takes its params)"
      end

      # True for a note length method tried on an Array of notes (a
      # chord; see #value_guess): n1..n128, the long names, len.
      def chord_length?(name)
        name == :len || Sequence::Duration::NAMES.key?(name) || Sequence::Duration::DIVISIONS.any? { |d| name == :"n#{d}" }
      end

      # Names tried on a musical Duration for its length in seconds (see
      # #value_guess).
      DURATION_SECONDS = %i[seconds secs sec in_seconds as_seconds to_secs to_sec].freeze

      # Words for how hard a note is played, tried on a Note.
      NOTE_LEVELS = %i[vel velocity v].freeze

      # Mode names and wave shapes tried as methods on values (ux-friction-1
      # round 2: the maintainer's `scale.phrygian`, `A2.minor`, and
      # `1.beat.ramp.lfo`), and what they meant, or nil.
      def value_guess(e)
        r = e.receiver
        name = e.name
        if r.is_a?(Scale) && Scale.names.include?(name)
          "scale(#{name.inspect}) (a mode by name; scale(#{name.inspect}, :a) on A)"
        elsif r.is_a?(Note) && Scale.names.include?(name)
          "scale(#{name.inspect}, #{r.name}) (the mode first, then the root)"
        elsif r.is_a?(Note) && NOTE_LEVELS.include?(name)
          # (carols-fixes-1: `C4.vel(0.3)`, tried by four of six musicians)
          v = e.args.length == 1 && e.args[0].is_a?(Numeric) ? RubyValue.text(e.args[0]) : 0.3
          "#{r.name}.n8.vel(#{v}) (a note takes its velocity once it has a length; #{r.name}.n4 is a step as long as seq's)"
        elsif r.is_a?(Sequence::Duration) && Tone::WAVE_TYPES.include?(name)
          d = RubyValue.to_ruby(r)
          "#{d}.lfo.#{name} (the shape comes after .lfo; #{d}.hz.#{name} is a tone at that rate)"
        elsif r.is_a?(Numeric) && !r.is_a?(Sequence::Duration) && %i[lfo lfo_hz].include?(name)
          # (ux-test of live knobs M3, friction 8: `0.3.lfo` typed for a
          # resonance LFO by habit)
          n = RubyValue.text(r) rescue r.inspect
          "#{n}.hz.lfo (an LFO's rate is a frequency: #{n}.hz.lfo; 2.bars.lfo follows the tempo)"
        elsif r.is_a?(Numeric) && !r.is_a?(Decibels) && name == :before
          n = RubyValue.receiver(r)
          "#{n}.bars.before (just before a place in time, so it says its unit: #{n}.bars.before => 5000.hz, #{n}.bars => 200.hz)"
        elsif r.is_a?(LaunchPoint::Bar) && name == :before
          "#{r} => [5000.hz, 200.hz] (a jump: the value it arrives at, and the one it goes on from)"
        elsif (r.is_a?(Length) || r.is_a?(Numeric)) && name == :after
          l = r.is_a?(Length) && RubyValue.text(r) || (r.is_a?(Numeric) ? "#{RubyValue.receiver(r)}.bars" : '4.bars')
          "#{l} (a point already means from there on: #{l}.before => 5000.hz, #{l} => 200.hz)"
        elsif r.is_a?(Sequence::Duration) && DURATION_SECONDS.include?(name)
          # (fixes-20, a song writer's `2.bars.seconds`; Ruby suggested
          # "send".  Duration#seconds was removed 2026-10-11: `x.seconds`
          # means a Length of x seconds on numbers and nodes)
          d = RubyValue.to_ruby(r)
          "#{d}.to_seconds (seconds at the tempo right now, a Float that doesn't follow later tempo changes); " \
            "length-taking methods take #{d} itself and follow the tempo: adsr(#{d}, ...), x.until(#{d}), delay(#{d})"
        elsif r.is_a?(Array) && chord_length?(name) && !r.empty? && r.all? { |n| n.is_a?(Note) || n.is_a?(Numeric) }
          # (fixes-21, a persona's `[C5, Eb5].n2`: a chord takes its length
          # as a one-step seq, also inside a phrase)
          chord = "[#{r.map { |n| n.is_a?(Note) ? n.name : RubyValue.text(n) }.join(', ')}]"
          len = name == :len ? "len(#{e.args.map { |a| RubyValue.text(a) rescue a.inspect }.join(', ')})" : name
          "seq(#{chord}).#{len} (a chord with its own length; in a phrase: seq(G4.n8, seq(#{chord}).#{len}, A4.n4))"
        elsif (r.is_a?(Session) || r.equal?(Session)) && SESSION_CLEAR.include?(name)
          CLEAR_SET
        elsif (r.is_a?(UI::Facade) || r.is_a?(UI::Pending)) && %i[warn warning warnings].include?(name)
          # (his `ui.warn`, looking for where warnings show with a screen up)
          'ui.messages (the messages pane, NAV m: warnings from players and threads; the console\'s own commands warn in the REPL) ' \
            'or ui.message 1 (the newest in full)'
        elsif (r.is_a?(Sequence::Clip) || r.is_a?(Sequence::Kit)) && CLIP_LATER.include?(name)
          # (ux-friction-9: the maintainer's `clip.echo(...).delay(1.n4)`)
          amount = e.args.first.nil? ? '1.n4' : (RubyValue.text(e.args.first) rescue '1.n4')
          "shift(#{amount}) (moves the notes later; notes pushed past the clip's end drop out), rotate(#{amount}) (wraps them around: " \
            'the loop starts later), or on a track: track :bass, nudge: 10.ms (every note a fixed time late); delay on a signal is an echo'
        end
      rescue StandardError
        nil
      end

      # Names people try on a clip to move its notes later (#value_guess).
      CLIP_LATER = %i[delay offset late later displace push].freeze

      # For a bare word the console doesn't know that names something in
      # the current Session (a track, scene, or knob), the Symbol to write
      # (`design bowl` for `design :bowl`; ux-notes-1), else nil.
      def session_name_hint(name)
        return nil unless name.is_a?(Symbol)
        s = Session.existing or return nil
        arr = s.arrangement
        kind = if arr.tracks.key?(name) then 'track'
               elsif arr.scenes.key?(name) then 'scene'
               elsif s.knobs.key?(name) then 'knob'
               end
        kind && "#{name.inspect}, the #{kind}'s name"
      rescue StandardError
        nil
      end

      # "Class: message (did you mean x?)", the message's later lines kept.
      def summary(e)
        message, suggestions = message_and_suggestions(e)
        text = "#{e.class.name}: #{message}"
        text << " (did you mean #{suggestions.first(3).join(', ')}?)" unless suggestions.empty?
        text
      end

      # True if +e+ prints as #summary alone (see the module description).
      def short?(e)
        return true if NOT_BUGS.any? { |c| e.is_a?(c) }
        return true unless BUG_CLASSES.any? { |c| e.is_a?(c) }
        # A constant typed at the prompt that isn't a note name reaches
        # MB::Sound.const_missing's super inside lib/ (ux-friction-1 round
        # 2: the maintainer's `motifs(III, ...)` printed a backtrace)
        return true if e.instance_of?(NameError) && e.backtrace_locations&.first&.label.to_s.end_with?('MB::Sound.const_missing')
        # A proxy's method_missing passing an unknown name to super (`ui.warn`,
        # `ui.foo`: UI::Facade) raises from inside lib/ for a typo at the
        # prompt (ux-friction-1 round 2)
        return true if e.is_a?(NoMethodError) && e.backtrace_locations&.first&.label.to_s.end_with?('#method_missing')

        !raised_inside?(e)
      end

      # True if +e+'s first backtrace frame is in mb-sound's lib/ or a gem
      # (not the user's code at the prompt or in a script).
      def raised_inside?(e)
        path = e.backtrace&.first.to_s.sub(/:\d+:in .*\z/, '')
        return false if path.empty?

        path.start_with?(LIB_DIR) || path.include?('/gems/') || path.include?('/bundler/') || path.start_with?('<internal:')
      end

      # Frames of +e+'s backtrace outside mb-sound's lib/, gems, and Ruby
      # itself: the script's own lines, the first of them where the call
      # into mb-sound was made.
      def user_frames(e)
        (e.backtrace || []).reject { |l|
          path = l.sub(/:\d+:in .*\z/, '')
          path.start_with?(LIB_DIR) || path.include?('/gems/') || path.include?('/bundler/') || path.start_with?('<internal:')
        }
      end

      # The text for +e+ ending a script (a song file with `require
      # 'mb/sound/dsl'`, a bin/ script): the script's own line first, then
      # #summary; for errors that look like a bug inside mb-sound (see
      # #short?), a line saying how many frames inside mb-sound are left
      # out and how to see them, or the whole trace when +trace+
      # (MB_SOUND_TRACE=1; fixes-21: a persona's first error scrolled off
      # under 55 frames of the library, and his tail -n 40 showed no
      # message).  Printed for errors ending a script only with
      # MB_SOUND_SHORT_ERRORS=1 (see #short_script_errors?).
      def script_text(e, trace: ENV['MB_SOUND_TRACE'].to_s.match?(/\A(1|true|yes)\z/i))
        frames = user_frames(e)
        where = frames.first&.sub(/:in .*\z/, '')&.sub(/\A(.*?)(:\d+)?\z/) { "#{Internal.relative_to_pwd($1)}#{$2}" }
        line = "#{"#{where}: " if where}#{summary(e)}"
        return line if short?(e) && !trace

        all = e.backtrace || []
        return "#{line}\n  #{all.join("\n  ")}" if trace

        hidden = all.length - frames.length
        "#{line}\n  (raised inside mb-sound: #{hidden} line#{'s' unless hidden == 1} of trace left out; MB_SOUND_TRACE=1 prints them)"
      end

      # True if errors ending scripts print short (#script_text): the
      # environment switch MB_SOUND_SHORT_ERRORS=1, which persona rooms set
      # (the maintainer, 2026-12-02: "Default to traces ..., but hide trace
      # by default in persona sessions"); MB_SOUND_TRACE=1 still prints
      # Ruby's full trace.
      def short_script_errors?(env = ENV)
        flag = ->(name) { env[name].to_s.match?(/\A(1|true|yes)\z/i) }
        flag.('MB_SOUND_SHORT_ERRORS') && !flag.('MB_SOUND_TRACE')
      end

      # Prints +e+ (an error ending a script) as #script_text on stderr
      # when #short_script_errors?, returning true; otherwise false, and
      # Ruby prints its own trace (ExitClose.error_printer).
      def print_script_error(e)
        return false unless short_script_errors?

        $stderr.puts(script_text(e))
        true
      end

      # The console's text for +e+: #summary for short errors, else a
      # backtrace without the console's frames; colored if +color+.  A curve
      # that the call can't read (Curve::Misread) has a dim line more, the call
      # as it would do, made from +code+, the line that was typed.
      def console(e, color: ColorPolicy.color?($stdout), code: nil)
        text = if short?(e)
                 line = summary(e)
                 line = color ? colorize(line) : line
                 if e.is_a?(Curve::Misread)
                   hint = e.hint(code)
                   line = "#{line}\n#{color ? "\e[2m#{hint}\e[0m" : hint}"
                 end
                 line
               else
                 trace = MB::U.color_trace(e, exclude: CONSOLE_FRAMES)
                 _, suggestions = message_and_suggestions(e)
                 trace = "#{trace}\n\e[33mDid you mean #{suggestions.first(3).join(', ')}?\e[0m" unless suggestions.empty?
                 color ? trace : ColorPolicy.strip(trace)
               end
        text
      end

      # Keywords people guess for recorded DSL methods, and the keyword
      # they meant (ux-friction-1 round 2: the maintainer's
      # `unison(5, pan: 0..1)` and `motifs(..., length: 1.n8)`):
      # method name => { guess => keyword }.
      KEYWORD_GUESSES = {
        unison: { pan: :spread, width: :spread, stereo: :spread, amount: :detune, cents: :detune },
        motifs: { length: :legato, gate: :legato, note_length: :legato, steps: :step, division: :step, scale: :range },
      }.freeze

      # Ruby's own argument errors (arity and keywords), which
      # #argument_help rewrites.
      ARGUMENT_ERROR = /\A(?:wrong number of arguments \(.+\)|unknown keywords?: .+|missing keywords?: .+)\z/

      # For Ruby's arity or keyword ArgumentError +e+ raised by the method
      # +name+ of +receiver+ itself (not by something it called), a new
      # error naming the method, with did_you_mean suggestions for unknown
      # keywords from its keywords (or the list of them) and, for arity and
      # missing keywords, its signature; else nil.  The DSL's recorders
      # call it (GraphNode::Recipe.record), so every recorded DSL method
      # suggests (ux-fix-1: `lp4(800, resonanse: 0.3)`) and says what it
      # takes (notes-fix-1: `lp4` alone).
      #
      # +method+ (an UnboundMethod or Method) skips finding the raising
      # method from the backtrace (MIDI::Stream's transforms, whose errors
      # come from the transform classes they build); +keys+ adds keywords
      # it takes through **options; +hints+ maps other guesses at a
      # keyword to the keyword (`echo(transpose: 5)`: pitch:); +example+
      # is a working call, added after "e.g.".
      def argument_help(e, receiver, name, method: nil, keys: nil, hints: nil, example: nil)
        return nil unless e.message.match?(ARGUMENT_ERROR)
        meth = method || raising_method(e, receiver, name) or return nil

        keys = (keywords_of(meth) + keys.to_a).uniq
        hints ||= KEYWORD_GUESSES[name.to_sym]
        text = "#{name}: #{e.message}"
        found = []
        if (m = e.message.match(/\Aunknown keywords?: (.+)\z/))
          return nil if keys.empty? && example.nil?
          unknown = m[1].scan(/:(\w+[?!]?)/).flatten
          found = unknown.flat_map { |u|
            hint = hints&.[](u.to_sym)
            hint ? [hint.to_s] : DidYouMean::SpellChecker.new(dictionary: keys.map(&:to_s)).correct(u)
          }.uniq
          text << " (#{name} takes #{keys.map { |k| "#{k}:" }.join(', ')})" if found.empty? && !keys.empty?
        else
          text << "; #{name}(#{signature(meth)})"
        end
        text << "; e.g. #{example}" if example
        text << "\nDid you mean?  #{found.map { |k| "#{k}:" }.join("\n                ")}" unless found.empty?
        error = ArgumentError.new(text)
        error.set_backtrace(e.backtrace_locations || e.backtrace)
        error
      rescue StandardError
        nil
      end

      # The method of +receiver+ named +name+ (or a super method) that
      # raised +e+ itself, or nil.
      def raising_method(e, receiver, name)
        loc = e.backtrace_locations&.first or return nil
        chain = []
        meth = receiver.method(name)
        (chain << meth; meth = meth.super_method) while meth
        # (Ruby reports arity and keyword errors at the def line; wrappers
        # defined in the same file may come first)
        meth = chain.find { |m| m.source_location == [loc.path, loc.lineno] } || chain.find { |m| m.source_location&.first == loc.path }
        return nil if meth.nil? || meth.name != loc.base_label.to_sym && meth.original_name != loc.base_label.to_sym

        meth
      end

      # The keyword names +meth+ takes.
      def keywords_of(meth)
        meth.parameters.filter_map { |type, key| key if type == :key || type == :keyreq }
      end

      # The parameter list of +meth+ as written in its source (defaults
      # included), or built from its parameters.
      def signature(meth)
        file, line = meth.source_location
        if file && File.file?(file)
          require 'prism'
          node = find_def(Prism.parse_file(file).value, meth.original_name, line)
          return node.parameters&.slice.to_s.gsub(/\s*\n\s*/, ' ') if node
        end

        meth.parameters.map { |type, n|
          case type
          when :req then n.to_s
          when :opt then "#{n} = ..."
          when :rest then "*#{n}"
          when :keyreq then "#{n}:"
          when :key then "#{n}: ..."
          when :keyrest then "**#{n}"
          when :block then "&#{n}"
          end
        }.compact.join(', ')
      end

      # The `def` of +name+ starting at +line+ under Prism +node+, or nil.
      def find_def(node, name, line)
        return node if node.is_a?(Prism::DefNode) && node.name == name && node.location.start_line == line

        node.compact_child_nodes.each do |c|
          next if c.location.start_line > line || c.location.end_line < line
          found = find_def(c, name, line) and return found
        end
        nil
      end

      # Colors a #summary: the class name red, suggestions yellow.
      def colorize(text)
        text
          .sub(/\A([\w:]+):/) { "\e[1;31m#{$1}\e[0m:" }
          .sub(/ \(did you mean (.*)\?\)$/) { " (did you mean \e[33m#{$1}\e[0m?)" }
      end
    end
  end
end

module MB
  module Sound
    class Arrangement
      # Patches are checked when they are stored (ux-r3 item 6; pattern F,
      # "fail at definition, not at first use"): #track, #scene, and #arm
      # build the patch once right away, so a mistake inside it shows at
      # the prompt that caused it, with the track's name and the line in
      # the patch, instead of in the messages pane bars later when a scene
      # or the live monitor first builds it.
      #
      # Every method that stores a Track or Scene calls #check_patch
      # (a guard spec walks this file's methods with Prism to keep it so).
      #
      # The check builds the patch in the Session's context with the
      # random state kept (a check draws no seeds the song would see) and
      # throws the graph away.  It needs something to build from: the
      # clip the track will play (a scene's value, the track's clip), else
      # PROBE, a one-note loop on C2 (MIDI 36, the GM kick, so drum kits
      # find a voice).  A patch written for another kind of
      # source (a Kit's methods on the probe clip, a kit with no kick)
      # can't be checked without one, so a NoMethodError whose receiver is
      # the probe itself, or a SourceMismatch, passes (it is checked again
      # with the real clip when a scene or `bg` gives it one).
      module PatchCheck
        # A patch failed to build: an ArgumentError naming the track, what
        # it was built from, and the line inside the patch.
        class PatchError < ArgumentError
          # The track's name.
          attr_reader :track

          # The exception the patch raised.
          attr_reader :original

          def initialize(message, track: nil, original: nil)
            super(message)
            @track = track
            @original = original
          end
        end

        # What a patch is built from when nothing better is known.
        def self.probe
          @probe ||= MB::Sound.seq(MB::Sound::C2, key: nil).n4.loop.named(:patch_check)
        end

        # Builds +patch+ for track +name+ from +source+ (a clip, kit, or
        # live clip; PROBE if nil), through the effect insert +fx+ (a chain,
        # see Fx; nil for none) it will play through, and throws the graph
        # away.  Returns true
        # if it built (or can't be checked without the right kind of
        # source), else reports the error (see #report_patch_error) and
        # returns nil: raised in scripts and specs, printed at the prompt
        # in live mode.  +what+ says what stored the patch, for the message
        # (e.g. "track :y", "scene :drop"); +hint+ is added to an insert's
        # error (see #fx_error).
        def check_patch(name, patch, source = nil, what: "track #{name.inspect}", fx: nil, hint: nil)
          @checked_graph = nil
          return true if patch.nil?
          probe = source.nil?
          source ||= PatchCheck.probe
          build_checked(name, patch, source, probe, what, fx, hint)
        end

        # Checks effect insert +chain+ (see Fx.chain; nil or empty for
        # none) on track +tr+'s patch before #fx stores it, as #check_patch
        # does: the patch built from the clip the track plays (else PROBE)
        # through +chain+ (take-channel-counts-1: an insert that can't
        # process what the patch makes used to fail in the rebuild, after
        # the track had stored it).  True for no change or no effects.
        #
        # With +rebuild+ (the track plays: its rebuild follows), the check's
        # build is the rebuild's where it can be (#check_build, #carry_check:
        # from the playing build's clip and seeds), so `fx` builds the
        # instrument once, not twice: half the line's time, and half the
        # garbage that starts a collection while it runs (typed-lines-1).
        # Not for a patch without a knob owner, whose insert's params
        # Track#build makes no knobs of.
        def check_fx(tr, chain, what:, rebuild: false)
          return true if chain.nil? || chain.empty? || (tr.fx || []) == chain
          if rebuild && tr.patch.respond_to?(:knob_owner) && tr.patch.knob_owner && (again = carry_check(tr.name, tr.clip, notes: false))
            return carry_reach(tr.name) { check_build(tr.name, tr.patch, again[0], what: what, fx: chain, carry: again[1]) }
          end
          check_patch(tr.name, tr.patch, tr.clip, what: what, fx: chain)
        end

        # Track +name+'s sound as a graph to look at while it is not
        # playing: what the inspector and a control surface's DESIGN show
        # for it (the params, sections, and knobs of what it will play).
        # A patch track's patch is built from its clip (else PROBE) as a
        # check builds it, with the random state kept, once per patch and
        # clip (its effect insert too), and never played; a graph track gives its graph.  Nil for
        # no such track, or a patch that doesn't build from what it has.
        def idle_graph(name)
          tr = @mutex.synchronize { @tracks[name] } or return nil
          return tr.graph unless tr.patch

          clip = tr.clip
          @idle_lock.synchronize do
            hit = @idle_graphs[name]
            return hit[3] if hit && hit[0].equal?(tr.patch) && hit[1].equal?(clip) && hit[2].equal?(tr.fx)

            graph = idle_build(tr, clip)
            names = @mutex.synchronize { @tracks.keys }
            @idle_graphs.select! { |n, _| names.include?(n) }
            @idle_graphs[name] = [tr.patch, clip, tr.fx, graph] if graph
            graph
          end
        end

        # (see #idle_graph) track +tr+'s build (its patch through its effect
        # insert, as Track#build plays it: the insert's nodes marked apart,
        # Fx.insert_nodes) from +clip+, else PROBE; nil when neither builds.
        def idle_build(tr, clip)
          [clip, PatchCheck.probe].compact.uniq.each do |source|
            g = begin
              MB::Sound.keeping_random_state do
                Session.with_context(session: @session) do
                  GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) { with_keys(tr.name, source) { tr.build(source) } }
                end
              end
            rescue ScriptError, StandardError
              nil
            end
            return g if g
          end
          nil
        end
        private :idle_build

        # A check of +patch+ for a playing track +name+ given a new
        # instrument (#track; its rebuild follows in the same command) that
        # is the rebuild's build: +patch+ built from +source+ (the clip the
        # rebuild plays) in the caller's context, drawing its seeds from the
        # root generator as the rebuild would, kept for #build_patch to
        # take (#take_checked_build), so the instrument builds once instead
        # of twice (load-lag-1: a digibrass or SQ-80 build is ~100-200 ms).
        # The build goes through the effect insert +fx+ the track will
        # have, as #build_patch would put it on, so the insert is checked
        # too.  A build #build_patch doesn't take puts the generator back
        # (#drop_checked_build: as #check_patch keeps it).  Returns as
        # #check_patch does.
        #
        # +carry+ is for a rebuild that carries the running state, the same
        # line typed again (#carry_check): the playing build's seeds ([rng,
        # seed]), which this build draws from outside the root generator's
        # stream, as that rebuild would.
        def check_build(name, patch, source, what: "track #{name.inspect}", fx: nil, hint: nil, carry: nil)
          start = carry || [Internal.root_rng.dup, Internal.root_seed]
          knobs = build_values(name)
          stage = :patch
          link = []
          build = -> {
            GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) {
              g = with_keys(name, source) { patch.call(source) }
              stage = :fx
              apply_checked(fx, g, link, name)
            }
          }
          # (in the track's Session, as #check_patch builds)
          inside = -> { Session.current.equal?(@session) ? build.call : Session.with_context(session: @session, &build) }
          graph = carry ? Arrangement.from_seeds(carry, &inside) : inside.call
          if (wide = wide_error(name, graph, fx, what))
            Internal.restore_rng(start[0], start[1]) unless carry
            stage = :built # (its report raises in scripts: not the build's error)
            return report_patch_error(wide)
          end
          @session.container?(name)&.insert_built!(graph) unless fx.nil? || fx.empty?
          self.checked_build = CheckedBuild.new(patch: patch, source: source, fx: fx, start: start, graph: graph, after: carry ? nil : Internal.root_rng.dup, after_seed: carry ? nil : Internal.root_seed, knobs: knobs)
          true
        rescue ScriptError, StandardError => e
          raise if stage == :built
          Internal.restore_rng(start[0], start[1]) if start && !carry
          report_patch_error(stage == :fx ? fx_error(name, source, link[0], e, what, hint) : patch_error(name, patch, source, e, what))
        end

        # What #check_build needs to make the build that a carrying rebuild
        # of playing track +name+ will play (`track :lead, ...` typed again
        # over it, given clip +source+): [the clip the rebuild builds for,
        # the seeds it draws]; nil where it has to build for itself, and
        # #check_patch checks: the line gives other notes than the ones that
        # play (the patch is checked with those), or the track's first build
        # isn't known.  With +line+, the line gave +source+, and the rebuild
        # builds for it.  Without +notes+ (`fx`, which gives none) another clip
        # that a swap put in since doesn't matter: the rebuild builds for the
        # playing build's either way (#start_track).
        def carry_check(name, source, line: false, notes: true)
          seeds = @mutex.synchronize { @build_rngs[name] } or return nil
          return [source, seeds] if line
          clip = @session.built_clip(name) or return nil
          return nil unless notes ? PatchCheck.same_notes?(clip, source) : clip.is_a?(Sequence::Kit) == source.is_a?(Sequence::Kit)

          [clip, seeds]
        end

        # True if clips +a+ and +b+ are the same one or have the same notes, a
        # kit's in every row (a line typed again makes its clip again).
        def self.same_notes?(a, b)
          return true if a.equal?(b)
          return false unless a.instance_of?(b.class)
          return a.rows.keys == b.rows.keys && a.rows.all? { |k, c| same_notes?(c, b.rows[k]) } if a.is_a?(Sequence::Kit)

          a.is_a?(Sequence::Clip) && a.length == b.length && a.key == b.key && a.events == b.events
        end

        # True while a turn of a knob that track +name+'s patch reads as it
        # builds waits: a build made before it lands may have read another
        # value than the rebuild should (#landing_builds).
        def build_turn_waits?(name)
          build_knobs_of(name).any? { |n| (k = @session.knob_named(n)) && @session.waiting_turn(k) }
        end

        # The values of the knobs that track +name+'s patch reads as it
        # builds: a turn that lands while a check builds may have been read
        # before it landed, so that build is refused (typed-lines-1's review:
        # the sound kept the old value under a knob showing the new one).
        def build_values(name)
          build_knobs_of(name).to_h { |n| [n, @session.knob_named(n)&.value] }
        end

        # True if the knobs of +values+ (#build_values) still have them,
        # whether or not the track reads them now (the effects it had before an
        # `fx` line did: counted by what it reads, every such line built twice).
        def still_at?(values) = values.all? { |n, v| @session.knob_named(n)&.value == v }

        # The build #check_build kept on this thread: a scheduled block's
        # `fx` leaves the one a console line waits to take.
        def checked_build
          @checked_builds[Thread.current]
        end

        def checked_build=(build)
          build ? @checked_builds[Thread.current] = build : @checked_builds.delete(Thread.current)
        end

        # A build made by #check_build: the +patch+ and +source+ it was
        # built from, through the effect insert +fx+ (the +graph+ is its
        # output), the root generator's state it +start+ed from ([rng,
        # seed]), and the generator's state +after+ it (nil for a carrying
        # rebuild's, which drew nothing from it), and the values its build
        # +knobs+ had when it began (#build_values).
        CheckedBuild = Data.define(:patch, :source, :fx, :start, :graph, :after, :after_seed, :knobs)

        # The build #check_build kept, if it was of track +tr+'s patch for
        # +clip+ through its effect insert and the root generator is where
        # it left it (nothing drew since), else nil; either way it is
        # taken.  With +seeds+, a carrying rebuild's: the build made from them,
        # unless a build knob's turn waits, also of one that only this build
        # reads (another one stays, for #drop_checked_build to put the
        # generator back).
        def take_checked_build(tr, clip, seeds = nil)
          cb = checked_build
          return nil if seeds && (!cb&.start.equal?(seeds) || build_turn_waits?(tr.name))
          self.checked_build = nil
          return nil unless cb && cb.patch.equal?(tr.patch) && cb.source.equal?(clip) && (cb.fx || []) == (tr.fx || [])
          return (cb if still_at?(cb.knobs)) if seeds
          return nil if cb.after.nil?
          return nil unless Internal.root_rng == cb.after && Internal.root_seed == cb.after_seed
          cb
        end

        # Drops a build #check_build kept that nothing took, putting the
        # root generator back to where the check started if nothing drew
        # since (as #check_patch keeps the random state).
        def drop_checked_build
          cb = checked_build or return
          self.checked_build = nil
          return if cb.after.nil?
          Internal.restore_rng(cb.start[0], cb.start[1]) if Internal.root_rng == cb.after && Internal.root_seed == cb.after_seed
        end

        # A check of library instrument +patch+ for track +name+, which doesn't
        # play, given clip +source+: built as the `bg` that follows would build
        # it, for that one to take (#take_kept_build).  A new sound was built
        # twice, by `track :x, clip, L.inst.y` and again by `bg :x`: half of what
        # the two lines made (line-garbage-1).  The random state is kept, as
        # #check_patch does.  Returns what #check_patch does, and the
        # CheckedBuild (nil for none).
        def check_ahead(name, patch, source, fx: nil, hint: nil)
          ok = check_build(name, patch, source, fx: fx, hint: hint)
          cb = checked_build
          self.checked_build = nil
          return [ok, nil] unless ok && cb

          Internal.restore_rng(cb.start[0].dup, cb.start[1])
          @checked_graph = cb.graph # (as #build_checked)
          [ok, build_turn_waits?(name) ? nil : cb]
        end

        # Keeps build +cb+ (#check_ahead) for track +name+'s play.
        def keep_build(name, cb)
          now = kept_stamp(name)
          stale = @mutex.synchronize {
            old = @kept_builds
            @kept_builds = old.select { |n, (_, stamp)| n != name && stamp[0] == now[0] }.merge(name => [cb, now])
            old.keys - @kept_builds.keys
          }
          stale.each { |n| @session.prune_cable_voices(n) }
        end

        # The nodes of the builds kept for a play to come (#keep_build).
        def kept_nodes
          graphs = @mutex.synchronize { @kept_builds.each_value.map { |cb, _| cb.graph } }
          graphs.flat_map { |g| GraphNode.graphs(g.respond_to?(:outputs) ? g.outputs : [g]) }
        end

        # The build kept for track +tr+ playing +clip+ (#keep_build), taken,
        # with the root generator where that build left it; nil if a build now
        # would be another: something was changed or drew a seed since.
        def take_kept_build(tr, clip)
          cb, stamp = @mutex.synchronize { @kept_builds.delete(tr.name) }
          return nil unless cb && cb.patch.equal?(tr.patch) && cb.source.equal?(clip) && (cb.fx || []) == (tr.fx || [])
          return nil unless Internal.root_rng == cb.start[0] && Internal.root_seed == cb.start[1]
          return nil if stamp != kept_stamp(tr.name) || build_turn_waits?(tr.name)

          Internal.restore_rng(cb.after.dup, cb.after_seed)
          cb
        end

        # True if the build of library instrument +entry+ through effect chain
        # +fx+ can be kept for a later line: it reads only what #kept_stamp
        # has.  A block of the user's (an effect's, an instrument file's of
        # their own) may read anything, a variable changed between the lines.
        def keepable?(entry, fx)
          [entry, *fx].all? { |e| e.is_a?(Library::Entry) && e.shelf.shipped? }
        end

        # What a build of track +name+ depends on beside its patch, clip, and
        # seeds: every change issued to the Session, what those issued before
        # change as they land (tempo, meter, key), what isn't a change, and the
        # instrument's file.
        def kept_stamp(name)
          t = @session.tuning
          tr = @session.transport
          knobs = build_knobs_of(name).to_h { |n| [n, @session.knob_named(n)&.build_value] }
          file = InstrumentPatch.entry_of(tracks[name]&.patch)&.location
          file = File.file?(file) ? File.stat(file).then { |st| [st.mtime, st.size] } : nil if file
          [@session.journal.last_seq, knobs, keys_of(name), tr.bpm, tr.bar_length, tr.key, @session.sample_rate, @session.buffer_size,
           @session.ring || GraphNode::Mixer.ring_mode, t.note, t.frequency, Library.generation, file]
        end
        private :kept_stamp

        # The build of #check_patch (separate, so only the patch's own
        # errors, and its effect insert's, are rescued).
        def build_checked(name, patch, source, probe, what, fx = nil, hint = nil)
          stage = :patch
          link = []
          graph = MB::Sound.keeping_random_state do
            Session.with_context(session: @session) do
              GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) {
                g = with_keys(name, source) { patch.call(source) }
                stage = :fx
                apply_checked(fx, g, link, name)
              }
            end
          end
          stage = :built # (its report raises in scripts: not the build's error)
          @checked_graph = graph # (Arrangement#unread_track_knobs; #track drops it)
          (wide = wide_error(name, graph, fx, what)) ? report_patch_error(wide) : true
        rescue ScriptError, StandardError => e
          raise if stage == :built
          return report_patch_error(fx_error(name, source, link[0], e, what, hint)) if stage == :fx
          return true if probe && source_mismatch?(e, source)
          report_patch_error(patch_error(name, patch, source, e, what))
        end

        # +graph+ through effect chain +fx+ (Fx.apply), one link at a time,
        # each noted in +link+ (an Array) while it builds, so an error can
        # name the link that raised; built as track +name+'s insert, as
        # Track#build builds it (Fx.for_track: library effects' params are
        # its knobs) and marks it (Fx.apply_marked), for a check that plays.
        def apply_checked(fx, graph, link, name)
          Fx.mark_link(graph, 0) unless fx.nil? || fx.empty?
          Fx.for_track(name, @session, fx) {
            (fx || []).each_with_index.reduce(graph) { |g, (f, i)|
              link[0] = f
              Fx.mark_link(Fx.call_link(f, g, i).tap { |out| check_fx_result(out) }, i + 1)
            }
          }
        end

        # Raises for an insert link's result that isn't a signal: an Array
        # (take-channel-counts-1: the maintainer's `it.stereo.map(&:stereo)
        # + it.freq_shift(...)` returned an Array of 10 nodes and bundles,
        # since Channels#map gives an Array and Array#+ joins lists; the
        # track played it as 12 channels into the stereo mix, which hears
        # only the first two, so the shifted parts were silent and the
        # sides identical).
        def check_fx_result(out)
          return if out.is_a?(GraphNode) || out.is_a?(GraphNode::Channels)
          if out.is_a?(Array)
            raise NotASignal, "returned an Array of #{out.length}, not a signal (Channels#map gives an Array, and Array#+ joins lists); " \
                                 "return a node or a bundle (channels(a, b) makes one)"
          end
          raise NotASignal, "returned #{out.class.name.rpartition('::').last}, not a signal (a node or a bundle)"
        end

        # An insert link returned something that isn't a signal (see
        # #check_fx_result).
        class NotASignal < ArgumentError; end

        # A PatchError if +graph+ (what track +name+'s patch built, through
        # its effect insert +fx+) is too wide for the mix (Session#wide_graph?)
        # (Session#wide_graph_message), else nil: checked where the patch
        # is stored, so `track` and `fx` change nothing (fx-recipes-1).
        def wide_error(name, graph, fx, what)
          count = graph.respond_to?(:outputs) ? graph.outputs.length : 1
          return nil unless @session.wide_graph?(count)

          built = fx && !fx.empty? ? "its patch through its effect insert (#{Fx.label(fx)})" : 'its patch'
          PatchError.new("#{@session.wide_graph_message(what, count, graph: "#{built} builds")}; nothing was changed", track: name)
        end

        # A PatchError for +error+ raised by a track's effect insert on the
        # patch built from +source+ (+link+, the link that raised):
        # "fx :pad: its effect insert (a block) raised ... (at (pry):3, on
        # the patch built from chords); nothing was changed", and +hint+.
        def fx_error(name, source, link, error, what, hint)
          where = link.respond_to?(:source_location) ? patch_line(link, error) : nil
          from = source.equal?(PatchCheck.probe) ? 'a test clip' : (source.is_a?(Session::MidiInput::LiveClip) ? 'live MIDI' : name_of(source))
          PatchError.new(
            "#{what}: its effect insert (#{link ? Fx.label([link]) : 'its effects'}) #{error.is_a?(NotASignal) ? error.message : "raised #{error.class}: #{error.message.lines.first.to_s.chomp}"} " \
            "(#{where ? "at #{where}, " : ''}on the patch built from #{from}); nothing was changed#{"; #{hint}" if hint}",
            track: name, original: error
          ).tap { |pe| pe.set_backtrace(error.backtrace || []) }
        end

        # True if +error+ (or an error that caused it) says the patch needs
        # another kind of source than +source+: a NoMethodError on the
        # source itself, or a SourceMismatch (a drum kit with no voice for
        # the test clip's note).
        def source_mismatch?(error, source)
          e = error
          8.times do
            return false if e.nil?
            return true if e.is_a?(SourceMismatch) || (e.is_a?(NoMethodError) && e.receiver.equal?(source))
            e = e.cause
          end
          false
        end

        # A PatchError for +error+ raised by +patch+.
        def patch_error(name, patch, source, error, what)
          where = patch_line(patch, error)
          from = source.equal?(PatchCheck.probe) ? 'a test clip' : (source.is_a?(Session::MidiInput::LiveClip) ? 'live MIDI' : name_of(source))
          # (`track(:bass) { preset :dnb_reese, midi: clip }`: say how to
          # name the clip, or reach the signal; omnibus15)
          call = what.start_with?('track ') ? "track(#{what.delete_prefix('track ')})" : what
          hint = BlockHints.hint(error, call: call, param: 'clip')
          near = patch_suggestion(error)
          PatchError.new(
            "#{what}: the patch raised #{error.class}: #{error.message.lines.first.to_s.chomp}#{" (did you mean #{near}?)" if near} " \
            "(#{where ? "at #{where}, " : ''}built from #{from}); nothing was changed#{hint ? "; #{hint}" : ''}",
            track: name, original: error
          ).tap { |pe| pe.set_backtrace(error.backtrace || []) }
        end

        # A spelling +error+ suggests, or nil (sd-ux-fixes-1, the review's
        # #18: `sawz` and `resonanse:` got no did-you-mean inside the
        # PatchError, which keeps only the first line of the message): a
        # NameError's corrections (`.saw` for a method, the name for a
        # variable), or for an unknown keyword the method's keywords nearest
        # it (`resonance:`), the method found by the error's first frame.
        def patch_suggestion(error)
          if error.is_a?(NameError) && error.respond_to?(:corrections)
            c = error.corrections.first(3)
            return nil if c.empty?
            return c.map { |x| ".#{x}" }.join(' or ') if error.is_a?(NoMethodError)
            return c.join(' or ')
          end
          return nil unless error.is_a?(ArgumentError) && (m = error.message.match(/unknown keywords?: (.+)/))
          bad = m[1].scan(/:?(\w+)/).flatten
          keys = keywords_of(error.backtrace_locations&.first&.label) or return nil
          found = bad.filter_map { |b| DidYouMean::SpellChecker.new(dictionary: keys.map(&:to_s)).correct(b).first&.then { |k| "#{k}:" } }
          found.empty? ? nil : found.uniq.join(' and ')
        rescue StandardError
          nil
        end

        # The keyword names of the method a backtrace label names
        # ("MB::Sound::GraphNode::FilterMethods#lp4"), or nil.
        def keywords_of(label)
          m = label.to_s.match(/\A([A-Z][\w:]*)([#.])(\w+[?!=]?)\z/) or return nil
          owner = Object.const_get(m[1])
          meth = m[2] == '#' ? owner.instance_method(m[3]) : owner.method(m[3])
          keys = meth.parameters.filter_map { |type, name| name if %i[key keyreq].include?(type) }
          keys.empty? ? nil : keys
        rescue NameError
          nil
        end

        # The first line of +error+'s backtrace in the file the patch was
        # written in ("(pry):3", "bin/songs/x.rb:40"), else where the patch
        # starts.
        def patch_line(patch, error)
          file, line = patch.source_location
          return nil unless file
          hit = (error.backtrace_locations || []).find { |l| l.path == file || l.absolute_path == file }
          short = Internal.relative_to_pwd(file)
          "#{short}:#{hit ? hit.lineno : line}"
        rescue StandardError
          nil
        end

        # Prints +message+ as a warning in scripts and specs; in live mode
        # at the prompt and in the UI's messages (see #report_patch_error).
        def notice_patch_problem(message)
          return warn(message) unless MB::Sound.live?
          to_prompt(message)
        end

        # Raises +error+ in scripts and specs.  In live mode, prints it at
        # the prompt (so it shows in the console, or the tiled screen's
        # REPL pane) and records it in the UI's messages, and returns nil.
        def report_patch_error(error)
          @last_patch_error = error
          raise error unless MB::Sound.live?

          to_prompt("#{error.class.name.split('::').last}: #{error.message}")
        end

        private

        # Prints +text+ in red on the console (the tiled screen's REPL pane
        # when it is up) and adds it to the UI's messages.  Returns nil.
        def to_prompt(text)
          $stdout.puts "\e[31m#{text}\e[0m"
          $stdout.flush
          MB::Sound::UI.messages.add(text, severity: :error, printed: true) if defined?(MB::Sound::UI) && MB::Sound::UI.respond_to?(:screen) && MB::Sound::UI.screen
          nil
        end
      end
    end
  end
end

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
          @probe ||= MB::Sound.seq(MB::Sound::C2).n4.loop.named(:patch_check)
        end

        # Builds +patch+ for track +name+ from +source+ (a clip, kit, or
        # live clip; PROBE if nil) and throws the graph away.  Returns true
        # if it built (or can't be checked without the right kind of
        # source), else reports the error (see #report_patch_error) and
        # returns nil: raised in scripts and specs, printed at the prompt
        # in live mode.  +what+ says what stored the patch, for the message
        # (e.g. "track :y", "scene :drop").
        def check_patch(name, patch, source = nil, what: "track #{name.inspect}")
          return true if patch.nil?
          probe = source.nil?
          source ||= PatchCheck.probe
          build_checked(name, patch, source, probe, what)
        end

        # Track +name+'s sound as a graph to look at while it is not
        # playing: what the inspector and a control surface's DESIGN show
        # for it (the params, sections, and knobs of what it will play).
        # A patch track's patch is built from its clip (else PROBE) as a
        # check builds it, with the random state kept, once per patch and
        # clip, and never played; a graph track gives its graph.  Nil for
        # no such track, or a patch that doesn't build from what it has.
        def idle_graph(name)
          tr = @mutex.synchronize { @tracks[name] } or return nil
          return tr.graph unless tr.patch

          clip = tr.clip
          @idle_lock.synchronize do
            hit = @idle_graphs[name]
            return hit[2] if hit && hit[0].equal?(tr.patch) && hit[1].equal?(clip)

            graph = idle_build(tr.patch, clip)
            names = @mutex.synchronize { @tracks.keys }
            @idle_graphs.select! { |n, _| names.include?(n) }
            @idle_graphs[name] = [tr.patch, clip, graph] if graph
            graph
          end
        end

        # (see #idle_graph) +patch+ built from +clip+, else PROBE; nil when
        # neither builds.
        def idle_build(patch, clip)
          [clip, PatchCheck.probe].compact.uniq.each do |source|
            g = begin
              MB::Sound.keeping_random_state do
                Session.with_context(session: @session) do
                  GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) { patch.call(source) }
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
        # A build #build_patch doesn't take puts the generator back
        # (#drop_checked_build: as #check_patch keeps it).  Returns as
        # #check_patch does.
        def check_build(name, patch, source, what: "track #{name.inspect}")
          start = [Internal.root_rng.dup, Internal.root_seed]
          graph = GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) { patch.call(source) }
          @checked_build = CheckedBuild.new(patch: patch, source: source, start: start, graph: graph, after: Internal.root_rng.dup, after_seed: Internal.root_seed)
          true
        rescue ScriptError, StandardError => e
          Internal.restore_rng(start[0], start[1]) if start
          report_patch_error(patch_error(name, patch, source, e, what))
        end

        # A build made by #check_build: the +patch+ and +source+ it was
        # built from, the root generator's state it +start+ed from ([rng,
        # seed]), the +graph+, and the generator's state +after+ it.
        CheckedBuild = Data.define(:patch, :source, :start, :graph, :after, :after_seed)

        # The build #check_build kept, if it was of track +tr+'s patch for
        # +clip+ and the root generator is where it left it (nothing drew
        # since), else nil; either way it is taken.
        def take_checked_build(tr, clip)
          cb = @checked_build
          @checked_build = nil
          return nil unless cb && cb.patch.equal?(tr.patch) && cb.source.equal?(clip)
          return nil unless Internal.root_rng == cb.after && Internal.root_seed == cb.after_seed
          cb
        end

        # Drops a build #check_build kept that nothing took, putting the
        # root generator back to where the check started if nothing drew
        # since (as #check_patch keeps the random state).
        def drop_checked_build
          cb = @checked_build or return
          @checked_build = nil
          Internal.restore_rng(cb.start[0], cb.start[1]) if Internal.root_rng == cb.after && Internal.root_seed == cb.after_seed
        end

        # The build of #check_patch (separate, so only the patch's own
        # errors are rescued).
        def build_checked(name, patch, source, probe, what)
          MB::Sound.keeping_random_state do
            Session.with_context(session: @session) do
              GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) { patch.call(source) }
            end
          end
          true
        rescue ScriptError, StandardError => e
          return true if probe && source_mismatch?(e, source)
          report_patch_error(patch_error(name, patch, source, e, what))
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
          MB::Sound::UI.messages.add(text, severity: :error) if defined?(MB::Sound::UI) && MB::Sound::UI.respond_to?(:screen) && MB::Sound::UI.screen
          nil
        end
      end
    end
  end
end

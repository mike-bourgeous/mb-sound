require 'fileutils'
require 'json'
require 'open3'
require 'tempfile'

module MB
  module Sound
    # Library plumbing that used to be console commands (MB::Sound extended
    # itself with the modules that defined them, so they filled the
    # console's tab completion and help; maintainer decision 2026-10-13,
    # research-api-surface P8).  Not extended into MB::Sound: call them as
    # MB::Sound::Internal.name(...).  Pry completes a bare word from private
    # methods too, so making them private wouldn't have hidden them.
    #
    # Also holds the state behind RandomMethods (the root random generator)
    # and PlotMethods#plotter (the shared plotters).
    module Internal
      module_function

      # Added to an error raised inside .quiet_stderr: the text C libraries
      # printed to stderr meanwhile.
      module CapturedStderr
        attr_accessor :captured_stderr

        # The captured lines, stripped, without repeats, joined with "; ".
        def stderr_summary
          captured_stderr.to_s.lines.map(&:strip).reject(&:empty?).uniq.join('; ')
        end
      end

      # +x+ as plain data that shares nothing mutable with it: frozen and
      # Ractor-shareable, for snapshots that other threads read (graph
      # drawings, node previews, the inspector's params).
      #
      # Ractor.make_shareable freezes everything its argument reaches,
      # hidden references included, even when it then raises.  A String of
      # a graph document carries its FileGuard context, which leads through
      # the document's graph to the session's transport, so a failed
      # drawing froze the tempo (draw-freeze-1; String#dup keeps the
      # reference, String.new doesn't).  Never call it on a value that came
      # from a node or a caller: copy the value with this.
      #
      # Copies Strings, Arrays, Hashes, Ranges, Data, and unit values (a
      # Length without its origin, a Pitch as its frequency now); what is
      # shareable already is returned as it is.  Raises TypeError for
      # anything else (a node, a Proc), with nothing frozen.
      def plain_copy(x)
        return x if Ractor.shareable?(x)

        case x
        when String then String.new(x).freeze
        when Array then x.map { |v| plain_copy(v) }.freeze
        when Hash then x.to_h { |k, v| [plain_copy(k), plain_copy(v)] }.freeze
        when Range then Range.new(plain_copy(x.begin), plain_copy(x.end), x.exclude_end?)
        when Data then x.with(**x.to_h.transform_values { |v| plain_copy(v) })
        else
          fresh = plain_unit(x) or raise TypeError, "#{x.class} is not plain data: a snapshot can't hold it"
          Ractor.make_shareable(fresh) # (made here, of numbers only)
        end
      end

      # (.plain_copy) A new unit value equal to +x+, made from its number,
      # or nil if it is none or wraps a node.
      def plain_unit(x)
        case x
        when Sequence::Duration then Sequence::Duration.new(x.whole_notes, label: plain_copy(x.instance_variable_get(:@label)))
        when Length::Seconds, Length::Samples then x.fixed? ? x.class.new(x.value) : nil
        when Pitch
          # (a Note's follows the tuning, a tempo's Hz the tempo: now's)
          hz = begin
            x.frequency
          rescue ArgumentError
            nil # (a signal)
          end
          hz.is_a?(Numeric) && !hz.is_a?(GraphNode) ? Pitch.new(hz, sample_rate: x.sample_rate) : nil
        when Phase, Interval, Tempo
          return nil if x.is_a?(Phase) && x.node?

          # (its own copy keeps how it was written: 150.cents, 90.degrees)
          copy = x.dup
          return copy if copy.instance_variables.all? { |i| Ractor.shareable?(copy.instance_variable_get(i)) }

          Param.retype(x, Param.magnitude(x))
        end
      end

      # Included in builders whose blocks run with instance_exec (the
      # builder is self), so console commands (public methods of
      # MB::Sound: tween, seq, adsr, knob, ...) still work in them, as they
      # do outside: `kit(beat) { tr909 :kick, kick: { tune: tween([0.0,
      # 3.0], 1.bar) } }` raised "undefined method 'tween' for ...
      # Drums::Builder" (genre-dnb-kicks-9).  Methods of the builder win.
      # A builder overrides #command_missing(name) to raise its own error
      # for names that are neither (the default is Ruby's NoMethodError).
      module ForwardCommands
        def method_missing(name, *args, **kwargs, &block)
          return MB::Sound.public_send(name, *args, **kwargs, &block) if MB::Sound.respond_to?(name)
          command_missing(name)
          super
        end

        def respond_to_missing?(name, include_private = false)
          MB::Sound.respond_to?(name) || super
        end

        # Keeps console command +name+ the library's in the library's own
        # blocks once a song has a top-level def of that name: the def is a
        # private method of every object, so Ruby finds it before
        # #method_missing can forward (`def grid(...)` in a song broke `genre
        # :techno`).  A block of the song's own gets the song's.  (DSL
        # .take_own_word)
        def self.keep(name)
          return if private_method_defined?(name, false)
          define_method(name) do |*args, **kwargs, &block|
            at = caller_locations(1, 1).first
            next super(*args, **kwargs, &block) unless MB::Sound::DSL.library_file?((at.absolute_path || at.path).to_s)
            MB::Sound.public_send(name, *args, **kwargs, &block)
          end
          private name
        end

        # Undoes .keep (the song's def is gone).
        def self.release(name)
          send(:remove_method, name) if private_method_defined?(name, false)
        end

        private

        # Called for a name that is neither the builder's nor a console
        # command; raise an error that says what the block takes, or
        # return to get Ruby's NoMethodError.
        def command_missing(_name)
          nil
        end
      end

      # Sets the thread-local (fiber-local, like Thread#[]) +key+ to
      # +value+ while the block runs, then puts the old value back: the
      # save/set/restore of a thread-local setting in one place
      # (session-core-1).  Commands' provenance (who issued them, when, in
      # which undo group or take line) is Session.context instead.
      # Returns the block's value.
      def with_local(key, value)
        old = Thread.current[key]
        Thread.current[key] = value
        yield
      ensure
        Thread.current[key] = old
      end

      # The Prism::DefNode of the method defined at +line+ of +file+, its
      # parameters complete but its body empty, or nil: only the lines of its
      # signature are parsed (a whole library file is 20,000 objects).
      def signature_at(file, line)
        source = File.read(file)
        from = 0
        (line - 1).times { from = (source.byteindex("\n", from) || (return nil)) + 1 }
        to = from
        SIGNATURE_LINES.times do
          return nil if to >= source.bytesize

          to = (source.byteindex("\n", to) || source.bytesize - 1) + 1
          text = source.byteslice(from, to - from)
          next if text.count('(') > text.count(')') # (its parameters go on)

          ["#{text}\nend", text].each do |code|
            parsed = Prism.parse(code)
            next unless parsed.success?

            node = parsed.value.statements.body.first
            node = node.arguments&.arguments&.first if node.is_a?(Prism::CallNode) # (`private def ...`)
            return node if node.is_a?(Prism::DefNode)
          end
        end
        nil
      end

      # The most lines .signature_at takes a signature to have.
      SIGNATURE_LINES = 40

      # Runs the block with everything made in it given the .creation_trace of
      # here: for a step that makes hundreds of branches of its own (a
      # container adopting a sound), each at a place in it that says less than
      # who asked for the step.  Reading the stack for each was a tenth of what
      # a typed line made (line-garbage-1).
      def one_trace(&block)
        return yield if Thread.current[:mb_sound_one_trace]
        with_local(:mb_sound_one_trace, creation_trace, &block)
      end

      # Runs the block (work a command does before queueing its change:
      # a drum kit's playback tables, a generator clip's first cycles)
      # with the calling thread handing the GVL to +session+'s render
      # thread whenever that waits for it (UI::Yielding, as the warm-up
      # and painter threads do), unless it yields already.  Elsewhere
      # (renders, specs, no fast_ui, the render thread itself) it just
      # runs the block.  Returns the block's value.
      def yielding_to_render(session = Session.existing)
        render = session&.render_thread
        y = render&.alive? && render != Thread.current && defined?(MB::Sound::UI::Yielding) && MB::Sound::UI::Yielding.available? &&
            !FastUI::GVLYield.yielders.include?(Thread.current)
        y &&= MB::Sound::UI::Yielding.join(Thread.current, render: render)
        yield
      ensure
        MB::Sound::UI::Yielding.leave(Thread.current) if y
      end

      # Runs the block with $stdout going nowhere (e.g. a render's second
      # pass, whose blocks print what the first pass printed).  Returns the
      # block's value.
      def without_stdout
        saved = $stdout
        File.open(File::NULL, 'w') do |null|
          $stdout = null
          yield
        ensure
          $stdout = saved
        end
      end

      # Runs the block with the process's stderr (file descriptor 2)
      # captured, since C libraries (ALSA, RtMidi, miniaudio) print their
      # errors there: an error of one of +error_classes+ (default
      # StandardError) raised by the block is raised again extended with
      # CapturedStderr (#captured_stderr holds the text), so the caller can
      # print one line instead of a wall of ALSA messages (no sound card:
      # 35 lines per attempt, ux-review-1); on success the text is printed
      # after all.  Other threads' output to stderr in the meantime is held
      # until the block returns.
      def quiet_stderr(*error_classes)
        error_classes = [StandardError] if error_classes.empty?
        $stderr.flush
        STDERR.flush
        saved = STDERR.dup
        Tempfile.create('mb_sound_stderr') do |f|
          error = nil
          begin
            STDERR.reopen(f)
            result = yield
          rescue *error_classes => e
            error = e
          ensure
            STDERR.flush
            STDERR.reopen(saved)
            saved.close
          end

          f.rewind
          text = f.read
          if error
            error.extend(CapturedStderr)
            error.captured_stderr = text
            raise error
          end

          STDERR.write(text) unless text.empty?
          result
        end
      end

      # Where +error+ came from in the user's code ("(pry):3",
      # "songs/x.rb:12"): its first backtrace frame outside mb-sound's lib/
      # and installed gems, or nil (a failing patch's line, for messages
      # that name it: the UI's capture and swap, Arrangement#capture).
      def error_origin(error)
        location_outside(error.backtrace_locations || [])
      end

      # The first of +locations+ (Thread::Backtrace::Location) outside
      # mb-sound's lib/ and installed gems, as "path:line", or nil.
      def location_outside(locations)
        lib = File.expand_path('..', __dir__)
        loc = locations.find do |l|
          path = l.absolute_path || l.path.to_s
          !path.start_with?(lib) && !path.include?('/gems/') && !path.start_with?('<internal')
        end
        return nil unless loc
        "#{relative_to_pwd((loc.absolute_path || loc.path).to_s)}:#{loc.lineno}"
      end

      # +path+ relative to the working directory when it is inside it, else
      # +path+ as given: how messages show files.  Dir.pwd is the physical
      # path (symbolic links resolved), while a path given or built from
      # another (a temporary folder, a project reached through a link) may
      # go through a link: macOS's temporary folder /var/folders/... is
      # /private/var/folders/..., so a script there printed its whole path
      # instead of its name (native-spec-fixes-1).  Such a path is compared
      # resolved too (its folder, when the file doesn't exist yet).  The
      # one place that shortens paths by the working directory
      # (spec/lib/mb/sound/internal_paths_spec.rb).
      def relative_to_pwd(path)
        path = path.to_s
        pwd = "#{Dir.pwd}/"
        return path.delete_prefix(pwd) if path.start_with?(pwd)
        return path unless path.start_with?('/')

        real = begin
          File.realpath(path)
        rescue SystemCallError
          File.join(File.realpath(File.dirname(path)), File.basename(path)) rescue nil
        end
        real&.start_with?(pwd) ? real.delete_prefix(pwd) : path
      rescue SystemCallError
        path
      end

      # True if +location+ (a Thread::Backtrace::Location: the caller of a
      # console command) is the user's own code, a console line
      # ("(pry):3"), a script, or a spec, rather than mb-sound's library
      # or a gem: the console's warm-ups, demo and document loads, design's
      # temporary tracks, the capture's track.  Notices about what a typed
      # command did print only then (followups-1: the console's warm-up
      # printed three "isn't playing" lines at every start).
      def user_call?(location)
        !location.nil? && !location_outside([location]).nil?
      end

      # mb-sound's lib/mb/sound directory, for .creation_trace.
      SOUND_LIB = File.expand_path('.', __dir__).freeze

      # Library files .creation_trace always leaves out: plumbing every node
      # passes through (constructors' ivar presets, recipe recorders,
      # get_sampler), which says nothing about where a node came from.
      TRACE_PLUMBING = %w[graph_node.rb graph_node/ivar_preset.rb graph_node/recipe.rb graph_node/recipe/surface.rb]
        .map { |f| File.join(SOUND_LIB, f).freeze }.freeze

      # Where a node or Tee branch is being made, for its error messages
      # (Tee::Branch, ProcNode; omnibus13): one frozen String of
      # "path:line" lines from the nearest +depth+ frames above the caller,
      # the first +library+ in lib/mb/sound (which node and DSL method;
      # plumbing and +skip+ files left out), then, past an "..." line for
      # library frames left out, the first +outside+ frames outside it (the
      # user's script or console line).  It keeps one object, shared by
      # every call with the same frames (an interned String), where an
      # Array of Locations kept 25 for the graph's life (~50k old objects
      # per tunnel_vision run), and allocates about as much while it runs
      # (the same caller_locations, the String, cached line numbers).
      #
      # Inside .one_trace, that one.
      def creation_trace(skip: nil, library: 4, outside: 5, depth: 24)
        shared = Thread.current[:mb_sound_one_trace]
        return shared if shared

        s = String.new(capacity: 512)
        lib = 0
        out = 0
        elided = false
        caller_locations(2, depth)&.each do |l|
          path = l.path
          if path.start_with?(SOUND_LIB)
            next if TRACE_PLUMBING.include?(path) || skip&.include?(path)
            if lib >= library
              elided = true
              next
            end
            lib += 1
          else
            if elided
              s << TRACE_ELIDED
              elided = false
            end
            out += 1
          end
          s << path << TRACE_COLON << line_string(l.lineno) << TRACE_NEWLINE
          break if out >= outside
        end
        s.chomp!
        -s # (deduplicated: rebuilds of a patch share one String)
      end

      # Frozen decimal strings of line numbers, for .creation_trace (no
      # String per frame).
      LINE_STRINGS = Array.new(4096) { |i| i.to_s.freeze }.freeze
      TRACE_ELIDED = "...\n".freeze
      TRACE_COLON = ':'.freeze
      TRACE_NEWLINE = "\n".freeze

      def line_string(n)
        LINE_STRINGS[n] || n.to_s
      end

      # Creates +path+ for writing without ever replacing a file: if it is
      # taken, the first free of name-2.ext, name-3.ext, ... (created
      # with O_EXCL, so two writers never share a name).  Creates the
      # folder.  With a block, yields the open File and closes it after;
      # returns the path written.  Without one, returns [file, path] (the
      # caller closes the file).  The one rule for files that capture
      # what a device sent (SysEx dumps, MIDI event logs).
      def create_free(path, binary: false)
        path = path.to_s
        FileUtils.mkdir_p(File.dirname(path))
        base = path.sub(/(\.[^.\/]*)?\z/, '')
        ext = path[/\.[^.\/]*\z/] || ''
        flags = File::WRONLY | File::CREAT | File::EXCL
        flags |= File::BINARY if binary
        (1..10_000).each do |n|
          candidate = n == 1 ? path : "#{base}-#{n}#{ext}"
          begin
            f = File.open(candidate, flags)
          rescue Errno::EEXIST
            next
          end
          return [f, candidate] unless block_given?

          begin
            yield f
          ensure
            f.close
          end
          return candidate
        end
        raise IOError, "No free file name like #{path}"
      end

      # Warns +message+ once per line of user code calling into mb-sound
      # (the first caller outside lib/), as "path:line: warning: message"
      # (ux-fix-1: `at(-20)` and `delay(96)`, valid but usually typos; also
      # deprecated keywords).  +key+ separates kinds of warning.  Returns
      # true if it warned.
      def warn_once_per_site(key, message)
        site = location_outside(caller_locations(1) || []) || '(unknown)'
        first = WARNED_LOCK.synchronize {
          @warned_sites ||= {}
          @warned_sites.key?([key, site]) ? false : (@warned_sites[[key, site]] = true)
        }
        warn "#{site}: warning: #{message}" if first
        first
      end

      WARNED_LOCK = Mutex.new

      # True the first time +cause+ is given for +kind+ and whenever it
      # differs from the last one given for +kind+, else false: a notice
      # said once per cause, though the code path saying it runs several
      # times for one command (desktop-notes-5: one Enter on a MIDI source
      # printed the live MIDI latency note four times).
      def first_for_cause?(kind, cause)
        WARNED_LOCK.synchronize {
          @causes ||= {}
          @causes[kind] == cause ? false : (@causes[kind] = cause; true)
        }
      end

      # Returns true if the given Array looks like a (possibly nested)
      # numeric array, false if it's not an array or contains non-numeric
      # data.  Only checks the first element of an array.
      def is_numeric_array?(array)
        return false unless array.is_a?(Array)

        case array[0]
        when Array
          is_numeric_array?(array[0])

        when Numeric
          true

        else
          false
        end
      end

      # Converts a single Tone, Pitch, or Numeric Array to NArray (a String
      # is read as a sound file).  If given an Array of these, returns an
      # Array of NArray.
      def convert_sound_to_narray(sound, depth = 0)
        case sound
        when Tone, Pitch
          # One second, so FFT bins are 1 Hz apart
          sound.sample(sound.sample_rate.round)

        when String
          # If the filename is within an array, only return the first channel
          MB::Sound.read(sound).yield_self { |v| depth > 0 ? v[0] : v }

        when Array
          if is_numeric_array?(sound)
            Numo::NArray.cast(sound)
          else
            sound.map { |el| convert_sound_to_narray(el, depth + 1) }
          end

        when GraphNode
          # TODO: this could be improved for plotting or saving signal chains/graphs
          sound.sample(960)

        else
          sound
        end
      end

      # Like #any_sound_to_array, but ensures everything is in a Hash.  If
      # given an Array, returns a Hash mapping array indices to the
      # converted sounds.
      def any_sound_to_hash(sounds)
        if sounds.is_a?(Array) && !sounds[0].is_a?(Numeric)
          sounds = sounds.map.with_index { |v, idx|
            case v
            when String
              k = "#{idx}: #{File.basename(v)}"

            when Tone
              k = "#{idx}: #{v.frequency.round(2)}Hz #{v.wave_type}"

            when Pitch
              k = "#{idx}: #{v.frequency.round(2)}Hz"

            else
              k = idx
            end

            [k, v]
          }.to_h
        elsif !sounds.is_a?(Hash)
          sounds = {0 => sounds}
        end

        any_sound_to_array(sounds)
      end

      # Like #convert_sound_to_narray, but wraps everything in a top-level
      # Array if it is not already in one.  If given a Hash, then preserves
      # the keys and maps them to the new values.
      def any_sound_to_array(array)
        if array.is_a?(Hash)
          return array.keys.zip(any_sound_to_array(array.values)).to_h
        end

        convert_sound_to_narray(array).yield_self { |v| v.is_a?(Array) ? v : [v] }
      end

      # Returns a Symbol describing the type of input that should be used:
      # INPUT_TYPE, :null for a +device+ of 'null', else :device.  See
      # IOMethods#input.
      def detect_input(device)
        return ENV['INPUT_TYPE'].gsub(/^:/, '').to_sym if ENV['INPUT_TYPE']
        return :null if device == 'null' || device == ':null' || device == :null

        :device
      end

      # Where help and console preferences keep per-user state (see
      # Help.data_dir): $MB_SOUND_HELP_DIR, else the user data directory.
      def help_data_dir
        env = ENV['MB_SOUND_HELP_DIR']
        return File.expand_path(env) unless env.to_s.empty?
        user_data_dir('help')
      end

      # The user data directory's +parts+: ~/Library/Application
      # Support/mb-sound/... on macOS, $XDG_DATA_HOME/mb-sound/... (default
      # ~/.local/share/mb-sound/...) elsewhere.  Presets, takes, layouts,
      # and help state live there (each with its own variable to move it).
      def user_data_dir(*parts)
        base = if RbConfig::CONFIG['host_os'] =~ /darwin/
                 File.join(Dir.home, 'Library', 'Application Support')
               else
                 ENV['XDG_DATA_HOME'].to_s.empty? ? File.join(Dir.home, '.local', 'share') : ENV['XDG_DATA_HOME']
               end
        File.join(base, 'mb-sound', *parts.map(&:to_s))
      end

      # Writes +text+ to +path+ so that whatever goes wrong meanwhile (a full
      # disk, the power) leaves the file that was there: into a new file
      # beside it, on the disk before it takes the old one's place and mode.
      # A symlink keeps pointing where it did, and a write-protected file
      # raises, as writing to it would.  Returns +path+.
      def replace_file(path, text, mode: nil)
        real = File.symlink?(path) ? (File.realpath(path) rescue File.expand_path(File.readlink(path), File.dirname(path))) : path
        part = "#{real}.part-#{Process.pid}-#{Thread.current.object_id}"
        if (old = File.file?(real) ? File.stat(real) : nil)
          raise Errno::EACCES, real unless old.writable?
          # (no new file fits in a folder that takes none)
          return File.write(real, text) && path unless File.writable?(File.dirname(real))
        end
        File.open(part, 'w') do |f|
          f.write(text)
          f.flush
          # (root in a container writes his files: they stay his)
          keep_going { f.chown(old.uid, old.gid) } if old && [old.uid, old.gid] != [f.stat.uid, f.stat.gid]
          want = mode || (old && old.mode & 0o7777)
          keep_going { f.chmod(want) } if want && f.stat.mode & 0o7777 != want
          # (never past a full disk or a failed write, which may show only here)
          keep_going { f.fsync }
        end
        File.rename(part, real)
        path
      ensure
        File.delete(part) if part && File.exist?(part)
      end

      # Why the file at +path+ can't be read (what its reader, the block
      # given the path, raises: "line 12: syntax error: ..."), or nil when it
      # can, or when no file is there.
      def unreadable(path)
        return nil unless File.exist?(path)
        yield path
        nil
      rescue StandardError, ScriptError => e
        e.message.scrub.lines.first.to_s.strip.delete_prefix("#{path}:").strip.sub(/\A(\d+): /, 'line \1: ')
      end

      # Raises +error+, one line with the file, what is wrong with it, and
      # what to do (+instead+), when .unreadable says why: whatever writes a
      # file that may hold his work asks first, so a typo from an edit by
      # hand, half a file, or one a newer mb-sound saved is never taken for
      # nothing and written over (fit-keep-1).
      def readable!(path, instead: 'mend it, rename it, or save under another name', error: ArgumentError, &reader)
        why = unreadable(path, &reader) or return
        # (one of an older format says the command itself: GraphIO.too_old)
        instead = instead.sub(/\Amend it/, 'convert it') if why.include?('bin/convert_saved.rb')
        raise error, "#{path} can't be read, so nothing was written: #{why}; #{instead}"
      end

      # The Hash the JSON file at +path+ holds; raises for anything else.
      def json_hash(path)
        data = JSON.parse(File.read(path))
        data.is_a?(Hash) ? data : raise(ArgumentError, "expected names and values, got #{data.class}")
      end

      # Runs the block, going on where a mount or the user can't do that.
      private def keep_going
        yield
      rescue Errno::EINVAL, Errno::ENOSYS, Errno::EOPNOTSUPP, Errno::EPERM, NotImplementedError
        nil
      end

      # mb-sound's own directory when it runs from a git checkout (a
      # worktree too) with its Gemfile, or nil for an installed gem
      # (design/notes/release.md).
      def checkout_dir
        File.exist?(File.join(GEM_ROOT, '.git')) && File.file?(File.join(GEM_ROOT, 'Gemfile')) ? GEM_ROOT : nil
      end

      # Where scratch files of kind +name+ go (debug dumps, takes saved
      # with :tmp): the checkout's tmp/<name>, or the user data directory's
      # tmp/<name> for an installed gem (whose own directory may not be
      # writable, and is replaced by the next install).
      def scratch_dir(name)
        root = checkout_dir
        root ? File.join(root, 'tmp', name.to_s) : user_data_dir('tmp', name)
      end

      # mb-sound's own directory (the gem's root: lib/'s parent).
      GEM_ROOT = File.expand_path('../../..', __dir__)

      # The main checkout of the git repository +dir+ is in (the parent of
      # its common .git directory, so a worktree gives the main checkout),
      # or nil outside a repository or for a bare one.  Used by
      # Library::Bench.default_root and UI::NoteLog.dir.
      #
      # Read from the files git keeps (see #git_dirs), never by running git:
      # the first ui.note of a session ran `git rev-parse` here, and
      # starting a process from a large Ruby process (fork, with the GVL
      # held; macOS has no vfork path) kept the render thread from running
      # for long enough to drop out (audio-safety-2, the maintainer's
      # glitch at his first ui.note; 19 ms of render-thread GVL wait even
      # on Linux, 133 MB).  Live paths (the console, the UI, saving
      # documents) never start processes.
      def main_checkout(dir)
        _, common = git_dirs(dir)
        return nil unless common
        File.basename(common) == '.git' ? File.dirname(common) : nil
      end

      # [the git directory, the common git directory] of the repository
      # +dir+ is in, found as git does (walking up to a .git directory, or a
      # worktree's .git file naming its git directory, whose commondir file
      # names the common one), or nil.  A worktree's are real paths, as git
      # gives them, when its .git file names them through a link (/app, where
      # containers had the repo before).  No process is started.
      def git_dirs(dir)
        d = File.expand_path(dir.to_s)
        loop do
          dot = File.join(d, '.git')
          if File.directory?(dot)
            return [dot, dot]
          elsif File.file?(dot)
            g = File.read(dot)[/\Agitdir:\s*(.+?)\s*\z/m, 1]
            return nil unless g
            g = File.expand_path(g, d)
            common_file = File.join(g, 'commondir')
            common = File.file?(common_file) ? File.expand_path(File.read(common_file).strip, g) : g
            return [g, common].map { |x| File.exist?(x) ? File.realpath(x) : x }
          end
          up = File.dirname(d)
          return nil if up == d
          d = up
        end
      rescue SystemCallError
        nil
      end

      # The first +length+ hex digits of the commit checked out in the
      # repository +dir+ is in (HEAD, through its ref file or packed-refs),
      # or nil; read from git's files without starting git (see
      # #main_checkout).  Unlike `git rev-parse --short`, always +length+
      # digits.
      def git_head(dir, length: 7)
        g, common = git_dirs(dir)
        return nil unless g
        head = File.read(File.join(g, 'HEAD')).strip
        sha = head
        if (ref = head[/\Aref:\s*(\S+)/, 1])
          file = [g, common].map { |base| File.join(base, ref) }.find { |f| File.file?(f) }
          sha = if file
                  File.read(file).strip
                else
                  packed = File.join(common, 'packed-refs')
                  File.file?(packed) ? File.foreach(packed).map(&:split).find { |_sha, name| name == ref }&.first : nil
                end
        end
        sha.to_s.match?(/\A\h{40,64}\z/) ? sha[0, length] : nil
      rescue SystemCallError
        nil
      end

      # The tmp/ directory of the main checkout mb-sound runs from, when it
      # runs from a git checkout (a worktree's main checkout, so the files
      # outlive the worktree and the containers sharing /mb-sound see them), or
      # nil for an installed gem.  Looked up once.
      #
      # $MB_SOUND_CHECKOUT_TMP (#checkout_tmp_override) takes its place for
      # every file the console keeps there: fits/ (and its versions/,
      # history/, refine/), the tuner's tuner.json, tuner/,
      # hand-tune-queue/, and refs/, ui-notes/, and the Bench's listening/
      # (sd-ux-fixes-1: a review agent's tuner runs from a worktree wrote
      # the maintainer's /mb-sound/tmp and replaced one of his fits).  The
      # specific overrides ($MB_SOUND_FITS, $MB_SOUND_UI_NOTES, ...) still
      # win over it.
      def checkout_tmp_dir
        o = checkout_tmp_override
        return o if o
        return @checkout_tmp_dir if defined?(@checkout_tmp_dir)
        main = File.exist?(File.join(GEM_ROOT, '.git')) ? main_checkout(GEM_ROOT) : nil
        @checkout_tmp_dir = main && File.join(main, 'tmp')
      end

      # Makes directory +path+ and its parents, as FileUtils.mkdir_p does,
      # except when a mkdir says the directory exists while a moment
      # before it read as no directory: FileUtils.mkdir_p raises EEXIST
      # then (its File.directory? turns any failed stat into false), and
      # this asks File.stat, which says what is there (a directory: fine)
      # or raises its own error.  Hardware test 2 of live knobs M4:
      # `dropouts` raised "EEXIST ... tmp/dropout_probe" for a folder that
      # had held probes for ten days (on a network mount), and worked
      # when typed again.  Something other than a directory in the way
      # still raises, naming it.  Returns +path+.
      def mkdir_p(path)
        path = path.to_s
        return path if File.directory?(path)

        parent = File.dirname(path)
        mkdir_p(parent) unless parent == path
        begin
          Dir.mkdir(path)
        rescue Errno::EEXIST
          raise Errno::EEXIST, "#{path} is there but is not a directory" unless File.stat(path).directory?
        end
        path
      end

      # The folder +name+ of the handoff inbox: #checkout_tmp_dir/<name>
      # (the main checkout's tmp/, or $MB_SOUND_CHECKOUT_TMP), else the
      # user data directory's tmp/<name> for an installed gem.  Where
      # DropoutProbe.default_path saves (console-offers-1).
      def checkout_inbox(name)
        base = checkout_tmp_dir
        base ? File.join(base, name.to_s) : user_data_dir('tmp', name)
      end

      # Prints +text+ from a background thread (a probe, a device report)
      # where console output goes without tearing a screen
      # (console-offers-1): with the tiles up, above the REPL pane's prompt
      # (MB::Term::Input::ReplHost#print_above, which redraws the line
      # being typed); with another screen owning the terminal (the band),
      # into UI.messages as notes; otherwise (or on the REPL's own thread,
      # whose output is the REPL's) $stdout.  Returns nil.
      def console_puts(text)
        s = defined?(UI) && UI.respond_to?(:screen) ? UI.screen : nil
        if s && !UI.repl_thread?
          host = s.respond_to?(:host) ? s.host : nil
          if host.respond_to?(:print_above)
            host.print_above(text.to_s)
            Take::Output.note(text) # (never reaches $stdout: kept for the take here)
            return nil
          end
          if UI.owns_terminal?
            text.to_s.each_line { |l| UI.messages.add(l, severity: :note) }
            return nil
          end
        end
        $stdout.puts(text)
        nil
      end

      # A MIDI port name given to a console command as the text saved and
      # printed for it: a Regexp becomes a name that finds its one port
      # alone (MIDI::Ports.resolve_text; documents don't load Regexps), a
      # String or anything else stays.  +direction+ is :in or :out.  nil
      # after MB::Sound.live_error when the Regexp matches no port or
      # several (fixes-24).
      def midi_port_text(name, direction)
        return name unless name.is_a?(Regexp)
        MIDI::Ports.resolve_text(name, direction)
      rescue MIDI::Ports::NotFound, MIDI::Ports::Ambiguous, FastMIDI::Error, FastAudio::Error => e
        MB::Sound.live_error(e)
      end

      # Says +text+ from the audio I/O layer as a dim note (live-low-1: a
      # held :low queue's dropout lines): while a screen is up, a :note in
      # UI.messages (shown dim, counted when it repeats, and never opening
      # the messages pane), printed to stderr only when the screen doesn't
      # own the terminal; otherwise a warning.  Returns nil.
      def device_note(text)
        s = defined?(UI) && UI.respond_to?(:screen) ? UI.screen : nil
        if s && !UI.repl_thread?
          owns = UI.owns_terminal?
          UI.messages.add(text, severity: :note, printed: !owns)
          $stderr.puts(text) unless owns
          return nil
        end
        warn text
        nil
      end

      # $MB_SOUND_CHECKOUT_TMP as a full path, or nil (see
      # #checkout_tmp_dir).
      def checkout_tmp_override
        env = ENV['MB_SOUND_CHECKOUT_TMP']
        env.nil? || env.empty? ? nil : File.expand_path(env)
      end

      # True if +name+ is a rack slot (or slot group) in the current
      # Session (console #swap swaps its content; racks R3).
      def slot_name?(name)
        s = Session.existing
        return false unless s
        kind = s.names.kind(name)
        kind == :slot || kind == :slot_group
      end

      # An ArgumentError saying how to play the MIDI::Stream (or Notes)
      # +stream+ on player +name+'s instrument, for console +command+ (bg,
      # cue, swap), or nil when +stream+ isn't one or +name+ isn't a track
      # with a patch (+any+: for any player, as swap needs clips
      # everywhere).  ux-notes-1: the maintainer's `cue :bowl,
      # riff.loop.echo(...)` played the stream on the default patch
      # (Playable's soft synth), and `launch` then replaced the track's
      # instrument with it ("I wanted to put the sequence on cue on the
      # existing instrument"); `bg :bowl, stream` did the same at the
      # track's launch point.  Clip#echo, #arp, #strum, and #chord return
      # Clips since then (Stream::CLIP_BAKED; clip-baked-1 added the last
      # three after `bg :keys, generator.strum` refused its Stream), so the
      # streams of clips left are `clip.stream.strum(...)` (the live form,
      # pointed back at `clip.strum(...)`), the key-following transforms
      # (snap, degrees, lock), and through, which Clip#bake makes clips
      # (the key then fixed); live input can't become a clip without
      # recording it.
      def stream_for_track_error(command, name, stream, any: false)
        return nil unless stream.is_a?(MIDI::Stream) || stream.is_a?(Notes)
        unless any
          tr = Session.current.arrangement.tracks[name] if name.is_a?(Symbol)
          return nil unless tr&.patch?
        end
        where = any && !Session.current.arrangement.tracks[name] ? "#{name.inspect}'s clips" : "#{name.inspect}'s instrument"
        nodes = stream.is_a?(MIDI::Stream) ? [stream.source, *(stream.graph rescue [])] : []
        if nodes.any?(MIDI::ClipSource)
          what = stream.source.is_a?(MIDI::Transform) ? stream.source.to_s : nil
          op = what&.[](/\A([a-z_]+)\(/, 1)&.to_sym
          subject = "#{command} #{name.inspect}: #{what ? "#{what} is" : 'that is'} a live MIDI stream of a clip"
          if op.nil?
            # (riff.stream itself)
            ArgumentError.new("#{subject}, not a clip, so it can't play on #{where}; pass the clip itself: `riff` instead of `riff.stream`#{wire_hint(name)}")
          elsif MIDI::Stream::CLIP_BAKED.include?(op)
            # (clip.stream.strum(...): the clip method itself bakes)
            ArgumentError.new(
              "#{subject} (clip.stream.#{op}(...) makes one), not a clip, so it can't play on #{where}; " \
              "`riff.#{op}(...)` gives a clip played through the #{op} (a loop's notes wrap to its start, a generator keeps generating)" \
              "#{wire_hint(name)}"
            )
          else
            # (snap, degrees, lock, through, or a chain ending in another
            # stream transform)
            keyed = %i[snap degrees lock].include?(op)
            made = if keyed then " (clip.#{op}(...) returns one: it follows the session key as it plays)"
                   elsif MIDI::Stream::CLIP_TRANSFORMS.include?(op) then " (clip.#{op}(...) returns one)"
                   else ''
                   end
            ArgumentError.new(
              "#{subject}#{made}, not a clip, so it can't play on #{where}; bake it into a clip: `riff.bake(#{op}(...))`" \
              "#{keyed ? ' (the key is then fixed as it is now)' : " (a loop's notes wrap to its start)"}" \
              "#{wire_hint(name)}"
            )
          end
        elsif (tr = name.is_a?(Symbol) && Session.current.arrangement.tracks[name]) && tr.patch?
          # (ux-friction-4, the maintainer's take of 2026-11-21: `swap
          # :drums, midi`, then `wire :drums, midi`, to play the kit from
          # his keyboard: the working lines come first, his stream named
          # as he wrote it)
          n = name.inspect
          given = live_stream_text(stream)
          ArgumentError.new(
            "#{command} #{n}: that is live MIDI, not a clip, so it can't be #{n}'s clip. To play #{n} from your keyboard while its clip plays on: " \
            "arm #{n} (or wire #{n}, #{given}); to keep what you play as #{n}'s clip: arm #{n}, then capture #{n} (or rec 4)"
          )
        else
          ArgumentError.new(
            "#{command} #{name.inspect}: that is live MIDI (no clip), so it can't play on #{where}; record it into a clip first (`arm #{name.inspect}` then `rec` or `capture`), " \
            "or give #{name.inspect} a patch that reads it#{wire_hint(name)}"
          )
        end
      end

      # Live MIDI stream +stream+ as the console writes it for `wire`:
      # Ruby when it knows how it was made (a MIDI file), `midi` for the
      # live input as it is, else "stream".
      def live_stream_text(stream)
        return 'stream' unless stream.is_a?(MIDI::Stream)
        text = Arrangement::Wire.ruby(stream.lineage) rescue nil
        return text if text
        stream.source.is_a?(MIDI::Transform) ? 'stream' : 'midi'
      end

      # An ArgumentError for console +command+ (bg, swap) given track
      # +name+ and a Symbol +ref+ naming a clip (a slot, a capture, or
      # another track's named clip, as `launch` and `cue` find them),
      # pointing at `launch`/`cue`, else nil (ux-friction-1: the
      # maintainer's `bg :pluck, :pad` and `swap :pluck, :pad` said "No
      # preset or genre :pad" and "Pass a Clip..."; `cue :pluck, :pad` then
      # `launch` was what played pad's clip on the pluck).
      def clip_name_for_track_error(command, name, ref)
        return nil unless name.is_a?(Symbol) && ref.is_a?(Symbol)
        arr = Session.current.arrangement
        return nil unless arr.tracks[name]&.patch?
        named = ->(list) { list.find { |c| c.respond_to?(:named?) && c.named? && c.name == ref } }
        found = named.(arr.slots(name)) || arr.captures[ref] || arr.all_slots.each_value.lazy.map { |l| named.(l) }.find(&:itself)
        return nil unless found

        ArgumentError.new(
          "#{command} #{name.inspect}, #{ref.inspect}: #{ref.inspect} is a clip's name; launch #{name.inspect}, #{ref.inspect} plays it on " \
          "#{name.inspect}'s instrument at its launch point (cue #{name.inspect}, #{ref.inspect} auditions it first, then launch)"
        )
      rescue StandardError
        nil
      end

      # The console's `clear` (bin/sound.rb): without arguments, clears
      # the screen ($stdout, which the tiled screen's REPL pane reads too)
      # and, the first time unless +quiet+, prints one dim line saying
      # clear_set empties the set; with arguments (`clear :form`, `clear
      # :tracks`), raises an ArgumentError naming the commands that clear
      # those (ux-friction-3: the maintainer tried `clear`, `reset`,
      # `session.clear`, `clear :form`, and `Session.clear` before asking
      # how to clear everything; `clear :form` said "wrong number of
      # arguments (given 1, expected 0)").  Returns nil.
      def console_clear(*what, quiet: false)
        unless what.empty?
          raise ArgumentError, "clear clears the screen; #{what.map(&:inspect).join(', ')} goes to another command: clear_set empties the whole set " \
            '(tracks, scenes, flow, knobs, buses, racks; undo puts it back); for one part: untrack :name (a track), stop or stop :name ' \
            '(players), forget (stopped players kept for resume), finish (the form to its ending), panic (everything quiet now)'
        end
        $stdout.write("\e[H\e[2J")
        unless quiet || @clear_told
          @clear_told = true
          $stdout.write("\e[2mclear clears the screen; clear_set empties the set (tracks, scenes, flow, knobs, buses, racks)\e[0m\n")
        end
        $stdout.flush
        nil
      end

      # +name+ without the ending that tells one part from another: :bass for
      # :bass2, :bass_2, and :bass_low.
      def name_stem(name) = name.name.sub(/\d+\z/, '').sub(/(?<=.)_[^_]*\z/, '')

      # An ArgumentError for console +command+ (bg) given clip +sound+ for
      # +name+ when nothing has that name, else nil (the maintainer's `bg
      # :light, L.gen.dorian_melody` for :lights played beside his set; his
      # pick, 2026-12-24: unknown names are questioned).  One that brings an
      # instrument (a generator, clip.played_by(kit)) can be a new name, so a
      # generator is refused only where the name is spelled like another, and
      # not for another part of it (:bass2 or :bass_low beside :bass1).
      def unknown_name_error(command, name, sound)
        return nil unless name.is_a?(Symbol) && Session::Name[name].plain?

        generator = sound.is_a?(Library::Entry) ? sound.kind == :generator : !!(sound.is_a?(Sequence::Clip) && Library::Generators.instrument(sound))
        clip = sound.is_a?(Sequence::Clip) || sound.is_a?(Sequence::Kit) || (sound.is_a?(Library::Entry) && sound.kind == :clip)
        return nil unless generator || clip
        return nil if !generator && sound.respond_to?(:instrument) && sound.instrument

        session = Session.current
        arr = session.arrangement
        return nil unless session.questions_names?
        bus = session.bus?(name)
        return nil if arr.tracks.key?(name) || (!bus && session.player_named?(name))

        n = name.inspect
        return ArgumentError.new("#{command} #{n}: #{n} is a bus, which plays no clips") if bus

        known = (arr.tracks.keys + session.players.keys).grep(Symbol).uniq
        near = Arrangement.near_names(name, known)
        near = near.reject { |x| name_stem(x) == name_stem(name) } if generator
        return nil if generator && near.empty?

        gone = Session.left_behind.include?(name) ? ' now: it went with the old session when latency or use_output changed the output' : ''
        mean = near.empty? ? (known.empty? ? '' : " (tracks: #{known.map(&:inspect).join(', ')})") : " (did you mean #{near.map(&:inspect).join(' or ')}?)"
        make = generator ? "track #{n}, the generator" : "track #{n}, L.inst.x, clip"
        ArgumentError.new("#{command} #{n}: there is no track #{n}#{gone}#{mean}, so this clip isn't played.  A new one: #{make}, then bg #{n}; to only hear it: play it without a name")
      end

      # An ArgumentError for console +command+ (swap) given a sound where
      # the player's name goes (+name+: an instrument, a graph, a clip),
      # naming the track that plays it when exactly one does, else nil for
      # names (Symbols, Integers, journal entries) and Hashes.
      # (ux-friction-3: the maintainer's `swap kit, euclid` with `kit` the
      # SoundFont on track :drums said "No background player
      # #<MB::Sound::Sampler::SF2::Font ...> is playing or stopped")
      def sound_for_name_error(command, name)
        return nil if name.is_a?(Symbol) || name.is_a?(Integer) || name.is_a?(String) || name.is_a?(Hash) || name.is_a?(Session::Journal::Entry) || name.nil?

        arr = Session.current.arrangement
        tracks = arr.tracks.values.select { |tr|
          tr.graph.equal?(name) || tr.clip.equal?(name) ||
            Arrangement::InstrumentPatch.voice_of(tr.patch).equal?(name) || Arrangement::InstrumentPatch.entry_of(tr.patch).equal?(name)
        }.map(&:name)
        what = name.class.name.to_s.sub('MB::Sound::', '')
        plays = case tracks.length
                when 1 then "; track #{tracks[0].inspect} plays it: #{command} #{tracks[0].inspect}, clip"
                when 0 then " (#{command} :drums, clip)"
                else "; tracks #{tracks.map(&:inspect).join(', ')} play it: #{command} #{tracks[0].inspect}, clip"
                end
        ArgumentError.new("#{command} takes a track's or player's name first (a Symbol), not a sound (got a #{what})#{plays}")
      end

      # An ArgumentError for console +command+ (bg, swap) given track
      # +name+ and a sampler instrument where a clip goes (a SoundFont kit
      # or font, an SFZ; Arrangement::InstrumentPatch.voice?), naming
      # `track` with the instrument written out, else nil (ux-friction-4,
      # the maintainer's take of 2026-11-21: `bg :drums, sf2(...)` on a
      # playing kit track replaced the track's beat with the font's demo
      # phrase, without a word; `track :drums, sf2(...)` was meant, as
      # instrument entries already said: #entry_for_track).
      def voice_for_track_error(command, name, sound)
        return nil unless name.is_a?(Symbol) && Session.current.arrangement.tracks[name]
        return nil unless sound.is_a?(Sampler::Instrument) || sound.is_a?(Sampler::SF2::Font)

        text = voice_text(sound)
        what = sound.respond_to?(:drum_map) && sound.drum_map ? 'a drum kit (an instrument)' : 'an instrument'
        ArgumentError.new(
          "#{command} #{name.inspect}, #{text}: that is #{what}, not a clip, and #{name.inspect} is a track: " \
          "track #{name.inspect}, #{text} gives the track that instrument (its clip plays on it from the next launch point); " \
          "#{command} #{name.inspect}, clip plays a clip on it; play #{text} auditions it"
        )
      end

      # Prints once per track and Session, in the console, that the
      # pitched generator clip +clip+ (an L.gen entry that writes notes,
      # not drum parts) given to console +command+ for track +name+ plays
      # drums by note number on the track's kit (ux-friction-4, the
      # maintainer's take: `swap :drums, L.gen.acid_rhythm(seed: 13)` on
      # a SoundFont kit played toms and a clap).  It plays as given; the
      # line only says why it sounds so.  Returns the line, or nil.
      def pitched_on_kit_notice(command, name, clip)
        return nil unless MB::Sound.live? && name.is_a?(Symbol) && Session.context&.session.nil?
        session = Session.current
        tr = session.arrangement.tracks[name] or return nil
        entry = (Library::Generators.origin(clip)&.entry rescue nil)
        return nil unless entry&.family == :generator && kit_track?(tr)
        seen = (@pitched_on_kit ||= ObjectSpace::WeakKeyMap.new)[session] ||= {}
        return nil if seen[name]
        seen[name] = true
        keys = Sampler::Reach.keys_of(clip)
        drums = keys&.first(6)&.map { |k| Drums::Roles::NAMES[k] || "key #{k}" }&.uniq
        which = drums && !drums.empty? ? " (here #{drums.join(', ')})" : ''
        line = "#{command} #{name.inspect}: #{entry.head_path} writes pitches; on #{name.inspect}'s kit each note is a drum#{which}; " \
               'L.gen.beat lists drum beats'
        $stdout.puts "\e[2m#{line}\e[0m"
        line
      rescue StandardError
        nil
      end

      # True if track +tr+ plays a drum kit: a kit entry (L.kit), an entry
      # tagged :drums, or a sampler instrument with a drum map.
      def kit_track?(tr)
        entry = Arrangement::InstrumentPatch.entry_of(tr.patch)
        return true if entry && (entry.kind == :kit || entry.tags.include?(:drums))
        voice = Arrangement::InstrumentPatch.voice_of(tr.patch)
        voice = voice.instrument if voice.is_a?(Sampler::SF2::Font)
        voice.respond_to?(:drum_map) && !voice.drum_map.nil?
      end

      # Sampler instrument +inst+ as the Ruby that makes it
      # (`sf2("Black_Pearl", preset: [0, 0])`, as set documents print it),
      # else "the instrument".
      def voice_text(inst)
        inst = inst.instrument if inst.is_a?(Sampler::SF2::Font)
        vars, expr = GraphNode::Recipe::RubyWriter.new(inst).parts
        vars.empty? && expr.length == 1 && !expr[0].include?("\u0003") ? expr[0] : 'the instrument'
      rescue StandardError
        'the instrument'
      end

      # Library Entry +entry+ given to +command+ (`bg`) for the existing
      # track +name+: a clip or generator entry's clip at its defaults (as
      # `track :x, entry` takes it, so it plays on the track; a
      # generator's with the track's knobs), an
      # ArgumentError for an instrument, kit, or effect entry naming the
      # command that changes the track's (`track`, `fx`), else +entry+
      # (played as itself; lesson-fixes-1).
      def entry_for_track(command, name, entry)
        path = entry.head_path
        case entry.kind
        when :clip
          entry.builder ? entry.call : entry
        when :generator
          # (with the track's knobs: Library::Generators.track_clip)
          entry.builder ? Library::Generators.track_clip(entry, name, Session.current, reuse: true) : entry
        when :instrument, :kit
          ArgumentError.new(
            "#{command} #{name.inspect}, #{path}: #{path} is #{entry.kind == :kit ? 'a kit' : 'an instrument'}, and #{name.inspect} is a track: " \
            "track #{name.inspect}, #{path} gives it that instrument (built again at its launch point); #{command} #{name.inspect}, clip plays a clip on it; " \
            "play #{path} auditions it"
          )
        when :effect
          ArgumentError.new(
            "#{command} #{name.inspect}, #{path}: #{path} is an effect, and #{name.inspect} is a track: fx #{name.inspect}, #{path} puts it on the track; " \
            "play #{path} auditions it"
          )
        else
          entry
        end
      end

      # The wire alternative for patch track +name+ (see
      # #stream_for_track_error), or ''.
      def wire_hint(name)
        tr = name.is_a?(Symbol) && Session.current.arrangement.tracks[name]
        tr&.patch? ? "; or play the stream into #{name.inspect}'s instrument as live MIDI: `wire #{name.inspect}, stream`" : ''
      end

      # Returns a Symbol describing the type of output that should be used:
      # OUTPUT_TYPE, else :device (see IOMethods#output).
      def detect_output
        return ENV['OUTPUT_TYPE'].gsub(/^:/, '').to_sym if ENV['OUTPUT_TYPE']

        :device
      end

      # Generates negative frequencies from the given FFT data with only
      # positive frequencies.  Not needed with FFTMethods#real_fft and
      # #real_ifft.
      def generate_negative_freqs(data, odd_length: false)
        raise NotImplementedError, 'Only one dimension supported at this time' if data.ndim != 1

        neg = data[1..(odd_length ? -1 : -2)].reverse
        data.concatenate(neg.conj)
      end

      # The root seed at startup: RANDOM_SEED from the environment, or
      # RandomMethods::DEFAULT_SEED (the specs restore it before every
      # example with `MB::Sound.seed(MB::Sound::Internal.default_seed)`).
      def default_seed
        ENV['RANDOM_SEED'] ? Integer(ENV['RANDOM_SEED']) : RandomMethods::DEFAULT_SEED
      end

      # Restarts the root random generator from +seed+ (see
      # RandomMethods#seed).  Returns the seed.
      def reseed(seed)
        if (own = Thread.current.thread_variable_get(:mb_sound_private_rng))
          own[1] = Integer(seed)
          own[0] = Random.new(own[1])
          return own[1]
        end
        @root_seed = Integer(seed)
        @root_rng = Random.new(@root_seed)
        @root_seed
      end

      # The root seed (see RandomMethods#seed).
      def root_seed
        own = Thread.current.thread_variable_get(:mb_sound_private_rng)
        return own[1] if own
        root_rng
        @root_seed
      end

      # The root random number generator (a Random; see RandomMethods), for
      # library code that can control the order of its draws.  Inside
      # .with_private_rng, the calling thread's own generator.
      def root_rng
        own = Thread.current.thread_variable_get(:mb_sound_private_rng)
        return own[0] if own
        reseed(default_seed) if @root_rng.nil?
        @root_rng
      end

      # Replaces the root generator and its seed (RandomMethods#with_seed
      # and #keeping_random_state put the old ones back; a take's replay
      # restores the ones it saved).  Both, always: some sounds are seeded by
      # the seed and their name (OneSynth#rest_seeds), so a generator put
      # back without its seed plays them otherwise (takes-keep-1).
      def restore_rng(rng, seed)
        if (own = Thread.current.thread_variable_get(:mb_sound_private_rng))
          own[0] = rng
          own[1] = seed unless seed.nil?
          return
        end
        @root_rng = rng
        @root_seed = seed unless seed.nil?
      end

      # Runs the block with live mode off on the calling thread only, so
      # LiveMethods#live_error raises there as in scripts while the console stays
      # live: offline sandboxes (UI::PatchRender's renders of a patch)
      # report a patch's mistakes as their result instead of printing a
      # warning per render.  Returns the block's value.
      def strictly
        old = Thread.current.thread_variable_get(:mb_sound_strict)
        Thread.current.thread_variable_set(:mb_sound_strict, true)
        yield
      ensure
        Thread.current.thread_variable_set(:mb_sound_strict, old)
      end

      # LiveMethods#live_error for +error+, which says that a value was limited to
      # its range: what it was read for goes on with the limited one.  So a
      # copy built for a picture at the console (.strictly) goes on too, and
      # quietly, since the track it copies said it already.
      def limited(error)
        return nil if MB::Sound.instance_variable_get(:@live) && !MB::Sound.live?

        MB::Sound.live_error(error)
      end

      # Runs the block with a root generator of the calling thread's own,
      # started from +seed+: every draw from the root generator on this
      # thread (RandomMethods#seed, #with_seed, #next_seed, Synth lane
      # seeds) uses it, and other threads keep the shared one, untouched.
      # The sound-design screen's offline renders build patches on a worker
      # thread this way while a set plays (UI::PatchRender): a scene built
      # on the scheduler thread meanwhile draws the seeds it would have
      # drawn anyway.  Returns the block's value.
      def with_private_rng(seed)
        old = Thread.current.thread_variable_get(:mb_sound_private_rng)
        Thread.current.thread_variable_set(:mb_sound_private_rng, [Random.new(Integer(seed)), Integer(seed)])
        yield
      ensure
        Thread.current.thread_variable_set(:mb_sound_private_rng, old)
      end

      # The shared plotters behind PlotMethods#plotter: a terminal text
      # plotter, or an image plotter if +graphical+ is true (+kwargs+ go to
      # the constructor the first time).
      def plotter(graphical: false, **kwargs)
        @pt ||= Plot::Plotter.terminal(height_fraction: 0.8, **(graphical ? {} : kwargs))
        @pg ||= Plot::Plotter.graphical(**kwargs) if graphical
        graphical ? @pg : @pt
      end

      # The shared text plotter if one was made, else nil.
      def text_plotter
        @pt
      end

      # Closes the shared plotters without creating new ones (e.g. between
      # tests); +text:+ or +graphical:+ false keeps that one.
      def close_plotter(text: true, graphical: true)
        if text
          @pt&.close
          @pt = nil
        end
        if graphical
          @pg&.close
          @pg = nil
        end
      end

      # The most audio (seconds) .wait_audio lets through a virtual clock
      # at a time before it looks for scheduled blocks not yet started.
      VIRTUAL_STEP = 0.005

      # Wall-clock seconds .wait_audio waits for the scheduler thread to
      # start a block handed to it before it lets the virtual clock run on
      # (with a warning).
      VIRTUAL_HANDOVER_TIMEOUT = 30

      # Waits +seconds+ of audio for code that waits on a Session (foreground
      # #play, #wait, take replays): wall-clock sleep, or on an output that
      # keeps a virtual clock (NullOutput sleep: :virtual) lets that much
      # audio through and waits until it was written (see
      # NullOutput#consume), so specs of these waits run as fast as the
      # render and see the same frames every time.
      #
      # On a virtual clock it lets the audio through in VIRTUAL_STEP steps,
      # and before each step waits (by the wall clock) until the Session's
      # scheduler thread has started every block handed to it
      # (Scheduler#wait_handed; fixes-26): blocks run on that thread a
      # lookahead before their time, and the virtual clock moves only as
      # this consumes, so a scheduler thread that started late on a loaded
      # machine saw the timeline carried past a block's time (a form's
      # start: "LateChange: scene :a for 2:1 would land 24 ms late",
      # fixes-25), which wall time would not have done.  The frames let
      # through in all are the same as in one step.  With no block
      # scheduled it lets the audio through in one step, as before.
      def wait_audio(session, seconds)
        session&.end_opening # (a song file that waits in its opening lines: Session::Opening)
        out = session&.instance_variable_get(:@output)
        if out.respond_to?(:virtual?) && out.virtual? && !out.closed?
          scheduler = session.instance_variable_get(:@scheduler)
          # (one consume, as before, when no block is scheduled: nothing
          # could be handed over meanwhile, and a second thread waiting on
          # the same clock (bin/play.rb's player) gets no more turns than
          # it did)
          unless scheduler&.blocks?
            out.consume(seconds)
            return nil
          end

          rate = out.sample_rate.to_f
          left = (seconds.to_f * rate).round
          step = (VIRTUAL_STEP * rate).round
          loop do
            unless scheduler.wait_handed(VIRTUAL_HANDOVER_TIMEOUT)
              warn "MB::Sound::Internal.wait_audio: the scheduler thread didn't start a block handed to it within #{VIRTUAL_HANDOVER_TIMEOUT} s; letting the virtual clock run on"
            end
            # (zero or less: one consume, which still waits for the writer)
            n = left < step ? left : step
            out.consume(n / rate)
            left -= n
            break if left <= 0 || out.closed?
          end
        else
          sleep seconds
        end
        nil
      end

      # The commit of the code this process runs (40 hex digits), or nil for
      # an installed gem.  Read once, here, as mb-sound loads: HEAD later is
      # whatever was checked out since.
      # (Text git keeps that Ruby can't read must not stop the load.)
      LOADED_COMMIT = begin
        (git_head(GEM_ROOT, length: 40) if File.exist?(File.join(GEM_ROOT, '.git'))).freeze
      rescue ArgumentError, EncodingError
        nil
      end
    end
  end
end

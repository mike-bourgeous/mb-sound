module MB
  module Sound
    class Take
      # The versions a take was saved with, kept in its replay script
      # (`versions: { commit: 'e525fc34e', dirty: false, ... }` in the
      # Replay.new header), so a replay on other code says so (maintainer,
      # 2026-12-14: "Record the code and save format version in future
      # takes and warn if they differ, but accept changed behavior").  A
      # replay never changes what it does because of them: it says so once,
      # with the commit to check out for the evening as it was, and plays on
      # today's code (the maintainer, 2026-12-25: "I don't use old takes yet;
      # they can be tied to a version for now"): no second behavior is kept
      # for an old take.
      #
      # +commit+ is the checkout's HEAD as mb-sound loaded (read from git's
      # files, never by starting git; nil for an installed gem), so a
      # checkout while the console is open doesn't put the new commit on
      # what the old code played; +dirty+ whether the
      # checkout had uncommitted changes to tracked files when the process
      # first looked (nil until that lookup finishes, when git can't
      # tell, or when HEAD had moved by then; every save and autosave waits for it, off the console's thread), +mb_sound+ the gem version,
      # +graph_format+ GraphIO::FORMAT, +library_format+ Library::FORMAT,
      # +take_format+ Versions::FORMAT.
      module Versions
        # The rules a take is recorded and replayed by.  Raise it with a
        # change to what a replay runs, draws, or lands from the same file
        # (which lines run, what `play` does there, what a landing in the
        # file belongs to), so a take made under the old rule never passes
        # for a faithful replay, also where the commit doesn't show it (a
        # checkout with changes, an installed gem).
        #
        # 1: takes that don't say.
        # 2: `play` lines run and step aside, foreground commands are left
        #    out by statement, the seed is kept (takes-keep-1, 2026-12-25).
        FORMAT = 2

        # The keys that decide whether a replay warns (+dirty+ is shown,
        # not compared: the same commit dirty may or may not match).
        COMPARED = %i[commit mb_sound graph_format library_format take_format].freeze

        # How long the one `git status` for +dirty+ may take, in seconds.
        STATUS_TIMEOUT = 10

        LOCK = Mutex.new

        class << self
          # The running code's versions as a Hash (see Versions).  Never
          # waits: +dirty+ is #prefetch's answer when it has one, else nil
          # (unknown: Take#save and #autosave! join #prefetch's lookup
          # before they write).  +dirty: false+ leaves it nil.
          def current(dirty: true)
            v = {
              commit: commit,
              dirty: nil,
              mb_sound: MB::Sound::VERSION,
              graph_format: GraphIO::FORMAT,
              library_format: Library::FORMAT,
              take_format: FORMAT,
            }
            v[:dirty] = known_dirty if dirty
            v
          end

          # The commit of the code loaded (9 hex digits), or nil.
          def commit
            Internal.checkout_dir && Internal::LOADED_COMMIT&.slice(0, 9)
          end

          # Whether the checkout has uncommitted changes to tracked files
          # (looked up once per process: the loaded code does not change),
          # or nil for an installed gem or when git could not tell.
          def dirty
            LOCK.synchronize do
              return @dirty if @dirty_known
              @dirty = lookup_dirty
              @dirty_known = true
              @dirty
            end
          end

          # #dirty's answer if the lookup has finished, else nil (never
          # waits; read without the lock the lookup holds).
          def known_dirty
            @dirty_known ? @dirty : nil
          end

          # Looks up #dirty in a background thread (the console's take
          # calls this when it starts autosaving, so the first save does
          # not wait for git).  Returns the lookup's thread (one already
          # running too), or nil once the answer is known: Take#autosave!'s
          # thread joins it before its first write.
          def prefetch
            return if @dirty_known
            return @prefetch if @prefetch&.alive?
            t = @prefetch = Thread.new { dirty }
            t.name = 'take versions'
            t.report_on_exception = false
            t
          end

          # The differences between +saved+ (a take's versions Hash) and
          # +now+, as [key, saved value, current value] rows; empty when
          # they match.
          def differences(saved, now = current(dirty: false))
            saved = { take_format: 1 }.merge(saved)
            COMPARED.filter_map { |k| [k, saved[k], now[k]] if saved[k] != now[k] }
          end

          # The one-line warning for a replay of a take saved with +saved+
          # versions, or nil when they match.  Takes saved before versions
          # were kept (+saved+ nil) get a notice.
          def warning(saved, now = current(dirty: false))
            return 'this take was recorded before takes kept versions; it replays on the code running now, and may sound different' if saved.nil?
            diffs = differences(saved, now)
            return nil if diffs.empty?
            text = diffs.map { |k, was, is| "#{k} #{show(was)}#{k == :commit && saved[:dirty] ? ' (dirty)' : ''} -> #{show(is)}" }.join(', ')
            was = saved[:commit]
            as_it_was = if was && was != now[:commit]
              "; for the evening as it was, git checkout #{was}#{' (and the changes it had, which no commit holds)' if saved[:dirty]}"
            end
            "this take was recorded with other versions (#{text}); it replays on the code running now, and may sound different#{as_it_was}"
          end

          private

          def show(v)
            v.nil? ? 'unknown' : v.to_s
          end

          def lookup_dirty
            dir = Internal.checkout_dir
            return nil unless dir && Internal.git_head(dir, length: 40) == Internal::LOADED_COMMIT
            out, _err, status = Starter.capture('git', '-C', dir, 'status', '--porcelain', '--untracked-files=no', timeout: STATUS_TIMEOUT)
            status&.success? ? !out.strip.empty? : nil
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end

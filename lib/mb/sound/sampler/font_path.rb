module MB
  module Sound
    module Sampler
      # Finds SoundFonts by name (drum-gen-1, 2026-11-22; the maintainer:
      # use the apt-installed kits, and on the Mac "Check homebrew first,
      # then copy as needed"): `sf2('Black_Pearl')` is the first font on the
      # search path whose file name is "Black_Pearl" (ignoring case and the
      # .sf2 extension), else the one whose name starts with it; several
      # starting with it raise, naming them.  Each folder is indexed with
      # MB::Sound::MediaIndex (subfolders too; a name found in several
      # subfolders of one folder is reported once, the first in path order
      # playing), and the first folder holding the name wins, as PATH does.
      #
      # The search path (.dirs), in order: $MB_SOUND_SOUNDFONTS (folders
      # separated like PATH), the user's ~/.local/share/sounds/sf2 and
      # ~/.local/share/soundfonts, the system's /usr/local/share/sounds/sf2,
      # /usr/share/sounds/sf2 (where Debian's soundfont packages put them:
      # avldrums.lv2-soundfont, fluid-soundfont-gm, timgm6mb-soundfont,
      # csound-soundfont), /usr/share/soundfonts, Homebrew's share folders
      # on a Mac (/opt/homebrew/share/soundfonts and sounds/sf2,
      # /usr/local/share/soundfonts: Homebrew ships no SoundFont formula or
      # cask in 2026-11, so these hold fonts copied there by hand), and
      # ~/Library/Audio/Sounds/Banks (where macOS apps look).  Folders that
      # don't exist are skipped.
      #
      #     Sampler::FontPath.find('Black_Pearl')   # => "/usr/share/sounds/sf2/Black_Pearl_4_LV2.sf2", or nil
      #     Sampler::FontPath.names                 # => ["Black_Pearl_4_LV2", "FluidR3_GM", ...]
      module FontPath
        # The SoundFont file extensions indexed.
        EXTENSIONS = %w[sf2].freeze

        # The folders searched after $MB_SOUND_SOUNDFONTS, in order.
        DIRS = %w[
          ~/.local/share/sounds/sf2 ~/.local/share/soundfonts
          /usr/local/share/sounds/sf2 /usr/share/sounds/sf2 /usr/share/soundfonts
          /opt/homebrew/share/soundfonts /opt/homebrew/share/sounds/sf2 /usr/local/share/soundfonts
          ~/Library/Audio/Sounds/Banks
        ].freeze

        # The most fonts a missing name's error lists (see #missing).
        MISSING_LIST = 10

        # A font on the search path: its +name+ and +path+, and what to give
        # `sf2` for it, +load+: the name, or the path of one that another font
        # of that name comes before.
        Installed = Data.define(:name, :path, :load)

        # What `soundfonts` returns: what to give `sf2` for each font there
        # (Strings), printed one per line with where it is and how to play it.
        class Listing < Array
          # +fonts+ are Installed, +dirs+ the folders searched.
          def initialize(fonts, dirs)
            super(fonts.map(&:load))
            @fonts = fonts
            @dirs = dirs
          end

          def to_s
            if @fonts.empty?
              where = @dirs.empty? ? "none of their folders exists: #{DIRS.first} is the first" : "searched #{@dirs.join(', ')}"
              return "(no SoundFonts: #{where}; MB_SOUND_SOUNDFONTS adds folders, and sf2('/path/to/font.sf2') opens any file)"
            end

            names = @fonts.map { |f| MediaIndex.clean(f.name) }
            wide = names.map(&:length).max
            first = @fonts.first.load.inspect
            [
              *@fonts.zip(names).map { |f, name| "#{name.ljust(wide)}  #{size(f.path)}  #{f.load == f.name ? MediaIndex.clean(File.dirname(f.path)) : "sf2(#{f.path.inspect})"}" },
              "sf2(#{first}).presets lists the sounds in one; track :keys, sf2(#{first}, 0) plays its preset 0",
            ].join("\n")
          end

          def inspect = to_s

          def pretty_print(pp)
            pp.text(to_s)
          end

          private

          def size(path)
            mb = File.size(path) / 1e6
            format(mb < 10 ? '%6.1f MB' : '%6.0f MB', mb)
          rescue SystemCallError
            '     ? MB'
          end
        end

        # Raised for a name that matches several fonts.
        class Ambiguous < ArgumentError; end

        class << self
          # Folders searched instead of the search path when not nil (an
          # Array): spec_helper sets [] so specs never play an installed
          # font, and specs give their own folder of synthetic fonts.
          attr_accessor :only
        end
        self.only = nil

        module_function

        # True if +path+ (a String) is a bare font name to look up: no
        # folder separator.
        def name?(path)
          s = path.to_s
          !s.empty? && !s.include?('/') && !s.include?('\\')
        end

        # The folders searched, in order (existing ones only).
        def dirs
          env = ENV['MB_SOUND_SOUNDFONTS'].to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
          (FontPath.only || (env + DIRS)).filter_map { |d|
            full = File.expand_path(d) rescue next
            full if File.directory?(full)
          }.uniq
        end

        # The path of the font named +name+ (see the module description),
        # or nil.  Raises Ambiguous when several fonts start with it.
        def find(name)
          want = stem(name)
          dirs.each do |dir|
            idx = MediaIndex.for(dir, extensions: EXTENSIONS)
            files = fonts(idx)
            exact = files.select { |f| stem(f) == want }
            return idx.resolve(exact.first, warn: true).path unless exact.empty?

            starts = files.select { |f| stem(f).start_with?(want) }
            names = starts.map { |f| File.basename(f, '.*') }.uniq
            raise Ambiguous, "#{name.inspect} matches #{names.length} SoundFonts in #{dir} (#{names.sort.join(', ')}): name one" if names.length > 1
            return idx.resolve(starts.first, warn: true).path if starts.any?
          end
          nil
        end

        # The names (file names without .sf2) of every font on the search
        # path, the first of each name, sorted.
        def names
          dirs.flat_map { |d| fonts(MediaIndex.for(d, extensions: EXTENSIONS)).map { |f| File.basename(f, '.*') } }.uniq { |n| stem(n) }.sort_by { |n| stem(n) }
        end

        # Every font on the search path (see Installed), in the order the
        # folders are searched, each folder's by name; one that two folders
        # reach (a link) once.
        def installed
          seen = {}
          before = [] # (the lookup names of each folder searched so far, sorted)
          dirs.flat_map { |dir|
            taken = {}
            list = fonts(MediaIndex.for(dir, extensions: EXTENSIONS)).filter_map { |path|
              key = stem(path)
              first = !taken.key?(key) # (#find's: the first of the name in path order)
              taken[key] = true
              next if seen.key?(id = [real(path), key])
              seen[id] = true
              # (#find stops in an earlier folder that has the name, or one
              # that starts with it)
              hidden = before.any? { |names| names.bsearch { |n| n >= key }&.start_with?(key) }
              name = File.basename(path, '.*')
              [key, Installed.new(name: name, path: path, load: first && !hidden ? name : path)]
            }
            before << taken.keys.sort
            list.sort_by.with_index { |(key, _), i| [key, i] }.map(&:last)
          }
        end

        # Where +path+ leads through links.
        def real(path)
          File.realpath(path)
        rescue SystemCallError
          path
        end

        # A message for +name+ when no font has it: the fonts whose names
        # contain it (sf2-friction-1: "GM" is in "FluidR3_GM" and
        # "TimGM6mb"), else a did-you-mean and the fonts there are, then the
        # folders searched.  A part of a name is never chosen by itself:
        # the error names the candidates, and the full name is what a set
        # saves.
        def missing(name)
          d = dirs
          where = d.empty? ? 'no SoundFont folder exists' : "searched #{d.join(', ')}"
          "no SoundFont named #{name.inspect} (#{candidates(name)}#{where}; MB_SOUND_SOUNDFONTS adds folders)"
        end

        # The fonts to offer for a missing +name+ (see #missing), ending in
        # "; ", or ''.
        def candidates(name)
          all = names
          return '' if all.empty?
          want = stem(name)
          containing = want.empty? ? [] : all.select { |n| stem(n).include?(want) }
          return "#{containing.length == 1 ? 'did you mean' : 'one of'} #{containing.map(&:inspect).join(', ')}?; " if containing.any?
          s = DidYouMean::SpellChecker.new(dictionary: all).correct(name.to_s).first
          listed = all.first(MISSING_LIST)
          more = all.length > listed.length ? ", and #{all.length - listed.length} more (Sampler::FontPath.names)" : ''
          "#{s ? "did you mean #{s.inspect}? " : ''}fonts here: #{listed.join(', ')}#{more}; "
        end

        # The lookup form of a font file or name: its base name without the
        # extension, as MediaIndex compares names.
        def stem(name)
          base = File.basename(MediaIndex.clean(name).tr('\\', '/'))
          base = base.sub(/\.sf2\z/i, '')
          MediaIndex.key(base)
        end

        # Every font file of MediaIndex +idx+ (paths, in path order).
        def fonts(idx)
          idx.paths
        end

      end
    end
  end
end

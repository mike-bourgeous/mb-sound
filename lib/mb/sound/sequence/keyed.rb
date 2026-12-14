module MB
  module Sound
    module Sequence
      # The key a clip is written in (seq-key-1; the maintainer,
      # 2026-12-13: "seq(...) takes the current session key;
      # seq(...).key(nil) no transposition for atonal stuff;
      # seq(...).key(:f) or seq(..., key: :f) is in key F.  Transpose by
      # default, allow mode changes if mode specified", moving by the
      # nearest interval): a root pitch class, an optional mode, and the
      # root's spelling.  Clips carry one (Keyed#key) and play transposed
      # from it to the session key at each note-on (MIDI::ClipSource).
      #
      # Without a mode only the root moves, chromatically, by the smallest
      # interval (F to D is -3, F to A is +4; a tritone goes down), so a
      # riff stays in its register.  With a mode, the notes' degrees in
      # the written mode also map onto the session key's mode (#note_in).
      WrittenKey = Data.define(:root, :mode, :spelling) do
        def initialize(root:, mode: nil, spelling: nil)
          raise ArgumentError, "A written key's root is a pitch class 0..11 (got #{root.inspect})" unless root.is_a?(Integer) && root.between?(0, 11)
          mode = MusicalKey.check_mode(mode) unless mode.nil?
          raise ArgumentError, "A clip's written mode is a scale name, not a param (got #{mode})" if mode.is_a?(MIDI::Param::Base)
          mode = Scale::ALIASES.fetch(mode, mode) unless mode.nil?
          super(root: root, mode: mode, spelling: (spelling || MusicalKey::FLATS[root]).freeze)
        end

        # A WrittenKey from what Keyed#key takes: a root (:f, 'F#', a Note
        # like F3 for its pitch class, 0..11) and an optional mode (a scale
        # name), a MusicalKey (the session key: root and mode), a
        # WrittenKey, or an Array [root, mode].  A mode name alone keeps
        # +base+'s root (`riff.key(:minor)`).
        def self.of(root, mode = nil, base: nil)
          case root
          when WrittenKey
            return mode.nil? ? root : root.with(mode: MusicalKey.check_mode(mode))
          when MusicalKey
            raise ArgumentError, "#{root} is a whole key (root and mode); give no second mode" unless mode.nil?
            raise ArgumentError, "The session key's mode #{root.mode} moves (a param); give the clip's mode by name" if root.moving?
            return new(root: root.root, mode: root.mode, spelling: root.spelling)
          when Array
            raise ArgumentError, "A key is [root] or [root, mode] (got #{root.inspect})" unless root.length.between?(1, 2) && mode.nil?
            return of(*root, base: base)
          end

          if mode.nil? && MusicalKey.mode_name?(root)
            raise ArgumentError, "#{root.inspect} is a mode: the clip has no written root to keep (give both: key(:f, #{root.inspect}))" unless base
            return base.with(mode: Scale::ALIASES.fetch(root.to_s.downcase.to_sym, root.to_s.downcase.to_sym))
          end
          pc, spelling = MusicalKey.parse_root(root)
          new(root: pc, mode: mode, spelling: spelling)
        end

        # The nearest move (semitones, -6..5) from this key's root to pitch
        # class +root+: up to a fifth up or a tritone down, so F to D is
        # -3, F to A +4, C to F# -6.
        def move_to(root)
          d = (root - self.root) % 12
          d >= 6 ? d - 12 : d
        end

        # The note number +note+ (written in this key) moved into MusicalKey
        # +key+: by #move_to, and with a mode, each degree of the written
        # mode onto the same degree of +key+'s mode (read at timeline
        # position +pos+ on +transport+ for a moving mode).  A chromatic
        # note keeps its distance above the scale note below it (as
        # Scale#transpose does).  Modes of different sizes map degrees in
        # proportion (a 5-note degree d onto 7-note degree d * 7 / 5).
        # Non-numeric values (a frequency) stay as they are.
        def note_in(note, key, pos: nil, transport: nil)
          return note unless note.is_a?(Numeric)
          move = move_to(key.root)
          return (move == 0 ? note : note + move) if mode.nil?

          written = (WrittenKey::SCALES[[mode, root]] ||= Scale[mode, 60 + root])
          target = key.scale(pos, transport: transport)
          deg, offset = written.degree(note)
          octave, idx = deg.divmod(written.size)
          tsize = target.size
          tidx = tsize == written.size ? idx : idx * tsize / written.size
          n = written.root + move + octave * 12 + target.offsets[tidx] + offset
          n.is_a?(Integer) || n != n.round ? n : n.round
        end

        # True if notes written in this key play as written in +key+.
        def same?(key)
          move_to(key.root) == 0 && (mode.nil? || key.mode == mode)
        end

        # "F" or "F major".
        def to_s
          mode ? "#{spelling} #{mode}" : spelling
        end

        include MB::Sound::OneLinePrint
        def inspect
          "#<key #{self}>"
        end

        # The arguments that write this key: [:f] or [:f, :major].
        def args
          root_name = spelling.sub('#', 's').downcase.to_sym
          mode ? [root_name, mode] : [root_name]
        end

        # As the value of a +key:+ keyword: `:f` or `[:f, :major]`.
        def to_ruby
          a = args
          a.length == 1 ? a[0].inspect : "[#{a.map(&:inspect).join(', ')}]"
        end
      end

      # Scales of written keys used so far (a Scale per [mode, root]).
      WrittenKey::SCALES = {}

      # Clips written in a key (see WrittenKey): #key reads and sets it,
      # transforms keep it (.carry!), and clips joined or stacked from
      # other keys move those into this one (#|, #&).
      module Keyed
        # Unset: the key comes from the session (see Keyed.implied).
        UNSET = Object.new.tap { |o| def o.inspect = 'UNSET' }.freeze

        # With no arguments, the key this clip is written in (a
        # WrittenKey), or nil for an atonal clip, which never moves.
        # Otherwise a copy written in +root+ (and +mode+; see WrittenKey.of):
        #
        #     riff = seq(F3, A3, C4, A3).n8.loop.key(:f)  # written in F
        #     key :d                                     # plays 3 semitones down
        #     riff.key(:f, :major)                       # also maps F major's degrees onto D's mode
        #     beat.key(nil)                              # atonal: never moves
        #     riff.key                                   # => F
        def key(root = UNSET, mode = nil, **kwargs)
          unless kwargs.empty?
            hint = kwargs.key?(:mode) ? " (the mode comes second: key(#{root.inspect}, #{kwargs[:mode].inspect}))" : ''
            raise ArgumentError, "Clip#key takes a root and a mode, not #{kwargs.keys.map { |k| "#{k}:" }.join(', ')}#{hint}"
          end
          return @key if root.equal?(UNSET) && mode.nil?
          raise ArgumentError, 'Give a root with the mode (key(:f, :major))' if root.equal?(UNSET)

          k = root.nil? ? nil : WrittenKey.of(root, mode, base: @key)
          raise ArgumentError, 'key(nil) takes no mode (nil makes the clip atonal)' if root.nil? && !mode.nil?
          return self if k == @key
          dup.tap { |d| d.send(:key!, k) }
        end

        # A copy of +clip+ with its notes moved from the key they are
        # written in into WrittenKey +target+ (by the nearest move of the
        # roots), written in +target+; +clip+ itself when nothing moves (an
        # atonal clip, or the same key).
        def self.moved_into(clip, target)
          k = Keyed.key_of(clip)
          return clip if k.nil? || target.nil? || k == target
          move = k.move_to(target.root)
          return written(clip, target) if move == 0
          written(clip.transpose(move), target)
        end

        # A copy of +clip+ written in +key+ (a WrittenKey or nil), made
        # without recording a call (a clip made with a key it took from
        # elsewhere: captures, rhythms; their own calls print it).
        def self.written(clip, key)
          return clip if Keyed.key_of(clip) == key
          clip.dup.tap { |d| d.send(:key!, key) }
        end

        # +other+ (a Clip, or anything Clip.from takes) in this clip's key
        # (see .moved_into), for joining and stacking.
        def keyed_operand(other)
          return other unless other.is_a?(Clip) && @key
          Keyed.moved_into(other, @key)
        end
        private :keyed_operand

        # Joining and stacking clips written in other keys (prepended to
        # Clip): the other clip moves into this one's key first (see
        # .moved_into), so both parts sound as they did on their own.
        module Operands
          # Plays this clip and then +other+.
          def |(other)
            super(keyed_operand(other))
          end

          # Plays this clip and +other+ together.
          def &(other)
            super(keyed_operand(other))
          end
        end

        private

        def key!(key)
          @key = key
        end

        # Methods never wrapped by .carry!.
        SKIP = [:key, :named, :name, :each, :events, :rows, :[], :steps, :source, :lineage, :edges, :edge_horizon, :pregenerate, :rhythm].freeze

        # Makes every public method of +klass+ returning a Clip keep this
        # clip's key (unless the result has its own), like Clocked.
        def self.carry!(klass)
          names = klass.public_instance_methods - Object.public_instance_methods - Enumerable.public_instance_methods - SKIP
          names = names.reject { |n| n.end_with?('?', '=', '!') || n.start_with?('to_') }
          mod = Module.new
          names.each do |n|
            mod.module_eval <<~RUBY, __FILE__, __LINE__ + 1
              def #{n}(...)
                r = super
                return r if @key.nil? || r.equal?(self) || !r.is_a?(Clip) || !Keyed.key_of(r).nil?
                r.dup.tap { |d| d.send(:key!, @key) }
              end
            RUBY
          end
          klass.prepend(mod)
        end

        # The key +clip+ is written in (a WrittenKey or nil), read without
        # calling #key: render paths (MIDI::ClipSource) and other library
        # code read it here, so the recipe recorder never sees a DSL call
        # (Clip#key is recorded) and nothing allocates.
        def self.key_of(clip)
          clip.instance_variable_get(:@key)
        end

        # The key a clip made now is written in when none is given: the
        # session key's root (no mode, so only the root moves) at the
        # current position, or at timeline position +pos+ (planned key
        # changes counted), or the default of a .implying block (documents:
        # C for new ones, nil for older ones; GraphIO::Loader).
        def self.implied(pos = nil)
          if (given = Thread.current[:mb_implied_key])
            return given[0]
          end

          pos ||= Session.existing&.now || Sequence.current_transport.position
          k = Generative::KeyFollow.key_at(pos)
          WrittenKey.new(root: k.root, spelling: k.spelling)
        end

        # Runs the block with clips made without a key written in +key+ (a
        # WrittenKey or nil) instead of the session key's root.
        def self.implying(key)
          prev = Thread.current[:mb_implied_key]
          Thread.current[:mb_implied_key] = [key].freeze
          yield
        ensure
          Thread.current[:mb_implied_key] = prev
        end

        # Inside a .implying block, writes clips made from here on in +key+
        # (a template's key line; Genre::Builder#key); nothing outside one.
        def self.imply!(key)
          Thread.current[:mb_implied_key] = [key].freeze if Thread.current[:mb_implied_key]
        end

        # The written key a new clip of +events+ takes for +given+ (a
        # key: argument, or UNSET): +given+ as WrittenKey.of reads it; when
        # unset, the implied key (.implied) if the clip is tonal (.tonal?),
        # else nil.
        def self.for(events, given = UNSET)
          return nil if given.nil?
          return WrittenKey.of(given) unless given.equal?(UNSET)
          tonal?(events) ? implied : nil
        end

        # True if +events+ play notes that a key moves: at least one, and
        # every value a note (an Integer 12..127 as Event.note_value? reads
        # them, or a fractional note number in that range).  Clips of
        # offsets (seq(0, 7, 12)), controller values (seq(800, 1200)),
        # frequencies (440.hz), or drum names are atonal.
        def self.tonal?(events)
          return false if events.empty?
          events.all? { |e|
            v = e.value
            v.is_a?(Integer) ? Event.note_value?(v) : v.is_a?(Float) && v >= 12 && v <= 127
          }
        end
      end
    end
  end
end

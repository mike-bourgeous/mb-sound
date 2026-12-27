module MB
  module Sound
    module GraphIO
      # Brings saved documents (`.mbg.rb`) and library files of older formats to
      # this mb-sound's form, and compares how both sound
      # (bin/convert_saved.rb).
      #
      # A document of one graph or rack from format 17 on keeps its text, with
      # what later formats changed written out (Library::Source::DocumentText):
      # its comments, order, and spelling stay.  So does a set from format 46
      # on, if it sounds the same so.  Other sets, and older graphs, are loaded
      # and saved again: a set's names of numbers, and what a library sound on a
      # track meant, depend on what it builds.
      class Converter
        # (:exactly is the text with levels to eight decimals, where a step of a bit
        # crusher after a reverb turns on less than four say.)

        # The first format that converts as text, of each kind.
        TEXT_FROM = { graph: 17, rack: 17, set: 46 }.freeze

        # +path+, what it is (:graph, :rack, :set, :library), its format then,
        # its text now (+converted+), and how the two sound apart: +apart+ in
        # dB below the old one's peak (-Infinity for the same samples; nil when
        # not compared, or silent here) or +problem+, why it isn't converted.  +steady+: whether
        # it reads the same however often it is loaded and saved (nil: not asked).
        Result = Data.define(:path, :kind, :format, :converted, :apart, :steady, :problem) do
          def changed? = !converted.nil?
          def same? = apart == -Float::INFINITY
        end

        # Notes for inputs of notes, as [start, length, note] in beats: a line,
        # then each note that a kit may have a sound on.
        NOTES = ([[0, 0.3, 36], [0.25, 0.3, 38], [0.5, 0.2, 42], [0.5, 0.9, 48], [1.0, 0.45, 55], [1.45, 0.5, 60], [2.0, 1.0, 64], [2.5, 0.75, 67]] +
                 (35..59).map { |n| [3 + (n - 35) * 0.2, 0.15, n] }).freeze

        BLOCK = 800
        RATE = 48_000

        # What +text+ is and its format: [:graph, 17], [:library, 4], or nil
        # for a file that doesn't say.
        def self.kind_of(text)
          code = text.each_line.lazy.map(&:strip).reject { |l| l.empty? || l.start_with?('#') }.first.to_s
          return [:library, $1.to_i] if code =~ /\Alibrary\s+(\d+)/
          return nil unless code =~ /\Agraph[\s(]\s*(\d+)/
          format = $1.to_i
          head = text[/^\s*graph\b.*?(?=^[^\s#])/m] || text
          [head.match?(/\bkind: :set\b/) ? :set : head.match?(/\brack: :/) ? :rack : :graph, format]
        end

        # Whether +text+ is in an older form than this mb-sound writes: of an
        # older format, or with its reverbs' levels said on its `graph` line.
        def self.old?(text)
          kind, format = kind_of(text)
          return false if kind.nil?
          format < (kind == :library ? Library::FORMAT : FORMAT) || (kind != :library && text.match?(/^\s*(graph\b.*)?\breverbs: /))
        end

        # +seconds+ of each document (and of each scene of a set) are compared;
        # 0 compares nothing.  +apart+: a document further apart than that (dB)
        # as text is tried in finer numbers, then saved again.
        def initialize(seconds: 4, apart: -80)
          @seconds = seconds
          @apart = apart
        end

        # Converts the text of +path+ (nothing is written).
        def convert(path)
          text = File.read(path)
          kind, format = self.class.kind_of(text)
          return Result.new(path: path, kind: kind, format: format, converted: nil, apart: nil, steady: nil, problem: nil) unless self.class.old?(text)

          if kind == :library
            now = Library::FileLoader.upgrade(text, format)
            return Result.new(path: path, kind: kind, format: format, converted: now, apart: nil, steady: true, problem: nil)
          end

          now = apart = nil
          # (a set that names the sounds with older reverbs: only its loader knows them)
          ways = format < TEXT_FROM[kind] || text.match?(/\breverbs: \{/) ? %i[resaved] : %i[retold exactly resaved]
          ways.each do |way|
            other = case way
                    when :retold then retold(text)
                    when :exactly then GraphNode::Reverb::OldLevels.with_digits(8) { retold(text) }
                    else resaved(text, path)
                    end
            how_far = compare(text, other, path) if @seconds > 0
            now, apart = other, how_far if now.nil? || (how_far || 0) < (apart || 0)
            break if how_far.nil? || apart <= @apart
          rescue StandardError
            raise if now.nil?
          end
          steady = steady?(now, path)
          Result.new(path: path, kind: kind, format: format, converted: now, apart: apart, steady: steady, problem: nil)
        rescue StandardError => e
          Result.new(path: path, kind: kind, format: format, converted: nil, apart: nil, steady: nil, problem: "#{e.class}: #{e.message.lines.first&.chomp}")
        end

        # How far +now+ sounds from +was+ (texts), both beside +path+'s files:
        # the largest difference in dB below the peak of +was+, nil where both
        # are silent.
        def compare(was, now, path)
          a, b = [was, now].map { |t| sound_of(t, path) }
          raise ArgumentError, "has #{a.length} channels, and #{b.length} converted" unless a.length == b.length
          return (a.all? { |c| c.abs.max == 0 } ? nil : -Float::INFINITY) if a == b
          peak = a.map { |c| c.abs.max }.max
          diff = a.zip(b).map { |x, y| (x - y).abs.max }.max
          20 * Math.log10(diff / [peak, 1e-9].max)
        end

        # The samples of document +text+, an array of channels: a graph played
        # by NOTES and by saws, a set with every track playing, then each of
        # its scenes.
        def sound_of(text, path)
          kind, = self.class.kind_of(text)
          fresh do |session|
            next set_sound(text, path, session) if kind == :set
            dir = File.dirname(File.expand_path(path))
            doc = GraphIO.parse(text)
            graph = GraphIO.load(text, inputs: doc.inputs.to_h { |n| [n, input(doc.input_types[n])] }, base_dir: dir)
            outs = graph.respond_to?(:outputs) ? graph.outputs : Array(graph)
            samples(@seconds) { outs.map { |o| o.sample(BLOCK) } }
          end
        end

        private

        # Runs the block with a Session of its own that plays into nothing, the
        # timeline and the random draws at their start.
        def fresh
          MB::Sound.rewind
          session = Session.new(output: NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: BLOCK, channels: 2, raise_errors: true)
          MB::Sound.with_seed(1) { Session.with_context(session: session) { yield session } }
        ensure
          session&.close
        end

        def set_sound(text, path, session)
          GraphIO.load(text, session: session, base_dir: File.dirname(File.expand_path(path)))
          set = session.arrangement
          # (one without a clip of its own waits for a scene)
          set.tracks.each_key do |n|
            MB::Sound.bg(n)
          rescue ArgumentError
            nil
          end
          parts = [samples(@seconds) { session.process_buffer }]
          set.scenes.each_key do |name|
            MB::Sound.go(name)
            parts << samples(@seconds) { session.process_buffer }
          end
          parts.transpose.map { |c| Numo::SFloat.hstack(c) }
        end

        # +seconds+ of what the block gives a block at a time, each channel
        # filled up with silence where it ends.
        def samples(seconds)
          Array.new((seconds * RATE / BLOCK).ceil) {
            yield.map { |b|
              out = Numo::SFloat.zeros(BLOCK)
              out[0...b.length] = b.is_a?(Numo::SComplex) || b.is_a?(Numo::DComplex) ? b.real : b if b && b.length > 0
              out
            }
          }.transpose.map { |c| Numo::SFloat.hstack(c) }
        end

        def input(type)
          case type
          when :notes
            rows = NOTES.map { |at, len, note| [at.rationalize(1/1000r) / 4, len.rationalize(1/1000r) / 4, note, 0.8] }
            MB::Sound.events(*rows, length: 2r, loop: true)
          when :control then 0.5.constant
          else 110.hz.saw.at(0.2) + 0.5.hz.lfo.at(0..0.1) * 331.hz.saw
          end
        end

        # +text+ with what changed since its format written out, and today's
        # number on its `graph` line.
        def retold(text)
          now = Library::Source::DocumentText.current(text)
          now = now.sub(/^(\s*graph[\s(]\s*)\d+/) { "#{$1}#{FORMAT}" }
          now.sub(/,\s*reverbs: \d+(?=\n|, |\))/, '')
        end

        # Document +text+ as this mb-sound saves it once loaded, its own name
        # and `saved:` kept.
        def resaved(text, path)
          dir = File.dirname(File.expand_path(path))
          fresh do |session|
            raise ArgumentError, 'is a bundle: load it and save it by name' if dir.end_with?('.mbg')
            quiet = text.lines.grep(/^# LEFT OUT: /)
            raise ArgumentError, "was saved without a track (#{quiet[0].chomp})" unless quiet.empty?
            kind, = self.class.kind_of(text)
            doc = GraphIO.parse(text)
            meta = doc.meta.to_h.slice(:saved, :mb_sound)
            graph = if kind == :set
                      GraphIO.load(text, session: session, base_dir: dir)
                      session.arrangement
                    else
                      GraphIO.load(text, inputs: doc.inputs.to_h { |n| [n, input(doc.input_types[n])] }, base_dir: dir)
                    end
            GraphIO.dump(graph, name: doc.name)
              .sub(/saved: "[^"]*"/) { meta[:saved] ? "saved: #{meta[:saved].to_s.inspect}" : $& }
          end
        end

        # Whether +text+ once loaded and saved reads the same loaded and saved
        # again; nil for a bundle, whose files a text alone doesn't have.
        def steady?(text, path)
          return nil if File.dirname(File.expand_path(path)).end_with?('.mbg')
          again = resaved(text, path)
          code(again) == code(resaved(again, path))
        end

        # The lines of a document without its `graph` line's times.
        def code(text) = text.gsub(/(saved|mb_sound): "[^"]*",?/, '')
      end
    end
  end
end

require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'

module MB
  module Sound
    module GraphIO
      # Brings saved documents (`.mbg.rb`) and library files of older formats to
      # today's (bin/convert_saved.rb), and says how far each sounds from what it
      # was: the old text played by the last mb-sound that reads it, the new one
      # by this one.
      #
      # A file goes to formats Step::FIRST by the converter that mb-sound had
      # when it last read them all (LAST_READER, in a checkout of its own:
      # Reader), and from there by each Step.
      class Converter
        # +path+, what it is (:graph, :rack, :set, :library), its format, its
        # text now (+converted+), and how the two sound apart: +apart+ in dB
        # below the old one's peak (-Infinity for the same samples; nil when not
        # compared, or silent) or +problem+, why it has none.
        Result = Data.define(:path, :kind, :format, :converted, :apart, :problem) do
          def changed? = !converted.nil?
          def same? = apart == -Float::INFINITY
        end

        # An mb-sound of commit +commit+ that reads older files: checked out and
        # compiled below +tmp+ the first time (a minute or two), or +dir+ as it is.
        class Reader
          ROOT = File.expand_path('../../../..', __dir__)

          # Run there: the job is a JSON file; what it answers is another.
          # (Its converter plays a text by #sound_of, as this one does.)
          SCRIPT = <<~'RUBY'.freeze
            require 'json'
            require 'mb/sound'
            require 'mb/sound/graph_io/converter'
            job = JSON.parse(File.read(ARGV[0]), symbolize_names: true)
            c = MB::Sound::GraphIO::Converter.new(**job[:options])
            said = job[:files].each_with_index.map do |path, i|
              if job[:do] == 'convert'
                r = c.convert(path)
                # (what its `graph` line said that a save there doesn't: a fit's `tuned:`)
                heads = r.converted && r.kind != :library ? [File.read(path), r.converted].map { |x| MB::Sound::GraphIO.parse(x).header } : [{}, {}]
                { converted: r.converted, problem: r.problem, lost: heads[0].except(*heads[1].keys).select { |k, v| k != :reverbs && (v.is_a?(String) || v.is_a?(Numeric)) } }
              else
                sound = c.sound_of(File.read(path), path)
                sound.each_with_index { |s, ch| File.binwrite("#{ARGV[1]}.#{i}.#{ch}", s.to_binary) }
                { channels: sound.length }
              end
            rescue StandardError => e
              { problem: "#{e.class}: #{e.message.lines.first&.chomp}" }
            end
            File.write(ARGV[1], JSON.generate(said))
          RUBY

          def initialize(commit, tmp: nil, dir: nil)
            @commit = commit
            @tmp = tmp || MB::Sound::Internal.checkout_tmp_override || File.join(ROOT, 'tmp')
            @dir = dir
          end

          # Its folder, made if it isn't there.
          def dir
            @dir ||= File.join(@tmp, "reader-#{@commit}").tap { |d| make(d) unless File.file?(File.join(d, 'compiled')) }
          end

          # The files' texts by its own converter: { converted:, problem:, lost: }
          # each (+lost+: what is missing of the `graph` line).
          def convert(files, **options) = run('convert', files, options)

          # The files as it plays them: arrays of channels, or why not (a
          # String), each.
          def sounds(files, seconds:)
            run('play', files, { seconds: seconds }) { |said, out|
              said.each_with_index.map { |s, i| s[:problem] || Array.new(s[:channels]) { |ch| Numo::SFloat.from_binary(File.binread("#{out}.#{i}.#{ch}")) } }
            }
          end

          private

          def run(what, files, options)
            Dir.mktmpdir do |tmp|
              job, out = File.join(tmp, 'job'), File.join(tmp, 'out')
              File.write(job, JSON.generate({ do: what, files: files.map { |f| File.expand_path(f) }, options: options }))
              said, status = here('ruby', '-Ilib', '-e', SCRIPT, job, out)
              raise "mb-sound #{@commit} stopped: #{said.lines.last(3).join.chomp}" unless status.success?
              answer = JSON.parse(File.read(out), symbolize_names: true)
              block_given? ? yield(answer, out) : answer
            end
          end

          def here(*command, in_dir: dir)
            Bundler.with_unbundled_env { Open3.capture2e({ 'BUNDLE_GEMFILE' => File.join(in_dir, 'Gemfile') }, 'bundle', 'exec', *command, chdir: in_dir) }
          end

          def make(to)
            unless system('git', '-C', ROOT, 'cat-file', '-e', "#{@commit}^{commit}", out: File::NULL, err: File::NULL)
              raise LoadError.new("This mb-sound has no git history with commit #{@commit}, which reads older files: run it from a checkout")
            end
            $stderr.puts "Making the mb-sound of #{@commit} in #{to} (once; a minute or two)"
            FileUtils.rm_rf(to)
            FileUtils.mkdir_p(File.dirname(to))
            got = system('git', 'clone', '-q', '--shared', '--no-checkout', ROOT, to) && system('git', '-C', to, 'checkout', '-q', @commit)
            said, status = here('rake', '-f', 'Rakefile', 'compile', in_dir: to) if got
            File.write("#{to}.log", said.to_s)
            raise LoadError.new("Couldn't make it: see #{to}.log") unless status&.success?
            FileUtils.touch(File.join(to, 'compiled'))
          end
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

        # Whether +text+ is of an older format, or has its reverbs' levels said
        # on its `graph` line (2026-12-25 to 27).
        def self.old?(text)
          kind, format = kind_of(text)
          !kind.nil? && (format < Step.current(kind) || marked?(kind, text))
        end

        # The commit that reads +text+.
        def self.reader_of(text) = before_steps?(text) ? LAST_READER : Step.reader(*kind_of(text))

        # Whether +text+ needs LAST_READER's converter before any Step.
        def self.before_steps?(text)
          kind, format = kind_of(text)
          format < Step.first(kind) || marked?(kind, text)
        end

        def self.marked?(kind, text) = kind != :library && text.match?(/^\s*(graph\b.*)?\breverbs: /)
        private_class_method :marked?

        # +seconds+ of each document (and of each scene of a set) are compared;
        # 0 compares nothing.  +apart+: how far (dB) LAST_READER's converter may
        # go before it tries another way.  +readers+ gives the Reader of a commit.
        def initialize(seconds: 4, apart: -80, readers: nil)
          @seconds = seconds
          @apart = apart
          @readers = readers || Hash.new { |h, commit| h[commit] = Reader.new(commit) }
        end

        # A Result for each of the files +paths+, in their order (nothing is
        # written).
        def convert(paths)
          texts = paths.to_h { |p| [p, File.read(p)] }
          now = {}
          texts.keys.select { |p| self.class.old?(texts[p]) }.group_by { |p| self.class.reader_of(texts[p]) }.each do |commit, files|
            convert_group(@readers[commit], files, texts) { |r| now[r.path] = r }
          end
          paths.map { |p|
            kind, format = self.class.kind_of(texts[p])
            now[p] || Result.new(path: p, kind: kind, format: format, converted: nil, apart: nil, problem: nil)
          }
        end

        # The samples of document +text+, an array of channels: a graph played
        # by NOTES and by saws, a set with every track playing, then each of
        # its scenes.  +path+: whose files it reads.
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

        # Yields the Results of +files+, all read by +reader+.
        def convert_group(reader, files, texts)
          first = files.select { |f| self.class.before_steps?(texts[f]) }
          said = first.empty? ? {} : first.zip(reader.convert(first, seconds: @seconds, apart: @apart)).to_h
          played = files.reject { |f| self.class.kind_of(texts[f])[0] == :library || said.dig(f, :problem) }
          was = @seconds > 0 && played.any? ? played.zip(reader.sounds(played, seconds: @seconds)).to_h : {}

          files.each do |f|
            kind, format = self.class.kind_of(texts[f])
            result = Result.new(path: f, kind: kind, format: format, converted: nil, apart: nil, problem: said.dig(f, :problem))
            next yield(result) if result.problem
            before = said[f] ? with_head(said[f][:converted], texts[f], said[f][:lost]) : texts[f]
            text = Step.bring(before, kind, said[f] ? Step.first(kind) : format)
            yield check(result.with(converted: text), was[f])
          end
        end

        # +text+, a document saved again, with what the file +was+ said above its
        # `graph` line, and what the line said (+lost+: { tuned: '2026-...' }).
        def with_head(text, was, lost)
          call = Prism.parse(text).value.statements.body.find { |n| n.is_a?(Prism::CallNode) && n.name == :graph } or return text
          top = ->(t) { t.lines.take_while { |l| l.strip.empty? || l.start_with?('#') } }
          notes = top.(was).reject { |l| l.strip.empty? } - top.(text)
          bytes = text.b
          bytes.insert(call.arguments.location.end_offset, lost.map { |k, v| ",\n  #{k}: #{v.inspect}" }.join.b)
          bytes.insert(call.location.start_offset, notes.join.b)
          bytes.force_encoding(text.encoding)
        end

        # +result+ with how its text sounds beside +was+, once this mb-sound has
        # loaded it; without a text where it can't.
        def check(result, was)
          if result.kind == :library
            Library::FileLoader.new(result.converted, path: result.path).entries(Library::Shelf.new(name: :project, dir: File.dirname(result.path), label: 'converted'))
            return result
          end
          return result.with(converted: nil, problem: "didn't play before: #{was}") if was.is_a?(String)
          now = sound_of(result.converted, result.path)
          result.with(apart: was && apart(was, now))
        rescue StandardError => e
          result.with(converted: nil, problem: "today's mb-sound doesn't load it: #{e.message.lines.first&.chomp}")
        end

        # How far +now+ is from +was+ (arrays of channels): the largest
        # difference in dB below the peak of +was+, nil where both are silent.
        def apart(was, now)
          raise ArgumentError, "it has #{was.length} channels, and #{now.length} converted" unless was.length == now.length
          return (was.all? { |c| c.abs.max == 0 } ? nil : -Float::INFINITY) if was == now
          peak = was.map { |c| c.abs.max }.max
          diff = was.zip(now).map { |x, y| (x - y).abs.max }.max
          20 * Math.log10(diff / [peak, 1e-9].max)
        end

        # Runs the block with a Session of its own that plays into nothing, the
        # timeline and the random draws at their start.
        def fresh
          MB::Sound.rewind
          session = Session.new(output: NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: BLOCK, channels: 2, raise_errors: true,
                                transport: Sequence::Transport.new)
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
      end
    end
  end
end

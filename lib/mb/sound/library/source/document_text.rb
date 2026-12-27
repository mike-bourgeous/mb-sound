module MB
  module Sound
    module Library
      module Source
        # A graph document (`presets/x.mbg.rb`, or one of yours) as the
        # inside of a track's block or an fx: documents are Ruby already, so
        # its text prints as written, comments too, with the header's
        # `param` lines as variables.  An older document's calls say what they
        # meant then (`.legato` was `.legato(:touching)`), since the printed
        # line has no format to say so.
        module DocumentText
          module_function

          def parts(entry)
            path = Source.document_path(entry)
            text = current(File.read(path))
            result = Prism.parse(text)
            header, body = result.value.statements.body.partition { |s| s.is_a?(Prism::CallNode) && s.receiver.nil? && GraphIO::Document::HEADER.include?(s.name) }
            raise ArgumentError, "#{entry.head_path} has no graph to write out (#{path})" if body.empty?

            inputs = header.find { |s| s.name == :inputs }&.arguments&.arguments.to_a.flat_map { |a|
              a.is_a?(Prism::KeywordHashNode) ? a.elements.map { |e| e.key.unescaped } : [a.unescaped]
            }
            declared = header.select { |s| %i[param knob].include?(s.name) }.map { |s| s.arguments.arguments.first.unescaped.to_sym }
            params = entry.params
            others = header.map(&:name) & %i[slot clock]
            notes = []
            notes << "it also takes #{inputs.drop(1).join(', ')}, which a track has no line for" if inputs.length > 1
            notes << "its #{others.join(' and ')} lines aren't written out" unless others.empty?

            from = header.map { |s| s.location.end_offset }.max || 0
            code = text.byteslice(from..).sub(/\A[ \t]*(?:;|#[^\n]*)?/, '').sub(/\A(?:[ \t]*\n)+/, '').strip
            Parts.new(
              params: declared.filter_map { |n| params[n] && Source.param_line(params[n]) },
              body: files(code, File.dirname(path)).lines(chomp: true), input: inputs.first || (entry.kind == :effect ? 'sig' : 'midi'), notes: notes
            )
          end

          # The document format that made each change that FileLoader.upgrade
          # makes from a library format on ({ change => library format }).
          CHANGES = { tween_one_shot: 2, voice_ends: 3, sf2_dc: 4, drive_after_filter: 7, spectral_shimmer: 8, touching_strikes: 9, even_reverbs: 10, echoes_keep_dry: 11 }.freeze

          # Document text +text+ with what later formats changed written out.
          def current(text)
            format = text[/^\s*graph[\s(]\s*(\d+)/, 1]&.to_i or return text
            # (a newer one whose `graph` line says its reverbs are older ones)
            old = text[/^(?:\s*graph\b.*,|) *reverbs: (\d+)$/, 1]&.to_i
            current_code(text, format, old_reverbs: !old.nil? && !GraphIO.since?(old, :even_reverbs))
          end

          # +text+, code of a document of +format+, with what later formats
          # changed written out.  +old_reverbs+: its reverbs are from before
          # format 50 though it isn't.
          def current_code(text, format, old_reverbs: false)
            _, first = CHANGES.find { |change, _| !GraphIO.since?(format, change) }
            version = first ? first - 1 : Library::FORMAT
            FileLoader.upgrade(text, version, old_reverbs: version < CHANGES[:even_reverbs] || old_reverbs, old_samples: !GraphIO.since?(format, :sample_release))
          end

          # A library file's `instrument :x do |midi| ... end` or `chain :x
          # do |sig| ... end`: the block's inside, as written (in the current
          # format's words).
          def statement(entry)
            source = FileLoader.current_source(entry)
            call = Prism.parse(source).value.statements.body.last
            block = call.block if call.is_a?(Prism::CallNode)
            raise ArgumentError, "#{entry.head_path} has no block to write out (#{entry.location})" unless block.is_a?(Prism::BlockNode) && block.body

            before = source.byteslice(0, call.location.start_offset).lines(chomp: true) # (the file's variables it reads)
            names = block.parameters.is_a?(Prism::BlockParametersNode) ? block.parameters.parameters : nil
            inside = source.byteslice(block.opening_loc.end_offset...block.closing_loc.start_offset)
            inside = inside.sub(/\A\s*\|[^|]*\|/, '') if names
            lines = inside.lines(chomp: true).drop_while { |l| l.strip.empty? }.reverse.drop_while { |l| l.strip.empty? }.reverse
            indent = lines.reject { |l| l.strip.empty? }.map { |l| l[/\A */].length }.min.to_i
            Parts.new(
              body: before.reject { |l| l.strip.empty? } + lines.map { |l| l[indent..].to_s },
              input: names&.requireds&.first&.name&.to_s || 'it',
              notes: names && names.keywords.any? ? ["it also takes #{names.keywords.map(&:name).join(', ')}, which a track has no line for"] : []
            )
          end

          # The bundle's own files by .file_code.
          def files(code, dir)
            code.gsub(%r{(["'])(assets/[^"']+)\1}) { File.file?(File.join(dir, $2)) ? file_code(File.join(dir, $2)) : $& }
          end

          # File +path+ as code: one of the library's from where the
          # library is installed, so the pasted code reads it on another
          # machine too; any other by its full path.
          def file_code(path)
            root = "#{GraphIO.library_presets_dir}/"
            return path.inspect unless path.start_with?(root)
            "\"\#{MB::Sound::GraphIO.library_presets_dir}/#{path.delete_prefix(root).inspect[1..]}"
          end
        end
      end
    end
  end
end

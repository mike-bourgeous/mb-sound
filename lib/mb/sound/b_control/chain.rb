module MB
  module Sound
    module BControl
      # A chain of BCL lines as the unit sent it (or as it will be sent):
      # each Line keeps its header bytes and index, so bytes -> Chain ->
      # bytes is exact (#to_sysex).  #text is the BCL, one line each.
      #
      #     chain = BControl::Chain.from_messages(sysex.load('x.syx').messages)
      #     puts chain.text
      #     BControl::Chain.parse("$rev F1\n$preset\n  .name 'x'\n$end").to_sysex
      class Chain
        attr_reader :lines

        # A Chain from BCL line messages (Arrays of bytes, binary Strings,
        # or MIDI::SysEx::Messages); other messages are skipped.
        def self.from_messages(list)
          lines = list.filter_map do |m|
            bytes = m.respond_to?(:to_a) && !m.is_a?(String) ? m.to_a : m.bytes
            BControl.line(bytes)
          end
          raise ArgumentError, 'No BCL lines (B-Control SysEx text) in these messages' if lines.empty?

          new(lines)
        end

        # A Chain from BCL +text+ (one statement a line; blank lines and
        # comments after ';' kept as sent), indexes from 0, with the
        # +device+ and +model+ header bytes (any unit by default).
        def self.parse(text, device: ANY, model: ANY)
          rows = text.to_s.split(/\r?\n/)
          new(rows.each_with_index.map { |t, i| Line.new(device: device, model: model, index: i, text: t) })
        end

        def initialize(lines)
          @lines = lines.freeze
        end

        # The BCL text, one line each (ending in a newline).
        def text = @lines.map { |l| "#{l.text}\n" }.join
        alias to_bcl text

        # The lines' texts.
        def texts = @lines.map(&:text)

        # The bytes of every line message (a binary String), exactly as
        # read: header bytes and indexes kept.
        def to_sysex = @lines.map { |l| l.to_a.pack('C*') }.join

        # The model the chain is for: BCF2000 or BCR2000 (by its $rev
        # letter, else its header byte), or 'B-Control'.
        def model_name
          rev = texts.find { |t| t.lstrip.start_with?('$rev') }
          case rev&.split&.[](1)&.[](0)
          when 'F' then 'BCF2000'
          when 'R' then 'BCR2000'
          else MODELS[@lines.first.model] == 'any model' ? 'B-Control' : MODELS[@lines.first.model]
          end
        end

        # True if the chain has a $preset section.
        def preset? = texts.any? { |t| t.strip.split(';').first&.strip == '$preset' }

        # True if the chain has a $global section.
        def global? = texts.any? { |t| t.strip.start_with?('$global') }

        def to_s = "#<BControl::Chain #{model_name}, #{@lines.length} lines>"
        alias inspect to_s
        def pretty_print(q) = q.text(text)
      end
    end
  end
end

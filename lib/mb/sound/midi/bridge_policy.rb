module MB
  module Sound
    module MIDI
      module Bridge
        # The bridge host's rules for what reaches the device (the
        # maintainer, 2026-12-12: "no touching the firmware upgrade
        # interface or any sysex messages not explicitly allowed"),
        # checked where the device is plugged in, so nothing on the other
        # side of the link can get around them.  Each message gets a class;
        # a class passes by default, needs flags given when the host
        # started (`midi_bridge.rb --allow upload,store PORT`), or never
        # passes:
        #
        #     channel   notes, controllers, pressure, bends      pass
        #     identity  the universal identity request          pass
        #     read      a device's read-only requests           pass
        #     upload    into the device's working memory        --allow upload
        #     store     into its memory slots                   --allow upload,store
        #     recall    loading a stored preset                 --allow upload,recall
        #     global    the device's global settings            --allow upload,global
        #     select    choosing a preset (SysEx)               --allow select
        #     program   program changes (can select presets)    --allow select
        #     system    system common and real-time messages    --allow system
        #     other     a reader's messages no rule names       --allow hex:PREFIX
        #     unknown   SysEx no reader knows                   --allow hex:PREFIX
        #     firmware  firmware commands                       never
        #     malformed not one whole MIDI message              never
        #
        # SysEx classes come from the device's reader (MIDI::SysEx.classify,
        # a reader's +classify+; BControl.classify for B-Control units), so
        # another device brings its own.  A hex prefix (hex:F04310, at
        # least F0 and a manufacturer byte) allows the other and unknown
        # SysEx messages starting with it, never a class with its own flag,
        # never firmware.  Once a line of a chain (a dump sent as several
        # messages, MIDI::SysEx.chain_kind) is refused, the rest of that
        # chain is refused too, so a device never gets half a chain's
        # meaning.
        class Policy
          # Classes and the flags they need: [] passes, false never does,
          # :hex needs a hex prefix.
          RULES = {
            channel: [], identity: [], read: [],
            upload: %w[upload], store: %w[upload store], recall: %w[upload recall], global: %w[upload global],
            select: %w[select], program: %w[select], system: %w[system],
            other: :hex, unknown: :hex,
            firmware: false, malformed: false,
          }.freeze

          # The flags --allow takes (besides hex:PREFIX).
          FLAGS = %w[upload store recall global select system].freeze

          # What the classes are, for refusals and the host's help.
          WHAT = {
            upload: 'uploading into the working preset', store: 'storing into memory', recall: 'recalling a stored preset',
            global: 'changing global settings', select: 'selecting a preset', program: 'program changes (they can select presets)',
            system: 'system messages', other: 'SysEx no rule names', unknown: 'SysEx no reader knows',
          }.freeze

          # A check's answer: +ok+, the message's +klass+ (a Symbol), and
          # the +reason+ for a refusal.
          Verdict = Data.define(:ok, :klass, :reason)

          attr_reader :flags, :prefixes

          # +allow+: flags and hex:PREFIX words (an Array, or a String of
          # them separated by commas or spaces).
          def initialize(allow = [])
            words = (allow.is_a?(String) ? allow.split(/[\s,]+/) : Array(allow).map(&:to_s)).reject(&:empty?)
            @flags = []
            @prefixes = []
            words.each do |w|
              if (m = w.match(/\Ahex:(.*)\z/i))
                @prefixes << prefix(m[1])
              elsif FLAGS.include?(w.downcase)
                @flags << w.downcase
              elsif %w[firmware all everything any sysex].include?(w.downcase)
                raise ArgumentError, "--allow #{w}: the bridge has no flag that allows #{w == 'firmware' ? 'firmware messages' : 'everything'} (flags: #{FLAGS.join(', ')}, hex:PREFIX)"
              else
                guess = FLAGS.min_by { |f| DidYouMean::Levenshtein.distance(f, w.downcase) }
                raise ArgumentError, "--allow #{w}: no such flag (flags: #{FLAGS.join(', ')}, hex:PREFIX; did you mean #{guess}?)"
              end
            end
            @flags.uniq!
            @state = {}
            @poison = nil
          end

          # The words this policy was made from (for the link's header).
          def allow = @flags + @prefixes.map { |p| "hex:#{p.map { |b| format('%02X', b) }.join}" }

          # The class of +bytes+ (Integers; see the class comment).  Keeps
          # a chain's state (call it once per message, in order).
          def classify(bytes)
            return :malformed if Bridge.malformed(bytes)

            st = bytes[0]
            return st & 0xF0 == 0xC0 ? :program : :channel if st < 0xF0
            return :system unless st == 0xF0

            SysEx.classify(bytes, @state)
          end

          # Checks one message (Integers or a binary String) and returns a
          # Verdict.
          def check(bytes)
            bytes = bytes.bytes if bytes.is_a?(String)
            klass = classify(bytes)
            chain = klass == :malformed || bytes[0] != 0xF0 ? nil : (SysEx.chain_kind(bytes) rescue nil)
            @poison = nil if chain == :start

            reason = refusal(klass, bytes)
            if reason.nil? && @poison && [:part, :end].include?(chain)
              reason = "the rest of a chain after a refused line (#{@poison})"
            end
            if reason
              @poison ||= reason if [:start, :part].include?(chain)
              return Verdict.new(ok: false, klass: klass, reason: reason)
            end

            Verdict.new(ok: true, klass: klass, reason: nil)
          end

          # Why +klass+ (for +bytes+) is refused under these flags, or nil.
          def refusal(klass, bytes)
            rule = RULES.fetch(klass)
            case rule
            when false
              if klass == :firmware
                'firmware messages are never sent (no flag allows them)'
              else
                "#{Bridge.malformed(bytes)}: only whole MIDI messages are sent"
              end
            when :hex
              return nil if @prefixes.any? { |p| bytes[0, p.length] == p }

              head = bytes[0, [bytes.length - 1, 8].min].map { |b| format('%02X', b) }.join
              "#{WHAT[klass]} (#{SysEx.manufacturer(bytes)}) is allowed only by its bytes: --allow hex:#{head[0, 8]} on the host (any longer prefix too)"
            else
              missing = rule - @flags
              return nil if missing.empty?

              "#{WHAT[klass]} needs --allow #{rule.join(',')} on the host"
            end
          end

          private

          def prefix(text)
            hex = text.delete(' :')
            raise ArgumentError, "--allow hex:#{text}: give bytes in hex, starting with F0 (hex:F04310)" unless hex.match?(/\A(?:[0-9a-fA-F]{2})+\z/)

            bytes = [hex].pack('H*').bytes
            raise ArgumentError, "--allow hex:#{text}: a prefix starts with F0 and at least a manufacturer byte (no prefix allows every SysEx message)" unless bytes[0] == 0xF0 && bytes.length >= 2
            raise ArgumentError, "--allow hex:#{text}: a prefix of SysEx data bytes (00-7F) after F0" if bytes[1..].any? { |b| b >= 0x80 }
            if bytes[1] == 0 && bytes.length < 4
              raise ArgumentError, "--allow hex:#{text}: an extended manufacturer ID (00 xx xx) needs all three bytes"
            end

            bytes
          end
        end
      end
    end
  end
end

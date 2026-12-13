module MB
  module Sound
    module BControl
      # A B-Control preset as BCL text you can read and change: the lines
      # of a preset dump (BControl::Chain) with its elements (faders,
      # encoders, buttons) and their MIDI assignments as Ruby values.  Edits
      # rewrite only the lines they change, so everything else (custom .tx
      # output, LEARN output, settings this class doesn't know) goes back
      # to the unit as it came.
      #
      #     p = sysex.device('BCF').request(:preset).preset
      #     p.fader(2)                 # fader 2: CC 2, channel 1, 0..127, absolute
      #     p.fader(2).nrpn = [1, 23]  # NRPN 151 (MSB 1, LSB 23)
      #     p.fader(2).bits = 14       # absolute/14, 0..16383
      #     puts p.to_bcl              # the text the unit gets
      #     dev.transmit p, store: 3   # send it, then store it in memory preset 3
      #
      # Element numbers (MIDI Implementation 1.2.9, sections 15, 17, 18):
      # encoders 1..32 on the BCF2000 (the push encoders' four groups of 8),
      # 1..56 on the BCR2000 (plus three rows of 8); buttons 1..64 (33..48
      # the two key rows, 49..52 the user keys); faders 1..9 on the BCF2000
      # (9 is the foot controller socket).
      class Preset
        # The element kinds and their number ranges by model letter.
        KINDS = {
          encoder: { 'F' => 1..32, 'R' => 1..56 },
          button: { 'F' => 1..64, 'R' => 1..64 },
          fader: { 'F' => 1..9, 'R' => nil },
        }.freeze

        # Output modes of encoders and faders (.easypar CC and NRPN), 7-bit
        # and 14-bit (/14).
        CONTINUOUS_MODES = %w[absolute relative-1 relative-2 relative-3 inc/dec
                              absolute/14 relative-1/14 relative-2/14 relative-3/14].freeze

        # Button modes (.easypar CC and NRPN).
        BUTTON_MODES = %w[toggleoff toggleon increment].freeze

        # What a new element's section holds after its .easypar, in the
        # order a BCF2000 writes them in its own preset dumps (seen in a
        # unit's dump, 2026-12-12; firmware 1.10): faders .showvalue,
        # .motor, .override, .keyoverride (no .default); encoders
        # .showvalue, .mode, .resolution, .default (the low end of the
        # range); buttons .showvalue, .default (Value2, the off value).
        # :default is filled in from the .easypar; fader 9 (the foot
        # controller socket) has no motor.
        NEW_SECTION = {
          fader: ['.showvalue on', '.motor on', '.override move', '.keyoverride off'],
          encoder: ['.showvalue on', '.mode 12dot', '.resolution 96 96 96 96', :default],
          button: ['.showvalue on', :default],
        }.freeze

        # Elements with a role besides their number (MIDI Implementation
        # sections 15 and 18): shown in Element#to_s.
        ROLES = {
          [:fader, 9] => 'foot controller', [:button, 61] => 'foot switch', [:button, 62] => 'foot switch 2 (BCR2000)',
        }.freeze

        attr_reader :rows, :chain

        # A Preset from a BControl::Chain (or BCL text, or the messages of
        # a dump).
        def initialize(source)
          @chain = case source
                   when Chain then source
                   when String then source.encoding == Encoding::BINARY ? Chain.from_messages(MIDI::SysEx.messages(source)) : Chain.parse(source)
                   else Chain.from_messages(MIDI::SysEx.messages(source))
                   end
          @rows = @chain.texts.dup
          @changed = false
        end

        # A Preset from BCL text (see Chain.parse).
        def self.parse(text, **header) = new(Chain.parse(text, **header))

        # The $preset statements a unit writes, in its order (MIDI
        # Implementation 13: the LEARN output, `.tx`, comes before .init).
        PRESET_STATEMENTS = %w[.name .snapshot .request .egroups .fkeys .lock .tx .init].freeze

        # A new preset with no elements, to build element by element: the
        # $preset section a unit sends for an empty preset (+name+, every
        # setting at its default, `.init` so the elements the unit had are
        # cleared), then $end.  +model+ :bcf or :bcr; the header bytes are
        # the model's and +device+ (any unit by default).
        #
        #     p = BControl::Preset.blank(name: 'mb-sound')
        #     p[:egroups] = 1
        #     p.fader(1).nrpn = [1, 1]
        #     p.fader(1).bits = 14
        def self.blank(model: :bcf, name: '', device: ANY)
          letter = model.to_s.downcase.include?('r') ? 'R' : 'F'
          raise ArgumentError, "B-Control models are :bcf and :bcr (got #{model.inspect})" unless %w[bcf bcr bcf2000 bcr2000 f r].include?(model.to_s.downcase)

          rows = ["$rev #{letter}1", '$preset', "  .name '#{' ' * 24}'", '  .snapshot off', '  .request off', '  .egroups 4',
                  '  .fkeys on', '  .lock off', '  .init', '$end']
          p = parse(rows.join("\n"), device: device, model: letter == 'R' ? 0x15 : 0x14)
          p.name = name unless name.to_s.empty?
          p
        end

        # True once a line was changed (then #to_sysex numbers the lines
        # from 0 again).
        def changed? = @changed

        # The model letter: 'F' (BCF2000) or 'R' (BCR2000), from $rev.
        def model_letter
          rev = @rows.find { |t| t.lstrip.start_with?('$rev') }
          rev&.split&.[](1)&.[](0) || (@chain.lines.first.model == 0x15 ? 'R' : 'F')
        end

        # BCF2000 or BCR2000.
        def model = model_letter == 'R' ? 'BCR2000' : 'BCF2000'

        # The preset's name (24 characters on the unit; trailing spaces
        # dropped).
        def name
          row = section_rows(:preset)&.find { |t| statement(t) == '.name' }
          row ? row[/'([^']*)'?/, 1].to_s.rstrip : ''
        end

        # Sets the name (at most 24 characters, ASCII, no apostrophes: the
        # unit misreads them).
        def name=(text)
          text = text.to_s
          raise ArgumentError, "B-Control preset names have at most 24 characters (got #{text.length})" if text.length > 24
          raise ArgumentError, "B-Control preset names can't hold an apostrophe (the unit misreads it)" if text.include?("'")
          raise ArgumentError, 'B-Control preset names are ASCII 32..127' unless text.bytes.all? { |b| b.between?(32, 127) }

          set_statement(:preset, nil, '.name', "'#{text.ljust(24)}'")
        end

        # The arguments of the $preset section's +statement+ (e.g.
        # :snapshot, :egroups, :fkeys, :lock) as a String, or nil.
        def [](key)
          row = section_rows(:preset)&.find { |t| statement(t) == ".#{key}" }
          row && args(row).join(' ')
        end

        # Sets a $preset statement's arguments (+value+: a String, Symbol,
        # number, true/false for on/off, or an Array of them).
        def []=(key, value)
          set_statement(:preset, nil, ".#{key}", Preset.bcl_value(value))
        end

        # The LEARN output: the bytes the unit sends when the preset is
        # selected with `.request on` (and on EDIT + LEARN), as an Array, or
        # nil (MIDI Implementation 13.7).
        def learn_output
          rows = section_rows(:preset)&.select { |t| statement(t) == '.tx' } or return nil
          return nil if rows.empty?

          rows.flat_map { |t| args(t).map { |b| b.start_with?('$') ? b[1..].to_i(16) : b.to_i } }
        end

        # Sets the LEARN output to +bytes+ (at most 125, as one `.tx`
        # statement before .init, where the unit puts it); nil removes it.
        def learn_output=(bytes)
          range = section_range(:preset, nil) || add_section(:preset, nil, [])
          @rows[range] = @rows[range].reject { |t| statement(t) == '.tx' }
          @changed = true
          return if bytes.nil?

          bytes = Array(bytes)
          raise ArgumentError, 'a LEARN output holds 1 to 125 bytes' unless bytes.length.between?(1, 125) && bytes.all? { |b| b.is_a?(Integer) && b.between?(0, 255) }

          range = section_range(:preset, nil)
          at = range.find { |j| statement(@rows[j]) == '.init' } || range.end + 1
          @rows.insert(at, "  .tx #{bytes.map { |b| format('$%02X', b) }.join(' ')}")
        end

        # Encoder +n+, fader +n+, button +n+ (Element; numbers as the unit
        # counts them, from 1).
        def encoder(n) = element(:encoder, n)
        def fader(n) = element(:fader, n)
        def button(n) = element(:button, n)

        # The element +kind+ (:encoder, :fader, :button) number +n+.
        def element(kind, n)
          range = KINDS.fetch(kind) { raise ArgumentError, "B-Control elements are #{KINDS.keys.map(&:inspect).join(', ')} (got #{kind.inspect})" }[model_letter]
          raise ArgumentError, "The #{model} has no #{kind}s" unless range
          raise ArgumentError, "#{model} #{kind}s are #{range} (got #{n.inspect})" unless range.include?(n)

          Element.new(self, kind, n)
        end

        # The elements with a section in the preset (the unit sends those
        # with settings), in order; only those of +kind+ (:fader, :encoder,
        # :button) when given.
        #
        #     p.elements.select { _1.bits == 14 }.each { _1.range = 0..16383 }
        #     p.elements(:fader).each { _1.channel = 2 }
        def elements(kind = nil)
          raise ArgumentError, "B-Control elements are #{KINDS.keys.map(&:inspect).join(', ')} (got #{kind.inspect})" unless kind.nil? || KINDS.key?(kind)

          @rows.filter_map do |t|
            next unless (m = t.strip.match(/\A\$(encoder|button|fader)\s+(\d+)/))
            next if kind && m[1].to_sym != kind

            Element.new(self, m[1].to_sym, m[2].to_i)
          end
        end

        # "fader 2" style names of #elements.
        def element_names = elements.map(&:label)

        # The BCL text (one statement a line, ending in a newline), with
        # $store before $end when +store+ (1..32) is given.
        def to_bcl(store: nil) = rows_for(store).map { |t| "#{t}\n" }.join
        alias text to_bcl

        # The SysEx bytes of the preset (a binary String): exactly the
        # dump read while nothing changed and +store+ is nil; otherwise
        # every line again, indexes from 0, with the dump's device and
        # model bytes.  +store+ (1..32) adds `$store n` before $end, which
        # makes the unit keep the preset in that memory slot.
        def to_sysex(store: nil)
          return @chain.to_sysex if !@changed && store.nil?

          first = @chain.lines.first
          rows_for(store).each_with_index.map { |t, i|
            BControl.line_bytes(t, index: i, device: first.device, model: first.model).pack('C*')
          }.join
        end

        # The preset's messages (MIDI::SysEx::Messages), for hex views and
        # files: `p.messages.first.hex`, `MIDI::SysEx.save(path, p)`.
        def messages(store: nil) = MIDI::SysEx.messages(to_sysex(store: store))

        # A hex dump of the preset's messages.
        def hex = MIDI::SysEx::Hex.new(messages)

        def to_s
          els = elements
          head = "B-Control #{model} preset #{name.inspect}, #{@rows.length} lines, #{els.length} element#{'s' unless els.length == 1}#{' (changed)' if @changed}"
          ([head] + els.map { |e| "  #{e}" }).join("\n")
        end

        def inspect = to_s
        def pretty_print(q) = q.text(to_s)

        # A BCL argument for +value+.
        def self.bcl_value(value)
          case value
          when true then 'on'
          when false then 'off'
          when Array then value.map { |v| bcl_value(v) }.join(' ')
          else value.to_s
          end
        end

        # (for Element) The rows of section +kind+ +n+ (n nil for $preset),
        # or nil if there is none.
        def section_rows(kind, n = nil)
          r = section_range(kind, n)
          r && @rows[r]
        end

        # (for Element) Sets statement +name+ (".easypar") of section
        # +kind+ +n+ to +args+ (a String), creating the statement (after the
        # section's last statement) and the section (with +fresh+ lines
        # after it) when missing.
        def set_statement(kind, n, name, args, fresh: [])
          range = section_range(kind, n) || add_section(kind, n, fresh)
          i = range.find { |j| statement(@rows[j]) == name }
          text = "  #{name} #{args}".rstrip
          if i
            return if @rows[i] == text

            @rows[i] = text
          else
            # .easypar first: its side effects reset the settings after it
            at = name == '.easypar' && kind != :preset ? range.begin + 1 : range.end + 1
            @rows.insert(at, text)
          end
          @changed = true
        end

        # (for Element) The statement name of a row (".easypar"), or nil.
        def statement(row) = row.strip.split(/\s+/, 2).first&.then { |s| s.start_with?('.') ? s : nil }

        # (for Element) A row's arguments without the statement name and
        # any comment.
        def args(row)
          body = row.sub(/;.*\z/, '').strip.split(/\s+/)
          body[1..] || []
        end

        private

        # The row range of a section (its selector row through its last
        # row), or nil.
        def section_range(kind, n)
          selector = kind == :preset ? '$preset' : "$#{kind} #{n}"
          start = @rows.index { |t| t.sub(/;.*\z/, '').strip.squeeze(' ') == selector }
          return nil unless start

          stop = ((start + 1)...@rows.length).find { |j| @rows[j].lstrip.start_with?('$') } || @rows.length
          start..(stop - 1)
        end

        # Adds an empty section for +kind+ +n+ where the unit's dumps put
        # it (encoders, then buttons, then faders, each by number), before
        # $store and $end.  Returns its range.
        def add_section(kind, n, fresh)
          order = %i[preset encoder button fader]
          key = ->(k, num) { [order.index(k), num || 0] }
          heads = @rows.each_index.filter_map do |j|
            m = @rows[j].strip.match(/\A\$(preset|encoder|button|fader)\b\s*(\d*)/)
            m && [j, key.call(m[1].to_sym, m[2].empty? ? nil : m[2].to_i)]
          end
          after = heads.select { |_, k| (k <=> key.call(kind, n)) > 0 }.map(&:first).min
          tail = @rows.index { |t| t.lstrip.start_with?('$store', '$end') } || @rows.length
          at = [after || tail, tail].min
          new_rows = [kind == :preset ? '$preset' : "$#{kind} #{n}", *fresh.map { |f| "  #{f}" }]
          @rows.insert(at, *new_rows)
          @changed = true
          at..(at + new_rows.length - 1)
        end

        # The rows to send, with `$store n` before $end (replacing one).
        def rows_for(store)
          return @rows if store.nil?
          raise ArgumentError, "B-Control memory presets are 1..32 (got #{store.inspect})" unless store.is_a?(Integer) && store.between?(1, 32)

          rows = @rows.reject { |t| t.lstrip.start_with?('$store') }
          at = rows.rindex { |t| t.lstrip.start_with?('$end') } || rows.length
          rows.dup.insert(at, "$store #{store}")
        end
      end

      # One fader, encoder, or button of a Preset: its .easypar assignment
      # as Ruby values to read and set (CC and NRPN fully; other types as
      # their raw arguments), and any statement by name (`el[:motor]`).
      # Setters rewrite the element's .easypar line (creating the section
      # with NEW_SECTION's settings for an element the dump left out).
      class Element
        attr_reader :preset, :kind, :number

        def initialize(preset, kind, number)
          @preset = preset
          @kind = kind
          @number = number
        end

        # "fader 2".
        def label = "#{@kind} #{@number}"

        # True if the preset has a section for the element.
        def in_preset? = !@preset.section_rows(@kind, @number).nil?

        # The element's rows (its selector first), or [].
        def rows = @preset.section_rows(@kind, @number) || []

        # The arguments of statement +name+ (e.g. :motor, :showvalue,
        # :default, :mode, :resolution, :tx) as a String, or nil.
        def [](name)
          row = rows.find { |t| @preset.statement(t) == ".#{name}" }
          row && @preset.args(row).join(' ')
        end

        # Sets statement +name+ to +value+ (see Preset.bcl_value).
        def []=(name, value)
          @preset.set_statement(@kind, @number, ".#{name}", Preset.bcl_value(value), fresh: fresh)
        end

        # The .easypar arguments (["NRPN", "1", "151", ...]), or nil for
        # an element without standard output (none, or custom .tx).
        def easypar
          v = self[:easypar]
          v&.split
        end

        # :cc, :nrpn, :pc, :pb, :at, :note, :gs_xg, :mmc, or nil.
        def type
          t = easypar&.first or return nil
          t.downcase.tr('/', '_').to_sym
        end

        # The MIDI channel, 1..16 (nil without .easypar).
        def channel = easypar&.[](1)&.to_i

        def channel=(ch)
          raise ArgumentError, "MIDI channels are 1..16 (got #{ch.inspect})" unless ch.is_a?(Integer) && ch.between?(1, 16)
          return edit_note { |a| a[1] = ch.to_s } if type == :note

          edit { |a| a[1] = ch.to_s }
        end

        # The note number of a NOTE button (`.easypar NOTE channel note
        # velocity mode`, MIDI Implementation 15.5), else nil.
        def note = type == :note ? easypar[2].to_i : nil

        # A NOTE button's velocity (its on message; the unit lights the
        # button for an incoming note-on above half of it), else nil.
        def velocity = type == :note ? easypar[3].to_i : nil

        # Makes the button send note +n+ (0..127): note-on with its
        # velocity when pressed, note-on 0 when released (momentary,
        # toggleoff) or at the second press (toggleon), keeping its channel;
        # a new NOTE button sends velocity 127, momentary.
        def note=(n)
          raise ArgumentError, "#{label}: only buttons send notes (encoders and faders: .cc or .nrpn)" unless @kind == :button
          raise ArgumentError, "Note numbers are 0..127 (got #{n.inspect})" unless n.is_a?(Integer) && n.between?(0, 127)

          edit_note { |a| a[2] = n.to_s }
        end

        def velocity=(v)
          raise ArgumentError, "Velocities are 1..127 (got #{v.inspect})" unless v.is_a?(Integer) && v.between?(1, 127)
          raise ArgumentError, "#{label} isn't a NOTE button (set .note first)" unless type == :note

          edit_note { |a| a[3] = v.to_s }
        end

        # The controller number of a CC assignment, else nil.
        def cc = type == :cc ? easypar[2].to_i : nil

        # Makes the element send CC +n+ (0..127), keeping its channel,
        # range, and mode.  14-bit modes need controllers 0..31 (the LSB
        # goes on n + 32).
        def cc=(n)
          raise ArgumentError, "Controller numbers are 0..127 (got #{n.inspect})" unless n.is_a?(Integer) && n.between?(0, 127)
          if n > 31 && bits == 14
            raise ArgumentError, "14-bit CC needs controller 0..31 (its LSB goes on controller + 32; got #{n}): use .nrpn, or .bits = 7 first"
          end

          edit(:cc) { |a| a[2] = n.to_s }
        end

        # The parameter number of an NRPN assignment (0..16383), else nil.
        def nrpn = type == :nrpn ? easypar[2].to_i : nil

        # [MSB, LSB] of #nrpn (CC 99 and 98), or nil.
        def nrpn_pair = nrpn&.then { |n| [n >> 7, n & 0x7F] }

        # Makes the element send NRPN +n+: a number 0..16383 or [MSB, LSB]
        # (0..127 each; the BCL text keeps one number, MSB * 128 + LSB),
        # keeping its channel, range, and mode.
        def nrpn=(n)
          if n.is_a?(Array)
            msb, lsb = n
            raise ArgumentError, "NRPN [MSB, LSB] are 0..127 each (got #{n.inspect})" unless n.length == 2 && [msb, lsb].all? { |b| b.is_a?(Integer) && b.between?(0, 127) }

            n = (msb << 7) | lsb
          end
          raise ArgumentError, "NRPN numbers are 0..16383 or [MSB, LSB] (got #{n.inspect})" unless n.is_a?(Integer) && n.between?(0, 16383)

          edit(:nrpn) { |a| a[2] = n.to_s }
        end

        # The value range (Value1..Value2) of a CC or NRPN assignment: the
        # low and high ends of a fader or encoder, a button's on and off
        # values (127..0 for a button sending 127 when on).
        def range = cc_or_nrpn? ? (easypar[3].to_i..easypar[4].to_i) : nil
        def min = range&.begin
        def max = range&.end

        # Sets the range (Value1..Value2; 0..16383 for 14-bit modes, 0..127
        # for 7-bit ones).  A .default statement that was the old start
        # value (the low end; a button's off value, Value2) moves with it,
        # and one outside the new range is clamped into it.
        #
        #     p.fader(1).range = 0..16383
        #     p.elements.select { _1.bits == 14 }.each { _1.range = 0..16383 }
        def range=(r)
          raise ArgumentError, "A range of values 0..16383 (got #{r.inspect})" unless r.is_a?(Range) && r.begin.is_a?(Integer) && r.end.is_a?(Integer) && [r.begin, r.end].all? { |v| v.between?(0, 16383) }
          if bits == 7 && [r.begin, r.end].max > 127
            raise ArgumentError, "#{label} sends 7-bit values (#{mode}): ranges up to 127, or .bits = 14 first (got #{r})"
          end

          old = range
          default = self[:default]
          edit { |a| a[3] = r.begin.to_s; a[4] = r.end.to_s }
          return if old.nil? || default.nil? || !default.match?(/\A\d+\z/)

          d = default.to_i
          start = @kind == :button ? old.end : old.begin
          lo, hi = [r.begin, r.end].minmax
          to = if d == start then (@kind == :button ? r.end : r.begin)
               else d.clamp(lo, hi)
               end
          self[:default] = to unless to == d
        end

        def min=(v)
          self.range = (v..max.to_i)
        end

        def max=(v)
          self.range = (min.to_i..v)
        end

        # The mode of a CC or NRPN assignment ("absolute", "absolute/14",
        # "toggleon", ...) or of a NOTE button ("toggleoff": momentary,
        # "toggleon").
        def mode
          return easypar[4] if type == :note

          cc_or_nrpn? ? easypar[5] : nil
        end

        def mode=(m)
          m = m.to_s.tr('_', '-')
          m = m.sub(/-14\z/, '/14')
          if type == :note
            raise ArgumentError, "NOTE buttons are toggleoff (momentary) or toggleon (got #{m.inspect})" unless %w[toggleoff toggleon].include?(m)

            return edit_note { |a| a[4] = m }
          end
          allowed = @kind == :button ? Preset::BUTTON_MODES : Preset::CONTINUOUS_MODES
          unless allowed.include?(m)
            hint = DidYouMean::SpellChecker.new(dictionary: allowed).correct(m).first
            raise ArgumentError, "#{label} modes are #{allowed.join(', ')} (got #{m.inspect})#{"; did you mean #{hint.inspect}?" if hint}"
          end

          edit { |a| a[5] = m }
        end

        # 14 for a 14-bit mode (absolute/14 ...), else 7 (CC and NRPN on
        # encoders and faders; nil otherwise).
        def bits
          return nil unless cc_or_nrpn? && @kind != :button

          mode.to_s.end_with?('/14') ? 14 : 7
        end

        # Sets 7- or 14-bit output: the mode gains or loses /14, and a
        # range of 0..127 becomes 0..16383 (and back).  14-bit CC needs
        # controller 0..31.
        def bits=(b)
          raise ArgumentError, "bits are 7 or 14 (got #{b.inspect})" unless [7, 14].include?(b)
          raise ArgumentError, "#{label}: buttons send 7-bit values" if @kind == :button
          raise ArgumentError, "#{label} has no CC or NRPN assignment to set bits on (set .cc or .nrpn first)" unless cc_or_nrpn?
          if b == 14 && mode == 'inc/dec'
            raise ArgumentError, "#{label} sends increment/decrement steps (inc/dec), which have no 14-bit form: set .mode = 'absolute' first"
          end
          if b == 14 && type == :cc && cc > 31
            raise ArgumentError, "14-bit CC needs controller 0..31 (its LSB goes on controller + 32; #{label} sends CC #{cc}): use .nrpn instead"
          end

          edit do |a|
            base = a[5].to_s.sub(%r{/14\z}, '')
            a[5] = b == 14 ? "#{base}/14" : base
            a[4] = '16383' if b == 14 && a[4] == '127'
            if b == 7
              a[4] = '127' if a[4] == '16383'
              a[3] = '127' if a[3].to_i > 127
              a[4] = '127' if a[4].to_i > 127
            end
          end
        end

        # One line: "fader 2: NRPN 151 (MSB 1, LSB 23), channel 1, 0..16383,
        # absolute/14 (14-bit)".
        def to_s
          role = Preset::ROLES[[@kind, @number]]
          name = role ? "#{label} (#{role})" : label
          return "#{name}: (not in the preset: no output)" unless in_preset?

          case type
          when :cc
            "#{name}: CC #{cc}#{"+#{cc + 32}" if bits == 14}, channel #{channel}, #{range}, #{mode}#{' (14-bit)' if bits == 14}"
          when :nrpn
            msb, lsb = nrpn_pair
            steps = mode == 'inc/dec' ? ' (data increment/decrement, CC 96/97 per step)' : ''
            "#{name}: NRPN #{nrpn} (MSB #{msb}, LSB #{lsb}), channel #{channel}, #{range}, #{mode}#{' (14-bit)' if bits == 14}#{steps}"
          when :note
            "#{name}: note #{note}, channel #{channel}, velocity #{velocity}, #{mode}#{' (momentary)' if mode == 'toggleoff'}"
          when nil
            self[:tx] ? "#{name}: custom output (.tx #{self[:tx]})" : "#{name}: no output"
          else
            "#{name}: #{easypar.join(' ')}"
          end
        end

        def inspect = to_s
        def pretty_print(q) = q.text(to_s)

        private

        def cc_or_nrpn? = %i[cc nrpn].include?(type)

        # The lines a new section gets after its .easypar +a+ (the
        # arguments; nil when a statement other than .easypar creates it):
        # :default becomes the start value (a button's off value, Value2).
        def fresh(a = nil)
          Preset::NEW_SECTION.fetch(@kind).filter_map do |line|
            if line == :default
              a && ".default #{@kind == :button ? a[4] : a[3]}"
            elsif line == '.motor on' && @number == 9
              '.motor off' # (the foot controller socket has no motor)
            else
              line
            end
          end
        end

        # Changes a NOTE button's .easypar arguments in the block (NOTE,
        # channel, note, velocity, mode), making the button a NOTE button
        # (channel 1, or its channel; velocity 127, toggleoff) first.
        def edit_note
          a = easypar
          unless type == :note
            ch = a && a[1].to_s.match?(/\A\d+\z/) ? a[1] : '1'
            a = ['NOTE', ch, '0', '127', 'toggleoff']
          end
          a = a.dup
          yield a
          @preset.set_statement(@kind, @number, '.easypar', a.join(' '), fresh: fresh(['NOTE', a[1], a[2], '0', '0']))
          self
        end

        # Changes the .easypar arguments in the block (an Array: type,
        # channel, number, value1, value2, mode, ...).  +as+ (:cc, :nrpn)
        # changes the type, keeping the channel, range, and mode of a CC or
        # NRPN assignment (anything else starts from channel 1 and the form a
        # unit writes: 0..127 absolute, or for a button 127 on, 0 off,
        # toggleon).
        def edit(as = nil)
          a = easypar
          if a.nil? || !cc_or_nrpn?
            raise ArgumentError, "#{label} has no CC or NRPN assignment (set .cc or .nrpn first)" unless as

            ch = a && a[1].to_s.match?(/\A\d+\z/) ? a[1] : '1'
            a = @kind == :button ? [as.to_s.upcase, ch, '0', '127', '0', 'toggleon'] : [as.to_s.upcase, ch, '0', '0', '127', 'absolute']
          end
          a = a.dup
          a[0] = as.to_s.upcase if as
          yield a
          @preset.set_statement(@kind, @number, '.easypar', a.join(' '), fresh: fresh(a))
          self
        end
      end
    end
  end
end

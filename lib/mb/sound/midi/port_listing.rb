module MB
  module Sound
    module MIDI
      module Ports
        # MIDI ports grouped by device for people to read and pick from
        # (midi-port-list-1; the maintainer, 2026-12-12, picked "Grouped by
        # device" for the bin/midi scripts' notice of 19 sources on one
        # line): one row per device (card or client) with its ports beside
        # it, separated by middle dots and wrapped under each other.  What
        # is shown hides the names' noise (a bridge's prefix, USB path,
        # client number, "(capture_N)", the device's name repeated at the
        # start of each port: Port#device, Port#label); matching what is
        # typed still reads the full names (Ports.matching), so any part
        # of a full name keeps working.
        #
        #     Ports.grouped(MIDI::Ports.list(:in)).print
        #     #   Hub 3          Synth A · Workstation B · DIN 3 · DIN 4
        #     #                  DIN 5 · DIN 6 · Pedals
        #     #   Faders 8       MIDI 1
        #     #   Midi Through   Port-0
        #     Ports.grouped(names, api: :alsa).lines(width: 80, color: false)
        #     Ports.grouped(rows).example   # => "Faders" (finds one port alone)
        #
        # Names without a client part (CoreMIDI's "Device Port") group by
        # the longest run of first words they share with another name; a
        # name that shares none is a group of its own, shown whole.
        class Listing
          # One device and its ports: +device+ (a String), +entries+
          # ([label, Port] pairs, list order), +whole+ (true when the device
          # is its one port's whole name: shown alone).
          Group = Data.define(:device, :entries, :whole)

          # Columns when the output isn't a terminal.
          PIPE_WIDTH = 100

          # The widest device column before names are cut with an ellipsis.
          DEVICE_WIDTH = 24

          # Between ports on a row.
          SEPARATOR = ' · '

          # The ports listed (Port rows) and their groups, in list order.
          attr_reader :ports, :groups

          # The columns to fill when printing to +io+: the terminal's width
          # on one, else PIPE_WIDTH.
          def self.width(io = $stdout)
            io.respond_to?(:tty?) && io.tty? ? MB::U.width : PIPE_WIDTH
          rescue IOError
            PIPE_WIDTH
          end

          # +ports+: Port rows (see Ports.grouped for names).
          def initialize(ports)
            @ports = ports.to_a.freeze
            loose = @ports.select { |p| p.device.nil? }.map(&:bare_name)
            groups = {}
            @ports.each do |p|
              device, label = p.device ? [p.device, p.label] : Listing.split_loose(p.bare_name, loose)
              g = (groups[device] ||= [])
              g << [label, p]
            end
            @groups = groups.map { |device, entries|
              # (a device whose one port is named as the device shows once)
              whole = entries.length == 1 && (entries[0][0].nil? || entries[0][0] == device)
              # (a name shown whole that shares its device with other ports)
              entries = entries.map { |label, p| [label || p.bare_name, p] } unless whole
              Group.new(device: device, entries: entries.freeze, whole: whole)
            }.freeze
          end

          def empty? = @ports.empty?
          def length = @ports.length

          # The listing's lines, +indent+ spaces in, fitting +width+
          # columns: device names in the UI theme's name color and the
          # separators dim when +color+.
          def lines(width: Listing.width, color: ColorPolicy.color?, indent: 2)
            pad = ' ' * indent
            grouped = @groups.reject(&:whole)
            cap = [[DEVICE_WIDTH, (width - indent) / 3].min, 4].max
            devw = [grouped.map { |g| g.device.length }.max || 0, cap].min
            portw = [width - indent - devw - 2, 8].max
            sep = color ? ColorPolicy.sgr(SEPARATOR, :dim) : SEPARATOR

            @groups.flat_map { |g|
              if g.whole
                name = Listing.cut(g.device, [width - indent, 4].max)
                next ["#{pad}#{color ? ColorPolicy.sgr(name, :name) : name}"]
              end

              rows = wrap(g.entries.map { |label, _| Listing.cut(label, portw) }, portw)
              name = Listing.cut(g.device, devw)
              head = (color ? ColorPolicy.sgr(name, :name) : name) + ' ' * (devw - name.length + 2)
              rows.each_with_index.map { |items, i|
                "#{pad}#{i == 0 ? head : ' ' * (devw + 2)}#{items.join(sep)}"
              }
            }
          end

          # The listing as text (see #lines).
          def to_s(width: Listing.width, color: ColorPolicy.color?, indent: 2)
            lines(width: width, color: color, indent: indent).join("\n")
          end

          # Prints the listing to +io+, fitting its width.
          def print(io = $stdout, indent: 2)
            io.puts lines(width: Listing.width(io), color: ColorPolicy.color?(io), indent: indent)
          end

          def inspect = to_s(color: false)
          def pretty_print(q) = q.text(inspect)

          # The shortest readable text that finds one listed port alone
          # (Ports.matching over the full names), for "e.g." hints: a word
          # of a device or port name first, then whole names; hardware
          # before software ports, Midi Through last.  Nil if none does.
          def example
            cands = []
            @groups.each_with_index do |g, gi|
              g.entries.each do |label, port|
                rank = port.name.match?(VIRTUAL) ? 2 : port.hardware? ? 0 : 1
                texts = g.device.split.map { |w| [0, w] } + label.to_s.split.map { |w| [1, w] }
                texts += [[2, g.device], [2, label], [3, "#{g.device} #{label}"]]
                texts.each do |kind, t|
                  next if t.nil? || t.length < 3 || t.match?(/\A[\d\W]+\z/)
                  cands << [rank, kind, t.length, gi, t, port]
                end
              end
            end
            cands.sort_by.with_index { |c, i| [*c[0..3], i] }.each do |*_, t, port|
              return t if Ports.matching(@ports, t) == [port]
            end
            nil
          end

          # +text+ quoted for a shell command line when it needs quotes.
          def self.shell_word(text)
            text.match?(%r{\A[[:alnum:]_.+/-]+\z}) ? text : "'#{text.gsub("'") { %q('\\'') }}'"
          end

          # +text+ cut to +width+ characters, ending in an ellipsis when cut.
          def self.cut(text, width)
            text = text.to_s
            text.length <= width ? text : "#{text[0, [width - 1, 0].max]}…"
          end

          # [device, label] for a +name+ without a client part: its longest
          # run of first words that another of +names+ starts with, and the
          # rest; [name, nil] when it shares none.
          def self.split_loose(name, names)
            words = name.split(' ')
            (words.length - 1).downto(1) do |k|
              prefix = words.first(k).join(' ')
              next unless names.any? { |n| n != name && n.start_with?("#{prefix} ") }
              return [prefix, name[prefix.length..].strip]
            end
            [name, nil]
          end

          private

          # +items+ in rows of at most +width+ columns, joined by SEPARATOR.
          def wrap(items, width)
            rows = [[]]
            used = 0
            items.each do |t|
              add = rows.last.empty? ? t.length : SEPARATOR.length + t.length
              if !rows.last.empty? && used + add > width
                rows << []
                add = t.length
                used = 0
              end
              rows.last << t
              used += add
            end
            rows
          end
        end

        class << self
          # +ports+ (Port rows, or port names read as +api+'s: by default
          # each by its shape) grouped by device for listings: a Listing
          # (#lines, #to_s, #print, #example).
          def grouped(ports, api: nil, direction: :in)
            rows = ports.to_a.map { |p|
              p.is_a?(Port) ? p : rows([p.to_s], api || guess_api(p.to_s), direction).first
            }
            Listing.new(rows)
          end

          # +text+ (a port's own name) without +device+ or its last words
          # at its start, where what is left starts with a letter or digit
          # ("Synth A" of "Hub 3 Synth A" on "Hub 3", "DIN 4" of "Hub DIN
          # 4" on "Acme Hub"), else +text+.
          def label_for(text, device)
            return text if device.nil? || text.nil?
            words = device.split(' ')
            words.length.times do |i|
              prefix = words[i..].join(' ')
              next if prefix.length < 2
              rest = text.delete_prefix("#{prefix} ")
              return rest if rest.length < text.length && rest.match?(/\A[[:alnum:]]/)
            end
            text
          end

          # +ports+ with each port once across APIs: each API's ports, then
          # the next API's whose short port no earlier one has (the same
          # port through ALSA beside PipeWire's bridge shows once).
          def once(ports)
            once = []
            ports.group_by(&:api).each_value do |ps|
              have = once.map { |p| p.short_port.downcase }
              once.concat(ps.reject { |p| have.include?(p.short_port.downcase) })
            end
            once
          end

          # Port rows for the name lists of Input.find_port ({api =>
          # [names]}), each port once across APIs (.once).
          def rows_of(lists, direction)
            once(lists.flat_map { |a, names| rows(names, a, direction) })
          end

          # The port list error messages show (no match: NotFound,
          # MIDI::Input and MIDI::Output given a name that finds nothing):
          # +ports+ (Port rows, every API) each once (.once) grouped by
          # device as plain text fitting +io+'s width, or "  (none)".
          def error_list(ports, io: $stderr)
            ports = once(ports)
            return '  (none)' if ports.empty?
            Listing.new(ports).lines(width: Listing.width(io), color: false).join("\n")
          end

          private

          def guess_api(name)
            return :alsa if name.match?(/ \d+:\d+\z/) && name.include?(':')
            name.include?(':') ? :jack : :core
          end
        end
      end
    end
  end
end

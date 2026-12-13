module MB
  module Sound
    module MIDI
      # Lists and finds MIDI ports by name, for MIDI outputs (MIDI::Destination,
      # `midi_out`), the console's `midi_ports`, the device browser pane, and
      # anything else that connects to a device by part of its name.
      #
      # Under JACK (jackd or PipeWire's) the ports are the JACK MIDI ports of
      # every client (hardware bridged by the server and other programs);
      # otherwise RtMidi's lists (ALSA sequencer, CoreMIDI).  Nothing here
      # starts a process: JACK lists come from the JACK API on the shared
      # client, RtMidi lists from RtMidi.
      #
      # Directions are from mb-sound's side: :out ports are destinations we
      # can send to (a synth's input), :in ports are sources we can read
      # (a keyboard's output).
      #
      #     MIDI::Ports.list(:out)              # => [#<Port out jack "Midi-Bridge:KRONOS ...">, ...]
      #     MIDI::Ports.find('kronos', :out)    # one Port, or Ambiguous / NotFound
      #     MIDI::Ports.find(/KORG.*KRONOS/, :out)
      #
      # Names match in tiers (.matching; fixes-24, the maintainer: "Want it
      # to be a little easier to wire things to MIDI"): a Regexp matches
      # full names as a Regexp; a String matches names containing it
      # (ignoring case), else, for several words, names containing every
      # word in any order ("korg kronos"); among several, the one whose
      # whole name, port, or client (or its short port or device name, see
      # Port#short_name) equals the text wins.  Errors list ports grouped
      # by device (Ports.grouped, Listing): an ambiguous name its matches
      # and texts that find each alone, a missing one every port once.
      module Ports
        # One MIDI port: +api+ (:jack, :alsa, :core), +name+ (the full name:
        # "client:port" on JACK and ALSA), +client+ and +port+ (its two
        # parts; +client+ nil when the name has no client part), +direction+
        # (:out or :in, see Ports), +connections+ (full names of the ports
        # connected to it; JACK only, else an empty Array), +physical+ (true
        # for hardware ports JACK marks physical), +own+ (true for ports of
        # this process's JACK client), and +index+ (its position in the
        # RtMidi list, for opening it; nil on JACK).
        Port = Data.define(:api, :name, :client, :port, :direction, :connections, :physical, :own, :index) do
          # The one-line row `midi_ports` prints.
          def to_s
            conn = connections.empty? ? '' : " -> #{connections.join(', ')}"
            flags = [(:hw if physical), (:ours if own)].compact
            "#{direction == :out ? 'out' : 'in '}  #{name}#{" (#{flags.join(', ')})" unless flags.empty?}#{conn}  [#{api}]"
          end
          alias_method :inspect, :to_s

          # One line in pp too (MB::Sound::OneLinePrint's way, without
          # reaching outside the I/O layer)
          def pretty_print(q)
            q.text(inspect)
          end

          # The device's name without the bridge's details: a PipeWire
          # Midi-Bridge port's card ("KORG INC- KRONOS" of "Midi-Bridge:KORG
          # INC- KRONOS at usb-...:(playback_0) KRONOS _ SOUND"), else the
          # client part (nil when there is none).
          def short_client
            name[/\AMidi-Bridge:(.+?) at /, 1] || client
          end

          # The port's own name: a Midi-Bridge port's name after its
          # "(playback_0) " ("KRONOS _ SOUND"), an ALSA name's port without
          # its client:port numbers ("mioXL DIN 4" of "mioXL:mioXL DIN 4
          # 40:3"), else the port part.
          def short_port
            name[/:\((?:playback|capture)_\d+\) (.+)\z/, 1] || (api == :jack ? port : port.sub(/ \d+:\d+\z/, ''))
          end

          # A short readable name for messages: "KORG INC- KRONOS: KRONOS _
          # SOUND" for a Midi-Bridge port, an ALSA name without its
          # numbers, else the full name.
          def short_name
            if name.start_with?('Midi-Bridge:') && short_client && short_port != port
              "#{short_client}: #{short_port}"
            elsif api != :jack
              [client, short_port].compact.join(':')
            else
              name
            end
          end

          # The device (card or client) this port belongs to, as port lists
          # group it (Ports.grouped): a PipeWire Midi-Bridge port's card
          # without its USB path or ALSA client number ("Hub 3" of
          # "Midi-Bridge:Hub 3 20:(capture_0) Hub 3 Synth A"), an a2j
          # port's card without its number, else the client part (nil for
          # names without one, as CoreMIDI's: Listing groups those by their
          # shared first words).  For display only: matching reads the full
          # name (Ports.matching).
          def device
            if (m = name.match(BRIDGE))
              head = m[1]
              head.include?(' at ') ? head.sub(/ at .*\z/m, '') : head.sub(/ \d+\z/, '')
            elsif (m = name.match(A2J))
              m[1]
            elsif api != :jack && name.match?(/\A[^:]* \d+:\d+\z/)
              nil # (an RtMidi name whose only colon is in its numbers)
            else
              client
            end
          end

          # The name without an RtMidi ALSA name's client:port numbers, for
          # names without a client part (Listing groups those itself).
          def bare_name
            api == :jack ? name : name.sub(/ \d+:\d+\z/, '')
          end

          # The port's name as port lists show it beside its #device: its
          # own name (#short_port; an a2j port's after the colon) without
          # the device's name, or its last words, at the start ("Synth A"
          # of "Hub 3 Synth A"; Ports.label_for).
          def label
            own = (m = name.match(A2J)) ? m[2] : short_port
            Ports.label_for(own, device)
          end

          # True for a hardware port, as far as the name and JACK tell:
          # JACK's physical flag, a Midi-Bridge or a2j port, or an ALSA
          # kernel client (numbers under 128), except Midi Through.
          def hardware?
            return false if name.match?(VIRTUAL)
            return true if physical || name.match?(BRIDGE) || name.match?(A2J)
            api == :alsa && (n = name[/ (\d+):\d+\z/, 1]) ? n.to_i < 128 : false
          end
        end

        # A PipeWire JACK bridge port: the card (and its USB path or ALSA
        # client number), then the port's own name.
        BRIDGE = /\AMidi-Bridge:(.+):\((?:capture|playback)_\d+\) (.+)\z/m

        # Ports every system has that aren't hardware: ALSA's Midi Through,
        # CoreMIDI's IAC Driver buses and network sessions (Port#hardware?).
        VIRTUAL = /midi through|\AIAC Driver |\ANetwork Session /i

        # An a2jmidid port: "a2j:Card [20] (capture): Card Port".
        A2J = /\Aa2j:(.+?) \[\d+\] \((?:capture|playback)\): (.+)\z/m

        # Raised by .find when several ports match.  #candidates lists them.
        class Ambiguous < ArgumentError
          attr_reader :candidates

          def initialize(message, candidates)
            super(message)
            @candidates = candidates
          end
        end

        # Raised by .find when no port matches.
        class NotFound < ArgumentError
          attr_reader :names

          def initialize(message, names)
            super(message)
            @names = names
          end
        end

        DIRECTIONS = [:out, :in].freeze

        # How many candidates an Ambiguous error names a unique text for.
        AMBIGUOUS_EXAMPLES = 3

        class << self
          # The MIDI ports of +direction+ (:out, :in, or nil for both) on
          # +api+ (default: MIDI::Input.api, JACK when a server answers),
          # destinations first.  +:all+ for +api+ lists every compiled API.
          # Without +api+, a device bridged from another machine is listed
          # too (MIDI::Bridge: "bridge:NAME").
          def list(direction = nil, api: nil)
            dirs = direction.nil? ? DIRECTIONS : [check_direction(direction)]
            apis = api == :all ? Input.apis : [Input.api(api)]
            # (a bridged device shows beside the default API's ports)
            apis += [:bridge] if api.nil? && !apis.include?(:bridge) && Bridge.any?
            apis.flat_map { |a|
              dirs.flat_map { |d|
                begin
                  a == :jack ? jack_ports(d) : rtmidi_ports(a, d)
                rescue FastMIDI::Error, FastAudio::Error
                  raise if apis.length == 1 && !api.nil?
                  []
                end
              }
            }
          end

          # The one port of +direction+ whose name contains +name+ (ignoring
          # case), searching the default API first and then the others (as
          # MIDI::Input.find_port does).  A port whose whole name, port part,
          # or client part equals +name+ wins over ports that only contain
          # it.  Ports of this process's own JACK client are left out unless
          # +own:+ is true.  Raises Ambiguous (with the candidates) when
          # several match, NotFound (with a did-you-mean) when none do.
          def find(name, direction, api: nil, own: false)
            direction = check_direction(direction)
            check_name(name)

            seen = []
            search_apis(api).each do |a|
              ports = begin
                a == :jack ? jack_ports(direction) : rtmidi_ports(a, direction)
              rescue FastMIDI::Error, FastAudio::Error
                []
              end
              ports = ports.reject(&:own) unless own
              seen.concat(ports)
              port = choose(ports, name, direction)
              return port if port
            end

            raise not_found(name, direction, seen)
          end

          # The one of +ports+ (Port rows of one API) that +name+ names (see
          # .matching), nil when none does; raises Ambiguous when several
          # do, listing them grouped by device (Listing) and, for the first
          # few, a text that finds each alone.
          def choose(ports, name, direction)
            matches = matching(ports, name)
            return matches.first if matches.length <= 1

            what = direction == :out ? 'destinations' : 'sources'
            texts = matches.first(AMBIGUOUS_EXAMPLES).map { |p|
              (matching(ports, p.label) == [p] ? p.label : unique_text(p, ports) || p.name).inspect
            }
            list = Listing.new(matches).lines(width: Listing.width($stderr), color: false)
            raise Ambiguous.new(
              "#{matches.length} MIDI #{what} match #{name.inspect}; say more of the name:\n#{list.join("\n")}\n  e.g. #{texts.join(' or ')}",
              matches
            )
          end

          # The ports of +ports+ that +name+ names, in tiers: a Regexp
          # matches full names; a String matches names containing it
          # (ignoring case), else (several words) names containing every
          # word.  Among several, a single one whose whole name, port,
          # client, short port, or short client equals the text wins.
          def matching(ports, name)
            return ports.select { |p| name.match?(p.name) } if name.is_a?(Regexp)

            text = name.to_s.strip.downcase
            hits = ports.select { |p| p.name.downcase.include?(text) }
            words = text.split
            hits = ports.select { |p| words?(p, words) } if hits.empty? && words.length > 1
            exact = hits.select { |p| [p.name, p.port, p.client, p.short_port, p.short_client].compact.any? { |n| n.downcase == text } }
            exact.length == 1 ? exact : hits
          end

          # True if every one of +words+ (downcased) starts a word of
          # +port+'s short name (so "5" isn't found in a USB path's "15").
          def words?(port, words)
            n = port.short_name.downcase
            words.all? { |w| n.match?(/(?<![[:alnum:]])#{Regexp.escape(w)}/) }
          end

          # The shortest readable text that finds +port+ alone among
          # +ports+ (its short port, device, short name, or full name), or
          # nil.
          def unique_text(port, ports)
            [port.short_port, port.short_client, port.short_name, port.name].compact.uniq.find { |t| matching(ports, t) == [port] }
          end

          # +name+ as a String naming the one port of +direction+ a Regexp
          # matches (.unique_text: what saved and printed Ruby keeps, since
          # documents don't load Regexps); a String as it is.  Raises
          # Ambiguous or NotFound as .find does.
          def resolve_text(name, direction, api: nil)
            return name unless name.is_a?(Regexp)
            port = find(name, direction, api: api)
            unique_text(port, list(direction, api: port.api).reject(&:own)) || port.name
          end

          # The index in +names+ (one API's port names, in its order) of the
          # first port of the best tier +name+ matches (see .matching; a
          # whole-name match winning), or nil: MIDI::Input.find_port's
          # lookup, which takes the first of several.
          def index_in(names, name, api:, direction:)
            rows = rows(names, api, direction)
            hit = matching(rows, name).first
            hit && rows.index(hit)
          end

          private

          def check_direction(direction)
            d = { output: :out, input: :in, destination: :out, source: :in }.fetch(direction, direction)
            return d if DIRECTIONS.include?(d)
            raise ArgumentError, "MIDI port directions are :out (destinations) or :in (sources) (got #{direction.inspect})"
          end

          def search_apis(api)
            first = Input.api(api)
            return [first] if api || (ENV['MIDI_API'] && !ENV['MIDI_API'].empty?)
            rest = Input.apis - [first]
            rest -= [:jack] unless DeviceOutput.jack_running?
            [first, *rest]
          end

          def jack_ports(direction)
            Jack.open
            own = "#{Jack.client_name}:"
            flags = direction == :out ? FastAudio::JACK_PORT_IS_INPUT : FastAudio::JACK_PORT_IS_OUTPUT
            physical = FastAudio.jack_ports(nil, true, flags | FastAudio::JACK_PORT_IS_PHYSICAL)
            FastAudio.jack_ports(nil, true, flags).map { |n|
              client, port = n.split(':', 2)
              Port.new(api: :jack, name: n, client: client, port: port, direction: direction,
                       connections: FastAudio.jack_connections(n), physical: physical.include?(n),
                       own: n.start_with?(own), index: nil)
            }
          end

          def rtmidi_ports(api, direction)
            rows(Input.port_names(api, direction == :out ? :output : :input), api, direction)
          end

          # Port rows for +names+ of +api+ (no connections; JACK names are
          # split as JACK's, others as RtMidi's).
          def rows(names, api, direction)
            names.each_with_index.map { |n, i|
              client, port = n.include?(':') ? n.split(':', 2) : [nil, n]
              Port.new(api: api, name: n, client: client, port: port, direction: direction,
                       connections: [], physical: false, own: false, index: api == :jack ? nil : i)
            }
          end

          def check_name(name)
            return if name.is_a?(Regexp) || !(name.nil? || name.to_s.strip.empty?)
            raise ArgumentError, 'Give part of a MIDI port name (a String) or a Regexp'
          end

          # NotFound for +name+: a did-you-mean, then +seen+ (the ports
          # searched, every API) grouped by device, each port once (the same
          # port through another API, e.g. ALSA's name beside PipeWire's
          # bridge, shows once; .error_list).  #names keeps every port's
          # full name.
          def not_found(name, direction, seen)
            what = direction == :out ? 'destination' : 'source'
            NotFound.new(
              "No MIDI #{what} matches #{name.inspect}#{did_you_mean(name, seen)}.  #{what.capitalize}s:\n#{error_list(seen)}",
              seen.map(&:name)
            )
          end

          def did_you_mean(name, ports)
            return '' if name.is_a?(Regexp)
            words = ports.flat_map { |p| [p.name, p.port, p.client, p.short_port, p.short_client].compact }.uniq
            # (DidYouMean loads with Ruby unless --disable-did_you_mean)
            return '' unless defined?(DidYouMean::SpellChecker)
            s = DidYouMean::SpellChecker.new(dictionary: words).correct(name.to_s).first
            s ? " (did you mean #{s.inspect}?)" : ''
          end
        end
      end
    end
  end
end

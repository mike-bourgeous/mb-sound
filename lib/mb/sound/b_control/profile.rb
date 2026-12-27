module MB
  module Sound
    module BControl
      # The B-Control BCF2000 as a control surface (a Surface::Profile; the
      # control surface design: design/notes/control_surface.md): its
      # controls, the base preset mb-sound generates and uploads into the
      # unit's working memory (never a memory slot), how its messages
      # become surface input and surface output becomes its messages, and
      # its timing and quirks as measured on a unit (2026-12-12).
      #
      # The base preset (#base_preset; MIDI Implementation 1.2.9 sections in
      # brackets):
      # - `.fkeys on`, `.lock off`: STORE, LEARN, EDIT, EXIT and the PRESET
      #   keys work as the unit's own [13.5, 13.6]; `.egroups 1`: one
      #   encoder group, so the four ENCODER GROUPS keys are buttons 57-60
      #   (the host's page keys) [13.4]; `.request on` with a LEARN output
      #   of HELLO, sent when the preset is selected again (PRESET keys back
      #   to it), so mb-sound resyncs [13.3, 13.7]; `.init` clears whatever
      #   elements were there [13.8].
      # - One channel, CHANNEL (16: away from channel 1, where keyboards
      #   and synths default, so the surface's notes and NRPNs never reach
      #   an instrument by accident; and the panic messages EDIT + EXIT
      #   sends on every channel are told apart [23.3]).
      # - Faders 1-8: 14-bit NRPN, full range (MSB FADER_MSB, LSB the
      #   fader: NRPN 129-136), motors on, `.override move`,
      #   `.keyoverride 52`: holding the SHIFT key (button 52) switches the
      #   motors off inside the unit [18.2-18.4].  Fader 9 (the foot
      #   controller socket) and the foot switches have no section: no
      #   output (an open pedal socket sends noise while the motors run,
      #   measured).
      # - Encoders 1-8: 14-bit NRPN, full range (MSB ENCODER_MSB: NRPN
      #   257-264), absolute, so a host value sets the encoder and its ring;
      #   `.resolution` RESOLUTION; ring style per encoder (#ring_styles).
      # - Buttons: NOTE buttons (note = the unit's button number), velocity
      #   127, momentary (`toggleoff`: note-on at press, note-on 0 at
      #   release) [15.5]: encoder pushes 1-8, the strip rows 33-40 and
      #   41-48, the user keys 49-52, the page keys 57-60.  An incoming
      #   note-on above velocity 63 lights a button, 63 or less clears it
      #   (the document's "above the button's velocity div 2"; seen on the
      #   unit, 2026-12-13: of 50, 51, 63, and 64 only 64 lit); the host
      #   sends 127 and 0 only.
      # - `.showvalue off` everywhere: the four-digit display cannot show
      #   14-bit values (10000 shows as 0000) [14.2].
      # - No `$global` section (the unit's global settings are the
      #   maintainer's: interval and dead time are read, never written) and
      #   no `$store`.
      class Profile < Surface::Profile
        # The MIDI channel of every control (counted from 1).
        CHANNEL = 16

        # NRPN MSBs: the control's kind in the high half, its number in the
        # low half (faders 129-136, encoders 257-264).
        FADER_MSB = 1
        ENCODER_MSB = 2

        # Button numbers (= their notes) by surface role.
        BUTTONS = { push: 1..8, upper: 33..40, lower: 41..48, user: 49..52, page: 57..60 }.freeze

        # The LEARN output sent when the preset is selected: a SysEx
        # message with the non-commercial ID 7D, "mb", and the preset's
        # version (so a newer base preset can tell an older one).
        HELLO = [0xF0, 0x7D, 0x6D, 0x62, 0x01, 0xF7].freeze

        # Encoder resolution (value change per turn in four speed regions,
        # slow to fast; MIDI Implementation 17.3): 0..16383 in 8 slow
        # turns, 4, 2, or 1 fast one.  (The unit's own default for a 14-bit
        # range is 96 192 768 2304: 170 slow turns end to end.)  A tuning
        # question for the maintainer.
        RESOLUTION = [2048, 4096, 8192, 16_384].freeze

        # The ring styles: the BCL keyword written to a preset (`.mode`,
        # MIDI Implementation 17.2) => [the unit's display name when editing
        # (the owner's manual, 4.3), what it shows].  "12dot" is "one or two
        # dots" (an in-between position lights two LEDs; the manual's 2d), not
        # twelve (the maintainer, 2026-12-13); the "/off" variants (the
        # manual's "-") show nothing at zero, for params whose zero means
        # "nothing".
        RING_STYLE_NAMES = {
          'off' => ['OFF', 'no LEDs'],
          '1dot' => ['1d', 'one dot'],
          '1dot/off' => ['1d-', 'one dot, none at zero'],
          '12dot' => ['2d', 'one or two dots (an in-between position lights two)'],
          '12dot/off' => ['2d-', 'one or two dots, none at zero'],
          'bar' => ['Bar', 'a bar filling from the left'],
          'bar/off' => ['Bar-', 'a bar filling from the left, none at zero'],
          'spread' => ['Sprd', 'out from the top center to both sides as it rises'],
          'pan' => ['Pan', 'from the top center to the left or right'],
          'qual' => ['Qual', 'spread backward: in toward the top center as it rises'],
          'cut' => ['Cut', 'all lit at zero, going out from the left as it rises (a bar from the right end)'],
          'damp' => ['Damp', 'a reverse bar: fanning out from the right end to the left as it rises'],
        }.freeze

        # Ring styles by surface value kind (Surface::RingStyle::KINDS and
        # DISPLAY_KINDS), BCL keywords (RING_STYLE_NAMES): the maintainer's
        # assignments from looking at the unit (2026-12-13; see RingStyle).
        # A param whose zero should show nothing can take a "/off" variant.
        RING_STYLES = {
          steps: '1dot', pan: 'pan', width: 'spread', quality: 'qual', level: 'bar', lowpass: 'bar', highpass: 'cut',
          generic: '12dot', reduction: 'damp',
        }.freeze

        # The base preset's ring style per encoder: E1-7 show a param of
        # the page (fine control of the fader's param, or a param of its
        # own in wide view): 12dot (2d, one or two dots), the one style honest for any value
        # (finest steps, no fill that means "more"); E8 is the master
        # column's phones level: bar.
        BASE_RINGS = { 1 => '12dot', 2 => '12dot', 3 => '12dot', 4 => '12dot', 5 => '12dot', 6 => '12dot', 7 => '12dot', 8 => 'bar' }.freeze

        # The four user keys (a 2x2 group) by position, as people name them:
        # { index => [position, short] }.  Positions follow the document's
        # numbering (left to right, then top to bottom) and are not yet
        # confirmed on the unit: the guided checks light each one and ask
        # where it lit; correct them here (the one table).
        USER_KEYS = {
          1 => ['user top-left', 'UTL'], 2 => ['user top-right', 'UTR'], 3 => ['user bottom-left', 'UBL'], 4 => ['user bottom-right', 'UBR'],
        }.freeze

        # The SHIFT key (button 52, the fourth user key): `.keyoverride`.
        SHIFT_BUTTON = 52

        # The preset's name on the unit.
        NAME = 'mb-sound surface'.freeze

        # The unit's dead time as read (seconds; nil before #read_global).
        attr_reader :dead_time, :interval, :global

        # +rings+: ring styles by encoder (1..8 => a `.mode` name) instead
        # of BASE_RINGS.
        def initialize(rings: BASE_RINGS)
          super()
          @rings = BASE_RINGS.merge(rings)
          @dead_time = nil
          @interval = nil
          @global = nil
          @global_error = nil
          @uploaded = nil
          @unit_rings = {}
          @partial_uploads = 0
          @encoder_rows = nil
          @sysex_lock = Mutex.new
          @controls = nil
          @by_nrpn = {}
          @by_note = {}
          controls.each do |c|
            case c.kind
            when :fader then @by_nrpn[(FADER_MSB << 7) | c.index] = c
            when :encoder then @by_nrpn[(ENCODER_MSB << 7) | c.index] = c
            else @by_note[button_number(c)] = c
            end
          end
        end

        def name = 'B-Control BCF2000'
        def ports = BControl::PORTS
        def shift = :user4

        # Faders 1-8 (motor, ~10 bits measured), encoders 1-8 (ring, 14
        # bits), encoder pushes (no LED), strip rows, user keys, and page
        # keys (LEDs).
        # 14-bit units one Data Increment or Decrement moves (1/128 of the
        # range, as one step of a 7-bit control).
        STEP = 128

        def controls
          @controls ||= [
            *(1..8).map { |i| Surface::Control.new(id: :"fader#{i}", role: :fader, index: i, kind: :fader, motor: true, bits: 10) },
            *(1..8).map { |i| Surface::Control.new(id: :"encoder#{i}", role: :encoder, index: i, kind: :encoder, ring: true, bits: 14) },
            *BUTTONS.flat_map { |role, range|
              range.each_with_index.map { |_, k|
                name, short = role == :user ? USER_KEYS.fetch(k + 1) : nil
                Surface::Control.new(id: :"#{role}#{k + 1}", role: role, index: k + 1, kind: :button, led: role != :push, name: name, short: short)
              }
            },
          ].freeze
        end

        # The unit's button number (and note) of button control +c+.
        def button_number(c) = BUTTONS.fetch(c.role).begin + c.index - 1

        # The NRPN number of fader or encoder control +c+.
        def nrpn_of(c) = ((c.fader? ? FADER_MSB : ENCODER_MSB) << 7) | c.index

        # The generated base preset (a BControl::Preset; see the class
        # comment).  +rings+ overrides ring styles by encoder number.
        def base_preset(rings: {})
          rings = @rings.merge(rings)
          p = Preset.blank(model: :bcf, name: NAME)
          p[:request] = true
          p[:egroups] = 1
          p.learn_output = HELLO
          (1..8).each do |i|
            e = p.encoder(i)
            e.nrpn = (ENCODER_MSB << 7) | i
            e.channel = CHANNEL
            e.bits = 14
            e.range = 0..16_383
            e[:showvalue] = false
            e[:mode] = rings.fetch(i)
            e[:resolution] = RESOLUTION
          end
          BUTTONS.each_value do |range|
            range.each do |n|
              b = p.button(n)
              b.note = n
              b.channel = CHANNEL
              b[:showvalue] = false
            end
          end
          (1..8).each do |i|
            f = p.fader(i)
            f.nrpn = (FADER_MSB << 7) | i
            f.channel = CHANNEL
            f.bits = 14
            f.range = 0..16_383
            f[:showvalue] = false
            f[:motor] = true
            f[:override] = 'move'
            f[:keyoverride] = SHIFT_BUTTON
          end
          p
        end

        # Differences between +preset+ (e.g. what the unit sent back) and
        # the base preset, as lines; [] when they agree on everything the
        # profile relies on (assignments, motor and key override, ring
        # styles, resolution, the preset settings and LEARN output).
        def differences(preset, rings: {})
          want = base_preset(rings: rings)
          diffs = []
          %i[request egroups fkeys lock snapshot].each do |k|
            diffs << "$preset .#{k}: #{preset[k].inspect}, want #{want[k].inspect}" unless preset[k] == want[k]
          end
          diffs << "LEARN output #{preset.learn_output.inspect}, want #{want.learn_output.inspect}" unless preset.learn_output == want.learn_output
          want.elements.each do |w|
            got = preset.element(w.kind, w.number)
            unless got.in_preset?
              diffs << "#{w.label}: missing"
              next
            end
            keys = %i[easypar]
            keys += %i[motor override keyoverride] if w.kind == :fader
            keys += %i[mode resolution] if w.kind == :encoder
            keys.each do |k|
              a = got[k].to_s.split
              b = w[k].to_s.split
              diffs << "#{w.label} .#{k}: #{got[k].inspect}, want #{w[k].inspect}" unless a == b
            end
          end
          extra = preset.elements.reject { |e| want.element(e.kind, e.number).in_preset? }
          extra.each { |e| diffs << "#{e.label}: not in the base preset (#{e})" }
          diffs
        end

        # Ring styles by encoder number in use.
        def ring_styles = @rings.dup

        # The `.mode` style for a Surface::RingStyle kind.
        def ring_style(kind) = RING_STYLES.fetch(kind)

        # The base preset's styles by encoder number.
        def base_rings = @rings.dup

        # Encoder +n+'s section rows in the base preset (kept: building the
        # base preset takes ~50 ms of Ruby, which a restyle on every DESIGN
        # page change held the GVL for, beside the song: the render thread
        # waited 10 ms at a time, measured with the dropout probe).
        def encoder_rows(n)
          @encoder_rows ||= begin
            base = base_preset
            (1..8).to_h { |i| [i, base.section_rows(:encoder, i).map(&:to_s).freeze] }.freeze
          end
          @encoder_rows.fetch(n)
        end

        # The unit's display name of `.mode` style +style+ ("2d", "Bar").
        def ring_style_name(style) = RING_STYLE_NAMES[style]&.first || style.to_s

        # Styles the unit shows by encoder number: the base preset's after
        # an upload, then what #send_rings changed ({} when an upload
        # failed: unknown).
        def unit_rings = @unit_rings.dup

        # How many partial uploads #send_rings made (each engages the
        # unit's fader motors audibly, measured 2026-12-13).
        attr_reader :partial_uploads

        # Sends the sections of the encoders in +changes+ ({ n => [style,
        # value] }, style a `.mode` keyword, value 0..1) again in one chain
        # to the working preset, each with `.default` at its value: the
        # unit then shows the value in the new style, with no value message
        # after (hw5).  The ring blanks for the redefinition, ~55 ms an
        # encoder, and the motors engage.  On success #unit_rings follows;
        # otherwise it stays as it was.  Returns the status line.
        def send_rings(link, changes)
          rows = changes.sort.flat_map do |n, (style, value)|
            raise ArgumentError, "unknown ring style #{style.inspect} (#{RING_STYLE_NAMES.keys.join(', ')})" unless RING_STYLE_NAMES.key?(style)

            encoder_rows(n).map do |r|
              case r.strip.split(/\s+/, 2).first
              when '.mode' then "  .mode #{style}"
              when '.default' then "  .default #{(value.to_f.clamp(0.0, 1.0) * 16_383).round}"
              else r
              end
            end
          end
          chain = Chain.parse((['$rev F1', *rows, '$end']).join("\n") + "\n")
          send = MIDI::SysExSend.new(MIDI::SysEx.messages(chain.to_sysex), output: link.sysex_output, to: link.output.connected_to,
                                     handshake: Handshake, input: link.sysex_input, thread: false, out: ->(_) {})
          @sysex_lock.synchronize do
            @partial_uploads += 1
            send.run
          end
          changes.each { |n, (style, _)| @unit_rings[n] = style } if send.status.start_with?('sysex: sent')
          send.status
        end

        def rates = { ring: 30, motor: 20, cc: 50 }

        # The unit ignores host values for its dead time after a touch:
        # the host waits that long too, plus 50 ms (450 ms dead time when
        # nothing was read: the maintainer's setting, 2026-12-12).
        def quiet = (@dead_time || 0.45) + 0.05

        # Full motor travel takes ~150 ms on one fader and longer with all
        # eight (measured 2026-12-12): 250 ms after one, 400 ms after more.
        def guard(count = 1) = count > 1 ? 0.4 : 0.25

        # [control id, type, value, raw] for a message of the base preset,
        # :hello for HELLO, nil for anything else.
        def decode(e)
          case e.type
          when :param
            pv = e.param
            return nil unless e.channel == CHANNEL - 1 && pv.kind == :nrpn

            c = @by_nrpn[pv.number] or return nil
            # (an encoder set to increment/decrement: Data Increment and
            # Decrement, one message a detent, several in a burst when turned
            # fast; a detent is STEP of the 14-bit range)
            return [c.id, :step, pv.step * STEP, nil] if pv.step
            return nil if pv.value.nil?

            [c.id, :value, pv.value / 16_383.0, pv.value]
          when :note_on, :note_off
            return nil unless e.channel == CHANNEL - 1

            c = @by_note[e.note] or return nil
            on = e.type == :note_on && e.raw.to_i > 0
            [c.id, on ? :press : :release, nil, e.note]
          when :sysex
            bytes = e.bytes.is_a?(String) ? e.bytes.bytes : e.bytes
            bytes == HELLO ? [nil, :hello, nil, nil] : nil
          end
        end

        # The base preset's messages straight from the bytes (see
        # Surface::Profile#decode_raw): NRPNs on CHANNEL (99, 98, 6, then 38
        # completes the value) and its NOTE buttons.
        def decode_raw(bytes, state)
          st = bytes.getbyte(0)
          o = state[:out] ||= Array.new(4) # (reused: no Array per message)
          case st
          when 0xB0 | (CHANNEL - 1)
            return nil unless bytes.bytesize == 3

            n = bytes.getbyte(1)
            v = bytes.getbyte(2)
            case n
            when 99 then state[:msb] = v
            when 98 then state[:lsb] = v
            when 6 then state[:data] = v
            when 38
              d = state[:data] or return nil
              c = @by_nrpn[(state[:msb].to_i << 7) | state[:lsb].to_i] or return nil
              value = (d << 7) | v
              return out(o, c.id, :value, value / 16_383.0, value)
            when 96, 97
              # (Data Increment and Decrement: see #decode)
              c = state[:msb] && state[:lsb] && @by_nrpn[(state[:msb] << 7) | state[:lsb]] or return nil
              k = v.zero? ? 1 : v # (the data byte, 0 counting as 1: ParamDecoder's NRPN steps)
              return out(o, c.id, :step, (n == 96 ? k : -k) * STEP, nil)
            else return nil
            end
            :part
          when 0x90 | (CHANNEL - 1)
            return nil unless bytes.bytesize == 3

            c = @by_note[bytes.getbyte(1)] or return nil
            out(o, c.id, bytes.getbyte(2) > 0 ? :press : :release, nil, bytes.getbyte(1))
          when 0x80 | (CHANNEL - 1)
            return nil unless bytes.bytesize == 3

            c = @by_note[bytes.getbyte(1)] or return nil
            out(o, c.id, :release, nil, bytes.getbyte(1))
          end
        end

        # Messages to ignore: what EDIT + EXIT (panic reset) sends on every
        # channel (all notes off, all sound off, sustain and modulation 0,
        # pitch bend center) [23.3], and the unit's BCL replies and dumps
        # (they go to whoever asked).
        def drop?(e)
          case e.type
          when :cc then [120, 123, 64, 1].include?(e.note) && e.raw.to_i == 0
          when :bend then e.raw.to_i == 8192
          when :sysex
            bytes = e.bytes.is_a?(String) ? e.bytes.bytes : e.bytes
            BControl.b_control?(bytes)
          else false
          end
        end

        # Writes a value (0..1, as 0..16383) or an LED (note-on 127 or 0).
        def transmit(feedback, c, what, value)
          if what == :led
            feedback.note(CHANNEL, button_number(c), value ? 127 : 0, kind: nil)
          else
            feedback.nrpn(CHANNEL, nrpn_of(c), (value.to_f * 16_383).round.clamp(0, 16_383), kind: c.motor ? :motor : :ring)
          end
        end

        # Uploads the base preset into the unit's working preset (replies
        # checked line by line; nothing stored), reads the unit's global
        # setup (its dead time and interval: never written) and asks for a
        # snapshot of its values.  Returns the upload's status line.
        def setup(link)
          read_global(link)
          line = upload(link)
          sync(link)
          line
        end

        # (fills #decode_raw's reused Array)
        def out(o, id, type, value, raw)
          o[0] = id
          o[1] = type
          o[2] = value
          o[3] = raw
          o
        end
        private :out

        # `surface.reload`: the base preset again (see #upload).
        def reload(link) = upload(link)

        # Sends the base preset to the working preset through +link+
        # (Surface::Link) with the reply handshake.  Returns the status line.
        # Where a reply is missing after others came, all of it goes once more: a
        # message is lost while the sound card's output reopens (his take of
        # 2026-12-27: `learn` switched the latency 4 s into the setup).
        def upload(link, preset = base_preset)
          status = send_preset(link, preset)
          return @uploaded = upload_result(status, preset) unless (lost = status[/no reply to message (\d+)/, 1]) && lost != '1'

          again = send_preset(link, preset)
          @uploaded = upload_result(again, preset)
          @uploaded += " (sent twice: message #{lost} got no reply the first time)" if again.start_with?('sysex: sent')
          @uploaded
        end

        # One go of #upload's; its status.
        def send_preset(link, preset)
          lines = []
          send = MIDI::SysExSend.new(preset.messages, output: link.sysex_output, to: link.output.connected_to,
                                     handshake: Handshake, input: link.sysex_input, thread: false, out: ->(l) { lines << l })
          # (one chain at a time: a restyle's replies would mix with an
          # upload's or a read's)
          @sysex_lock.synchronize { send.run }
          @unit_rings = send.status.start_with?('sysex: sent') ? preset.elements(:encoder).to_h { |e| [e.number, e[:mode].to_s] } : {}
          send.status
        end
        private :send_preset

        # What an upload's +status+ line means for the unit, in words: as
        # is when every line was acknowledged; otherwise which line stopped
        # it, what the unit holds now, and how to get back.
        def upload_result(status, preset)
          return status if status.start_with?('sysex: sent')

          n = status[/after (\d+) of/, 1].to_i
          state = if status.include?(MIDI::Bridge::DEVICE_GONE)
                    "The bridge's host says the device is gone (unplugged or powered off)#{n > 1 ? ", after #{n - 1} line#{'s' unless n == 2} it accepted" : ': its working preset is as it was'}; " \
                      'when it is back the surface connects again and uploads the base preset.'
                  elsif n.zero? || status.include?('no reply to message 1 ')
                    'The unit answered nothing: its working preset is as it was (is it showing its preset number, not a menu? ' \
                      'sysex.probe to: "BCF2000" checks the route; behind PipeWire\'s JACK, surface "BCF2000", api: :alsa).'
                  else
                    "The unit's working preset holds the #{n - 1} line#{'s' unless n == 2} it accepted before that " \
                      "(#{preset.rows[n - 2].to_s.strip.inspect} the last): a mix of the base preset and what was there; " \
                      'select a preset on the unit (PRESET < then >) to get its stored one back, or surface.reload to try again.'
                  end
          "#{status}.  #{state}"
        end

        # Asks the unit for its current values (the request comes back as
        # each control's message; taken without moves).
        def sync(link)
          link.model.expect_snapshot(0.3)
          link.write_sysex(BControl.request(:snapshot))
        end

        # Reads the unit's global setup (dead time, transmit interval).
        # Returns the setup's lines, or nil when it did not answer.
        def read_global(link)
          texts = begin
            @sysex_lock.synchronize { link.request_lines(BControl.request(:global), what: "the unit's global setup") }
          rescue MIDI::ReplyWait::Timeout => e
            @global_error = e.message
            return nil
          end

          @global = texts
          num = ->(key) { texts.find { |t| t.strip.start_with?(key) }&.then { |t| t[/\d+/]&.to_i } }
          @dead_time = num.('.deadtime')&./(1000.0)
          @interval = num.('.txinterval')
          link.model.quiet = quiet
          texts
        end

        # Reads the working preset back from the unit (a Preset); raises
        # MIDI::ReplyWait::Timeout when it does not answer or stops.
        def read_preset(link)
          # (the unit dumps a 235-line preset in ~6.5 s, one line about
          # every 26 ms, measured 2026-12-13: waited for per line,
          # MIDI::ReplyWait; a stall raises its Timeout with the count)
          texts = @sysex_lock.synchronize { link.request_lines(BControl.request(:preset), what: "the unit's preset read back") }
          Preset.parse(texts.join("\n"))
        end

        # Why the last global setup read failed (MIDI::ReplyWait's text), or
        # nil.
        attr_reader :global_error

        def status
          [
            "#{name}, channel #{CHANNEL}, dead time #{@dead_time ? "#{(@dead_time * 1000).round} ms" : 'not read'}, interval #{@interval ? "#{@interval} ms" : 'not read'}" \
              "#{" (#{@global_error})" if @global_error && !@dead_time}",
            ("preset: #{@uploaded}" if @uploaded),
          ].compact
        end
      end
    end
  end
end

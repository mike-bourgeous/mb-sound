module MB
  module Sound
    module Surface
      # A control surface learned from what it sends (surface-5): any MIDI
      # controller's faders, knobs, and buttons, without a profile written
      # for it.  Its controls are the ones the mappings use (faders and
      # encoders 1-8, pushes, upper and lower keys 1-8, page and user keys
      # 1-4; the fourth user key is SHIFT), each bound to one message as
      # the link's MIDI::ParamDecoder reads it: a controller, an NRPN or
      # RPN (14 bits), a note, or the pitch bend.  A 14-bit controller pair
      # (CC n with n + 32) is learned by its high half and read at 7 bits
      # until the decoder has seen it is a pair (ParamDecoder's detection),
      # then at 14 bits; its low half is never a control.  #learn walks
      # the controls in LEARN_ORDER: move or press each in turn.
      # Unlearned controls never send.
      #
      # No motors, so faders jump to where the hand puts them (the model's
      # rule) and host values stay on the host.  With +echo+ true the
      # device takes its own messages back (lights on its keys, rings on
      # its knobs, positions of its motor faders where it has them) and
      # host values go out in the form each control sends; without it
      # nothing is sent (the keys have no lights: the model keeps their
      # states).
      #
      #     surface 'nanoKONTROL', profile: :generic
      #     surface.learn                 # move fader 1, then fader 2, ...
      #     surface.learn :skip           # a control the device lacks
      #     surface.save_learned :nano    # (surface 'nano', profile: :generic, learned: :nano)
      class Generic < Profile
        # The order #learn asks for the controls in.
        LEARN_ORDER = [
          *(1..8).map { |i| :"fader#{i}" }, *(1..8).map { |i| :"encoder#{i}" },
          *(1..8).map { |i| :"upper#{i}" }, *(1..8).map { |i| :"lower#{i}" }, *(1..8).map { |i| :"push#{i}" },
          *(1..4).map { |i| :"page#{i}" }, *(1..4).map { |i| :"user#{i}" },
        ].freeze

        # The button rows (role and count).
        BUTTONS = { push: 8, upper: 8, lower: 8, user: 4, page: 4 }.freeze

        # The message kinds a control can be bound to (the learned file's
        # option names): a controller, a 14-bit controller pair (its MSB
        # number), an NRPN, an RPN, a note, the pitch bend.
        KINDS = %i[cc cc14 nrpn rpn note bend].freeze

        # A file of learned controls is these calls only (MB::Term::DataFile).
        CALLS = { nil => %i[controller control] }.freeze

        # Matches no port name: a learned controller is named, never guessed.
        NEVER = /(?!)/

        attr_reader :name, :echo

        # +map+: { [kind, channel (0-based), number] => control id } (see
        # #to_ruby for the form people read); +name+ for people; +echo+
        # (see the class comment).
        def initialize(map: {}, name: 'MIDI controller', echo: false)
          super()
          @name = name.to_s
          @echo = !!echo
          @lock = Mutex.new
          @map = {}.freeze
          @keys = {}.freeze
          @learning = nil
          @learn_out = nil
          @learn_last = nil
          @controls = nil
          @decoder = nil
          map.each { |k, id| bind(id, k) }
        end

        def ports = NEVER

        # (pairs of 14-bit controllers detected by the link's decoder; see
        # #decoder=)
        def decoder_options = { detect: :merge }

        # The link's decoder, asked which controllers it reads as pairs.
        attr_writer :decoder
        def shift = :user4

        # Faders and encoders send values 0..1; no motors; rings only with
        # +echo+; lights on the keys only with +echo+.
        def controls
          @controls ||= [
            *(1..8).map { |i| Control.new(id: :"fader#{i}", role: :fader, index: i, kind: :fader) },
            *(1..8).map { |i| Control.new(id: :"encoder#{i}", role: :encoder, index: i, kind: :encoder, ring: @echo) },
            *BUTTONS.flat_map { |role, n| (1..n).map { |i| Control.new(id: :"#{role}#{i}", role: role, index: i, kind: :button, led: @echo) } },
          ].freeze
        end

        # No dead time and no motors to wait for.
        def quiet = 0.05
        def guard(_count = 1) = 0.0

        # The learned bindings: { key => control id } (frozen).
        def map = @map

        # The key control +id+ is bound to, or nil.
        def key_of(id) = @keys[id]

        # Binds control +id+ to message +key+ ([kind, channel (0-based),
        # number]; number nil for the bend), replacing what either had.
        # Returns self.
        def bind(id, key)
          control(id)
          key = check_key(key)
          @lock.synchronize do
            map = @map.reject { |k, i| i == id || k == key }
            map[key] = id
            @map = map.freeze
            @keys = map.invert.freeze
          end
          self
        end

        # Forgets control +id+'s binding.  Returns self.
        def unbind(id)
          @lock.synchronize do
            @map = @map.reject { |_, i| i == id }.freeze
            @keys = @map.invert.freeze
          end
          self
        end

        # The message +event+ (a MIDI::Event, decoded parameters included)
        # as model input; while learning, it binds the next control instead
        # and gives nil.
        def decode(e)
          k = key(e) or return nil
          return learn_from(k, e) if @learning

          id = @map[k] or return nil
          input(control(id), k, e)
        end

        # The low half of a 14-bit pair before the decoder knew it was one
        # (controller n + 32 of a bound controller n): never a control.
        def drop?(e)
          return false unless e.type == :cc

          n = e.note
          return true if n.between?(32, 63) && @map.key?([:cc, e.channel, n - 32])

          # (a detected pair's high half: the pair itself comes as a :param)
          n < 32 && !@decoder.nil? && @decoder.decodes_pair?(e.channel, n) && @map.key?([:cc, e.channel, n])
        end

        # Writes +value+ (0..1, or a light) back in the form control +c+
        # sends, when the device echoes.
        def transmit(feedback, c, what, value)
          return unless @echo

          k = @keys[c.id] or return
          kind, ch, n = k
          ch += 1
          if what == :led
            on = value ? true : false
            case kind
            when :note then feedback.note(ch, n, on)
            when :cc then feedback.cc(ch, n, on ? 127 : 0)
            when :nrpn then feedback.nrpn(ch, n, on ? 16_383 : 0)
            end
          else
            v = value.to_f.clamp(0.0, 1.0)
            case kind
            when :cc then feedback.cc(ch, n, (v * 127).round, kind: :ring)
            when :cc14 then feedback.cc14(ch, n, (v * 16_383).round, kind: :ring)
            when :nrpn then feedback.nrpn(ch, n, (v * 16_383).round, kind: :ring)
            end
          end
        end

        # Learns the controls in +order+ (control ids; default LEARN_ORDER,
        # or from +from+ on): each new message binds the next one, and
        # +out+ is told what was learned and what comes next.  Learning
        # sends nothing to the model.  Returns the first control asked for.
        def learn(order = LEARN_ORDER, from: nil, out: nil)
          order = order.drop_while { |id| id != from } if from
          order.each { |id| control(id) }
          raise ArgumentError, 'nothing to learn' if order.empty?

          @lock.synchronize do
            @learning = order.dup
            @learn_out = out
            @learn_last = nil
          end
          say("learning: #{ask}")
          order.first
        end

        # The control being learned, or nil.
        def learning = @learning&.first

        # Skips the control being learned (the device has none like it).
        # Returns the next one, or nil when done.
        def learn_skip
          @lock.synchronize { @learning&.shift }
          next_or_done
        end

        # Stops learning.  Returns the number of controls bound.
        def learn_done
          @lock.synchronize { @learning = nil }
          say("learned #{@map.length} controls (surface.save_learned :name keeps them)")
          @map.length
        end

        # The learned controls as Ruby (what a learned file holds):
        #
        #     controller "nanoKONTROL", echo: false
        #     control :fader1, cc: 0, channel: 1
        #     control :upper1, note: 32, channel: 1
        def to_ruby
          lines = ["controller #{RubyValue.to_ruby(@name)}#{@echo ? ', echo: true' : ''}\n"]
          by_control = @keys
          LEARN_ORDER.each do |id|
            kind, ch, n = by_control[id] || next
            lines << "control #{RubyValue.to_ruby(id)}, #{kind}: #{kind == :bend ? 'true' : n}, channel: #{ch + 1}\n"
          end
          lines.join
        end

        # A Generic from learned text (see #to_ruby; read as data, never
        # run).
        def self.parse(text, path = '(learned controls)')
          b = Builder.new
          MB::Term::DataFile.replay(b, MB::Term::DataFile.parse(text, path, calls: CALLS), path)
          new(map: b.map, name: b.name || 'MIDI controller', echo: b.echo)
        end

        # A Generic from the learned file at +path+.
        def self.load(path) = parse(File.read(path), path)

        # Reads a learned file's calls.
        class Builder
          attr_reader :map, :name, :echo

          def initialize
            @map = {}
            @name = nil
            @echo = false
          end

          def controller(name, echo: false)
            @name = name.to_s
            @echo = echo == true
          end

          def control(id, channel: 1, **kind)
            raise ArgumentError, "control #{id.inspect} takes one of #{KINDS.map { |k| "#{k}:" }.join(', ')} (got #{kind.keys.inspect})" unless kind.length == 1 && KINDS.include?(kind.keys.first)
            ch = MIDI::Channel.of(channel)
            k, n = kind.first
            @map[[k, ch, k == :bend ? nil : n]] = id
          end
        end

        def status
          ["#{@name}: #{@map.length} learned controls#{@echo ? ', echoing' : ''}#{@learning ? "; learning: #{ask}" : ''}"]
        end

        private

        # [kind, channel, number] for +e+, or nil for messages no control
        # can be.
        def key(e)
          case e.type
          when :cc then [:cc, e.channel, e.note]
          when :param
            pv = e.param
            pv.kind == :cc14 ? [:cc, e.channel, pv.msb] : [pv.kind, e.channel, pv.number]
          when :note_on, :note_off then [:note, e.channel, e.note]
          when :bend then [:bend, e.channel, nil]
          end
        end

        # (a bound key as model input)
        def input(c, k, e)
          if c.button?
            on = case e.type
                 when :note_on then e.raw.to_i > 0
                 when :note_off then false
                 when :param then e.param.value.to_i >= 8192
                 when :bend then e.raw.to_i >= 8192
                 else e.raw.to_i >= 64
                 end
            return [c.id, on ? :press : :release, nil, k[2]]
          end

          # (Data Increment and Decrement: steps of the control's own size,
          # 1/127 of the range: its controls are 7-bit)
          return [c.id, :step, e.param.step, nil] if e.type == :param && e.param.step

          v = case e.type
              when :param then (pv = e.param.value) && pv / 16_383.0
              when :bend then e.raw.to_i / 16_383.0
              when :note_on, :note_off then e.raw.to_i / 127.0
              else e.raw.to_i / 127.0
              end
          v && [c.id, :value, v, e.raw]
        end

        def check_key(key)
          kind, ch, n = key
          raise ArgumentError, "a control's message kind is one of #{KINDS.inspect} (got #{kind.inspect})" unless KINDS.include?(kind)
          raise ArgumentError, "channels are 0..15 here (got #{ch.inspect})" unless ch.is_a?(Integer) && ch.between?(0, 15)

          kind == :cc14 ? [:cc, ch, n] : [kind, ch, kind == :bend ? nil : n]
        end

        # (learning) Binds the control being learned to +k+ unless +k+ is
        # the one just learned (still moving), a release, the low half of a
        # pair, or bound to another control already.
        def learn_from(k, e)
          release = e.type == :note_off || (e.type == :note_on && e.raw.to_i == 0)
          id = @lock.synchronize do
            next nil if k == @learn_last || release || @map.key?(k) || @learning.nil? || @learning.empty?
            next nil if k[0] == :cc && k[2].between?(32, 63) && @map.key?([:cc, k[1], k[2] - 32])

            @learn_last = k
            @learning.shift
          end
          return nil unless id

          bind(id, k)
          say("#{label(id)}: #{describe(k)}")
          next_or_done
          nil
        end

        def next_or_done
          if @learning.nil? || @learning.empty?
            learn_done if @learning
            return nil
          end
          say("now: #{ask}")
          @learning.first
        end

        def ask = "#{label(@learning.first)} (surface.learn :skip, :done)"

        def label(id) = control(id).label

        def describe(k)
          kind, ch, n = k
          what = { cc: "CC #{n}", nrpn: "NRPN #{n}", rpn: "RPN #{n}", note: "note #{n}", bend: 'the pitch bend' }.fetch(kind)
          "#{what} on channel #{ch + 1}"
        end

        def say(text) = @learn_out&.call("surface: #{text}")
      end
    end
  end
end

module MB
  module Sound
    module GraphNode
      # A builder's section (BuilderSection) for effects, whose settings are
      # more than numbers an inner node reads: times written as lengths,
      # switches and numbers a kernel takes once a block, and values given
      # per channel.
      #
      #     cells = EffectSection.new(self, :tremolo, input)
      #     time = cells.live_time(:time, time)       # 0.3, 250.ms, 1.n8, an LFO of seconds
      #     depth = cells.live(:depth, depth)         # as BuilderSection's; channels(0.2, 0.4) stays as written
      #     cells.hand(:law, law) { |v| node.law = v } # a word or a number, handed over at the start of a block
      class EffectSection < BuilderSection
        # A setting that answers for its section's handed cells too: the
        # arrangement keeps the knobs the nodes of a sound name
        # (Declared#delivered_cells), and a section is no node of it.
        class Live < Setting
          def delivered_cells = @section.delivered_cells
        end

        # What an output answers for its section when all of its settings are
        # handed over, so no node inside reads one (#built; see Live).
        module Answers
          include Declared

          def declared = NONE
          def declared_aliases = NONE
          def port_parameter(_port) = nil
          def delivered_cells = builder_section&.delivered_cells || []
          NONE = {}.freeze
        end

        # A time written as a musical length (`1.n8.dotted`): the setting
        # plays it at the current tempo, and its cell holds the length, as a
        # declared node's does (Session::Container.length_param).
        class LengthSetting < Live
          def initialize(section, setting, length, sample_rate:)
            @length = length
            super(section, setting, Sequence::TempoNode.new(length, mode: :seconds), sample_rate: sample_rate)
            @length = length
          end

          def declared_value(_name = nil) = @length || super

          def read_from(node)
            @length = nil
            super
          end

          def sources = { value: @through || @follow || @constant }
        end

        # The input's sample rate as the call was made.
        attr_reader :sample_rate

        def initialize(builder, word, input)
          super
          @given = {}
          @unplaced = []
          @handed = {}
          @ranges = {}
          @members = {}
          @templates = [] # (params that stand for a list's members: #members)
          @here = nil
        end

        # As BuilderSection#live; a value that differs by channel
        # (`channels(0.2, 0.4)`, a bundle) stays as the code wrote it, and so
        # does a setting of a builder around this one (a squeeze's time in its
        # compressors' attack), which is that one's to turn.  +range+ is where
        # it turns in this call, where that depends on the call's others (a
        # phaser's mode, by its stages).
        def live(name, value, range: nil)
          return value if !live? || value.is_a?(Setting) || value.is_a?(FromHeld)
          raise ArgumentError, "#{word} #{name}: no param line declares it (param #{name.inspect}, ... in #{builder})" unless declared.key?(name)
          if ChannelDispatch.per_channel?(value)
            given(name, value.outputs.first) if value.respond_to?(:outputs)
            off(name, 'each channel has its own in the code')
            return value
          end

          number = case value
                   when Pitch then value.constant? ? value.frequency.to_f : nil
                   when Decibels then value.to_f
                   when Numeric then value.real? ? value : nil
                   end
          unless number || (value.is_a?(GraphNode) && !value.is_a?(Pitch))
            off(name, "#{RubyValue.text(value) || value.inspect} isn't a number it can turn from") unless value.nil?
            return value
          end
          @ranges[name] = range if range
          @here = nil if range
          @values[name] = Live.new(self, name, number || value, sample_rate: @sample_rate)
        end

        # #live for one value for both sides; `[left, right]` stays as the
        # code wrote it.
        def live_side(name, value)
          return live(name, value) unless value.is_a?(Array)
          off(name, 'each side has its own in the code')
          value
        end

        # #live for a time: seconds (a number, `250.ms`), a musical length
        # (its cell holds the length), or a node of seconds.  A length in
        # samples and a node in a unit of its own stay as written.
        def live_time(name, value)
          return value unless live?
          return live(name, value) if ChannelDispatch.per_channel?(value) || value.is_a?(Setting) || value.is_a?(FromHeld)

          case value
          when Length::Seconds
            if value.fixed?
              @unplaced << name
              return live(name, Length.seconds(value, sample_rate: @sample_rate).to_f)
            end
            return as_written(name, value, value.node, 'a signal in a unit of its own drives it')
          when Length::Samples
            return as_written(name, value, value.fixed? ? nil : value.node, 'it is a count of samples: write seconds to turn it')
          when Sequence::Duration
            @unplaced << name
            return @values[name] = LengthSetting.new(self, name, value, sample_rate: @sample_rate)
          end
          if value.respond_to?(:musical_time?) && value.musical_time?
            return as_written(name, value, value, 'a signal in musical time drives it')
          end
          live(name, value)
        end

        # +value+ as the code wrote it, with +why+ no cell turns it, and the
        # node in it (or nil) named under the setting.
        def as_written(name, value, node, why)
          return value unless live?
          given(name, node) if node
          off(name, why)
          value
        end

        # A setting that is handed over: +value+, a word or a number, goes to
        # the block at the start of each block it changed in
        # (Declared::Declaration#deliver?), which gives it to the inner nodes.
        # Returns +value+.  An infinite number (`ratio: Float::INFINITY`) is
        # what plays until a turn; its knob is at the top of its range.
        def hand(name, value, &give)
          return value unless live?
          raise ArgumentError, "#{word} #{name}: no param line declares it (param #{name.inspect}, ... in #{builder})" unless declared.key?(name)

          number = value.is_a?(Decibels) ? value.to_f : value
          if number.is_a?(Numeric) && number.real? && number.to_f.infinite? && number > 0
            unplaced(name)
            number = MB::Sound::Param.magnitude(declared[name].param.range.end).to_f
          end
          param = declared[name].param
          unless param.choices? ? param.range.include?(number) : number.is_a?(Numeric) && number.real?
            given(name, value) if value.respond_to?(:sample)
            why = value.respond_to?(:sample) ? 'the code gives it no number to turn' : "#{RubyValue.text(value) || value.inspect} isn't #{param.choices? ? "one of #{param.range.map(&:inspect).join(', ')}" : 'a number it can turn from'}"
            off(name, why) unless value.nil?
            return value
          end
          @values[name] = number
          # (back at the code's number, what the code wrote)
          @handed[name] = ->(v) { give.call(v == number ? value : v) }
          @here = nil
          value
        end

        # +value+ of setting +name+, a change in dB either sign means the same
        # of (12 dB of ducking: `12.db` and `-12.db`), as its knob has it:
        # with +sign+ (-1 or 1), so one number says one thing.
        def signed(name, value, sign)
          return value unless live? && value.is_a?(Decibels) && value.db_value * sign < 0
          unplaced(name)
          Decibels.new(-value.db_value)
        end

        # Declares setting +name+ of each of +count+ members of a list the call
        # gives (a multitap's times), by the builder's param line for one:
        # :"tap[1]/time", as a node class's `per: :tap` does.  +place+ says
        # where the call has member +i+'s; +param+ (the declared Param, i) gives
        # the member's own (a range that depends on the others).  Returns their
        # names.
        def members(word, name, count, param: nil, &place)
          return [] unless live?
          Declared.family_words << word.to_s
          one = BuilderSection.declarations(builder).fetch(name)
          keys = Array.new(count) { |i| :"#{word}[#{i}]/#{name}" }
          keys.each_with_index do |key, i|
            @members[key] = Declared::Declaration.new(
              name: key, declaration: param ? param.(one.param, i) : one.param, kind: one.kind, tier: one.tier, role: one.role, off: one.off, place: place.call(i),
              reader: -> { setting(key) ? setting(key).declared_value : @values[key] }, writer: ->(node) { setting(key).read_from(node) },
              description: one.description && "#{one.description} (#{word} #{i})", owner: builder, family: word, member: name, index: i
            )
          end
          @templates << name
          @here = nil
          keys
        end

        # #hand for a time a kernel reads once a block: seconds as a number, a
        # musical length as one (the block takes it so).
        def hand_time(name, value, &give)
          case value
          when Length::Seconds, Length::Samples
            return value unless live? && value.fixed?
            unplaced(name)
            hand(name, Length.seconds(value, sample_rate: @sample_rate).to_f, &give)
          when Sequence::Duration
            return value unless live?
            unplaced(name)
            @values[name] = value
            @handed[name] = ->(v) { give.call(Sequence::Duration.new(v)) }
          else hand(name, value, &give)
          end
          value
        end

        # Gives handed setting +name+ the value +v+: a builder around this
        # one turning what it built with it.
        def give(name, v) = hand_over(name, v, @handed.fetch(name))

        # Notes that the code wrote +name+'s argument as something else than
        # the number its cell holds (`250.ms`, `ride(:spotify)`), so the
        # section writes a turned one itself (#print_setting_call).
        def unplaced(name)
          @unplaced << name
          @here = nil
        end

        def built(output)
          if live? && !@handed.empty? && @values.each_value.none?(Live)
            o = EffectSection.channels(output).first
            o.extend(Answers) unless o.is_a?(Declared) || @inputs.any? { |i| i.equal?(o) }
          end
          super
        end

        # (see BuilderSection#built)  Marks a node inside the builder that
        # user code is handed (a delay's insert gets the delayed signal), so
        # what it makes from it is named, and what the builder wired
        # upstream isn't.
        def mark(node)
          node.builder_section = self if live?
          node
        end

        # Notes +node+, a signal beside the input (a sidechain): named in the
        # section's place, as the input is.
        def beside(node)
          @inputs << GraphNode.climb_tee_tree(node) if live? && node.respond_to?(:sample)
        end

        def given_nodes = super.merge(@given)

        # (a list's setting by its name alone says where its members are)
        def offs
          lists = @templates.to_h { |n| [n, "each has its own: #{@members.keys.select { |k| k.to_s.end_with?("/#{n}") }.join(', ')}"] }
          # (and what has no param line: a word of the call that #off explained)
          @offs.except(*declared.keys).merge(super.reject { |n, _| @handed.key?(n) }, lists)
        end

        # The builder's declarations, as this call has them.
        def declared
          @here ||= written_down.to_h { |n, d| [n, here(n, d)] }.freeze
        end

        # The recorded call +c+ with the turned times that the code wrote as
        # lengths (`delay(1.n8)`, `delay(250.ms)`) in their places: a musical
        # length as one, others in seconds.  (Session::Container's printer.)
        def print_setting_call(c, values)
          return nil if c.name == :[]
          args = c.args.dup
          kwargs = c.kwargs.dup
          values.each do |name, v|
            next if v == cell_of(name)&.cell&.written
            v = Session::Container.length(v) if cell_of(name).spec.param.type == :duration
            place = written_down[name].place
            next kwargs[name] = v unless place.is_a?(Integer)
            # (`haas(level: 0.5)`: the arguments before it, then it)
            args << length_of(declared.keys[args.length]) while args.length < place
            args[place] = v
          end
          c.dup.tap { |d| d.args = args; d.kwargs = kwargs }
        end

        private

        # Gives the inner nodes +v+ of handed setting +name+; an error there
        # leaves it as it was.
        def hand_over(name, v, give)
          was = @values[name]
          return if v == (was.is_a?(Sequence::Duration) ? was.whole_notes.to_f : was)
          give.call(v)
          @values[name] = v
        end

        # The declarations as the builder's lines have them: every setting of
        # the call, its lists' members among them.
        def written_down = BuilderSection.declarations(@builder).except(*@templates).merge(@members)

        # The time setting +name+ holds, as the code would write it.
        def length_of(name)
          k = cell_of(name)
          return k.latest_value unless k.spec.param.type == :duration
          Session::Container.length(k.latest_value)
        end

        def given(name, node)
          node = GraphNode.climb_tee_tree(node)
          @given[name] = node if node.respond_to?(:sample) && !node.is_a?(Knob) && !node.is_a?(Knob::Reader)
        end

        # +declaration+ as this call has it: a handed setting's reader and
        # writer, and its place in the call that built the effect only
        # (`sig[0]`, a channel of it, has none); the section writes a time
        # given as a length there itself (#print_setting_call).
        def here(name, declaration)
          give = @handed[name]
          d = give ? declaration.on(reader: -> { @values[name] }, writer: ->(v) { hand_over(name, v, give) }) : declaration.dup
          d.instance_variable_set(:@deliver, true) if give
          if (r = @ranges[name])
            d.instance_variable_set(:@param, declaration.param.with(range: r))
          end
          d.instance_variable_set(:@place, @unplaced.include?(name) ? [name].freeze : { nil => declaration.place, :[] => nil }.freeze)
          d
        end
      end
    end
  end
end

module MB
  module Sound
    module Stage
      # When a picture is drawn: +seconds+ the Session has run (they never go
      # back), +beat+ (quarter notes: the song's place while it plays, else
      # counted from +seconds+ at its tempo), and +bpm+.
      Moment = Data.define(:seconds, :beat, :bpm)

      # What is on a Session's stage: its Elements in the order they were made
      # (later ones are drawn over earlier ones, the brighter light winning).
      # The painter reads the frozen Hash without a lock; console lines replace
      # it, each as one undo step.
      class Board
        STORE = Session::PerSession.new(:stage)

        # The Board of +session+.
        def self.of(session) = STORE[session] ||= new(session)

        # { name => Element }.
        attr_reader :elements

        def initialize(session)
          @session = session
          @elements = {}.freeze
          @ticked = nil
        end

        # Puts element +name+ on the stage, or changes the one there: what
        # isn't given stays.  +knobs+ ({ x: 10 }) are its knobs' values.
        # Returns the Element (nil if the name is another thing's).
        #
        # +declared+ (a set's knob names, as it loads) makes it as if new: the
        # color and effects of one there already go, and the knobs only if the
        # set has no line for them.
        def put(name, kind, text: nil, color: nil, fx: nil, knobs: {}, declared: nil)
          raise ArgumentError, "a picture's name is a Symbol (got #{name.inspect})" unless name.is_a?(Symbol)
          raise ArgumentError, "a picture's name is a plain one, without / or > (got #{name.inspect})" if Session::Name.path?(name) || Session::Name.arrow?(name)

          old = @elements[name]
          was = old
          old = nil if declared
          raise ArgumentError, "#{name.inspect} is a #{old.kind}; take it off first (#{old.kind} #{name.inspect}, :off)" if old && old.kind != kind

          new = Element.new(name: name, kind: kind, text: text || old&.text, color: color || old&.color || Element::COLORS.fetch(kind), fx: fx || old&.fx || Effects::Chain.new)
          bad = knobs.keys - new.knobs.keys
          raise ArgumentError, "#{kind} has no #{bad.map(&:inspect).join(', ')} (#{(new.knobs.keys + [:color]).map { |k| "#{k}:" }.join(' ')})" unless bad.empty?
          return nil unless @session.names.claim(name, :picture)

          @session.command(new.to_ruby) {
            replace(@elements.merge(name => new))
            made = new.knobs.filter_map { |word, (start, range, unit, about)|
              path = new.knob(word)
              next if @session.knob_named(path)

              start = knobs.fetch(word, start)
              @session.knob(path, start, range: range, unit: unit, description: about)
              path
            }
            @session.note_made_knobs(made)
            knobs.each { |word, v| @session.turn(new.knob(word), v) unless made.include?(new.knob(word)) }
            # (an effect taken out of the chain takes its knob along)
            drop_knobs((was.knobs.keys - new.knobs.keys).reject { |w| declared&.include?(was.knob(w)) }, was) if was
            # (an amount typed anew turns its knob)
            old&.fx&.words&.zip(old.fx.steps)&.each do |word, step|
              amount = new.fx.words.index(word)&.then { |i| new.fx.steps[i].amount }
              @session.turn(new.knob(word), amount) if amount && amount != step.amount
            end
          }
          new
        end

        # Gives element +name+ the effects +effects+ (Effects::Chain.of), or
        # none (:off).
        def fx(name, effects)
          e = @elements.fetch(name)
          put(name, e.kind, fx: effects == :off ? Effects::Chain.new : Effects::Chain.of(effects))
        end

        # Takes element +name+ off the stage with its knobs.
        def remove(name)
          e = @elements[name] or raise ArgumentError, "nothing on the stage is called #{name.inspect}#{GraphIO.suggest(name, @elements.keys)}"
          @session.command("#{e.kind} #{name.inspect}, :off") {
            drop_knobs(e.knobs.keys, e)
            replace(@elements.except(name))
          }
          e
        end

        # Undo and redo: the elements as they were.
        def restore_undo_state(elements)
          (@elements.keys - elements.keys).each { |n| @session.names.release(n) }
          elements.each_key { |n| @session.names.claim(n, :picture) }
          @elements = elements
        end

        # Takes every element off.
        def clear = @elements.keys.each { |n| remove(n) }

        # Takes every element off for a while, leaving no undo step: what
        # #put_back takes.
        def lift
          elements = @elements
          knobs = {}
          @session.unkept_command {
            elements.each_value { |e| knobs.merge!(drop_knobs(e.knobs.keys, e)) }
            replace({})
          }
          [elements, knobs]
        end

        # Puts back what #lift took off, in place of what is there now.
        def put_back(lifted)
          elements, knobs = lifted
          @session.unkept_command { clear }
          Session::Knobs::KnobDrop.new(@session, Hash.new([].freeze)).restore_undo_state(knobs)
          restore_undo_state(elements)
        end

        # The elements of another set (Session#clear_set), whose names come
        # with it.
        def install(elements)
          @elements = elements
        end

        # The value of element +e+'s knob +word+ now, its cables included.
        def value(e, word)
          k = @session.knob_named(e.knob(word))
          v = k&.heard
          v&.finite? ? v : e.knobs.dig(word, 0) # (a cable may give NaN)
        end

        # Lets the knobs move while nothing plays, and returns the Moment to
        # draw.  +now+ is the painter's clock in seconds.
        def tick(now = MB::U.clock_now)
          last = @ticked
          @ticked = now
          @session.run_silent(now - last) if last && now > last && !@elements.empty?
          moment
        end

        def moment
          seconds = @session.frames_rendered / @session.silent_rate
          t = @session.transport
          bpm = t.bpm.to_f
          rec = @session.transport_record
          beat = rec && rec[:playing] ? rec[:pos].to_f * 4 : seconds * bpm / 60
          Moment.new(seconds: seconds, beat: beat, bpm: bpm)
        end

        private

        def replace(elements)
          before = @elements
          (before.keys - elements.keys).each { |n| @session.names.release(n) }
          @elements = elements.freeze
          @session.note_undo_extra(self, before, @elements)
        end

        # The knobs +words+ of +e+, with their cables' amounts.
        def drop_knobs(words, e)
          paths = words.map { |w| e.knob(w).to_s }
          @session.drop_knobs(@session.knobs.keys.select { |n| paths.any? { |p| n.to_s == p || Session::Name.under?(n, p) } })
        end
      end
    end
  end
end

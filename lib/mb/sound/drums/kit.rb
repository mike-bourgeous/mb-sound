module MB
  module Sound
    module Drums
      # The power a kit's voices raise their velocities to (Drums.accented),
      # as one node they all read, from the kit's accent and velocity curve.
      class AccentCurve < GraphNode::Constant
        attr_reader :accent, :curve

        # The curve as the kit was told: :grid or :midi, or :source for its
        # source's (Drums.velocity_curve).
        attr_reader :choice

        def initialize(accent, given, by_source, sample_rate: 48000)
          @accent = @written = accent
          @choice = given || :source
          @by_source = by_source
          @curve = given || by_source
          super(Drums.accent_exponent(accent, @curve), smoothing: false, sample_rate: sample_rate)
        end

        # The curve for a kit whose settings are live (a track's, the
        # console's), else nil: its voices keep their number.  +given+ is the
        # kit's velocity_curve: (nil for +by_source+, its source's).
        def self.for(accent, given, by_source) = GraphNode::MapNode.operands_here? ? new(accent, given, by_source) : nil

        # (the kit's accent and curve are its settings, not this number)
        def param_info = {}.freeze

        # (nothing: a number listed here counts as part of the graph, and a
        # turn as a new graph)
        def sources = {}

        # True if a voice with +accent+ and +curve+ plays by this one.
        def holds?(accent, curve) = @accent == accent && @curve == curve

        # The accent as a gain (6.db is 1.995).
        def gain = Decibels.db_of(@accent, 'accent').db.to_f

        # Plays by an accent of gain +g+: the code's own where it is that (a
        # gain and back is a rounding off).
        def gain=(g)
          set(accent: Decibels.db_of(@written, 'accent').db.to_f == g ? @written : (20 * Math.log10(g)).db)
        end

        # Plays by another curve (see #choice).  One track's kit is built for
        # its clip and again for the pads that play over it, each with its
        # source's curve, and both read one knob: :source lets each keep its own.
        def choice=(c)
          @choice = c
          set(curve: c == :source ? @by_source : c)
        end

        # Plays by another accent (a gain) or curve from the next block on.
        def set(accent: @accent, curve: @curve)
          e = Drums.accent_exponent(accent, curve)
          @accent = accent
          @curve = curve
          self.constant = e
        end
      end

      # A drum machine kit: the mixed sum of its Voices (see Drums).  Ends
      # when every voice has ended (see Voice; never for looping clips or
      # live MIDI).  Index it by voice name for single voices, e.g. to
      # process the kick separately:
      #
      #     kit = tr808(grid(16, kick: 'x...x...', hat: 'x.x.x.x.').loop)
      #     kit[:kick]     # the kick Voice (also part of the mix)
      #     kit.voices     # { kick: Voice, closed_hat: Voice }
      class Kit
        include GraphNode
        # (a mix of its voices, which keep the state)
        node_traits memory: :none

        # The kit's own settings (GraphNode::Declared); its voices' are the
        # panel's, and the numbers inside each.  A voice given an accent or a
        # curve of its own keeps it.
        include GraphNode::Declared
        param :accent, -> { (0.db..24.db).at(6.db) }, role: :level, tier: :note, deliver: true, description: 'How much louder an accent plays than a plain hit',
          read: -> { @accent_curve&.gain }, write: ->(v) { @accent_curve.gain = v.to_f }
        option :velocity_curve, %i[source midi grid], role: :level, tier: :note, description: 'Velocities by what plays (source), as keys and pads play them, or as a grid writes them',
          read: -> { @accent_curve&.choice }, write: ->(c) { @accent_curve.choice = c }
        exempt :tune, 'a build knob: its turn builds the voices again'
        exempt :flams, :pitched, :reversed, "whether the clip's notes carry those marks: worked out from it"
        exempt :machine, :voices, :for_keys, :clip_notes, :silent, :design_voices, :accent_curve, 'what the kit is made of'

        # The machine name (e.g. :tr808).
        attr_reader :machine

        # The voices by name (a frozen Hash).
        attr_reader :voices

        # +:clip_notes+ (the note numbers its voices play, when it was built
        # for a clip's notes) and +:velocity_curve+ (the curve chosen from
        # its source, nil if given) describe the clips it can take in a
        # swap (see #plays_clip?).
        # +:flams+ is true if the kit plays flam marks (see Drums.flams?),
        # +:pitched+ and +:reversed+ if it plays pitch and reverse marks
        # (Drums.pitched?, .reversed?; chop-gen-2).
        # +:silent+ names voices that play but aren't mixed (trigger voices that
        # sidechains read; see Machine::Builder#voice).
        # +:design_voices+ names every voice the kit's design has, also those
        # this kit wasn't built with because its source doesn't play them
        # (see #design_voice?).
        #
        # +:for_keys+ are more voices by name, drums the kit's clip doesn't play,
        # there for a track's keys (Drums.rows_for_keys): heard in the mix, and
        # in nothing else of the kit.  They aren't among its voices, its
        # sources (so a panel and a sound's knobs are the clip's drums'), or
        # what it ends with.
        #
        # +tune+ is what the kit's whole tune was built from (a number, or
        # the track's knob :"drums/tune"; see Machine#kit): a knob shows as
        # the kit's param (#param_info), so the inspector and a control
        # surface's DESIGN page list it with the voices' settings.
        def initialize(voices, machine:, clip_notes: nil, velocity_curve: nil, flams: false, pitched: false, reversed: false, silent: [], design_voices: nil, sample_rate: 48000,
                       tune: 0, accent_curve: nil, for_keys: {})
          raise ArgumentError, 'A drum kit needs at least one voice' if voices.empty?

          @accent_curve = accent_curve
          @clip_notes = clip_notes&.uniq&.freeze
          @auto_curve = velocity_curve
          @flams = !!flams
          @pitched = !!pitched
          @reversed = !!reversed

          @voices = voices.dup.freeze
          @samplers = @voices.transform_values(&:get_sampler)
          @for_keys = for_keys.values.freeze
          @silent = silent.map(&:to_sym).freeze
          unknown = @silent - @voices.keys
          raise ArgumentError, "No voice #{unknown.first.inspect} to make silent" unless unknown.empty?
          @machine = machine
          @design_voices = (design_voices || @voices.keys).map(&:to_sym).freeze
          @sample_rate = sample_rate.to_f
          @buf = nil
          @copier = nil
          @node_type_name = "#{machine} kit"
          @tune = tune
        end

        # The kit's own settings for the inspector: its whole tune when a
        # knob gave it (a track's :"drums/tune", read while the kit built;
        # kit-tune-1), else none (each voice lists its own settings).
        def param_info
          return {}.freeze unless @tune.is_a?(GraphNode)
          { tune: GraphNode::Traversable.describe_param(@tune) }.freeze
        end

        # A Proc building this kit again from another source (+source+,
        # voice names), with the same voices, knobs, and seeds, set by
        # Machine#kit; nil for kits that can't (tr808).  The sound-design
        # screen's RENDER pane plays a copy made this way (hand-tune-1:
        # UI::PatchRender::KitCopy).
        attr_accessor :copier

        # A copy of this kit playing +source+ (see #copier), its idle voices
        # never skipped; nil if it can't be copied.
        def copy_for(source, names = self.names)
          @copier&.call(source, names)
        end

        # The voice named +name+.
        def [](name)
          @voices.fetch(name) { raise KeyError, "No #{@machine} voice #{name.inspect} in this kit (voices: #{@voices.keys.map(&:inspect).join(', ')})" }
        end

        # The voice names.
        def names
          @voices.keys
        end

        # The silent voices' names (played, never mixed).
        attr_reader :silent

        # Every voice name of the kit's design, in its order, also those this
        # kit doesn't build.
        attr_reader :design_voices

        # True if the kit's design has a voice named +name+, whether or not
        # this kit plays it: a kit built for a clip has only the voices that
        # clip plays (a breakdown scene's grid without the kick), so a
        # sidechain reading `only: :kick` from it reads silence as it should
        # (Session::Buses#attach_bus_spies says nothing then; fixes-25).
        def design_voice?(name)
          @design_voices.include?(name)
        end

        def sample(count)
          @buf = Numo::SFloat.zeros(count) if @buf.nil? || @buf.length != count
          BufferHelper.zero(@buf)

          any = false
          longest = 0
          @samplers.each do |name, s|
            data = s.sample(count)
            next if data.nil? || data.empty?
            longest = data.length if data.length > longest
            next any = true if @silent.include?(name) # (played for its readers, never mixed)

            any = true
            if Kernels.add_at(@buf, 0, data, data.length, nil)
              # (allocation-free; else the Numo mirror below)
            elsif data.length == count
              @buf.inplace + data
            else
              @buf[0...data.length] = @buf[0...data.length] + data
            end
          end

          return nil unless any
          sample_for_keys(count) unless @for_keys.empty?

          # Voices end on exact frames (Voice#check_end): the kit ends with
          # the last of them, inside the buffer if they all did
          longest < count ? @buf[0...longest] : @buf
        end

        # True if swapping +clip+ (a Sequence::Clip) into this kit's clip
        # source plays it as a kit built for +clip+ would: a kit built for
        # a clip has only the voices that clip plays, and a kit chooses its
        # velocity curve from its source (a performed clip plays like live
        # MIDI; see Drums.velocity_curve).  Arrangement tracks build the
        # patch again for a clip a playing kit can't take.
        def plays_clip?(clip)
          return false if @auto_curve && Drums.velocity_curve(clip) != @auto_curve
          return false if !@flams && Drums.flams?(clip)
          return false if !@pitched && Drums.pitched?(clip)
          return false if !@reversed && Drums.reversed?(clip)
          return true if @clip_notes.nil?

          clip.values.all? { |v| @clip_notes.any? { |n| v == n } }
        end

        # Has the drums only the keys play open their Ports (GraphNodeInput#prime does
        # the others itself).
        def open_ports
          @for_keys.each { |v| GraphNode.graph(v).each { |n| n.open_ports if n.is_a?(Voice) } }
        end

        # Gets the drums only the keys play ready where the graph is built
        # (GraphNodeInput#prime finds the others itself).
        def prime_render
          @for_keys.each { |v| GraphNode.graph(v).each { |n| n.prime_render if n.respond_to?(:prime_render) } }
          nil
        end

        # True once every voice has ended.
        def ended?
          @voices.each_value.all?(&:ended?)
        end

        attr_reader :sample_rate

        def sample_rate=(rate)
          @voices.each_value { |v| v.sample_rate = rate }
          @for_keys.each { |v| v.sample_rate = rate }
          @sample_rate = rate.to_f
          self
        end

        def sources
          @samplers.dup
        end

        # Every voice is a main input (see GraphNode::Traversable#port_role).
        def port_role(name)
          :main
        end

        def to_s
          "#{@machine} kit (#{@voices.keys.join(', ')})"
        end

        private

        # Mixes in the drums only the keys play.
        def sample_for_keys(count)
          i = 0
          while i < @for_keys.length
            data = @for_keys[i].sample(count)
            i += 1
            next if data.nil? || data.empty? || Kernels.add_at(@buf, 0, data, data.length, nil)
            @buf[0...data.length] = @buf[0...data.length] + data
          end
        end
      end
    end
  end
end

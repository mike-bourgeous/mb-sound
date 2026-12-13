module MB
  module Sound
    # The console's `surface` command: connects a control surface by part
    # of its MIDI port name (MB::Sound::Surface; design note
    # control_surface.md), with the profile its name calls for, and keeps
    # it for the session.
    #
    #     surface 'BCF2000'                  # connect (natively over ALSA or JACK)
    #     surface 'BCF2000', api: :bridge    # a unit bridged in from another machine
    #     surface                            # the status
    #     surface.reload                     # the base preset again (after an accidental LEARN or EDIT)
    #     surface.off                        # disconnect
    module SurfaceMethods
      # Profiles by name: [a Regexp of the port names that pick it, a
      # block making one] (read when called: the devices load later).
      def self.profiles = { bcf: [BControl::PORTS, -> { BControl::Profile.new }] }

      # What `surface` returns: the connected surface and its commands;
      # prints as its status.
      class Console
        attr_reader :link, :setup_line

        def initialize
          @link = nil
          @setup_thread = nil
          @setup_line = nil
          @hello = nil
        end

        # Connects the surface on the port +name+ names (both directions;
        # +api+ :alsa, :jack, :core, or :bridge) with +profile+ (:bcf; by
        # default the one whose port names match).  With +setup+ (the
        # default) the profile prepares the device in the background: for
        # a B-Control, reading its global setup (never writing it),
        # uploading the base preset into its working memory (never a memory
        # slot), and asking for its values.  Returns self.
        def connect(name, api: nil, profile: nil, setup: true)
          off if @link
          pr = profile_for(name, profile)
          @link = Surface::Link.new(pr, name, api: api)
          @hello = @link.model.on_event { |e| @link.model.resync if e.type == :hello }
          @setup_line = setup ? 'setting the device up...' : nil
          start_setup if setup
          self
        end

        # Uploads the base preset again (repairs a control an accidental
        # LEARN or EDIT changed on the unit), then sends every value and
        # light again.  Returns self.
        def reload
          need_link
          start_setup(full: false)
          self
        end

        # Disconnects (the device keeps its preset).  Returns self.
        def off
          @setup_thread&.join(10)
          @link&.close
          @link = nil
          @setup_thread = nil
          @setup_line = nil
          self
        end

        # True while a surface is connected.
        def on? = !@link.nil? && !@link.closed?

        # The surface model (values, LEDs, events), or nil.
        def model = @link&.model

        # The device profile, or nil.
        def profile = @link&.profile

        # The status lines.
        def status
          return 'surface: none connected (surface "BCF2000" connects one; help :surface)' unless @link

          m = @link.model.snapshot
          lines = ["surface: #{@link.profile.name} on #{@link.name}#{' (gone: the port or bridge ended)' if @link.ended?}"]
          lines.concat(@link.profile.status.map { |l| "  #{l}" })
          lines << "  #{@setup_line}" if @setup_line
          lines << "  motors #{m[:motors] ? 'on' : 'off'}; #{@link.received} messages in, #{@link.feedback.sent} out" \
                   "#{"; #{m[:counts][:stray]} stray" if m[:counts][:stray].to_i > 0}"
          lines << "  last: #{m[:recent].last(4).map(&:to_s).join('; ')}" unless m[:recent].empty?
          lines.join("\n")
        end
        alias to_s status

        def inspect = status
        def pretty_print(q) = q.text(status)

        private

        def need_link
          raise ArgumentError, 'no surface connected (surface "BCF2000" connects one)' unless @link
        end

        def profile_for(name, profile)
          if profile.is_a?(Surface::Profile)
            profile
          elsif profile
            entry = SurfaceMethods.profiles[profile.to_sym] or raise ArgumentError, "surface profiles are #{SurfaceMethods.profiles.keys.map(&:inspect).join(', ')} (got #{profile.inspect})"
            entry[1].call
          else
            entry = SurfaceMethods.profiles.values.find { |re, _| name.to_s.match?(re) } or
              raise ArgumentError, "no surface profile for #{name.inspect}: name one (profile: #{SurfaceMethods.profiles.keys.map(&:inspect).join(', ')})"
            entry[1].call
          end
        end

        def start_setup(full: true)
          link = @link
          @setup_thread = Thread.new do
            Thread.current.name = 'surface setup'
            Thread.current.report_on_exception = false
            begin
              line = full ? link.profile.setup(link) : link.profile.upload(link)
              link.model.resync
              @setup_line = line
            rescue StandardError => e
              @setup_line = "setup failed: #{e.message}"
            end
          end
        end
      end

      class << self
        # The console's one Console.
        def console
          @console ||= Console.new
        end

        # Disconnects and forgets the console (specs).
        def reset
          @console&.off
          @console = nil
        end
      end

      # Connects a control surface (+name+: part of its MIDI port name;
      # +api+, +profile+, +setup+ as Console#connect), or with no name
      # returns the surface for its status and commands (`surface.reload`,
      # `surface.off`, `surface.model`).
      #
      #     surface 'BCF2000'
      #     surface.model.set(:fader1, 0.5)
      def surface(name = nil, api: nil, profile: nil, setup: true)
        c = SurfaceMethods.console
        return c if name.nil?

        c.connect(name, api: api, profile: profile, setup: setup)
      end
    end
  end
end

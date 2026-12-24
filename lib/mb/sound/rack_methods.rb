module MB
  module Sound
    # Console and script methods for racks (MB::Sound::Rack; design notes in
    # design/notes/racks.md): reusable pieces of graph with typed ports,
    # anonymous values or named (registered in the Session namespace).
    # MB::Sound extends itself with this module.
    #
    # The constructors fix the main input's type (the kind letters):
    #
    #     mrack  (note_rack)        notes in               -> notes (or audio: an instrument)
    #     irack  (instrument_rack)  notes in, audio out
    #     arack  (audio_rack)       audio in               -> audio (or notes/control: a listener)
    #     lrack  (amrack, listener_rack)  audio in, notes or control out
    #     modrack (mod_rack)        control in
    #     rack(name, in:, out:)     the general form (in: :auto reads the block's parameter names)
    #
    # Example (bin/sound.rb):
    #     wobble = mrack { it.arp(:up, 16).echo(3.n16, 2, pitch: 7) }
    #     bg :keys, midi.then(&wobble).synth { |v| v.hz.saw * v.amp_env }
    #
    #     arack :dub, side: :audio do |sig, side:|
    #       sig.duck(side).delay(3.n16, feedback: 0.4, wet: 0.3)
    #     end
    #     bg :bass, bass_line.then(&rack(:dub).with(side: :drums))
    #     racks                 # name => kind and ports
    #     rack(:dub).to_ruby    # its source
    module RackMethods
      # With a block, defines a rack whose main input has type +in:+
      # (:notes, :audio, :control, or :auto to read the types from the
      # block's parameter names, printing what it inferred), checking its
      # output against +out:+ if given; +ports+ declare extra ports by type
      # (`side: :audio`), taken as keywords of the block (`|sig, side:|`;
      # a default makes one optional).  A +name+ registers it (see #racks);
      # without one it is an anonymous value.  +slot: true+ (a named rack
      # making audio: an effect or an instrument) plays each application in
      # an instance slot, so defining the rack again swaps the instances
      # playing (racks R3; without it they keep playing as they were built).
      # Returns the Rack.
      #
      # Without a block, returns the named rack +name+.
      #
      #     rack(:sc, in: :audio, kick: :notes) { |sig, kick:| sig * (1 - kick.amp_env(release: 0.2) * 0.5) }
      #     rack(:sc)                      # => the rack
      def rack(name = nil, in: nil, out: nil, slot: false, **ports, &block)
        main = binding.local_variable_get(:in)
        if block.nil?
          raise ArgumentError, 'rack(:name) looks up a named rack; pass a block to define one (rack(:x, in: :audio) { |sig| ... })' unless name.is_a?(Symbol) && main.nil? && out.nil? && ports.empty? && !slot
          return Session.current.racks.fetch(name)
        end
        raise ArgumentError, 'rack needs in: (:notes, :audio, :control, or :auto); or use mrack, irack, arack, lrack, modrack' if main.nil?

        define_rack(name, main, out, ports, block, :rack, slot: slot)
      end

      # A note rack: notes in (a Stream, Clip, or Notes), notes out (or
      # audio, making it an instrument).  See #rack.
      #
      #     mrack { it.chord(:min7).strum(20.ms) }
      #     mrack(:pads) { |stream| stream.chord(:min7) }
      def mrack(name = nil, out: nil, slot: false, **ports, &block)
        define_rack(name, :notes, out, ports, block, :mrack, slot: slot)
      end
      alias note_rack mrack

      # An instrument rack: notes in, audio out.  See #rack.
      #
      #     irack(:keys) { |stream| stream.synth { |v| v.hz.triangle * v.amp_env } }
      def irack(name = nil, slot: false, **ports, &block)
        define_rack(name, :notes, :audio, ports, block, :irack, slot: slot)
      end
      alias instrument_rack irack

      # An audio rack: audio in, audio out (or notes/control, making it a
      # listener).  See #rack.
      #
      #     arack(:dub) { |sig| sig.reverb(:hall, mix: 0.3) }
      #     arack :pump, side: :audio do |sig, side:| sig.duck(side) end
      def arack(name = nil, out: nil, slot: false, **ports, &block)
        define_rack(name, :audio, out, ports, block, :arack, slot: slot)
      end
      alias audio_rack arack

      # A listener rack: audio in, notes or control out (follower,
      # detectors; the detectors themselves come in later phases).  See
      # #rack.
      #
      #     lrack(:level) { |sig| sig.abs.filter(:lowpass, cutoff: 10) }
      def lrack(name = nil, **ports, &block)
        define_rack(name, :audio, nil, ports, block, :lrack, listener: true)
      end
      alias amrack lrack
      alias listener_rack lrack

      # A modulator rack: control in (a node, number, or knob name).  See
      # #rack.
      #
      #     modrack(:wobble) { |ctl| ctl * 0.5 + 0.5 }
      def modrack(name = nil, out: nil, **ports, &block)
        define_rack(name, :control, out, ports, block, :modrack)
      end
      alias mod_rack modrack

      # The named racks: name => "effect audio(sig) + audio(side) -> audio,
      # knobs space 0.3 (0..1), 2 uses (in :bass)".
      def racks
        Session.current.racks.info
      end

      # A knob scoped to a rack: what #knob makes inside a rack's block
      # (racks R2, proposal 2.6; called knobs, not macros: maintainer,
      # 2026-10-18).  The same GraphNode::Knob as the console's #knob, so
      # turn, over:, learn, snap/recall, takes, plans, and ACID XML work
      # unchanged.  Takes #knob's options (+range:+, +curve:+, +unit:+,
      # +cc:+, +takeover:+, +smooth:+), plus +share:+, +follow:+, and
      # +description:+.
      #
      # Names: knob :space in rack :dub is the Session knob :"dub/space"
      # once a graph using it plays; when the rack plays in several
      # players each instance gets its own, :"bass/dub/space" and
      # :"keys/dub/space" (an anonymous rack's knobs are always the
      # player's: :"bass/space").  Opt-in sharing:
      #
      # - +share: true+ joins the Session knob :space instead (made if
      #   there is none; a knob of that name with another range or curve
      #   goes through MB::Sound.live_error, as graph documents' knobs do).
      # - +follow: :space+ makes the rack's knob follow Session knob :space
      #   through its own range and curve (the Session knob's position in
      #   its range becomes this knob's position in its own) until it is
      #   turned.
      #
      # Asking for a knob again by name in the same application returns
      # the same knob (`knob(:space)` needs no default then; a name the
      # rack hasn't defined reads the Session knob of that name).  Returns
      # the Knob (a graph node; `lfo.around(cut, 1.oct)` swings around it,
      # or `wire :"dub/cut", lfo, 1.oct` while it plays).
      #
      #     arack :dub do |sig|
      #       space = knob :space, 0.3
      #       sig.delay(3.n16, feedback: space * 0.6, wet: space)
      #     end
      #     turn :"dub/space", 0.7, over: 2.bars
      private def rack_knob(app, name, default = nil, share: false, follow: nil, description: nil, **spec)
        raise ArgumentError, "Knob names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)

        # (a library rack document as a link of a track's effect insert:
        # its knob lines are the track's knobs, :"pad/fx/space"; fx-knobs-2)
        if !share && follow.nil? && (k = Arrangement::TrackKnobs.rack_knob(app.rack, name))
          return app.knobs[name] = k
        end

        existing = app.knobs[name]
        return existing if existing && default.nil? && spec.empty? && !share && follow.nil?
        if existing
          # The same definition again (how printed racks repeat a knob
          # used twice) reads the same knob
          same = begin
            GraphNode::Knob::Spec.new(name: existing.name, default: default, description: description, **spec) == existing.spec &&
              existing.rack_knob.share == share && existing.rack_knob.follow == follow
          rescue ArgumentError
            false
          end
          return existing if same
          raise ArgumentError, "#{app.rack.label} defines knob #{name.inspect} twice, differently; use knob(#{name.inspect}) to read it again"
        end
        raise ArgumentError, "#{app.rack.label} has no knob #{name.inspect} yet; give it a default (knob #{name.inspect}, 0.5, range: 0..1), or define Session knob #{name.inspect} before the rack reads it" if default.nil?
        raise ArgumentError, "knob #{name.inspect}: share: and follow: don't go together (share joins Session knob #{name.inspect}; follow maps another knob onto this one)" if share && follow
        raise ArgumentError, "knob #{name.inspect}: follow: names a Session knob (got #{follow.inspect})" unless follow.nil? || follow.is_a?(Symbol)
        unless share == true || share == false
          raise ArgumentError, "knob #{name.inspect}: share: is true or false (got #{share.inspect})"
        end

        rack = app.rack
        full = share ? name : (rack.name ? Session::Name.join(rack.name, name) : name)
        info = Rack::KnobInfo.new(rack: rack, knob: name, application: app, share: share, follow: follow, description: description)
        start = share || follow ? nil : app.start[name] # (a saved instance's value; see Rack#using)
        k = GraphNode::Knob.new(full, default, rack_knob: info, initial: start, description: description, **spec)
        app.knobs[name] = k
      end

      private

      def define_rack(name, main, out, ports, block, constructor, listener: false, slot: false)
        unless slot == true || slot == false
          raise ArgumentError, "slot: is true or false (got #{slot.inspect}); it isn't a port (ports can't be named slot)"
        end
        if slot
          raise ArgumentError, "slot: true goes with named racks (#{constructor}(:name, slot: true) { ... }); swap an anonymous rack's own slots by name" if name.nil?
          if main == :control || out == :notes || out == :control || (main == :notes && out != :audio)
            raise ArgumentError, "slot: true goes with racks making audio (arack, irack, or mrack with out: :audio); #{name.inspect} makes notes or control"
          end
        end
        unless name.nil? || name.is_a?(Symbol)
          raise ArgumentError, "Rack names are Symbols (got #{name.inspect}); extra ports are keywords (#{constructor}(:name, side: :audio) { ... })"
        end

        r = Rack.new(name, in: main, out: out, constructor: constructor, block: block, ports: ports, listener: listener, slot: slot)
        if name
          racks = Session.current.racks
          # (defined again: instances playing in instance slots swap to it
          # on the next bar; racks R3, see Session::Slots#swap_rack_instances)
          if racks[name]
            racks.redefine(r, label: "#{constructor} #{name.inspect}")
          else
            racks.define(r)
          end
        end
        r
      end
    end
  end
end

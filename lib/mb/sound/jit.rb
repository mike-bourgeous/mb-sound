module MB
  module Sound
    # Turns on YJIT, Ruby's JIT compiler, for bin/ scripts, with a lower call
    # threshold than Ruby's default (yjit-threshold-1, 2026-10-25).
    #
    # YJIT compiles a method (and each branch of it, lazily) once it has been
    # called CALL_THRESHOLD times.  Ruby's default is 30 calls (120 in apps
    # with over 40k instruction sequences), so code that runs only a few
    # times before a scene change lands (a patch's first buffers, a new
    # player's setup) still compiles on the render thread when the change
    # lands.  A lower threshold compiles it during the warm-ups
    # (MB::Sound.warm_up, Arrangement#rehearse) instead.  Ruby fixes the
    # threshold when YJIT starts, so bin/ scripts no longer enable YJIT in
    # their shebang (RUBY_YJIT_ENABLE=1); they set MB_SOUND_YJIT=1, and
    # loading mb-sound enables YJIT here with the threshold, before the
    # library's own code loads.
    #
    # Environment:
    # - MB_SOUND_YJIT=1 (the shebang): enable YJIT at CALL_THRESHOLD; 0 or
    #   unset: leave YJIT as Ruby started it.
    # - MB_SOUND_YJIT_CALL_THRESHOLD=n: use n calls instead (for A/B
    #   measurements with bin/scene_profile.rb).
    #
    # YJIT already on when mb-sound loads (`ruby --yjit`, RUBY_YJIT_ENABLE=1,
    # `--yjit-call-threshold=n`) keeps Ruby's threshold: RubyVM::YJIT.enable
    # can't change it once YJIT runs.  `ruby bin/x.rb` and specs run without
    # YJIT, as before.
    module JIT
      # Calls before YJIT compiles a method or block (Ruby's default: 30).
      # Measured with bin/scene_profile.rb (Mac container, offline, two
      # alternating rounds of memory_card, night_bus_flow, and tunnel_vision
      # at 128 and 512 frames, against Ruby's 30 at boot; arrangement.md,
      # "Call threshold"): YJIT compiling in the buffers where scene changes landed
      # 22-32 -> 12-18 ms per song, on the render thread in all 87-156 ->
      # 70-166 ms (mostly 15-30% less), worst buffers unchanged (bar 1,
      # players' first buffers, GC, VM stalls); +1.0-1.5 MB of exec memory,
      # +3 MB of YJIT metadata, 0-15 MB more peak RSS, MB::Sound.warm_up
      # 0.47 -> 0.6 s, form warm-ups 0-0.6 s longer.  10 did about as well as
      # 30; 2 a little better than 5, for +1.9-2.4 MB of exec memory and a 0.75 s
      # MB::Sound.warm_up.
      CALL_THRESHOLD = 5

      # Turns YJIT on as the environment asks (see the module comment).
      # Returns the threshold used, or nil when it left YJIT alone.
      def self.enable_from_env(env = ENV)
        return nil unless defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enable)
        return nil unless %w[1 true on yes].include?(env['MB_SOUND_YJIT'].to_s.downcase)
        return nil if RubyVM::YJIT.enabled?

        threshold = Integer(env['MB_SOUND_YJIT_CALL_THRESHOLD'] || CALL_THRESHOLD)
        raise ArgumentError, "MB_SOUND_YJIT_CALL_THRESHOLD must be at least 1 (got #{threshold})" if threshold < 1

        RubyVM::YJIT.enable(call_threshold: threshold)
        @threshold = threshold
      end

      # The call threshold this module enabled YJIT with, or nil when it
      # didn't (YJIT off, or turned on by Ruby's own options).
      def self.threshold
        @threshold
      end

      # True while YJIT runs (however it was started): warm-ups whose only
      # gain is compiled code (MB::Sound.warm_up, UI.warm_up, a form's
      # rehearsal and exercises, Session::Warming) run only then, while
      # those that also build caches (a form's track builds: wavetables, the
      # TR-909 ROM) run either way (kit-live-1).
      def self.compiling?
        defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled? ? true : false
      end

      # Has every frame on the stack read, as naming a build block's locals
      # does (Recipe.take_frame), so that YJIT knows of it before it has
      # compiled the methods they run: called inside a method that is on
      # nearly every stack, once, while mb-sound loads (first-line-1).
      #
      # The only public way to a block's frame (rb_debug_inspector_open,
      # FastRecipe.frame_binding) makes a Binding of every frame on the
      # stack.  The first time that happens to a method, YJIT drops every
      # block it compiled for it (rb_yjit_invalidate_ep_is_bp), in one C
      # call that never gives up the GVL.  A method called from everywhere
      # is compiled apart for its callers: after MB::Sound.warm_up,
      # Array#each was 1200 blocks and Recipe.call 200, of the 1600 to 1900
      # that the first line of a console building a sound from code
      # (`track :lead, L.inst.acid`) dropped.  That kept the render thread
      # waiting 26-35 ms (the Linux desktop; 100 ms of CPU on the Mac
      # container), and what plays then compiled its own each again.  Read
      # here there is nothing to drop yet, and YJIT compiles the method for
      # it from the start, as it did after that first line anyway.  What
      # such a line still drops is its own path, about 190 blocks
      # (spec/lib/mb/sound/jit_spec.rb has the limit).
      def self.read_frames
        FastRecipe.frame_binding(NO_FRAME) if compiling?
        nil
      end

      # (no frame runs it, so all of them are looked at)
      NO_FRAME = RubyVM::InstructionSequence.of(proc {})
      private_constant :NO_FRAME

      # .read_frames inside each of Ruby's own iterators that are written in
      # Ruby (`<internal:array>` and so on).  Called by mb/sound.rb as soon
      # as FastRecipe is there.
      def self.mark_iterators
        read = proc { read_frames }
        [nil].each(&read)
        [nil].map(&read)
        [nil].collect(&read)
        [nil].select(&read)
        [nil].filter(&read)
        1.times(&read)
        1.downto(1, &read)
        nil.tap(&read)
        nil.then(&read)
        loop { read.call; break }
        nil
      end
    end
  end
end

MB::Sound::JIT.enable_from_env
